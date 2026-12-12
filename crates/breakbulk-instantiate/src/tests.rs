use std::collections::{BTreeMap, BTreeSet};

use breakbulk_format::rendered::{RenderedUnit, package_name_version};
use breakbulk_format::{
    Plan, Reference, Resolve, RootKind, Unit, UnitId, derivation_output, render_unit,
    unit_env_value,
};

use super::inputs::*;
use super::output::*;
use super::*;

const RUSTC: &str = "/nix/store/00000000000000000000000000000000-rustc-1.99.0";
const UNIT: &str = "/nix/store/11111111111111111111111111111111-breakbulk-unit/bin/breakbulk-unit";
const SHELL: &str = "/nix/store/22222222222222222222222222222222-bash/bin/bash";
const DOCTEST: &str =
    "/nix/store/33333333333333333333333333333333-breakbulk-doctest/bin/breakbulk-doctest";
const DOCS: &str = "/nix/store/44444444444444444444444444444444-breakbulk-docs/bin/breakbulk-docs";
const APP: &str = "c-a6654c0a89d81026";
const LIB: &str = "c-a0e9aa7440d71279";
const SCRIPT: &str = "c-138fecd4c9176bd0";
const RUN: &str = "r-smokelib-63aa584f9c6a6c6c";

/// The unit-smoke plan, with its rustc token replaced by a store path.
fn smoke_plan() -> Plan {
    let text = std::fs::read_to_string(
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/unit-smoke/plan.json"),
    )
    .unwrap()
    .replace("@bb:rustc@", &format!("{RUSTC}/bin/rustc"));
    Plan::from_json(&text).unwrap()
}

fn smoke_inputs() -> Inputs {
    Inputs {
        plan: smoke_plan(),
        sources: Sources {
            workspace: ["smokelib".into(), "smokeapp".into()].into(),
            workspace_test: Default::default(),
            workspace_targets: Default::default(),
            workspace_test_targets: Default::default(),
            wrapper_config: Default::default(),
            wrapper_cargo: Default::default(),
            removed: Default::default(),
            fallback_removed: Default::default(),
            crates: Default::default(),
        },
        toolchains: Toolchains {
            system: "x86_64-linux".into(),
            store_dir: "/nix/store".into(),
            tools: BTreeMap::from([
                ("rustc".into(), RUSTC.into()),
                (TOOL_UNIT.into(), UNIT.into()),
                (TOOL_DOCTEST.into(), DOCTEST.into()),
                (TOOL_DOCS.into(), DOCS.into()),
                (TOOL_SHELL.into(), SHELL.into()),
            ]),
            host: PlatformSpec {
                env: ["HOST_ONLY".into()].into(),
                env_capture: true,
            },
            target: PlatformSpec {
                env: ["CFLAGS".into(), "SHARED".into()].into(),
                env_capture: true,
            },
            remap_scope: RemapScope {
                host: Some("macro,diagnostics".into()),
                target: None,
                test: None,
            },
            keep_source_paths: false,
            side_files: Vec::new(),
            wrapper_config_var: None,
            build_script_hints: true,
            capabilities: breakbulk_format::Capabilities {
                remap_path_scope: true,
                trim_paths: false,
            },
        },
        overrides: Overrides {
            packages: BTreeMap::from([
                (
                    "smokelib".into(),
                    PackageOverride {
                        target: PlatformSpec {
                            env: ["SHARED".into(), "LIB_ONLY".into()].into(),
                            env_capture: true,
                        },
                        ..Default::default()
                    },
                ),
                (
                    // Matches nothing: smokeapp is 0.1.0.
                    "smokeapp@9.9.9".into(),
                    PackageOverride {
                        target: PlatformSpec {
                            env: ["NEVER".into()].into(),
                            env_capture: true,
                        },
                        ..Default::default()
                    },
                ),
            ]),
        },
        roots: None,
    }
}

/// What the Nix side substitutes for each input key in these tests.
fn input_value(key: &str) -> String {
    match key {
        "src:smokelib" => "/nix/store/33333333333333333333333333333333-source".into(),
        "src:smokeapp" => "/nix/store/44444444444444444444444444444444-source".into(),
        keys::EMPTY_DIR => "/nix/store/99999999999999999999999999999999-empty".into(),
        keys::BUILD_SCRIPT_HINTS => {
            "/nix/store/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-build-script-hints.json".into()
        }
        "tool:rustc" => RUSTC.into(),
        "tool:breakbulk-unit" => UNIT.into(),
        "tool:shell" => SHELL.into(),
        k if k.starts_with("capture:") || k.contains(":capture:") => {
            format!(
                "/nix/store/55555555555555555555555555555555-{}",
                k.replace(':', "-")
            )
        }
        // Lists append (with `:`) for these variables in these tests; every
        // other variable replaces.
        k if k.contains("envsep:") => {
            if k.ends_with(":PATH") || k.ends_with(":PKG_CONFIG_PATH") {
                ":".into()
            } else {
                String::new()
            }
        }
        // Empty values, for list-like variables.
        k if k.ends_with(":EMPTY") || k.ends_with(":PATH") && k.starts_with("env:") => {
            String::new()
        }
        // Env values that need escaping.
        k => format!("value of {k}: \"quoted\" \\ back\nnew line\u{1} é"),
    }
}

fn unit_path(unit: &str, output: &str) -> String {
    format!("/nix/store/66666666666666666666666666666666-{unit}-{output}")
}

/// What the Nix side does with `parts`.
fn resolve(parts: &[Part]) -> String {
    parts
        .iter()
        .map(|p| match p {
            Part::Literal(s) => s.clone(),
            Part::Unit { unit, output, .. } => unit_path(unit, output),
            Part::Input { input, json } => {
                let v = input_value(input);
                if *json {
                    let q = serde_json::to_string(&v).unwrap();
                    q[1..q.len() - 1].to_owned()
                } else {
                    v
                }
            }
        })
        .collect()
}

fn attr(d: &Drv, name: &str) -> String {
    match &d.attrs[name] {
        Value::String(s) => s.clone(),
        Value::Parts { parts } => resolve(parts),
        Value::Strings(s) => panic!("{name} is a list: {s:?}"),
    }
}

/// Rendering with the real paths directly, as dynamic-derivation mode will.
struct RealPaths<'a>(&'a Inputs);

impl RealPaths<'_> {
    fn ov(&self, id: &str) -> Option<(String, &PackageOverride)> {
        let (n, v) = package_name_version(id)?;
        [format!("{n}@{v}"), n.to_owned()]
            .into_iter()
            .find_map(|k| self.0.overrides.packages.get(&k).map(|o| (k, o)))
    }
}

