//! The toolchain spec's share of planning ("Toolchain presets" in
//! `docs/src/explanation/internals/toolchains.md`, "Path rewriting" in
//! `docs/src/explanation/internals/planner.md`).
//!
//! The spec (`--spec FILE`, JSON) carries the target's extra rustflags, the
//! target linker and the host linker. Spec env never reaches Cargo; it is
//! added per unit by platform at instantiation.
//!
//! - **Rustflags.** Cargo takes rustflags from exactly one source
//!   (`extra_args` in Cargo's `core/compiler/build_context/target_info.rs`):
//!   `CARGO_ENCODED_RUSTFLAGS`, `RUSTFLAGS`, then `target.<triple>.rustflags`
//!   together with every matching `target.'cfg(…)'.rustflags` (used when
//!   their concatenation is non-empty), then `build.rustflags`. Arrays
//!   concatenate only within one key. The planner clears the environment,
//!   so [`ProjectConfig`] reads the project's config files and
//!   [`RustflagsKey::choose`] puts the spec's flags where they join the
//!   project's: under `build.rustflags` when the project uses that and no
//!   target rustflags apply, under `target.<triple>.rustflags` otherwise.
//! - **Linkers.** `target.<triple>.linker` for the target. When the host
//!   triple differs, `target.<host>.linker` for host units (Cargo applies
//!   `target.<host>` to host units while `target-applies-to-host` has its
//!   default). When they are the same triple Cargo gives the target linker
//!   to host units too; [`Prepared::apply`] then rewrites `-C linker=` on host
//!   compiles and `RUSTC_LINKER` on host runs, after checking each carries
//!   exactly the configured target linker.
//! - **Confirmation.** After the trace, [`Prepared::apply`] checks that every
//!   target compile unit carries the spec's rustflags (contiguously, as
//!   configured) and every project rustflag of the chosen source, and the
//!   spec's linker.

use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::str::FromStr;

use breakbulk_format::{Arg, Plan, Platform, Text, Unit};
use cargo_platform::{Cfg, CfgExpr};
use serde::Deserialize;

use crate::trace::Target;
use crate::{Error, bail, describe};

/// The spec file the Nix side writes.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Spec {
    /// Extra rustflags for target units.
    #[serde(default)]
    pub rustflags: Vec<String>,
    /// The target linker (a store path), or none.
    #[serde(default)]
    pub linker: Option<String>,
    /// The host linker (a store path), or none.
    #[serde(default)]
    pub host_linker: Option<String>,
}

impl Spec {
    pub fn read(path: &str) -> Result<Spec, Error> {
        let text =
            std::fs::read_to_string(path).map_err(|e| Error(format!("reading {path}: {e}")))?;
        serde_json::from_str(&text).map_err(|e| Error(format!("{path}: {e}")))
    }

    pub fn is_empty(&self) -> bool {
        self.rustflags.is_empty() && self.linker.is_none() && self.host_linker.is_none()
    }
}

/// Where the spec's rustflags go.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RustflagsKey {
    Build,
    Target,
}

/// The project's Cargo config files merged into one table, as Cargo merges
/// them, and what the planner and the dev shell ask of it.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ProjectConfig {
    /// The merged table, without `include`.
    pub table: toml::Table,
    /// The files read, in precedence order (lowest first).
    pub files: Vec<PathBuf>,
}

/// The list keys a higher layer replaces instead of extending (cargo
/// `crates/cargo-util-config/src/config_value.rs`, `NON_MERGEABLE_LISTS`;
/// `*` matches one key part).
const NON_MERGEABLE_LISTS: &[&str] = &[
    "credential-alias.*",
    "doc.browser",
    "host.runner",
    "registries.*.credential-provider",
    "registry.credential-provider",
    "target.*.runner",
];

fn desc(v: &toml::Value) -> &'static str {
    match v {
        toml::Value::String(_) => "a string",
        toml::Value::Integer(_) => "an integer",
        toml::Value::Float(_) => "a float",
        toml::Value::Boolean(_) => "a boolean",
        toml::Value::Datetime(_) => "a datetime",
        toml::Value::Array(_) => "an array",
        toml::Value::Table(_) => "a table",
    }
}

/// Merge `new`, a higher-precedence layer read from `what`, into `old`, as
/// Cargo's `ConfigValue::merge` does: tables merge key by key, arrays
/// concatenate lower precedence first (but see [`NON_MERGEABLE_LISTS`]),
/// any other value replaces; a table or an array merges with nothing else.
fn merge(
    old: &mut toml::Table,
    new: toml::Table,
    key: &mut Vec<String>,
    what: &str,
) -> Result<(), Error> {
    use toml::Value::{Array, Table};
    for (k, v) in new {
        key.push(k.clone());
        match old.get_mut(&k) {
            None => {
                old.insert(k, v);
            }
            Some(o) => match (o, v) {
                (Table(o), Table(v)) => merge(o, v, key, what)?,
                (Array(o), Array(v)) => {
                    let replaces = NON_MERGEABLE_LISTS.iter().any(|l| {
                        l.split('.').count() == key.len()
                            && l.split('.')
                                .zip(key.iter())
                                .all(|(p, k)| p == "*" || p == k)
                    });
                    if replaces {
                        *o = v;
                    } else {
                        o.extend(v);
                    }
                }
                (o @ (Table(_) | Array(_)), v) | (o, v @ (Table(_) | Array(_))) => bail!(
                    "{what}: `{}` is {} in one config file and {} in another, which Cargo \
                     does not merge",
                    key.join("."),
                    desc(o),
                    desc(&v)
                ),
                (o, v) => *o = v,
            },
        }
        key.pop();
    }
    Ok(())
}

/// `p` with `.` and `..` resolved lexically, as Cargo's `normalize_path`.
fn normalize(p: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for c in p.components() {
        match c {
            std::path::Component::ParentDir => {
                out.pop();
            }
            std::path::Component::CurDir => {}
            c => out.push(c),
        }
    }
    out
}

/// A config string list: a whitespace-separated string or an array of
/// strings (Cargo's `StringList`).
fn string_list(v: &toml::Value, what: &str) -> Result<Vec<String>, Error> {
    match v {
        toml::Value::String(s) => Ok(s.split_whitespace().map(str::to_owned).collect()),
        toml::Value::Array(a) => a
            .iter()
            .map(|x| match x {
                toml::Value::String(s) => Ok(s.clone()),
                _ => Err(Error(format!("{what}: expected a string in the array"))),
            })
            .collect(),
        _ => bail!("{what}: expected a string or an array of strings"),
    }
}

