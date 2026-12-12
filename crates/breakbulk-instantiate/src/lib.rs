//! `breakbulk-instantiate`: turns `plan.json` into unit derivations.
//!
//! IFD mode writes `units.json` (see [`output`]): each unit's
//! complete derivation attributes, with every reference to another unit or
//! to an evaluation-time input left as a named reference for the Nix side
//! (`lib/instantiate.nix`) to substitute. Rendering itself is
//! [`breakbulk_format::render_unit`], driven by a resolver that emits
//! placeholder tokens; the rendered canonical JSON is then split at the
//! tokens. So the unit text Nix assembles is byte for byte what rendering
//! with the real paths gives, which is what dynamic-derivation mode will do.

pub mod dynamic;
pub mod inputs;
pub mod output;
pub mod shape;
pub mod test_spec;

use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::fmt;

use breakbulk_format::rendered::{
    DoctestConfig, DylibPath, Fallback, OutDirRemove, OutputRule, Removed, SourceView,
    package_name_version,
};
use breakbulk_format::{
    CargoTarget, DEBUG_OUTPUT, EnvLayer, Graph, LayerValue, Plan, PlanKind, Platform, Reference,
    Resolve, Root, RootKind, SrcRef, TargetDebuginfo, Unit, UnitBody, UnitId, ValidationOptions,
    derivation_output, render_docs, render_doctest, render_unit_in, to_canonical_json,
    unit_env_value, validate,
};

use inputs::{
    Overrides, PackageOverride, PlatformSpec, PredictedRoot, PredictedRoots, Sources, Toolchains,
};
use output::{Drv, PASS_AS_FILE_ABOVE, Part, RootOut, RootWhat, UNITS_VERSION, UnitsJson, Value};

/// The tool that is every compile and run unit's builder.
pub const TOOL_UNIT: &str = "breakbulk-unit";
/// The builder of doctest derivations.
pub const TOOL_DOCTEST: &str = "breakbulk-doctest";
/// The builder of a doc plan's docs derivation.
pub const TOOL_DOCS: &str = "breakbulk-docs";
/// The tool that is every root stub's builder: a bash executable.
pub const TOOL_SHELL: &str = "shell";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Error(pub String);

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

fn err<T>(msg: impl Into<String>) -> Result<T, Error> {
    Err(Error(msg.into()))
}

/// Everything instantiation reads.
#[derive(Clone, Debug)]
pub struct Inputs {
    pub plan: Plan,
    pub sources: Sources,
    pub toolchains: Toolchains,
    pub overrides: Overrides,
    /// `None`: take the plan's roots as they are.
    pub roots: Option<PredictedRoots>,
}

/// A reference a token stands for.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
enum Ref {
    /// `weak`: the path without its string context, for an output the unit
    /// reaches through its dependencies' manifests.
    Unit {
        unit: String,
        output: String,
        weak: bool,
    },
    Input {
        key: String,
        json: bool,
    },
}

/// Input keys, shared with `lib/instantiate.nix`.
pub mod keys {
    use breakbulk_format::Platform;

    pub fn platform(p: Platform) -> &'static str {
        match p {
            Platform::Host => "host",
            Platform::Target => "target",
        }
    }
    /// A workspace package's source view, by directory.
    pub fn src(dir: &str) -> String {
        format!("src:{dir}")
    }
    /// The wider source view of a workspace package's test units.
    pub fn test_src(dir: &str) -> String {
        format!("test-src:{dir}")
    }
    /// The view of one Cargo target's units (`target`: `<kind>/<name>`),
    /// from a package view key ([`src`] or [`test_src`]).
    pub fn of_target(view: &str, target: &str) -> String {
        format!("{view}#{target}")
    }
    /// The target of a build-script run's own view, from its script's
    /// target (`custom-build/<name>`).
    pub fn run_target(target: &str) -> String {
        format!("run/{target}")
    }
    /// Whether the prediction of the view with key `view` fell back to
    /// the unit's own view: `"true"` or `"false"`. Known only once the
    /// prediction has run (IFD mode's predicted views, dynamic-derivation
    /// mode's outer derivation), after units.json.
    pub fn fell_back(view: &str) -> String {
        format!("fell-back:{view}")
    }
    /// The identity of a package's doctest view, in place of a Cargo
    /// target's in [`of_target`].
    pub const DOCTEST_TARGET: &str = "doctest";
    /// A workspace member's tree of wrapper config files, by directory.
    pub fn wrapper_config(dir: &str) -> String {
        format!("wrapper-config:{dir}")
    }
    /// The `cargo` that answers `cargo metadata` for a workspace member's
    /// wrapped units, by directory.
    pub fn wrapper_cargo(dir: &str) -> String {
        format!("wrapper-cargo:{dir}")
    }
    /// A fetched crate's source, by package id.
    pub fn crate_src(id: &str) -> String {
        format!("crate:{id}")
    }
    /// The constant empty directory of `empty` references.
    pub const EMPTY_DIR: &str = "empty-dir";
    /// The table of build-script failure hints
    /// (`sysDefaults.buildScriptHints`), a JSON file.
    pub const BUILD_SCRIPT_HINTS: &str = "build-script-hints";
    pub fn tool(name: &str) -> String {
        format!("tool:{name}")
    }
    /// The base env capture of a platform.
    pub fn capture(p: Platform) -> String {
        format!("capture:{}", platform(p))
    }
    /// A toolchain spec env value.
    pub fn env(p: Platform, var: &str) -> String {
        format!("env:{}:{var}", platform(p))
    }
    /// A package override's env capture.
    pub fn override_capture(pkg: &str, p: Platform) -> String {
        format!("override:{pkg}:capture:{}", platform(p))
    }
    /// A package override's env value.
    pub fn override_env(pkg: &str, p: Platform, var: &str) -> String {
        format!("override:{pkg}:env:{}:{var}", platform(p))
    }
    /// The separator a toolchain spec's env variable appends with, empty
    /// when it replaces (`breakbulk_unit::env::LayerValue`).
    pub fn env_sep(p: Platform, var: &str) -> String {
        format!("envsep:{}:{var}", platform(p))
    }
    /// As [`env_sep`], for a package override's env variable.
    pub fn override_env_sep(pkg: &str, p: Platform, var: &str) -> String {
        format!("override:{pkg}:envsep:{}:{var}", platform(p))
    }
    /// One part of a package's doctest configuration (`part`, one of
    /// [`breakbulk_format::rendered::DoctestConfig::PARTS`]; the attributes
    /// of `testRuns.doctestConfig`), by package name.
    pub fn doctest(package: &str, part: &str) -> String {
        format!("doctest:{package}:{part}")
    }
}

