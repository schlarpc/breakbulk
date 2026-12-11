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
use serde_json::Value;

use crate::Error;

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
    use serde_json::json;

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
