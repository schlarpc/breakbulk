//! `breakbulk-plan`: runs the user's cargo over the planning skeleton with
//! `breakbulk-shim` as its rustc wrapper, rustdoc and build-script stub, and
//! turns the records into `plan.json`
//! (`docs/src/explanation/internals/planner.md`).
//!
//! - [`trace`] runs cargo (and `cargo metadata`) and collects the records.
//! - [`graph`] turns records into units: identity, edges, sentinels, env.
//! - [`rewrite`] turns recorded paths into references.
//! - [`sentinel`] parses sentinel shapes.
//! - [`merge`] makes one plan of several Cargo commands' plans.
//! - [`describe`] names units in errors.
//! - [`target_spec`] reads what the plan takes from rustc's target spec.
//! - [`spec`] passes the toolchain spec's rustflags and linkers to Cargo,
//!   confirms they arrived, and rewrites same-triple host linkers.
//! - [`store_paths`] names the units' toolchain in place of the planning
//!   one, when they differ.

pub mod build_std;
pub mod describe;
pub mod golden;
pub mod graph;
pub mod merge;
pub mod records;
pub mod rewrite;
pub mod sentinel;
pub mod spec;
pub mod store_paths;
pub mod target_spec;
pub mod trace;
pub mod trim_paths;

use std::fmt;

use breakbulk_format::{Plan, ValidationOptions, validate};

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Error(pub String);

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for Error {}

#[macro_export]
#[doc(hidden)]
macro_rules! bail {
    ($($arg:tt)*) => {
        return Err($crate::Error(format!($($arg)*)))
    };
}

/// Trace, build the plan, and validate it.
pub fn plan(opts: &trace::Options) -> Result<Plan, Error> {
    plan_with_cargo_env(opts).map(|(p, _)| p)
}

/// The toolchain spec as Cargo environment configuration for the dev shell,
/// without tracing: it reads only the project's Cargo config files and asks
/// rustc (`-vV`, `--print cfg`), and never runs Cargo, so it works while
/// the manifests are broken. The same value as
/// [`plan_with_cargo_env`]'s.
///
/// With the toolchain's capabilities, it also exports
/// `CARGO_PROFILE_<P>_TRIM_PATHS=all` for each of `profiles` when the
/// planner would turn trim-paths on, by the same file-reading rule
/// ([`trim_paths::decide`]): the variable, like the planner's
/// `--config`, overrides the project's setting.
pub fn cargo_env(opts: &trace::Options, profiles: &[String]) -> Result<spec::CargoEnv, Error> {
    let mut env = spec::prepare_for(opts)?
        .map(|p| p.cargo_env())
        .unwrap_or_default();
    if let Some(caps) = &opts.capabilities {
        // A config file Cargo cannot read fails every Cargo command, but the
        // shell should still open for the user to fix it.
        let config = spec::ProjectConfig::of(opts).unwrap_or_else(|e| {
            env.warnings.push(format!(
                "{e}; treating the Cargo config as not setting trim-paths"
            ));
            Default::default()
        });
        let declared = trim_paths::declared(&trace::workspace_dir(opts), &config);
        env.warnings.extend(declared.warnings.iter().cloned());
        if trim_paths::decide(opts.trim_paths, caps.trim_paths, &declared)? {
            for p in profiles {
                env.env.insert(trim_paths_var(p), "all".into());
            }
        }
    }
    Ok(env)
}

/// The project's `build.target` (`--build-target-only`), merged across its
/// config files by Cargo's rules, as written; `None` when unset. The Nix
/// library reads it to choose a workspace's default target.
pub fn build_target(opts: &trace::Options) -> Result<Option<Vec<String>>, Error> {
    spec::ProjectConfig::of(opts)?.build_target()
}

/// `CARGO_PROFILE_<P>_TRIM_PATHS`: the profile name uppercased, `-` as `_`.
pub fn trim_paths_var(profile: &str) -> String {
    format!(
        "CARGO_PROFILE_{}_TRIM_PATHS",
        profile.to_ascii_uppercase().replace('-', "_")
    )
}