impl Resolve for RealPaths<'_> {
    type Error = String;
    fn dylib_path(&self) -> Option<DylibPath> {
        Some(self.0.plan.dylib_path.clone())
    }
    fn build_script_hints(&self) -> Result<Option<String>, String> {
        Ok(Some(input_value(keys::BUILD_SCRIPT_HINTS)))
    }
    fn reference(&self, r: &Reference) -> Result<String, String> {
        let (base, rel) = match r {
            Reference::Src(s) => (
                input_value(&keys::src(workspace_dir(&self.0.plan, &s.src).unwrap())),
                s.rel.as_str(),
            ),
            Reference::CrateSrc(s) => (input_value(&keys::crate_src(&s.crate_src)), s.rel.as_str()),
            Reference::Empty(e) => (input_value(keys::EMPTY_DIR), e.rel.as_str()),
            Reference::Out(o) => {
                let output = match &self.0.plan.units[&o.out] {
                    Unit::Run(_) => "out",
                    _ => derivation_output(&o.output),
                };
                (unit_path(&o.out, output), o.file.as_deref().unwrap_or(""))
            }
        };
        Ok(if rel.is_empty() {
            base
        } else {
            format!("{base}/{rel}")
        })
    }
    fn flags(&self, run: &UnitId) -> Result<String, String> {
        Ok(unit_path(run, "flags"))
    }
    fn remap_name(&self, base: &Reference) -> Result<String, String> {
        Ok(match base {
            Reference::Src(_) => ".".into(),
            Reference::CrateSrc(s) => {
                let (n, v) = package_name_version(&s.crate_src).unwrap();
                format!("{n}-{v}")
            }
            Reference::Out(o) => format!("/breakbulk/build/{}", o.out),
            Reference::Empty(_) => unreachable!(),
        })
    }
    fn keep_source_paths(&self) -> bool {
        self.0.toolchains.keep_source_paths
    }
    fn remap_scope(&self, _: &UnitId, c: &Unit) -> Option<String> {
        let s = &self.0.toolchains.remap_scope;
        if !self.0.toolchains.capabilities.remap_path_scope {
            None
        } else if c.test {
            s.test.clone()
        } else {
            match c.platform {
                breakbulk_format::Platform::Target => s.target.clone(),
                breakbulk_format::Platform::Host => s.host.clone(),
            }
        }
    }
    fn env_capture(&self, _: &UnitId, u: &Unit) -> Result<Option<String>, String> {
        let p = platform(u);
        if let Some((k, o)) = self.ov(u.package())
            && o.platform(p).env_capture
        {
            return Ok(Some(input_value(&keys::override_capture(&k, p))));
        }
        Ok(self
            .0
            .toolchains
            .platform(p)
            .env_capture
            .then(|| input_value(&keys::capture(p))))
    }
    fn link_captures(
        &self,
        _: &UnitId,
        c: &Unit,
        packages: &std::collections::BTreeSet<String>,
    ) -> Result<Vec<String>, String> {
        let own = self.ov(&c.package).map(|(k, _)| k);
        let keys: std::collections::BTreeSet<String> = packages
            .iter()
            .filter_map(|id| self.ov(id))
            .filter(|(k, o)| o.platform(c.platform).env_capture && Some(k) != own.as_ref())
            .map(|(k, _)| k)
            .collect();
        Ok(keys
            .iter()
            .map(|k| input_value(&keys::override_capture(k, c.platform)))
            .collect())
    }
    fn env_overlay(&self, _: &UnitId, u: &Unit) -> Result<Vec<breakbulk_format::EnvLayer>, String> {
        let p = platform(u);
        let layer = |spec: &PlatformSpec,
                     value: &dyn Fn(&str) -> String,
                     sep: &dyn Fn(&str) -> String|
         -> breakbulk_format::EnvLayer {
            spec.env
                .iter()
                .map(|v| {
                    let l = breakbulk_format::LayerValue {
                        value: input_value(&value(v)),
                        sep: input_value(&sep(v)),
                    };
                    (v.clone(), l)
                })
                .collect()
        };
        let mut layers = vec![layer(
            self.0.toolchains.platform(p),
            &|v| keys::env(p, v),
            &|v| keys::env_sep(p, v),
        )];
        if let Some((k, o)) = self.ov(u.package()) {
            layers.push(layer(
                o.platform(p),
                &|v| keys::override_env(&k, p, v),
                &|v| keys::override_env_sep(&k, p, v),
            ));
        }
        layers.retain(|l| !l.is_empty());
        Ok(layers)
    }
    // The smoke plan has no test units and no test views.
    fn source_view(
        &self,
        _: &UnitId,
        u: &Unit,
    ) -> Result<Option<breakbulk_format::rendered::SourceView>, String> {
        let Some(dir) = workspace_dir(&self.0.plan, u.package()) else {
            return Ok(None);
        };
        Ok(Some(breakbulk_format::rendered::SourceView {
            root: input_value(&keys::src(dir)),
            package_dir: dir.to_owned(),
            removed: self
                .0
                .sources
                .removed
                .get(&keys::src(dir))
                .cloned()
                .unwrap_or_default(),
            fallback: None,
        }))
    }
}

#[test]
fn substituted_units_equal_direct_rendering() {
    let inputs = smoke_inputs();
    let out = instantiate(&inputs).unwrap();
    assert_eq!(out.units.len(), 4);
    for (id, d) in &out.units {
        let direct =
            unit_env_value(&render_unit(&inputs.plan, id, &RealPaths(&inputs)).unwrap()).unwrap();
        assert_eq!(attr(d, "BREAKBULK_UNIT"), direct, "unit {id}");
        assert_eq!(attr(d, "builder"), UNIT);
        assert!(!d.attrs.contains_key("args"));
        assert_eq!(attr(d, "system"), "x86_64-linux");
    }
}

