//! `compile` mode: one rustc invocation.
//!
//! 1. Set up the environment contract ([`crate::env`]).
//! 2. Symlink every dependency's crate file into `$TMPDIR/deps` (those the
//!    unit lists, and those its dependencies' manifests name; see
//!    [`crate::manifest`]), with the side files the unit's `beside` rules
//!    keep next to them, and pass it as the one `-L dependency=`.
//! 3. Expand splice points from the referenced runs' `flags` outputs.
//! 4. Add path remapping (`--remap-path-prefix`, `--remap-path-scope`).
//! 5. Point `--out-dir` at `$TMPDIR/out` and run the program.
//! 6. Print the `rendered` text of rustc's JSON diagnostics; drop artifact
//!    notifications.
//! 7. Move every file rustc wrote where the unit's first matching output
//!    rule sends it ([`OutputRule`]): a crate file into its output (a bin
//!    under Cargo's uplifted name), debuginfo into `debug`, a driver's
//!    files beside their crate file, dep-info nowhere.
//! 8. For a library, write its own manifest into its `rmeta` output.
//!
//! The plan carries no `--out-dir`, no `-L dependency=` and no
//! `-C incremental`: those name Cargo's shared target directory, which does
//! not exist here. Finding one is an error, not something to rewrite.

use std::collections::{BTreeMap, BTreeSet};
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::Stdio;

use crate::diag::{Line, classify};
use crate::directives::BuildOutput;
use crate::env::{CFlags, Outer, capture_layer, layered};
use crate::process::{command, describe_status, shell_words};
use crate::run::option_prefix;
use crate::spec::{
    FileMatch, OutputInto, OutputRule, Platform, RenderedArg, RenderedCompile, SpliceKind,
};
use crate::splice::{expand_args, expand_dylib_path, expand_env};
use crate::{Error, io_err, manifest, read_directives, repository_paths, view_hints};

/// The directories a compile works in, under `$TMPDIR`.
#[derive(Clone, Debug)]
pub struct WorkDirs {
    pub deps: PathBuf,
    pub out: PathBuf,
}

impl WorkDirs {
    pub fn under(tmp: &Path) -> WorkDirs {
        WorkDirs {
            deps: tmp.join("deps"),
            out: tmp.join("out"),
        }
    }
}

/// A fully expanded invocation.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Invocation {
    pub argv: Vec<String>,
    pub env: BTreeMap<String, String>,
    pub cwd: PathBuf,
}

/// Reject literal arguments that name Cargo's target directory or conflict
/// with what `breakbulk-unit` adds.
pub fn check_args(c: &RenderedCompile) -> Result<(), Error> {
    let lits: Vec<&str> = c
        .args
        .iter()
        .map(|a| match a {
            RenderedArg::Literal(s) => s.as_str(),
            RenderedArg::Splice(_) | RenderedArg::SearchPaths(_) | RenderedArg::Runner(_) => "",
        })
        .collect();
    let bad = |what: &str, arg: &str| {
        Err(Error(format!(
            "the unit's arguments already contain {what} (`{arg}`); the plan must leave it to breakbulk-unit"
        )))
    };
    for (i, a) in lits.iter().enumerate() {
        let next = lits.get(i + 1).copied().unwrap_or("");
        if *a == "--out-dir" || a.starts_with("--out-dir=") {
            return bad("an output directory", a);
        }
        let codegen = match *a {
            "-C" | "--codegen" => Some(next),
            _ => a
                .strip_prefix("-C")
                .or_else(|| a.strip_prefix("--codegen=")),
        };
        if let Some(cg) = codegen
            && cg.trim_start().starts_with("incremental")
        {
            return bad("incremental compilation", cg);
        }
        let search = match *a {
            "-L" => Some(next),
            _ => a.strip_prefix("-L"),
        };
        if let Some(s) = search
            && s.starts_with("dependency=")
        {
            return bad("a dependency search path", s);
        }
        if c.remap_scope.is_some()
            && (*a == "--remap-path-scope" || a.starts_with("--remap-path-scope="))
        {
            return bad("a remap scope", a);
        }
    }
    Ok(())
}

