# Port a large workspace

A workspace of hundreds of crates fails in many places on its first
build: build scripts that need tools or libraries, files that a unit's
source view lacks, tests that expect Cargo's target directory. breakbulk
names most of these with a hint that gives the setting to add. This page
is the order to work in, and where each kind of failure is explained.

## Before the first build

1. **The toolchain.** Set
   [`workspaces.<ws>.toolchain`](../reference/options/workspaces.md#workspacesnametoolchain)
   to the release the project builds with, for example from its
   `rust-toolchain.toml` with rust-overlay. Without it, breakbulk uses
   nixpkgs' `rustc`. When rust-overlay does not have that release yet,
   see [The toolchain](targets.md#the-toolchain).
2. **What each product is built with.** breakbulk plans the whole
   workspace in one Cargo command, so a dependency gets the features
   that any member asks for. To build each package as
   `cargo build -p <pkg>` does, set
   [`featureUnification = "package"`](port-from-crane.md#features-per-package).
   To ship only some packages, list them in
   [`products`](ci.md#leave-out-products-you-do-not-ship).
3. **A root package.** When the root `Cargo.toml` is also a package, its
   view is the whole repository without the other members, so an edit
   to `flake.nix` or a README rebuilds it and everything that depends on
   it. Narrow it with
   [`sources.only`](filter-source.md#keep-only-what-the-root-package-builds-from)
   before you start editing the Nix files.
4. **Git submodules.** A flake's `self` holds no submodule contents
   unless it asks for them; see [Submodules](#submodules) below.

## The first build

Build with `--keep-going` and `-L`:

```sh
nix build --keep-going -L .#checks.x86_64-linux.all
```

Without `--keep-going`, Nix stops at the first failure, and in a large
workspace each fix then costs a build. With it, one build reports every
failure ([Read a failed `--keep-going` build](ci.md#read-a-failed---keep-going-build)).

The first evaluation plans each workspace and fetches every locked
crate, which takes minutes on a large workspace
([Costs](../explanation/trade-offs.md#costs)).

## Fix the failures

Work through the failures by the hint each one ends with.

- **A build script needs a tool, a library or a variable.** The hint
  names the package and the setting:
  `nativeInputs` for a tool, `inputs` for a library, `env` for a
  variable, or a local copy of what the script wanted to download.
  Common `-sys` crates are covered already by
  [`sysDefaults.packages`](../reference/options/repository.md#sysdefaultspackages).
  See [Build-script failure hints](../reference/build-script-hints.md)
  and [Add a native library](native-library.md).
- **A file is not in a unit's source view.** Each package builds from
  its own directory only. The hint names the setting for the file:
  [`extraSources`](../reference/options/packages.md#packagesnameextrasources)
  for a file outside the package that its code or build script reads,
  [`test.sourceScope`](../reference/options/packages.md#packagesnametestsourcescope)
  for one that only its tests compile against, and
  [`test.runSources`](../reference/options/packages.md#packagesnametestrunsources)
  for one that tests read only when they run, which is the cheapest
  ([Rebuild less when unrelated files change](filter-source.md)).
- **A file a macro reads is missing.** Source prediction gives each
  compile only the files it can see the compile read. A proc macro that
  reads a template or a schema needs the file in
  [`predictSources.keep`](../reference/options/packages.md#packagesnamepredictsourceskeep);
  the hint names it. When a unit fails without naming a file, build its
  variant's
  [`explainPredictions`](../reference/outputs.md#explainpredictions)
  report to see what each unit's view holds, and why some fall back to
  the whole package.
- **A build script needs Cargo.** See [A build script runs
  Cargo](nested-cargo.md).
- **A test expects Cargo's target directory**, for example next to its
  own binary. Run it through the
  [`cargoTargetLayout`](../reference/presets.md#test-wrappers) wrapper.
- **A test needs a database or another service.** Start it in the run:
  [Start a service for test runs](test-services.md).
- **A test needs the network.** The sandbox has none. Skip it with
  [`test.args`](../reference/options/packages.md#packagesnametestargs)
  (`[ "--skip" "<test name>" ]`).

## Checks that fail while everything builds

Three checks find problems that fail no unit. Read what each
names, and fix it or allow it:

- **`buildScriptPaths`** (each plan): a build script declared a
  `rerun-if-changed` path that its view lacks, and ran without it. Some
  scripts then quietly do something else
  ([Missing build-script paths](../explanation/configuration.md#missing-build-script-paths)).
- **`noSourceReferences`** (each product): the product's runtime
  closure holds source store paths, usually through
  `env!("CARGO_MANIFEST_DIR")`. The failure prints the
  [`removeSourceReferences`](../reference/stage-helpers.md#removesourcereferences)
  stage to add.
- **`buildScriptFiles`** (each product): a build script placed files
  next to the binaries that the product does not include.

[`checks`](../reference/outputs.md#checks) lists every check.

## Submodules

A flake's `self` does not include the contents of its git submodules.
With Nix 2.27 or later, the flake can ask for them:

```nix
{
  inputs.self.submodules = true;
  # …
}
```

Nix then fetches every submodule, also those the build does not need.
When some are large or cannot be fetched, pin the ones the build needs
as inputs of their own and put them in place in the root that breakbulk
reads. `root` can be a
derivation's output:

```nix
{
  inputs.testdata = {
    url = "github:example/testdata/<rev>";
    flake = false;
  };

  outputs = { self, nixpkgs, breakbulk, testdata, ... }:
    let
      pkgs = nixpkgs.legacyPackages.x86_64-linux;
      root = pkgs.runCommand "source" { } ''
        cp -r ${self} $out
        chmod -R u+w $out
        rm -rf $out/tests/testdata
        cp -r ${testdata} $out/tests/testdata
      '';
      repo = breakbulk.lib.mkRepository { inherit pkgs root; };
    in
    { /* … */ };
}
```

Evaluation then builds the root first
([`mkRepository`](../reference/outputs.md#mkrepository)), and copies
the repository on every edit.

## Then

- [Run the checks in CI](ci.md), with enough
  [disk space](ci.md#disk-space): a large workspace's units take
  gigabytes.
- [Rebuild less when unrelated files change](filter-source.md), once
  everything builds.