#[test]
fn shipped_remap_scope() {
    let scope_of = |inputs: &Inputs| -> BTreeMap<String, Option<String>> {
        let out = instantiate(inputs).unwrap();
        out.units
            .iter()
            .map(|(id, d)| {
                let u: serde_json::Value =
                    serde_json::from_str(&attr(d, "BREAKBULK_UNIT")).unwrap();
                let direct =
                    unit_env_value(&render_unit(&inputs.plan, id, &RealPaths(inputs)).unwrap())
                        .unwrap();
                assert_eq!(attr(d, "BREAKBULK_UNIT"), direct, "unit {id}");
                let scope = u["remapScope"].as_str().map(str::to_owned);
                (id.clone(), scope)
            })
            .collect()
    };
    let mut inputs = smoke_inputs();
    // No shipped scope (a `keep` target): target units remap every scope;
    // host units (the build script) keep their fixed scope, so they are the
    // same units as for a `split` target.
    let scopes = scope_of(&inputs);
    for id in [APP, LIB, RUN] {
        assert_eq!(scopes[id], None, "{id}");
    }
    assert_eq!(scopes[SCRIPT].as_deref(), Some("macro,diagnostics"));
    let keep_script = instantiate(&inputs).unwrap().units[SCRIPT].clone();
    inputs.toolchains.remap_scope.target = Some("macro,diagnostics".into());
    assert_eq!(instantiate(&inputs).unwrap().units[SCRIPT], keep_script);
    let scopes = scope_of(&inputs);
    for id in [APP, LIB, SCRIPT] {
        assert_eq!(scopes[id].as_deref(), Some("macro,diagnostics"), "{id}");
    }
    assert_eq!(scopes[RUN], None);
    // Coverage: host units (the build script) leave the coverage scope out.
    inputs.toolchains.remap_scope.target = Some("macro,diagnostics,coverage".into());
    let scopes = scope_of(&inputs);
    for id in [APP, LIB] {
        assert_eq!(
            scopes[id].as_deref(),
            Some("macro,diagnostics,coverage"),
            "{id}"
        );
    }
    assert_eq!(scopes[SCRIPT].as_deref(), Some("macro,diagnostics"));
    // A rustc without --remap-path-scope (before 1.95, or as the toolchain's
    // capabilities say): every unit remaps every scope. The plan's rustc
    // release is not read.
    inputs.toolchains.capabilities.remap_path_scope = false;
    assert!(scope_of(&inputs).values().all(Option::is_none));
    inputs.toolchains.capabilities.remap_path_scope = true;
    inputs.plan.rustc = "1.94.1 (e408947bf 2026-01-01)".into();
    assert_eq!(
        scope_of(&inputs)[APP].as_deref(),
        Some("macro,diagnostics,coverage")
    );
}

/// `sourcePaths = "keep"`: no unit gets a remap, a scope or
/// a C prefix map from breakbulk.
#[test]
fn keep_source_paths() {
    let fields = |inputs: &Inputs| -> Vec<(String, bool)> {
        let out = instantiate(inputs).unwrap();
        out.units
            .iter()
            .map(|(id, d)| {
                let u: serde_json::Value =
                    serde_json::from_str(&attr(d, "BREAKBULK_UNIT")).unwrap();
                let any = ["remap", "remapScope", "outDirRemap"].iter().any(|k| {
                    u.get(*k)
                        .is_some_and(|v| !v.is_null() && v.as_array().is_none_or(|a| !a.is_empty()))
                });
                (id.clone(), any)
            })
            .collect()
    };
    let mut inputs = smoke_inputs();
    inputs.toolchains.remap_scope.target = Some("macro,diagnostics".into());
    assert!(fields(&inputs).iter().any(|(_, any)| *any));
    inputs.toolchains.keep_source_paths = true;
    let kept = fields(&inputs);
    assert!(kept.iter().all(|(_, any)| !any), "{kept:?}");
}

#[test]
fn units_json_names_no_store_path() {
    let json = to_json(&instantiate(&smoke_inputs()).unwrap());
    assert!(!json.contains("/nix/store"), "{json}");
    // The output is deterministic.
    assert_eq!(json, to_json(&instantiate(&smoke_inputs()).unwrap()));
}

#[test]
fn layers_and_overrides() {
    let inputs = smoke_inputs();
    let out = instantiate(&inputs).unwrap();
    let unit = |id: &str| -> RenderedUnit {
        serde_json::from_str(&attr(&out.units[id], "BREAKBULK_UNIT")).unwrap()
    };
    let RenderedUnit::Compile(lib) = unit(LIB) else {
        panic!()
    };
    // Toolchain env, then the package override (which wins for SHARED).
    let env = lib.layered_env().0;
    assert_eq!(env["CFLAGS"], input_value("env:target:CFLAGS"));
    assert_eq!(
        env["SHARED"],
        input_value("override:smokelib:env:target:SHARED")
    );
    assert_eq!(
        env["LIB_ONLY"],
        input_value("override:smokelib:env:target:LIB_ONLY")
    );
    assert!(!env.contains_key("HOST_ONLY"));
    assert_eq!(
        lib.env_capture.as_deref(),
        Some(input_value("override:smokelib:capture:target").as_str())
    );
    // The build script compiles on the host: no target env, no package
    // override (smokelib has none for host).
    let RenderedUnit::Compile(script) = unit(SCRIPT) else {
        panic!()
    };
    let env = script.layered_env().0;
    assert_eq!(env["HOST_ONLY"], input_value("env:host:HOST_ONLY"));
    assert!(!env.contains_key("CFLAGS") && !env.contains_key("LIB_ONLY"));
    assert_eq!(
        script.env_capture.as_deref(),
        Some(input_value("capture:host").as_str())
    );
    // `smokeapp@9.9.9` does not match smokeapp 0.1.0.
    let RenderedUnit::Compile(app) = unit(APP) else {
        panic!()
    };
    assert!(!app.env.contains_key("NEVER"));
    assert_eq!(
        app.env_capture.as_deref(),
        Some(input_value("capture:target").as_str())
    );
    // The bin links smokelib, whose target override has a
    // capture of its own, so its linker gets that capture's library search
    // flags. The library itself links nothing; the build script is a host
    // unit, and smokelib has no host capture.
    assert_eq!(
        app.link_captures,
        vec![input_value("override:smokelib:capture:target")]
    );
    assert!(lib.link_captures.is_empty());
    assert!(script.link_captures.is_empty());
    let RenderedUnit::Run(run) = unit(RUN) else {
        panic!()
    };
    assert_eq!(run.env["RUSTC"], format!("{RUSTC}/bin/rustc"));
}