impl ProjectConfig {
    /// Read the config files Cargo reads when started in `cwd`: every
    /// `.cargo/config.toml` (or `.cargo/config`, which wins when both exist)
    /// from `cwd` up to `/`, with their `include`s, and `$CARGO_HOME`'s
    /// (`cargo_home`). Deeper files take precedence (cargo
    /// `crates/cargo-util-config/src/loader.rs`: `walk_tree`,
    /// `get_file_path`). An included file is a layer just below the file
    /// that includes it, its path relative to that file's directory
    /// (`load_unmerged_file`, `DetailedIncludeConfig::resolve_path`).
    pub fn read(cwd: &Path, cargo_home: Option<&Path>) -> Result<ProjectConfig, Error> {
        let mut dirs: Vec<PathBuf> = cwd.ancestors().map(|d| d.join(".cargo")).collect();
        if let Some(home) = cargo_home
            && !dirs.iter().any(|d| d == home)
        {
            dirs.push(home.to_owned());
        }
        // Lowest precedence first: home, then from `/` down to `cwd`.
        let mut files = Vec::new();
        for dir in dirs.iter().rev() {
            for name in ["config", "config.toml"] {
                let p = dir.join(name);
                if p.is_file() {
                    files.push(p);
                    break;
                }
            }
        }
        let mut cfg = ProjectConfig::default();
        for f in &files {
            cfg.load(f, &mut Vec::new())?;
        }
        Ok(cfg)
    }

    /// [`read`](Self::read) for the planner's workspace, then the variant's
    /// `--cargo-config` file as the highest layer, merged by the same rules
    /// (cargo `GlobalContext::merge_cli_args`; `--config` values outrank
    /// files), its `include`s first.
    pub fn of(opts: &crate::trace::Options) -> Result<ProjectConfig, Error> {
        ProjectConfig::read(&crate::trace::workspace_dir(opts), None)?
            .with_cli(opts.cargo_config.as_deref().map(Path::new))
    }

    /// This config with a `--config` file over it (see [`of`](Self::of)).
    pub(crate) fn with_cli(mut self, file: Option<&Path>) -> Result<ProjectConfig, Error> {
        if let Some(f) = file {
            self.load(f, &mut Vec::new())?;
        }
        Ok(self)
    }

    fn load(&mut self, path: &Path, seen: &mut Vec<PathBuf>) -> Result<(), Error> {
        if seen.iter().any(|s| s == path) {
            bail!("config `include` cycle at {}", path.display());
        }
        seen.push(path.to_owned());
        let text = std::fs::read_to_string(path)
            .map_err(|e| Error(format!("reading {}: {e}", path.display())))?;
        let mut table: toml::Table =
            toml::from_str(&text).map_err(|e| Error(format!("{}: {e}", path.display())))?;
        let what = path.display().to_string();
        if let Some(inc) = table.remove("include") {
            let dir = path.parent().unwrap_or(Path::new("/"));
            let entries: Vec<(String, bool)> = match inc {
                toml::Value::String(s) => vec![(s, false)],
                toml::Value::Array(a) => a
                    .iter()
                    .map(|x| match x {
                        toml::Value::String(s) => Ok((s.clone(), false)),
                        toml::Value::Table(t) => {
                            let p = t.get("path").and_then(|p| p.as_str()).ok_or_else(|| {
                                Error(format!("{what}: `include` entry without a `path`"))
                            })?;
                            let optional =
                                t.get("optional").and_then(|o| o.as_bool()).unwrap_or(false);
                            Ok((p.to_owned(), optional))
                        }
                        _ => Err(Error(format!("{what}: malformed `include`"))),
                    })
                    .collect::<Result<_, _>>()?,
                _ => bail!("{what}: malformed `include`"),
            };
            for (rel, optional) in entries {
                if !rel.ends_with(".toml") {
                    bail!("{what}: Cargo takes only `.toml` files in `include`, not `{rel}`");
                }
                let p = normalize(&dir.join(rel));
                if optional && !p.exists() {
                    continue;
                }
                self.load(&p, seen)?;
            }
        }
        merge(&mut self.table, table, &mut Vec::new(), &what)?;
        self.files.push(path.to_owned());
        seen.pop();
        Ok(())
    }

    fn get(&self, key: &[&str]) -> Option<&toml::Value> {
        let (first, rest) = key.split_first()?;
        rest.iter()
            .try_fold(self.table.get(*first)?, |v, k| v.get(k))
    }

    /// `build.rustflags`, when set.
    pub fn build_rustflags(&self) -> Result<Option<Vec<String>>, Error> {
        self.get(&["build", "rustflags"])
            .map(|v| string_list(v, "Cargo config: build.rustflags"))
            .transpose()
    }

    /// `target.<key>.rustflags` by key (a triple or `cfg(…)`).
    pub fn target_rustflags(&self) -> Result<BTreeMap<String, Vec<String>>, Error> {
        let Some(toml::Value::Table(targets)) = self.table.get("target") else {
            return Ok(BTreeMap::new());
        };
        targets
            .iter()
            .filter_map(|(k, t)| Some((k, t.get("rustflags")?)))
            .map(|(k, r)| {
                let v = string_list(r, &format!("Cargo config: target.{k}.rustflags"))?;
                Ok((k.clone(), v))
            })
            .collect()
    }

    /// The `[env]` table's variables, with their `force` flag: `NAME =
    /// "value"`, or `NAME = { value, force, relative }` (Cargo's
    /// `EnvConfigValue`).
    pub fn env(&self) -> Result<BTreeMap<String, bool>, Error> {
        let env = match self.table.get("env") {
            None => return Ok(BTreeMap::new()),
            Some(toml::Value::Table(env)) => env,
            Some(_) => bail!("Cargo config: `env` is not a table"),
        };
        env.iter()
            .map(|(k, v)| {
                let force = match v {
                    toml::Value::String(_) => false,
                    toml::Value::Table(t) => match t.get("force") {
                        Some(toml::Value::Boolean(f)) => *f,
                        None => false,
                        Some(_) => bail!("Cargo config: env.{k}.force: expected a boolean"),
                    },
                    _ => bail!("Cargo config: env.{k}: expected a string or a table"),
                };
                Ok((k.clone(), force))
            })
            .collect()
    }

    /// `build.target` as written: a triple, `host-tuple` or a `.json` path
    /// (Cargo's `BuildTargetConfig`).
    pub fn build_target(&self) -> Result<Option<Vec<String>>, Error> {
        let Some(t) = self.get(&["build", "target"]) else {
            return Ok(None);
        };
        // One target, not a whitespace-separated list: a string is a
        // single value (Cargo's `BuildTargetConfigInner::One`).
        Ok(Some(match t {
            toml::Value::String(s) => vec![s.clone()],
            _ => string_list(t, "Cargo config: build.target")?,
        }))
    }

    /// Whether the config turns on `-Zbuild-std` (`[unstable] build-std`).
    pub fn uses_build_std(&self) -> bool {
        self.get(&["unstable", "build-std"]).is_some()
    }

