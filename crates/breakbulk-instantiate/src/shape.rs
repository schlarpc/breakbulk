//! The shape of a root, the same in both delivery modes. Because Nix
//! requires an output a dynamic derivation submits to be named
//! `<outer name>-<output name>` (spike B, finding 2), each root is a small
//! wrapper derivation, and IFD mode describes the same wrapper in
//! `units.json`, so that everything after a root (test runs, test apps,
//! doctests, products, `buildScriptPaths`) has one implementation, which
//! reads the root at build time. Its output is a directory:
//!
//! - `root`: a symlink to the root unit's output, or for a test binary
//!   Cargo did not build to its stub's (which succeeds and logs why);
//! - `not-built`: for a root Cargo did not build (required features), the
//!   reason. A product root has no `root` then and does not depend on its
//!   stub, so products leave it out at build time;
//! - `debug`: a symlink to the root unit's `debug` output (its debuginfo
//!   side files), when it has one;
//! - `breakbulk-root.json`: what the root is ([`RootInfo`]), and for a test
//!   binary what its test run and test app need ([`TestSpec`]), with real
//!   paths. The wrapper has every path in it as an input, so they are in its
//!   closure.
//!
//! Each predicted doctest (a library of the test plan) gets the same: the
//! plan's doctest derivation with the package's test configuration
//! (runner, arguments, env) as input values, and a wrapper
//! `<outer name>-<package>.doctest` whose `root` links its output, or whose
//! `not-built` says why the plan has none. A doc plan's docs derivation
//! gets a wrapper `<outer name>-docs` whose `root` links its output. Two
//! more name every unit's outputs (`units.drv`) and every build-script
//! run's `flags` (`runs.drv`).

use std::collections::BTreeMap;

use breakbulk_format::{Unit, to_canonical_json};
use serde::{Deserialize, Serialize};

use crate::output::{Drv, RootOut, RootWhat, UnitsJson, Value};
use crate::test_spec::{TestSpec, test_spec, test_tokens};
use crate::{Error, Inputs, Tokens, err, token_prefix, unit_outputs};

/// The key of the coreutils store path the wrappers use.
pub const COREUTILS_KEY: &str = "wrapper:coreutils";

/// `outer.json`: the name the wrappers are named after (in dynamic mode the
/// outer derivation's, which submits them as its outputs) and the output
/// name of each.
#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Outer {
    /// `<ws>-<triple>-<variant>[-test]`: a wrapper of output `<o>.drv` is
    /// named `<name>-<o>`.
    pub name: String,
    /// Root name (`<package>/<kind>/<target>`) to its output name
    /// (`<…>.drv`). Must cover every root of the instantiation.
    pub outputs: BTreeMap<String, String>,
    /// The output for a derivation that depends on every output of every
    /// unit (`units.drv`): building it builds the whole plan, as check
    /// variants need (they have no roots). None: no such output.
    #[serde(default)]
    pub units: Option<String>,
    /// The output for a derivation that depends on the `flags` output of
    /// every build-script run of the plan, on both platforms (`runs.drv`):
    /// what the plan's `buildScriptPaths` check reads, without building
    /// the rest of the plan. None: no such output.
    #[serde(default)]
    pub runs: Option<String>,
    /// Package name to the output for its doctest (`<package>.doctest.drv`):
    /// the predicted doctests of a test plan. Must cover every doctest of
    /// the plan.
    #[serde(default)]
    pub doctests: BTreeMap<String, String>,
    /// Doc plans: the output for the docs derivation's wrapper
    /// (`docs.drv`), whose `root` links the docs derivation's output.
    #[serde(default)]
    pub docs: Option<String>,
}

