# Derivation names

The names that build output (`nix build -L`, `nix log`, `nix-store -q`)
shows for the derivations of a plan: one per unit, and the small
derivations instantiation adds around them
([Instantiation](../explanation/internals/instantiation.md)). Both
delivery modes give the same names: one function names every unit
(`unit_name` in `crates/breakbulk-instantiate/src/lib.rs`), and one
names the rest (`rootShape` and `outerOf` in `lib/instantiate.nix`).

## Units

```text
<package>-<version>-<kind>[-<crate>][-host][-<profile>]
```

| Part | Value |
| --- | --- |
| `<kind>` | `lib` (a library, also a proc macro), `bin`, `test` (any compile Cargo builds with dev-dependencies: a `--test` harness, a test or bench target without the harness, an example), `build-script` (the build script's compile), `build-run` (its run), `doctest`, or `doc` (one rustdoc command of a doc plan, which the docs derivation runs; not a derivation of its own) |
| `-<crate>` | For a `bin`, `test` or `doc` unit whose crate is not named after the package (`-` as `_`): the crate name |
| `-host` | For a unit of the host platform: one Cargo builds for the build machine (build scripts and their compiles' dependencies, proc macros, build-dependencies, a proc macro's doctest) |
| `-<profile>` | For a build-script run whose `PROFILE` is not `release` (a variant's default profile): `debug`, as in a `dev` variant and in a build variant's test plan with the default `testProfile` (`test`) |

| Unit | Name |
| --- | --- |
| A library | `ring-0.17.14-lib` |
| The same library as a build-dependency | `ring-0.17.14-lib-host` |
| A proc macro | `serde_derive-1.0.219-lib-host` |
| A build script's compile | `ring-0.17.14-build-script-host` |
| Its run for the target, in a `release` variant | `ring-0.17.14-build-run` |
| Its run for the target, in a `dev` variant | `ring-0.17.14-build-run-debug` |
| Its run for a build-dependency, in a `dev` variant | `ring-0.17.14-build-run-host-debug` |
| A bin named after its package | `app-0.1.0-bin` |
| Another bin of the package | `app-0.1.0-bin-admin_cli` |
| The library's unit-test harness | `app-0.1.0-test` |
| The integration test `tests/cli.rs` | `app-0.1.0-test-cli` |
| The library's doctests | `app-0.1.0-doctest` |

A name reads the unit only, never the plan that has it. Every plan that
has a unit has the same derivation for it: one host unit for every
target and variant whose host side is the same, and one run for
`release` and for a custom profile that inherits it. A name that read
the plan (its target, variant or profile) would split those derivations
apart. So the profile in a run's name is the run's own `PROFILE`, which
Cargo sets to `debug` or `release` after the profile's root, and a
compile's name has no profile: Cargo names the profile in no compile.

Within one plan, names tell units apart. Across plans, two units can
have one name and differ: a package's library for two targets, in
`dev` and in `release`, or in a build and a clippy variant. The hash in
the store path tells them apart, and
[`repo.explainSharing`](outputs.md#explainsharing) says what differs.

## Per plan

A plan is named `<ws>-<triple>-<variant>` for its build plan, and
`<ws>-<triple>-<variant>-<kind>` for its `test`, `bench` and `doc`
plans: `main-x86_64-unknown-linux-gnu-default-test`. That is the
`<plan>` below; in dynamic-derivation mode it is also the name of the
plan's outer derivation.

| Derivation | Name |
| --- | --- |
| A root's wrapper | `<plan>-<package>.<kind>.<target>` (`<plan>-app.bin.app`; a test root's kind ends in `-test`: `<plan>-app.lib-test.app`) |
| A root | `<package>-<kind>-<target>` (`app-bin-app`, `app-lib-test-app`) |
| A doctest's wrapper | `<plan>-<package>.doctest` |
| A doctest check | `<package>-doctest` |
| Every unit of the plan (`allUnits`, what check variants build), its wrapper | `<plan>-units` |
| The same, what it links | `<plan>-all-units` |
| Every build-script run's `flags`, its wrapper | `<plan>-runs` |
| The same, what the `buildScriptPaths` check reads | `<plan>-build-script-runs` |
| A doc plan's docs derivation | `<triple>-doc` (a target spec file by its stem) |
| Its wrapper | `<plan>-docs` |
| The docs, what `docs` links | `<plan>-html` |

A wrapper's name is fixed: Nix requires an output a dynamic derivation
submits to be named `<outer name>-<output name>`, and IFD mode names
wrappers alike. The plan-wide derivations that link the wrappers have
names of their own, so no two derivations of a build share one.