    /// The `trim-paths` keys under `[profile]`
    /// ([`crate::trim_paths::in_table`]).
    pub fn trim_paths_keys(&self) -> Vec<String> {
        crate::trim_paths::in_table(&self.table)
    }

    /// The `[env]` variables Cargo sets on the processes it starts, when its
    /// own environment has the variables `cargo_env`: every one with
    /// `force`, and the others only when Cargo's environment lacks them
    /// (`GlobalContext::env_config`; the Cargo book's `[env]` section).
    pub fn applied_env(&self, cargo_env: &BTreeSet<String>) -> Result<BTreeSet<String>, Error> {
        Ok(self
            .env()?
            .into_iter()
            .filter(|(k, force)| *force || !cargo_env.contains(k))
            .map(|(k, _)| k)
            .collect())
    }
}

/// A function answering `rustc --print cfg --target <triple> <flags>`.
pub type CfgQuery<'a> = dyn FnMut(&[String]) -> Result<Vec<Cfg>, Error> + 'a;

/// What Cargo's rustflags for target units come to.
#[derive(Clone, Debug, PartialEq, Eq)]
struct Effective {
    /// The key Cargo took them from (`None`: no rustflags at all).
    source: Option<RustflagsKey>,
    /// The project's share of them (the spec's flags left out).
    project: Vec<String>,
}

impl ProjectConfig {
    /// Cargo's rustflags for target units when the spec's flags `spec` are
    /// added under `key` with `--config`, as `TargetInfo::new` computes
    /// them (Cargo's `core/compiler/build_context/target_info.rs`): the
    /// flags without `cfg(…)` keys (`extra_args` with no cfg), then
    /// `rustc --print=cfg` *with those flags*, then the flags again with
    /// the matching `cfg(…)` keys; when they changed, one more query with
    /// the new flags, and Cargo keeps the flags of its last query. So a
    /// rustflag that changes the cfg (`-C target-feature=+avx2`,
    /// `--cfg x`) selects the `target.'cfg(…)'` keys it matches.
    fn effective(
        &self,
        spec: &[String],
        key: RustflagsKey,
        short_name: &str,
        query: &mut CfgQuery,
    ) -> Result<Effective, Error> {
        let target_rustflags = self.target_rustflags()?;
        let build_rustflags = self.build_rustflags()?;
        // `extra_args`: (all flags, the project's share and source).
        let extra = |cfg: Option<&[Cfg]>| -> Result<(Vec<String>, Effective), Error> {
            let mut project = target_rustflags
                .get(short_name)
                .cloned()
                .unwrap_or_default();
            let mut all = project.clone();
            if key == RustflagsKey::Target {
                all.extend(spec.iter().cloned());
            }
            if let Some(cfg) = cfg {
                let more = cfg_flags(&target_rustflags, cfg);
                project.extend(more.iter().cloned());
                all.extend(more);
            }
            if !all.is_empty() {
                let source = Some(RustflagsKey::Target);
                return Ok((all, Effective { source, project }));
            }
            if build_rustflags.is_some() || (key == RustflagsKey::Build && !spec.is_empty()) {
                let project = build_rustflags.clone().unwrap_or_default();
                let mut all = project.clone();
                if key == RustflagsKey::Build {
                    all.extend(spec.iter().cloned());
                }
                let source = Some(RustflagsKey::Build);
                return Ok((all, Effective { source, project }));
            }
            let project = Vec::new();
            Ok((
                Vec::new(),
                Effective {
                    source: None,
                    project,
                },
            ))
        };
        let mut flags = extra(None)?;
        if !target_rustflags.keys().any(|k| k.starts_with("cfg(")) {
            // No key depends on the cfg; a query would change nothing.
            return Ok(flags.1);
        }
        for turn in 0..2 {
            let cfg = query(&flags.0)?;
            let new = extra(Some(&cfg))?;
            if new.0 == flags.0 {
                flags = new;
                break;
            }
            // Two turns without a fixed point: Cargo warns and keeps the
            // flags of its last query.
            if turn == 0 {
                flags = new;
            }
        }
        Ok(flags.1)
    }
}

/// The flags of every `target.'cfg(…)'` key of `target_rustflags` matching
/// `cfg`, in key order (Cargo's `target_cfgs` is a `BTreeMap`). A key that
/// does not parse matches nothing, as in Cargo (`CfgExpr::matches_key`).
fn cfg_flags(target_rustflags: &BTreeMap<String, Vec<String>>, cfg: &[Cfg]) -> Vec<String> {
    target_rustflags
        .iter()
        .filter(|(key, _)| CfgExpr::matches_key(key, cfg))
        .flat_map(|(_, v)| v.iter().cloned())
        .collect()
}

impl RustflagsKey {
    /// Where the spec's flags `spec` join the project's, and the project's
    /// flags Cargo will use (to confirm in the trace): `build.rustflags`
    /// when Cargo, given the spec's flags there, still takes its flags from
    /// `build.rustflags`; `target.<short name>.rustflags` otherwise (the
    /// target's [`Target::short_name`]). `query` answers `rustc --print
    /// cfg` for a set of flags.
    pub fn choose(
        project: &ProjectConfig,
        spec: &[String],
        short_name: &str,
        query: &mut CfgQuery,
    ) -> Result<(RustflagsKey, Vec<String>), Error> {
        if project.build_rustflags()?.is_some() {
            let e = project.effective(spec, RustflagsKey::Build, short_name, query)?;
            if e.source == Some(RustflagsKey::Build) {
                return Ok((RustflagsKey::Build, e.project));
            }
        }
        let e = project.effective(spec, RustflagsKey::Target, short_name, query)?;
        Ok((RustflagsKey::Target, e.project))
    }
}

fn toml_str(s: &str) -> String {
    serde_json::to_string(s).expect("strings serialize")
}

fn toml_list(v: &[String]) -> String {
    format!(
        "[{}]",
        v.iter().map(|s| toml_str(s)).collect::<Vec<_>>().join(", ")
    )
}

/// The `--config` file for a spec.
pub fn config_text(spec: &Spec, key: RustflagsKey, target: &Target, host: &str) -> String {
    let mut target_table = Vec::new();
    let mut out = String::new();
    if !spec.rustflags.is_empty() {
        match key {
            RustflagsKey::Build => {
                out.push_str(&format!(
                    "[build]\nrustflags = {}\n",
                    toml_list(&spec.rustflags)
                ));
            }
            RustflagsKey::Target => {
                target_table.push(format!("rustflags = {}", toml_list(&spec.rustflags)));
            }
        }
    }
    if let Some(l) = &spec.linker {
        target_table.push(format!("linker = {}", toml_str(l)));
    }
    if !target_table.is_empty() {
        out.push_str(&format!(
            "[target.{}]\n{}\n",
            toml_str(&target.short_name),
            target_table.join("\n")
        ));
    }
    if host != target.short_name
        && let Some(l) = &spec.host_linker
    {
        out.push_str(&format!(
            "[target.{}]\nlinker = {}\n",
            toml_str(host),
            toml_str(l)
        ));
    }
    out
}

