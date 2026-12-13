# Run the checks in CI

Build one aggregate check instead of listing checks by name:

```sh
nix build .#checks.x86_64-linux.all
```

`all` holds every check in `repo.checks`. A smaller group works the same
way:

| Installable | What it builds |
| --- | --- |
| `checks.<system>.all` | every check |
| `checks.<system>.<ws>` | every check of one workspace |
| `checks.<system>."<ws>/<triple>"` | one target's checks |
| `checks.<system>."<ws>/<triple>/<pkg>"` | one package's checks |
| `checks.<system>."<ws>/<triple>/variant-<v>"` | one variant's checks |
| `checks.<system>.<name>` | a group you define in [`checkGroups`](../reference/options/repository.md#checkgroups) |

## Evaluate without building

`nix flake check --no-build` does not work with breakbulk in
import-from-derivation mode. Evaluation reads the plans, which are
built, so it fails with `path '…-units.json.drv' is not valid`. To see
what a build would do, use:

```sh
nix build --dry-run .#checks.x86_64-linux.all
```

This builds the plans, which evaluation needs, and lists the units and
checks it would build.

## Disk space

Every unit is its own store path, and an edit leaves the old outputs
until the next garbage collection. A large workspace uses a lot of
space: one product of a 1,100-crate workspace was 3,449 store paths and
8.9 GB, and a build script that runs a nested `cargo` writes its whole
target directory (several GB) on each run. Trials that rebuilt a large
check set many times filled a 296 GB disk in a few hours.

On a CI machine, let Nix collect garbage while it builds. In
`nix.conf`:

```ini
min-free = 50G   # when less than this is free, collect garbage…
max-free = 100G  # …until this much is free
```

Keep a GC root for the last build you want to keep (for example
`nix build --out-link result-main .#checks.x86_64-linux.all`), so that
the next build after a collection only rebuilds what changed.

## Leave out products you do not ship

By default every package's product is a check, including helper and
bench crates that nothing ships. A product whose build script needs the
network fails in the sandbox, often late in a long build. List the
packages whose products you want instead
([`products`](../reference/options/workspaces.md#workspacesnamevariantsnameproducts)),
for every variant through the workspace's or a target's
`variantDefaults`:

```nix
workspaces.main.targets.x86_64-unknown-linux-gnu.variantDefaults.products = [ "app" "cli" ];
```

Only those packages get `packages.<pkg>` and product checks on that
target. Test binaries, test runs and doctests are unchanged, so a helper
crate with tests is still built for them. `products = false` leaves out
every product.

## Your own checks

A check of your own, such as a license audit, becomes a leaf of
`repo.checks` with
[`checks`](../reference/options/repository.md#checks), in the same
groups as breakbulk's:

```nix
checks."lint/deny" = pkgs.runCommand "deny" { } "…; touch $out";
```

`nix build .#checks.x86_64-linux.lint` then builds every check under
`lint/`, and `all` holds it too.

## Why one installable

With the evaluation cache off (`--no-eval-cache`, or a CI runner without
one), Nix evaluates the flake once per installable on the command line.
A project with one check per test binary can have hundreds, so building
them by name spends most of its time evaluating the same flake again.
One group is one evaluation.

## Your own groups

`checkGroups` names a list of glob patterns over check names (`*` within
one `/`-separated segment, `**` across any number) and derivations:

```nix
{
  checkGroups = {
    clippy = [ "*/*/variant-clippy/**" ];
    fmt = [ "*/fmt" ];
    notFmt = [ "**" "!*/fmt" ];
  };
}
```

`nix build .#checks.x86_64-linux.clippy` then builds every clippy
variant's check. A pattern that starts with `!` takes what it matches out
of the group, wherever it stands in the list: `notFmt` is every check but
formatting, for code that is not rustfmt-clean yet. A pattern that
matches no check is an evaluation error, since it is most likely a typo.

## Keep test output as an artifact

A test run's output goes to the build log (`nix log
.#checks.x86_64-linux."<name>"`; see
[Check outputs and logs](../reference/outputs.md#check-outputs-and-logs)),
and the run's `$out` is empty. If your binary cache does not store
build logs, or your CI keeps
logs as artifacts, copy the raw output into `$out` with a
[`test.postRun`](../reference/options/packages.md#packagesnametestpostrun)
snippet:

```nix
workspaces.main.memberDefaults.test.postRun = ''cp "$log" "$out/log"'';
```

Every test run then has its output in `log`. A doctest check has its
`log` already, with no snippet. The output holds timings and, with
several test threads, lines in a varying order, so such a run is not
reproducible: `nix build --rebuild` of it fails.

## Lint and test each package as it ships

One Cargo command over the whole workspace turns on, for every member, the
features any member asks of a shared dependency, and in `cargo test` the
features any member's dev-dependencies ask too. A product, its lints and
its tests can then each see features the package alone does not have,
and a test can pass only because another member's dev-dependency turned
a feature on. To build, lint and test each package as `cargo build -p
<pkg>` builds it, set
[`featureUnification`](../reference/options/workspaces.md#workspacesnamevariantsnamefeatureunification)
for every variant:

```nix
workspaces.main.variantDefaults.featureUnification = "package";
```

The clippy and coverage presets take it from `variantDefaults` too. Each
plan traces one Cargo command per package, and units that come out the
same are still one derivation.

## A clippy check fails where `cargo clippy` passes

A clippy variant lints a workspace member twice when the member is also
a build-dependency: once for the target, and once for the build
machine. The host copy does not get the project's rustflags, so it is
linted without a `--cfg` the project sets
([Cargo with `--target`](../explanation/trade-offs.md#cargo-with---target)).
Code that only the cfg uses then gives warnings, which `-D warnings`
turns into errors. The failed unit is the member's library on the host
side, whose name ends in `-lib-host`
([Derivation names](../reference/derivation-names.md)).

Give that member's host units their own clippy arguments, in the clippy
variant only:

```nix
workspaces.main.imports = [
  (breakbulk.lib.variants.clippy { args = [ "-D" "warnings" ]; })
];
# `runtime` is a dependency and a build-dependency of `app`.
packages.runtime.variant.clippy.forHost.env.CLIPPY_ARGS =
  lib.concatMapStrings (a: a + "__CLIPPY_HACKERY__") [
    "-D" "warnings"
    "-A" "unused_variables"
  ];
```

`CLIPPY_ARGS` is how clippy-driver gets its arguments, each followed by
`__CLIPPY_HACKERY__`. The value replaces the preset's `args` for the
host copy only. The target copy is still linted with `args`, and no
other variant's units rebuild.

## Read a failed `--keep-going` build

With `--keep-going`, Nix builds everything it can and reports every
failure at the end. Most of the failures are only consequences: a check
or product whose input failed reports that some of its dependencies
failed. Look for the root failures, those whose own builder failed. Nix
2.34 prints them so:

```text
error: Cannot build '/nix/store/…-mylib-sys-0.1.0-build-run.drv'.
       Reason: builder failed with exit code 1.
       Last 25 log lines:
       > …
       For full logs, run:
         nix log /nix/store/…-mylib-sys-0.1.0-build-run.drv
```

A dependent's reason reads `1 dependency failed` instead; skip those.
Older Nix versions print `builder for '…' failed` for a root failure and
`dependencies of derivation '…' failed to build` for a dependent.

`nix log <drv>` prints a root failure's whole log. A failed unit's
error, with breakbulk's hints (the option to set, the path to add), is
near its end. The `log-lines` setting (default 25) makes the tail in the
summary longer.

[nix-output-monitor](https://github.com/maralorn/nix-output-monitor)
shows the failures as they happen: run `nom build` with the same
arguments as `nix build`. Its tree shows each failed build (`⚠`, red)
below the derivations that need it, so the lowest failed entry is a
root failure.

Checks fail without stopping the products: when a plan's
[`buildScriptPaths`](../explanation/configuration.md#missing-build-script-paths)
check fails, its products still build, and the check's log names every
path to add.