/// The resolver: every path becomes a token naming a [`Ref`].
struct Tokens<'a> {
    inputs: &'a Inputs,
    prefix: &'a str,
    /// For a test unit (a `--test` compile or a doctest): its package,
    /// whose source view is the test view when there is one.
    test_package: Option<String>,
    /// The unit's package and Cargo target (`<kind>/<name>`, or
    /// [`keys::DOCTEST_TARGET`] for a doctest), whose own view, when there
    /// is one, stands in for the package's.
    target: Option<(String, String)>,
    /// Whether the unit is a build-script run.
    run: bool,
    refs: RefCell<Vec<Ref>>,
    index: RefCell<HashMap<Ref, usize>>,
}

impl<'a> Tokens<'a> {
    fn new(inputs: &'a Inputs, prefix: &'a str) -> Self {
        Tokens {
            inputs,
            prefix,
            test_package: None,
            target: None,
            run: false,
            refs: RefCell::default(),
            index: RefCell::default(),
        }
    }

    fn token(&self, r: Ref) -> String {
        let mut index = self.index.borrow_mut();
        let n = *index.entry(r.clone()).or_insert_with(|| {
            let mut refs = self.refs.borrow_mut();
            refs.push(r);
            refs.len() - 1
        });
        format!("{}{n}@", self.prefix)
    }

    fn input(&self, key: String) -> String {
        self.token(Ref::Input { key, json: false })
    }

    /// The key of the view that `package` (at `dir`) has for this unit:
    /// its test view for a test unit, else its normal one, and of either
    /// the unit's own Cargo target's view when the package has one.
    fn view_key(&self, package: &str, dir: &str) -> String {
        let sources = &self.inputs.sources;
        let (key, targets) = if self.test_package.as_deref() == Some(package)
            && sources.workspace_test.contains(dir)
        {
            (keys::test_src(dir), &sources.workspace_test_targets)
        } else {
            (keys::src(dir), &sources.workspace_targets)
        };
        let Some((p, t)) = &self.target else {
            return key;
        };
        let listed = |t: &str| p == package && targets.get(dir).is_some_and(|ts| ts.contains(t));
        // A build-script run's own view (its declared paths, when source
        // prediction narrows it), else the package's. Not its script's:
        // without `rerun-if-changed`, a run depends on every file of the
        // package, and a script may read any of them (a nested `cargo`
        // on its own package needs the other targets' roots).
        let run = keys::run_target(t);
        if self.run {
            if listed(&run) {
                keys::of_target(&key, &run)
            } else {
                key
            }
        } else if listed(t) {
            keys::of_target(&key, t)
        } else {
            key
        }
    }

    /// What the steps left out of the view `package` (at `dir`) has for
    /// this unit, and, marked `elsewhere`, of the package's view for its
    /// non-test units, when that is another.
    pub(crate) fn removed(&self, package: &str, dir: &str) -> Vec<Removed> {
        let own = self.view_key(package, dir);
        self.with_elsewhere(&own, dir, self.inputs.sources.removed.get(&own))
    }

    /// For a predicted view of `package`: whether its prediction fell
    /// back, and what the unit's own view left out, as [`Self::removed`].
    pub(crate) fn fallback(&self, package: &str, dir: &str) -> Option<Fallback> {
        let own = self.view_key(package, dir);
        let removed = self.inputs.sources.fallback_removed.get(&own)?;
        Some(Fallback {
            fell_back: self.input(keys::fell_back(&own)),
            removed: self.with_elsewhere(&own, dir, Some(removed)),
        })
    }

    /// `removed` (of the view `own`), and, marked `elsewhere`, what the
    /// view of the non-test units of the package at `dir` left out, when
    /// that is another.
    fn with_elsewhere(&self, own: &str, dir: &str, removed: Option<&Vec<Removed>>) -> Vec<Removed> {
        let src = keys::src(dir);
        let mut out = removed.cloned().unwrap_or_default();
        if own != src {
            let theirs = self.inputs.sources.removed.get(&src).into_iter().flatten();
            out.extend(theirs.map(|r| Removed {
                elsewhere: true,
                ..r.clone()
            }));
        }
        out
    }

    fn json_input(&self, key: String) -> String {
        self.token(Ref::Input { key, json: true })
    }

    fn unit(&self, unit: &str, output: &str) -> String {
        self.token(Ref::Unit {
            unit: unit.to_owned(),
            output: output.to_owned(),
            weak: false,
        })
    }

    /// The override that applies to a package, and its key.
    fn package_override(&self, id: &str) -> Option<(String, &'a PackageOverride)> {
        let packages = &self.inputs.overrides.packages;
        let (name, version) = package_name_version(id)?;
        [format!("{name}@{version}"), name.to_owned()]
            .into_iter()
            .find_map(|k| packages.get(&k).map(|o| (k, o)))
    }

    /// Split `text` at this resolver's tokens.
    fn split(&self, text: &str) -> Result<Vec<Part>, Error> {
        let mut parts = Vec::new();
        let mut rest = text;
        while let Some(i) = rest.find(self.prefix) {
            if i > 0 {
                parts.push(Part::Literal(rest[..i].to_owned()));
            }
            let after = &rest[i + self.prefix.len()..];
            let end = after
                .find('@')
                .ok_or_else(|| Error(format!("unterminated token in {text}")))?;
            let n: usize = after[..end]
                .parse()
                .map_err(|_| Error(format!("malformed token in {text}")))?;
            let r = self.refs.borrow().get(n).cloned();
            parts.push(match r {
                Some(Ref::Unit { unit, output, weak }) => Part::Unit { unit, output, weak },
                Some(Ref::Input { key, json }) => Part::Input { input: key, json },
                None => return err(format!("unknown token {n} in {text}")),
            });
            rest = &after[end + 1..];
        }
        if !rest.is_empty() {
            parts.push(Part::Literal(rest.to_owned()));
        }
        Ok(parts)
    }