/// The arguments `breakbulk-unit` appends to every compile.
pub fn added_args(c: &RenderedCompile, dirs: &WorkDirs) -> Vec<String> {
    let mut args = vec![
        "--out-dir".to_owned(),
        dirs.out.display().to_string(),
        "-L".to_owned(),
        format!("dependency={}", dirs.deps.display()),
    ];
    for (from, to) in &c.remap {
        args.push(format!("--remap-path-prefix={from}={to}"));
    }
    // With Cargo's trim-paths, `remap` is empty and the pairs are in the
    // arguments; a scope still applies to them.
    if let Some(scope) = &c.remap_scope {
        args.push(format!("--remap-path-scope={scope}"));
    }
    args
}

/// Read the `directives.json` of every run the unit splices from.
pub fn load_directives(c: &RenderedCompile) -> Result<BTreeMap<String, BuildOutput>, Error> {
    let flags: BTreeSet<&str> = c
        .args
        .iter()
        .flat_map(|a| match a {
            RenderedArg::Splice(s) => vec![s.splice.as_str()],
            RenderedArg::SearchPaths(p) => p.search_paths_of.iter().map(String::as_str).collect(),
            RenderedArg::Literal(_) | RenderedArg::Runner(_) => vec![],
        })
        .chain(c.env_splices.iter().map(|s| s.splice.as_str()))
        .chain(c.dylib_path_from.iter().map(String::as_str))
        .collect();
    flags
        .into_iter()
        .map(|f| Ok((f.to_owned(), read_directives(Path::new(f))?)))
        .collect()
}

/// Expand the unit into the command to run.
pub fn invocation(
    c: &RenderedCompile,
    outer: &Outer,
    directives: &BTreeMap<String, BuildOutput>,
    dirs: &WorkDirs,
) -> Result<Invocation, Error> {
    check_args(c)?;
    if c.program.is_empty() {
        return Err(Error::new("the unit has an empty program"));
    }
    let lookup = |f: &str| directives.get(f);
    let mut argv = c.program.clone();
    argv.extend(expand_args(&c.args, lookup)?);
    argv.extend(added_args(c, dirs));
    let (layer_env, env_append) = c.layered_env();
    let mut unit_env = expand_env(&layer_env, &c.env_splices, lookup)?;
    expand_dylib_path(
        &mut unit_env,
        c.dylib_path.as_ref(),
        &c.dylib_path_from,
        lookup,
    )?;
    let capture = capture_layer(c.env_capture.as_deref(), &c.link_captures)?;
    let cflags = CFlags {
        random_seed: c.seed.clone(),
        prefix_maps: c.remap.clone(),
    };
    Ok(Invocation {
        argv,
        env: layered(outer, capture.as_ref(), &unit_env, &env_append, &cflags),
        cwd: PathBuf::from(&c.cwd),
    })
}

/// Create `dir` afresh, holding a symlink to each dependency file, and to
/// each file beside it whose name is its stem and one of `beside` (the
/// suffixes of the unit's [`OutputInto::Beside`] rules). rustc records a crate it finds
/// here under this directory's path, not the real one, and a driver
/// that looks beside a loaded crate (Verus's `<stem>.vir`, through
/// `used_crate_source`) looks here.
pub fn link_deps(deps: &[String], beside: &[&str], dir: &Path) -> Result<(), Error> {
    fresh_dir(dir)?;
    let mut seen: BTreeMap<&str, &str> = BTreeMap::new();
    for d in deps {
        let path = Path::new(d);
        let name = path
            .file_name()
            .and_then(|n| n.to_str())
            .ok_or_else(|| Error(format!("dependency path `{d}` has no file name")))?;
        if let Some(prev) = seen.insert(name, d) {
            if prev == d {
                continue;
            }
            return Err(Error(format!(
                "two dependencies have the file name `{name}`: {prev} and {d}"
            )));
        }
        if !path.exists() {
            return Err(Error(format!("dependency {d} does not exist")));
        }
        symlink(path, &dir.join(name))?;
        let stem = name.rsplit_once('.').map_or(name, |(s, _)| s);
        for suffix in beside {
            let side = format!("{stem}{suffix}");
            let (from, to) = (path.with_file_name(&side), dir.join(&side));
            // An rlib and an rmeta of one crate share the stem.
            if from.exists() && to.symlink_metadata().is_err() {
                symlink(&from, &to)?;
            }
        }
    }
    Ok(())
}