/// Layers 4 (the toolchain spec) and 5 (the package override) reach the
/// unit unmerged, each value with the separator it appends with (empty: it
/// replaces), both filled in by the Nix side: a value can be a product of
/// the plan, so whether it is a list is known only then. breakbulk-unit
/// folds them over Cargo's recorded env (layer 3), whose list-like
/// variables append to the env capture.
#[test]
fn env_layers_reach_the_unit_unmerged() {
    let mut inputs = smoke_inputs();
    inputs
        .toolchains
        .target
        .env
        .extend(["PATH".into(), "PKG_CONFIG_PATH".into()]);
    inputs
        .overrides
        .packages
        .get_mut("smokelib")
        .unwrap()
        .target
        .env
        .extend(["PATH".into(), "PKG_CONFIG_PATH".into()]);
    let lib = match inputs.plan.units.get_mut(LIB).unwrap() {
        Unit::Compile(c) => c,
        _ => panic!(),
    };
    lib.env.insert(
        "PATH".into(),
        breakbulk_format::Text::Literal(format!("{RUSTC}/bin")),
    );
    let out = instantiate(&inputs).unwrap();
    let text = attr(&out.units[LIB], "BREAKBULK_UNIT");
    let RenderedUnit::Compile(c) = serde_json::from_str(&text).unwrap() else {
        panic!()
    };
    let spec = |v: &str| input_value(&keys::env(Platform::Target, v));
    let ov = |v: &str| input_value(&keys::override_env("smokelib", Platform::Target, v));
    assert_eq!(c.env_layers.len(), 2);
    assert_eq!(c.env_layers[1]["SHARED"].value, ov("SHARED"));
    assert_eq!(c.env_layers[1]["SHARED"].sep, "");
    assert_eq!(c.env_append.get("PATH"), Some(&':'));
    let (env, appends) = c.layered_env();
    // The spec's PATH is empty: no empty entry between the recorded PATH
    // and the override's.
    assert_eq!(env["PATH"], format!("{RUSTC}/bin:{}", ov("PATH")));
    assert_eq!(
        env["PKG_CONFIG_PATH"],
        format!("{}:{}", spec("PKG_CONFIG_PATH"), ov("PKG_CONFIG_PATH"))
    );
    assert_eq!(env["SHARED"], ov("SHARED"));
    assert_eq!(appends.get("PKG_CONFIG_PATH"), Some(&':'));
    assert!(!appends.contains_key("SHARED"));
    // Identical to rendering with the real values.
    let direct =
        unit_env_value(&render_unit(&inputs.plan, &LIB.to_owned(), &RealPaths(&inputs)).unwrap())
            .unwrap();
    assert_eq!(text, direct);
    assert!(!to_json(&out).contains("/nix/store"));
}

#[test]
fn versioned_override_wins() {
    let mut inputs = smoke_inputs();
    inputs
        .overrides
        .packages
        .insert("smokelib@0.1.0".into(), PackageOverride::default());
    let out = instantiate(&inputs).unwrap();
    for id in [LIB, RUN] {
        let env = match serde_json::from_str(&attr(&out.units[id], "BREAKBULK_UNIT")).unwrap() {
            RenderedUnit::Compile(c) => c.env,
            RenderedUnit::Run(r) => r.env,
            _ => unreachable!("units only"),
        };
        assert!(!env.contains_key("LIB_ONLY"), "{id}");
    }
}

/// Gives compile unit `id` packed split debuginfo, as Cargo passes it for
/// a profile with `debug` and `split-debuginfo = "packed"`.
fn split_debuginfo(inputs: &mut Inputs, id: &str) {
    split_debuginfo_as(inputs, id, "packed");
}

/// As [`split_debuginfo`], with `split-debuginfo = "<kind>"`.
fn split_debuginfo_as(inputs: &mut Inputs, id: &str, kind: &str) {
    let Some(Unit::Compile(c)) = inputs.plan.units.get_mut(id) else {
        panic!("{id} is not a compile unit")
    };
    for a in [
        "-C",
        "debuginfo=2",
        "-C",
        &format!("split-debuginfo={kind}"),
    ] {
        c.args.push(breakbulk_format::Arg::Literal(a.into()));
    }
}

#[test]
fn names_and_outputs() {
    let out = instantiate(&smoke_inputs()).unwrap();
    let name = |id: &str| attr(&out.units[id], "name");
    assert_eq!(name(APP), "smokeapp-0.1.0-bin");
    assert_eq!(name(LIB), "smokelib-0.1.0-lib");
    assert_eq!(name(SCRIPT), "smokelib-0.1.0-build-script-host");
    assert_eq!(name(RUN), "smokelib-0.1.0-build-run-debug");
    let outputs = |id: &str| out.units[id].attrs["outputs"].clone();
    // A Linux bin without split debuginfo writes no side files: no `debug`.
    assert_eq!(outputs(APP), Value::Strings(vec!["out".into()]));
    // With split debuginfo it gets `debug` (its `.dwp`), last.
    let mut inputs = smoke_inputs();
    split_debuginfo(&mut inputs, APP);
    let split = instantiate(&inputs).unwrap();
    assert_eq!(
        split.units[APP].attrs["outputs"],
        Value::Strings(vec!["out".into(), "debug".into()])
    );
    // A build script (a host unit) does not.
    assert_eq!(outputs(SCRIPT), Value::Strings(vec!["out".into()]));
    assert_eq!(
        outputs(LIB),
        Value::Strings(vec!["rlib".into(), "rmeta".into()])
    );
    assert_eq!(
        outputs(RUN),
        Value::Strings(vec!["flags".into(), "out".into()])
    );
    // A library gets `debug` for its `.dwo` files with unpacked split
    // debuginfo, not with packed, and the bin's root lists it.
    let lib_debug = |kind: &str| {
        let mut inputs = smoke_inputs();
        split_debuginfo_as(&mut inputs, APP, kind);
        split_debuginfo_as(&mut inputs, LIB, kind);
        let out = instantiate(&inputs).unwrap();
        (
            out.units[LIB].attrs["outputs"].clone(),
            out.roots["smokeapp/bin/smokeapp"].debug_units.clone(),
        )
    };
    assert_eq!(
        lib_debug("unpacked"),
        (
            Value::Strings(vec!["rlib".into(), "rmeta".into(), "debug".into()]),
            vec![LIB.to_owned()]
        )
    );
    assert_eq!(
        lib_debug("packed"),
        (
            Value::Strings(vec!["rlib".into(), "rmeta".into()]),
            Vec::new()
        )
    );
    // A library that also links a cdylib has `debug` with packed too (its
    // `.dwp`), but the bin's root does not list it: the bin's own `.dwp`
    // holds what it needs of the library.
    let cdylib_debug = |kind: &str| {
        let mut inputs = smoke_inputs();
        let Some(Unit::Compile(c)) = inputs.plan.units.get_mut(LIB) else {
            panic!()
        };
        c.krate.as_mut().unwrap().types = vec!["lib".into(), "cdylib".into()];
        c.outputs
            .insert("bin".into(), ["libsmokelib.so".into()].into());
        split_debuginfo_as(&mut inputs, APP, kind);
        split_debuginfo_as(&mut inputs, LIB, kind);
        let out = instantiate(&inputs).unwrap();
        (
            out.units[LIB].attrs["outputs"].clone(),
            out.roots["smokeapp/bin/smokeapp"].debug_units.clone(),
        )
    };
    let with_debug = Value::Strings(vec![
        "out".into(),
        "rlib".into(),
        "rmeta".into(),
        "debug".into(),
    ]);
    assert_eq!(cdylib_debug("packed"), (with_debug.clone(), Vec::new()));
    assert_eq!(cdylib_debug("unpacked"), (with_debug, vec![LIB.to_owned()]));
}