    /// Replace every literal store path in `text` with a token for the tool
    /// it lies in (invariant 4 of the plan format).
    fn tokenize_store_paths(&self, unit: &str, text: &str) -> Result<String, Error> {
        let store = format!(
            "{}/",
            self.inputs.toolchains.store_dir.trim_end_matches('/')
        );
        let mut out = String::with_capacity(text.len());
        let mut rest = text;
        while let Some(i) = rest.find(&store) {
            out.push_str(&rest[..i]);
            let at = &rest[i..];
            let tool = self
                .inputs
                .toolchains
                .tools
                .iter()
                .filter(|(_, path)| {
                    let path = path.trim_end_matches('/');
                    at.starts_with(path)
                        && at[path.len()..]
                            .chars()
                            .next()
                            .is_none_or(|c| !is_store_name_char(c))
                })
                .max_by_key(|(_, path)| path.trim_end_matches('/').len());
            let Some((name, path)) = tool else {
                let len = store.len()
                    + at[store.len()..]
                        .find(|c: char| !is_store_name_char(c))
                        .unwrap_or(at.len() - store.len());
                return err(format!(
                    "unit {unit}: the store path {} is not a declared toolchain input \
                     (declared: {})",
                    &at[..len],
                    self.inputs
                        .toolchains
                        .tools
                        .iter()
                        .map(|(n, p)| format!("{n} = {p}"))
                        .collect::<Vec<_>>()
                        .join(", ")
                ));
            };
            out.push_str(&self.input(keys::tool(name)));
            rest = &at[path.trim_end_matches('/').len()..];
        }
        out.push_str(rest);
        Ok(out)
    }
}

fn is_store_name_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || "+-._?=".contains(c)
}

/// The directory, relative to the repository root, of a path package of
/// the plan: its id is `path+file://<skeletonRoot>/<dir>#…`.
pub fn workspace_dir<'p>(plan: &Plan, id: &'p str) -> Option<&'p str> {
    let url = id.strip_prefix("path+file://")?;
    let path = url.split(['#', '?']).next()?;
    let root = plan.skeleton_root.trim_end_matches('/');
    let rel = path.strip_prefix(root)?;
    if rel.is_empty() {
        Some("")
    } else {
        rel.strip_prefix('/').map(|r| r.trim_end_matches('/'))
    }
}