/// The spec's `--config` as Cargo's environment configuration, for the dev
/// shell ("Dev shell" in `docs/src/explanation/internals/nix-library.md`):
/// local Cargo given these
/// variables applies the spec as the planner's `--config` does. Cargo
/// appends an environment list to the config files' list for the same key
/// (`GlobalContext::get_cv_with_env`, "Lists are always merged"), as it
/// appends a `--config` list, so the project's own flags stay first.
///
/// An environment list is split on whitespace, so a flag containing
/// whitespace cannot be passed this way; such flags are returned as
/// warnings instead.
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize)]
pub struct CargoEnv {
    pub env: BTreeMap<String, String>,
    pub warnings: Vec<String>,
}

/// `CARGO_TARGET_<SHORT NAME>_<KEY>`: a target's short name (a triple, or
/// a `.json` spec's stem, [`Target::short_name`]) uppercased, with `-` and
/// `.` as `_` (Cargo's `ConfigKey::as_env_key`).
pub fn target_env_var(short_name: &str, key: &str) -> String {
    let t: String = short_name
        .chars()
        .map(|c| match c {
            '-' | '.' => '_',
            c => c.to_ascii_uppercase(),
        })
        .collect();
    format!("CARGO_TARGET_{t}_{key}")
}

impl Prepared {
    pub fn cargo_env(&self) -> CargoEnv {
        let mut out = CargoEnv::default();
        if !self.spec.rustflags.is_empty() {
            let var = match self.key {
                RustflagsKey::Build => "CARGO_BUILD_RUSTFLAGS".to_owned(),
                RustflagsKey::Target => target_env_var(&self.target.short_name, "RUSTFLAGS"),
            };
            let (ok, bad): (Vec<&String>, Vec<&String>) = self
                .spec
                .rustflags
                .iter()
                .partition(|f| !f.contains(char::is_whitespace));
            for f in bad {
                out.warnings.push(format!(
                    "the rustflag `{f}` contains whitespace; {var} cannot carry it"
                ));
            }
            let joined: Vec<&str> = ok.iter().map(|s| s.as_str()).collect();
            out.env.insert(var, joined.join(" "));
        }
        if let Some(l) = &self.spec.linker {
            out.env
                .insert(target_env_var(&self.target.short_name, "LINKER"), l.clone());
        }
        if let Some(l) = &self.spec.host_linker {
            if self.host != self.target.short_name {
                out.env
                    .insert(target_env_var(&self.host, "LINKER"), l.clone());
            } else if self.spec.linker.as_ref() != Some(l) {
                out.warnings.push(format!(
                    "the host linker {l} differs from the target linker on the same triple; \
                     local Cargo gives build scripts the target linker"
                ));
            }
        }
        out
    }
}

/// `rustc --print cfg --target <triple> <flags>`, started in `cwd`, as
/// Cargo queries it (with the rustflags, `TargetInfo::new`). Cargo drops
/// `proc_macro` from the answer (`not_user_specific_cfg`).
pub fn target_cfg(
    rustc: &str,
    triple: &str,
    flags: &[String],
    cwd: &Path,
) -> Result<Vec<Cfg>, Error> {
    let out = Command::new(rustc)
        .args(["--print", "cfg", "--target", triple])
        .args(flags)
        .current_dir(cwd)
        .env_clear()
        .envs(std::env::var_os("PATH").map(|p| ("PATH", p)))
        .output()
        .map_err(|e| Error(format!("running {rustc} --print cfg: {e}")))?;
    if !out.status.success() {
        bail!(
            "{rustc} --print cfg --target {triple} {} failed: {}",
            flags.join(" "),
            String::from_utf8_lossy(&out.stderr)
        );
    }
    parse_print_cfg(&String::from_utf8_lossy(&out.stdout))
}

/// The lines of `rustc --print cfg`, without `proc_macro`, as Cargo reads
/// them (`TargetInfo::new`, `not_user_specific_cfg`).
fn parse_print_cfg(text: &str) -> Result<Vec<Cfg>, Error> {
    let mut cfg = Vec::new();
    for line in text.lines() {
        let c = Cfg::from_str(line)
            .map_err(|e| Error(format!("rustc --print cfg: cannot parse `{line}`: {e}")))?;
        if !matches!(&c, Cfg::Name(n) if *n == "proc_macro") {
            cfg.push(c);
        }
    }
    Ok(cfg)
}

/// What planning needs from the spec, prepared before the trace.
#[derive(Clone, Debug)]
pub struct Prepared {
    pub spec: Spec,
    pub key: RustflagsKey,
    /// The host triple, for the host linker.
    pub host: String,
    pub target: Target,
    /// The project's rustflags of the chosen source.
    pub project_flags: Vec<String>,
    /// The generated `--config` file.
    pub config: PathBuf,
}

/// Choose the key for the project's config `project` (read in `cwd`),
/// write the `--config` file into `scratch`.
pub fn prepare(
    spec: Spec,
    project: &ProjectConfig,
    cwd: &Path,
    rustc: &str,
    target: &Target,
    host: &str,
    scratch: &Path,
) -> Result<Prepared, Error> {
    let mut seen: BTreeMap<Vec<String>, Vec<Cfg>> = BTreeMap::new();
    let mut query = |flags: &[String]| -> Result<Vec<Cfg>, Error> {
        if let Some(c) = seen.get(flags) {
            return Ok(c.clone());
        }
        let c = target_cfg(rustc, &target.arg, flags, cwd)?;
        seen.insert(flags.to_vec(), c.clone());
        Ok(c)
    };
    let (key, project_flags) =
        RustflagsKey::choose(project, &spec.rustflags, &target.short_name, &mut query)?;
    let config = scratch.join("breakbulk-spec.toml");
    std::fs::write(&config, config_text(&spec, key, target, host))
        .map_err(|e| Error(format!("writing {}: {e}", config.display())))?;
    Ok(Prepared {
        spec,
        key,
        host: host.to_owned(),
        target: target.clone(),
        project_flags,
        config,
    })
}

/// The host triple from `rustc -vV`.
pub fn host_triple(rustc: &str) -> Result<String, Error> {
    let out = Command::new(rustc)
        .arg("-vV")
        .env_clear()
        .envs(std::env::var_os("PATH").map(|p| ("PATH", p)))
        .output()
        .map_err(|e| Error(format!("running {rustc} -vV: {e}")))?;
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .find_map(|l| l.strip_prefix("host: "))
        .map(|h| h.trim().to_owned())
        .ok_or_else(|| Error(format!("`{rustc} -vV` names no host")))
}