/// One variant's share of a plan that several variants' commands traced
/// (`--members`): its commands, roots and outer.json. Each variant gets
/// the wrappers, stubs, doctests and plan-wide sets it would get from a
/// plan of its own commands.
#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Member {
    /// What its roots and nodes are keyed under in `units.json`
    /// (`<id>:<key>`). Empty for the one member of an instantiation that
    /// is a single variant's, whose keys are plain.
    pub id: String,
    /// Its commands, indices into the plan's `invocations`, in the order
    /// it gave them. None: every command of the plan.
    #[serde(default)]
    pub invocations: Option<Vec<usize>>,
    /// Its predicted roots (`roots.json`), or None to take its commands'
    /// roots as they are.
    #[serde(default)]
    pub roots: Option<crate::inputs::PredictedRoots>,
    /// Its outer.json, or None for no wrappers.
    #[serde(default)]
    pub outer: Option<Outer>,
}

/// `breakbulk-root.json` in a wrapper's output.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RootInfo {
    pub package: String,
    pub target: String,
    pub kind: breakbulk_format::RootKind,
    pub test: bool,
    /// The root unit, when the plan has the root.
    pub unit: Option<String>,
    /// Why the plan lacks it, otherwise.
    pub reason: Option<String>,
    /// A test binary the plan has: what its test run needs.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub test_spec: Option<TestSpec>,
    /// A product root the plan has: the `flags` outputs of the
    /// target-platform runs it depends on (`RootOut::build_script_runs`),
    /// for the product's `buildScriptFiles` stage and check (#23). They are
    /// built before the root unit anyway.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub build_script_flags: Vec<String>,
}

/// The wrapper of one root.
fn wrapper(
    inputs: &Inputs,
    prefix: &str,
    nodes: &str,
    outer: &Outer,
    root_name: &str,
    root: &RootOut,
    output_name: &str,
) -> Result<Drv, Error> {
    let tokens = match &root.what {
        RootWhat::Unit { unit, .. } if root.test => test_tokens(inputs, prefix, unit),
        _ => Tokens::new(inputs, prefix),
    };
    let (target, unit, reason) = match &root.what {
        RootWhat::Unit { unit, output } => (tokens.unit(unit, output), Some(unit.clone()), None),
        // A test stub succeeds and logs why, so test runs and test binaries
        // can use it; a product stub fails, so the wrapper leaves it out.
        RootWhat::Stub { reason, .. } if root.test => (
            tokens.unit(&format!("{nodes}stub:{root_name}"), "out"),
            None,
            Some(reason.clone()),
        ),
        RootWhat::Stub { reason, .. } => (String::new(), None, Some(reason.clone())),
    };
    let spec = match (&unit, root.test) {
        (Some(u), true) => Some(test_spec(&tokens, &inputs.plan, u, root.invocation)?),
        _ => None,
    };
    let info = RootInfo {
        package: root.package.clone(),
        target: root.target.clone(),
        kind: root.kind,
        test: root.test,
        unit: unit.as_ref().map(|_| root.key.clone()),
        reason: reason.clone(),
        test_spec: spec,
        build_script_flags: root
            .build_script_runs
            .iter()
            .map(|id| tokens.unit(id, "flags"))
            .collect(),
    };
    // The debuginfo side files (`debug`) of the unit, when it has that
    // output, and of the libraries below a product root that have one
    // (`.dwo` with `split-debuginfo=unpacked`), for the
    // product's `linked` stage: one path per line.
    let debuginfo = &inputs.plan.target.debuginfo;
    let debug = match &info.unit {
        Some(u) => {
            let own = matches!(inputs.plan.units.get(u), Some(Unit::Compile(c)) if c.has_debug_output(debuginfo));
            own.then(|| u.clone())
                .into_iter()
                .chain(root.debug_units.iter().cloned())
                .map(|id| tokens.unit(&id, crate::DEBUG_OUTPUT) + "\n")
                .collect()
        }
        None => String::new(),
    };
    let json = to_canonical_json(&info).map_err(|e| Error(e.to_string()))?;
    small_drv(
        inputs,
        &tokens,
        outer,
        output_name,
        WRAPPER_SCRIPT,
        WRAPPER_FILES,
        [
            ("root", target),
            ("debugRoot", debug),
            ("notBuilt", reason.unwrap_or_default()),
            ("rootJson", json),
        ],
    )
    .map_err(|e| Error(format!("root {root_name}: {e}")))
}

