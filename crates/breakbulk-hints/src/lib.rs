//! Hints for a unit that fails naming a path its source view lacks.
//!
//! A unit of a repository package sees only its package's source view
//! ([`SourceView`]). Its output (rustc's diagnostics, a proc macro's error,
//! a build script's or a test's output) is searched for paths, absolute,
//! relative to the working directory, or as a remap names them
//! (`--remap-path-prefix`, so `crates/x/src/../../docs/a.md` in a
//! diagnostic), and a relative one also relative to the package directory
//! and the repository root ([`readings`]). Each that is there under none
//! of these readings gets a hint:
//!
//! - inside the package directory, repeating its end (`crates/x/crates/x/…`),
//!   in a message that says a file was not found: a library that takes the
//!   topmost directory with a `Cargo.toml` as the workspace root found the
//!   package's own, so the hint names a `sources` entry that adds the
//!   workspace's root `Cargo.toml`;
//! - under a path a step left out ([`Removed`]): that step, `sources.<name>`
//!   (or source prediction, whose fix is `predictSources.keep`). The view
//!   carries what each step of its pipeline left out, and the path the
//!   most specific report names wins;
//! - otherwise outside the package directory: `extraSources`, or
//!   `test.sourceScope` for the package's test units. Inside it, a path no
//!   step left out is not in the repository either.
//!
//! A hint that names an option gives the string it takes, relative to the
//! package directory.
//!
//! A path that is, or is under, a symbolic link of the view that does not
//! resolve there gets the hint for the link's target instead, which names
//! the string the option takes: the link came with its package, but what
//! it points at may be outside it.
//!
//! Only the path decides, not who printed it, so one rule covers rustc,
//! proc macros and test output. A message without a path gets no hint,
//! but a failed test run's gets what its view holds when it says a file
//! was not found ([`test_run_hints`]).
//!
//! A crate of its own, with a binary for test runs (`breakbulk-hints SPEC
//! LOG`, [`main`]), rather than a mode of `breakbulk-unit`: a test run that
//! calls it then has no `breakbulk-unit` among its inputs, so with content
//! addressing a `breakbulk-unit` change leaves test runs cut off.

use std::collections::BTreeSet;
use std::path::{Component, Path, PathBuf};
use std::process::ExitCode;

use serde::{Deserialize, Serialize};

/// The source view a unit of a repository package sees, for the hints
/// when it fails naming a path the view lacks.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct SourceView {
    /// The view's root, which stands for the repository root.
    pub root: String,
    /// The package directory, relative to the repository root (empty for
    /// the root).
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub package_dir: String,
    /// What the steps of the view's pipeline left out, in order.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub removed: Vec<Removed>,
    /// For a predicted view: the unit's own view, which it sees in its
    /// place when prediction falls back.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fallback: Option<Fallback>,
}

/// A predicted view's fallback ([`SourceView::fallback`]).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Fallback {
    /// `"true"` when prediction fell back. A string, not a boolean:
    /// instantiation names it before the prediction has run, and it is
    /// substituted into the unit's text afterwards.
    pub fell_back: String,
    /// What the unit's own view left out, as [`SourceView::removed`].
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub removed: Vec<Removed>,
}

impl SourceView {
    /// What the view the unit sees left out: its own view's when
    /// prediction fell back.
    pub fn removed(&self) -> &[Removed] {
        match &self.fallback {
            Some(f) if f.fell_back == "true" => &f.removed,
            _ => &self.removed,
        }
    }
}

/// What one step left out of a view (`lib/source-views.nix` `pipeline`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct Removed {
    /// The `sources` entry, or [`PREDICT`].
    pub step: String,
    /// Paths relative to the repository root, everything under each
    /// included (`""` for every path), or `<dir>/**/<name>`: the files
    /// under `dir` whose name matches `name`, where `*` matches any run of
    /// characters ([`Report`]).
    pub paths: Vec<String>,
    /// A step of the package's non-test units' view, not of this unit's:
    /// it counts for a path into that view (a library's
    /// `CARGO_MANIFEST_DIR`, a build script's `rustc-env`), which a unit
    /// with another view can name too.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub elsewhere: bool,
}

/// The step name of source prediction in [`Removed::step`].
pub const PREDICT: &str = "predictSources";

/// The name and version in a Cargo package id spec, as `cargo metadata`
/// writes them: `registry+https://…#ring@0.17.14`, or `path+file:///…/app#0.1.0`
/// where the name is the URL's last path segment. Returns `None` for other
/// shapes.
pub fn package_name_version(id: &str) -> Option<(&str, &str)> {
    let (url, frag) = id.rsplit_once('#')?;
    if let Some((name, version)) = frag.split_once('@') {
        return Some((name, version));
    }
    let path = url.split(['?', '#']).next()?;
    let name = path.trim_end_matches('/').rsplit('/').next()?;
    (!name.is_empty() && !frag.is_empty()).then_some((name, frag))
}

/// A package's options, `packages.<name>`, quoted when the name needs it.
/// `package` is a Cargo package id spec or a bare name.
pub fn option_prefix(package: &str) -> String {
    let name = package_name_version(package).map_or(package, |(n, _)| n);
    if name
        .bytes()
        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    {
        format!("packages.{name}")
    } else {
        format!("packages.\"{name}\"")
    }
}

/// `p` with `.` and `..` components resolved lexically.
pub fn normalize(p: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for c in p.components() {
        match c {
            Component::CurDir => {}
            Component::ParentDir => match out.components().next_back() {
                // `/..` is `/`.
                Some(Component::RootDir) => {}
                Some(Component::Normal(_)) => {
                    out.pop();
                }
                _ => out.push(".."),
            },
            c => out.push(c),
        }
    }
    out
}

/// `text` without ANSI escape sequences. Units ask rustc for coloured
/// diagnostics (`--json=diagnostic-rendered-ansi`), and the end of a
/// sequence (`ESC[91m/`) would otherwise read as a path.
fn strip_ansi(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        if c != '\x1b' {
            out.push(c);
            continue;
        }
        // A control sequence runs to its final byte (`@` to `~`); any
        // other escape is two characters.
        if chars.next_if_eq(&'[').is_some() {
            while chars.next().is_some_and(|c| !('@'..='~').contains(&c)) {}
        } else {
            chars.next();
        }
    }
    out
}

/// A word of the output that may be a path ([`words`]).
#[derive(Clone, Debug, PartialEq, Eq)]
struct Word<'a> {
    text: &'a str,
    /// Whether its line, or one of the few after it, says that a file was
    /// not found.
    not_found: bool,
}

/// How many lines after a word's own a not-found message may come
/// (`Caused by:` and its cause).
const NOT_FOUND_LINES: usize = 3;

/// Whether a line says that a file was not found.
fn says_not_found(line: &str) -> bool {
    const MARKS: [&str; 8] = [
        "no such file",
        "os error 2",
        "notfound",
        "not found",
        "does not exist",
        "couldn't read",
        "could not read",
        "failed to read",
    ];
    let line = line.to_ascii_lowercase();
    MARKS.iter().any(|m| line.contains(m))
}

/// The words of `text` (without ANSI escapes) that may be paths: those
/// with a `/`, split at whitespace and the punctuation messages put
/// around paths, without a final `:` or a sentence's final `.`. Left out:
/// a word with a `:` inside, as source locations (`src/lib.rs:3:5`, a span
/// or a panic location) have, which name files rustc read, and whose
/// remapped names of other packages' files would resolve into this view,
/// and as URLs and WIT names (`wasi:http/types`) have; a word with an `@`
/// (`http/types@0.2.12`). A glob (`tests/data/*.toml`) gives the
/// directory before its first pattern.
fn words(text: &str) -> Vec<Word<'_>> {
    const DELIMS: &str = "`'\"(),;[]{}<>=";
    let lines: Vec<&str> = text.lines().collect();
    let not_found: Vec<bool> = (0..lines.len())
        .map(|i| {
            lines[i..lines.len().min(i + 1 + NOT_FOUND_LINES)]
                .iter()
                .any(|l| says_not_found(l))
        })
        .collect();
    let mut out = Vec::new();
    for (n, line) in lines.iter().enumerate() {
        let words = line
            .split(|c: char| c.is_whitespace() || DELIMS.contains(c))
            .filter_map(|w| {
                let mut w = w.trim_end_matches(':');
                if let Some(t) = w.strip_suffix('.')
                    && !t.ends_with(['.', '/'])
                {
                    w = t;
                }
                if !w.contains('/') || w.contains([':', '@']) {
                    return None;
                }
                let w = match w.find(['*', '?']) {
                    Some(i) => w[..i].rfind('/').map(|j| &w[..j])?,
                    None => w,
                };
                (!w.is_empty() && w.chars().any(|c| c != '/')).then_some(Word {
                    text: w,
                    not_found: not_found[n],
                })
            });
        out.extend(words);
    }
    out
}