/// [`prepare`] for the planner's options, when they name a spec.
pub fn prepare_for(opts: &crate::trace::Options) -> Result<Option<Prepared>, Error> {
    let Some(path) = &opts.spec else {
        return Ok(None);
    };
    let spec = Spec::read(path)?;
    if spec.is_empty() {
        return Ok(None);
    }
    let scratch = Path::new(&opts.scratch);
    std::fs::create_dir_all(scratch)
        .map_err(|e| Error(format!("creating {}: {e}", scratch.display())))?;
    let cwd = crate::trace::workspace_dir(opts);
    let project = ProjectConfig::of(opts)?;
    let host = match &opts.host {
        Some(h) => h.clone(),
        None => host_triple(&opts.rustc)?,
    };
    prepare(
        spec,
        &project,
        &cwd,
        &opts.rustc,
        &opts.target,
        &host,
        scratch,
    )
    .map(Some)
}

fn literal(a: &Arg) -> Option<&str> {
    match a {
        Arg::Literal(s) => Some(s),
        _ => None,
    }
}

/// The positions of `-C linker=…` (two arguments or one) in `args`, with
/// the value.
fn linker_args(args: &[Arg]) -> Vec<(usize, bool, String)> {
    let mut out = Vec::new();
    for (i, a) in args.iter().enumerate() {
        let Some(s) = literal(a) else { continue };
        if s == "-C"
            && let Some(v) = args
                .get(i + 1)
                .and_then(literal)
                .and_then(|n| n.strip_prefix("linker="))
        {
            out.push((i + 1, false, v.to_owned()));
        } else if let Some(v) = s.strip_prefix("-Clinker=") {
            out.push((i, true, v.to_owned()));
        }
    }
    out
}

fn contains_run(hay: &[&str], needle: &[String]) -> bool {
    needle.is_empty()
        || hay
            .windows(needle.len())
            .any(|w| w.iter().zip(needle).all(|(a, b)| *a == b))
}

