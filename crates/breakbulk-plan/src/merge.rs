//! One plan from the plans of several Cargo commands ("Several commands"
//! in `docs/src/explanation/internals/planner.md`).
//!
//! Each command's records become a plan of their own first, with the
//! command's own keys and edges. The first command's units keep their
//! keys. Every later command's units are taken dependencies first: a unit
//! whose body, with the keys its dependencies got, equals a unit already
//! in the plan under its key (or under that key with a command suffix) is
//! that unit; otherwise it is added, under its own key when that is free
//! and under [`invocation_key`] when not. Equal bodies are equal
//! derivations, so the plan keeps exactly one unit per derivation that
//! the commands share. A doctest is keyed by its package, so two commands
//! that test a package with other features have its doctest under two
//! keys too.
//!
//! A root is its command's: two commands can build the same one (two
//! variants whose plans are one derivation). That one variant's commands
//! build each root once is instantiation's to check, which knows which
//! commands are whose.

use std::collections::{BTreeMap, BTreeSet};

use breakbulk_format::{
    Invocation, Plan, Unit, UnitId, UnitKind, invocation_key, named_units, rename_units,
};

use crate::{Error, bail};

/// Merge the plans of commands with the selection and feature `args`
/// each. One plan is returned as it is.
pub fn merge(plans: Vec<Plan>, args: &[Vec<String>]) -> Result<Plan, Error> {
    assert_eq!(plans.len(), args.len());
    let mut plans = plans.into_iter();
    let Some(mut merged) = plans.next() else {
        bail!("no plan to merge");
    };
    if args.len() == 1 {
        return Ok(merged);
    }
    let header = |p: &Plan| {
        let mut h = p.clone();
        h.units.clear();
        h.roots.clear();
        h.packages.clear();
        h.variant.features.clear();
        h
    };
    let first = header(&merged);
    let mut invocations = vec![Invocation {
        args: args[0].clone(),
        units: merged.units.keys().cloned().collect(),
    }];
    for (i, plan) in plans.enumerate().map(|(i, p)| (i + 1, p)) {
        let at = || format!("invocation {i} (`{}`)", args[i].join(" "));
        if header(&plan) != first {
            bail!(
                "{} traced with other plan-wide facts than invocation 0 (`{}`): {}",
                at(),
                args[0].join(" "),
                differing_fields(&first, &header(&plan)).join(", ")
            );
        }
        let mut keys: BTreeMap<UnitId, UnitId> = BTreeMap::new();
        for id in dependencies_first(&plan.units) {
            // A run names itself (its own `buildDirRemap`), under the key
            // it gets.
            let keyed = |k: &str| {
                let mut u = plan.units[&id].clone();
                rename_units(&mut u, &mut |r| {
                    if *r == id {
                        k.to_owned()
                    } else {
                        keys[r].clone()
                    }
                });
                u
            };
            let same = std::iter::once(id.clone())
                .chain((1..i).map(|j| invocation_key(&id, j)))
                .find(|k| merged.units.get(k) == Some(&keyed(k)));
            let key = match same {
                Some(k) => k,
                None => {
                    let kind = plan.units[&id].kind();
                    let k = if !merged.units.contains_key(&id) {
                        id.clone()
                    } else if kind == UnitKind::Doc {
                        // Keyed by crate, not by Cargo's hash: two would be
                        // one directory of the docs.
                        bail!(
                            "{} has the doc unit {id}, which an earlier invocation has \
                             differently; a plan has one per documented crate",
                            at(),
                        );
                    } else {
                        invocation_key(&id, i)
                    };
                    merged.units.insert(k.clone(), keyed(&k));
                    k
                }
            };
            keys.insert(id, key);
        }
        for (id, facts) in plan.packages {
            match merged.packages.get_mut(&id) {
                Some(f) => {
                    f.dependencies.extend(facts.dependencies);
                }
                None => {
                    merged.packages.insert(id, facts);
                }
            }
        }
        for mut root in plan.roots {
            root.unit = keys[&root.unit].clone();
            root.invocation = i;
            merged.roots.insert(root);
        }
        merged.variant.features.extend(plan.variant.features);
        invocations.push(Invocation {
            args: args[i].clone(),
            units: keys.into_values().collect(),
        });
    }
    merged.invocations = invocations;
    merged.normalize();
    Ok(merged)
}