/// A path a unit's output names that its view lacks.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Found {
    /// Under `entry`, which the step `step` left out.
    Removed {
        path: PathBuf,
        rel: String,
        step: String,
        entry: String,
    },
    /// In the package directory, repeating its end: resolved against the
    /// package directory where the workspace root was meant.
    WorkspaceRoot { path: PathBuf, rel: String },
    /// Inside the unit's view, outside the package directory, and no step
    /// left it out.
    Missing { path: PathBuf, rel: String },
    /// `path` is a symbolic link of the view (`rel`) that does not resolve.
    /// `target`: where it ends up, relative to the repository root, or
    /// absolute when outside it (`outside`).
    Link {
        path: PathBuf,
        rel: String,
        target: String,
        outside: bool,
    },
}

impl Found {
    pub fn path(&self) -> &Path {
        match self {
            Found::Removed { path, .. }
            | Found::WorkspaceRoot { path, .. }
            | Found::Missing { path, .. }
            | Found::Link { path, .. } => path,
        }
    }

    /// Its place in the repository.
    pub fn rel(&self) -> &str {
        match self {
            Found::Removed { rel, .. }
            | Found::WorkspaceRoot { rel, .. }
            | Found::Missing { rel, .. }
            | Found::Link { rel, .. } => rel,
        }
    }
}

/// What the sandbox has at a path ([`probe`]).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Entry {
    /// Something, which may be a symbolic link that resolves.
    Present,
    /// Nothing, and no symbolic link on the way that does not resolve.
    Absent,
    /// The path is, or is under, the symbolic link `link`, which does not
    /// resolve; `target`: what it points at, absolute, `.` and `..`
    /// resolved lexically.
    Dangling { link: PathBuf, target: PathBuf },
}

/// What the file system has at `p`.
pub fn probe(p: &Path) -> Entry {
    let dangling = |a: &Path| {
        let target = std::fs::read_link(a).ok()?;
        a.metadata().is_err().then(|| Entry::Dangling {
            link: a.to_owned(),
            target: normalize(&a.parent().unwrap_or(Path::new("/")).join(target)),
        })
    };
    if p.symlink_metadata().is_ok() {
        return dangling(p).unwrap_or(Entry::Present);
    }
    // The nearest ancestor there decides: a directory link that dangles
    // hides everything under it.
    p.ancestors()
        .skip(1)
        .find(|a| a.symlink_metadata().is_ok())
        .and_then(dangling)
        .unwrap_or(Entry::Absent)
}

/// Where a word of the output can point ([`readings`]).
#[derive(Clone, Debug, PartialEq, Eq)]
struct Reading {
    path: PathBuf,
    /// Whether a hint may come from it; else it only counts when the path
    /// is there.
    hinted: bool,
}

/// Where a word of the output can point: its name under each remap pair,
/// and itself, relative to `cwd` (where rustc's diagnostics and a test's
/// relative paths are). A relative word also relative to the package
/// directory, as a macro's or a build script's arguments are, and to the
/// repository root, as a message may name a file: when it starts with
/// `./`, the package directory comes first and gives the hint; otherwise
/// these two only count when the path is there, since joining a
/// repository path to the package directory makes one that repeats it.
fn readings(word: &str, view: &SourceView, remap: &[(String, String)], cwd: &Path) -> Vec<Reading> {
    let w = normalize(Path::new(word));
    let at = |base: &Path, hinted| Reading {
        path: normalize(&base.join(&w)),
        hinted,
    };
    let root = Path::new(&view.root);
    let package = root.join(&view.package_dir);
    let manifest_relative = !w.is_absolute() && word.starts_with("./");
    let mut out = Vec::new();
    if manifest_relative {
        out.push(at(&package, true));
    }
    for (from, to) in remap {
        let to = normalize(Path::new(to));
        if to.is_absolute() == w.is_absolute()
            && let Ok(rest) = w.strip_prefix(&to)
        {
            out.push(Reading {
                path: normalize(&Path::new(from).join(rest)),
                hinted: true,
            });
        }
    }
    if w.is_absolute() {
        out.push(at(Path::new("/"), true));
    } else {
        out.push(at(cwd, true));
        out.push(at(root, false));
        if !manifest_relative {
            out.push(at(&package, false));
        }
    }
    out
}

/// A path of a [`Removed`] report, parsed.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Report<'a> {
    /// The directory (or file) it covers.
    pub dir: PathBuf,
    /// The file names under `dir` it covers, `*` matching any run of
    /// characters; `None` for everything.
    pub name: Option<&'a str>,
}