impl Resolve for Tokens<'_> {
    type Error = Error;

    fn reference(&self, r: &Reference) -> Result<String, Error> {
        let (base, rel) = match r {
            Reference::Src(s) => {
                let plan = &self.inputs.plan;
                let Some(dir) = workspace_dir(plan, &s.src) else {
                    return err(format!(
                        "{} is not a path package under the skeleton root {}",
                        s.src, plan.skeleton_root
                    ));
                };
                if !self.inputs.sources.workspace.contains(dir) {
                    return err(format!(
                        "no source view for the package {} (directory `{dir}`)",
                        s.src
                    ));
                }
                (self.input(self.view_key(&s.src, dir)), s.rel.as_str())
            }
            Reference::CrateSrc(s) => {
                if !self.inputs.sources.crates.contains(&s.crate_src) {
                    return err(format!("no fetched source for {}", s.crate_src));
                }
                (self.input(keys::crate_src(&s.crate_src)), s.rel.as_str())
            }
            Reference::Empty(e) => (self.input(keys::EMPTY_DIR.into()), e.rel.as_str()),
            Reference::Out(o) => {
                let output = match self.inputs.plan.units.get(&o.out) {
                    Some(Unit::Run(_)) => "out",
                    Some(Unit::Compile(_)) => derivation_output(&o.output),
                    Some(_) | None => return err(format!("reference to unknown unit {}", o.out)),
                };
                (self.unit(&o.out, output), o.file.as_deref().unwrap_or(""))
            }
        };
        Ok(if rel.is_empty() {
            base
        } else {
            format!("{base}/{rel}")
        })
    }

    fn flags(&self, run: &UnitId) -> Result<String, Error> {
        Ok(self.unit(run, "flags"))
    }

    fn weak_flags(&self, run: &UnitId) -> Result<String, Error> {
        Ok(self.token(Ref::Unit {
            unit: run.clone(),
            output: "flags".into(),
            weak: true,
        }))
    }

    fn remap_name(&self, base: &Reference) -> Result<String, Error> {
        Ok(match base {
            // Source views are rooted at the repository root, so this keeps
            // each path as it is relative to the repository root.
            Reference::Src(_) => ".".into(),
            Reference::CrateSrc(s) => match package_name_version(&s.crate_src) {
                Some((name, version)) => format!("{name}-{version}"),
                None => return err(format!("cannot name the crate source {}", s.crate_src)),
            },
            Reference::Out(o) => {
                format!("/breakbulk/build/{}", breakbulk_format::traced_key(&o.out))
            }
            Reference::Empty(_) => return err("the empty directory is not remapped"),
        })
    }

    fn keep_source_paths(&self) -> bool {
        self.inputs.toolchains.keep_source_paths
    }

    fn side_files(&self, unit: &Unit) -> Vec<OutputRule> {
        let wrapped = ["rustc-wrapper", "rustc-workspace-wrapper"]
            .iter()
            .filter_map(|t| self.inputs.toolchains.tools.get(*t))
            .any(|w| runs_program(unit, w));
        if wrapped {
            self.inputs.toolchains.side_files.clone()
        } else {
            Vec::new()
        }
    }

    fn remap_scope(&self, _id: &UnitId, unit: &Unit) -> Option<String> {
        let t = &self.inputs.toolchains;
        if !t.capabilities.remap_path_scope {
            return None;
        }
        let s = &t.remap_scope;
        if unit.test {
            s.test.clone()
        } else {
            match unit.platform {
                Platform::Target => s.target.clone(),
                Platform::Host => s.host.clone(),
            }
        }
    }

    fn env_capture(&self, _id: &UnitId, unit: &Unit) -> Result<Option<String>, Error> {
        let p = platform(unit);
        if let Some((key, o)) = self.package_override(unit.package())
            && o.platform(p).env_capture
        {
            return Ok(Some(self.input(keys::override_capture(&key, p))));
        }
        Ok(self
            .inputs
            .toolchains
            .platform(p)
            .env_capture
            .then(|| self.input(keys::capture(p))))
    }

    fn link_captures(
        &self,
        _id: &UnitId,
        unit: &Unit,
        packages: &BTreeSet<String>,
    ) -> Result<Vec<String>, Error> {
        let p = unit.platform;
        // The unit's own capture is layer 2 already. An override without a
        // capture of its own (no inputs) gives the base capture, which the
        // unit has too.
        let own = self.package_override(&unit.package).map(|(k, _)| k);
        let chosen: BTreeSet<String> = packages
            .iter()
            .filter_map(|id| self.package_override(id))
            .filter(|(k, o)| o.platform(p).env_capture && Some(k) != own.as_ref())
            .map(|(k, _)| k)
            .collect();
        Ok(chosen
            .into_iter()
            .map(|k| self.input(keys::override_capture(&k, p)))
            .collect())
    }

    fn env_overlay(&self, _id: &UnitId, unit: &Unit) -> Result<Vec<EnvLayer>, Error> {
        let p = platform(unit);
        let layer =
            |spec: &PlatformSpec, value: &dyn Fn(&str) -> String, sep: &dyn Fn(&str) -> String| {
                spec.env
                    .iter()
                    .map(|v| {
                        let l = LayerValue {
                            value: self.json_input(value(v)),
                            sep: self.json_input(sep(v)),
                        };
                        (v.clone(), l)
                    })
                    .collect::<EnvLayer>()
            };
        let mut layers = vec![layer(
            self.inputs.toolchains.platform(p),
            &|v| keys::env(p, v),
            &|v| keys::env_sep(p, v),
        )];
        if let Some((key, o)) = self.package_override(unit.package()) {
            layers.push(layer(
                o.platform(p),
                &|v| keys::override_env(&key, p, v),
                &|v| keys::override_env_sep(&key, p, v),
            ));
        }
        layers.retain(|l| !l.is_empty());
        Ok(layers)
    }

    fn out_dir_remove(&self, _id: &UnitId, unit: &Unit) -> Vec<OutDirRemove> {
        self.package_override(unit.package())
            .map(|(_, o)| o.out_dir_remove.clone())
            .unwrap_or_default()
    }

    fn wrapper_env(&self, _id: &UnitId, unit: &Unit) -> Result<Vec<(String, String)>, Error> {
        let Some(wrapper) = self.inputs.toolchains.tools.get("rustc-workspace-wrapper") else {
            return Ok(Vec::new());
        };
        if !runs_program(unit, wrapper) {
            return Ok(Vec::new());
        }
        let Some(dir) = workspace_dir(&self.inputs.plan, &unit.package) else {
            return Ok(Vec::new());
        };
        let sources = &self.inputs.sources;
        let mut env = Vec::new();
        if let Some(var) = &self.inputs.toolchains.wrapper_config_var
            && sources.wrapper_config.contains(dir)
        {
            let tree = self.input(keys::wrapper_config(dir));
            env.push((
                var.clone(),
                if dir.is_empty() {
                    tree
                } else {
                    format!("{tree}/{dir}")
                },
            ));
        }
        if sources.wrapper_cargo.contains(dir) {
            let cargo = self.input(keys::wrapper_cargo(dir));
            env.push(("CARGO".into(), format!("{cargo}/bin/cargo")));
        }
        Ok(env)
    }

    fn dylib_path(&self) -> Option<DylibPath> {
        Some(self.inputs.plan.dylib_path.clone())
    }

    fn build_script_hints(&self) -> Result<Option<String>, Error> {
        Ok(self
            .inputs
            .toolchains
            .build_script_hints
            .then(|| self.input(keys::BUILD_SCRIPT_HINTS.into())))
    }

    fn doctest_config(&self, _id: &UnitId, unit: &Unit) -> Result<DoctestConfig, Error> {
        let name = package_name_version(unit.package()).map_or(unit.package(), |(n, _)| n);
        let mut c = DoctestConfig::default();
        for part in DoctestConfig::PARTS {
            *c.part_mut(part) = self.json_input(keys::doctest(name, part));
        }
        Ok(c)
    }

    fn source_view(&self, _id: &UnitId, unit: &Unit) -> Result<Option<SourceView>, Error> {
        let Some(dir) = workspace_dir(&self.inputs.plan, unit.package()) else {
            return Ok(None);
        };
        if !self.inputs.sources.workspace.contains(dir) {
            return Ok(None);
        }
        let root = self.reference(&Reference::Src(SrcRef {
            src: unit.package().to_owned(),
            rel: String::new(),
        }))?;
        Ok(Some(SourceView {
            root,
            package_dir: dir.to_owned(),
            removed: self.removed(unit.package(), dir),
            fallback: self.fallback(unit.package(), dir),
        }))
    }
}

fn platform(unit: &Unit) -> Platform {
    unit.platform
}

/// Whether `program` (a tool's store path) is in the unit's program
/// chain: the chain is compared by path, as a variant's two wrappers
/// make chains of the same length.
fn runs_program(unit: &UnitBody, program: &str) -> bool {
    unit.program
        .iter()
        .any(|p| matches!(p, breakbulk_format::Text::Literal(s) if s.as_str() == program))
}