/// The suffixes of a unit's [`OutputInto::Beside`] rules, for [`link_deps`].
pub fn beside_suffixes(rules: &[OutputRule]) -> Vec<&str> {
    rules
        .iter()
        .filter_map(|r| match (&r.matches, &r.into) {
            (FileMatch::Suffix(s), OutputInto::Beside) => Some(s.as_str()),
            _ => None,
        })
        .collect()
}

/// The files the unit stores in derivation output `output`, under their
/// stored names.
pub fn stored_in<'a>(rules: &'a [OutputRule], output: &str) -> Vec<&'a str> {
    rules
        .iter()
        .filter_map(|r| match &r.matches {
            FileMatch::File(f) if r.output() == Some(output) => {
                Some(r.stored.as_deref().unwrap_or(f))
            }
            _ => None,
        })
        .collect()
}

#[cfg(unix)]
fn symlink(target: &Path, link: &Path) -> Result<(), Error> {
    std::os::unix::fs::symlink(target, link).map_err(|e| io_err("creating symlink", link, e))
}

#[cfg(not(unix))]
fn symlink(target: &Path, link: &Path) -> Result<(), Error> {
    std::fs::copy(target, link)
        .map(drop)
        .map_err(|e| io_err("copying to", link, e))
}

pub fn fresh_dir(dir: &Path) -> Result<(), Error> {
    if dir.symlink_metadata().is_ok() {
        std::fs::remove_dir_all(dir).map_err(|e| io_err("removing", dir, e))?;
    }
    std::fs::create_dir_all(dir).map_err(|e| io_err("creating", dir, e))
}

/// Run rustc, rendering its stderr. Returns an error naming the crate when
/// it fails, followed by `hints` of what rustc printed.
pub fn run_rustc(
    inv: &Invocation,
    crate_name: &str,
    hints: &dyn Fn(&str) -> Vec<String>,
) -> Result<(), Error> {
    run_diagnosed(inv, crate_name, "compile", hints)
}

/// [`run_rustc`] for any program that prints rustc's JSON diagnostics,
/// rustdoc too: a failure reads "could not `verb` `crate_name`".
pub fn run_diagnosed(
    inv: &Invocation,
    crate_name: &str,
    verb: &str,
    hints: &dyn Fn(&str) -> Vec<String>,
) -> Result<(), Error> {
    eprintln!("     Running `{}`", shell_words(&inv.argv));
    let mut child = command(&inv.argv, &inv.env, &inv.cwd)
        .stdin(Stdio::null())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| Error(format!("could not start `{}`: {e}", inv.argv[0])))?;
    let stderr = child.stderr.take().expect("stderr is piped");
    let mut future_incompat = 0;
    let mut printed = String::new();
    {
        let mut err = std::io::stderr().lock();
        for line in BufReader::new(stderr).split(b'\n') {
            let line = line.map_err(|e| Error(format!("reading rustc's stderr: {e}")))?;
            let line = String::from_utf8_lossy(&line);
            let line = line.strip_suffix('\r').unwrap_or(&line);
            match classify(line) {
                Line::Print(text) => {
                    let _ = err.write_all(text.as_bytes());
                    printed.push_str(&text);
                }
                Line::Drop => {}
                Line::FutureIncompat(n) => future_incompat += n,
            }
        }
    }
    let status = child
        .wait()
        .map_err(|e| Error(format!("waiting for `{}`: {e}", inv.argv[0])))?;
    if future_incompat > 0 {
        eprintln!(
            "warning: `{crate_name}` has {future_incompat} future-incompatibility report(s); run `cargo report future-incompatibilities` locally for details"
        );
    }
    if !status.success() {
        let mut msg = format!(
            "could not {verb} `{crate_name}` ({})",
            describe_status(&status)
        );
        for h in hints(&printed) {
            msg.push_str("\nhint: ");
            msg.push_str(&h);
        }
        return Err(Error(msg));
    }
    Ok(())
}