impl<'a> Report<'a> {
    pub fn parse(p: &'a str) -> Report<'a> {
        let (dir, name) = match p.rsplit_once("/**/") {
            Some((d, n)) => (d, Some(n)),
            None => match p.strip_prefix("**/") {
                Some(n) => ("", Some(n)),
                None => (p, None),
            },
        };
        Report {
            dir: normalize(Path::new(dir)),
            name,
        }
    }

    /// How specifically it covers `rel`, when it does: a name pattern is
    /// more specific than its directory.
    fn covers(&self, rel: &Path) -> Option<usize> {
        if !rel.starts_with(&self.dir) {
            return None;
        }
        let depth = self.dir.components().count();
        match self.name {
            None => Some(depth),
            Some(pattern) => {
                let name = rel.file_name()?.to_str()?;
                (rel != self.dir && glob_match(pattern, name)).then_some(depth + 1)
            }
        }
    }
}

/// Whether `name` matches `pattern`, where `*` matches any run of
/// characters.
fn glob_match(pattern: &str, name: &str) -> bool {
    let mut parts = pattern.split('*');
    let first = parts.next().unwrap_or("");
    let Some(mut rest) = name.strip_prefix(first) else {
        return false;
    };
    let parts: Vec<&str> = parts.collect();
    let Some((last, middle)) = parts.split_last() else {
        return rest.is_empty();
    };
    for p in middle {
        match rest.find(p) {
            Some(i) => rest = &rest[i + p.len()..],
            None => return false,
        }
    }
    rest.len() >= last.len() && rest.ends_with(last)
}

/// The step that left `rel` out, with the path of its report: the most
/// specific report that covers `rel`, of the later step on a tie. `keep`
/// decides which reports count, and whether one of them does here.
fn left_out_by<'v>(
    rel: &Path,
    view: &'v SourceView,
    keep: &dyn Fn(&Removed, &Report<'_>) -> bool,
) -> Option<(&'v Removed, &'v str)> {
    let mut best: Option<(&Removed, &str, usize)> = None;
    for r in view.removed() {
        for p in &r.paths {
            let report = Report::parse(p);
            if let Some(n) = report.covers(rel)
                && keep(r, &report)
                && best.as_ref().is_none_or(|(_, _, b)| n >= *b)
            {
                best = Some((r, p, n));
            }
        }
    }
    best.map(|(r, p, _)| (r, p))
}

/// How many links [`link_target`] follows.
const MAX_LINKS: usize = 40;

/// Where the dangling link `link` (to `target`) ends up: the first path
/// on its chain of links that is absent. `None` for a loop.
fn link_target(link: &Path, target: &Path, probe: &dyn Fn(&Path) -> Entry) -> Option<PathBuf> {
    let (mut link, mut at) = (link.to_owned(), target.to_owned());
    for _ in 0..MAX_LINKS {
        match probe(&at) {
            Entry::Absent => return Some(at),
            Entry::Present => return None,
            Entry::Dangling { link: l, target: t } => {
                if l == link && t == at {
                    return None;
                }
                let rest = at.strip_prefix(&l).ok()?.to_owned();
                at = normalize(&t.join(rest));
                link = l;
            }
        }
    }
    None
}

/// What a word's reading `p` says. `not_found`: whether the word is in
/// a not-found message, which a path that repeats the package directory
/// needs: a test's own output (a diff, Cargo's warnings) names such paths
/// for other reasons.
fn classify(
    p: &Path,
    view: &SourceView,
    not_found: bool,
    probe: &dyn Fn(&Path) -> Entry,
) -> Option<Found> {
    let root = normalize(Path::new(&view.root));
    match probe(p) {
        Entry::Present => return None,
        Entry::Absent => {}
        Entry::Dangling { link, target } => {
            if let Ok(rel) = link.strip_prefix(&root) {
                let end = link_target(&link, &target, probe)?;
                let inside = end
                    .strip_prefix(&root)
                    .ok()
                    .filter(|r| !r.as_os_str().is_empty() && !r.starts_with(".."));
                return Some(Found::Link {
                    rel: rel.display().to_string(),
                    target: inside.unwrap_or(&end).display().to_string(),
                    outside: inside.is_none(),
                    path: link,
                });
            }
        }
    }
    // As `symlink_metadata` has it: a dangling link is there, a path under
    // one is not.
    let exists = |p: &Path| match probe(p) {
        Entry::Present => true,
        Entry::Absent => false,
        Entry::Dangling { link, .. } => link == p,
    };
    let removed = |rel: &Path, r: &Removed, e: &str| Found::Removed {
        path: p.to_owned(),
        rel: rel.display().to_string(),
        step: r.step.clone(),
        entry: e.to_owned(),
    };
    if let Ok(rel) = p.strip_prefix(&root) {
        if rel.as_os_str().is_empty() || rel.starts_with("..") {
            return None;
        }
        if not_found && repeats_package_dir(rel, &view.package_dir) {
            return Some(Found::WorkspaceRoot {
                path: p.to_owned(),
                rel: rel.display().to_string(),
            });
        }
        if let Some((r, e)) = left_out_by(rel, view, &|r, _| !r.elsewhere) {
            return Some(removed(rel, r, e));
        }
        if rel.starts_with(&view.package_dir) {
            return None;
        }
        return Some(Found::Missing {
            path: p.to_owned(),
            rel: rel.display().to_string(),
        });
    }
    // Another store path: the path may point into the view of the
    // package's non-test units from a unit with another view.
    let store = root.parent()?;
    let inside = p.strip_prefix(store).ok()?;
    let mut comps = inside.components();
    let Some(Component::Normal(name)) = comps.next() else {
        return None;
    };
    let base = store.join(name);
    let rel = comps.as_path();
    let (r, e) = left_out_by(rel, view, &|r, e| {
        r.elsewhere && !e.dir.as_os_str().is_empty() && !exists(&base.join(&e.dir))
    })?;
    Some(removed(rel, r, e))
}

/// Whether `rel` (relative to the repository root) is in the package
/// directory `dir` and goes on with the end of `dir` again: the whole of
/// it, or its last two components or more. A file's path relative to the
/// workspace root (`file!()`) joined to the package directory gives that.
fn repeats_package_dir(rel: &Path, dir: &str) -> bool {
    let d: Vec<&str> = dir.split('/').filter(|c| !c.is_empty()).collect();
    let r: Vec<String> = rel
        .components()
        .map(|c| c.as_os_str().to_string_lossy().into_owned())
        .collect();
    if d.is_empty() || r.len() <= d.len() || r[..d.len()] != d[..] {
        return false;
    }
    let rest = &r[d.len()..];
    (1..=d.len())
        .any(|k| (k >= 2 || k == d.len()) && rest.len() > k && rest[..k] == d[d.len() - k..])
}

/// The paths `text` names that the unit's `view` lacks, in the order
/// found, each once (a link once for every path under it). A word that
/// names a path the view has under any of its readings names none; a
/// path whose place in the repository is the end of another's is the
/// same file read against the wrong directory, and is dropped. `cwd`:
/// what relative paths are relative to; `probe`: what the sandbox has at
/// a path ([`probe`]).
pub fn find(
    text: &str,
    view: &SourceView,
    remap: &[(String, String)],
    cwd: &Path,
    probe: &dyn Fn(&Path) -> Entry,
) -> Vec<Found> {
    let text = strip_ansi(text);
    let mut seen = BTreeSet::new();
    let mut found = Vec::new();
    for w in words(&text) {
        let readings = readings(w.text, view, remap, cwd);
        if readings
            .iter()
            .any(|r| matches!(probe(&r.path), Entry::Present))
        {
            continue;
        }
        let hit = readings
            .iter()
            .filter(|r| r.hinted)
            .find_map(|r| classify(&r.path, view, w.not_found, probe));
        if let Some(f) = hit
            && seen.insert(f.path().to_owned())
        {
            found.push(f);
        }
    }
    let parts = |f: &Found| -> Vec<String> {
        Path::new(f.rel())
            .components()
            .map(|c| c.as_os_str().to_string_lossy().into_owned())
            .collect()
    };
    let all: Vec<Vec<String>> = found.iter().map(parts).collect();
    found
        .into_iter()
        .zip(&all)
        .filter(|(_, p)| !all.iter().any(|o| o.len() > p.len() && o.ends_with(p)))
        .map(|(f, _)| f)
        .collect()
}

/// The step that left `rel` (relative to the repository root) out of
/// `view`, when one did.
pub fn step_of<'v>(view: &'v SourceView, rel: &str) -> Option<&'v str> {
    left_out_by(Path::new(rel), view, &|r, _| !r.elsewhere).map(|(r, _)| r.step.as_str())
}

/// How many paths get a hint; the rest are counted.
const MAX_HINTS: usize = 10;

/// What source prediction cannot see, for the hints that name
/// `predictSources.keep`.
const PREDICTION_MISSES: &str = "source prediction finds the files of `mod` items, `#[path]` and \
     `include*!` with literal paths, not files a proc macro, a build script or a `macro_rules!` of \
     another crate reads";

/// The kind of unit that missed a path, which decides the options
/// [`adds`] offers.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Reader {
    /// A build script's run, which reads neither test option.
    BuildScriptRun,
    /// A compile or a doctest: `test.sourceScope` reaches the test ones.
    Compile,
    /// A test run: `test.runSources` reaches it without the test
    /// compiles.
    TestRun,
}

/// What adds the missing path `rel` (relative to the repository root) to
/// `view`, as a clause after "if it is in the repository, ": the option
/// with the string it takes (relative to the package directory), or the
/// `sources` entry that left it out. `opt`: the package's options
/// ([`option_prefix`]).
pub fn adds(opt: &str, view: &SourceView, rel: &str, reader: Reader) -> String {
    let s = package_relative(&view.package_dir, rel);
    match step_of(view, rel) {
        // A run reads what it reads at run time, never through a macro's
        // arguments, so only a compile is offered `pathArguments`.
        Some(PREDICT) if reader == Reader::Compile => format!(
            "add `\"{s}\"` to `{opt}.predictSources.keep`, or name the macro that reads it in \
             `{opt}.predictSources.pathArguments`"
        ),
        Some(PREDICT) => format!("add `\"{s}\"` to `{opt}.predictSources.keep`"),
        Some(step) => {
            format!("add it in a `{opt}.sources` entry after `{step}`, or change that entry")
        }
        None => match reader {
            Reader::BuildScriptRun => format!("add `\"{s}\"` to `{opt}.extraSources`"),
            Reader::Compile => format!(
                "add `\"{s}\"` to `{opt}.extraSources`, or to `{opt}.test.sourceScope` for the \
                 package's test units only"
            ),
            Reader::TestRun => format!(
                "add `\"{s}\"` to `{opt}.test.runSources` for the package's test runs only, or \
                 to `{opt}.test.sourceScope` when its test compiles read it too"
            ),
        },
    }
}