/// A token prefix that occurs nowhere in the inputs, so that every
/// occurrence in rendered text is a token. `@bb0:` in practice.
fn token_prefix(inputs: &Inputs) -> String {
    let mut hay = inputs.plan.to_canonical_json();
    for s in inputs
        .sources
        .workspace
        .iter()
        .chain(&inputs.sources.crates)
        .chain(inputs.toolchains.tools.keys())
        .chain(inputs.toolchains.tools.values())
        .chain(inputs.toolchains.host.env.iter())
        .chain(inputs.toolchains.target.env.iter())
        .chain(inputs.overrides.packages.keys())
        .chain(
            inputs
                .overrides
                .packages
                .values()
                .flat_map(|o| o.host.env.iter().chain(&o.target.env)),
        )
    {
        hay.push('\n');
        hay.push_str(s);
    }
    (0u64..)
        .map(|k| format!("@bb{k}"))
        .find(|p| !hay.contains(p.as_str()))
        .map(|p| format!("{p}:"))
        .expect("some prefix is unused")
}

/// A valid store path name: Nix allows `[A-Za-z0-9+-._?=]`, not starting
/// with `.`, at most 211 characters.
fn store_name(s: &str) -> String {
    let mut n: String = s
        .chars()
        .map(|c| if is_store_name_char(c) { c } else { '_' })
        .collect();
    while n.starts_with('.') {
        n.replace_range(..1, "_");
    }
    n.truncate(211);
    n
}

/// A unit derivation's name:
/// `<package>-<version>-<kind>[-<crate>][-host][-<profile>]` (the
/// reference is `docs/src/reference/derivation-names.md`):
///
/// - `<kind>`: `lib`, `bin`, `test` (any test unit: harnesses, unharnessed
///   tests and benches, examples), `build-script`, `build-run`, `doctest`
///   or `doc`;
/// - `-<crate>` for a bin, test or doc unit whose crate is not named after
///   the package (`app-0.1.0-bin-admin_cli`);
/// - `-host` for a host-platform unit (`serde_derive-1.0.219-lib-host`);
/// - `-<profile>` for a build-script run whose `PROFILE` is not `release`,
///   the profile of a default variant (`ring-0.17.14-build-run-debug`).
///
/// It reads the unit only, never the plan: a unit several plans share (a
/// host unit of every target, a run of `release` and of a custom profile
/// that inherits it) is one derivation with one name. So the profile is
/// the run's `PROFILE`, not the variant's profile, and compiles have none:
/// Cargo names the profile in no compile.
pub fn unit_name(id: &str, unit: &Unit) -> String {
    let (pkg, version) = package_name_version(unit.package()).unwrap_or((id, "0"));
    let krate = &unit.krate().name;
    let kind = match unit {
        Unit::Run(_) => "build-run",
        Unit::Doctest(_) => "doctest",
        Unit::Doc(_) => "doc",
        Unit::Compile(_) if krate.starts_with("build_script_") => "build-script",
        Unit::Compile(c) if c.test => "test",
        Unit::Compile(c) if c.krate().types.iter().any(|t| t == "bin") => "bin",
        Unit::Compile(_) => "lib",
    };
    let mut name = format!("{pkg}-{version}-{kind}");
    if matches!(kind, "bin" | "test" | "doc") && *krate != pkg.replace('-', "_") {
        name.push('-');
        name.push_str(krate);
    }
    if unit.platform == Platform::Host {
        name.push_str("-host");
    }
    if let Unit::Run(r) = unit
        && let Some(breakbulk_format::Text::Literal(profile)) = r.env.get("PROFILE")
        && profile != "release"
    {
        name.push('-');
        name.push_str(profile);
    }
    store_name(&name)
}

/// A unit derivation's outputs: sorted, then `debug` last, so that it is
/// never the default (first) output. `debuginfo` is the plan's
/// ([`breakbulk_format::PlanTarget::debuginfo`]).
pub fn unit_outputs(unit: &Unit, debuginfo: &TargetDebuginfo) -> Vec<String> {
    match unit {
        Unit::Compile(c) => c
            .outputs
            .keys()
            .map(|o| derivation_output(o).to_owned())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .chain(
                c.has_debug_output(debuginfo)
                    .then(|| DEBUG_OUTPUT.to_owned()),
            )
            .collect(),
        Unit::Run(_) => vec!["flags".into(), "out".into()],
        Unit::Doctest(_) | Unit::Doc(_) => vec!["out".into()],
    }
}

/// The Cargo target a unit belongs to: a compile's own, a build-script
/// run's script's.
fn unit_target<'p>(plan: &'p Plan, unit: &'p Unit) -> Option<&'p CargoTarget> {
    match unit {
        Unit::Compile(c) => c.cargo_target.as_ref(),
        Unit::Run(r) => match r.script().map(|o| plan.units.get(&o.out)) {
            Some(Some(Unit::Compile(c))) => c.cargo_target.as_ref(),
            _ => None,
        },
        Unit::Doctest(_) | Unit::Doc(_) => None,
    }
}

fn instantiate_unit(
    inputs: &Inputs,
    graph: &Graph,
    prefix: &str,
    id: &UnitId,
) -> Result<Drv, Error> {
    let unit = &inputs.plan.units[id];
    let mut tokens = Tokens::new(inputs, prefix);
    if let Unit::Compile(c) = unit
        && c.test
    {
        tokens.test_package = Some(c.package.clone());
    }
    tokens.target = unit_target(&inputs.plan, unit).map(|t| (unit.package().to_owned(), t.key()));
    tokens.run = matches!(unit, Unit::Run(_));
    let rendered =
        render_unit_in(graph, id, &tokens).map_err(|e| Error(format!("unit {id}: {e}")))?;
    let text = unit_env_value(&rendered).map_err(|e| Error(format!("unit {id}: {e}")))?;
    let text = tokens.tokenize_store_paths(id, &text)?;
    unit_drv(
        inputs,
        &tokens,
        TOOL_UNIT,
        Value::String(unit_name(id, unit)),
        Value::Strings(unit_outputs(unit, &inputs.plan.target.debuginfo)),
        &text,
    )
}