/// Move what the program wrote into `from` where the rules send it
/// ([`OutputRule`]): first every [`FileMatch::File`], which must exist,
/// then each other file or directory by the first rule it matches, in
/// name order. Every output a rule names is created, even if nothing goes
/// there. A file no rule takes is reported and left behind.
pub fn collect_outputs(
    rules: &[OutputRule],
    from: &Path,
    dest: impl Fn(&str) -> Result<PathBuf, Error>,
) -> Result<(), Error> {
    let stem = |f: &str| f.rsplit_once('.').map_or(f, |(s, _)| s).to_owned();
    let mut dirs: BTreeMap<&str, PathBuf> = BTreeMap::new();
    for o in rules.iter().filter_map(OutputRule::output) {
        if !dirs.contains_key(o) {
            let dir = dest(o)?;
            std::fs::create_dir_all(&dir).map_err(|e| io_err("creating", &dir, e))?;
            dirs.insert(o, dir);
        }
    }
    let mut listed = BTreeSet::new();
    // rustc's stem of a listed file, to the (directory, stored stem) pairs
    // its side files go to.
    let mut stems: BTreeMap<String, Vec<(PathBuf, String)>> = BTreeMap::new();
    for r in rules {
        let (FileMatch::File(written), Some(output)) = (&r.matches, r.output()) else {
            continue;
        };
        let stored = r.stored.as_deref().unwrap_or(written);
        let src = from.join(written);
        if src.symlink_metadata().is_err() {
            let mut found: Vec<String> = std::fs::read_dir(from)
                .into_iter()
                .flatten()
                .flatten()
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect();
            found.sort();
            return Err(Error(format!(
                "rustc did not write `{written}` (output `{output}`); it wrote: {}",
                found.join(", ")
            )));
        }
        let dir = &dirs[output];
        move_file(&src, &dir.join(stored))?;
        listed.insert(written.as_str());
        stems
            .entry(stem(written))
            .or_default()
            .push((dir.clone(), stem(stored)));
    }
    let mut names: Vec<String> = Vec::new();
    for e in std::fs::read_dir(from).map_err(|e| io_err("reading", from, e))? {
        let e = e.map_err(|e| io_err("reading", from, e))?;
        names.push(e.file_name().to_string_lossy().into_owned());
    }
    names.sort();
    'names: for name in names {
        if listed.contains(name.as_str()) {
            continue;
        }
        let path = from.join(&name);
        for rule in rules {
            let FileMatch::Suffix(suffix) = &rule.matches else {
                continue;
            };
            let Some(stem) = name.strip_suffix(suffix.as_str()) else {
                continue;
            };
            match &rule.into {
                OutputInto::Beside => {
                    let Some(places) = stems.get(stem) else {
                        continue;
                    };
                    for (dir, stored) in places {
                        copy_tree(&path, &dir.join(format!("{stored}{suffix}")))?;
                    }
                }
                OutputInto::Output(o) => {
                    let to = dirs[o.as_str()].join(&name);
                    if path.is_dir() {
                        move_dir(&path, &to)?;
                    } else {
                        move_file(&path, &to)?;
                    }
                }
                OutputInto::Discard => {}
            }
            continue 'names;
        }
        eprintln!("warning: discarding unlisted rustc output `{name}`");
    }
    Ok(())
}