/// Every wrapper's builder: `root` and `not-built` when their attributes
/// are set, `breakbulk-root.json` when `rootJson` is, and `debug`, a
/// directory linking every file of the `debug` outputs `debugRoot` lists
/// (one per line, passed as a file), when it lists any.
const WRAPPER_SCRIPT: &str = r#"mkdir "$out" && { [ -z "$root" ] || ln -s "$root" "$out/root"; } && { [ ! -s "$debugRootPath" ] || { mkdir "$out/debug" && while read -r d; do for f in "$d"/*; do [ ! -e "$f" ] || [ -e "$out/debug/${f##*/}" ] || ln -s "$f" "$out/debug/" || exit 1; done; done < "$debugRootPath"; }; } && { [ -z "$notBuilt" ] || printf '%s\n' "$notBuilt" > "$out/not-built"; } && { [ -z "$rootJson" ] || printf '%s' "$rootJson" > "$out/breakbulk-root.json"; }"#;

/// The wrapper attributes passed as files: a product's `debugRoot` grows
/// with its dependencies.
const WRAPPER_FILES: &[&str] = &["debugRoot"];

/// The doctest of one predicted library: the plan's doctest derivation,
/// whose rendered doctest names the package's test configuration
/// ([`crate::keys::doctest`]; None when the plan has no doctest for the
/// package), and its wrapper.
fn doctest(
    inputs: &Inputs,
    prefix: &str,
    nodes: &str,
    units: &UnitsJson,
    outer: &Outer,
    package: &str,
    output_name: &str,
) -> Result<(Option<Drv>, Drv), Error> {
    let tokens = Tokens::new(inputs, prefix);
    let (drv, root, not_built) = match units.doctests.get(&format!("d-{package}")) {
        Some(d) => {
            let root = tokens.unit(&format!("{nodes}{}", doctest_node(package)), "out");
            (Some(d.clone()), root, String::new())
        }
        None => (
            None,
            String::new(),
            format!(
                "`{package}` has no doctests in this plan: Cargo did not run `rustdoc --test` \
                 for it (`cargo test` doc-tests only the selected workspace members)"
            ),
        ),
    };
    let w = small_drv(
        inputs,
        &tokens,
        outer,
        output_name,
        WRAPPER_SCRIPT,
        WRAPPER_FILES,
        [
            ("root", root),
            ("debugRoot", String::new()),
            ("notBuilt", not_built),
            ("rootJson", String::new()),
        ],
    )
    .map_err(|e| Error(format!("doctest {package}: {e}")))?;
    Ok((drv, w))
}

/// The node key of a doc plan's docs derivation.
const DOCS_NODE: &str = "docs";

/// The node key of a package's doctest derivation.
fn doctest_node(package: &str) -> String {
    format!("doctest:{package}")
}

/// A derivation the outer derivation submits: named
/// `<outer name>-<output name without .drv>`, as Nix requires; bash with
/// coreutils on `PATH` runs `script`; `attrs` are tokenized text, and the
/// ones `files` names are passed with `passAsFile` (`$<name>Path`).
///
/// A list that grows with the plan is in `files` whatever its length, not
/// only when it is long: Linux refuses an environment string over 128 KiB
/// (`MAX_ARG_STRLEN`), and only the substituted length tells, which would
/// make the attribute names depend on other derivations' paths.
fn small_drv<const N: usize>(
    inputs: &Inputs,
    tokens: &Tokens,
    outer: &Outer,
    output_name: &str,
    script: &str,
    files: &[&str],
    attrs: [(&str, String); N],
) -> Result<Drv, Error> {
    let base = output_name.strip_suffix(".drv").ok_or_else(|| {
        Error(format!(
            "the output name {output_name} does not end in .drv"
        ))
    })?;
    let path = format!("{}/bin", tokens.input(COREUTILS_KEY.into()));
    let attrs = [("PATH", path)]
        .into_iter()
        .chain(attrs)
        .map(|(k, v)| {
            Ok((
                k.to_owned(),
                Value::Parts {
                    parts: tokens.split(&v)?,
                },
            ))
        })
        .chain((!files.is_empty()).then(|| {
            Ok((
                "passAsFile".to_owned(),
                Value::Strings(files.iter().map(|&f| f.to_owned()).collect()),
            ))
        }))
        .collect::<Result<Vec<_>, Error>>()?;
    crate::shell_drv(
        inputs,
        tokens,
        format!("{}-{base}", outer.name),
        script,
        attrs,
    )
}

