# Outputs and entry points

## `mkRepository`

```nix
repo = breakbulk.lib.mkRepository {
  inherit pkgs;
  root = self;                  # the repository: a flake's self, or ./. outside flakes
  modules = [ ./nix/rust.nix ]; # optional
};
```

- `pkgs`: the package set to build with.
- `root`: the repository root: a path (`./.`), a flake's `self`, or a
  store path, such as a `lib.fileset.toSource` result or a derivation
  whose output is the source tree (a `runCommand` that patches the
  repository). A flake's `self` or a store path is turned into a path,
  because `lib.fileset` takes only paths; breakbulk reads the tree where
  it is, without copying it again. A derivation is built when the
  evaluation first reads the root. That is an import from derivation in
  both modes ([`nixFeatures`](#nixfeatures)): without
  `allow-import-from-derivation`, evaluation fails with an error that
  names `root`. A store path that does not exist is an error from
  `mkRepository`. A flake's `self` holds its git submodules only with
  `inputs.self.submodules = true`
  ([Submodules](../how-to/port-large-workspace.md#submodules)).
- `modules`: breakbulk configuration, as NixOS-style modules (see
  [Module options](options.md)). Without any, a root that has a
  `Cargo.toml` is one workspace, `default`, at `"."`; declaring any
  [`workspaces`](options/workspaces.md#workspaces) turns that default off.
- `specialArgs`: extra module arguments, for the modules, package
  settings and target specs.

Modules receive these arguments:

- `pkgs`;
- `root`, the repository root as a path, for reading project files;
- `repo`, the result itself, to use another workspace's product as an
  input (laziness makes the cycle harmless);
- `breakbulk`, the library: presets, stage helpers, `xwinSdk`. Its
  `lib` attribute is the library again, so `breakbulk.lib.presets.linux`
  works both here and in `flake.nix`, where `breakbulk` is the flake
  input. The documentation writes it that way everywhere.

Package settings (`packages.<name>`, `memberDefaults`,
`sysDefaults.*`) receive these and `package`, the package's lockfile
entry. Target specs (`targets.<triple>`, `workspaces.<ws>.targets.<triple>`
and their presets) receive `pkgs`, `breakbulk`, `name` (the triple),
`toolchain` (the target's, [`targets.<triple>.toolchain`](options/targets.md#targetsnametoolchain),
with its facts) and `workspace` (the workspace's; see
[Write a preset](../how-to/write-a-preset.md)).

`specialArgs` add to these. A `specialArgs` entry with the name of one
of breakbulk's own arguments (these, and `breakbulkPresets`,
`projectBuildTarget` and `targetsDefaultTarget`, which its modules
read) is an evaluation error that names the entry and the argument:
it would replace breakbulk's value wherever that argument is read.

## The flake-parts module

```nix
imports = [ inputs.breakbulk.lib.flakeModule ];
perSystem = { ... }: {
  breakbulk.modules = [ ./nix/rust.nix ];
};
```

`root` defaults to the flake's `self`. Per system it sets
`breakbulk.repo` (the `mkRepository` result) and the flake's `checks`,
`packages`, `apps` and `devShells` from
[`repo.flake`](#the-result). Each of these has a switch under
`breakbulk.expose`, `true` by default. A flake without flake-parts
uses `repo.flake` the same way:

```nix
checks.${system} = repo.flake.checks;
packages.${system} = repo.flake.packages;
apps.${system} = repo.flake.apps;
devShells.${system} = repo.flake.devShells;
```

## The result

`<ws>` is a workspace name, `<triple>` a target, `<v>` a variant,
`<pkg>` a package.

```nix
repo = {
  workspaces.<ws> = {
    # The default target's (defaultTarget) default variant's:
    packages.<pkg>;          # a product: the build after the default stages
    docs;                    # `cargo doc`'s folder, or null
    tools.<pkg>;             # the tools variant's products (breakbulk.lib.variants.tools)
    devShell;                # a shell matching the planner's Cargo invocation
    toolchain = { rustc; cargo; clippy; rustfmt; planning; };   # resolved
    vendor = { dir; configFile; cargoHome; };  # Cargo.lock's dependencies, for Cargo offline

    target.<triple> = {
      variants.<v> = {
        packages.<pkg>;              # products for this target
        tests.<pkg>.<binary>;        # test binaries, e.g. for VM tests
        examples.<pkg>.<name>;       # examples as programs: bin/<name>
        testRuns.<pkg>.<binary>;     # derivations that run them; .enabled
        testApps.<pkg>.<binary>;     # the same, for nix run outside the sandbox
        doctests.<pkg>;              # each library's doctests; .enabled
        benches.<pkg>.<binary>;      # bench binaries, in a bench variant
        benchRuns.<pkg>.<binary>;    # each bench binary run once in test mode; .enabled
        docs;                        # `cargo doc`'s folder
        explainPredictions;          # a text file: each predicted unit's view, or why it falls back
        buildScriptPaths.<plan>;     # each plan's check (build, test)
        plans = { build; test; doc; };   # plan.json, for debugging and explainSharing
        check;                       # check variants only
      };
      packages.<pkg>;        # the default variant's products
      runner;                # the target runner (a list: program and arguments), or null
      testSystem;            # the system test runs build on, or null
      spec;                  # the resolved target spec
      traits;                # the target's traits
      toolchain;             # what its plans build with: { rustc; cargo; clippy; }
      canRunTests;           # targets.<triple>.canRunTests: when false, its runs are not in checks, its apps not in apps
    };

    internal;                # what the outputs are made of; not an interface
  };

  checks."<ws>/<triple>/<pkg>/<name>";   # everything to check, for checks.<system>
  checks.all; checks."<prefix>";         # groups: every check, everything under a prefix
  apps."<ws>/<triple>/<pkg>/test/<binary>";  # every test app, for apps.<system>
  flake = { checks; packages; apps; devShells; };   # the flake outputs
  sources.<crate>;                       # fetched crate sources
  explainSharing;                        # why two plans' units differ
  nixFeatures;                           # the Nix features this evaluation may use
  config; options; optionsDoc;           # the evaluated modules
};
```

`<binary>` is a test or bench binary's key, the one name it has in
`tests`, `testRuns`, `testApps`, `benches`, `benchRuns`, `checks` and
`apps` (and in
[`test.binaries`](options/packages.md#packagesnametestbinaries)): an
integration test or bench target by its name (`cli`), the library's
unit tests as `lib/<crate name>`, a bin's as `bin/<name>`, an example or
a bench built as a test as `example/<name>`, `bench/<name>`. Keys never
collide, and a name never changes when another target is added. In Nix,
quote a key with a `/`: `testRuns.app."lib/app"`.

`examples.<pkg>.<name>` is an example of the package as a program,
for a VM test or a package that ships it:
`$out/bin/<name><exe suffix>`, with `meta.mainProgram`, so
`lib.getExe` and `nix run` find it. `cargo test` builds every example
to check that it compiles, so these are the test plan's (its profile,
[`testProfile`](options/workspaces.md#workspacesnamevariantsnametestprofile)),
and a variant with `tests = false` has none. An example with
`test = true` is built as a test harness instead, and an example with a
library crate type (`crate-type = ["rlib"]`) is no program: neither is
in `examples`. Each example is also under `tests` as
`example/<name>`, with the same files and no `meta.mainProgram`.

`repo.flake` is the repository in a flake's output shape:

- `checks`: `repo.checks`, groups included;
- `packages`: each workspace's `packages`, by package name, or
  `<ws>-<pkg>` when two workspaces have a package of that name, and, for
  each workspace's default target and variant, its `docs` as `<ws>-docs`
  and its [`explainPredictions`](#explainpredictions) as
  `<ws>-explain-predictions`;
- `apps`: `repo.apps`;
- `devShells`: each workspace's dev shell by name, and `default` when
  there is one workspace.

### Products

A product such as `packages.<pkg>` is the package's built binaries and
libraries, passed through the target's post-link stages and installed
(`bin/`, `lib/`). Its derivation is named `<pkg>-<version>`, with the
version from the package's `Cargo.toml`. It also has:

- `.stages.<name>`: every intermediate stage, e.g. `.stages.linked`;
- `.debug`: split debug information, where the target splits it;
- `.checks.<name>`: the product's checks;
- `.meta.mainProgram`: the bin `lib.getExe` and `nix run` start: the
  package's one bin, or the one Cargo's `default-run` names. A package
  with several bins and no `default-run`, or a product without the
  `install` stage, has none. Set it, and the rest of `meta`, with
  [`packages.<name>.meta`](options/packages.md#packagesnamemeta), which
  builds nothing again.

### Documentation

`docs` is the folder `cargo doc` writes, for the variant's packages on
the target: a directory per documented crate (`<crate>/index.html`),
`crates.js`, `search.index/`, `src/`, `static.files/`, `trait.impl/`.
[`docs.noDeps`](options/workspaces.md#workspacesnamevariantsnamedocsnodeps) (`true`
by default) documents the planned packages only (`cargo doc --no-deps`);
`false` documents their dependencies too. Proc macros are in the same
folder. The doc plan (`target.<triple>.variants.<v>.plans.doc`) is traced only when
`docs` is used. A variant's docs are in `checks` only with
[`checks.docs`](options/workspaces.md#workspacesnamevariantsnamechecksdocs)
(`false` by default), as `<ws>/<triple>/docs` for the default variant.
See
[Documentation](../explanation/products.md#documentation).

### `checks`

All checks and test runs, flattened for a flake's `checks.<system>`:

| What | Default variant | Other variants |
|---|---|---|
| product | `<ws>/<triple>/<pkg>/build` | `<ws>/<triple>/variant-<v>/<pkg>/build` |
| product check | `…/<pkg>/<check>` | `…/variant-<v>/<pkg>/<check>` |
| test run | `…/<pkg>/test/<binary>` | `…/variant-<v>/<pkg>/test/<binary>` |
| doctest | `…/<pkg>/doctest` | `…/variant-<v>/<pkg>/doctest` |
| bench run | `…/<pkg>/bench/<binary>` | `…/variant-<v>/<pkg>/bench/<binary>` |
| plan check | `…/buildScriptPaths/<plan>` | `…/variant-<v>/buildScriptPaths/<plan>` |
| check variant | | `<ws>/<triple>/variant-<v>/check` |
| docs | `<ws>/<triple>/docs` | `<ws>/<triple>/variant-<v>/docs` |
| the planning toolchain, when it is not the workspace's ([`planning.pkgs`](options/repository.md#planningpkgs)) | `<ws>/planning-toolchain` | |
| the same for a target's own toolchain ([`targets.<triple>.toolchain`](options/targets.md#targetsnametoolchain)) | `<ws>/<triple>/planning-toolchain` | |
| your own | `<name>` of [`checks`](options/repository.md#checks) | |

A product check is named by its key in the product's check set
([`targets.<triple>.checks`](options/targets.md#targetsnamechecks),
[`packages.<name>.checks`](options/packages.md#packagesnamechecks)).
Every product has two
([Stage helpers](stage-helpers.md#checks)):

| Check | Fails when |
|---|---|
| `noSourceReferences` | the product's runtime closure holds a source view, a crate's source or the Rust toolchain (left out when the variant's `sourcePaths` is `"keep"`); [Source paths](../explanation/products.md#source-paths-and-debug-information) |
| `buildScriptFiles` | a build script placed files next to the binaries (in Cargo's `target/<profile>`) that the product does not include; passes when no build script placed any |

The `linuxPortable` preset adds `portableLibraries` (a binary needs a
shared library besides glibc's, GCC's runtime and `systemLibraries`)
and `portableNoStorePaths` (a file names a Nix store path). `null`
removes a check.

Each variant's
[`checks`](options/workspaces.md#workspacesnamevariantsnamechecksproducts)
record says which of its outputs are in: `products` (products and
product checks), `tests` (test runs and doctests), `benches` (bench runs,
of a variant with `benches`), `check`, `buildScriptPaths` and `docs`.
All but `docs` are
on by default for hand-written variants; the feature-matrix helpers'
variants have `products`, `tests` and `benches` off. Like any variant
setting, the record can be set for every variant in
`workspaces.<ws>.variantDefaults` and for one target in its
`variantDefaults` (`checks.buildScriptPaths = false` there turns the
plan checks off). A product whose roots Cargo all skipped is in, and
holds only the no-binaries marker (`breakbulk-no-binaries`, with the
reasons; whether Cargo built a root is known at build time only). A run
turned off with its `enable` is left out
([run settings](../explanation/configuration.md#run-settings):
[`test.binaries.<key>.enable`](options/packages.md#packagesnametestbinariesnameenable),
[`test.doctest.enable`](options/packages.md#packagesnametestdoctestenable),
[`bench.enable`](options/packages.md#packagesnamebenchenable)).
A plan check is
[`buildScriptPaths`](../explanation/configuration.md#missing-build-script-paths)
of a plan the variant traces (the build plan, `<plan>` is `build`,
unless it has `products = false`; the test plan, `test`, unless it has
`tests = false`) whose outputs are in: the build plan's with
`checks.products`, the test plan's with `checks.tests`, on any target;
a check variant's with `checks.check`, for the plans its
`check` builds.

Groups are checks too, each an aggregate (a `linkFarm` of the checks it
holds) that builds them as one installable
([Run the checks in CI](../how-to/ci.md)):

- every proper prefix of a check name: `<ws>`, `<ws>/<triple>`,
  `<ws>/<triple>/<pkg>`, `<ws>/<triple>/<pkg>/test`,
  `<ws>/<triple>/variant-<v>`, and so on, except a prefix that is itself
  a check (an integration test `lib` next to `lib/<crate>`), which stays
  that check;
- `all`, every check (so a workspace may not be named `all`);
- each of [`checkGroups`](options/repository.md#checkgroups).

They add about one name per distinct prefix to `nix flake check`'s list,
and build nothing the checks themselves do not. A group has
`breakbulkCheckGroup = true`, which tells it from a leaf check.

### Check outputs and logs

What building a check gives, and where its log is. `nix log
.#checks.<system>."<name>"` prints a check's build log, from your store
or a binary cache that keeps logs.

| Check | Its output | `nix log` of it |
|---|---|---|
| test run, bench run | an empty directory, unless a [`test.postRun`](options/packages.md#packagesnametestpostrun) snippet fills it | the test binary's output |
| doctest | a link to the doctest's output: `log` holds rustdoc's output, next to what a `test.postRun` snippet adds | the same output, which the check prints |
| a skipped run or doctest (required features, a target that cannot run doctests) | a file (a run) or `log` (a doctest) saying why | why it was skipped |
| group | a link per check it holds, named as the check | nothing: name the check instead |

A test run's output is not in its `$out`, so that `nix build --rebuild`
of a passing run passes. A doctest's is, because its check is a link to
the derivation that runs rustdoc, not that derivation
([Test output](../explanation/products.md#tests)). With a
group's `result`, `cat result/<name>/log` reads a doctest's output, and
`nix log .#checks.<system>."<name>"` any check's. A check that fails
names the derivation that failed, and `nix log` of that derivation
prints its log.

### Test apps and `apps`

A test app (`testApps.<pkg>.<binary>`) is a derivation whose
`meta.mainProgram` runs the test binary with its test run's working
directory, environment and target runner, on your machine, so `nix run` takes
it at its attribute path. `<binary>` is the test binary's key.

A binary that uses `CARGO_TARGET_TMPDIR` runs in a private working
directory, which the app removes when the binary exits. That app waits
for the binary and passes INT and TERM on to it; any other app replaces
its own process with the binary.

`repo.apps` has every test app of every build variant, in
the shape of a flake's `apps` output (`{ type = "app"; program; meta; }`),
for `apps.<system> = repo.apps;`. Each is named as its test run's check
in the table above (`…/<pkg>/test/<binary>`,
`…/variant-<v>/<pkg>/test/<binary>`), also when the variant has
`checks.tests = false` or the run is disabled. A target with
`canRunTests = false` has none.

```
nix run .#default/x86_64-unknown-linux-gnu/app/test/e2e -- --nocapture
```

### `vendor`

`workspaces.<ws>.vendor` holds every dependency in the workspace's
`Cargo.lock` that is not a path dependency, and every `[patch]` crate
nothing uses (`[[patch.unused]]`, which Cargo loads all the same),
unpacked, one directory per source. It is the directory the planner uses. Use it for
anything that runs Cargo in a derivation, offline, against the locked
dependencies: a build script or a test that runs Cargo
([A build script runs Cargo](../how-to/nested-cargo.md)), or your own
derivation.

- `dir`: the vendor directory.
- `configFile`: Cargo configuration that replaces each source of the
  lockfile (crates.io, other registries, git repositories) with its
  directory in `dir`. Pass it as `cargo --config <file>`.
- `cargoHome`: a directory to use as `CARGO_HOME`. Its `config.toml` is
  `configFile` with `net.offline = true`. The sandbox's `HOME` does not
  exist, so a Cargo in a derivation needs a `CARGO_HOME` anyway.

It depends only on `Cargo.lock` and the fetch settings
([`registries`](options/repository.md#registries),
[`git`](options/repository.md#git), [`crateSources`](options/repository.md#cratesources)), not
on any plan or package setting. So a package setting can name the
vendor directory of its own workspace without an infinite recursion, in
both delivery modes.

### `tools`

`repo.workspaces.<ws>.tools.<pkg>` is a product of the workspace's tools
variant
([`toolsVariant`](options/workspaces.md#workspacesnametoolsvariant)) on
the build machine's triple: a binary or library for another package's
settings to use. It is an error without a tools variant
([Use a workspace binary in another package's build](../how-to/workspace-tools.md)).

### `internal`

`repo.workspaces.<ws>.internal` is what the outputs are made of, for
debugging and for breakbulk's own tests. Its shape can change in any
release. `internal.instances.<triple>.<v>` is one workspace, target and
variant's instance (`lib/workspace.nix`); among its attributes, some
exist or work in one delivery mode only:

| Attribute | IFD mode | Dynamic-derivation mode |
| --- | --- | --- |
| `units.<kind>.<unit id>` | the unit derivations | an error: units are not known at evaluation time |
| `unitsJson.<kind>` | the instantiate derivation (`units.json`) | null |
| `ifdUnits.<kind>` | `units` | the units through IFD mode (imports `units.json`), as `explainSharing` reads them |
| `outer.<kind>` | absent (`{ }`) | the plan's outer derivation |
| `allUnits.<kind>` | a derivation that builds every unit of the plan | the same, an output of the outer derivation |
| `rootUnits`, `doctestDrvs`, `docsDrv` | each root's unit output, the doctest derivations, the docs derivation | empty or null |
| `sources.predicted` | the predicted views, by key | empty: the outer derivation makes them |

`plans`, `roots`, `tests`, `docs`, `buildScriptRuns`, `sources` (but
`predicted`) and the test runs are the same in both modes.

### `explainSharing`

`repo.explainSharing { a; b; package; }` takes two plans (from `plans`)
and optionally a package name, and lists the inputs that make its units
(or every package's) differ between them. Units are paired by package,
crate name, crate types, platform and test mode; where several units of
a plan share these (a check plan checks a proc macro that is a member,
and builds it for its dependents), identical units are paired first,
then units with the same outputs. With `b` a check variant's build plan,
`a` a doc plan shows which of the docs' units the check variant shares.

It reads unit derivations through IFD mode in both modes: it imports
each plan's `units.json`, which builds the plans and
`breakbulk-instantiate` at evaluation time, even where `mode` is
`"dynamic"`. The derivations are the ones the outer derivation writes,
except the units downstream of a product named in a package's settings
(resolved at build time in dynamic-derivation mode), which it describes
as IFD mode builds them.

### `explainPredictions`

`target.<triple>.variants.<v>.explainPredictions` is a derivation whose
output is a text file. It lists each unit of the variant that
[`predictSources`](options/packages.md#packagesnamepredictsourcesenable)
narrows, by its source key (`src:<dir>#<kind>/<name>` for the build
plan's units, `test-src:…` for the test plan's), with one of:

- `predicted, <n> paths`, and the paths its view holds, relative to the
  repository root. A path from
  [`predictSources.keep`](options/packages.md#packagesnamepredictsourceskeep)
  or a curated keep is marked `(kept)`. A path that is a symbolic link
  whose target the view lacks says so, with the target.
- `whole view`, and each reason prediction cannot be trusted, with the
  file it is in. The unit then reads the view it would have narrowed, so
  an edit anywhere in that view rebuilds it.

The flake's `packages` (`repo.flake.packages`, which the flake-parts
module exposes) have the default target and variant's report as
`<ws>-explain-predictions`. For another target or variant, add it to
your flake's outputs:

```nix
packages.${system}.explain-predictions-release =
  repo.workspaces.default.target.x86_64-unknown-linux-gnu.variants.release.explainPredictions;
```

```console
$ nix build .#default-explain-predictions
$ cat result
src:crates/web#lib/web: predicted, 3 paths
  crates/web/src/lib.rs
  crates/web/src/routes.rs
  crates/web/templates (kept)
src:crates/web#run/custom-build/build-script-build: whole view
  crates/web/build.rs: the build script prints no `rerun-if-changed` or `rerun-if-env-changed`, so Cargo treats the whole package as its input
```

It is the same in both modes, and builds nothing but the predictor: it
reads the units' source views, not their builds.

### `nixFeatures`

`repo.nixFeatures` says what Nix must allow for this evaluation, under
Nix's own names: each feature is `true` when some part of the
repository's outputs may use it, including parts that are evaluated only
when asked for. It is read-only. What breakbulk chose is in
`repo.config`: `repo.config.mode` and `repo.config.ca` (and
`repo.options.mode.highestPrio` says whether `mode` is at its default).
On a Nix without dynamic derivations, with both at their defaults, it is:

```nix
{ caDerivations = false; dynamicDerivations = false; importFromDerivation = true; }
```

- `caDerivations`: the `ca-derivations` experimental feature. On when
  [`ca`](options/repository.md#ca) is on, and always in dynamic mode,
  whose outer derivations are content-addressed whatever `ca` says.
- `dynamicDerivations`: the `dynamic-derivations` experimental feature,
  in dynamic mode ([`mode`](options/repository.md#mode)).
- `importFromDerivation`: `allow-import-from-derivation`. Always in IFD
  mode. In dynamic mode, only when `root` is a derivation's output, a
  workspace's toolchain (or a target's) may be asked
  for its version or LLVM (a `rustc` or `cargo` whose `version` is not a
  Rust release, or a Rust release newer than breakbulk's LLVM table), or a
  workspace's `defaultTarget` default may read the project's
  `build.target` (several targets, none native, and a Cargo config file).
  A dev shell reads its Cargo env when it starts, so evaluating it
  imports nothing.

breakbulk uses each feature in one place (`lib/nix-features.nix`), which
fails with an error naming what needed it when the record says the
feature is off. So with `experimental-features` set to exactly the
listed features, and `allow-import-from-derivation` matching, the
repository's outputs evaluate and build. Two things are outside the
record: `explainSharing`, which always imports from derivations, and a
preset given a `rustc` other than its workspace's, whose toolchain may
be probed.