/// Copy a file, or a directory tree of files and directories.
fn copy_tree(src: &Path, dst: &Path) -> Result<(), Error> {
    if !src.is_dir() {
        return std::fs::copy(src, dst)
            .map(|_| ())
            .map_err(|e| io_err("copying to", dst, e));
    }
    std::fs::create_dir_all(dst).map_err(|e| io_err("creating", dst, e))?;
    for e in std::fs::read_dir(src).map_err(|e| io_err("reading", src, e))? {
        let e = e.map_err(|e| io_err("reading", src, e))?;
        copy_tree(&e.path(), &dst.join(e.file_name()))?;
    }
    Ok(())
}

/// [`move_file`] for a directory tree of files and directories.
fn move_dir(src: &Path, dst: &Path) -> Result<(), Error> {
    if std::fs::rename(src, dst).is_ok() {
        return Ok(());
    }
    std::fs::create_dir_all(dst).map_err(|e| io_err("creating", dst, e))?;
    for e in std::fs::read_dir(src).map_err(|e| io_err("reading", src, e))? {
        let e = e.map_err(|e| io_err("reading", src, e))?;
        let (from, to) = (e.path(), dst.join(e.file_name()));
        if from.is_dir() {
            move_dir(&from, &to)?;
        } else {
            move_file(&from, &to)?;
        }
    }
    std::fs::remove_dir(src).map_err(|e| io_err("removing", src, e))
}

/// Rename, or copy and remove when the two paths are on different file
/// systems (the build directory and the store usually are).
pub(crate) fn move_file(src: &Path, dst: &Path) -> Result<(), Error> {
    if std::fs::rename(src, dst).is_ok() {
        return Ok(());
    }
    std::fs::copy(src, dst).map_err(|e| io_err("copying to", dst, e))?;
    std::fs::remove_file(src).map_err(|e| io_err("removing", src, e))
}

/// Every crate file for the dependency directory: `deps`, plus what the
/// manifests below name when the unit does not link.
pub fn all_deps(c: &RenderedCompile, below: &manifest::Below) -> Vec<String> {
    let mut deps = c.deps.clone();
    if c.link_manifest_crates {
        deps.extend(below.crates.iter().cloned());
    }
    deps
}

/// The unit's own manifest, for its `rmeta` output: its `.rmeta` file(s) in
/// `rmeta_dir`, the crates no manifest below names, the `flags` of its
/// `rustc-link-search` splices that no manifest below names, and its
/// dependencies' manifests. `None` for a unit without an `rmeta` output.
pub fn own_manifest(
    c: &RenderedCompile,
    rmeta_dir: &Path,
    below: &manifest::Below,
) -> Option<manifest::Manifest> {
    let files = stored_in(&c.outputs, "rmeta");
    if files.is_empty() {
        return None;
    }
    let mut m = manifest::Manifest {
        crates: files
            .iter()
            .map(|f| rmeta_dir.join(f).display().to_string())
            .collect(),
        flags: BTreeSet::new(),
        deps: c.dep_manifests.iter().cloned().collect(),
    };
    m.crates.extend(c.manifest_crates.iter().cloned());
    for a in &c.args {
        if let RenderedArg::Splice(s) = a
            && s.kind == SpliceKind::RustcLinkSearch
            && !below.flags.contains(&s.splice)
        {
            m.flags.insert(s.splice.clone());
        }
    }
    Some(m)
}

/// A hint for clippy's `cargo` lint group when the `cargo metadata` it
/// runs fails (clippy_lints `cargo/mod.rs`, `Cargo::check_crate`, which
/// reports the error as each of the group's lints). The failure itself
/// names neither the group nor the option.
pub fn cargo_metadata_hint(printed: &str) -> Option<String> {
    printed.contains("could not read cargo metadata").then(|| {
        "clippy's `cargo` lint group (`cargo_common_metadata`, `multiple_crate_versions`, \
         `negative_feature_names`, `redundant_feature_names`, `wildcard_dependencies`) runs \
         `cargo metadata` over the whole workspace, which this unit's source view cannot \
         answer. breakbulk answers it for the members that \
         `variants.<variant>.wrapperConfig.cargoMetadata` selects; `breakbulk.variants.clippy` \
         selects those whose `[lints.clippy]` or clippy `args` turn the group on. Where it is \
         turned on elsewhere (a `#![warn(clippy::cargo)]` attribute, rustflags, a package's \
         `CLIPPY_ARGS`), set `cargoMetadata = true` on the variant, or allow those lints"
            .to_owned()
    })
}

