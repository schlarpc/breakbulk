# Curated settings for the packages that depend on a crate, by the
# crate's name: what a library needs from its dependents' units and test
# runs rather than from its own (lib/sys-defaults.nix). Each value is the
# `sysDefaults.dependents.<name>` settings module, or a function of the
# crate's lockfile entry, `direct` and `buildDependency` (`{ version,
# direct, buildDependency, ... }`) that returns one. lib/modules/top.nix defines
# them at `mkDefault` priority.
{ lib }:
let
  # Build-dependencies whose library code prints `rerun-if-changed`
  # directives for the build script, each checked in the crate's source
  # (latest release, 2026-11): source prediction reads only the script's
  # own literal directives, so a package that build-depends on one keeps
  # its build-script runs' whole view. Only a build-dependency, direct or
  # behind a local wrapper (`buildDependency`): a crate reached otherwise
  # prints for other packages' scripts, not this package's. Not prost-build (it prints none), nor cc, pkg-config or
  # napi-build (only `rerun-if-env-changed`).
  directivePrinter =
    { buildDependency, ... }:
    {
      # Forced: turning `buildScriptRuns` on for every member
      # (memberDefaults) must not reach a run whose directives source
      # prediction cannot read. `sysDefaults.dependents.<crate> = null`
      # removes it.
      config = lib.mkIf buildDependency { predictSources.buildScriptRuns = lib.mkForce false; };
    };
  # `predictSources.pathArguments` entries for a crate's direct dependents.
  pathArguments =
    entries:
    { direct, ... }:
    {
      config = lib.mkIf direct { predictSources.pathArguments = entries; };
    };
