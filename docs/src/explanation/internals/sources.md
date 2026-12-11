# Fetching and source views

Crates are fetched from the lockfiles: registry crates at build time, git sources during evaluation. Your own packages get source views, filtered copies of their directories, and planning runs over a skeleton with empty source files. This page covers each of those.

Fetch derivations are created from the lockfiles at evaluation time. Registry crates download at build time. Git sources are fetched during evaluation.

Every `Cargo.lock` in the repository is read with `builtins.fromTOML`. Entries are merged by (source, name, version, checksum), so a crate locked by several workspaces is fetched once.

Each remote entry first goes through [`crateSources`](../../reference/options/repository.md#cratesources), in order. The first function that returns `{ path; subdir; }` supplies the crate, and the built-in fetchers below are not used for it. The function gets the built-in result as `entry.defaultSource`, which is only fetched if the function reads it. See [Supply or patch a crate's source](../../how-to/crate-sources.md).

## Registry crates

- A registry entry is served by the [`registries`](../../reference/options/repository.md#registries) entry whose `index` is the entry's index URL. crates.io is `registries.crates-io`, and its sparse index counts as its git one.
- The crate becomes `registries.<name>.fetch` (by default `fetchurl`) of the URL from the `dl` template, using the lockfile's SHA-256 checksum. For crates.io, that is `https://static.crates.io/crates/<name>/<name>-<version>.crate`. An unpack derivation then writes the `.cargo-checksum.json` (`{"files":{},"package":"<checksum>"}`) that Cargo's directory sources require.
- Other registries need their download URL template from [`registries.<name>.dl`](../../reference/options/repository.md#registriesnamedl), because reading the registry's `config.json` would need a fetch at evaluation time. A mirror changes `dl`; credentials go through `fetch` ([Fetch from a mirror or a private registry](../../how-to/registries.md)).

## Git dependencies

- A `git+<url>?…#<rev>` entry becomes `builtins.fetchGit { url; rev; allRefs = true; shallow = true; }`. A full revision makes the input locked, so this works in pure evaluation without a hash.
- The settings of a source are the [`git`](../../reference/options/repository.md#git) entry under its full source string, else the one under its URL ([Use git dependencies](../../how-to/git-dependencies.md)).
- Without a content hash, every fresh machine clones the source during evaluation, and evaluation fails if the remote is unreachable. `git.<source>.hash` (optional) switches that source to a fixed-output fetch, which a binary cache can serve. This follows crane's `outputHashes`.
- The crate inside the repository is found by walking the fetched tree's `Cargo.toml` files, stopping at the first match. `git.<source>.subdirs.<crate>` skips the walk.
- Fetches are keyed by URL and locked revision, because two workspaces can lock the same git source at different revisions.
- With `lazy-trees = true` (Determinate Nix), `builtins.fetchGit` returns a virtual store path. That path does not exist, and it changes with every evaluation. So breakbulk copies each fetched tree to its real store path with `builtins.path` and the tree's NAR hash. Nix skips the copy when the path is already in the store. A crate's source path then names a real path, also where breakbulk writes it without string context, such as the source list of `noSourceReferences`. A `git.<source>.tree` or a `crateSources` path that is a fetched tree (a `fetchGit` or `fetchTree` result, or a flake input) gets the same treatment.

### Settings that name a fetched tree

A setting can name a path in a fetched tree as a string: `packages.<name>.env.FOO = "${inputs.foo}/data"`, or a rustflag `-L native=${inputs.foo}/lib`. With lazy trees, that string names the virtual path. Where the string reaches a derivation with its context, Nix puts the real path in its place. But breakbulk writes some strings without their context: the planner's spec (linker and rustflags), the generated Cargo config, the tool paths for instantiation, the dev shell's Cargo environment, dynamic mode's `values.json`, and the patterns of `noStorePaths`' `allow`. There, the virtual path would name nothing and change the derivation on every evaluation.

So at each of those places, breakbulk replaces every virtual path in the string with its real one first (`util.devirtualizeAndDiscard`; `util.devirtualize` keeps the context).

- **Finding a virtual path:** no builtin returns the real path of a virtual one. But Determinate Nix's `builtins.hashString` hashes a string with its virtual paths replaced by the real ones. So a store path in the string's context whose hash with its context differs from its hash without context is virtual. On Nix without lazy trees, and on Lix, the two hashes always agree, and the string is unchanged.
- **The real path:** `builtins.path` copies the virtual path's tree under the same name, as Nix does when the path reaches a derivation, so it is the same store path. This copies the tree during evaluation. Any unit that reads the value would copy it anyway.
- A `git.<source>.tree` or `crateSources` path that is such a string (`"${inputs.foo}"`, with no NAR hash) gets the same treatment.

## Vendoring for planning

Each workspace gets a vendor directory with one subdirectory per source, following crane's layout:

- **Registries:** one directory per registry, named by a hash of its URL.
- **Git:** one directory per source id (URL plus `branch`, `tag` or `rev` query, without the locked revision), named by a hash of the id.
- **Inside each:** `<name>-<version>` symlinks to the fetched crates, for crates in this workspace's lockfile only. A git crate, or a crate from `crateSources`, is a directory of symlinks to its files instead, with a `.cargo-checksum.json` that lists no files and has the lockfile's checksum (none for git).

Generated config, passed as a file (`--config <file>`; an inline `--config` value may hold only one dotted key), replaces each source with its directory:

```toml
[source.crates-io]
replace-with = "breakbulk-<hash>"
[source.breakbulk-<hash>]
directory = "<vendor>/<hash>"
[source."git+https://github.com/me/serde?rev=abc"]
git = "https://github.com/me/serde"
rev = "abc"
replace-with = "breakbulk-<hash2>"
```

The planner sees exactly the crates in the lockfile, the lockfile's checksums are verified, and two sources providing the same name and version never collide.

Git crates that use workspace inheritance get the original `[workspace]` table as a stub `Cargo.toml` one level above them, so Cargo's own `find_workspace_root` does the merge. When one git source supplies inheriting crates from several workspaces (Sui's root and `external-crates/move` workspaces, for example), each workspace's table goes in its own hidden folder, `<hash>/.breakbulk-workspace-<hash>/Cargo.toml`, and each such crate's vendored manifest gets a `package.workspace` pointer to it; Cargo reads inheritable fields from a pointed-to workspace without checking membership. Directory sources only read immediate subfolders and the workspace search does not resolve symlinks, so neither nesting nor symlinks work. See [spikes/git-multi-workspace.md](https://github.com/schlarpc/breakbulk/blob/spikes-archive/docs/spikes/git-multi-workspace.md).

## Source views

A workspace package's source is a view of the repository root: a `lib.fileset` value copied to the store with the repository root as its root. Because the root is the repository root, relative paths outside the crate resolve unchanged. Every path in the repository that a unit names (its working directory, a config `[env]` path) resolves in the unit's own view ([Path rewriting](planner.md#path-rewriting)).

### Units and their views

Every unit of a package gets a view chosen for it, from a *descriptor*:

| Field | Value |
| --- | --- |
| `unit` | `"compile"`, `"build-script-run"`, `"doctest"` or `"test-run"` |
| `test` | whether the unit is one of the package's test units: a test compile, a doctest or a test run |
| `cargoTarget` | the Cargo target the unit is of, `{ kind, name, path }` (`path` relative to the package directory): the compiled target, the build script of a run, the library of a doctest, the test binary of a run; null for the package's own view |
| `root`, `packageDir`, `workspaceDir` | the repository root, and the package's and the workspace's directories relative to it |
| `targets`, `memberDirs` | the package's Cargo targets, and the directories of the workspace's members |
| `references` | the paths in the package directory that its `.rs` files name with a literal string, `{ from, to }` relative to the root (`from` the file): the string of `include!`, `include_str!`, `include_bytes!` and of `path = "…"` (`#[path]`, `cfg_attr`), relative to the file, and the string after `env!("CARGO_MANIFEST_DIR")` (in `concat!`), relative to the package. Read from the text, not parsed, once per package: a string in a comment counts too, which only keeps a file in a view |

A test compile is a compile Cargo builds with the package's dev-dependencies: a `--test` compile, an integration test or bench (with or without the libtest harness), or an example. The planner records it on each compile unit (`test` in [`plan.json`](../../reference/plan-format.md)) from the unit's Cargo target, not from `--test`: Cargo compiles a `harness = false` test or bench as a plain bin, without `--test`, and such a test's own crate root is in `tests/`. Examples are test compiles because an example that reads `tests/data/…` works under Cargo; test and check plans build them, build plans never do, so their wider view rebuilds no product. A doctest compiles and runs in one rustdoc process.

The planner records the target of each compile unit (`cargoTarget` in [`plan.json`](../../reference/plan-format.md)); a build-script run's is its script's, a doctest's the package's library, a test run's its binary's. The package has three views of its own, with no target: its non-test compiles' (`test = false`), its test compiles' (`test = true`) and its test runs'. A unit whose files differ from its package's view gets a view of its own; one whose files are the same shares the package's, as does a unit the planner matched to no target. Whether they differ is decided on the file sets, without copying anything; each view of its own is a copy of its files in the store, made at evaluation. With the built-in steps only, the compiles of a target the `targetRoots` step narrows have one, and the build-script runs, doctests and test runs share their package's. Cargo re-runs a build script on an edit to any file of its package unless the script declares `rerun-if-changed` paths, and a script may read any of them (one that runs `cargo` on its own package needs every target's root), so without [source prediction](#source-prediction) an edit to an example or a bin re-runs the package's build script, and the package's units that depend on the run rebuild.

Instantiation sees the views by key only: `src:<dir>` and `test-src:<dir>` for the package's views, and `src:<dir>#<id>` and `test-src:<dir>#<id>` for a unit's own, where `<id>` is the target (`<kind>/<name>`), `run/custom-build/<name>` for a build-script run or `doctest`. `sources.json` lists the identities that have one, by directory. A key for a unit the package has no view for falls back to the package's key, so a prediction that misses a target gives a wider view, never a failed build. Test runs are not instantiated: each run's working directory is the package directory of its own run view, or of its package's test view (its test binary's `CARGO_MANIFEST_DIR`) when the files are the same.

### The pipeline

Each view is the result of the package's [`sources`](../../reference/options/packages.md#packagesnamesources) entries, named steps run in order. A step is a function from the descriptor and `default`, the previous step's result, to a file set; the first step gets the empty set. The built-in entries, each made by a constructor of `breakbulk.lib.sourceSteps`, come first, in this order:

1. **`package`**: the package directory, minus `target/`, `.git`, the `result` and `result-*` symlinks of `nix build` (`sourceViews.junkPaths`; a `results/` directory or `result.json` stays) and any nested directories that belong to other workspace members. The files the variant's workspace wrapper reads from the compile's working directory ([`wrapperConfig.workingDirFiles`](../../reference/options/workspaces.md#workspacesnamevariantsnamewrapperconfig)) are added here, for every unit: the workspace root for a member, so in a clippy variant the workspace's `Cargo.toml`, which clippy's `lint_groups_priority` reads there and skips the lint without a word when it is missing.
2. **`testsDir`**: for the non-test units, the package's `tests/` directory is removed.
3. **`targetRoots`**: for a target's compiles, the crate roots of the package's other bins, examples, tests and benches are removed. A root `<dir>/main.rs` counts as its whole directory when `<dir>` is not `src`, `src/bin`, `tests`, `benches` or `examples` (`src/bin/tool/main.rs` removes `src/bin/tool`). For the library, a bin or a build script, the `examples/` and `benches/` directories are removed too. A path that holds the target's own root, the library's root or a build script is never removed. Files that are no target's root, such as `tests/common/mod.rs`, stay. The targets are predicted from the manifests, as [root names](instantiation.md#root-names-are-fixed-at-evaluation-time) are.
4. **`namedPaths`**: the package's files that a `.rs` file of the view names with a literal path are put back, and then what those files name, until nothing changes: a library's `include_str!("../examples/intro.md")`, a bin's `include!("./other.rs")` of another bin's root, a test's `concat!(env!("CARGO_MANIFEST_DIR"), "/src/main.rs")`, which the test reads when it runs. The names come from the descriptor's `references`, below. Only files of the package directory that the `package` step holds come back. A named path through a symbolic link stands for the link, which is not followed, as nowhere in the views. A path built any other way (`concat!("../", "x")`, `Path::join`) is not seen: `extraSources` or `test.sourceScope` names it.
5. **`sourceScope`**: [`test.sourceScope`](../../reference/options/packages.md#packagesnametestsourcescope) entries are added for the test units. For the others, the entries inside the package are removed.
6. **`extraSources`**: [`extraSources`](../../reference/options/packages.md#packagesnameextrasources) are added, for every unit, at their original relative paths.
7. **`runFiles`**: for test runs, when [`test.runFiles`](../../reference/options/packages.md#packagesnametestrunfiles) is set, the result is only the listed paths (relative to the package directory). A listed path that does not exist is an evaluation error.

The steps that take files out of the package directory come before the ones that add files, so nothing a later step adds is taken out again: an `extraSources` path under `tests/` is in the library's view, and a `test.sourceScope` that holds the package directory gives the test compiles every target's root.

Every string path in a package's settings (`extraSources`, `test.sourceScope`, `test.runFiles`, `predictSources.keep`, `sourceOverlay`) is relative to the package directory; a path value is absolute. An `extraSources` or `test.sourceScope` entry outside the repository, or one that does not exist, fails at evaluation, naming the option and the package. So the options are a convenience layer over the entries. An entry of the user's (or of a [`sysDefaults.dependents`](../../reference/options/repository.md#sysdefaultsdependents) entry, such as insta's) runs after the built-in ones unless its `after` or `before` places it; `null` removes an entry, built-in or not, and a higher layer can move one. Entries no constraint orders run built-in ones first, then by name. A step must take `...`. breakbulk passes one extra argument, so that a step without `...` fails on its first call, not later when breakbulk adds an argument.

The view always holds the package directory, also when no file in it is chosen (`runFiles = [ ]`), because the package directory is the unit's working directory.

- **Root package:** in a workspace whose root `Cargo.toml` is also a package, that package's directory is the repository root (or the workspace's directory). So its view holds everything there except the other members' directories, unless a `sources` entry narrows it. Each member's units run in the member's own view, which holds the member's directory, never in the root package's.
- **Test runs** read their package's test view, as their test binary's `CARGO_MANIFEST_DIR` names it, unless their run view holds other files. Then the run's working directory and runtime `CARGO_MANIFEST_DIR` are the package directory of that view.
- **Every unit** of a repository package carries its view in the rendered unit (`hints.view`): the root, the package directory, and what each step of its pipeline left out (`removed`: `{ step; paths; }`, the paths relative to the repository root), with, marked `elsewhere`, what the view of the package's non-test units left out, for a path into that view. The pipeline collects them: a built-in step returns `{ files; removed; }`, and for a step that returns a bare file set, `removed` is the file it took away, `<dir>/**/*.<ext>` when the files share an extension, else the deepest directory holding them; not the files, which would change the hint data, part of every unit, with each file added there. A predicted view's are its widest view's and `predictSources`, which may leave out anything; it also carries its own view's (`fallback`), with an input instantiation names, `fell-back:<key>`, that says whether prediction fell back and the unit sees that view instead. IFD mode reads it from the predicted views' derivation, and dynamic-derivation mode's outer derivation gives it, as it gives the view. `sources.json` has them by view key; a test run gets its own run view's from Nix, with no store path (with `ca`, it would re-run on every edit). They are only for the hints when a unit fails naming a path the view lacks ([Missing paths](../../reference/unit-builder.md#missing-paths)): "left out by `sources.<entry>`" for the most specific report that holds the path, or "if it is in the repository, add it to" `extraSources` for any other path outside the package directory. A path that is, or is under, a symbolic link of the view that does not resolve there gets the hint for the link's end instead, with the string the option takes, relative to the package directory. A link's target cannot be known when Nix evaluates (no builtin reads a link), so the views do not follow links themselves; the failed build reads it.
- **Registry and git crates** have no view. A repository path in one of their units points into one constant empty directory instead. Such paths come from Cargo config: `[env]` with `relative = true`, which Cargo sets on every compile and build-script run, and, more rarely, `build.rustflags` naming a repository path (`-L native=…`). The rendered unit lists them (`repositoryPaths`: the path, and the variable or the argument that holds it), only for a hint when the unit fails. For a variable, the hint names [`packages.<name>.env`](../../reference/options/packages.md#packagesnameenv), which replaces Cargo's value (layer 5 over layer 3) with only that directory, as a store path: `packages.openssl-sys.env.OPENSSL_DIR = ./vendor/openssl;`. No option replaces a rustc argument, so for an argument the hint names the path and the flag. A variable the package's `env` already sets is not listed.

### Source prediction

With [`predictSources.enable`](../../reference/options/packages.md#packagesnamepredictsourcesenable) (on by default), a package's compiles and build-script runs read a *predicted view*: the files source prediction finds they read, the files of their own view outside the package directory (an [`extraSources`](../../reference/options/packages.md#packagesnameextrasources) path, a test compile's `test.sourceScope`: added on purpose, and usually read by a proc macro or build script prediction cannot follow), and the paths [`predictSources.keep`](../../reference/options/packages.md#packagesnamepredictsourceskeep) names (functions get the unit's descriptor). A README line or a comment in `Cargo.toml` then changes none of the package's units. Test runs and doctests keep their views. Test compiles keep theirs unless [`predictSources.testCompiles`](../../reference/options/packages.md#packagesnamepredictsourcestestcompiles) is on: a test compile whose own sources use `env!("CARGO_MANIFEST_DIR")` falls back (below), but one that gets it from another crate's macro would read the predicted view's path, which holds no fixtures. Build-script runs keep theirs unless [`predictSources.buildScriptRuns`](../../reference/options/packages.md#packagesnamepredictsourcesbuildscriptruns) is on: Cargo reruns a script for its declared paths, but nothing stops the script reading others (a nested `cargo` reads `Cargo.toml`).

A unit's view is `overlay(predict(pipeline(unit)))`. Prediction reads the package's widest view, its test compiles' with any file of the unit's own view added, not the unit's own: so a predicted read wins over a step that left the file out of the unit's view. A module of a file another target's `#[path]` names, which the `namedPaths` step does not follow, is in the predicted view, and an edit elsewhere in `tests/` still rebuilds no library. Its own view is still what the unit sees when prediction falls back, and the widest view is one copy per package, shared by its predicted units.

**What is predicted.** `breakbulk-predict` parses the sources with syn, without building anything (rustc's own dep-info would need every dependency built first, and so the plan's units before the views of their dependents could exist).

- A compile's crate root and its module tree, followed by rustc's rules (`rustc_expand/src/module.rs`): `foo.rs` owns `foo/`, inline modules add their name to the directory, a `#[path]` file counts as a `mod.rs`, a module file in a block needs `#[path]`. Every `cfg_attr(…, path = …)` alternative and both of `x.rs` and `x/mod.rs` are kept when they exist, so that what rustc picks, or the ambiguity it reports, is the same as in the whole view. Modules and includes in a macro's arguments (`cfg_if!`) count where the macro is used; an `include!`d file's own modules resolve against its directory, as in rustc (`expand_include`).
- Every `include!`, `include_str!` and `include_bytes!` with a literal path, relative to its file; `concat!(env!("CARGO_MANIFEST_DIR"), "…")`, relative to the package; and `#[debugger_visualizer]` files. Under `OUT_DIR` or absolute: no view holds them.
- Not an item under a `#[cfg]` that is false for the compile, nor a `cfg_attr` whose condition is: of the compile's `cfg` set only `test` is known (`cargo test`'s harnesses set it, every other compile and build script does not), so `#[cfg(test)]` and `#[cfg(all(test, …))]` items are skipped in a non-test compile and `#[cfg(not(test))]` ones in a test compile. rustc strips such items before it expands anything, so their modules and includes are not read and nothing in them makes the unit fall back: a library whose `#[cfg(test)] mod tests` uses `env!("CARGO_MANIFEST_DIR")` is still predicted for its non-test compiles. Any other `cfg` (a feature, a platform) is taken as possibly true.
- A build-script run, with `buildScriptRuns`: the paths its script (with its modules and includes) declares in literal `rerun-if-changed` directives, relative to the package. Cargo reruns the script for those paths and no other files.

**When it falls back.** A unit whose files cannot be known from the sources reads the view it would have narrowed: a `mod`, `#[path]` or include in a `macro_rules!` body (it resolves where the macro is used), a `mod $name`, an include with any other computed path, a file syn cannot parse (edition-2015 syntax), `env!("CARGO_MANIFEST_DIR")` other than in an include's path (the compile's view path then ends up in its output, and a program that reads files under it when it runs, such as a test finding its fixtures, would find only the predicted files), a run whose directive paths are computed (`"…={}"`) or that prints no `rerun-if-*` directive at all (Cargo then treats the whole package as its input). A package that build-depends on a crate that prints `rerun-if-changed` from its library code (`autocfg`, `bindgen`, `cxx-build`, `glib-build-tools`, `lalrpop`, `slint-build`, `tauri-build`, `vergen`, `vergen-lib`) keeps its runs' whole view: their curated [`sysDefaults.dependents`](../../reference/options/repository.md#sysdefaultsdependents) entries set [`predictSources.buildScriptRuns`](../../reference/options/packages.md#packagesnamepredictsourcesbuildscriptruns) to `false` when their `buildDependency` argument says the crate's library code runs in the package's build script: the package's own manifest names the crate under `[build-dependencies]`, or names a path package there whose `[dependencies]` reach the crate through path packages (a local crate that wraps `bindgen`). A crate reached otherwise prints for other packages' scripts. A wrapper from the registry or git is not followed, since Cargo.lock does not say which of its dependencies are build ones: give such a package `predictSources.buildScriptRuns = false` itself. Such a unit sees its own view, as without prediction. [`explainPredictions`](../../reference/outputs.md#explainpredictions) lists each unit that falls back, with its reasons.

**Misses.** A file read some other way is not in the predicted view: a proc macro reading a file (template engines, `sqlx`'s `.sqlx`, `include_dir!`, `wit_bindgen::generate!`), a module a proc macro declares. rustc fails on every module or include it cannot read, naming the file, and most proc macros do too; the failure ends with a hint naming `predictSources.keep` ([Missing paths](../../reference/unit-builder.md#missing-paths)). A reader that tests whether a file exists and carries on without it is a silent miss. The curated keeps cover the known ones:

- a workspace wrapper reads files from the compile's working directory (clippy's `lint_groups_priority`, the `Cargo.toml` there, skipped without a word when it is missing), so a variant's `wrapperConfig.workingDirFiles` are in its members' views (pipeline step 2) and their predicted views keep them (the workspace root's). A package outside the workspace keeps none: Cargo runs the wrapper on members only, so its units stay those of a variant without the wrapper;
- `proc-macro-crate`, `find-crate` and `bevy_macro_utils` read the `Cargo.toml` of the crate that uses their macro, from `CARGO_MANIFEST_DIR` (`proc-macro-crate` also the workspace's), so their dependents keep it ([`sysDefaults.dependents`](../../reference/options/repository.md#sysdefaultsdependents)).

Against the dep-info of 1,778 crate roots (1,379 registry crates, 399 of field-trial repositories), prediction found every file rustc read for 1,291 registry roots and fell back for 88, with no undetected miss; the misses in the repositories were `wit_bindgen::generate!`'s `.wit` files, and clippy's `Cargo.toml`. It parses about 15 MB of Rust a second on one core.

**Where it runs.** A predicted unit has a key of its own (`src:<dir>#<kind>/<name>`, `test-src:…`, and `src:<dir>#run/custom-build/<name>` for a build-script run, which instantiation looks up before its script's); the predicted view is that key's value. Each is the tree `breakbulk-predict` writes (the predicted paths that the view has, a directory with everything under it, and the package directory always, as `realize` keeps it), as a `source` store path with a recursive SHA-256 hash.

- IFD mode: one derivation per workspace instance runs `breakbulk-predict` over every predicted view's spec, and Nix copies each tree with `builtins.path`. The derivation reruns after any edit to a predicted package, in a second or so; units then depend only on the copies.
- Dynamic-derivation mode: the outer derivation gets the specs (`--predict`), writes each tree with the same code, and adds it over the daemon socket (`AddToStore`, `r:sha256`). Its NAR is `nix-store --dump`'s, so the path is IFD mode's, and so are the units (`nix run .#test-dynamic -- predict-sources` checks every unit `.drv` path).
- A package with a [`sourceOverlay`](#products-in-a-view): in both modes, a derivation per predicted view runs `breakbulk-predict --one` (writing the tree, or copying the unit's own view when prediction falls back), and the overlay's derivation goes on top of it. Not the shared derivation or the outer derivation: the overlay is a derivation over the predicted view, which those make too late for instantiation to name it. With [`ca`](../../reference/options/repository.md#ca) the predicted view is content-addressed, so a view whose files stay the same leaves the units unchanged; without it, every edit to the package rebuilds its units, as without prediction.

A unit with a predicted view carries the `predictSources` report in its rendered view, for the hints. `noSourceReferences` counts predicted views as source paths in both modes. In dynamic-derivation mode they exist only once the outer derivation runs, so evaluation cannot name them: a derivation per workspace instance (`breakbulk-drv --predicted-paths`) makes each predicted view from its spec, computes the store path the outer derivation gives it without adding it to the store, and lists the paths in a file the check reads (`product.sourcePathFiles`).

### Limits

- A path a test builds at compile time (`concat!(env!("CARGO_MANIFEST_DIR"), "/data/x")`, `include_str!`) is a path in the view the test was compiled in. Files added for test runs only are not there. Such a test needs the files for its compile too.
- A step cannot add a product of the build (a derivation output) to a view: a file set holds repository files only. [Products in a view](#products-in-a-view) do that.

### Products in a view

Some crates read files at a fixed path next to their sources, not through an environment variable: rust-embed's `#[folder = "ui/dist"]`, `include_dir!`, `include_bytes!("../dist/app.wasm")`. [`sourceOverlay`](../../reference/options/packages.md#packagesnamesourceoverlay) places a product (or any derivation or path) at such a path, relative to the package directory:

```nix
packages.assets.sourceOverlay."ui/dist" =
  repo.workspaces.ui.target.wasm32-unknown-unknown.packages.ui;
```

It is a layer on top of the pipeline and of source prediction, not a step of either. A file set is made of files that exist when Nix evaluates; a derivation output exists only once it is built, so a step that took one would make every evaluation build it (import from derivation). Instead, each of the package's views, once realized (and predicted), is copied by a small derivation that puts a symbolic link to each value at its path, replacing whatever the view has there.

- **Only this package's units** get the overlaid views. Its dependents depend on the product through its outputs, as with [`env`](../../reference/options/packages.md#packagesnameenv).
- **Instantiation does not depend on the product.** `breakbulk-instantiate` sees each view by key only (`src:<dir>`), and Nix substitutes the value afterwards, so planning and instantiating the host workspace never build the product.
- **A link, not a copy.** The product is passed by reference. A crate that canonicalizes paths (rust-embed does) sees the product's own store path.
- **A plan gets the views of the packages it can contain**, as it gets their settings: in dynamic-derivation mode the outer derivation depends on every view it is given, so another member's overlay of a product of this plan would make the plan depend on itself. An overlay of a product of the package's own plan is the same cycle; it comes from another variant, as for `env` ([Products as inputs](../configuration.md#products-as-inputs)).

## The planning skeleton

The plan derivations' source is a skeleton, so they are rebuilt only when the manifests, the lockfile, config or the toolchain change:

- every `Cargo.toml`, `Cargo.lock`, `.cargo/config.toml` and `rust-toolchain.toml`;
- an empty `README.md`, `README.txt` or `README` wherever one exists, because Cargo sets `CARGO_PKG_README` from its presence;
- an empty file for every file name in the conventional target directories (`src/lib.rs`, `src/main.rs`, `src/bin`, `examples`, `tests`, `benches`, including `*/main.rs` forms), every explicit `path =` target and every `build.rs`.

The skeleton copies file names only and needs no discovery rules; Cargo performs its own discovery during the trace.
