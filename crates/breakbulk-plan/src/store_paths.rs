//! The units' builds in place of the planning machine's
//! (`--store-path PLANNING=UNIT`), when planning runs on another system
//! than the units: the plan names rustc, its sysroot, cargo, the rustc
//! drivers and a custom target's spec by their store paths ("Planning on
//! another system" in docs/src/explanation/internals/planner.md).
//!
//! Every string of the plan, keys included, is rewritten: store paths are
//! unique by their hash, so a planning machine's path never stands for
//! anything else. Not in the path rewriting of the records: the planner
//! compares recorded programs with the toolchain it runs (wrapper chains,
//! the rustdoc it put in `RUSTDOC`), which are the planning one's.

use breakbulk_format::Plan;
use breakbulk_trace::store_paths::to_unit;
use breakbulk_unit::spec::Platform;
use serde_json::Value;

use crate::Error;

/// `plan` with each pair's first store path replaced by its second in its
/// host units only (`--host-store-path PLANNING=UNIT`), and the host
/// units' `rust-src` remap so rewritten: the toolchain the plan was made
/// with builds its target units, and another one with the same rustc its
/// host units ("A toolchain per target" in
/// docs/src/explanation/internals/planner.md). Applied before
/// [`rewrite`], which then leaves those paths alone.
pub fn rewrite_host(mut plan: Plan, pairs: &[(String, String)]) -> Result<Plan, Error> {
    if pairs.iter().all(|(p, u)| p == u) {
        return Ok(plan);
    }
    for (id, unit) in plan.units.iter_mut() {
        if unit.platform != Platform::Host {
            continue;
        }
        let mut v = serde_json::to_value(&*unit).map_err(|e| Error(format!("unit {id}: {e}")))?;
        walk(&mut v, pairs);
        *unit = serde_json::from_value(v)
            .map_err(|e| Error(format!("unit {id}, store paths rewritten: {e}")))?;
    }
    let host = plan
        .remap
        .rust_src
        .as_ref()
        .map(|(from, to)| (to_unit(from, pairs), to.clone()));
    if host != plan.remap.rust_src {
        plan.remap.host_rust_src = host;
    }
    Ok(plan)
}

/// `plan` with each pair's first store path replaced by its second.
pub fn rewrite(plan: Plan, pairs: &[(String, String)]) -> Result<Plan, Error> {
    if pairs.iter().all(|(p, u)| p == u) {
        return Ok(plan);
    }
    let mut v = serde_json::to_value(&plan).map_err(|e| Error(format!("the plan: {e}")))?;
    walk(&mut v, pairs);
    serde_json::from_value(v).map_err(|e| Error(format!("the plan, store paths rewritten: {e}")))
}

fn walk(v: &mut Value, pairs: &[(String, String)]) {
    match v {
        Value::String(s) => *s = to_unit(s, pairs),
        Value::Array(a) => a.iter_mut().for_each(|x| walk(x, pairs)),
        Value::Object(o) => {
            for (k, mut x) in std::mem::take(o) {
                walk(&mut x, pairs);
                o.insert(to_unit(&k, pairs), x);
            }
        }
        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use breakbulk_format::Text;
    use serde_json::json;

    fn plan() -> Plan {
        let unit = |platform: &str| {
            json!({
                "kind": "compile",
                "package": "p",
                "crate": { "name": "p", "types": ["lib"], "edition": "2021" },
                "platform": platform,
                "program": ["/nix/store/aaaa-rustc/bin/rustc"],
                "args": [],
                "env": { "LD_LIBRARY_PATH": "/nix/store/aaaa-rustc/lib/rustlib/x/lib" },
                "envSplices": [],
                "cwd": { "crateSrc": "p", "rel": "" },
                "outputs": { "rlib": ["libp.rlib"] }
            })
        };
        serde_json::from_value(json!({
            "version": 7, "kind": "build", "cargo": "1", "nightlyFeaturesAllowed": false,
            "rustc": "1", "host": "x",
            "dylibPath": { "var": "LD_LIBRARY_PATH", "sep": ":" },
            "target": { "arg": "t", "shortName": "t", "debuginfo": { "splitDefault": "off", "artifacts": [] } },
            "variant": { "profile": "dev", "features": [], "mode": "build" },
            "skeletonRoot": "/build/skeleton",
            "remap": { "trimPaths": false, "rustSrc": ["/nix/store/aaaa-rustc/lib/rustlib/src/rust", "/rustc/h"] },
            "packages": {},
            "units": { "h": unit("host"), "t": unit("target") },
            "roots": []
        }))
        .unwrap()
    }

    #[test]
    fn host_units_only() {
        let pairs = [(
            "/nix/store/aaaa-rustc".to_owned(),
            "/nix/store/bbbb-rustc".to_owned(),
        )];
        let p = rewrite_host(plan(), &pairs).unwrap();
        assert_eq!(
            p.units["h"].program,
            [Text::Literal("/nix/store/bbbb-rustc/bin/rustc".into())]
        );
        assert_eq!(p.units["t"].program, plan().units["t"].program);
        assert_eq!(p.remap.rust_src, plan().remap.rust_src);
        assert_eq!(
            p.remap.host_rust_src,
            Some((
                "/nix/store/bbbb-rustc/lib/rustlib/src/rust".into(),
                "/rustc/h".into()
            ))
        );
        assert_eq!(rewrite_host(plan(), &[]).unwrap(), plan());
    }

    #[test]
    fn strings_and_keys() {
        let pairs = [(
            "/nix/store/aaaa-rustc".to_owned(),
            "/nix/store/bbbb-rustc".to_owned(),
        )];
        let mut v = json!({
            "/nix/store/aaaa-rustc/lib": ["-L", "/nix/store/aaaa-rustc/lib/rustlib/x/lib:/n"],
            "n": 1,
            "other": "/nix/store/cccc-rustc"
        });
        walk(&mut v, &pairs);
        assert_eq!(
            v,
            json!({
                "/nix/store/bbbb-rustc/lib": ["-L", "/nix/store/bbbb-rustc/lib/rustlib/x/lib:/n"],
                "n": 1,
                "other": "/nix/store/cccc-rustc"
            })
        );
    }
}