/// The derivation that depends on every output of every unit of the plan;
/// `$out/units` lists them.
fn all_units(
    inputs: &Inputs,
    prefix: &str,
    outer: &Outer,
    output_name: &str,
) -> Result<Drv, Error> {
    let tokens = Tokens::new(inputs, prefix);
    let mut list = String::new();
    for (id, unit) in &inputs.plan.units {
        if !(unit.is_compile() || unit.is_run()) {
            continue;
        }
        for o in unit_outputs(unit, &inputs.plan.target.debuginfo) {
            list.push_str(&tokens.unit(id, &o));
            list.push('\n');
        }
    }
    small_drv(
        inputs,
        &tokens,
        outer,
        output_name,
        r#"mkdir "$out" && cp "$unitsPath" "$out/units""#,
        &["units"],
        [("units", list)],
    )
}

/// The derivation that depends on the `flags` output of every build-script
/// run of the plan; `$out/runs` lists them. Not `$out/units`: that one
/// builds every compile of the plan too.
fn all_runs(inputs: &Inputs, prefix: &str, outer: &Outer, output_name: &str) -> Result<Drv, Error> {
    let tokens = Tokens::new(inputs, prefix);
    let mut list = String::new();
    for (id, unit) in &inputs.plan.units {
        if let Unit::Run(_) = unit {
            list.push_str(&tokens.unit(id, "flags"));
            list.push('\n');
        }
    }
    small_drv(
        inputs,
        &tokens,
        outer,
        output_name,
        r#"mkdir "$out" && cp "$runsPath" "$out/runs""#,
        &["runs"],
        [("runs", list)],
    )
}

/// What a root's shape adds to the units of one outer derivation: the
/// derivations the wrappers name besides units (`nodes`: test stubs
/// `stub:<root>`, doctests `doctest:<package>`, the docs `docs`), and the
/// wrappers, in the order to write them, each with its node key and the
/// output it is submitted as.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Shape {
    pub nodes: BTreeMap<String, Drv>,
    pub wrappers: Vec<(String, Drv, String)>,
}

/// Every root's, doctest's and the docs' wrapper for `outer`, and the
/// `units.drv` and `runs.drv` wrappers.
pub fn shape(inputs: &Inputs, units: &UnitsJson, outer: &Outer) -> Result<Shape, Error> {
    shape_of(inputs, units, outer, "")
}