#[test]
fn unit_name_for_other_crates() {
    let mut plan = smoke_plan();
    let Unit::Compile(c) = plan.units.get_mut(APP).unwrap() else {
        panic!()
    };
    c.krate.as_mut().unwrap().name = "admin_cli".into();
    assert_eq!(
        unit_name(APP, &plan.units[APP]),
        "smokeapp-0.1.0-bin-admin_cli"
    );
    let Unit::Compile(c) = plan.units.get_mut(APP).unwrap() else {
        panic!()
    };
    c.test = true;
    assert_eq!(
        unit_name(APP, &plan.units[APP]),
        "smokeapp-0.1.0-test-admin_cli"
    );
}

/// The side and a run's profile come from the unit: a host copy of a
/// library has `-host`, a run whose `PROFILE` is not `release` names it.
#[test]
fn unit_name_side_and_profile() {
    let mut plan = smoke_plan();
    plan.units.get_mut(LIB).unwrap().platform = Platform::Host;
    assert_eq!(unit_name(LIB, &plan.units[LIB]), "smokelib-0.1.0-lib-host");
    let profile = |p: &str| breakbulk_format::Text::Literal(p.into());
    let run = plan.units.get_mut(RUN).unwrap();
    run.env.insert("PROFILE".into(), profile("release"));
    assert_eq!(unit_name(RUN, &plan.units[RUN]), "smokelib-0.1.0-build-run");
    let run = plan.units.get_mut(RUN).unwrap();
    run.env.insert("PROFILE".into(), profile("debug"));
    run.platform = Platform::Host;
    assert_eq!(
        unit_name(RUN, &plan.units[RUN]),
        "smokelib-0.1.0-build-run-host-debug"
    );
}

/// `test.sourceScope`: a package's test units (here smokeapp's bin, recorded
/// as a test unit without `--test`, as an unharnessed test is) name its test
/// view; its other units, and other packages' units, keep the normal views.
#[test]
fn test_units_use_the_test_view() {
    let inputs_of = |test_view: bool| {
        let mut inputs = smoke_inputs();
        let Unit::Compile(c) = inputs.plan.units.get_mut(APP).unwrap() else {
            panic!()
        };
        c.test = true;
        if test_view {
            inputs.sources.workspace_test = ["smokeapp".into()].into();
        }
        inputs
    };
    let keys_of = |d: &Drv| -> Vec<String> {
        let Value::Parts { parts } = &d.attrs["BREAKBULK_UNIT"] else {
            panic!()
        };
        parts
            .iter()
            .filter_map(|p| match p {
                Part::Input { input, .. } if input.contains("src:") => Some(input.clone()),
                _ => None,
            })
            .collect()
    };
    let plain = instantiate(&inputs_of(false)).unwrap();
    let wide = instantiate(&inputs_of(true)).unwrap();
    let app = keys_of(&wide.units[APP]);
    assert!(app.contains(&"test-src:smokeapp".to_owned()), "{app:?}");
    assert!(!app.contains(&"src:smokeapp".to_owned()), "{app:?}");
    assert!(!keys_of(&plain.units[APP]).contains(&"test-src:smokeapp".to_owned()));
    // Every other unit is unchanged.
    for id in [LIB, SCRIPT, RUN] {
        assert_eq!(plain.units[id], wide.units[id], "{id}");
    }
}