/// A derivation that `tool` (one of the unit builders) builds from
/// `text`, its rendered `BREAKBULK_UNIT`.
fn unit_drv(
    inputs: &Inputs,
    tokens: &Tokens,
    tool: &str,
    name: Value,
    outputs: Value,
    text: &str,
) -> Result<Drv, Error> {
    drv(
        inputs,
        tokens,
        tool,
        name,
        outputs,
        [(
            "BREAKBULK_UNIT".into(),
            Value::Parts {
                parts: tokens.split(text)?,
            },
        )],
    )
}

/// Every derivation's attributes: `name`, `builder` (the tool `tool`),
/// `system` (the planner's), `outputs`, and `attrs`.
pub(crate) fn drv(
    inputs: &Inputs,
    tokens: &Tokens,
    tool: &str,
    name: Value,
    outputs: Value,
    attrs: impl IntoIterator<Item = (String, Value)>,
) -> Result<Drv, Error> {
    if !inputs.toolchains.tools.contains_key(tool) {
        return err(format!("toolchains.json: the tool `{tool}` is missing"));
    }
    let builder = tokens.input(keys::tool(tool));
    let mut all = BTreeMap::from([
        ("name".into(), name),
        (
            "builder".into(),
            Value::Parts {
                parts: tokens.split(&builder)?,
            },
        ),
        (
            "system".into(),
            Value::String(inputs.toolchains.system.clone()),
        ),
        ("outputs".into(), outputs),
    ]);
    all.extend(attrs);
    Ok(Drv { attrs: all })
}

/// A derivation that runs `script` with bash (the `shell` tool), with
/// `attrs`.
pub(crate) fn shell_drv(
    inputs: &Inputs,
    tokens: &Tokens,
    name: String,
    script: &str,
    attrs: impl IntoIterator<Item = (String, Value)>,
) -> Result<Drv, Error> {
    drv(
        inputs,
        tokens,
        TOOL_SHELL,
        Value::String(name),
        Value::Strings(vec!["out".into()]),
        std::iter::once((
            "args".into(),
            Value::Strings(vec!["-c".into(), shell_script(script)]),
        ))
        .chain(attrs),
    )
}

/// `script` ending with a builtin. bash runs the last command of `-c` in
/// its own place, GNU coreutils close stdout and stderr just before they
/// exit, and the Nix daemon takes that EOF for the end of the build and
/// SIGKILLs a builder that has not exited yet (NixOS/nix#2176).
fn shell_script(script: &str) -> String {
    format!("{script}\nexit $?")
}

/// A doctest's derivation: `breakbulk-doctest` over the rendered
/// doctest, named by [`unit_name`], with the one output `out`
/// (the log).
fn instantiate_doctest(inputs: &Inputs, prefix: &str, id: &str) -> Result<Drv, Error> {
    let d = &inputs.plan.units[id];
    let mut tokens = Tokens::new(inputs, prefix);
    tokens.test_package = Some(d.package.clone());
    tokens.target = Some((d.package.clone(), keys::DOCTEST_TARGET.into()));
    let rendered = render_doctest(&inputs.plan, id, &tokens)
        .map_err(|e| Error(format!("doctest {id}: {e}")))?;
    let text = to_canonical_json(&rendered).map_err(|e| Error(format!("doctest {id}: {e}")))?;
    let text = tokens.tokenize_store_paths(id, &text)?;
    unit_drv(
        inputs,
        &tokens,
        TOOL_DOCTEST,
        Value::String(unit_name(id, d)),
        Value::Strings(vec!["out".into()]),
        &text,
    )
}

/// A doc plan's docs derivation: `breakbulk-docs` over its rendered
/// rustdoc commands, named `<target>-doc` after Cargo's `target/<triple>/doc`
/// (a target spec file by its stem), with the one output `out`.
fn instantiate_docs(inputs: &Inputs, prefix: &str) -> Result<Drv, Error> {
    let tokens = Tokens::new(inputs, prefix);
    let rendered = render_docs(&inputs.plan, &tokens).map_err(|e| Error(format!("docs: {e}")))?;
    let text = to_canonical_json(&rendered).map_err(|e| Error(format!("docs: {e}")))?;
    let text = tokens.tokenize_store_paths("docs", &text)?;
    let stem = &inputs.plan.target.short_name;
    unit_drv(
        inputs,
        &tokens,
        TOOL_DOCS,
        Value::String(store_name(&format!("{stem}-doc"))),
        Value::Strings(vec!["out".into()]),
        &text,
    )
}

/// How a root is matched between the plan and the prediction.
type RootKey = (String, RootKind, String, bool);

fn kind_str(k: RootKind) -> String {
    match serde_json::to_value(k) {
        Ok(serde_json::Value::String(s)) => s,
        _ => unreachable!("root kinds serialize as strings"),
    }
}

/// A root's name: `<package>/<kind>/<target>`, with `-test` added to the kind
/// of test roots other than test targets (`app/bin-test/app`).
pub fn root_name(package: &str, kind: RootKind, target: &str, test: bool) -> String {
    let mut k = kind_str(kind);
    if test && kind != RootKind::Test {
        k.push_str("-test");
    }
    format!("{package}/{k}/{target}")
}

fn describe_key((package, kind, target, test): &RootKey) -> String {
    root_name(package, *kind, target, *test)
}

fn plan_root_key(r: &Root) -> RootKey {
    let package = package_name_version(&r.package)
        .map_or(r.package.as_str(), |(n, _)| n)
        .to_owned();
    (package, r.kind, r.target.clone(), r.test)
}

fn root_output(plan: &Plan, r: &Root) -> Result<String, Error> {
    let Some(unit) = plan.units.get(&r.unit) else {
        return err(format!("root {} names unknown unit {}", r.target, r.unit));
    };
    let outs = unit_outputs(unit, &plan.target.debuginfo);
    outs.iter()
        .find(|o| *o == "out")
        .or(outs.first())
        .cloned()
        .ok_or_else(|| Error(format!("root unit {} has no outputs", r.unit)))
}

