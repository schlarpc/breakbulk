//! Plans of several Cargo commands ([`Plan::invocations`]): unit keys
//! across commands, and what one command of a plan is on its own.
//!
//! Each command is traced on its own, with its own unit keys. Merging them
//! keeps a unit once when two commands traced it alike, and gives a unit
//! whose key another command already uses for a different unit that key
//! with `~<command>` added ([`invocation_key`]): Cargo's `-C metadata`
//! does not hash which packages a command selects, so a library compiled
//! with `CARGO_PRIMARY_PACKAGE` in one command and without it in another
//! has one hash.

use std::collections::{BTreeMap, BTreeSet};

use crate::plan::{Arg, Cwd, PackageFacts, Piece, Plan, Reference, Text, Unit, UnitBody, UnitId};

/// The key of a unit of command `invocation` whose own key `id` another
/// command's unit has.
pub fn invocation_key(id: &str, invocation: usize) -> UnitId {
    format!("{id}~{invocation}")
}

/// A unit's key as its command traced it: without [`invocation_key`]'s
/// suffix.
pub fn traced_key(id: &str) -> &str {
    match id.rsplit_once('~') {
        Some((base, n)) if !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()) => base,
        _ => id,
    }
}

/// Every unit a unit names: in references, splices, `searchPathsOf`,
/// `dylibPathFrom`, `metadataFrom`, `buildDirRemap` and `after`.
pub fn named_units(unit: &Unit) -> BTreeSet<UnitId> {
    let mut out = BTreeSet::new();
    let mut u = unit.clone();
    rename_units(&mut u, &mut |id| {
        out.insert(id.to_owned());
        id.to_owned()
    });
    out
}

/// Rename every unit a unit names ([`named_units`]) by `f`.
pub fn rename_units(unit: &mut Unit, f: &mut dyn FnMut(&str) -> UnitId) {
    fn reference(r: &mut Reference, f: &mut dyn FnMut(&str) -> UnitId) {
        if let Reference::Out(o) = r {
            o.out = f(&o.out);
        }
    }
    fn pieces(ps: &mut [Piece], f: &mut dyn FnMut(&str) -> UnitId) {
        for p in ps {
            if let Piece::Ref(r) = p {
                reference(r, f);
            }
        }
    }
    fn text(t: &mut Text, f: &mut dyn FnMut(&str) -> UnitId) {
        if let Text::Concat(ps) = t {
            pieces(ps, f);
        }
    }
    let b: &mut UnitBody = unit;
    for p in &mut b.program {
        text(p, f);
    }
    for a in &mut b.args {
        match a {
            Arg::Literal(_) | Arg::Runner(_) => {}
            Arg::Concat(ps) => pieces(ps, f),
            Arg::Splice(s) => s.splice = f(&s.splice),
            Arg::SearchPaths(s) => {
                for r in &mut s.search_paths_of {
                    *r = f(r);
                }
            }
        }
    }
    for v in b.env.values_mut() {
        text(v, f);
    }
    for s in &mut b.env_splices {
        s.splice = f(&s.splice);
    }
    for r in &mut b.dylib_path_from {
        *r = f(r);
    }
    if let Cwd::Ref(r) = &mut b.cwd {
        reference(r, f);
    }
    b.metadata_from = std::mem::take(&mut b.metadata_from)
        .iter()
        .map(|r| f(r))
        .collect();
    b.build_dir_remap = std::mem::take(&mut b.build_dir_remap)
        .into_iter()
        .map(|(r, v)| (f(&r), v))
        .collect();
    b.after = std::mem::take(&mut b.after).iter().map(|r| f(r)).collect();
    crate::normalize_unit(unit);
}

/// The edges between packages that compile units use: (the unit's
/// package, the package of a compile unit whose `rmeta` or `rlib` it
/// names). [`PackageFacts::dependencies`] lists the path-package edges of
/// `cargo metadata`'s resolve among them.
pub fn used_package_edges<'a>(
    units: &'a BTreeMap<UnitId, Unit>,
    of: impl Iterator<Item = &'a Unit>,
) -> BTreeSet<(&'a str, &'a str)> {
    let mut used = BTreeSet::new();
    for c in of.filter(|u| u.is_compile()) {
        for a in &c.args {
            let Arg::Concat(pieces) = a else { continue };
            for p in pieces {
                if let Piece::Ref(Reference::Out(o)) = p
                    && o.output != "bin"
                    && let Some(d) = units.get(&o.out)
                    && d.is_compile()
                {
                    used.insert((c.package.as_str(), d.package.as_str()));
                }
            }
        }
    }
    used
}

impl Plan {
    /// The units command `invocation` traced; every unit in a plan of one
    /// command.
    pub fn invocation_units(&self, invocation: usize) -> BTreeSet<&UnitId> {
        match self.invocations.get(invocation) {
            Some(i) => i.units.iter().collect(),
            None => self.units.keys().collect(),
        }
    }