/// [`shape`], with every node and wrapper key under `nodes` (a member's
/// `<id>:`, or empty).
pub(crate) fn shape_of(
    inputs: &Inputs,
    units: &UnitsJson,
    outer: &Outer,
    nodes_at: &str,
) -> Result<Shape, Error> {
    let prefix = token_prefix(inputs);
    let mut nodes: BTreeMap<String, Drv> = BTreeMap::new();
    let mut wrappers = Vec::new();
    let roots: BTreeMap<&String, &RootOut> = units.roots.iter().collect();
    let missing: Vec<&String> = roots
        .keys()
        .filter(|r| !outer.outputs.contains_key(**r))
        .copied()
        .collect();
    if !missing.is_empty() {
        return err(format!(
            "outer.json names no output for the roots {missing:?}; the Nix side predicted \
             other roots than instantiation found"
        ));
    }
    let mut taken = BTreeMap::new();
    for (name, root) in roots {
        let output = &outer.outputs[name];
        if let Some(other) = taken.insert(output.clone(), name.clone()) {
            return err(format!(
                "the roots {other} and {name} have the same output name {output}"
            ));
        }
        if let RootWhat::Stub { stub, .. } = &root.what
            && root.test
        {
            nodes.insert(format!("{nodes_at}stub:{name}"), stub.clone());
        }
        let w = wrapper(inputs, &prefix, nodes_at, outer, name, root, output)?;
        wrappers.push((format!("{nodes_at}wrapper:{name}"), w, output.clone()));
    }
    let unpredicted: Vec<&str> = units
        .doctests
        .keys()
        .filter_map(|id| id.strip_prefix("d-"))
        .filter(|p| !outer.doctests.contains_key(*p))
        .collect();
    if !unpredicted.is_empty() {
        return err(format!(
            "the plan has doctests of {unpredicted:?}, which outer.json does not name; the \
             Nix side predicted the doctests {:?}. This is a bug in breakbulk's doctest \
             prediction; list the packages in the workspace's `roots.doctests` option to \
             work around it",
            outer.doctests.keys().collect::<Vec<_>>()
        ));
    }
    for (package, output) in &outer.doctests {
        if let Some(other) = taken.insert(output.clone(), format!("{package} (doctest)")) {
            return err(format!(
                "the root {other} and the doctest of {package} have the same output name {output}"
            ));
        }
        let (d, w) = doctest(inputs, &prefix, nodes_at, units, outer, package, output)?;
        if let Some(d) = d {
            nodes.insert(format!("{nodes_at}{}", doctest_node(package)), d);
        }
        wrappers.push((
            format!("{nodes_at}wrapper:{package}.doctest"),
            w,
            output.clone(),
        ));
    }
    match (&units.docs, &outer.docs) {
        (None, None) => {}
        (Some(d), Some(output)) => {
            if let Some(other) = taken.insert(output.clone(), "the docs".into()) {
                return err(format!(
                    "the root {other} and the docs have the same output name {output}"
                ));
            }
            let docs = format!("{nodes_at}{DOCS_NODE}");
            nodes.insert(docs.clone(), d.clone());
            let tokens = Tokens::new(inputs, &prefix);
            let w = small_drv(
                inputs,
                &tokens,
                outer,
                output,
                WRAPPER_SCRIPT,
                WRAPPER_FILES,
                [
                    ("root", tokens.unit(&docs, "out")),
                    ("debugRoot", String::new()),
                    ("notBuilt", String::new()),
                    ("rootJson", String::new()),
                ],
            )
            .map_err(|e| Error(format!("docs: {e}")))?;
            wrappers.push((format!("{nodes_at}wrapper:{DOCS_NODE}"), w, output.clone()));
        }
        (Some(_), None) => {
            return err("the plan has docs, but outer.json names no output for them");
        }
        (None, Some(output)) => {
            return err(format!(
                "outer.json names the docs output {output}, but the plan is no doc plan"
            ));
        }
    }
    if let Some(output) = &outer.units {
        if taken.contains_key(output) {
            return err(format!("the units output {output} is also a root's output"));
        }
        wrappers.push((
            format!("{nodes_at}wrapper:*units"),
            all_units(inputs, &prefix, outer, output)?,
            output.clone(),
        ));
    }
    if let Some(output) = &outer.runs {
        if taken.contains_key(output) || outer.units.as_ref() == Some(output) {
            return err(format!(
                "the runs output {output} is also a root's or the units output"
            ));
        }
        wrappers.push((
            format!("{nodes_at}wrapper:*runs"),
            all_runs(inputs, &prefix, outer, output)?,
            output.clone(),
        ));
    }
    Ok(Shape { nodes, wrappers })
}