/// [`plan`], plus the toolchain spec as Cargo environment configuration for
/// the dev shell ([`spec::Prepared::cargo_env`]; empty without a spec).
pub fn plan_with_cargo_env(opts: &trace::Options) -> Result<(Plan, spec::CargoEnv), Error> {
    let prepared = spec::prepare_for(opts)?;
    let mut traced = opts.clone();
    if let Some(p) = &prepared {
        traced.configs.push(p.config.display().to_string());
    }
    if let Some(v) = trace::std_vendor(&traced)? {
        traced.configs.push(v.config.clone());
        traced.std_vendor = Some(v);
    }
    // Cargo's trim-paths ("trim-paths" in
    // docs/src/explanation/internals/planner.md): turned on with `--config`
    // unless the project's files declare it (or `--trim-paths` says
    // otherwise), when the toolchain has it (its capabilities). One trace
    // either way.
    let capabilities = trace::capabilities(opts)?;
    let declared = trim_paths::declared(
        &trace::workspace_dir(&traced),
        &spec::ProjectConfig::of(&traced)?,
    );
    for w in &declared.warnings {
        eprintln!("breakbulk-plan: warning: {w}");
    }
    let on = trim_paths::decide(opts.trim_paths, capabilities.trim_paths, &declared)?;
    if opts.trim_paths == trim_paths::Mode::Auto && !declared.places.is_empty() {
        eprintln!(
            "breakbulk-plan: the project declares trim-paths ({}); leaving it to the project",
            declared.places.join(", ")
        );
    }
    if on {
        traced = trace::with_trim_paths(&traced);
    }
    let t = trace::run(&traced).map_err(|e| {
        // Only a hint: the failure stands either way.
        if on && e.0.contains("trim-paths") {
            Error(format!(
                "{e}\nbreakbulk passed `--config profile.{}.trim-paths=\"all\"` because the \
                 toolchain's `trimPaths` capability says its Cargo has the setting; for a Cargo \
                 that rejects it, set `workspaces.<ws>.toolchain.facts.capabilities.trimPaths = false`",
                opts.profile
            ))
        } else {
            e
        }
    })?;
    let opts = &traced;
    if !t
        .invocations
        .iter()
        .all(|i| graph::trace_trims_paths(&i.records))
    {
        trace::check_location(opts, &t.metadata)?;
    }
    let several = t.invocations.len() > 1;
    // Each command's records become its plan on a thread of their own:
    // building a plan from the records takes about as long as Cargo's trace.
    let plans: Vec<Result<Plan, Error>> = std::thread::scope(|s| {
        let building: Vec<_> = t
            .invocations
            .iter()
            .zip(&opts.invocations)
            .map(|(traced, inv)| {
                let t = &t;
                s.spawn(move || {
                    let c = t.context(opts, &traced.target_dir)?;
                    graph::Builder::new(&c, &t.metadata, &traced.records)
                        .and_then(|b| b.plan())
                        .map_err(|e| {
                            if several {
                                Error(format!("`{}`: {e}", inv.args().join(" ")))
                            } else {
                                e
                            }
                        })
                })
            })
            .collect();
        building
            .into_iter()
            .map(|h| h.join().expect("a plan thread does not panic"))
            .collect()
    });
    let plans = plans.into_iter().collect::<Result<Vec<_>, _>>()?;
    let args: Vec<Vec<String>> = opts.invocations.iter().map(|i| i.args()).collect();
    let mut plan = merge::merge(plans, &args)?;
    if let Some(p) = &prepared {
        p.apply(&mut plan)?;
    }
    let plan = store_paths::rewrite_host(plan, &opts.host_store_paths)?;
    let plan = store_paths::rewrite(plan, &opts.store_paths)?;
    let mut cargo_env = prepared.as_ref().map(|p| p.cargo_env()).unwrap_or_default();
    if opts.trim_paths_default {
        cargo_env
            .env
            .insert(trim_paths_var(&opts.profile), "all".into());
    }
    let mut forbidden = opts.forbidden.clone();
    forbidden.push(opts.scratch.clone());
    validate(
        &plan,
        &ValidationOptions {
            forbidden_paths: forbidden,
        },
    )
    .map_err(|errs| {
        Error(format!(
            "the traced plan is invalid (Cargo {}):\n{}",
            t.cargo_version,
            errs.iter()
                .map(|e| format!("  {e}"))
                .collect::<Vec<_>>()
                .join("\n")
        ))
    })?;
    Ok((plan, cargo_env))
}