/// `rel` (relative to the repository root) as a string relative to the
/// package directory `dir`, as `extraSources` takes it.
pub fn package_relative(dir: &str, rel: &str) -> String {
    let d: Vec<&str> = dir.split('/').filter(|c| !c.is_empty()).collect();
    let r: Vec<&str> = rel.split('/').filter(|c| !c.is_empty()).collect();
    let common = d.iter().zip(&r).take_while(|(a, b)| a == b).count();
    let mut out: Vec<&str> = vec![".."; d.len() - common];
    out.extend(&r[common..]);
    if out.is_empty() {
        ".".to_owned()
    } else {
        out.join("/")
    }
}

/// The hint for a link of the view that does not resolve ([`Found::Link`]).
fn link_hint(
    opt: &str,
    view: &SourceView,
    rel: &str,
    target: &str,
    outside: bool,
    reader: Reader,
) -> String {
    let is = format!("`{rel}` is a symbolic link to `{target}`");
    if outside {
        let at = package_relative(&view.package_dir, rel);
        return format!(
            "{is}, outside the repository, which no source view holds; if the unit reads it, \
             point the link into the repository, or set `{opt}.sourceOverlay.\"{at}\"` to what it \
             should hold"
        );
    }
    let adds = adds(opt, view, target, reader);
    match step_of(view, target) {
        Some(PREDICT) => format!(
            "{is}, which is not in this unit's predicted view; if the unit reads it, {adds}"
        ),
        Some(step) => format!(
            "{is}, which is left out by `{opt}.sources.{step}`; if the unit reads it, add it in \
             an entry after that one, or change that entry"
        ),
        None if Path::new(target).starts_with(&view.package_dir) => {
            format!("{is}, which is not in the repository")
        }
        None => {
            format!("{is}, which is not in this unit's source view; if the unit reads it, {adds}")
        }
    }
}

/// One hint line per path [`find`] finds, at most [`MAX_HINTS`].
/// `reader`: the unit that missed them ([`adds`]).
pub fn hint_lines(
    package: &str,
    view: &SourceView,
    found: &[Found],
    reader: Reader,
) -> Vec<String> {
    let opt = option_prefix(package);
    let at = |rel: &str, entry: &str| {
        if Report::parse(entry).name.is_some() {
            format!("`{rel}` matches `{entry}`, which is")
        } else if rel == entry || entry.is_empty() {
            format!("`{rel}` is")
        } else {
            format!("`{rel}` is under `{entry}`, which is")
        }
    };
    let mut out: Vec<String> = found
        .iter()
        .take(MAX_HINTS)
        .map(|f| match f {
            Found::Removed { rel, step, .. } if step == PREDICT => format!(
                "`{rel}` is not in this unit's predicted view: {PREDICTION_MISSES}; if it is in \
                 the repository, {}",
                adds(&opt, view, rel, reader)
            ),
            Found::Removed {
                rel, step, entry, ..
            } => format!(
                "{} left out by `{opt}.sources.{step}`; if the unit reads it, add it in an entry \
                 after that one, or change that entry",
                at(rel, entry)
            ),
            Found::WorkspaceRoot { rel, .. } => format!(
                "`{rel}` repeats the package directory: a library that takes the topmost \
                 directory with a `Cargo.toml` as the workspace root found the package's own; if \
                 so, add the workspace's root `Cargo.toml` to the package's test views with an \
                 entry of `{opt}.sources`, as `sysDefaults.dependents.snapbox` does"
            ),
            Found::Missing { rel, .. } => format!(
                "`{rel}` is not in this unit's source view; if it is in the repository, {}",
                adds(&opt, view, rel, reader)
            ),
            Found::Link {
                rel,
                target,
                outside,
                ..
            } => link_hint(&opt, view, rel, target, *outside, reader),
        })
        .collect();
    if found.len() > MAX_HINTS {
        out.push(format!(
            "({} more paths missing from the source view)",
            found.len() - MAX_HINTS
        ));
    }
    out
}

/// The hints for a failed unit's output `text`: none without a view.
pub fn hints(
    package: &str,
    text: &str,
    view: Option<&SourceView>,
    remap: &[(String, String)],
    cwd: &Path,
    reader: Reader,
) -> Vec<String> {
    let Some(view) = view else {
        return Vec::new();
    };
    let found = find(text, view, remap, cwd, &probe);
    hint_lines(package, view, &found, reader)
}

/// What `breakbulk-hints` gets from a test run: its package,
/// and its source view without the root, which is the run's
/// `CARGO_MANIFEST_DIR` without `package_dir`.
#[derive(Clone, Debug, Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct TestRun {
    pub package: String,
    /// `None` when the binary's package has no source view.
    pub package_dir: Option<String>,
    #[serde(default)]
    pub removed: Vec<Removed>,
}

impl TestRun {
    /// The run's view, given its `CARGO_MANIFEST_DIR`.
    pub fn view(&self, manifest_dir: &Path) -> Option<SourceView> {
        let dir = self.package_dir.as_deref()?;
        let manifest_dir = normalize(manifest_dir);
        let mut root = manifest_dir.as_path();
        for _ in Path::new(dir).components() {
            root = root.parent()?;
        }
        (root.join(dir) == manifest_dir).then(|| SourceView {
            root: root.display().to_string(),
            package_dir: dir.to_owned(),
            removed: self.removed.clone(),
            fallback: None,
        })
    }
}

/// The line of a failed test run's output that says it read a file that
/// is not there, or unwrapped a `None` (a directory listing or a parent
/// that came back empty), when the output names no missing path.
fn unnamed_miss(text: &str) -> Option<&str> {
    const MARKS: [&str; 4] = [
        "No such file or directory",
        "os error 2",
        "kind: NotFound",
        "on a `None` value",
    ];
    text.lines()
        .find(|l| MARKS.iter().any(|m| l.contains(m)))
        .map(str::trim)
}

/// How many paths [`unnamed_hint`] lists.
const MAX_HELD: usize = 10;

/// What `view` holds of the repository outside its package directory,
/// and the package directory: in each directory on the way from the root
/// to the package directory, the entries `list` gives, but the next
/// directory on the way. Empty for the root package, whose view is its
/// directory.
pub fn held(view: &SourceView, list: &dyn Fn(&Path) -> Vec<String>) -> Vec<String> {
    let parts: Vec<&str> = view
        .package_dir
        .split('/')
        .filter(|c| !c.is_empty())
        .collect();
    if parts.is_empty() {
        return Vec::new();
    }
    let mut out = Vec::new();
    for (i, next) in parts.iter().enumerate() {
        let dir = parts[..i].join("/");
        for e in list(&Path::new(&view.root).join(&dir)) {
            if e != *next {
                out.push(if dir.is_empty() {
                    e
                } else {
                    format!("{dir}/{e}")
                });
            }
        }
    }
    out.push(view.package_dir.clone());
    out.sort();
    out
}

/// The hint for a test run that failed on a missing file it did not
/// name (`line`, [`unnamed_miss`]): what its view holds of the repository
/// ([`held`]), and the options that add more.
fn unnamed_hint(opt: &str, line: &str, held: &[String]) -> String {
    let mut list: Vec<String> = held
        .iter()
        .take(MAX_HELD)
        .map(|h| format!("`{h}`"))
        .collect();
    if held.len() > MAX_HELD {
        list.push(format!("{} more", held.len() - MAX_HELD));
    }
    format!(
        "the run failed without naming a path (`{line}`); of the repository, this run's view \
         holds only {}. A read of any other path fails so, such as another crate's fixtures \
         through `../` or `CARGO_MANIFEST_DIR`; if the test reads one, add it (relative to the \
         package directory) to `{opt}.test.runSources` for the package's test runs only, or to \
         `{opt}.test.sourceScope` when its test compiles read it too",
        list.join(", ")
    )
}

/// The hints for a failed test run's log `text`: [`hints`], or, when
/// they name no path, [`unnamed_hint`].
pub fn test_run_hints(
    package: &str,
    text: &str,
    view: Option<&SourceView>,
    cwd: &Path,
    list: &dyn Fn(&Path) -> Vec<String>,
) -> Vec<String> {
    let found = hints(package, text, view, &[], cwd, Reader::TestRun);
    if !found.is_empty() {
        return found;
    }
    let (Some(view), Some(line)) = (view, unnamed_miss(text)) else {
        return found;
    };
    let held = held(view, list);
    if held.is_empty() {
        return found;
    }
    vec![unnamed_hint(&option_prefix(package), line, &held)]
}