in
{
  # insta finds snapshots under `INSTA_WORKSPACE_ROOT`, else through
  # `cargo metadata`, which fails in a source view (it wants every
  # member). `INSTA_UPDATE = "no"`: a mismatch prints its diff and fails,
  # where insta would otherwise try to write `.snap.new` into the store.
  # insta reads `.snap` files when the test runs, never when it compiles,
  # so every view but the test runs' leaves them out and a snapshot edit
  # only re-runs the tests.
  insta = {
    test.env = {
      INSTA_WORKSPACE_ROOT = run: run.workspaceRoot;
      INSTA_UPDATE = "no";
    };
    sources.instaSnapshots =
      {
        default,
        unit,
        root,
        packageDir,
        ...
      }:
      if unit != "test-run" then
        lib.fileset.difference default (
          lib.fileset.fileFilter (f: f.hasExt "snap") (root + "/${packageDir}")
        )
      else
        default;
  };

  # expect-test resolves a relative `expect_file!` path, and the file an
  # `expect!` is in, against `CARGO_WORKSPACE_DIR` when the test runs, and
  # only without it against the topmost directory with a `Cargo.toml`
  # above `CARGO_MANIFEST_DIR` (1.5.1, `to_abs_ws_path`). Not the
  # workspace's `Cargo.toml` in the views: an edit to it would re-run
  # every dependent's tests.
  expect-test = {
    test.env.CARGO_WORKSPACE_DIR = run: run.workspaceRoot;
  };

  # snapbox's `file!` and `current_dir!` resolve against the topmost
  # directory with a `Cargo.toml` above the test compile's
  # `CARGO_MANIFEST_DIR`, which `env!` fixes when the test compiles and
  # the run checks for (1.2.2, `cargo_rustc_current_dir!`), so the
  # workspace's `Cargo.toml` is in its direct dependents' test views:
  # their compiles' (the path the run checks) and their runs' (a test
  # that runs `cargo`). Not `CARGO_RUSTC_CURRENT_DIR`, which snapbox
  # prefers: it is read with `option_env!` when the test compiles, and no
  # setting gives a compile its own view's path. Only direct dependents:
  # the macros expand in the crate that calls them, and trycmd (1.2.1),
  # which depends on snapbox, calls none of them; its cases are relative
  # to the run's working directory.
  #
  # `file!["…"]` is relative to the file that uses it, under that root:
  # a test compiled in a predicted view (`testCompiles`) reads it from
  # that view when it runs, so `pathArguments` keeps it there, and keeps
  # the workspace's `Cargo.toml` that finds the root (in the package
  # directory for a root package; a member's view has it already).
  # `file![_]` reads `tests/snapshots/` from the run's working directory.
  snapbox =
    { direct, ... }:
    {
      config = lib.mkIf direct {
        predictSources.pathArguments.file.relativeTo = [ "file" ];
        predictSources.keep = [
          (
            {
              test,
              root,
              workspaceDir,
              ...
            }:
            if test then
              lib.fileset.maybeMissing (
                root + "/${if workspaceDir == "" then "" else workspaceDir + "/"}Cargo.toml"
              )
            else
              lib.fileset.unions [ ]
          )
        ];
        sources.workspaceManifest =
          {
            default,
            test,
            root,
            workspaceDir,
            ...
          }:
          if test then
            lib.fileset.union default (
              root + "/${if workspaceDir == "" then "" else workspaceDir + "/"}Cargo.toml"
            )
          else
            default;
      };
    };

  # They read the dependent's `Cargo.toml` from `CARGO_MANIFEST_DIR`
  # (proc-macro-crate also its workspace's, found with `cargo
  # locate-project --workspace` when `CARGO` is set); checked in each
  # crate's source. bevy_macro_utils panics without it; the others return
  # an error that their callers may pass over.
  proc-macro-crate = {
    predictSources.keep = [
      "Cargo.toml"
      (
        { root, workspaceDir, ... }:
        lib.fileset.maybeMissing (
          root + "/${if workspaceDir == "" then "" else workspaceDir + "/"}Cargo.toml"
        )
      )
    ];
  };
  find-crate = {
    predictSources.keep = [ "Cargo.toml" ];
  };
  bevy_macro_utils = {
    predictSources.keep = [ "Cargo.toml" ];
  };

  # Macros that read the files their arguments name, relative to the
  # caller's `CARGO_MANIFEST_DIR` unless said otherwise (checked in each
  # crate's source, latest release, 2026-12). Only direct dependents: the
  # macros expand in the crate that calls them. `pathArguments`, not
  # `keep`: only the units whose sources use the macro keep the files.
  #
  # pest_derive 2.9: `#[grammar = "…"]` is relative to the package
  # directory, else to its `src/`; `grammar_inline` reads nothing.
  pest_derive = pathArguments {
    grammar.relativeTo = [
      "."
      "src"
    ];
  };
  # wit-bindgen 0.64 `generate!` and wasmtime 52 `component::bindgen!`:
  # `path` (a `.wit` file, or a package directory with its `deps/`), and
  # without one the `wit` directory, which both also read beside
  # `inline` when it exists.
  wit-bindgen = pathArguments { generate.paths = [ "wit" ]; };
  wasmtime = pathArguments { bindgen.paths = [ "wit" ]; };
  # rstest 0.29 `#[files("glob")]` and its `#[base_dir = "…"]`, and
  # testing_macros 3 `#[fixture("glob")]`: globs under the package
  # directory, whose files the generated tests also read when they run,
  # from the compile's view.
  rstest = pathArguments {
    files.relativeTo = [ "." ];
    base_dir.relativeTo = [ "." ];
  };
  testing_macros = pathArguments { fixture.relativeTo = [ "." ]; };
  # deno_core 0.414: `extension!`'s and `include_js_files!`'s files (and
  # `dir`) under the package directory, whose path the crate keeps for a
  # snapshot that reads them later, and `ascii_str_include!`, an
  # `include_str!`.
  deno_core = pathArguments {
    extension.relativeTo = [ "." ];
    include_js_files.relativeTo = [ "." ];
    include_lazy_loaded_js_files.relativeTo = [ "." ];
    ascii_str_include.relativeTo = [ "file" ];
  };
  # wiggle 52 `from_witx!`: its `witx` files, and the files those `use`,
  # relative to each (witx 0.9), which no argument names: every `.witx`
  # file of the package, for the compiles that can expand the macro.
  wiggle =
    { direct, ... }:
    {
      config = lib.mkIf direct {
        predictSources.keep = [
          (
            {
              cargoTarget,
              root,
              packageDir,
              ...
            }:
            if cargoTarget.kind == "custom-build" then
              lib.fileset.unions [ ]
            else
              lib.fileset.fileFilter (f: f.hasExt "witx") (root + "/${packageDir}")
          )
        ];
      };
    };

  # CMake's configure log in `CMakeFiles` names randomly named
  # try-compile directories, so a run that configures a CMake project is
  # not reproducible with it. The cmake crate builds in `$OUT_DIR/build`
  # and reads back only `CMakeCache.txt` and `Makefile` there, within the
  # run (assumption E3 in docs/src/reference/assumptions.md), and
  # dependents link the libraries outside `CMakeFiles`. Nested projects'
  # own `CMakeFiles` (no `CMakeCache.txt` beside them) hold no configure
  # log and stay. Only for direct dependents: a crate that reaches cmake
  # through another runs no CMake of its own.
  cmake =
    { direct, ... }:
    {
      config = lib.mkIf direct {
        buildScript.outDirRemove = [
          {
            beside = "CMakeCache.txt";
            path = "CMakeFiles";
          }
        ];
      };
    };

  autocfg = directivePrinter;
  bindgen = directivePrinter;
  cxx-build = directivePrinter;
  glib-build-tools = directivePrinter;
  lalrpop = directivePrinter;
  slint-build = directivePrinter;
  tauri-build = directivePrinter;
  vergen = directivePrinter;
  vergen-lib = directivePrinter;
}
