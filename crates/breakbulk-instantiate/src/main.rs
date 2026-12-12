//! `breakbulk-instantiate --plan <plan.json> --sources <file>
//! --toolchains <file> --overrides <file> [--roots <file>] [--outer <file>]
//! [--members <file>] [--out <file>]`
//!
//! Writes `units.json` (IFD mode) to `--out`, or to `$out` when run as a
//! derivation builder. With `--outer` (`outer.json`, as dynamic mode's
//! outer derivation reads it), it also describes the root shape: the
//! wrappers and what they name ([`breakbulk_instantiate::shape`]).
//! `--members`, in place of `--roots` and `--outer`: a JSON list of
//! [`Member`]s, the variants whose commands the plan traced, each with its
//! commands, roots and outer.json.

use std::process::ExitCode;

use breakbulk_format::Plan;
use breakbulk_instantiate::shape::Member;
use breakbulk_instantiate::{Inputs, instantiate_members, members_of, to_json};

const USAGE: &str = "usage: breakbulk-instantiate --plan <plan.json> \
    --sources <sources.json> --toolchains <toolchains.json> --overrides <overrides.json> \
    [--roots <roots.json>] [--outer <outer.json>] [--members <members.json>] \
    [--out <units.json>]";

fn read(path: &str) -> Result<String, String> {
    std::fs::read_to_string(path).map_err(|e| format!("reading {path}: {e}"))
}

fn parse<T: serde::de::DeserializeOwned>(path: &str) -> Result<T, String> {
    serde_json::from_str(&read(path)?).map_err(|e| format!("{path}: {e}"))
}

fn run() -> Result<(), String> {
    let mut args = std::env::args().skip(1);
    let mut opts = std::collections::BTreeMap::new();
    while let Some(flag) = args.next() {
        let name = flag
            .strip_prefix("--")
            .filter(|n| {
                matches!(
                    *n,
                    "plan"
                        | "sources"
                        | "toolchains"
                        | "overrides"
                        | "roots"
                        | "outer"
                        | "members"
                        | "out"
                )
            })
            .ok_or_else(|| format!("unknown argument `{flag}`\n{USAGE}"))?;
        let value = args
            .next()
            .ok_or_else(|| format!("`{flag}` needs a value\n{USAGE}"))?;
        if opts.insert(name.to_owned(), value).is_some() {
            return Err(format!("`{flag}` given twice\n{USAGE}"));
        }
    }
    let need = |n: &str| {
        opts.get(n)
            .cloned()
            .ok_or_else(|| format!("missing --{n}\n{USAGE}"))
    };
    let plan_path = need("plan")?;
    let plan = Plan::from_json(&read(&plan_path)?).map_err(|e| format!("{plan_path}: {e}"))?;
    let inputs = Inputs {
        plan,
        sources: parse(&need("sources")?)?,
        toolchains: parse(&need("toolchains")?)?,
        overrides: parse(&need("overrides")?)?,
        roots: None,
    };
    let members: Vec<Member> = match opts.get("members") {
        Some(p) => {
            if opts.contains_key("roots") || opts.contains_key("outer") {
                return Err(format!(
                    "--members takes the place of --roots and --outer\n{USAGE}"
                ));
            }
            parse(p)?
        }
        None => members_of(
            opts.get("roots").map(|p| parse(p)).transpose()?,
            opts.get("outer").map(|p| parse(p)).transpose()?,
        ),
    };
    let (mut units, s) = instantiate_members(&inputs, &members).map_err(|e| e.to_string())?;
    units.nodes = s.nodes;
    units.wrappers = s.wrappers.into_iter().map(|(_, d, o)| (o, d)).collect();
    let out = match opts.get("out") {
        Some(o) => o.clone(),
        None => std::env::var("out").map_err(|_| "neither --out nor $out is set".to_owned())?,
    };
    std::fs::write(&out, to_json(&units)).map_err(|e| format!("writing {out}: {e}"))
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("breakbulk-instantiate: {e}");
            ExitCode::FAILURE
        }
    }
}