/// The names in directory `dir`, sorted; none when it cannot be read.
fn list_dir(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    names
}

pub fn main(args: &[String]) -> ExitCode {
    let [spec, log] = args else {
        eprintln!("usage: breakbulk-hints SPEC LOG");
        return ExitCode::from(2);
    };
    let spec: TestRun = match serde_json::from_str(spec) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("breakbulk-hints: {e}");
            return ExitCode::SUCCESS;
        }
    };
    let Some(manifest_dir) = std::env::var_os("CARGO_MANIFEST_DIR").map(PathBuf::from) else {
        return ExitCode::SUCCESS;
    };
    let Ok(bytes) = std::fs::read(log) else {
        return ExitCode::SUCCESS;
    };
    let view = spec.view(&manifest_dir);
    let text = String::from_utf8_lossy(&bytes);
    for h in test_run_hints(
        &spec.package,
        &text,
        view.as_ref(),
        &manifest_dir,
        &list_dir,
    ) {
        eprintln!("hint: {h}");
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    const VIEW: &str = "/nix/store/00000000000000000000000000000000-source";
    const TEST_VIEW: &str = "/nix/store/11111111111111111111111111111111-source";

    fn step(step: &str, paths: &[&str]) -> Removed {
        Removed {
            step: step.into(),
            paths: paths.iter().map(|p| (*p).to_owned()).collect(),
            elsewhere: false,
        }
    }

    /// A view of `dir`'s non-test units, as the built-in steps leave it:
    /// `tests/` and an in-package `test.sourceScope` path out.
    fn view(root: &str, dir: &str) -> SourceView {
        SourceView {
            root: root.into(),
            package_dir: dir.into(),
            removed: vec![
                step("sourceScope", &[&format!("{dir}/testdata")]),
                step("testsDir", &[&format!("{dir}/tests")]),
            ],
            fallback: None,
        }
    }

    /// A view of its test units: nothing left out.
    fn test_view(root: &str, dir: &str) -> SourceView {
        SourceView {
            root: root.into(),
            package_dir: dir.into(),
            removed: Vec::new(),
            fallback: None,
        }
    }

    /// `find` and the hints, where only `existing` paths (and their
    /// ancestors) exist.
    fn run(
        text: &str,
        view: &SourceView,
        remap: &[(String, String)],
        cwd: &str,
        existing: &[&str],
    ) -> (Vec<Found>, Vec<String>) {
        run_links(text, view, remap, cwd, existing, &[])
    }

    /// As [`run`], with `links` (each a link's path and its target, as
    /// `readlink` gives it) that do not resolve.
    fn run_links(
        text: &str,
        view: &SourceView,
        remap: &[(String, String)],
        cwd: &str,
        existing: &[&str],
        links: &[(&str, &str)],
    ) -> (Vec<Found>, Vec<String>) {
        let probe = |p: &Path| {
            let link = links
                .iter()
                .find(|(l, _)| p.starts_with(l))
                .map(|(l, t)| Entry::Dangling {
                    link: PathBuf::from(l),
                    target: normalize(&Path::new(l).parent().unwrap().join(t)),
                });
            if let Some(d) = link {
                d
            } else if existing.iter().any(|e| Path::new(e).starts_with(p))
                || links.iter().any(|(l, _)| Path::new(l).starts_with(p))
            {
                Entry::Present
            } else {
                Entry::Absent
            }
        };
        let f = find(text, view, remap, Path::new(cwd), &probe);
        let h = hint_lines("path+file:///p/crates/x#0.1.0", view, &f, Reader::Compile);
        (f, h)
    }

    fn remap_to_dot(root: &str) -> Vec<(String, String)> {
        vec![(root.to_owned(), ".".to_owned())]
    }

    /// The clause that adds `s` (relative to the package directory).
    fn add(s: &str) -> String {
        format!(
            "add `\"{s}\"` to `packages.x.extraSources`, or to `packages.x.test.sourceScope` for \
             the package's test units only"
        )
    }

    fn texts<'a>(w: &[Word<'a>]) -> Vec<&'a str> {
        w.iter().map(|w| w.text).collect()
    }

    #[test]
    fn words_skip_locations_and_sentence_ends() {
        assert_eq!(
            texts(&words(
                "--> crates/a/src/lib.rs:3:5 and [/x/y/z] failed: read a/b. ok ../.. at /a/b.py: x"
            )),
            ["/x/y/z", "a/b", "../..", "/a/b.py"]
        );
    }

    // wasmtime: `bindgen!` with its `wit/` missing. The rendered
    // diagnostic has colour escapes inside the span drawing, and the
    // invocation names WIT worlds and packages.
    #[test]
    fn words_skip_escapes_wit_names_and_urls() {
        let text = strip_ansi(
            "\x1b[1m\x1b[91m/\x1b[0m world: \"wasi:config/imports\", with: { \"wasi:http/types@0.2.12\": x } see https://a.b/c",
        );
        assert!(words(&text).is_empty(), "{:?}", words(&text));
        let v = SourceView {
            removed: vec![step(PREDICT, &["crates/x"])],
            ..view(VIEW, "crates/x")
        };
        let text = "error: failed to read path for WIT [crates/x/wit]\n  \x1b[1m\x1b[91m/\x1b[0m    \x1b[1m\x1b[94m|\x1b[0m world: \"wasi:config/imports\", \"random/random@0.2.12\"";
        let (f, _) = run(text, &v, &remap_to_dot(VIEW), VIEW, &[]);
        assert_eq!(f.len(), 1, "{f:?}");
        assert_eq!(f[0].rel(), "crates/x/wit");
    }

    // A glob names the directory before its pattern; one with nothing
    // before it, nothing.
    #[test]
    fn globs_give_their_directory() {
        assert_eq!(
            texts(&words(
                "#[files(\"tests/shells/*.toml\")] crates/* *.rs a/**/b"
            )),
            ["tests/shells", "crates", "a"]
        );
    }

    // ruff: `include_str!` of a file outside the package, as rustc prints
    // it with the view remapped to `.`.
    #[test]
    fn rustc_include_outside_the_package() {
        let v = view(VIEW, "crates/ruff_dev");
        let text = "error: couldn't read `crates/ruff_dev/src/../../../docs/.overrides/partials/rule-filters.html`: No such file or directory (os error 2)\n  --> crates/ruff_dev/src/generate_rules_table.rs:12:5";
        let (_, h) = run(text, &v, &remap_to_dot(VIEW), VIEW, &[]);
        assert_eq!(
            h,
            [format!(
                "`docs/.overrides/partials/rule-filters.html` is not in this unit's source view; \
                 if it is in the repository, {}",
                add("../../docs/.overrides/partials/rule-filters.html")
            )]
        );
    }

    // wasmtime: wit-bindgen's proc macro, with an absolute path.
    #[test]
    fn proc_macro_absolute_path() {
        let v = view(VIEW, "crates/test-programs");
        let text = format!(
            "error: failed to read path for WIT [{VIEW}/crates/test-programs/../wasi-http/src/p3/wit]\n\nCaused by:\n    No such file or directory (os error 2)"
        );
        let (f, h) = run(&text, &v, &remap_to_dot(VIEW), VIEW, &[]);
        assert_eq!(f.len(), 1, "{f:?}");
        assert!(
            h[0].starts_with("`crates/wasi-http/src/p3/wit` is not in this unit's source view"),
            "{h:?}"
        );
    }

    // ruff: snapbox in a test run, reading a sibling's fixture.
    #[test]
    fn test_run_output() {
        let v = test_view(TEST_VIEW, "crates/ruff");
        let text = format!(
            "thread 'format' panicked at crates/ruff/tests/format.rs:20:9:\n\
             Failed to read {TEST_VIEW}/crates/ruff/../ruff_python_formatter/resources/test/fixtures/a.py: No such file or directory (os error 2)"
        );
        let (_, h) = run(&text, &v, &[], &format!("{TEST_VIEW}/crates/ruff"), &[]);
        assert_eq!(
            h,
            [format!(
                "`crates/ruff_python_formatter/resources/test/fixtures/a.py` is not in this \
                 unit's source view; if it is in the repository, {}",
                add("../ruff_python_formatter/resources/test/fixtures/a.py")
            )]
        );
    }

    // A test reading a path relative to its working directory.
    #[test]
    fn test_run_relative_path() {
        assert_eq!(normalize(Path::new("../../a/./b")), Path::new("../../a/b"));
        assert_eq!(normalize(Path::new("/x/../../a")), Path::new("/a"));
        let v = test_view(TEST_VIEW, "crates/x");
        let text = "reading ../../shared/data.txt: No such file or directory (os error 2)";
        let (_, h) = run(text, &v, &[], &format!("{TEST_VIEW}/crates/x"), &[]);
        assert_eq!(h.len(), 1, "{h:?}");
        assert!(h[0].starts_with("`shared/data.txt` is not in"), "{h:?}");
    }

    // wasmtime: a bare name is no path.
    #[test]
    fn no_path_no_hint() {
        let v = test_view(TEST_VIEW, "crates/x");
        let (f, _) = run(
            "filetests: No such file or directory (os error 2)",
            &v,
            &[],
            TEST_VIEW,
            &[],
        );
        assert!(f.is_empty(), "{f:?}");
    }

    #[test]
    fn present_paths_and_the_package_directory_give_nothing() {
        let v = view(VIEW, "crates/x");
        let text = format!(
            "couldn't read `{VIEW}/crates/x/src/missing.txt` or `{VIEW}/assets/here.txt` \
             or `{VIEW}/../elsewhere/a` or `/tmp/x/y`"
        );
        let (f, _) = run(&text, &v, &[], VIEW, &[&format!("{VIEW}/assets/here.txt")]);
        assert!(f.is_empty(), "{f:?}");
    }

    // Each step's report names the step; the most specific path wins.
    #[test]
    fn a_step_that_left_it_out() {
        let v = SourceView {
            removed: vec![
                step("package", &["crates/x/target", "crates/x/result"]),
                step("runFiles", &[""]),
            ],
            ..test_view(TEST_VIEW, "crates/x")
        };
        let text = format!(
            "reading {TEST_VIEW}/crates/x/fixtures/a, {TEST_VIEW}/shared/b and \
             {TEST_VIEW}/crates/x/result/c"
        );
        let (_, h) = run(&text, &v, &[], TEST_VIEW, &[]);
        assert_eq!(
            h,
            [
                "`crates/x/fixtures/a` is left out by `packages.x.sources.runFiles`; if the unit \
                 reads it, add it in an entry after that one, or change that entry",
                "`shared/b` is left out by `packages.x.sources.runFiles`; if the unit reads it, \
                 add it in an entry after that one, or change that entry",
                "`crates/x/result/c` is under `crates/x/result`, which is left out by \
                 `packages.x.sources.package`; if the unit reads it, add it in an entry after \
                 that one, or change that entry",
            ]
        );
        // A step of the user's, and another target's root.
        let v = SourceView {
            removed: vec![
                step("targetRoots", &["crates/x/src/bin/tool"]),
                step("noDocs", &["crates/x/docs"]),
            ],
            ..test_view(TEST_VIEW, "crates/x")
        };
        let text = format!(
            "couldn't read `{TEST_VIEW}/crates/x/src/bin/tool/cli.rs` or `{TEST_VIEW}/crates/x/docs`"
        );
        let (_, h) = run(&text, &v, &[], TEST_VIEW, &[]);
        assert!(
            h[0].starts_with(
                "`crates/x/src/bin/tool/cli.rs` is under `crates/x/src/bin/tool`, which is left \
                 out by `packages.x.sources.targetRoots`"
            ),
            "{h:?}"
        );
        assert!(
            h[1].starts_with("`crates/x/docs` is left out by `packages.x.sources.noDocs`"),
            "{h:?}"
        );
    }

    #[test]
    fn predicted_view_names_keep() {
        // A file a proc macro reads, missing from a predicted view: in the
        // package directory, so it counts.
        let v = SourceView {
            removed: vec![step(PREDICT, &[""])],
            ..view(VIEW, "crates/x")
        };
        let text = format!(
            "error: couldn't read `{VIEW}/crates/x/templates/page.html`: No such file or directory"
        );
        let (_, h) = run(&text, &v, &[], VIEW, &[]);
        assert_eq!(
            h,
            [
                "`crates/x/templates/page.html` is not in this unit's predicted view: source \
                 prediction finds the files of `mod` items, `#[path]` and `include*!` with literal \
                 paths, not files a proc macro, a build script or a `macro_rules!` of another \
                 crate reads; if it is in the repository, add `\"templates/page.html\"` to \
                 `packages.x.predictSources.keep`, or name the macro that reads it in \
                 `packages.x.predictSources.pathArguments`"
            ]
        );
        assert_eq!(
            adds("packages.x", &v, "crates/x/a", Reader::Compile),
            "add `\"a\"` to `packages.x.predictSources.keep`, or name the macro that reads it \
             in `packages.x.predictSources.pathArguments`"
        );
        assert_eq!(
            adds("packages.x", &v, "crates/x/a", Reader::BuildScriptRun),
            "add `\"a\"` to `packages.x.predictSources.keep`"
        );
    }

    /// A path no step left out: a build script's run is offered
    /// `extraSources` only, a compile `test.sourceScope` too, and a test
    /// run `test.runSources` before `test.sourceScope`.
    #[test]
    fn adds_by_reader() {
        let v = view(VIEW, "crates/x");
        let adds = |r| adds("packages.x", &v, "crates/fixtures", r);
        assert_eq!(
            adds(Reader::BuildScriptRun),
            "add `\"../fixtures\"` to `packages.x.extraSources`"
        );
        assert_eq!(
            adds(Reader::Compile),
            "add `\"../fixtures\"` to `packages.x.extraSources`, or to \
             `packages.x.test.sourceScope` for the package's test units only"
        );
        assert_eq!(
            adds(Reader::TestRun),
            "add `\"../fixtures\"` to `packages.x.test.runSources` for the package's test runs \
             only, or to `packages.x.test.sourceScope` when its test compiles read it too"
        );
    }

    #[test]
    fn test_only_paths_of_the_unit_view() {
        let v = view(VIEW, "crates/x");
        let text = format!(
            "error: couldn't read `{VIEW}/crates/x/src/../tests/data.txt`: No such file or directory (os error 2)"
        );
        let (_, h) = run(&text, &v, &[], "/build", &[]);
        assert_eq!(
            h,
            [
                "`crates/x/tests/data.txt` is under `crates/x/tests`, which is left out by \
                 `packages.x.sources.testsDir`; if the unit reads it, add it in an entry after \
                 that one, or change that entry"
            ]
        );
        // Remapped, and relative to the working directory, as a build
        // script's paths are.
        let text = "couldn't read `crates/x/src/../testdata/a.bin`";
        let (_, h) = run(text, &v, &remap_to_dot(VIEW), "/elsewhere", &[]);
        assert!(
            h[0].ends_with("left out by `packages.x.sources.sourceScope`; if the unit reads it, add it in an entry after that one, or change that entry"),
            "{h:?}"
        );
        let (f, _) = run(
            "reading tests/fixtures/one.json failed",
            &v,
            &[],
            &format!("{VIEW}/crates/x"),
            &[],
        );
        assert_eq!(f.len(), 1, "{f:?}");
    }

    // A test run reads a path into `tests/` that library code built from
    // `CARGO_MANIFEST_DIR` in the view of the package's non-test units.
    #[test]
    fn test_run_reads_the_library_view() {
        let v = SourceView {
            removed: view(VIEW, "crates/x")
                .removed
                .into_iter()
                .map(|r| Removed {
                    elsewhere: true,
                    ..r
                })
                .collect(),
            ..test_view(TEST_VIEW, "crates/x")
        };
        let text = format!("reading {VIEW}/crates/x/tests/fixtures/input.txt: No such file");
        let present = format!("{TEST_VIEW}/crates/x/tests/fixtures/input.txt");
        let (_, h) = run(
            &text,
            &v,
            &[],
            &format!("{TEST_VIEW}/crates/x"),
            &[&present],
        );
        assert_eq!(h.len(), 1, "{h:?}");
        assert!(
            h[0].contains("left out by `packages.x.sources.testsDir`"),
            "{h:?}"
        );
        // In the test view itself, `tests/` is there: a missing fixture is
        // only missing.
        let text = format!("reading {TEST_VIEW}/crates/x/tests/fixtures/gone.txt");
        let (f, _) = run(&text, &v, &[], TEST_VIEW, &[&present]);
        assert!(f.is_empty(), "{f:?}");
    }

    // A snapshot library that found the package's `Cargo.toml` as the
    // workspace root joins `file!()` to the package directory.
    #[test]
    fn workspace_root_missing() {
        let v = test_view(TEST_VIEW, "ws/crates/x");
        let text = format!(
            "Failed to read {TEST_VIEW}/ws/crates/x/crates/x/tests/snapshots/a.txt: No such file"
        );
        let (_, h) = run(&text, &v, &[], TEST_VIEW, &[]);
        assert_eq!(h.len(), 1, "{h:?}");
        assert!(
            h[0].starts_with("`ws/crates/x/crates/x/tests/snapshots/a.txt` repeats the package"),
            "{h:?}"
        );
        assert!(h[0].contains("`packages.x.sources`"), "{h:?}");
        // One component again is not enough: `crates/x/x/` is a layout.
        assert!(!repeats_package_dir(
            Path::new("ws/crates/x/x/a.rs"),
            "ws/crates/x"
        ));
        assert!(repeats_package_dir(Path::new("x/x/a.rs"), "x"));
    }

    // atuin: a file of the package that is a link out of it, which the
    // view holds without its target.
    #[test]
    fn link_out_of_the_package() {
        let v = view(VIEW, "crates/x");
        let link = format!("{VIEW}/crates/x/src/command/CONTRIBUTORS");
        let links = [(link.as_str(), "../../../../CONTRIBUTORS")];
        let text = "error: couldn't read `crates/x/src/command/CONTRIBUTORS`: No such file or directory (os error 2)";
        let (f, h) = run_links(text, &v, &remap_to_dot(VIEW), "/build", &[], &links);
        assert_eq!(f.len(), 1, "{f:?}");
        assert_eq!(
            h,
            [
                "`crates/x/src/command/CONTRIBUTORS` is a symbolic link to `CONTRIBUTORS`, which \
                 is not in this unit's source view; if the unit reads it, add `\"../../CONTRIBUTORS\"` \
                 to `packages.x.extraSources`, or to `packages.x.test.sourceScope` for the \
                 package's test units only"
            ]
        );
        // The same from a predicted view: the target is outside what
        // prediction narrows, so `keep` is no fix.
        let p = SourceView {
            removed: vec![step(PREDICT, &["crates/x"])],
            ..view(VIEW, "crates/x")
        };
        let (_, h) = run_links(text, &p, &remap_to_dot(VIEW), "/build", &[], &links);
        assert!(h[0].contains("`packages.x.extraSources`"), "{h:?}");
        // A target in the package that prediction left out: `keep`.
        let links = [(link.as_str(), "../../data/c.txt")];
        let (_, h) = run_links(text, &p, &remap_to_dot(VIEW), "/build", &[], &links);
        assert_eq!(
            h,
            [
                "`crates/x/src/command/CONTRIBUTORS` is a symbolic link to `crates/x/data/c.txt`, \
                 which is not in this unit's predicted view; if the unit reads it, add \
                 `\"data/c.txt\"` to `packages.x.predictSources.keep`, or name the macro that \
                 reads it in `packages.x.predictSources.pathArguments`"
            ]
        );
        // A target a step left out, and one the repository lacks.
        let links = [(link.as_str(), "../../testdata/c.txt")];
        let (_, h) = run_links(text, &v, &remap_to_dot(VIEW), "/build", &[], &links);
        assert!(
            h[0].ends_with("which is left out by `packages.x.sources.sourceScope`; if the unit reads it, add it in an entry after that one, or change that entry"),
            "{h:?}"
        );
        let links = [(link.as_str(), "gone.txt")];
        let (_, h) = run_links(text, &v, &remap_to_dot(VIEW), "/build", &[], &links);
        assert!(
            h[0].ends_with("`crates/x/src/command/gone.txt`, which is not in the repository"),
            "{h:?}"
        );
    }

    // A directory link: every path under it is one hint; a chain of links
    // ends at the first target that is absent; a loop and a link that
    // resolves give none.
    #[test]
    fn directory_links_chains_and_loops() {
        let v = test_view(TEST_VIEW, "crates/x");
        let assets = format!("{TEST_VIEW}/crates/x/assets");
        let hop = format!("{TEST_VIEW}/crates/x/hop");
        let links = [
            (assets.as_str(), "../../shared/assets"),
            (hop.as_str(), "assets/b.txt"),
        ];
        let text = format!("reading {assets}/a.txt, {assets}/b.txt and {hop}");
        let (f, h) = run_links(&text, &v, &[], TEST_VIEW, &[], &links);
        assert_eq!(f.len(), 2, "{f:?}");
        assert!(
            h[0].starts_with("`crates/x/assets` is a symbolic link to `shared/assets`,"),
            "{h:?}"
        );
        assert!(h[0].contains("`\"../../shared/assets\"`"), "{h:?}");
        assert!(
            h[1].starts_with("`crates/x/hop` is a symbolic link to `shared/assets/b.txt`,"),
            "{h:?}"
        );
        let a = format!("{TEST_VIEW}/crates/x/a");
        let b = format!("{TEST_VIEW}/crates/x/b");
        let links = [(a.as_str(), "b"), (b.as_str(), "a")];
        let (f, _) = run_links(&format!("reading {a}"), &v, &[], TEST_VIEW, &[], &links);
        assert!(f.is_empty(), "{f:?}");
        // Outside the repository.
        let links = [(a.as_str(), "/etc/x/y")];
        let (_, h) = run_links(&format!("reading {a}"), &v, &[], TEST_VIEW, &[], &links);
        assert!(
            h[0].starts_with(
                "`crates/x/a` is a symbolic link to `/etc/x/y`, outside the repository"
            ),
            "{h:?}"
        );
        assert!(h[0].contains("`packages.x.sourceOverlay.\"a\"`"), "{h:?}");
        assert_eq!(package_relative("", "a/b"), "a/b");
        assert_eq!(package_relative("crates/x", "crates/x"), ".");
        assert_eq!(package_relative("crates/x", "crates/y/z"), "../y/z");
    }

    // A real file system: `probe` on a link that dangles, a path under a
    // directory link that dangles, and a link that resolves.
    #[test]
    fn probe_reads_links() {
        let dir = std::env::temp_dir().join(format!("breakbulk-hints-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("d")).unwrap();
        std::fs::write(dir.join("f"), "").unwrap();
        std::os::unix::fs::symlink("../gone", dir.join("d/l")).unwrap();
        std::os::unix::fs::symlink("../f", dir.join("d/ok")).unwrap();
        let dangling = Entry::Dangling {
            link: dir.join("d/l"),
            target: dir.join("gone"),
        };
        assert_eq!(probe(&dir.join("d/l")), dangling);
        assert_eq!(probe(&dir.join("d/l/x/y")), dangling);
        assert_eq!(probe(&dir.join("d/ok")), Entry::Present);
        assert_eq!(probe(&dir.join("d/none")), Entry::Absent);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    #[test]
    fn many_paths_are_counted() {
        let v = view(VIEW, "crates/x");
        let text: String = (0..12)
            .map(|i| format!("{VIEW}/assets/{i}.txt\n"))
            .collect();
        let (_, h) = run(&text, &v, &[], VIEW, &[]);
        assert_eq!(h.len(), MAX_HINTS + 1);
        assert_eq!(h[MAX_HINTS], "(2 more paths missing from the source view)");
    }

    #[test]
    fn test_run_view_from_the_manifest_dir() {
        let spec: TestRun = serde_json::from_str(
            r#"{"package": "x", "packageDir": "crates/x", "removed": [{"step": "runFiles", "paths": [""]}]}"#,
        )
        .unwrap();
        let v = spec
            .view(Path::new(&format!("{TEST_VIEW}/crates/x")))
            .unwrap();
        assert_eq!(v.root, TEST_VIEW);
        assert_eq!(v.removed, [step("runFiles", &[""])]);
        assert!(spec.view(Path::new("/elsewhere/crates/y")).is_none());
        let root: TestRun = serde_json::from_str(r#"{"package": "x", "packageDir": ""}"#).unwrap();
        assert_eq!(root.view(Path::new(TEST_VIEW)).unwrap().root, TEST_VIEW);
    }

    // wasmtime-c-api-impl: a build script that declares paths relative to
    // the package directory, then fails. The declared files are there;
    // read against the remap's target (the repository root) they are not.
    #[test]
    fn a_path_there_under_any_reading_gets_nothing() {
        let v = view(VIEW, "crates/c-api");
        let pkg = format!("{VIEW}/crates/c-api");
        let text = "cargo:rerun-if-changed=cmake/features.cmake\nthread 'main' panicked: failed to execute command: No such file or directory (os error 2)\nis `cmake` not installed?";
        let present = format!("{pkg}/cmake/features.cmake");
        let (f, _) = run(text, &v, &remap_to_dot(VIEW), &pkg, &[&present]);
        assert!(f.is_empty(), "{f:?}");
    }

    // atuin: sqlx's `migrate!("./migrations")` names its directory
    // relative to the package; deno: `ascii_str_include!("./gen.js")`.
    // rustc's own message names the same file from the working directory.
    #[test]
    fn a_manifest_relative_path_is_one_file() {
        let v = SourceView {
            removed: vec![step(PREDICT, &["runtime/features"])],
            ..view(VIEW, "runtime/features")
        };
        let text = "error: couldn't read `runtime/features/./gen.js`: No such file or directory (os error 2)\n  |\n3 | deno_core::ascii_str_include!(\"./gen.js\")";
        let (f, h) = run(text, &v, &remap_to_dot(VIEW), VIEW, &[]);
        assert_eq!(f.len(), 1, "{f:?}");
        assert!(
            h[0].contains("add `\"gen.js\"` to `packages.x.predictSources.keep`"),
            "{h:?}"
        );
        // Only the macro's argument: read against the package directory.
        let (f, _) = run(
            "error: migrations: \"./migrations\" No such file",
            &v,
            &remap_to_dot(VIEW),
            VIEW,
            &[],
        );
        assert_eq!(f.len(), 1, "{f:?}");
        assert_eq!(f[0].rel(), "runtime/features/migrations");
        // A name that is the end of another found path is that path.
        let text = "reading crates/a/data/x.txt failed\n reading data/x.txt failed";
        let (f, _) = run(text, &test_view(VIEW, "crates/b"), &[], VIEW, &[]);
        assert_eq!(f.len(), 1, "{f:?}");
        assert_eq!(f[0].rel(), "crates/a/data/x.txt");
    }

    // ruff: a test's diff header and Cargo's warning name doubled paths
    // that are no failed read.
    #[test]
    fn a_repeated_package_directory_needs_a_not_found_message() {
        let v = test_view(TEST_VIEW, "crates/ty");
        let text = format!(
            "--- {TEST_VIEW}/crates/ty/crates/ty/resources/mdtest/a.md\n+++ new\n-x\n+y\nwarning: \
             `{TEST_VIEW}/crates/ty/crates/ty/Cargo.toml` ignored\nmore\nlines\nhere"
        );
        let (f, _) = run(&text, &v, &[], &format!("{TEST_VIEW}/crates/ty"), &[]);
        assert!(f.is_empty(), "{f:?}");
        // A relative path the test prints from the package directory, whose
        // place relative to the repository root is there.
        let present = format!("{TEST_VIEW}/crates/ty/resources/mdtest/a.md");
        let text = "Failed to read crates/ty/resources/mdtest/a.md: No such file";
        let (f, _) = run(
            text,
            &v,
            &[],
            &format!("{TEST_VIEW}/crates/ty"),
            &[&present],
        );
        assert!(f.is_empty(), "{f:?}");
    }

    // ruff: insta's step leaves out the package's `.snap` files, not the
    // package directory.
    #[test]
    fn a_name_pattern_report() {
        let v = SourceView {
            removed: vec![
                step("targetRoots", &["crates/x/tests/normalizer.rs"]),
                step("instaSnapshots", &["crates/x/**/*.snap"]),
            ],
            ..test_view(VIEW, "crates/x")
        };
        let text = format!(
            "error[E0583]: file not found for module `normalizer`\n = help: to create the module \
             `normalizer`, create file \"{VIEW}/crates/x/tests/normalizer.rs\" or \
             \"{VIEW}/crates/x/tests/normalizer/mod.rs\"\nreading {VIEW}/crates/x/tests/snapshots/a.snap"
        );
        let (_, h) = run(&text, &v, &[], VIEW, &[]);
        assert_eq!(h.len(), 2, "{h:?}");
        assert!(
            h[0].starts_with(
                "`crates/x/tests/normalizer.rs` is left out by `packages.x.sources.targetRoots`"
            ),
            "{h:?}"
        );
        assert!(
            h[1].starts_with(
                "`crates/x/tests/snapshots/a.snap` matches `crates/x/**/*.snap`, which is left out \
                 by `packages.x.sources.instaSnapshots`"
            ),
            "{h:?}"
        );
        assert!(glob_match("*.snap", "a.snap"));
        assert!(glob_match("a*b*c", "abxc"));
        assert!(!glob_match("*.snap", "a.snap.new"));
        assert!(!glob_match("a*a", "a"));
        assert_eq!(Report::parse("**/*.rs").dir, Path::new(""));
    }

    // atuin: a unit whose prediction fell back sees its own view, which
    // prediction did not narrow.
    #[test]
    fn a_fallen_back_view_is_its_own() {
        let predicted = |fell_back: &str| SourceView {
            removed: vec![step(PREDICT, &["crates/x"])],
            fallback: Some(Fallback {
                fell_back: fell_back.into(),
                removed: view(VIEW, "crates/x").removed,
            }),
            ..view(VIEW, "crates/x")
        };
        let text = format!("error: couldn't read `{VIEW}/crates/x/src/gone.txt`: No such file");
        let (_, h) = run(&text, &predicted("false"), &[], VIEW, &[]);
        assert!(h[0].contains("predicted view"), "{h:?}");
        let (f, _) = run(&text, &predicted("true"), &[], VIEW, &[]);
        assert!(f.is_empty(), "{f:?}");
        let text = format!("error: couldn't read `{VIEW}/crates/x/tests/a.txt`: No such file");
        let (_, h) = run(&text, &predicted("true"), &[], VIEW, &[]);
        assert!(h[0].contains("sources.testsDir"), "{h:?}");
    }

    // ruff: a test that fails reading a sibling's fixtures without naming
    // them.
    #[test]
    fn a_test_run_that_names_no_path() {
        let v = test_view(TEST_VIEW, "crates/ruff");
        let list = |p: &Path| match p.strip_prefix(TEST_VIEW).unwrap().to_str().unwrap() {
            "" => vec!["Cargo.toml".to_owned(), "crates".to_owned()],
            "crates" => vec!["ruff".to_owned()],
            _ => Vec::new(),
        };
        let text = "thread 'linter' panicked at crates/ruff/tests/a.rs:3:9:\ncalled `Result::unwrap()` on an `Err` value: Os { code: 2, kind: NotFound, message: \"No such file or directory\" }";
        let cwd = format!("{TEST_VIEW}/crates/ruff");
        let h = test_run_hints("ruff", text, Some(&v), Path::new(&cwd), &list);
        assert_eq!(h.len(), 1, "{h:?}");
        assert!(
            h[0].starts_with(
                "the run failed without naming a path (`called `Result::unwrap()` on an `Err` \
                 value: Os { code: 2, kind: NotFound, message: \"No such file or directory\" }`); \
                 of the repository, this run's view holds only `Cargo.toml`, `crates/ruff`."
            ),
            "{h:?}"
        );
        assert!(h[0].contains("`packages.ruff.test.sourceScope`"), "{h:?}");
        // A failure that is no missing file, and the root package.
        assert!(
            test_run_hints("ruff", "assertion failed", Some(&v), Path::new(&cwd), &list).is_empty()
        );
        let root = test_view(TEST_VIEW, "");
        assert!(test_run_hints("ruff", text, Some(&root), Path::new(TEST_VIEW), &list).is_empty());
    }
}