    /// [`Plan::packages`] as command `invocation` alone has them: the
    /// packages of its units, with the dependency edges its compile units
    /// use.
    pub fn invocation_packages(&self, invocation: usize) -> BTreeMap<String, PackageFacts> {
        if self.invocations.is_empty() {
            return self.packages.clone();
        }
        self.packages_of(self.invocation_units(invocation))
    }

    /// The packages of the units `ids`, with the dependency edges their
    /// compile units use.
    fn packages_of<'a>(
        &'a self,
        ids: impl IntoIterator<Item = &'a UnitId>,
    ) -> BTreeMap<String, PackageFacts> {
        let units: Vec<&Unit> = ids
            .into_iter()
            .filter_map(|id| self.units.get(id))
            .collect();
        let used = used_package_edges(&self.units, units.iter().copied());
        let mut out = BTreeMap::new();
        for u in units {
            if out.contains_key(&u.package) {
                continue;
            }
            let Some(p) = self.packages.get(&u.package) else {
                continue;
            };
            let mut facts = p.clone();
            facts
                .dependencies
                .retain(|d| used.contains(&(u.package.as_str(), d.package.as_str())));
            out.insert(u.package.clone(), facts);
        }
        out
    }

    /// The commands `invocations` (indices into [`Plan::invocations`]) as
    /// a plan of their own, with the plan's keys: their units, the
    /// packages of those units with the edges they use, and the roots they
    /// built. The commands keep their indices. Every command of a plan of
    /// one command.
    pub fn commands_plan(&self, invocations: &BTreeSet<usize>) -> Plan {
        if self.invocations.is_empty() {
            return self.clone();
        }
        let ids: BTreeSet<&UnitId> = invocations
            .iter()
            .flat_map(|&i| self.invocation_units(i))
            .collect();
        let packages = self.packages_of(ids.iter().copied());
        let units: BTreeMap<UnitId, Unit> = ids
            .iter()
            .filter_map(|id| Some(((*id).clone(), self.units.get(*id)?.clone())))
            .collect();
        let mut p = self.clone();
        p.units = units;
        p.packages = packages;
        p.roots = self
            .roots
            .iter()
            .filter(|r| invocations.contains(&r.invocation))
            .cloned()
            .collect();
        p
    }

    /// The key each unit of the commands `invocations` (in that order)
    /// would have in a plan of those commands alone, by its key in this
    /// plan: merging gives them as it gives any plan's keys (the key the
    /// command traced, with the command's index among `invocations` added
    /// when an earlier one has that key for another unit), and equal
    /// units are one unit in both.
    pub fn commands_keys(&self, invocations: &[usize]) -> BTreeMap<UnitId, UnitId> {
        if self.invocations.is_empty() {
            return self.units.keys().map(|k| (k.clone(), k.clone())).collect();
        }
        let mut keys = BTreeMap::new();
        let mut taken = BTreeSet::new();
        for (j, &i) in invocations.iter().enumerate() {
            for id in self.invocation_units(i) {
                if keys.contains_key(id) {
                    continue;
                }
                let traced = traced_key(id);
                let key = if taken.contains(traced) {
                    invocation_key(traced, j)
                } else {
                    traced.to_owned()
                };
                taken.insert(key.clone());
                keys.insert(id.clone(), key);
            }
        }
        keys
    }

    /// Command `invocation` as a plan of its own, with the keys it traced
    /// ([`traced_key`]): what a Cargo command of that selection and those
    /// features gives.
    pub fn invocation_plan(&self, invocation: usize) -> Plan {
        if self.invocations.is_empty() {
            return self.clone();
        }
        let ids = self.invocation_units(invocation);
        let mut units = BTreeMap::new();
        for id in &ids {
            let Some(u) = self.units.get(*id) else {
                continue;
            };
            let mut u = u.clone();
            rename_units(&mut u, &mut |r| traced_key(r).to_owned());
            units.insert(traced_key(id).to_owned(), u);
        }
        let mut p = self.clone();
        p.packages = self.invocation_packages(invocation);
        p.units = units;
        p.roots = self
            .roots
            .iter()
            .filter(|r| r.invocation == invocation)
            .map(|r| {
                let mut r = r.clone();
                r.unit = traced_key(&r.unit).to_owned();
                r.invocation = 0;
                r
            })
            .collect();
        p.invocations = Vec::new();
        p
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn traced_keys() {
        assert_eq!(traced_key("c-0123"), "c-0123");
        assert_eq!(traced_key(&invocation_key("c-0123", 3)), "c-0123");
        assert_eq!(traced_key(&invocation_key("r-pkg-ab", 12)), "r-pkg-ab");
        assert_eq!(traced_key("d-a~"), "d-a~");
        assert_eq!(traced_key("d-a~x"), "d-a~x");
    }
}