impl Prepared {
    /// Confirm the spec arrived, and rewrite host linkers for same-triple
    /// targets.
    pub fn apply(&self, plan: &mut Plan) -> Result<(), Error> {
        let same = self.host == self.target.short_name;
        let rewrite = match (&self.spec.linker, &self.spec.host_linker) {
            (Some(t), Some(h)) if same && t != h => Some((t.clone(), h.clone())),
            _ => None,
        };
        let mut problems = Vec::new();
        for (id, unit) in plan.units.iter_mut() {
            let subject = describe::unit(id, unit);
            match unit {
                Unit::Compile(c) if c.platform == Platform::Target => {
                    let lits: Vec<&str> = c.args.iter().filter_map(literal).collect();
                    if !contains_run(&lits, &self.spec.rustflags) {
                        problems.push((
                            subject.clone(),
                            format!(
                                "the spec's rustflags {:?} did not arrive",
                                self.spec.rustflags
                            ),
                        ));
                    }
                    let missing: Vec<&String> = self
                        .project_flags
                        .iter()
                        .filter(|f| !lits.contains(&f.as_str()))
                        .collect();
                    if !missing.is_empty() {
                        problems.push((
                            subject.clone(),
                            format!("the project's rustflags {missing:?} did not arrive"),
                        ));
                    }
                    if let Some(l) = &self.spec.linker {
                        let got = linker_args(&c.args);
                        if got.len() != 1 || &got[0].2 != l {
                            problems.push((
                                subject,
                                format!(
                                    "expected one `-C linker={l}`, found {:?}",
                                    got.iter().map(|g| &g.2).collect::<Vec<_>>()
                                ),
                            ));
                        }
                    }
                }
                Unit::Compile(c) => {
                    let Some((t, h)) = &rewrite else { continue };
                    let got = linker_args(&c.args);
                    match got.as_slice() {
                        [(i, joined, v)] if v == t => {
                            c.args[*i] = Arg::Literal(if *joined {
                                format!("-Clinker={h}")
                            } else {
                                format!("linker={h}")
                            });
                        }
                        _ => problems.push((
                            subject,
                            format!(
                                "expected exactly one `-C linker={t}` (the target linker Cargo \
                                 gives host units on a same-triple target), found {:?}",
                                got.iter().map(|g| &g.2).collect::<Vec<_>>()
                            ),
                        )),
                    }
                }
                Unit::Run(r) if r.platform == Platform::Host => {
                    let Some((t, h)) = &rewrite else { continue };
                    match r.env.get("RUSTC_LINKER") {
                        Some(Text::Literal(v)) if v == t => {
                            r.env
                                .insert("RUSTC_LINKER".into(), Text::Literal(h.clone()));
                        }
                        other => problems.push((
                            subject,
                            format!("expected RUSTC_LINKER={t}, found {other:?}"),
                        )),
                    }
                }
                Unit::Run(_) | Unit::Doctest(_) | Unit::Doc(_) => {}
            }
        }
        if !problems.is_empty() {
            bail!(
                "the toolchain spec did not reach the traced units as configured (Cargo {}, \
                 rustflags under {}):\n  {}",
                plan.cargo,
                match self.key {
                    RustflagsKey::Build => "build.rustflags".to_owned(),
                    RustflagsKey::Target => {
                        format!("target.{}.rustflags", self.target.short_name)
                    }
                },
                describe::grouped(problems).join("\n  ")
            );
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cfgs() -> Vec<Cfg> {
        parse_print_cfg(
            "debug_assertions\npanic=\"unwind\"\nproc_macro\ntarget_arch=\"x86_64\"\ntarget_os=\"linux\"\nunix\n",
        )
        .unwrap()
    }

    #[test]
    fn cfg_expressions() {
        let c = cfgs();
        let m = |s: &str| CfgExpr::matches_key(&format!("cfg({s})"), &c);
        assert!(!c.iter().any(|c| *c == Cfg::from_str("proc_macro").unwrap()));
        assert!(m("unix"));
        assert!(!m("windows"));
        assert!(m("target_os = \"linux\""));
        assert!(m("all(unix, target_arch=\"x86_64\")"));
        assert!(!m("all(unix, target_arch=\"aarch64\")"));
        assert!(m("any(windows, unix)"));
        assert!(m("not(windows)"));
        assert!(m("true"));
        assert!(!m("false"));
        assert!(m("all()"));
        assert!(!m("any()"));
        // Cargo ignores a key that does not parse.
        assert!(!m("all(unix"));
        assert!(!m("not(unix, windows)"));
    }

    fn dir(files: &[(&str, &str)]) -> PathBuf {
        static N: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
        let d = std::env::temp_dir().join(format!(
            "bb-spec-{}-{}",
            std::process::id(),
            N.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&d);
        for (p, text) in files {
            let p = d.join(p);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, text).unwrap();
        }
        d
    }

    fn read(d: &Path, sub: &str) -> ProjectConfig {
        // Only files under `d` (the temp dir's ancestors have none in a
        // sandbox; outside one they are filtered out here).
        let mut c = ProjectConfig::read(&d.join(sub), None).unwrap();
        let keep: Vec<PathBuf> = c
            .files
            .iter()
            .filter(|f| f.starts_with(d))
            .cloned()
            .collect();
        assert_eq!(
            keep, c.files,
            "unexpected config files outside the test dir"
        );
        c.files = keep;
        c
    }

    #[test]
    fn cargo_env_for_the_dev_shell() {
        let prepared = |key, host: &str| Prepared {
            spec: Spec {
                rustflags: vec![
                    "-C".into(),
                    "target-feature=+crt-static".into(),
                    "a b".into(),
                ],
                linker: Some("/nix/store/x-cc/bin/cc".into()),
                host_linker: Some("/nix/store/y-cc/bin/cc".into()),
            },
            key,
            host: host.into(),
            target: Target::triple("aarch64-unknown-linux-musl"),
            project_flags: vec![],
            config: PathBuf::new(),
        };
        let e = prepared(RustflagsKey::Target, "x86_64-unknown-linux-gnu").cargo_env();
        assert_eq!(
            e.env,
            BTreeMap::from([
                (
                    "CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER".into(),
                    "/nix/store/x-cc/bin/cc".into()
                ),
                (
                    "CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS".into(),
                    "-C target-feature=+crt-static".into()
                ),
                (
                    "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER".into(),
                    "/nix/store/y-cc/bin/cc".into()
                ),
            ])
        );
        assert_eq!(e.warnings.len(), 1, "{:?}", e.warnings);
        let e = prepared(RustflagsKey::Build, "aarch64-unknown-linux-musl").cargo_env();
        assert_eq!(
            e.env["CARGO_BUILD_RUSTFLAGS"],
            "-C target-feature=+crt-static"
        );
        // Same triple, different host linker: not expressible.
        assert_eq!(e.warnings.len(), 2, "{:?}", e.warnings);
        // A `.json` target: its stem names the variables.
        let e = Prepared {
            target: Target::new("/specs/thumbv7em-board.json", Path::new("/")),
            ..prepared(RustflagsKey::Target, "x86_64-unknown-linux-gnu")
        }
        .cargo_env();
        assert_eq!(
            e.env.keys().collect::<Vec<_>>(),
            [
                "CARGO_TARGET_THUMBV7EM_BOARD_LINKER",
                "CARGO_TARGET_THUMBV7EM_BOARD_RUSTFLAGS",
                "CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER",
            ]
        );
    }

    #[test]
    fn env_table() {
        let d = dir(&[
            (
                ".cargo/config.toml",
                "[env]\nPLAIN = \"a\"\nFORCED = { value = \"b\", force = true }\n\
                 PATH = \"/nope\"\nHOME = { value = \"/h\", force = true }\n\
                 LATER = \"x\"\n",
            ),
            (
                "ws/.cargo/config.toml",
                "[env]\nREL = { value = \"d\", relative = true }\n\
                 FORCED = { value = \"c\" }\nLATER = \"y\"\n",
            ),
        ]);
        let c = read(&d, "ws");
        assert_eq!(
            c.env().unwrap(),
            BTreeMap::from([
                ("FORCED".into(), true),
                ("HOME".into(), true),
                ("LATER".into(), false),
                ("PATH".into(), false),
                ("PLAIN".into(), false),
                ("REL".into(), false),
            ])
        );
        let cargo_env: BTreeSet<String> = ["PATH", "HOME", "LATER"]
            .into_iter()
            .map(String::from)
            .collect();
        assert_eq!(
            c.applied_env(&cargo_env)
                .unwrap()
                .into_iter()
                .collect::<Vec<_>>(),
            ["FORCED", "HOME", "PLAIN", "REL"]
        );
        // A table and a string do not merge; Cargo fails too.
        let d = dir(&[
            (".cargo/config.toml", "[env]\nX = { value = \"a\" }\n"),
            ("ws/.cargo/config.toml", "[env]\nX = \"b\"\n"),
        ]);
        let e = ProjectConfig::read(&d.join("ws"), None).unwrap_err();
        assert!(
            e.0.contains("`env.X` is a table in one config file and a string in another"),
            "{e}"
        );
    }

    /// The variant's `--cargo-config` file is the highest layer: its arrays
    /// follow the files', its strings replace theirs, its `[env]` adds to
    /// theirs, and its `build.rustflags` move the spec's flags under
    /// `build.rustflags`, as Cargo then reads them.
    #[test]
    fn cli_config_layer() {
        let t = "x86_64-unknown-linux-gnu";
        let d = dir(&[
            (
                "ws/.cargo/config.toml",
                "[build]\nrustflags = [\"-Cproject\"]\ntarget = \"a\"\n[env]\nPROJECT = \"p\"\n",
            ),
            (
                "variant.toml",
                "\"build\" = { \"rustflags\" = [\"--cfg\", \"variant\"], \"target\" = \"b\" }\n\
                 \"env\" = { \"VARIANT\" = { \"value\" = \"v\", \"force\" = true } }\n",
            ),
            ("bare/.keep", ""),
        ]);
        let cli = d.join("variant.toml");
        let c = read(&d, "ws").with_cli(Some(&cli)).unwrap();
        assert_eq!(
            c.build_rustflags().unwrap(),
            Some(vec!["-Cproject".into(), "--cfg".into(), "variant".into()])
        );
        assert_eq!(c.build_target().unwrap(), Some(vec!["b".into()]));
        assert_eq!(
            c.env().unwrap(),
            BTreeMap::from([("PROJECT".into(), false), ("VARIANT".into(), true)])
        );
        assert_eq!(c.files.last(), Some(&cli));

        // A project without rustflags: the spec's flags go under
        // `build.rustflags` only because the variant's file sets it.
        assert_eq!(
            choose(&read(&d, "bare"), t).unwrap().0,
            RustflagsKey::Target
        );
        let c = read(&d, "bare").with_cli(Some(&cli)).unwrap();
        assert_eq!(
            choose(&c, t).unwrap(),
            (RustflagsKey::Build, vec!["--cfg".into(), "variant".into()])
        );
    }

    fn choose(c: &ProjectConfig, t: &str) -> Result<(RustflagsKey, Vec<String>), Error> {
        RustflagsKey::choose(c, &[], t, &mut |_| Ok(cfgs()))
    }

    /// A stand-in for `rustc --print cfg`: `cfgs()` plus what the flags
    /// add (`--cfg NAME`, `-C target-feature=+F`), recording each query.
    fn fake_rustc(queries: &mut Vec<Vec<String>>, flags: &[String]) -> Vec<Cfg> {
        queries.push(flags.to_vec());
        let mut c = cfgs();
        for w in flags.windows(2) {
            match (w[0].as_str(), w[1].as_str()) {
                ("--cfg", n) => c.push(Cfg::from_str(n).unwrap()),
                ("-C", f) => {
                    if let Some(f) = f.strip_prefix("target-feature=+") {
                        c.push(Cfg::from_str(&format!("target_feature=\"{f}\"")).unwrap());
                    }
                }
                _ => {}
            }
        }
        c
    }

    #[test]
    fn cfg_keys_see_the_rustflags() {
        let t = "x86_64-unknown-linux-gnu";
        let avx2: Vec<String> = vec!["-C".into(), "target-feature=+avx2".into()];
        let run = |c: &ProjectConfig, spec: &[String]| {
            let mut q = Vec::new();
            let r = RustflagsKey::choose(c, spec, t, &mut |f| Ok(fake_rustc(&mut q, f))).unwrap();
            (r, q)
        };

        // The spec's target feature turns on a cfg key: under
        // build.rustflags, Cargo would query with build + spec, match the
        // key and drop build (and the spec) for it. So the spec goes under
        // the target key, and the cfg key's flags are the project's.
        let d = dir(&[(
            ".cargo/config.toml",
            "[build]\nrustflags = [\"--cfg\", \"b\"]\n\
             [target.'cfg(target_feature = \"avx2\")']\nrustflags = [\"--cfg\", \"has_avx2\"]\n",
        )]);
        let c = read(&d, "");
        let ((key, project), q) = run(&c, &avx2);
        assert_eq!(key, RustflagsKey::Target);
        assert_eq!(project, ["--cfg", "has_avx2"]);
        // Build attempt: build + spec, then the cfg key alone (no fixed
        // point after two turns). Target attempt: the spec, then the spec
        // plus the cfg key (fixed point).
        assert_eq!(
            q,
            [
                vec!["--cfg", "b", "-C", "target-feature=+avx2"],
                vec!["--cfg", "has_avx2"],
                vec!["-C", "target-feature=+avx2"],
                vec!["-C", "target-feature=+avx2", "--cfg", "has_avx2"],
            ]
        );
        // Without the spec, no cfg key matches.
        assert_eq!(
            run(&c, &[]).0,
            (RustflagsKey::Build, vec!["--cfg".into(), "b".into()])
        );

        // A project `--cfg` in the target key selects a cfg key; the
        // query that settles it carries both.
        let d = dir(&[(
            ".cargo/config.toml",
            "[target.x86_64-unknown-linux-gnu]\nrustflags = [\"--cfg\", \"special\"]\n\
             [target.'cfg(special)']\nrustflags = [\"-Cs\"]\n\
             [target.'cfg(not(special))']\nrustflags = [\"-Cn\"]\n",
        )]);
        let ((key, project), q) = run(&read(&d, ""), &avx2);
        assert_eq!(key, RustflagsKey::Target);
        assert_eq!(project, ["--cfg", "special", "-Cs"]);
        assert_eq!(q[0], ["--cfg", "special", "-C", "target-feature=+avx2"]);

        // A cfg key that the spec's flags turn off: under build.rustflags
        // the query sees the spec's feature, so `not(…)` does not match
        // and build.rustflags (with the spec) stays in effect.
        let d = dir(&[(
            ".cargo/config.toml",
            "[build]\nrustflags = [\"-Cb\"]\n\
             [target.'cfg(not(target_feature = \"avx2\"))']\nrustflags = [\"-Cno\"]\n",
        )]);
        let ((key, project), _) = run(&read(&d, ""), &avx2);
        assert_eq!((key, project), (RustflagsKey::Build, vec!["-Cb".into()]));
    }

    #[test]
    fn key_choice() {
        let t = "x86_64-unknown-linux-gnu";
        // Arrays concatenate, the shallower file's first.
        let d = dir(&[
            (".cargo/config.toml", "[build]\nrustflags = [\"-Ca\"]\n"),
            (
                "ws/.cargo/config.toml",
                "[build]\nrustflags = [\"--cfg\", \"x\"]\n",
            ),
        ]);
        let c = read(&d, "ws");
        assert_eq!(
            choose(&c, t).unwrap(),
            (
                RustflagsKey::Build,
                vec!["-Ca".into(), "--cfg".into(), "x".into()]
            )
        );

        // A deeper string replaces a string (observed with Cargo 1.99).
        let d = dir(&[
            (
                ".cargo/config.toml",
                "[build]\nrustflags = \"-C a  -C b\"\n[target.x86_64-unknown-linux-gnu]\nrustflags = \"--cfg t1\"\n",
            ),
            (
                "ws/.cargo/config.toml",
                "[build]\nrustflags = \"--cfg x\"\n[target.x86_64-unknown-linux-gnu]\nrustflags = \"--cfg t2\"\n",
            ),
        ]);
        let c = read(&d, "ws");
        assert_eq!(
            c.build_rustflags().unwrap(),
            Some(vec!["--cfg".into(), "x".into()])
        );
        assert_eq!(
            choose(&c, t).unwrap(),
            (RustflagsKey::Target, vec!["--cfg".into(), "t2".into()])
        );

        // A string and an array do not merge; Cargo fails too.
        let d = dir(&[
            (".cargo/config.toml", "[build]\nrustflags = \"-Ca\"\n"),
            ("ws/.cargo/config.toml", "[build]\nrustflags = [\"-Cb\"]\n"),
        ]);
        let e = ProjectConfig::read(&d.join("ws"), None).unwrap_err();
        assert!(e.0.contains("string in one config file"), "{e}");

        let d = dir(&[(
            ".cargo/config.toml",
            "[build]\nrustflags = [\"-Cb\"]\n[target.'cfg(windows)']\nrustflags = [\"-Cw\"]\n",
        )]);
        let c = read(&d, "");
        assert_eq!(
            choose(&c, t).unwrap().0,
            RustflagsKey::Build,
            "a cfg key that does not match leaves build.rustflags in effect"
        );

        let d = dir(&[(
            ".cargo/config.toml",
            "[build]\nrustflags = [\"-Cb\"]\n[target.'cfg(unix)']\nrustflags = [\"-Cu\"]\n",
        )]);
        let c = read(&d, "");
        assert_eq!(
            choose(&c, t).unwrap(),
            (RustflagsKey::Target, vec!["-Cu".into()])
        );

        // An empty target list is "no target flags" to Cargo.
        let d = dir(&[(
            ".cargo/config.toml",
            "[build]\nrustflags = [\"-Cb\"]\n[target.x86_64-unknown-linux-gnu]\nrustflags = []\n",
        )]);
        assert_eq!(choose(&read(&d, ""), t).unwrap().0, RustflagsKey::Build);

        // `.cargo/config` wins over `.cargo/config.toml`; includes load
        // before the including file.
        let d = dir(&[
            (
                ".cargo/config",
                "include = [\"more.toml\"]\n[build]\nrustflags = [\"-C2\"]\n",
            ),
            (
                ".cargo/config.toml",
                "[target.x86_64-unknown-linux-gnu]\nrustflags = [\"-Cno\"]\n",
            ),
            (".cargo/more.toml", "[build]\nrustflags = [\"-C1\"]\n"),
        ]);
        assert_eq!(
            choose(&read(&d, ""), t).unwrap(),
            (RustflagsKey::Build, vec!["-C1".into(), "-C2".into()])
        );

        let d = dir(&[("x/.keep", "")]);
        assert_eq!(
            choose(&read(&d, "x"), t).unwrap(),
            (RustflagsKey::Target, vec![])
        );
    }

    #[test]
    fn config_file() {
        let spec = Spec {
            rustflags: vec!["-C".into(), "target-feature=+crt-static".into()],
            linker: Some("/nix/store/x-cc/bin/cc".into()),
            host_linker: Some("/nix/store/y-cc/bin/cc".into()),
        };
        let t = config_text(
            &spec,
            RustflagsKey::Target,
            &Target::triple("aarch64-unknown-linux-gnu"),
            "x86_64-unknown-linux-gnu",
        );
        let v: toml::Table = toml::from_str(&t).unwrap();
        assert_eq!(
            v["target"]["aarch64-unknown-linux-gnu"]["rustflags"]
                .as_array()
                .unwrap()
                .len(),
            2
        );
        assert_eq!(
            v["target"]["x86_64-unknown-linux-gnu"]["linker"].as_str(),
            Some("/nix/store/y-cc/bin/cc")
        );
        let t = config_text(
            &spec,
            RustflagsKey::Build,
            &Target::triple("x86_64-unknown-linux-gnu"),
            "x86_64-unknown-linux-gnu",
        );
        let v: toml::Table = toml::from_str(&t).unwrap();
        assert!(v["build"]["rustflags"].is_array());
        assert_eq!(
            v["target"]["x86_64-unknown-linux-gnu"]["linker"].as_str(),
            Some("/nix/store/x-cc/bin/cc"),
            "same triple: only the target linker is configured; host units are rewritten"
        );
        // A `.json` target: keyed by the spec's stem, as Cargo reads it.
        let board = Target::new("/specs/my-board.json", Path::new("/"));
        let t = config_text(
            &spec,
            RustflagsKey::Target,
            &board,
            "x86_64-unknown-linux-gnu",
        );
        let v: toml::Table = toml::from_str(&t).unwrap();
        assert_eq!(
            v["target"]["my-board"]["linker"].as_str(),
            Some("/nix/store/x-cc/bin/cc")
        );
        assert!(v["target"]["my-board"]["rustflags"].is_array());
        assert_eq!(
            v["target"]["x86_64-unknown-linux-gnu"]["linker"].as_str(),
            Some("/nix/store/y-cc/bin/cc")
        );
    }

    #[test]
    fn linker_positions() {
        let args = vec![
            Arg::Literal("-C".into()),
            Arg::Literal("linker=/a".into()),
            Arg::Literal("-Clinker=/b".into()),
        ];
        assert_eq!(
            linker_args(&args),
            vec![(1, false, "/a".into()), (2, true, "/b".into())]
        );
    }

    /// The merged table: an include path is relative to the including
    /// file's directory and must name a `.toml` file; tables merge key by
    /// key; a runner list is replaced, not extended; other values replace.
    #[test]
    fn merged_table() {
        let d = dir(&[
            (
                ".cargo/config.toml",
                "[target.x]\nrunner = [\"a\"]\nrustflags = [\"-C1\"]\n[build]\njobs = 2\n",
            ),
            (
                "ws/.cargo/config.toml",
                "include = [\"../shared/./x.toml\"]\n[target.x]\nrunner = [\"b\"]\n",
            ),
            (
                "ws/shared/x.toml",
                "[target.x]\nrustflags = [\"-C2\"]\n[build]\njobs = \"default\"\n",
            ),
        ]);
        let c = read(&d, "ws");
        let t: toml::Table = toml::from_str(
            "[target.x]\nrunner = [\"b\"]\nrustflags = [\"-C1\", \"-C2\"]\n\
             [build]\njobs = \"default\"\n",
        )
        .unwrap();
        assert_eq!(c.table, t);
        assert_eq!(c.files[1], d.join("ws/shared/x.toml"));

        let d = dir(&[(".cargo/config.toml", "include = [\"x.conf\"]\n")]);
        let e = ProjectConfig::read(&d, None).unwrap_err();
        assert!(e.0.contains("only `.toml` files"), "{e}");
    }

    /// `build.target` merges as Cargo's `ConfigValue::merge` does: a deeper
    /// file's string replaces a string, arrays concatenate (lower precedence
    /// first), a string and an array fail; a string is one value, even with
    /// spaces in it.
    #[test]
    fn build_target_merge() {
        let d = dir(&[
            (
                ".cargo/config.toml",
                "[build]\ntarget = \"x86_64-unknown-uefi\"\n",
            ),
            (
                "ws/.cargo/config.toml",
                "[build]\ntarget = \"aarch64-unknown-uefi\"\n",
            ),
        ]);
        assert_eq!(
            read(&d, "ws").build_target().unwrap(),
            Some(vec!["aarch64-unknown-uefi".into()])
        );
        assert_eq!(
            read(&d, "").build_target().unwrap(),
            Some(vec!["x86_64-unknown-uefi".into()])
        );

        let d = dir(&[
            (".cargo/config.toml", "[build]\ntarget = [\"a\"]\n"),
            (
                "ws/.cargo/config.toml",
                "[build]\ntarget = [\"b\", \"host-tuple\"]\n",
            ),
        ]);
        assert_eq!(
            read(&d, "ws").build_target().unwrap(),
            Some(vec!["a".into(), "b".into(), "host-tuple".into()])
        );

        let d = dir(&[
            (".cargo/config.toml", "[build]\ntarget = \"a\"\n"),
            ("ws/.cargo/config.toml", "[build]\ntarget = [\"b\"]\n"),
        ]);
        let e = ProjectConfig::read(&d.join("ws"), None).unwrap_err();
        assert!(
            e.0.contains("`build.target` is a string in one config file"),
            "{e}"
        );

        let d = dir(&[(".cargo/config.toml", "[build]\njobs = 4\n")]);
        assert_eq!(read(&d, "").build_target().unwrap(), None);
    }
}