/// The keys of `units`, each after every unit it names.
fn dependencies_first(units: &BTreeMap<UnitId, Unit>) -> Vec<UnitId> {
    fn visit(
        id: &UnitId,
        units: &BTreeMap<UnitId, Unit>,
        done: &mut BTreeSet<UnitId>,
        out: &mut Vec<UnitId>,
    ) {
        if !done.insert(id.clone()) {
            return;
        }
        if let Some(u) = units.get(id) {
            for d in named_units(u) {
                visit(&d, units, done, out);
            }
            out.push(id.clone());
        }
    }
    let mut done = BTreeSet::new();
    let mut out = Vec::with_capacity(units.len());
    for id in units.keys() {
        visit(id, units, &mut done, &mut out);
    }
    out
}

/// The top-level fields in which two plan headers differ.
fn differing_fields(a: &Plan, b: &Plan) -> Vec<String> {
    let (a, b) = (
        serde_json::to_value(a).expect("plans serialize"),
        serde_json::to_value(b).expect("plans serialize"),
    );
    let (Some(a), Some(b)) = (a.as_object(), b.as_object()) else {
        return vec![];
    };
    a.keys()
        .chain(b.keys())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .filter(|k| a.get(*k) != b.get(*k))
        .cloned()
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use breakbulk_format::{ValidationOptions, validate};

    const APP: &str = "path+file:///build/skeleton/app#0.1.0";
    const TOOL: &str = "path+file:///build/skeleton/tool#0.1.0";
    const DEP: &str = "path+file:///build/skeleton/dep#0.1.0";

    fn compile(package: &str, name: &str, types: &str, extra: &str) -> String {
        format!(
            r#"{{ "kind": "compile", "package": "{package}",
              "crate": {{ "name": "{name}", "types": ["{types}"], "edition": "2021" }},
              "platform": "target", "program": ["rustc"], "args": [{extra}],
              "env": {{}}, "cwd": {{ "src": "{package}", "rel": "" }},
              "outputs": {{ {} }} }}"#,
            if types == "bin" {
                format!(r#""bin": ["{name}"]"#)
            } else {
                format!(r#""rmeta": ["lib{name}-1.rmeta"], "rlib": ["lib{name}-1.rlib"]"#)
            }
        )
    }

    fn plan(units: &[(&str, String)], root: Option<(&str, &str, &str)>) -> Plan {
        let units: Vec<String> = units
            .iter()
            .map(|(k, u)| format!(r#""{k}": {u}"#))
            .collect();
        let pkg = |id: &str, name: &str, kind: &str| {
            format!(
                r#""{id}": {{ "targets": [{{ "name": "{name}", "kind": ["{kind}"], "crateTypes": ["{kind}"] }}] }}"#
            )
        };
        let roots = root.map_or(String::new(), |(p, t, u)| {
            format!(r#"{{ "package": "{p}", "target": "{t}", "kind": "bin", "unit": "{u}", "test": false }}"#)
        });
        Plan::from_json(&format!(
            r#"{{ "version": 7, "kind": "build", "cargo": "1.99.0", "nightlyFeaturesAllowed": false,
              "rustc": "1.99.0", "host": "x86_64-unknown-linux-gnu",
              "dylibPath": {{ "var": "LD_LIBRARY_PATH", "sep": ":" }},
              "target": {{ "arg": "x86_64-unknown-linux-gnu", "shortName": "x86_64-unknown-linux-gnu",
                "debuginfo": {{ "splitDefault": "off", "artifacts": [] }} }},
              "variant": {{ "profile": "release", "features": [], "mode": "build" }},
              "skeletonRoot": "/build/skeleton", "remap": {{ "trimPaths": false }},
              "packages": {{ {}, {}, {} }},
              "units": {{ {} }},
              "roots": [{roots}] }}"#,
            pkg(APP, "app", "bin"),
            pkg(TOOL, "tool", "bin"),
            pkg(DEP, "dep", "lib"),
            units.join(", "),
        ))
        .unwrap()
    }

    fn uses(lib: &str) -> String {
        format!(
            r#"["--extern=dep=", {{ "out": "{lib}", "output": "rmeta", "file": "libdep-1.rmeta" }}]"#
        )
    }

    #[test]
    fn equal_units_are_one_and_others_get_the_invocation_suffix() {
        let a = plan(
            &[
                ("c-dep", compile(DEP, "dep", "lib", "")),
                ("c-app", compile(APP, "app", "bin", &uses("c-dep"))),
            ],
            Some((APP, "app", "c-app")),
        );
        // The same hash, another body: a selected package's units carry
        // `CARGO_PRIMARY_PACKAGE`, which Cargo does not hash.
        let b = plan(
            &[
                ("c-dep", compile(DEP, "dep", "lib", r#""--cfg", "other""#)),
                ("c-app", compile(APP, "app", "bin", &uses("c-dep"))),
                ("c-tool", compile(TOOL, "tool", "bin", &uses("c-dep"))),
            ],
            Some((TOOL, "tool", "c-tool")),
        );
        let args = vec![
            vec!["-p".to_owned(), "app".to_owned()],
            vec!["-p".to_owned(), "tool".to_owned()],
        ];
        let m = merge(vec![a.clone(), b.clone()], &args).unwrap();
        let keys: Vec<&str> = m.units.keys().map(String::as_str).collect();
        assert_eq!(keys, ["c-app", "c-app~1", "c-dep", "c-dep~1", "c-tool"]);
        assert_eq!(
            m.invocations[1].units.iter().collect::<Vec<_>>(),
            ["c-app~1", "c-dep~1", "c-tool"]
        );
        let tool = m.roots.iter().find(|r| r.target == "tool").unwrap();
        assert_eq!(tool.invocation, 1);
        validate(&m, &ValidationOptions::default()).unwrap();
        // Each command is its own plan again, with its own keys.
        let b1 = m.invocation_plan(1);
        assert_eq!(b1.units, b.units);
        assert_eq!(b1.roots, b.roots);
        assert_eq!(m.invocation_plan(0).units, a.units);
        // Some commands, with the plan's keys, and the keys they give
        // alone, in their order.
        let only1 = m.commands_plan(&[1].into());
        assert_eq!(
            only1.units.keys().collect::<Vec<_>>(),
            ["c-app~1", "c-dep~1", "c-tool"]
        );
        assert_eq!(only1.roots.len(), 1);
        let pairs = |order: &[usize]| {
            m.commands_keys(order)
                .into_iter()
                .map(|(a, b)| format!("{a}={b}"))
                .collect::<Vec<_>>()
        };
        assert_eq!(
            pairs(&[1]),
            ["c-app~1=c-app", "c-dep~1=c-dep", "c-tool=c-tool"]
        );
        assert_eq!(
            pairs(&[1, 0]),
            [
                "c-app=c-app~1",
                "c-app~1=c-app",
                "c-dep=c-dep~1",
                "c-dep~1=c-dep",
                "c-tool=c-tool"
            ]
        );
        assert_eq!(
            pairs(&[0, 1]),
            [
                "c-app=c-app",
                "c-app~1=c-app~1",
                "c-dep=c-dep",
                "c-dep~1=c-dep~1",
                "c-tool=c-tool"
            ]
        );

        // A root of two invocations is each invocation's.
        let m = merge(vec![a.clone(), a.clone()], &args).unwrap();
        assert_eq!(
            m.roots.iter().map(|r| r.invocation).collect::<Vec<_>>(),
            [0, 1]
        );
        validate(&m, &ValidationOptions::default()).unwrap();
        // Equal bodies: one unit each, in both lists.
        let mut a2 = a.clone();
        a2.roots.clear();
        let m = merge(vec![a.clone(), a2], &args).unwrap();
        assert_eq!(m.units.len(), 2);
        assert_eq!(m.invocations[0].units, m.invocations[1].units);
        validate(&m, &ValidationOptions::default()).unwrap();

        // One plan stays as it is.
        assert_eq!(merge(vec![a.clone()], &args[..1]).unwrap(), a);
    }

    #[test]
    fn a_run_that_names_itself() {
        let run = |v: &str| {
            format!(
                r#"{{ "kind": "run", "package": "{DEP}", "platform": "target",
                  "program": [[{{ "out": "c-script", "output": "bin" }}]],
                  "env": {{ "V": "{v}" }}, "cwd": {{ "src": "{DEP}", "rel": "" }},
                  "buildDirRemap": {{ "r-dep-1": "/cargo/build-dir/x" }} }}"#
            )
        };
        let with = |v: &str| {
            plan(
                &[
                    ("c-script", compile(DEP, "build_script_build", "bin", "")),
                    ("r-dep-1", run(v)),
                ],
                None,
            )
        };
        let args = vec![vec!["-p".to_owned(), "dep".to_owned()]; 3];
        let m = merge(vec![with("0"), with("1"), with("0")], &args).unwrap();
        let keys: Vec<&str> = m.units.keys().map(String::as_str).collect();
        assert_eq!(keys, ["c-script", "r-dep-1", "r-dep-1~1"]);
        assert_eq!(
            m.units["r-dep-1~1"]
                .build_dir_remap
                .keys()
                .collect::<Vec<_>>(),
            ["r-dep-1~1"]
        );
        assert!(m.invocations[2].units.contains("r-dep-1"));
        validate(&m, &ValidationOptions::default()).unwrap();
        assert_eq!(m.invocation_plan(1).units, with("1").units);
    }
}