fn stub(inputs: &Inputs, prefix: &str, p: &PredictedRoot, variant: &str) -> Result<RootOut, Error> {
    let why = match &p.required_features {
        Some(f) if !f.is_empty() => format!("required features `[{}]` not enabled", f.join(", ")),
        _ => "Cargo did not select it".into(),
    };
    let reason = if p.test {
        format!(
            "`{}` was skipped: not built by Cargo in variant `{variant}`: {why}",
            p.target
        )
    } else {
        format!(
            "`{}` was not built by Cargo in variant `{variant}`: {why}",
            p.target
        )
    };
    let script = if p.test {
        r#"printf 'skipped: %s\n' "$message"; printf '%s\n' "$message" > "$out""#
    } else {
        r#"printf 'error: %s\n' "$message" >&2; exit 1"#
    };
    let tokens = Tokens::new(inputs, prefix);
    let stub = shell_drv(
        inputs,
        &tokens,
        store_name(&format!(
            "{}-{}-{}-{}",
            p.package,
            kind_str(p.kind),
            p.target,
            if p.test { "skipped" } else { "not-built" }
        )),
        script,
        [("message".into(), Value::String(reason.clone()))],
    )?;
    Ok(RootOut {
        package: p.package.clone(),
        target: p.target.clone(),
        kind: p.kind,
        test: p.test,
        platform: p.platform,
        what: RootWhat::Stub { reason, stub },
        build_script_runs: Vec::new(),
        debug_units: Vec::new(),
        key: String::new(),
        invocation: 0,
    })
}

fn instantiate_roots(inputs: &Inputs, prefix: &str) -> Result<BTreeMap<String, RootOut>, Error> {
    let plan = &inputs.plan;
    let mut planned: BTreeMap<RootKey, &Root> = BTreeMap::new();
    for r in &plan.roots {
        if planned.insert(plan_root_key(r), r).is_some() {
            return err(format!(
                "the plan has the root {} twice",
                describe_key(&plan_root_key(r))
            ));
        }
    }
    let from_plan = |key: &RootKey, r: &Root| -> Result<RootOut, Error> {
        let unit = plan
            .units
            .get(&r.unit)
            .ok_or_else(|| Error(format!("the root unit {} is not in the plan", r.unit)))?;
        Ok(RootOut {
            package: key.0.clone(),
            target: key.2.clone(),
            kind: key.1,
            test: key.3,
            platform: platform(unit),
            what: RootWhat::Unit {
                unit: r.unit.clone(),
                output: root_output(plan, r)?,
            },
            build_script_runs: if key.3 {
                Vec::new()
            } else {
                breakbulk_format::deps::target_runs_below(plan, &r.unit)
                    .into_iter()
                    .collect()
            },
            debug_units: if key.3 {
                Vec::new()
            } else {
                breakbulk_format::deps::debug_units_below(plan, &r.unit)
                    .into_iter()
                    .collect()
            },
            key: r.unit.clone(),
            invocation: r.invocation,
        })
    };
    let mut out = BTreeMap::new();
    let Some(predicted) = &inputs.roots else {
        for (key, r) in &planned {
            out.insert(describe_key(key), from_plan(key, r)?);
        }
        return Ok(out);
    };
    let mut want: BTreeMap<RootKey, &PredictedRoot> = BTreeMap::new();
    for p in &predicted.roots {
        let key = (p.package.clone(), p.kind, p.target.clone(), p.test);
        if want.insert(key.clone(), p).is_some() {
            return err(format!(
                "the root {} is predicted twice",
                describe_key(&key)
            ));
        }
    }
    let unpredicted: Vec<&RootKey> = planned.keys().filter(|k| !want.contains_key(*k)).collect();
    if !unpredicted.is_empty() {
        let list = |keys: &mut dyn Iterator<Item = &RootKey>| {
            keys.map(describe_key).collect::<Vec<_>>().join(", ")
        };
        return err(format!(
            "the plan has roots that were not predicted: {}. This is a bug in breakbulk's \
             target discovery; list the plan roots in the workspace's `roots` option \
             (`roots.build`, `.test` or `.bench`, for this plan's kind) to work around it.\n  \
             plan roots:      {}\n  predicted roots: {}",
            list(&mut unpredicted.into_iter()),
            list(&mut planned.keys()),
            list(&mut want.keys()),
        ));
    }
    for (key, p) in &want {
        let root = match planned.get(key) {
            Some(r) => from_plan(key, r)?,
            None => stub(inputs, prefix, p, &predicted.variant)?,
        };
        if root.platform != p.platform {
            return err(format!(
                "the root {} is planned for the {} platform, but was predicted for the {} \
                 platform. This is a bug in breakbulk's target discovery; list the root with \
                 its platform in the workspace's `roots` option to work around it.",
                describe_key(key),
                keys::platform(root.platform),
                keys::platform(p.platform),
            ));
        }
        out.insert(describe_key(key), root);
    }
    Ok(out)
}

/// Check the plan and the inputs before rendering anything.
fn check(inputs: &Inputs) -> Result<(), Error> {
    validate(&inputs.plan, &ValidationOptions::default()).map_err(|errs| {
        Error(
            errs.iter()
                .map(|e| e.to_string())
                .collect::<Vec<_>>()
                .join("\n"),
        )
    })?;
    for t in [TOOL_UNIT, TOOL_SHELL] {
        if !inputs.toolchains.tools.contains_key(t) {
            return err(format!("toolchains.json: the tool `{t}` is missing"));
        }
    }
    Ok(())
}

/// IFD mode: the content of `units.json`.
pub fn instantiate(inputs: &Inputs) -> Result<UnitsJson, Error> {
    let mut units = render(inputs)?;
    let prefix = token_prefix(inputs);
    units.roots = instantiate_roots(inputs, &prefix)?;
    Ok(units)
}

