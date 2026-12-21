# Run snapshot tests

Snapshot-test libraries compare a test's output with a file in the
repository. Most of them find the file from the workspace root, because
`file!()` paths are relative to it. breakbulk builds and runs each test
in a [source view](../explanation/internals/sources.md#source-views), a
copy of the package's files in the store, not in your checkout. This page
says what each library needs there.

## What works by default

| Library | How it finds its files | In breakbulk |
| --- | --- | --- |
| snapbox (`file![…]`, `str![…]`) | `CARGO_RUSTC_CURRENT_DIR` at compile time, when the project sets it in `[env]`; otherwise the topmost directory above the compile's `CARGO_MANIFEST_DIR` that has a `Cargo.toml` (checked when the test runs) | works, with a curated default, [below](#snapbox-and-expect-test) |
| trycmd | case files relative to the working directory | works |
| expect-test (`expect_file![…]`) | `CARGO_WORKSPACE_DIR` at run time; otherwise the topmost directory above the run's `CARGO_MANIFEST_DIR` that has a `Cargo.toml` | works, with a curated default, [below](#snapbox-and-expect-test) |
| insta | `INSTA_WORKSPACE_ROOT` at run time, then at compile time; otherwise `cargo metadata --no-deps` in the package directory | works, with a curated default, [below](#insta) |

Test runs run in the package directory of the view, as Cargo runs them,
so trycmd's paths work as they are. No view holds the workspace's root
`Cargo.toml` or `Cargo.lock` unless something puts it there, so an edit
to the root manifest re-runs no test of a package that does not need it.

## snapbox and expect-test

Two curated
[`sysDefaults.dependents`](../reference/options/repository.md#sysdefaultsdependents)
entries cover them:

- **snapbox**: every package that depends on snapbox directly gets a
  [`sources`](../reference/options/packages.md#packagesnamesources) entry,
  `workspaceManifest`, that puts the workspace's root `Cargo.toml` in its
  test views: its test compiles' and its test runs'. snapbox fixes the
  compile's `CARGO_MANIFEST_DIR` when the test compiles and looks for the
  topmost `Cargo.toml` above it when the test runs, so both need the
  file. An edit to the root manifest then rebuilds that package's test
  binaries and re-runs its tests; its library, bins and products never
  see the file. trycmd, which depends on snapbox, needs nothing: it calls
  none of these macros. With
  [`predictSources.testCompiles`](../reference/options/packages.md#packagesnamepredictsourcestestcompiles),
  the test runs read `file!["…"]` snapshots from the test compile's
  predicted view, so the entry also names `file` in
  [`predictSources.pathArguments`](../reference/options/packages.md#packagesnamepredictsourcespatharguments):
  each test compile keeps the snapshots its sources name, relative to
  the file, and the root `Cargo.toml`. A snapshot edit then rebuilds the
  test binaries that name it.
- **expect-test**: every package that depends on it gets
  `CARGO_WORKSPACE_DIR` in its test runs' environment, the workspace root
  in the files the run reads (as `INSTA_WORKSPACE_ROOT`
  [below](#insta)). No file is added, so an edit to the root manifest
  re-runs none of its tests.

`sysDefaults.dependents.snapbox = null` turns the first off. Another
library that looks for the topmost `Cargo.toml` finds the package's
instead; its failure names a path that repeats the package directory
(`crates/x/crates/x/tests/…`), and the hint names a `sources` entry. Add
the root manifest as snapbox's entry does:

```nix
packages.my-crate.sources.workspaceManifest = { default, test, root, workspaceDir, ... }:
  if test
  then lib.fileset.union default (root + "/${workspaceDir}/Cargo.toml")
  else default;
```

(for a workspace at the repository root, `root + "/Cargo.toml"`).

A snapshot test that starts Cargo itself, such as `cargo run --example`
to get the output it compares, needs the workspace, the vendored
dependencies and a toolchain in its test run; see [Tests that run
Cargo](nested-cargo.md#tests-that-run-cargo).

## insta

insta runs `cargo metadata` to find the workspace root. That fails in a
view, because Cargo wants every member of the workspace, and the view
holds only the package. insta would then use the package directory, find
no snapshot, and try to write a new one into the store, which fails with
`Permission denied`.

So every member that depends on insta gets two variables in its test
runs and doctests, and a `sources` function, from the curated
[`sysDefaults.dependents.insta`](../reference/options/repository.md#sysdefaultsdependents):

- `INSTA_WORKSPACE_ROOT`: the workspace root in the files the run reads.
  That is the "run" view for a test run (narrower with
  [`test.runFiles`](../reference/options/packages.md#packagesnametestrunfiles)),
  the test view for a doctest, or your checkout for a test app with
  `checkout`.
- `INSTA_UPDATE = "no"`: on a mismatch, insta prints the diff and the test
  fails. Without it, insta also tries to write a `.snap.new` file.
- The package's `.snap` files are left out of every view but the "run"
  view: the library, bins and test compiles do not see them. insta
  reads a snapshot when the test runs, never when it compiles, so an
  edit to a snapshot re-runs the package's tests and rebuilds nothing.
  Code that reads a `.snap` file at compile time (`include_str!`), or a
  doctest that compares snapshots, does not find it; set your own
  `sources`, or turn the default off.

The value of `INSTA_WORKSPACE_ROOT` is a function of the run,
`run: run.workspaceRoot`. You can use the same form for any other
variable in `test.env`. To set your own values, set the variables in
`test.env`, which wins over the default. To turn the default off:

```nix
sysDefaults.dependents.insta = null;
```

## Keep snapshot files test-only

Only tests read snapshot files. If the library or a bin can see them, an
edit to a snapshot rebuilds the library and everything that depends on
it.

- With insta, the curated default above keeps every `.snap` file of the
  package out of the library's, bins' and test compiles' views.
- Snapshots under `tests/` are test-only already: the `tests/` directory
  is in the test views only (the built-in
  [`sources`](../reference/options/packages.md#packagesnamesources) entry
  `testsDir`).
- Other snapshot files under `src/` (snapbox's or expect-test's, or
  insta's with the default off) are in the non-test units' views. Leave
  them out of those with a
  [`sources`](../reference/options/packages.md#packagesnamesources)
  entry:

```nix
modules = [
  ({ lib, ... }: {
    packages.my-crate.sources.snapshots = { default, test, root, packageDir, ... }:
      let snaps = lib.fileset.fileFilter (f: f.hasExt "snap") (root + "/${packageDir}/src");
      in if !test then lib.fileset.difference default snaps else default;
  })
];
```

An edit to a snapshot then rebuilds no library, bin or product. For whole
directories,
[`test.sourceScope`](../reference/options/packages.md#packagesnametestsourcescope)
does the same without a step. More recipes are in [Rebuild less when
unrelated files change](filter-source.md).

## Update snapshots

A test run cannot update a snapshot: its view is in the Nix store, which
is read-only. When the output changes, the test fails and shows the
difference.

To accept new output, run the tests with Cargo in your checkout, for
example in the dev shell, and commit the changed files:

| Library | Command |
| --- | --- |
| insta | `cargo insta test --review`, or `INSTA_UPDATE=always cargo test` |
| snapbox | `SNAPSHOTS=overwrite cargo test` |
| trycmd | `TRYCMD=overwrite cargo test` |
| expect-test | `UPDATE_EXPECT=1 cargo test` |

The next build sees the new files and passes.