/// Per-target views: a unit whose Cargo target has a view of its own names
/// it (a build-script run reads the package's view); a unit whose target is
/// not listed, or that the plan matched to none, names its package's view.
#[test]
fn units_use_their_targets_view() {
    let mut inputs = smoke_inputs();
    let target = |kind: &str, name: &str| {
        Some(CargoTarget {
            kind: kind.into(),
            name: name.into(),
        })
    };
    for (id, t) in [
        (SCRIPT, target("custom-build", "build-script-build")),
        (LIB, target("lib", "smokelib")),
        (APP, target("bin", "smokeapp")),
    ] {
        let Unit::Compile(c) = inputs.plan.units.get_mut(id).unwrap() else {
            panic!()
        };
        c.cargo_target = t;
        if id == APP {
            c.test = true;
        }
    }
    inputs.sources.workspace_test = ["smokeapp".into()].into();
    inputs.sources.workspace_targets = [(
        "smokelib".into(),
        ["custom-build/build-script-build".into()].into(),
    )]
    .into();
    inputs.sources.workspace_test_targets =
        [("smokeapp".into(), ["bin/smokeapp".into()].into())].into();
    let removed = |step: &str, path: &str| breakbulk_format::rendered::Removed {
        step: step.into(),
        paths: vec![path.into()],
        elsewhere: false,
    };
    inputs.sources.removed = [
        (
            "test-src:smokeapp#bin/smokeapp".into(),
            vec![removed("targetRoots", "smokeapp/src/bin/other.rs")],
        ),
        (
            "src:smokeapp".into(),
            vec![removed("testsDir", "smokeapp/tests")],
        ),
    ]
    .into();
    let out = instantiate(&inputs).unwrap();
    let keys_of = |d: &Drv| -> BTreeSet<String> {
        let Value::Parts { parts } = &d.attrs["BREAKBULK_UNIT"] else {
            panic!()
        };
        parts
            .iter()
            .filter_map(|p| match p {
                Part::Input { input, .. } if input.contains("src:") => Some(input.clone()),
                _ => None,
            })
            .collect()
    };
    let one = |k: &str| BTreeSet::from([k.to_owned()]);
    let script = "src:smokelib#custom-build/build-script-build";
    assert_eq!(keys_of(&out.units[SCRIPT]), one(script));
    // A run reads the package's view, not its script's.
    assert_eq!(keys_of(&out.units[RUN]), one("src:smokelib"));
    assert_eq!(keys_of(&out.units[LIB]), one("src:smokelib"));
    assert_eq!(
        keys_of(&out.units[APP]),
        one("test-src:smokeapp#bin/smokeapp")
    );
    let Value::Parts { parts } = &out.units[APP].attrs["BREAKBULK_UNIT"] else {
        panic!()
    };
    let text: String = parts
        .iter()
        .filter_map(|p| match p {
            Part::Literal(l) => Some(l.as_str()),
            _ => None,
        })
        .collect();
    // Its own view's steps, and those of the package's non-test view, for
    // a path into that.
    assert!(
        text.contains(r#""removed":[{"paths":["smokeapp/src/bin/other.rs"],"step":"targetRoots"},{"elsewhere":true,"paths":["smokeapp/tests"],"step":"testsDir"}]"#),
        "{text}"
    );
    assert!(!text.contains("predicted"), "{text}");

    // A build-script run with a view of its own takes it over the
    // package's; a predicted view's report names prediction.
    let run = "src:smokelib#run/custom-build/build-script-build";
    inputs
        .sources
        .workspace_targets
        .get_mut("smokelib")
        .unwrap()
        .insert("run/custom-build/build-script-build".into());
    inputs
        .sources
        .removed
        .insert(run.to_owned(), vec![removed("predictSources", "")]);
    let out = instantiate(&inputs).unwrap();
    assert_eq!(keys_of(&out.units[SCRIPT]), one(script));
    assert_eq!(keys_of(&out.units[RUN]), one(run));
    let literal = |id: &str| -> String {
        let Value::Parts { parts } = &out.units[id].attrs["BREAKBULK_UNIT"] else {
            panic!()
        };
        parts
            .iter()
            .filter_map(|p| match p {
                Part::Literal(l) => Some(l.as_str()),
                _ => None,
            })
            .collect()
    };
    assert!(
        literal(RUN).contains(r#""step":"predictSources""#),
        "{}",
        literal(RUN)
    );
    assert!(!literal(SCRIPT).contains("predicted"));
    assert!(!literal(RUN).contains("fallback"));

    // With what its own view left out: the run's view names it, and the
    // input that says whether prediction fell back.
    inputs
        .sources
        .fallback_removed
        .insert(run.to_owned(), vec![removed("testsDir", "smokelib/tests")]);
    let out = instantiate(&inputs).unwrap();
    let Value::Parts { parts } = &out.units[RUN].attrs["BREAKBULK_UNIT"] else {
        panic!()
    };
    let fell_back = keys::fell_back(run);
    assert!(
        parts
            .iter()
            .any(|p| matches!(p, Part::Input { input, .. } if *input == fell_back)),
        "{parts:?}"
    );
    let text: String = parts
        .iter()
        .filter_map(|p| match p {
            Part::Literal(l) => Some(l.as_str()),
            _ => None,
        })
        .collect();
    assert!(
        text.contains(r#""removed":[{"paths":["smokelib/tests"],"step":"testsDir"}]"#),
        "{text}"
    );
}

/// Wrapper config files: a unit whose program chain names the workspace
/// wrapper gets the config variable, in its package's tree; other units,
/// and the same unit without the variable, get nothing.
#[test]
fn wrapper_units_get_the_config_tree() {
    let driver = format!("{RUSTC}/bin/clippy-driver");
    let inputs_of = |var: Option<&str>| {
        let mut inputs = smoke_inputs();
        let Unit::Compile(c) = inputs.plan.units.get_mut(LIB).unwrap() else {
            panic!()
        };
        c.program
            .insert(0, breakbulk_format::Text::Literal(driver.clone()));
        inputs
            .toolchains
            .tools
            .insert("rustc-workspace-wrapper".into(), driver.clone());
        inputs.toolchains.wrapper_config_var = var.map(Into::into);
        inputs.sources.wrapper_config = ["smokelib".into(), "smokeapp".into()].into();
        inputs
    };
    let has_conf = |d: &Drv| {
        let Value::Parts { parts } = &d.attrs["BREAKBULK_UNIT"] else {
            panic!()
        };
        parts.iter().any(|p| match p {
            Part::Input { input, .. } => input == "wrapper-config:smokelib",
            _ => false,
        })
    };
    let with = instantiate(&inputs_of(Some("CLIPPY_CONF_DIR"))).unwrap();
    let without = instantiate(&inputs_of(None)).unwrap();
    assert!(has_conf(&with.units[LIB]));
    assert!(!has_conf(&without.units[LIB]));
    for id in [APP, SCRIPT, RUN] {
        assert!(!has_conf(&with.units[id]), "{id}");
        assert_eq!(with.units[id], without.units[id], "{id}");
    }
}

/// `cargo metadata` for the wrapper: a unit the workspace wrapper runs on,
/// of a member listed in `sources.wrapperCargo`, gets `CARGO` from that
/// member's input; other units, and the same unit unlisted, get nothing.
#[test]
fn wrapper_units_get_the_metadata_cargo() {
    let driver = format!("{RUSTC}/bin/clippy-driver");
    let inputs_of = |dirs: &[&str]| {
        let mut inputs = smoke_inputs();
        let Unit::Compile(c) = inputs.plan.units.get_mut(LIB).unwrap() else {
            panic!()
        };
        c.program
            .insert(0, breakbulk_format::Text::Literal(driver.clone()));
        inputs
            .toolchains
            .tools
            .insert("rustc-workspace-wrapper".into(), driver.clone());
        inputs.sources.wrapper_cargo = dirs.iter().map(|d| (*d).into()).collect();
        inputs
    };
    let has_cargo = |d: &Drv| {
        let Value::Parts { parts } = &d.attrs["BREAKBULK_UNIT"] else {
            panic!()
        };
        parts.iter().any(|p| match p {
            Part::Input { input, .. } => input == "wrapper-cargo:smokelib",
            _ => false,
        })
    };
    let with = instantiate(&inputs_of(&["smokelib", "smokeapp"])).unwrap();
    let unlisted = instantiate(&inputs_of(&["smokeapp"])).unwrap();
    let without = instantiate(&inputs_of(&[])).unwrap();
    assert!(has_cargo(&with.units[LIB]));
    assert!(!has_cargo(&unlisted.units[LIB]));
    assert_eq!(unlisted.units[LIB], without.units[LIB]);
    for id in [APP, SCRIPT, RUN] {
        assert!(!has_cargo(&with.units[id]), "{id}");
        assert_eq!(with.units[id], without.units[id], "{id}");
    }
}

/// Every unit of a repository package carries its source view, for the
/// hints: the view's root, and what each step left out of it and, for a
/// unit with another view, of the package's non-test view.
#[test]
fn source_views_reach_units() {
    let mut inputs = smoke_inputs();
    let Unit::Compile(c) = inputs.plan.units.get_mut(APP).unwrap() else {
        panic!()
    };
    c.test = true;
    inputs.sources.workspace_test = ["smokeapp".into()].into();
    let removed = |step: &str, path: &str| breakbulk_format::rendered::Removed {
        step: step.into(),
        paths: vec![path.into()],
        elsewhere: false,
    };
    inputs.sources.removed = BTreeMap::from([
        (
            "src:smokeapp".into(),
            vec![removed("testsDir", "smokeapp/tests")],
        ),
        (
            "src:smokelib".into(),
            vec![removed("testsDir", "smokelib/tests")],
        ),
        (
            "test-src:smokeapp".into(),
            vec![removed("mine", "smokeapp/docs")],
        ),
    ]);
    let out = instantiate(&inputs).unwrap();
    let text = |id: &str| {
        let Value::Parts { parts } = &out.units[id].attrs["BREAKBULK_UNIT"] else {
            panic!()
        };
        parts
            .iter()
            .map(|p| match p {
                Part::Literal(s) => s.clone(),
                Part::Input { input, .. } => format!("<{input}>"),
                other => format!("{other:?}"),
            })
            .collect::<String>()
    };
    assert!(
        text(LIB).contains(
            r#""view":{"packageDir":"smokelib","removed":[{"paths":["smokelib/tests"],"step":"testsDir"}],"root":"<src:smokelib>"}"#
        ),
        "{}",
        text(LIB)
    );
    assert!(
        text(APP).contains(
            r#""view":{"packageDir":"smokeapp","removed":[{"paths":["smokeapp/docs"],"step":"mine"},{"elsewhere":true,"paths":["smokeapp/tests"],"step":"testsDir"}],"root":"<test-src:smokeapp>"}"#
        ),
        "{}",
        text(APP)
    );
}

#[test]
fn undeclared_store_path_is_an_error() {
    let mut inputs = smoke_inputs();
    inputs.toolchains.tools.remove("rustc");
    let e = instantiate(&inputs).unwrap_err().0;
    assert!(
        e.contains("the store path /nix/store/00000000000000000000000000000000-rustc-1.99.0 is not a declared toolchain input"),
        "{e}"
    );
}

#[test]
fn tool_inside_a_store_path_and_longest_match() {
    let mut inputs = smoke_inputs();
    // A tool given as an executable path, and a shorter one that also
    // matches: the longest wins, and the rest of the path stays literal.
    inputs
        .toolchains
        .tools
        .insert("rustc-bin".into(), format!("{RUSTC}/bin/rustc"));
    let out = instantiate(&inputs).unwrap();
    let Value::Parts { parts } = &out.units[APP].attrs["BREAKBULK_UNIT"] else {
        panic!()
    };
    assert!(parts.contains(&Part::Input {
        input: "tool:rustc-bin".into(),
        json: false
    }));
    assert!(!parts.contains(&Part::Input {
        input: "tool:rustc".into(),
        json: false
    }));
    // Not a prefix at a path boundary: no match.
    let mut inputs = smoke_inputs();
    inputs
        .toolchains
        .tools
        .insert("rustc".into(), format!("{RUSTC}-x"));
    assert!(instantiate(&inputs).is_err());
}

#[test]
fn missing_source_view_is_an_error() {
    let mut inputs = smoke_inputs();
    inputs.sources.workspace.remove("smokeapp");
    let e = instantiate(&inputs).unwrap_err().0;
    assert!(
        e.contains("no source view for the package path+file:///build/skeleton/smokeapp#0.1.0 (directory `smokeapp`)"),
        "{e}"
    );
}

#[test]
fn token_prefix_avoids_plan_text() {
    let mut inputs = smoke_inputs();
    assert_eq!(token_prefix(&inputs), "@bb0:");
    let Unit::Compile(c) = inputs.plan.units.get_mut(APP).unwrap() else {
        panic!()
    };
    c.args
        .push(breakbulk_format::Arg::Literal("@bb0:0@".into()));
    assert_eq!(token_prefix(&inputs), "@bb1:");
    let out = instantiate(&inputs).unwrap();
    assert!(attr(&out.units[APP], "BREAKBULK_UNIT").contains("\"@bb0:0@\""));
}

#[test]
fn workspace_dirs() {
    let plan = smoke_plan();
    assert_eq!(
        workspace_dir(&plan, "path+file:///build/skeleton/a/b#x@0.1.0"),
        Some("a/b")
    );
    assert_eq!(
        workspace_dir(&plan, "path+file:///build/skeleton#0.1.0"),
        Some("")
    );
    assert_eq!(
        workspace_dir(&plan, "path+file:///build/skeletonx#0.1.0"),
        None
    );
    assert_eq!(workspace_dir(&plan, "registry+https://x#a@1.0.0"), None);
}

fn predicted(roots: Vec<PredictedRoot>) -> Option<PredictedRoots> {
    Some(PredictedRoots {
        variant: "dev".into(),
        roots,
    })
}

fn proot(target: &str, kind: RootKind, test: bool, rf: Option<&[&str]>) -> PredictedRoot {
    PredictedRoot {
        package: "smokeapp".into(),
        target: target.into(),
        kind,
        test,
        platform: Platform::Target,
        required_features: rf.map(|f| f.iter().map(|s| s.to_string()).collect()),
    }
}

#[test]
fn roots_without_prediction() {
    let out = instantiate(&smoke_inputs()).unwrap();
    assert_eq!(
        out.roots.keys().collect::<Vec<_>>(),
        ["smokeapp/bin/smokeapp"]
    );
    assert_eq!(
        out.roots["smokeapp/bin/smokeapp"].what,
        RootWhat::Unit {
            unit: APP.into(),
            output: "out".into()
        }
    );
}

#[test]
fn predicted_roots_and_stubs() {
    let mut inputs = smoke_inputs();
    inputs.roots = predicted(vec![
        proot("smokeapp", RootKind::Bin, false, None),
        proot("admin-cli", RootKind::Bin, false, Some(&["cli"])),
        proot("it", RootKind::Test, true, Some(&[])),
    ]);
    let out = instantiate(&inputs).unwrap();
    assert_eq!(
        out.roots.keys().collect::<Vec<_>>(),
        [
            "smokeapp/bin/admin-cli",
            "smokeapp/bin/smokeapp",
            "smokeapp/test/it"
        ]
    );
    let RootWhat::Stub { reason, stub } = &out.roots["smokeapp/bin/admin-cli"].what else {
        panic!()
    };
    assert_eq!(
        reason,
        "`admin-cli` was not built by Cargo in variant `dev`: required features `[cli]` not enabled"
    );
    assert_eq!(attr(stub, "message"), *reason);
    assert_eq!(attr(stub, "builder"), SHELL);
    assert_eq!(attr(stub, "name"), "smokeapp-bin-admin-cli-not-built");
    let Value::Strings(args) = &stub.attrs["args"] else {
        panic!()
    };
    assert!(args[1].contains("exit 1"));
    let RootWhat::Stub { reason, stub } = &out.roots["smokeapp/test/it"].what else {
        panic!()
    };
    assert_eq!(
        reason,
        "`it` was skipped: not built by Cargo in variant `dev`: Cargo did not select it"
    );
    let Value::Strings(args) = &stub.attrs["args"] else {
        panic!()
    };
    assert!(!args[1].contains("exit 1") && args[1].contains("$out"));
}

#[test]
fn unpredicted_root_is_an_error() {
    let mut inputs = smoke_inputs();
    inputs.roots = predicted(vec![proot("other", RootKind::Bin, false, None)]);
    let e = instantiate(&inputs).unwrap_err().0;
    assert!(e.contains("not predicted: smokeapp/bin/smokeapp."), "{e}");
    assert!(e.contains("plan roots:      smokeapp/bin/smokeapp"), "{e}");
    assert!(e.contains("predicted roots: smokeapp/bin/other"), "{e}");
    // A test root is a different root from the plain bin.
    inputs.roots = predicted(vec![proot("smokeapp", RootKind::Bin, true, None)]);
    let e = instantiate(&inputs).unwrap_err().0;
    assert!(
        e.contains("predicted roots: smokeapp/bin-test/smokeapp"),
        "{e}"
    );
}

#[test]
fn a_root_predicted_for_another_platform_is_an_error() {
    let mut inputs = smoke_inputs();
    let mut r = proot("smokeapp", RootKind::Bin, false, None);
    r.platform = Platform::Host;
    inputs.roots = predicted(vec![r]);
    let e = instantiate(&inputs).unwrap_err().0;
    assert!(
        e.contains(
            "the root smokeapp/bin/smokeapp is planned for the target platform, \
             but was predicted for the host platform"
        ),
        "{e}"
    );
}

#[test]
fn missing_tools_are_errors() {
    let mut inputs = smoke_inputs();
    inputs.toolchains.tools.remove(TOOL_SHELL);
    assert_eq!(
        instantiate(&inputs).unwrap_err().0,
        "toolchains.json: the tool `shell` is missing"
    );
}

/// The Nix side escapes `json` inputs with `builtins.toJSON`; it must match
/// `serde_json` byte for byte. The expected bytes are Nix's output (Determinate
/// Nix 3.22.2, Nix 2.35.2) for the same string: `"`, `\`, `\b`, `\f`, `\n`,
/// `\r`, `\t` short forms, other C0 controls as lowercase `\u00xx`, and DEL,
/// U+2028, non-ASCII and `/` verbatim.
#[test]
fn escaping_matches_nix_to_json() {
    let s = "a\"b\\c\n\t\r\u{1}\u{8}\u{c}\u{1f}\u{7f}\u{2028}é€😀/";
    let nix = "\"a\\\"b\\\\c\\n\\t\\r\\u0001\\b\\f\\u001f\u{7f}\u{2028}é€😀/\"";
    assert_eq!(serde_json::to_string(s).unwrap(), nix);
}

mod dynamic;

/// The smoke plan traced twice, as two variants' commands: every unit is
/// both commands', and each command has the root.
fn twice() -> Inputs {
    let mut inputs = smoke_inputs();
    let p = &mut inputs.plan;
    let all: BTreeSet<UnitId> = p.units.keys().cloned().collect();
    p.invocations = (0..2)
        .map(|_| breakbulk_format::Invocation {
            args: vec!["-p".into(), "smokeapp".into()],
            units: all.clone(),
        })
        .collect();
    let mut second: Vec<_> = p.roots.iter().cloned().collect();
    for r in &mut second {
        r.invocation = 1;
    }
    p.roots.extend(second);
    inputs
}

fn member(id: &str, invocation: usize, outputs: &str) -> crate::shape::Member {
    crate::shape::Member {
        id: id.into(),
        invocations: Some(vec![invocation]),
        roots: Some(PredictedRoots {
            variant: id.into(),
            roots: vec![
                proot("smokeapp", RootKind::Bin, false, None),
                proot("it", RootKind::Test, true, Some(&[])),
            ],
        }),
        outer: Some(crate::shape::Outer {
            name: "ws-x86_64-unknown-linux-gnu".into(),
            outputs: ["smokeapp/bin/smokeapp", "smokeapp/test/it"]
                .iter()
                .map(|n| {
                    (
                        n.to_string(),
                        format!("{outputs}{}.drv", n.replace('/', ".")),
                    )
                })
                .collect(),
            units: Some(format!("{outputs}units.drv")),
            runs: Some(format!("{outputs}runs.drv")),
            doctests: BTreeMap::new(),
            docs: None,
        }),
    }
}

#[test]
fn members_share_units_and_have_their_own_roots() {
    let inputs = twice();
    let (units, shape) =
        instantiate_members(&inputs, &[member("a", 0, "a-"), member("b", 1, "b-")]).unwrap();
    assert_eq!(units.units, instantiate(&smoke_inputs()).unwrap().units);
    assert_eq!(
        units.roots.keys().collect::<Vec<_>>(),
        [
            "a:smokeapp/bin/smokeapp",
            "a:smokeapp/test/it",
            "b:smokeapp/bin/smokeapp",
            "b:smokeapp/test/it"
        ]
    );
    assert_eq!(units.roots["b:smokeapp/bin/smokeapp"].invocation, 1);
    // Each variant's stub, named after it, under its id.
    assert_eq!(
        shape.nodes.keys().collect::<Vec<_>>(),
        ["a:stub:smokeapp/test/it", "b:stub:smokeapp/test/it"]
    );
    assert!(attr(&shape.nodes["b:stub:smokeapp/test/it"], "message").contains("variant `b`"));
    let names: Vec<String> = shape
        .wrappers
        .iter()
        .map(|(_, d, o)| format!("{o} {}", attr(d, "name")))
        .collect();
    assert!(names.contains(
        &"b-smokeapp.bin.smokeapp.drv ws-x86_64-unknown-linux-gnu-b-smokeapp.bin.smokeapp".into()
    ));
    assert_eq!(units.members["a"].len(), units.units.len());
    // One output for two members is an error.
    let e =
        instantiate_members(&inputs, &[member("a", 0, "x-"), member("b", 1, "x-")]).unwrap_err();
    assert!(e.0.contains("have the output"), "{e}");
    // A member that has the root from two of its commands.
    let mut both = member("a", 0, "a-");
    both.invocations = Some(vec![0, 1]);
    let e = instantiate_members(&inputs, &[both]).unwrap_err();
    assert!(e.0.contains("variant `a`") && e.0.contains("twice"), "{e}");
}