/// A hint for bindgen's layout assertions failing to compile
/// (`["Size of S"][size_of::<S>() - 16usize]`, E0080): the bindings'
/// struct is smaller than C's. One known cause is bindgen before 0.72.1
/// under libclang 22 or later, which makes a struct declared before its
/// definition opaque (`_address: u8`); nothing fails while bindgen runs.
pub fn bindgen_layout_hint(package: &str, printed: &str) -> Option<String> {
    (printed.contains("error[E0080]")
        && (printed.contains("[\"Size of ") || printed.contains("[\"Alignment of ")))
    .then(|| {
        let opt = option_prefix(package);
        format!(
            "bindgen's layout assertions fail: a struct in the generated bindings is smaller \
             than the C compiler's. bindgen before 0.72.1 makes a struct declared before its \
             definition opaque (`_address: u8`) when it runs with libclang 22 or later. Update \
             bindgen to 0.72.1 or later, or give the build-script run that runs it libclang 21 \
             or older: `targets.<triple>.bindgen.libclang`, or `{opt}.env.LIBCLANG_PATH`"
        )
    })
}

/// A hint for a failed compile of a repository package for the build
/// machine: it has none of the project's rustflags, so code behind a
/// project `--cfg` fails here and nowhere else. Not the flags its copy for
/// the target has: they would make the target's rustflags part of this
/// unit, and changing one would rebuild every host unit.
pub fn host_copy_hint(crate_name: &str, platform: Platform, in_repository: bool) -> Option<String> {
    (platform == Platform::Host && in_repository).then(|| {
        format!(
            "`{crate_name}` is compiled here for the build machine (a build script, a proc macro, \
             or a dependency of one), without the project's rustflags: breakbulk passes \
             `--target`, and Cargo then gives them to target units only (\"Cargo with \
             `--target`\" in explanation/trade-offs.md). If the error is in code behind a \
             `--cfg` the project sets, make that code compile without it; for a lint, that page \
             shows how to give the host units of a clippy variant other arguments"
        )
    })
}

/// The whole `compile` mode.
pub fn compile(c: &RenderedCompile, outer: &Outer) -> Result<(), Error> {
    let dirs = WorkDirs::under(&outer.tmpdir());
    let below = manifest::walk(&c.dep_manifests)?;
    let directives = load_directives(c)?;
    let inv = invocation(c, outer, &directives, &dirs)?;
    link_deps(
        &all_deps(c, &below),
        &beside_suffixes(&c.outputs),
        &dirs.deps,
    )?;
    fresh_dir(&dirs.out)?;
    run_rustc(&inv, &c.krate.name, &|text| {
        // Cargo's error names the manifests it could not load, which the
        // view leaves out by design: a view hint would point at `keep`.
        let metadata = cargo_metadata_hint(text);
        let mut hints = if metadata.is_some() {
            Vec::new()
        } else {
            view_hints::hints(
                &c.package,
                text,
                c.hints.view.as_ref(),
                &c.remap,
                Path::new(&c.cwd),
                view_hints::Reader::Compile,
            )
        };
        hints.extend(repository_paths::hints(
            &c.package,
            &c.hints.repository_paths,
        ));
        hints.extend(metadata);
        hints.extend(bindgen_layout_hint(&c.package, text));
        hints.extend(host_copy_hint(
            &c.krate.name,
            c.platform,
            c.hints.view.is_some(),
        ));
        hints
    })?;
    collect_outputs(&c.outputs, &dirs.out, |o| outer.output(o))?;
    if !stored_in(&c.outputs, "rmeta").is_empty() {
        let dir = outer.output("rmeta")?;
        if let Some(m) = own_manifest(c, &dir, &below) {
            manifest::write(&dir, &m)?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