/// Every unit, doctest and docs derivation of the plan, without roots.
fn render(inputs: &Inputs) -> Result<UnitsJson, Error> {
    check(inputs)?;
    let prefix = token_prefix(inputs);
    let graph = Graph::new(&inputs.plan);
    let mut units = BTreeMap::new();
    let mut errors = Vec::new();
    for (id, _) in inputs
        .plan
        .units
        .iter()
        .filter(|(_, u)| u.is_compile() || u.is_run())
    {
        match instantiate_unit(inputs, &graph, &prefix, id) {
            Ok(d) => {
                units.insert(id.clone(), d);
            }
            Err(e) => errors.push(e.0),
        }
    }
    let mut doctests = BTreeMap::new();
    for (id, _) in inputs
        .plan
        .units
        .iter()
        .filter(|(_, u)| matches!(u, Unit::Doctest(_)))
    {
        match instantiate_doctest(inputs, &prefix, id) {
            Ok(d) => {
                doctests.insert(id.clone(), d);
            }
            Err(e) => errors.push(e.0),
        }
    }
    // A doc plan always has its docs derivation, even with nothing to
    // document (an empty folder), so that it can be named before planning.
    let docs = if inputs.plan.kind == PlanKind::Doc {
        match instantiate_docs(inputs, &prefix) {
            Ok(d) => Some(d),
            Err(e) => {
                errors.push(e.0);
                None
            }
        }
    } else {
        None
    };
    if !errors.is_empty() {
        return err(errors.join("\n"));
    }
    Ok(UnitsJson {
        version: UNITS_VERSION,
        pass_as_file_above: PASS_AS_FILE_ABOVE,
        units,
        roots: BTreeMap::new(),
        doctests,
        docs,
        nodes: BTreeMap::new(),
        wrappers: BTreeMap::new(),
        members: BTreeMap::new(),
    })
}

/// The one member of an instantiation that is a single variant's: every
/// command, `roots` (None: the plan's as they are) and `outer` (None: no
/// wrappers).
pub fn members_of(
    roots: Option<PredictedRoots>,
    outer: Option<shape::Outer>,
) -> Vec<shape::Member> {
    vec![shape::Member {
        id: String::new(),
        invocations: None,
        roots,
        outer,
    }]
}

/// IFD mode with `--members`: `units.json` of a plan whose commands are
/// several variants', and the wrappers of every member that has an
/// outer.json. Units are rendered once; each member's roots, doctests,
/// stubs and plan-wide wrappers are made from its own commands
/// ([`Plan::commands_plan`]), so they are what a plan of those commands
/// alone gives, the root unit's key in `breakbulk-root.json` included
/// ([`Plan::commands_keys`]). A member with an id has its roots and
/// nodes under `<id>:`.
pub fn instantiate_members(
    inputs: &Inputs,
    members: &[shape::Member],
) -> Result<(UnitsJson, shape::Shape), Error> {
    let mut units = render(inputs)?;
    let mut all = shape::Shape::default();
    let mut outputs: BTreeMap<String, String> = BTreeMap::new();
    let mut ids = BTreeSet::new();
    for m in members {
        if !ids.insert(m.id.as_str()) || (m.id.is_empty() && members.len() > 1) {
            return err(format!(
                "the members' ids must differ, and be set when there are several (`{}`)",
                m.id
            ));
        }
        let at = |e: Error| {
            if m.id.is_empty() {
                e
            } else {
                Error(format!("variant `{}`: {e}", m.id))
            }
        };
        let (plan, keys) = match &m.invocations {
            None => (
                inputs.plan.clone(),
                inputs
                    .plan
                    .units
                    .keys()
                    .map(|k| (k.clone(), k.clone()))
                    .collect(),
            ),
            Some(c) => (
                inputs.plan.commands_plan(&c.iter().copied().collect()),
                inputs.plan.commands_keys(c),
            ),
        };
        let mi = Inputs {
            plan,
            sources: inputs.sources.clone(),
            toolchains: inputs.toolchains.clone(),
            overrides: inputs.overrides.clone(),
            roots: m.roots.clone(),
        };
        let mut share = UnitsJson {
            roots: instantiate_roots(&mi, &token_prefix(&mi)).map_err(at)?,
            docs: units.docs.clone(),
            ..UnitsJson::default()
        };
        for r in share.roots.values_mut() {
            if let RootWhat::Unit { unit, .. } = &r.what {
                r.key = keys.get(unit).cloned().unwrap_or_else(|| unit.clone());
            }
        }
        for (id, d) in units
            .doctests
            .iter()
            .filter(|(id, _)| mi.plan.units.contains_key(*id))
        {
            if share
                .doctests
                .insert(breakbulk_format::traced_key(id).to_owned(), d.clone())
                .is_some()
            {
                return Err(at(Error(format!(
                    "two of its commands have the doctest {}; select each package in one",
                    breakbulk_format::traced_key(id)
                ))));
            }
        }
        if let Some(outer) = &m.outer {
            let nodes = if m.id.is_empty() {
                String::new()
            } else {
                format!("{}:", m.id)
            };
            let s = shape::shape_of(&mi, &share, outer, &nodes).map_err(at)?;
            for (_, _, o) in &s.wrappers {
                if let Some(other) = outputs.insert(o.clone(), m.id.clone()) {
                    return err(format!(
                        "the members `{other}` and `{}` have the output {o}",
                        m.id
                    ));
                }
            }
            all.nodes.extend(s.nodes);
            all.wrappers.extend(s.wrappers);
        }
        if m.id.is_empty() {
            units.roots.extend(share.roots);
        } else {
            units.roots.extend(
                share
                    .roots
                    .into_iter()
                    .map(|(n, r)| (format!("{}:{n}", m.id), r)),
            );
            units.members.insert(
                m.id.clone(),
                keys.into_iter()
                    .filter(|(id, _)| units.units.contains_key(id))
                    .map(|(id, k)| (k, id))
                    .collect(),
            );
        }
    }
    Ok((units, all))
}

/// `units.json` as canonical JSON.
pub fn to_json(units: &UnitsJson) -> String {
    to_canonical_json(units).expect("units.json has no floats")
}

#[cfg(test)]
mod tests;
