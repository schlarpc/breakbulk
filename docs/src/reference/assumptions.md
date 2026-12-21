# What breakbulk assumes about Cargo and rustc

Nov 7, 2026

breakbulk implements Cargo's documented formats (manifests, lockfiles, build-script directives, target auto-discovery) and observes everything else from Cargo. Some of what it observes, and some of what it does with the result, rests on behavior that Cargo and rustc do not document or promise. This page lists every such place: what breakbulk assumes, where the code is, where upstream establishes it, which releases it is known to hold for, which test fails if it changes, and what breaks if it does.

Use it when a new Cargo or rustc release lands, when a check fails after a toolchain bump, or before changing one of the listed places.

## How to read an entry

- **Assumption**: one sentence.
- **Where**: the breakbulk file and function that rely on it.
- **Upstream**: the source that establishes it. Cargo citations are to rust-lang/cargo at the commit each release reports: `0.100.0` is Cargo 1.99 (`5f94df478`), `3c747ea3e` is nightly 1.101 (2026-11-03); up to 1.97 the same files live under `src/cargo/core/compiler/`. Most come from [spike A](https://github.com/schlarpc/breakbulk/blob/spikes-archive/docs/spikes/A-trace-fidelity.md) and the code comments; the ones marked "checked for this page" were re-read in the source or re-run.
- **Holds for**: the releases it was observed or tested on. "The window" means Cargo and rustc 1.95, 1.97 and 1.99 (stable) and nightly 1.101, the releases the golden and differential checks run.
- **Pinned by**: tests that fail if the assumption changes. Flake checks (`nix flake check`, names as in `checks.<system>`) run real Cargo or rustc. Rust tests (`nix develop -c cargo test`, names as `module::tests::name`) check breakbulk's own copy of a rule against hand-written input; they do not run Cargo, so they pin the copy, not the assumption. An entry counts as pinned only when a flake check would fail.
- **If it changes**: what goes wrong, and whether anything fails loudly.

Status of the 96 entries: 96 pinned; [Gaps](#gaps) lists none. A check (`docs-assumptions-summary`) holds the summary table and these counts to the entries.

## Summary

| ID | Assumption | Pinned |
| --- | --- | --- |
| [T1](#t1-the-rustc-wrapper-calling-convention) | `RUSTC_WRAPPER` is started as `wrapper [workspace-wrapper] rustc ARGS` | yes |
| [T2](#t2-cargo_cache_rustc_info0-sends-every-rustc--vv-through-the-wrapper) | `CARGO_CACHE_RUSTC_INFO=0` sends every `rustc -vV` through the wrapper | yes |
| [T3](#t3-the--vv-record-carries-cargos-own-environment) | The `-vV` record carries Cargo's own environment | yes |
| [T4](#t4-variables-cargo-gives-every-build-script-that-name-the-planner) | Variables Cargo gives every build script that name the planner | yes |
| [T5](#t5-env-semantics) | `[env]` semantics | yes |
| [T6](#t6-config-discovery-and-merging) | Config discovery and merging | yes, rest guarded |
| [T7](#t7-rustc-option-arity-and-output-names) | rustc option arity and output names | yes |
| [T8](#t8---printfile-names-names-every-link-output) | `--print=file-names` names every link output | yes |
| [T9](#t9-cargo-accepts-a-faked-compile) | Cargo accepts a faked compile | yes |
| [T10](#t10-build-script-compiles-and-the-stub) | Build-script compiles and the stub | yes |
| [T11](#t11-rustdoc-the-test-runner-and-cargo-test) | `RUSTDOC`, the test runner and `cargo test` | yes |
| [T12](#t12-verbosity-changes-argv) | Verbosity changes argv | yes |
| [T13](#t13-which-targets-each-command-builds) | Which targets each command builds | yes |
| [T14](#t14-the-clippy-chain) | The clippy chain | yes |
| [T15](#t15-test-units-are-told-by-target-kind) | Test units are told by target kind | yes |
| [T16](#t16-rustc-wrappers-and-the-files-beside-a-crate) | Rustc wrappers and the files beside a crate | yes |
| [T17](#t17-cargo-docs-rustdoc-commands) | `cargo doc`'s rustdoc commands | yes |
| [T18](#t18-clippys-cargo-lint-group-runs-cargo-metadata) | Clippy's `cargo` lint group runs `cargo metadata` | yes |
| [T19](#t19-what-cargo-learns-about-its-host) | What Cargo learns about its host | yes |
| [S1](#s1-sentinel-placement-and-shapes) | Sentinel placement and shapes | yes |
| [S2](#s2-sentinels-change-no-unit-identity) | Sentinels change no unit identity | yes |
| [S3](#s3-link-arg-kinds-cargo-accepts-per-package) | Link-arg kinds Cargo accepts per package | yes |
| [S4](#s4-search-path-order) | Search-path order | yes |
| [S5](#s5-link-arguments-are-one-list-per-run) | Link arguments are one list per run | yes |
| [S6](#s6-doctest-search-paths) | Doctest search paths | yes |
| [S7](#s7-dep_-metadata) | `DEP_*` metadata | yes |
| [S8](#s8-links-overrides) | `links` overrides | yes |
| [S9](#s9-directive-values) | Directive values | yes |
| [S10](#s10-directive-errors-and-warnings) | Directive errors and warnings | yes |
| [S11](#s11-dynamic-library-paths) | Dynamic-library paths | yes |
| [S12](#s12-cargo-appends-its-own-dynamic-library-path) | Cargo appends its own dynamic-library path | yes |
| [U1](#u1-the-classic-build-directory-layout) | The classic build-directory layout | yes |
| [U2](#u2-the-new-build-directory-layout) | The new build-directory layout | yes |
| [U3](#u3-platform-from-the-output-location) | Platform from the output location | yes |
| [U4](#u4--c-metadata-identifies-a-compile-within-a-plan) | `-C metadata` identifies a compile within a plan | yes |
| [U5](#u5-what-goes-into-a-units-identity) | What goes into a unit's identity | yes |
| [U6](#u6-arguments-that-name-cargos-directories) | Arguments that name Cargo's directories | yes |
| [U7](#u7-path-crates-inside-and-outside-the-workspace-root) | Path crates inside and outside the workspace root | yes |
| [U8](#u8-uplifted-bins) | Uplifted bins | yes |
| [U9](#u9--zembed-metadatano-on-nightly) | `-Zembed-metadata=no` on nightly | yes |
| [U10](#u10-cargo_target_tmpdir) | `CARGO_TARGET_TMPDIR` | yes |
| [U11](#u11-what-cargo-prepares-around-a-build-scripts-out_dir) | What Cargo prepares around a build script's `OUT_DIR` | yes |
| [C1](#c1-one-rustflags-source) | One rustflags source | yes |
| [C2](#c2-cfg-rounds) | cfg rounds | yes |
| [C3](#c3---target-host-keeps-rustflags-off-host-units) | `--target <host>` keeps rustflags off host units | yes |
| [C4](#c4-linkers-on-every-unit-and-on-same-triple-host-units) | Linkers on every unit, and on same-triple host units | yes |
| [C5](#c5-cargos-environment-configuration-for-the-dev-shell) | Cargo's environment configuration for the dev shell | yes |
| [C6](#c6-apple-links-from-linux) | Apple links from Linux | yes |
| [P1](#p1-trim-paths-availability-and-default) | trim-paths availability and default | yes |
| [P2](#p2-trim-paths-detection-and-remap-forms) | trim-paths detection and remap forms | yes |
| [P3](#p3-trim-paths-hashes-outside-path-crates-without-their-path) | trim-paths hashes outside path crates without their path | yes |
| [P4](#p4-a---config-profile-setting-replaces-the-projects) | A `--config` profile setting replaces the project's | yes |
| [P5](#p5-trim-paths-reaches-build-scripts-and-cc-rs) | trim-paths reaches build scripts and cc-rs | yes |
| [P6](#p6---remap-path-scope) | `--remap-path-scope` | yes |
| [P7](#p7-rustc-maps-standard-library-paths-to-rust-src) | rustc maps standard-library paths to rust-src | yes |
| [X1](#x1-rustcs-json-diagnostics) | rustc's JSON diagnostics | yes |
| [X2](#x2-which-debuginfo-side-files-a-link-writes) | Which debuginfo side files a link writes | yes |
| [X3](#x3-names-of-uplifted-side-files) | Names of uplifted side files | yes |
| [X4](#x4-rustcs-link-temp-directory) | rustc's link temp directory | yes |
| [X5](#x5-sysroot-layout) | Sysroot layout | yes |
| [X6](#x6-rustdoc-merges-the-files-crates-share) | rustdoc merges the files crates share | yes |
| [R1](#r1-test-process-environment) | Test-process environment | yes |
| [R2](#r2-cargo_bin_exe_-for-bins-cargo-did-not-build) | `CARGO_BIN_EXE_*` for bins Cargo did not build | yes |
| [R3](#r3-the-doctest-command-line) | The doctest command line | yes |
| [R4](#r4-nextests-reuse-build-inputs) | nextest's reuse-build inputs | yes |
| [L1](#l1-rustcs-self-contained-lld-arguments) | rustc's self-contained lld arguments | yes |
| [L2](#l2-wasm32-wasip2-linking) | `wasm32-wasip2` linking | yes |
| [L3](#l3-the-rust-to-wasi-sdk-table) | The Rust-to-wasi-sdk table | yes |
| [L4](#l4-the-rust-to-llvm-table-and-rustc--vv) | The Rust-to-LLVM table and `rustc -vV` | yes |
| [L5](#l5-cross-language-lto) | Cross-language LTO | yes |
| [L6](#l6-musl-links-rusts-self-contained-crt) | musl links Rust's self-contained crt | yes |
| [L7](#l7-crt-static-glibc-is-static-pie) | `+crt-static` glibc is static-pie | yes |
| [L8](#l8-windows-gnu-link-specs) | windows-gnu link specs | yes |
| [L9](#l9-wasm32-default-target-features) | wasm32 default target features | yes |
| [L10](#l10-toolchain-capabilities-from-versions-and-probes) | Toolchain capabilities from versions and probes | yes |
| [L11](#l11-where-rustc-links-with-its-bundled-lld) | Where rustc links with its bundled lld | yes |
| [G1](#g1-target-trait-base-fields-are-rustcs-cfg) | Target-trait base fields are rustc's cfg | yes |
| [G2](#g2-file-name-traits-are-rustcs-target-spec) | File-name traits are rustc's target spec | yes |
| [G3](#g3-the-dynamic-library-variable-per-os) | The dynamic-library variable per OS | yes (Linux) |
| [G4](#g4-object-format-and-linker-traits-are-rustcs-target-spec) | Object format and linker traits are rustc's target spec | yes |
| [G5](#g5-tool-name-traits-are-nixpkgs-and-the-tools-spelling) | Tool-name traits are nixpkgs' and the tools' spelling | yes |
| [F1](#f1-cargolock-layout) | `Cargo.lock` layout | yes |
| [F2](#f2-package-id-spelling) | Package id spelling | yes |
| [F3](#f3-directory-sources-and-source-replacement) | Directory sources and source replacement | yes |
| [F4](#f4-workspace-inheritance-in-vendored-git-crates) | Workspace inheritance in vendored git crates | yes |
| [F5](#f5-the-skeleton-is-enough-for-cargo) | The skeleton is enough for Cargo | yes |
| [F6](#f6-root-prediction) | Root prediction | yes |
| [F7](#f7-build-std) | build-std | yes |
| [F8](#f8-source-prediction) | Source prediction | yes |
| [F9](#f9-workspace-membership) | Workspace membership | yes |
| [F10](#f10-which---features-a-selected-package-accepts) | Which `--features` a selected package accepts | yes |
| [F11](#f11-a--p-plan-unifies-features-over-the-selected-packages) | A `-p` plan unifies features over the selected packages | yes |
| [E1](#e1-pkg-config-rs-and-pkg_config_all_static) | pkg-config-rs and `PKG_CONFIG_ALL_STATIC` | yes |
| [E2](#e2-cc-rs-passes---targetrust-triple) | cc-rs passes `--target=<Rust triple>` | yes |
| [E3](#e3-cmake-rs-reads-nothing-from-cmakefiles-after-the-run) | cmake-rs reads nothing from `CMakeFiles` after the run | yes |
| [N1](#n1-what-the-wrappers-read-from-the-environment) | What nixpkgs' wrappers read from the environment | yes |

## Tracing: how Cargo runs the shim

### T1. The rustc wrapper calling convention

- **Assumption.** Cargo starts `RUSTC_WRAPPER` as `wrapper [workspace-wrapper] rustc ARGS`, and rustc's own arguments always start with an option (`--crate-name`, `-vV`, `-`, `--print…`).
- **Where.** `crates/breakbulk-shim/src/main.rs`: `split_chain`, `wrapper_mode`.
- **Upstream.** cargo `src/util/rustc.rs`, `Rustc::new` and `process` (`ProcessBuilder::wrapped`, wrapper outermost); spike A.
- **Holds for.** The window.
- **Pinned by.** Every plan check, e.g. `plan-walking-skeleton`, `plan-walking-skeleton-golden-1_95`, `plan-walking-skeleton-nightly`; the workspace-wrapper chain by `products-variants` and `products-variants-clippy-strict`. Rust: `tests::chain` (shim).
- **If it changes.** The shim takes a rustc argument for a program, or the other way round; tracing fails at the first compile.

### T2. `CARGO_CACHE_RUSTC_INFO=0` sends every `rustc -vV` through the wrapper

- **Assumption.** With `CARGO_CACHE_RUSTC_INFO=0` in its environment, every Cargo invocation (`cargo metadata`, `build`, `test`, `bench`, `check`) runs `rustc -vV` through `RUSTC_WRAPPER`, whether or not the build directory already holds a rustc-info cache; the planner sets it on every traced Cargo, so planning does not depend on the build directory being fresh, which Cargo's rustc-info cache would otherwise require.
- **Where.** `crates/breakbulk-plan/src/trace.rs`: `command` (sets the variable), `cargo_env_names` (lists it as the planner's own, for `[env]` without `force`), `run` (fails when an invocation recorded no `-vV` query); `graph.rs`: `Builder::new` (takes the env baseline from the first `-vV` record; fails with "the trace has no `rustc -vV` query record").
- **Upstream.** cargo `0.100.0` (commit `5f94df478`, Cargo 1.99) `src/context/mod.rs`: `GlobalContext::new` reads `CARGO_CACHE_RUSTC_INFO` once (any value but `0` keeps the cache); `load_global_rustc` then passes `None` for the cache location to `Rustc::new`; `src/util/rustc.rs`: `Cache::load` with no location gives an empty cache that never writes, so `cached_output` runs the wrapped `-vV` command every time. Same code in cargo `0.102.0` (nightly 1.101). Checked for this page with Cargo 1.99 and a logging wrapper: a second `cargo build` in the same target directory sent no `-vV` by default, and two `-vV` with `CARGO_CACHE_RUSTC_INFO=0`. Without the variable, planning depends on the build directory being fresh when the traced invocation starts (`cargo metadata` cannot write the cache, because the build directory does not exist yet).
- **Holds for.** The window (the variable is in Cargo's environment-variables reference).
- **Pinned by.** Every plan check: planning fails when the traced invocation recorded no `-vV`. Plans were byte-identical before and after the change for seven fixtures (build and test plans).
- **If it changes.** If Cargo stopped honouring the variable, an invocation in a build directory that already has a cache would record no `-vV` and planning would fail, naming the invocation.

### T3. The `-vV` record carries Cargo's own environment

- **Assumption.** The environment of the `rustc -vV` query is Cargo's own process environment, plus the project's `[env]` and `CARGO`, and nothing per process; Cargo's own environment holds variables it set on itself at startup (`SSL_CERT_FILE`, `SSL_CERT_DIR`; `CARGO` from 1.97), which are machine-specific and must be subtracted. Cargo sets `CARGO` to its executable with symlinks resolved.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `Builder::new` (baseline), `filter_env`, `ALWAYS_KEPT_ENV`, `rewrite_env` (`CARGO`, `same_file`).
- **Upstream.** cargo `0.100.0` `src/util/rustc.rs`, `Rustc::new`: `apply_env_config(gctx, &mut cmd)` then `cmd.env(CARGO_ENV, gctx.cargo_exe())` before `-vV` (checked for this page); spike A, surprise S6 (openssl-probe).
- **Holds for.** The window.
- **Pinned by.** `differential`, `differential-1_95`, `differential-1_97`, `differential-nightly` (env compared per unit with `-vv`); `plan-walking-skeleton-golden-1_95` and the other rust-overlay goldens (a symlink-tree toolchain, so `CARGO` resolves elsewhere).
- **If it changes.** A machine-specific path kept in a plan fails validation (not a store path); a Cargo-set variable dropped by mistake shows as an env difference in the differential checks.

### T4. Variables Cargo gives every build script that name the planner

- **Assumption.** Cargo passes `RUSTC_WRAPPER` (when set), `RUSTDOC` as configured, `CARGO_MAKEFLAGS` and, with a workspace wrapper, `RUSTC_WORKSPACE_WRAPPER` to build-script runs, and `NUM_JOBS` with the planning machine's job count; nothing else names the shim or the planner.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `DROPPED_ENV`, `filter_env` (drops them, rewrites `RUSTDOC` to the real rustdoc, sets `NUM_JOBS=1` for `breakbulk-unit` to replace).
- **Upstream.** cargo `src/compiler/custom_build.rs`, `build_work`; spike A, surprise S7.
- **Holds for.** The window.
- **Pinned by.** `differential*` (each run's env against `cargo -vv`); `products-variants` (clippy).
- **If it changes.** A new variable naming the shim lands in a plan as an undeclared store path and validation fails loudly; a dropped one is harmless.

### T5. `[env]` semantics

- **Assumption.** Cargo applies the project's `[env]` to every process it starts, the `rustc -vV` query included, never over a variable Cargo set itself, and over its own inherited environment only with `force`; `relative` values are resolved before they reach a process.
- **Where.** `crates/breakbulk-plan/src/spec.rs`: `ProjectConfig::load` (`[env]` names and `force`), `ProjectConfig::applied_env`; `graph.rs`: `filter_env` (`config_env`); `lib/test-runs.nix` (order: `[env]` below Cargo's own variables).
- **Upstream.** cargo `0.100.0` `src/compiler/mod.rs`, `apply_env_config` ("never override a value that has already been set by cargo"; checked for this page); `GlobalContext::env_config`; the Cargo book's `[env]` section.
- **Holds for.** 1.99 (nixpkgs).
- **Pinned by.** `loose-ends-config-env` (a plain value, `relative`, a forced `HOME`, an unforced `PATH`; test lines compared with plain `cargo test`). Rust: `spec::tests::env_table`.
- **If it changes.** `[env]` variables are lost from units or test runs, or the wrong value wins; `loose-ends-config-env` fails.

### T6. Config discovery and merging

- **Assumption.** Cargo reads `.cargo/config.toml` (or `.cargo/config`, which wins when both exist) in every ancestor of its working directory and in `$CARGO_HOME`, whatever `CARGO_HOME` says about the others; an `include`d file (a `.toml` path relative to the including file's directory) is a layer just below the file that includes it; deeper files win; tables merge key by key, arrays concatenate lower-precedence first (except a few, such as `target.*.runner`, which a higher layer replaces), any other value replaces, and a table or an array merges with nothing else; `--config` beats every file, merging over them as a deeper file would (later `--config` arguments over earlier ones, arrays appended), and an inline `--config` value holds one dotted key while a file may hold many.
- **Where.** `crates/breakbulk-plan/src/spec.rs`: `ProjectConfig::read`, `of` (the variant's `cargoConfig` file as the last layer), `load`, `merge` (one merged table; rustflags, `[env]`, `build.target`, `unstable.build-std` and `profile.*.trim-paths` are queries on it); `trace.rs`: `run` (the generated `--config` file), `common_args`; `lib/skeleton.nix` (copies every ancestor's config and the files their `include`s reach); `lib/vendor.nix` (vendor config as a file, `toml_dotted_keys`).
- **Upstream.** cargo `crates/cargo-util-config/src/loader.rs`: `walk_tree`, `get_file_path`, `load_unmerged_file`, `include_paths`, `load_cli_args`; `config_value.rs`: `ConfigValue::merge`, `NON_MERGEABLE_LISTS`; `config_store.rs`: `from_layers`; `src/context/mod.rs`: `reload_rooted_at` (checked at cargo 0.103.0, 930a674); spike A, surprise S1 (ancestors, `$HOME`).
- **Holds for.** The window; the `config`-over-`config.toml` rule only by reading the source.
- **Pinned by.** Every plan check (the `--config` file sets rustc, wrapper, rustdoc and directories); `same-triple-build` and `loose-ends-cfg-rustflags` (project rustflags merged with the spec's); `products-variants-cargo-config` (a `cargoConfig` file's `build.rustflags` and `[env]` reach the units, and its `build.rustflags` move the spec's flags under that key); `repository-cargo-config-include` (included `build.rustflags` reach the units, an included `build.target` is the default target, a missing optional include is skipped); `repository-trim-paths-included` (a `trim-paths` in an included file is the project's own). Rust: `spec::tests::config_file`, `spec::tests::key_choice`, `spec::tests::cli_config_layer`, `spec::tests::merged_table`. The rest is guarded at plan time: `Prepared::apply` checks that the project's and the spec's flags reached every target unit.
- **If it changes.** The planner puts spec rustflags under the wrong key; planning fails naming the flags that did not arrive.

### T7. rustc option arity and output names

- **Assumption.** The rustc options Cargo passes that take a separate value are those in the shim's list; outputs go to `--out-dir` (or `-o`'s directory) as `lib<crate><extra-filename>.rmeta` and `<crate><extra-filename>.d`.
- **Where.** `crates/breakbulk-trace/src/rustc_args.rs`: `TAKES_VALUE`, `options`, `RustcArgs::parse`, `stem` (the shim and the planner read argv with it); `crates/breakbulk-shim/src/compile.rs`: `outputs`.
- **Upstream.** `rustc --help`, `rustc -C help`; spike A.
- **Holds for.** The window.
- **Pinned by.** Every plan check; `plan-crate-types`. Rust: `args::tests::*`, `compile::tests::lib_pipelined_outputs` (shim).
- **If it changes.** A new value-taking option is mistaken for the input file: the stub is not installed or roots are not found, and planning fails.

### T8. `--print=file-names` names every link output

- **Assumption.** rustc given the full compile arguments plus `--print=file-names` prints every link output for every crate type, `--emit` set and `--test`, stops without compiling, and does not resolve `--extern` paths; it does not name debuginfo side files (X2).
- **Where.** `crates/breakbulk-shim/src/compile.rs`: `file_names`, `outputs`, `run`.
- **Upstream.** Spike A: 154 cases per toolchain (10 crate-type sets, 7 `--emit` sets, `--test`, with and without `-C extra-filename`) matched real rustc's files and notifications.
- **Holds for.** The window.
- **Pinned by.** Every plan check; `plan-crate-types` (`cdylib`, `staticlib`, `rlib`, proc macro); `target-traits-rustc` (names per crate type for 248 targets).
- **If it changes.** A missing name means a missing output: Cargo or a dependent unit fails to find the file.

### T9. Cargo accepts a faked compile

- **Assumption.** Cargo accepts empty output files and a one-line dep-info (`<output>: <input>`), which it parses after every compile; with `--json=…artifacts…` and `metadata` in `--emit`, it waits for (but does not require) one `{"$message_type":"artifact","artifact":<path>,"emit":<kind>}` line per output on stderr before starting pipelined dependents.
- **Where.** `crates/breakbulk-shim/src/compile.rs`: `dep_info`, `artifact_notification`, `run`.
- **Upstream.** cargo `src/compiler/job_queue/job_state.rs`, `JobState::run_to_finish` (metadata counts as produced when the job ends); spike A (pipelining, `links` overrides, split debuginfo).
- **Holds for.** The window.
- **Pinned by.** Every plan check.
- **If it changes.** Cargo rejects the trace; planning fails loudly.

### T10. Build-script compiles and the stub

- **Assumption.** A build-script compile has crate name `build_script_*` and crate type `bin`; Cargo runs that binary from its compile's output directory (classic layout: a hard link beside it; new layout: `…/out/build_script_build`) with `OUT_DIR` naming the run's hash, and gives it `CARGO_MANIFEST_DIR`, `CARGO_MANIFEST_LINKS` and `CARGO_PKG_RUST_VERSION`, on top of Cargo's own environment, so the stub sees the `BREAKBULK_RECORD` of the invocation running it.
- **Where.** `crates/breakbulk-shim/src/compile.rs`: `is_build_script`; `stub.rs`: `install`, `detect` (marker beside the executable), `run_tag`, `run`.
- **Upstream.** Spike A ("The shim", surprise S5 for the new layout). cargo `0.100.0` (commit `5f94df478`, Cargo 1.99) `src/compiler/custom_build.rs`, `build_work`: the build script's process starts from Cargo's environment and removes only `RUSTC_WORKSPACE_WRAPPER` and `RUSTFLAGS` (`RUSTC_WRAPPER` is set to the wrapper).
- **Holds for.** The window.
- **Pinned by.** `plan-walking-skeleton`, `plan-walking-skeleton-nightly`, `plan-directives*`. Rust: `stub::tests::tags`; the shim's `tests/stub.rs` (a stub installed under one `BREAKBULK_RECORD` and run under another records its run in the second; a stub without it fails).
- **If it changes.** The stub does not recognize itself or finds no run tag, or finds no `BREAKBULK_RECORD`; tracing fails.

### T11. `RUSTDOC`, the test runner and `cargo test`

- **Assumption.** Cargo starts `RUSTDOC` with the environment it gives `RUSTC_WRAPPER`. Plain `cargo test` first runs each test binary through the runner of its compile kind (`target.<triple>.runner` of the target, or of the host for proc macros' tests; build scripts do not use it), goes on when the runner exits 0, and then calls `rustdoc --test` once for each library with `doctest` on and a `lib`, `rlib` or `proc-macro` crate type, running nothing else for it when rustdoc exits 0 without output. With a runner, it adds `--test-runtool R` and a `--test-runtool-arg` per runner argument right after the target argument; a doctest of a proc macro (a host unit) gets no `--target` and the host's runner (and the host's linker, `target_linker(kind)`). Every doctest gets one `-L` per search path of every build-script run of the invocation.
- **Where.** `crates/breakbulk-shim/src/main.rs`: `is_test_runner`, `is_rustdoc_invocation`, `rustdoc_mode`; `crates/breakbulk-plan/src/trace.rs`: `run` (the runner in the generated config), `Target`; `graph.rs`: `without_runtool`, `doctest_native_block`; `lib/test-runs.nix`: `testPlatforms`, `defaultHost` (a test binary's runner, system, dynamic-library variable and sysroot library directory by its platform; the host's runner is `workspaces.<ws>.host.runner`); `lib/roots.nix`: `forHost` (the predicted platform, which `breakbulk-instantiate` checks against the plan).
- **Upstream.** cargo `0.100.0` (commit `5f94df478`, Cargo 1.99): `src/ops/cargo_test.rs`, `run_tests` (unit tests, then doctests), `run_unit_tests`, `run_doc_tests` (`--test-runtool` from `target_runner(unit.kind)`, after `--test-run-directory` and `add_target_arg`; `-L` from `Compilation::native_dirs`); `src/compiler/build_runner/mod.rs` (the doctest's `-C linker=` from `target_linker(unit.kind)`); `src/compiler/build_runner/mod.rs` (`native_dirs` holds the library paths of every build-script output); `src/compiler/compilation.rs`, `Compilation::new` (one runner per requested kind and the host), `target_runner`, `host_process` (build scripts get the host runner only with `target-applies-to-host = false`); `src/compiler/build_context/target_info.rs` (a JSON target's configuration is under its file stem); `src/ops/cargo_compile/unit_generator.rs`, `create_proposals` (`cargo test` proposes a doctest for a library that is `doctested() && doctestable()`; `--doc` checks `doctestable()` only); `src/ops/cargo_test.rs`, `cmd_builds` (a test binary runs through `Compilation::target_process(path, unit.kind, …)`: the runner and `fill_env`'s library directories and `sysroot_target_libdir` of the unit's kind); `src/compiler/compile_kind.rs`, `CompileKind::for_target` (a target that is `for_host()`, which `configure` in `src/workspace/parser/targets.rs` sets from `proc-macro` on every target kind, is a host unit); `src/compiler/build_context/target_info.rs`, `RustcTargetData::new` (the host's configuration is `target.<host triple>` with the default `target-applies-to-host`). Spike A (doctest row; surprise S8). Checked for this page with Cargo 1.99: a test plan of the `doctest-false` fixture for `aarch64-unknown-linux-gnu` fails without the host's runner (Cargo runs the proc macro's faked test binary itself), and plans with it.
- **Holds for.** The window. Not checked with nightly `target-applies-to-host = false` (`-Zhost-config`), under which Cargo looks up the host's runner elsewhere.
- **Pinned by.** `test-runs-doctests` (test lines equal plain `cargo test`'s); `test-runs-doctest-false` (no doctest for a `doctest = false` library and no units built only for it; the other doctests' `-L` list names only `cargo test`'s runs; a proc macro's test and doctest, natively and planned for a cross target); `cross-doctests-aarch64` (under qemu-user, proc macros' unit tests run on the build machine, through libtest, nextest and the test app, and an integration test under qemu); `differential*` (each doctest's argv and env against `cargo test -vv`); `plan-feature-unification` (nightly `resolver.feature-unification = "package"` with bin-only members: `shared`'s doctest is planned and passes, golden on both plans). Rust: `graph::trim_tests::runtool_removed`, `trace::tests::config_keys`, `tests::a_root_predicted_for_another_platform_is_an_error` (instantiate).
- **If it changes.** Doctests go missing from the plan or differ from Cargo's (the differential test fails), or tracing fails when Cargo runs a faked test binary.

### T12. Verbosity changes argv

- **Assumption.** At the default verbosity and at `-v` Cargo passes the same argv; with `-vv` non-local crates get `--cap-lints warn` instead of `allow`, and only `-vv` prints per-process env.
- **Where.** `crates/breakbulk-plan/src/trace.rs` (no `-v`); `golden.rs` (real side at `-v`, or `-vv` for env on path crates only).
- **Upstream.** cargo `src/compiler/unit.rs`, `show_warnings`; `src/compiler/mod.rs`, `add_cap_lints`; `src/compiler/compilation.rs`, `rustc_process`; spike A, surprise S11.
- **Holds for.** The window.
- **Pinned by.** Every golden check (`plan-*-golden*`); `differential*`.
- **If it changes.** Goldens report argv differences.

### T13. Which targets each command builds

- **Assumption.** `cargo build` builds libraries and bins; `cargo test --no-run` builds libraries, lib and bin harnesses, integration tests and examples (as plain bins), bins only when the package has integration tests, and no benches; `cargo bench --no-run` builds lib and bin harnesses in bench mode and benches; an unharnessed test or bench is compiled as a plain bin; `CARGO_PRIMARY_PACKAGE=1` marks every compile of a selected member, its host copy included.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `Builder::roots`, `target_of`; `lib/roots.nix`: `roots`.
- **Upstream.** cargo `src/ops/cargo_compile/unit_generator.rs`, `UnitGenerator::filter_default_targets`, `new_units` (`0.100.0`); spike A.
- **Holds for.** The window (spike A); 1.99 (checks).
- **Pinned by.** `roots-plans` (predicted roots equal what real `cargo build`, `test --no-run` and `bench --no-run` compile); `products-benches`.
- **If it changes.** A root in the plan that was not predicted fails instantiation loudly; a predicted root Cargo stopped building becomes a "not built" stub. Until the prediction is fixed, the workspace's [`roots`](options/workspaces.md#workspacesnamerootsbuild) option lists the plan's roots in its place (`repository-roots-override`).

### T14. The clippy chain

- **Assumption.** With `RUSTC_WORKSPACE_WRAPPER=clippy-driver`, Cargo starts `wrapper clippy-driver rustc …` for workspace members only, and passes `CLIPPY_ARGS` (each argument followed by `__CLIPPY_HACKERY__`) to every process. Clippy-driver looks for its config from `CLIPPY_CONF_DIR` (else `CARGO_MANIFEST_DIR`), canonicalized (so the directory must exist), walking up and taking the first directory with `.clippy.toml` or `clippy.toml` (`.clippy.toml` first), with no merging. It reads nothing else there: the `Cargo.toml` it reads (`lint_groups_priority`) is the working directory's, and the MSRV comes from `CARGO_PKG_RUST_VERSION`.
- **Where.** `lib/variants.nix`: `clippy` (the preset); `crates/breakbulk-plan/src/trace.rs`: `run`, `check_wrappers`; `graph.rs`: `compile_unit` (keeps `wrapperEnv`, `CLIPPY_ARGS`, on the workspace wrapper's units only); `crates/breakbulk-instantiate/src/lib.rs`: `wrapper_env` (`CLIPPY_CONF_DIR`); `lib/source-views.nix`: `wrapperConfigTree`.
- **Upstream.** cargo `src/util/rustc.rs` (workspace wrapper for members); `cargo clippy`'s driver protocol; clippy `clippy_config/src/conf.rs`: `load_conf_file`, `src/driver.rs`: `track_files`, `clippy_lints/src/cargo/lint_groups_priority.rs`.
- **Holds for.** 1.99.
- **Pinned by.** `products-variants` (dependencies shared between check and clippy, members not); `products-variants-clippy-strict` (a lint argument fails the member); `products-variants-clippy-conf` (a root and a member's own `clippy.toml`).
- **If it changes.** Clippy units lose their arguments or config, or dependencies stop being shared; these checks fail.

### T15. Test units are told by target kind

- **Assumption.** Cargo builds a unit with the package's dev-dependencies when its target is a test or an example, or its mode is a test mode (`cargo test`, `cargo bench`, `cargo check --tests` and `--benches`). In a test mode it passes no `--crate-type`, and `--test` only when the target has the libtest harness, so a `harness = false` test or bench is a plain bin without `--test`.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `is_test_unit` (a compile unit's `test`); `crates/breakbulk-instantiate/src/lib.rs`: the test view, `unit_name`, `remap_scope`.
- **Upstream.** cargo `0.100.0` `src/compiler/unit_dependencies.rs`: `State::deps` (non-transitive dependencies only for test and example targets or a test mode); `src/compiler/mod.rs`: `build_base_args` (`--crate-type` only outside a test mode, `--test` only with `unit.target.harness()`). Checked for this page.
- **Holds for.** 1.99.
- **Pinned by.** `repository-test-only` (an integration test without the harness and an example read `tests/`); `repository-test-only-variants` (the same in a clippy variant, which checks no bench, and a bench without the harness reads a `test.sourceScope` path in the bench variant).
- **If it changes.** A test unit gets the normal view and fails to find its crate root or a fixture, with the hint at `sources.testsDir`; these checks fail.

### T16. Rustc wrappers and the files beside a crate

- **Assumption.** With `RUSTC_WRAPPER` set, Cargo starts `wrapper [workspace-wrapper] rustc …` for every rustc invocation, its own queries included, and gives build-script runs `RUSTC_WRAPPER`. rustc records a crate it finds in a `-L dependency=` directory under the path it found it by, the symlink in the unit's dependency directory: it resolves symlinks only to skip a crate it has already seen. A rustc driver that looks for a file beside a dependency's crate file can therefore look in either place: Verus looks beside each `--extern` path with symlinks resolved, which is the dependency's own output, and beside each other crate's `used_crate_source` path, which is the link.
- **Where.** `crates/breakbulk-shim/src/main.rs`: `wrapper_mode`; `crates/breakbulk-plan/src/trace.rs`: `run`; `graph.rs`: `filter_env`; `crates/breakbulk-unit/src/compile.rs`: `collect_outputs` (`OutputInto::Beside`), `link_deps`.
- **Upstream.** cargo master `a76ac16`: `src/util/rustc.rs` (`Rustc::new` runs `-vV` through both wrappers; `process`, `workspace_process`), `src/compiler/build_context/target_info.rs` (the target queries through `workspace_process`), `src/compiler/custom_build.rs`, `build_work` (`RUSTC_WRAPPER` for build scripts); rustc_metadata `locator.rs`, `find_library_crate` (1.99.0, 1.100.0: the canonical path only for `seen_paths`, the original path kept); verus `source/rust_verify/src/cargo_verus.rs` (`handle_externs`, `handle_transitive_imports`) and `verifier.rs` (the `.vir` written at the metadata output's path).
- **Holds for.** 1.99; verus main as of November 2026.
- **Pinned by.** `products-variants-driver` (a toy driver as rustc wrapper and as workspace wrapper; a dependent reads its dependencies' side files beside each `--extern`'s real path and beside every crate file's link in its dependency directory, a build-script run gets the wrapper). Rust: `compile::tests::side_files_go_beside_their_crate_file`, `compile::tests::deps_directory_links_side_files` (unit).
- **If it changes.** A wrapper misses the crates or queries Cargo would give it, and units differ from what Cargo runs; or a driver looks for its files somewhere breakbulk does not put them, and the dependent unit fails; `products-variants-driver` fails.

### T17. `cargo doc`'s rustdoc commands

- **Assumption.** `cargo doc` runs one `rustdoc` per documented crate and names its output folder as `-o <dir>`, two arguments. A proc macro is a host unit and is documented into the host's folder (`<target>/doc`), the other crates into the target's. rustdoc reads its dependencies' metadata from check-mode compiles, not from their docs, so the doc plan's compile units are a check variant's. rustdoc links to another crate's items only when that crate's folder is already in the output folder, so a crate must be documented after the crates it reads; `cargo doc` orders them so, except under `--no-deps`, where it leaves members unordered.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `Builder::doc` (`-o`, `platform_of`), `without_output_dir`, `doc_order`; `trace.rs`: `runs_wrappers` (the doc plan's trace runs no variant wrapper).
- **Upstream.** cargo `0.100.0` `src/compiler/mod.rs`, `prepare_rustdoc` (`rustdoc.arg("-o").arg(&doc_dir)`); `src/compiler/build_runner/compilation_files.rs`, `output_dir` (a doc unit's folder is the `doc` of `layout(unit.kind)`); `src/compiler/unit_dependencies.rs`, `compute_deps_doc` (each dependency's library in `check_or_build_mode`, check mode for a normal library; its doc unit only when the command wants dependencies' docs). rustdoc 1.99.0 (`b940084`) `src/librustdoc/clean/types.rs`, `ExternalCrate::location` (`Local` only when `<output>/<crate>` is a directory before rendering starts). Checked for this page.
- **Holds for.** 1.99.
- **Pinned by.** `products-docs`: the docs of the `docs` fixture (members that link to each other, a proc macro, a trait implemented in another crate, a registry dependency, a build script's cfg and env) are byte-identical to plain `cargo doc`'s, with and without `--no-deps`, and every unit of the doc plan is shared with the check variant's build plan. Every doc plan fails when a traced rustdoc has no `-o`.
- **If it changes.** A doc plan without `-o` fails planning loudly. A proc macro's docs in another folder, or a crate documented before what it links to, give other files or broken links; `products-docs` fails.

### T18. Clippy's `cargo` lint group runs `cargo metadata`

- **Assumption.** For each crate, clippy runs `$CARGO metadata --format-version 1 --no-deps` in the compile's working directory when any of `cargo_common_metadata`, `negative_feature_names`, `redundant_feature_names` and `wildcard_dependencies` is not allowed for the crate, and `$CARGO metadata --format-version 1` when `multiple_crate_versions` is not; it runs `cargo` from `PATH` when `CARGO` is unset. It reads only the JSON on standard output, and none of the paths in it. When the command fails, it reports `could not read cargo metadata: …` as each of those lints, at the lint's level. Cargo passes a `[lints]` table to rustc ordered by priority, then by name descending, so at equal priority the `cargo` group comes after its lints and wins; clippy's own arguments come after Cargo's.
- **Where.** `lib/variants.nix`: `clippyRunsCargoMetadata`, `clippy` (the preset's `wrapperConfig.cargoMetadata`); `lib/plan.nix`: `mkMetadataCargo`; `lib/workspace.nix`: `wrapperCargo`; `crates/breakbulk-instantiate/src/lib.rs`: `wrapper_env` (`CARGO`); `crates/breakbulk-unit/src/compile.rs`: `cargo_metadata_hint`.
- **Upstream.** clippy master as of December 2026, `clippy_lints/src/cargo/mod.rs` (`Cargo::check_crate`: `MetadataCommand::new().no_deps().exec()` for `NO_DEPS_LINTS`, `MetadataCommand::new().exec()` for `WITH_DEPS_LINTS`, `span_lint` of the error otherwise), `common_metadata.rs`, `feature_name.rs`, `wildcard_dependencies.rs`, `multiple_crate_versions.rs` (names, versions, features, metadata fields, dependency requirements and the resolve; no paths); cargo_metadata 0.23.0 `src/lib.rs` (`MetadataCommand::cargo_command`: `$CARGO` else `cargo`, then `metadata --format-version 1` and `--no-deps`; `exec`: the first stdout line that starts with `{`); cargo master `src/workspace/parser/mod.rs` (`lints_to_rustflags`: sorted by `(priority, Reverse(name))`). Checked for this page.
- **Holds for.** 1.99.
- **Pinned by.** `products-variants-clippy-cargo-group`: a member whose `[workspace.lints]` deny the group fails naming another member's missing description, and a member that denies the dependency graph's lints passes, both as under plain `cargo clippy`; without `cargoMetadata` the member fails with the hint; the lint and argument orders. Rust: `compile::tests::cargo_metadata_failure_names_the_option`, `tests::wrapper_units_get_the_metadata_cargo` (instantiate).
- **If it changes.** Clippy asking Cargo with other arguments reaches the real `cargo`, which cannot load the workspace from the unit's view: the unit reports `could not read cargo metadata`, with the hint, and `products-variants-clippy-cargo-group` fails.

### T19. What Cargo learns about its host

- **Assumption.** Cargo learns its host triple only from the `host:` line of `rustc -vV`, sent through the wrapper; everything else it asks rustc about the host is a `--print` query without `--target`; and rustc given `--target <host>` answers those queries, and a host compile's `--print=file-names`, as rustc built for that host does. Of what Cargo hashes into `-C metadata`, only the workspace wrapper's path depends on where it runs, besides `-vV`: it hashes the path as given, with std's `Hash for Path`, whose result depends on the pointer width. So a plan made on another system of the same operating system and pointer width, with rustc answering as the units' host and the toolchain's store paths replaced, is the plan the units' system makes.
- **Where.** `crates/breakbulk-shim/src/host.rs` (`query`, `with_target`, `rewrite_version`), `compile.rs` (`file_names`); `crates/breakbulk-plan/src/trace.rs` (`run`: `--host`, `RUSTC_WORKSPACE_WRAPPER` as the units' path), `spec.rs` (`prepare_for`), `store_paths.rs`; `lib/planning.nix` (`elsewhere`, `forPlan`).
- **Upstream.** cargo `0.100.0` and master (December 2026): `src/util/rustc.rs` `Rustc::new` (`-vV` through `wrapped(workspace_wrapper).wrapped(wrapper)`, `extract("host: ")`); `src/compiler/build_context/target_info.rs` `TargetInfo::new` (`kind.add_target_arg`, a `--target` for `CompileKind::Target` only, on the `--print=file-names … --print=cfg` probe, its `crate_type_process` copy and the `-Zbuild-std` `--print=target-spec-json`; `sysroot_target_libdir` from `rustc.host`), `RustcTargetData::new` (the host's config by `rustc.host`); `src/compiler/custom_build.rs` (`HOST`); `src/compiler/build_runner/compilation_files.rs` `compute_metadata` (`unit.kind.fingerprint_hash()`, a custom target by its spec's contents; `hash_rustc_version`; the workspace wrapper's `path.hash` for members); the other `rustc.process()` uses (`cargo rustc --print`, `--print target-list`, `--explain`) are not traced. std `library/std/src/path.rs` (`impl Hash for Path`: `chunk_bits.rotate_right(2)` on a `usize`). Checked for this page; planning i686-linux units on x86_64-linux gave other `-C metadata` for a clippy variant's members, and the same with the units' 32-bit cargo.
- **Holds for.** nixpkgs' 1.99 and rust-overlay's 1.95, x86_64-linux planning aarch64-linux units.
- **Pinned by.** `planning-elsewhere` (the plans name the units' host and toolchain only; build-script runs get the units' `HOST` and `CARGO_CFG_*`); `nix run .#test-planning-system` compares the plans with those made on aarch64-linux byte for byte (not a flake check: it needs binfmt or a builder). Rust: `host::tests::host_probes_get_a_target`, `host::tests::version_host_line` (shim), `store_paths::tests::strings_and_keys` (plan).
- **If it changes.** A host fact Cargo learns another way is the planning machine's: `planning-elsewhere` fails when it shows in a run's `HOST` or `CARGO_CFG_*`, and the comparison fails on any other plan difference; planning on the units' own system is unaffected.

## Sentinels and the placement of build-script output

### S1. Sentinel placement and shapes

- **Assumption.** Cargo places each sentinel directive where it would place that kind of real output, in the shapes and on the units listed in the sentinel table ("Sentinel directives" in [implementation.md](https://github.com/schlarpc/breakbulk/blob/main/docs/implementation.md#sentinel-directives)): `rustc-cfg`, `rustc-check-cfg` and `rustc-env` on every compile of the package and its `rustdoc --test`; `rustc-link-lib` on the lib (or the other targets when there is no lib); search paths on the package and its same-platform dependents; each `rustc-link-arg*` kind on its targets.
- **Where.** `crates/breakbulk-shim/src/stub.rs`: `sentinels`, `line`; `crates/breakbulk-plan/src/sentinel.rs`: `parse_pair`, `env_sentinel`, `dep_sentinel`, `dylib_sentinel`; `graph.rs`: `convert_args`, `convert_env`; `crates/breakbulk-unit/src/splice.rs`: `wrap`.
- **Upstream.** cargo `src/compiler/mod.rs`: `add_native_deps`, `add_custom_flags`, `pass_l_flag`; `src/compiler/custom_build.rs`: `BuildOutput::parse`; spike A, wrapping table.
- **Holds for.** The window (identical on all four).
- **Pinned by.** `plan-directives-golden`, `plan-directives-golden-test`, `plan-directives-golden-1_95`, `-1_95-test`, `-1_97`, `-1_97-test`, `-nightly`, `-nightly-test`; `differential`, `differential-1_95`, `differential-1_97`, `differential-nightly`. Rust: `sentinel::tests::shapes`, `splice::tests::wrapping_table`.
- **If it changes.** A sentinel in an unexpected shape fails the plan, naming the Cargo version, kind and arguments; a changed reach shows as an argv difference in the goldens.

### S2. Sentinels change no unit identity

- **Assumption.** Printing sentinels instead of real values leaves every compile's `-C metadata` and every run's `OUT_DIR` hash unchanged.
- **Where.** `crates/breakbulk-plan/src/graph.rs` (unit keys are those hashes).
- **Upstream.** Spike A (32 of 32 builds).
- **Holds for.** The window.
- **Pinned by.** `differential*` (units matched by `-C metadata` and run hash, so equal unit sets show it).
- **If it changes.** Plan units would not match real Cargo's; the differential checks fail.

### S3. Link-arg kinds Cargo accepts per package

- **Assumption.** Cargo rejects `rustc-link-arg-bins`, `-bin=NAME`, `-tests`, `-examples` and `-benches` when the package has no such target; it accepts `rustc-link-arg-cdylib` without a cdylib (with a warning) and passes it to the cdylibs of dependent packages; `rustc-link-arg` reaches every compile of the package, rlibs, lib test harness, proc macros and `rustdoc --test` included.
- **Where.** `crates/breakbulk-shim/src/stub.rs`: `sentinels`; `crates/breakbulk-unit/src/directives.rs`: `parse`.
- **Upstream.** cargo `0.100.0` `src/compiler/custom_build.rs`, `BuildOutput::parse`; `src/compiler/mod.rs`, `add_native_deps` (rust-lang/cargo#9562).
- **Holds for.** The window.
- **Pinned by.** `differential*` (random cdylibs and link args). Rust: `directives::tests::link_arg_target_validation`, `directives::tests::cdylib_link_arg_both_spellings_and_warning`, `stub::tests::sentinel_set`.
- **If it changes.** A stub sentinel Cargo rejects fails tracing loudly; a reach change shows in the differential checks.

### S4. Search-path order

- **Assumption.** For one compile, Cargo collects every linked run's search paths in dependency order, then stable-sorts them: paths inside the printing run's own `OUT_DIR` first, all others after; search paths from `links` overrides always count as outside.
- **Where.** `crates/breakbulk-shim/src/stub.rs` (two sentinels per run); `crates/breakbulk-unit/src/directives.rs`: `LibraryPath::new`, `is_inside`; `splice.rs`: search-path expansion.
- **Upstream.** cargo `src/compiler/mod.rs`, `add_native_deps`; `src/compiler/custom_build.rs`, `LibraryPath::new`; `src/context/target.rs`, `parse_links_overrides` (`0.100.0`; checked for this page); spike A, surprise S2.
- **Holds for.** The window.
- **Pinned by.** `differential*`, with a negative control (no ordering by class) that must find differences; `plan-directives-golden*`. Rust: `splice::tests::link_search_expands_each_class_where_cargo_put_it`, `directives::tests::link_search_classification`.
- **If it changes.** `-L` order differs from Cargo's, which can change which library links; the differential checks fail.

### S5. Link arguments are one list per run

- **Assumption.** All `rustc-link-arg*` kinds of one run share one list in printed order, and a unit gets the ones whose kind applies to it, adjacent.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `convert_args` (one splice per run, `kinds`); `crates/breakbulk-unit/src/splice.rs`.
- **Upstream.** cargo `src/compiler/custom_build.rs`, `BuildOutput::linker_args`; spike A, surprise S3.
- **Holds for.** The window.
- **Pinned by.** `differential*`; `plan-directives-golden*`. Rust: `splice::tests::link_args_keep_printed_order_across_kinds`.
- **If it changes.** Link arguments are reordered, or the planner fails on non-adjacent sentinels.

### S6. Doctest search paths

- **Assumption.** `rustdoc --test` gets one `-L` per entry of a set of every run's search paths in the invocation (both platforms, both classes) and every `links` override's, sorted by path component and without duplicates, and no `-l`. A unit is linked against the search paths of the build scripts in its own closure only, so breakbulk keeps, of the traced runs, those of the doctest's platform in its closure.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `doctest_native_block`, `convert_args` (`searchPathsOf`); `crates/breakbulk-format/src/doctest.rs`: `closure_runs`; `crates/breakbulk-unit/src/splice.rs`: `search_paths`.
- **Upstream.** cargo `src/ops/cargo_test.rs`, `run_doc_tests`; `Compilation::native_dirs`, a `BTreeSet<PathBuf>`; `src/compiler/mod.rs`, `add_native_deps` (`-L` from `build_scripts.to_link`); `src/compiler/custom_build.rs`, `build_map` (`to_link`: the unit's own package's scripts and those of its linkable dependencies, transitively; proc macros' and build dependencies' go to `plugins`); spike A, surprise S8.
- **Holds for.** The window.
- **Pinned by.** `differential*` (doctest argv rebuilt with `breakbulk-unit`'s code from the traced runs and compared; the rendered list names only traced runs). Rust: `doctest::tests::search_paths_sort_by_component_and_dedup`, `tests::doctests_keep_only_their_closures_runs`.
- **If it changes.** Doctest `-L` lists differ from Cargo's; the differential checks fail.

### S7. `DEP_*` metadata

- **Assumption.** A run's `metadata` reaches only the runs of packages that depend on its package directly as a normal dependency, as `DEP_<LINKS>_<KEY>` with the key uppercased and `-` mapped to `_`.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `run_unit` (`metadataFrom`); `crates/breakbulk-unit/src/directives.rs`: `envify`, `metadata_env`.
- **Upstream.** cargo `src/compiler/custom_build.rs`, `build_work`; `src/compiler/mod.rs`, `envify`; spike A.
- **Holds for.** The window.
- **Pinned by.** `differential*`; `plan-directives` (a `links` chain). Rust: `directives::tests::envify_and_metadata_env`.
- **If it changes.** A dependent's build script reads the wrong or no metadata.

### S8. `links` overrides

- **Assumption.** For a `[target.<triple>.<links>]` override in config, Cargo compiles and runs no build script, passes the override's flags itself, gives dependents its `DEP_*` values, and still sets `OUT_DIR` on the package's compiles to a directory that does not exist (classic layout) or is empty (new layout).
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `rewrite_env` (`OVERRIDDEN_OUT_DIR`), `convert_args` (override `-L` literals in doctests).
- **Upstream.** cargo `0.100.0` `src/compiler/custom_build.rs`, `prepare` (skips `build_work`, which creates `OUT_DIR`); `src/compiler/mod.rs`, `build_base_args`; spike A.
- **Holds for.** The window.
- **Pinned by.** `differential*` (`gen.py` sometimes overrides a `links` package).
- **If it changes.** An unexpected scratch path fails the plan; a changed placement shows in the differential checks.

### S9. Directive values

- **Assumption.** Cargo 1.99's handling of valid build-script output holds across the window: `rustc-flags` splits on whitespace into `-l` and `-L` and joins those lists in printed order; `rustc-env` splits on the first `=`; in `cargo:` syntax any unreserved key is metadata; duplicates stay in printed order; `cargo::` needs `rust-version` 1.77; values are not trimmed.
- **Where.** `crates/breakbulk-unit/src/directives.rs`: `parse`, `parse_rustc_flags`, `parse_rustc_env`, `RESERVED_PREFIXES`; `crates/breakbulk-shim/src/stub.rs`: `needs_old_syntax`.
- **Upstream.** cargo `0.100.0` `src/compiler/custom_build.rs`: `BuildOutput::parse`, `parse_rustc_flags`, `parse_rustc_env`, `check_minimum_supported_rust_version_for_new_syntax`.
- **Holds for.** The window.
- **Pinned by.** `differential*` (random values of every kind, duplicates, both syntaxes); `plan-directives` (`oldsyn`, `rust-version = "1.70"`). Rust: `directives::tests::*`.
- **If it changes.** Units get other values than Cargo would give them; the differential checks fail.

### S10. Directive errors and warnings

- **Assumption.** Cargo 1.99's error paths hold across the window: an unknown `cargo::` key, or a `cargo::` line without `=`, is an error; `rustc-env=RUSTC_BOOTSTRAP=…` is an error whose help names the library's crate name (a warning when nightly features are allowed, or Cargo's own `RUSTC_BOOTSTRAP` lists that name); `rustc-env` without a value is an error; `rustc-flags` with anything but `-l`/`-L`, or a flag without a value, is an error; `rustc-link-arg-bin` naming no bin and `rustc-link-arg-bins`/`-examples` without such a target are errors; `rustc-link-arg-cdylib` without a cdylib is a warning; `cargo::error=` fails the run with Cargo's streaming rules (leading whitespace, `\r\n`, invalid UTF-8); `cargo::` needs `rust-version` 1.77 or later. Cargo prints a rejected directive's message alone, and before "build script logged errors" or an unsuccessful exit, the `warning` and `error` lines it collected while the script ran.
- **Where.** `crates/breakbulk-unit/src/directives.rs`: `parse`, `streamed_log_messages`; `crates/breakbulk-unit/src/run.rs`: `judge`; `crates/breakbulk-plan/src/graph.rs`: `run_unit` (`nightly_features_allowed`, which `crates/breakbulk-plan/src/trace.rs`'s `nightly_features_allowed` asks of the traced cargo, [L10](#l10-toolchain-capabilities-from-versions-and-probes)).
- **Upstream.** cargo `0.100.0` `src/compiler/custom_build.rs`: `BuildOutput::parse`, the `exec_with_streaming` callback in `build_work`; rust-lang/cargo#7088.
- **Holds for.** The window.
- **Pinned by.** `differential-errors`, `differential-errors-1_95`, `differential-errors-1_97`, `differential-errors-nightly` (`tests/differential/errors.nix`: real `cargo build` and `breakbulk-unit` on one build script per case, `tests/fixtures/directive-errors`; outcome and messages compared). Rust: `directives::tests::new_syntax_unknown_key_is_error`, `rustc_bootstrap`, `rustc_flags_splitting`, `link_arg_target_validation`, `streaming_errors_match_cargo`, `msrv_gate`; `run::tests::failures_print_streamed_messages_first`.
- **If it changes.** A unit fails where `cargo build` succeeds, or the other way round; the checks fail.

### S11. Dynamic-library paths

- **Assumption.** Cargo sets the build machine's dynamic-library variable: on a compile, the search paths of its host plugin dependencies' runs (proc macros, build dependencies with build scripts), appended after the inherited value; on a run, those of its build dependencies' runs; on a test process, those of every run of the test's platform; on `rustdoc --test`, those of every host run, sorted, before the inherited value; build scripts also get the sysroot's library directory. It keeps only paths lexically inside the platform's artifact directory; breakbulk keeps paths inside the printing run's `out` or a `DEP_*` upstream's `out` instead. For a test process and a doctest, breakbulk takes only the runs in the unit's closure (see [S6](#s6-doctest-search-paths)).
- **Where.** `crates/breakbulk-unit/src/directives.rs`: `LibraryPath::for_dylib_path`; `splice.rs`: `expand_dylib_path`, `prepend_dylib_path`; `crates/breakbulk-plan/src/graph.rs`: `dylib_path`; `lib/test-runs.nix`: `dylibJq`; `lib/workspace.nix`: `unitTools` (`rustc-sysroot`).
- **Upstream.** cargo `0.100.0` `src/compiler/mod.rs`: `add_plugin_deps`, `filter_dynamic_search_path`; `src/compiler/compilation.rs`: `fill_env`; [research-coverage-and-libpath.md](https://github.com/schlarpc/breakbulk/blob/spikes-archive/docs/spikes/research-coverage-and-libpath.md) section 2 (and a survey of 1207 crates for the substitute rule).
- **Holds for.** The window.
- **Pinned by.** `differential*` (env compared); `test-runs-dylib-rule`; `test-runs-test-control`; `test-runs-test-control-stable-dylibs`. Rust: `splice::tests::dylib_paths_append_like_add_plugin_deps`.
- **If it changes.** A proc macro, build script or test cannot load a library its build script built.

### S12. Cargo appends its own dynamic-library path

- **Assumption.** Cargo appends its own process's dynamic-library path to every value it sets (or uses it alone when it already starts with the paths), so a wrapped cargo (rust-overlay's exports `LD_LIBRARY_PATH` for libsecret) puts the planner's environment into recorded processes.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `dylib_path` (drops the inherited value).
- **Upstream.** cargo `0.97.0` `src/cargo/core/compiler/compilation.rs`, `fill_env` (`search_path.extend(paths::dylib_path())`); `src/cargo/core/compiler/mod.rs`, `add_plugin_deps`.
- **Holds for.** 1.96 by source, 1.99 by check.
- **Pinned by.** `plan-inherited-dylib-path`.
- **If it changes.** If Cargo stopped appending it, nothing breaks; if it put it elsewhere, the plan names a planner path and validation fails loudly.

## Build directory and unit identity

### U1. The classic build-directory layout

- **Assumption.** Up to 1.99, compile outputs go to `<target>/[<triple>/]<profile>/deps/`, each run to `build/<pkg>-<hash>/out`, and every compile gets one `-L dependency=<deps>`.
- **Where.** `crates/breakbulk-plan/src/rewrite.rs`: `Rewriter::path` (outputs are looked up from the shim's records, not parsed); `crates/breakbulk-shim/src/stub.rs`: `run_tag`; `crates/breakbulk-plan/src/golden.rs`.
- **Upstream.** cargo `src/compiler/layout.rs`, `src/compiler/build_runner/compilation_files.rs`; spike A.
- **Holds for.** 1.95, 1.97, 1.99.
- **Pinned by.** `plan-walking-skeleton-golden`, `plan-directives-golden`, `plan-*-golden-1_95`, `plan-*-golden-1_97`; `differential`, `differential-1_95`, `differential-1_97`.
- **If it changes.** A path that is no known output or `OUT_DIR` fails the plan loudly.

### U2. The new build-directory layout

- **Assumption.** Nightly Cargo (1.101) uses a new layout by default (opt-out `__CARGO_TEMPORARY_BUILD_DIR_NEW_LAYOUT_OPT_OUT=1`): `build/<pkg>/<hash>/{out,fingerprint,run}`, compile outputs in the unit's `out`, no `deps/`, one `-L dependency=` per dependency, build scripts at `…/out/build_script_build`, and no `-C extra-filename` for bins, dylibs, cdylibs and build scripts.
- **Where.** As U1; `golden.rs` (`-L dependency=` of unit directories).
- **Upstream.** cargo `3c747ea3e` `src/workspace/features.rs` (`build_dir_new_layout`), `src/compiler/build_runner/compilation_files.rs`; spike A, surprise S5.
- **Holds for.** Nightly 1.101 (2026-11).
- **Pinned by.** `plan-walking-skeleton-golden-nightly`, `-nightly-test`, `plan-directives-golden-nightly`, `-nightly-test`, `plan-walking-skeleton-nightly`, `plan-directives-nightly`, `differential-nightly`, `git-multi-workspace-golden-nightly`.
- **If it changes.** As U1. A third layout would fail loudly the same way.

### U3. Platform from the output location

- **Assumption.** With `--target` always given, host units write under `<target>/<profile>/` and target units under `<target>/<triple>/<profile>/`, in both layouts, also when host and target are the same triple.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `platform_of`; `rewrite.rs`: `Rewriter::path`.
- **Upstream.** cargo `src/compiler/build_runner/compilation_files.rs`; spike A ("Platform is read from the output location").
- **Holds for.** The window.
- **Pinned by.** `plan-build-dep-leak` (every splice of a target unit names a target run); `same-triple-eval`, `same-triple-build-script`.
- **If it changes.** Host and target settings mix; `plan-build-dep-leak` and the same-triple checks fail.

### U4. `-C metadata` identifies a compile within a plan

- **Assumption.** Cargo passes `-C metadata=<hash>` to every compile, unique within one invocation, derived from its stable unit identity; it leaves rustflags out (they go only into `-C extra-filename`), so two variants that differ only in rustflags share it.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `compile_rec` (fails without it), `Builder::new` (fails on duplicates); keys are per plan, and `explainSharing` compares argv and env, not hashes.
- **Upstream.** cargo `src/compiler/build_runner/compilation_files.rs`, `compute_metadata`; spike A, surprise S13.
- **Holds for.** The window.
- **Pinned by.** Every plan check (a missing or repeated key fails); `products-variants` (build and coverage share no target unit). Including rustflags in the hash would be harmless: keys are per plan already.
- **If it changes.** Planning fails loudly naming the compile.

### U5. What goes into a unit's identity

- **Assumption.** A profile's settings, not its name, go into `-C metadata` (`release`, `bench` and a profile that only inherits `release` give the same units); the incremental setting (`CARGO_INCREMENTAL`, `profile.*.incremental`) goes in, while the `-C incremental=<dir>` argument does not affect it.
- **Where.** `crates/breakbulk-plan/src/trace.rs`: `command` (clears the environment, so no `CARGO_INCREMENTAL`); `graph.rs`: `convert_args` (strips `-C incremental=`); `lib/devshell.nix` (warns about `CARGO_INCREMENTAL`).
- **Upstream.** cargo `0.100.0` `src/workspace/profiles.rs`, `Profile::comparable` (leaves out `name`; includes `incremental`; checked for this page); spike A, surprises S12 and D2.
- **Holds for.** The window.
- **Pinned by.** `products-variants` (every unit shared between `release` and a custom profile inheriting it); `products-benches`; `plan-walking-skeleton-golden` (dev profile: the real build's `-C incremental` is ignored and every `-C metadata` matches); `repository-devshell` (the warning). Cargo no longer hashing the incremental setting would be harmless.
- **If it changes.** Profiles stop sharing units, or the plan's `-C metadata` differs from a local build's; the checks above fail.

### U6. Arguments that name Cargo's directories

- **Assumption.** `--out-dir`, `-L dependency=` and `-C incremental=` are the only arguments that name Cargo's shared target directory; breakbulk drops them and passes its own.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `convert_args`; `crates/breakbulk-unit/src/compile.rs`: `check_args` (rejects them).
- **Upstream.** Spike A; the golden comparator strips the same set.
- **Holds for.** The window.
- **Pinned by.** Every golden check; plan validation (`invariant 3`: no literal may name the scratch directory). Rust: `compile::tests::rejects_target_directory_arguments`, `tests::invariant_3_forbidden_literals` (format).
- **If it changes.** Another argument naming the target directory fails validation loudly.

### U7. Path crates inside and outside the workspace root

- **Assumption.** Without trim-paths, Cargo hashes a path crate inside the workspace root by its relative path and one outside by its absolute path, and a selected member differs from the same crate as a dependency only by `CARGO_PRIMARY_PACKAGE`.
- **Where.** `crates/breakbulk-plan/src/trace.rs`: `check_location` (fixed skeleton location); `lib/plan.nix` (`/build/skeleton`).
- **Upstream.** cargo `src/workspace/source_id.rs`, `SourceId::stable_hash`; spike A.
- **Holds for.** The window.
- **Pinned by.** `repository-multi-ws-sharing`; `products-trim-paths` (stable 1.99 refuses to plan at another location).
- **If it changes.** Units stop being shared between workspaces; `repository-multi-ws-sharing` fails.

### U8. Uplifted bins

- **Assumption.** `CARGO_BIN_EXE_<name>` names the bin's uplifted copy, `<artifact dir>/<name><exe suffix>`, and only bins of the test's own package. Cargo uplifts a bin, and an example (to `examples/`), built as itself rather than as a test, under its target name with rustc's executable suffix; rustc writes it as `<crate name><-C extra-filename><exe suffix>`. A bin unit stores its file under the uplifted name.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `Builder::uplift`, `register_uplifted_bins`; `rewrite.rs`: `uplifted_bins`, `Rewriter::path`; `crates/breakbulk-unit/src/compile.rs`: `collect_outputs` (a `file` output rule's `as`, from the plan's `uplifted`).
- **Upstream.** cargo `0.100.0` `src/compiler/artifact.rs`, `get_env` (`bin_link_for_target`, `unit.pkg.manifest().targets()`); `src/compiler/build_runner/compilation_files.rs`, `uplift_to`; `src/compiler/build_context/target_info.rs`, `FileType::output_filename` and `uplift_filename` (a bin keeps its hyphens). rustc `compiler/rustc_session/src/output.rs`, `filename_for_input` (`CrateType::Executable`). Checked for this page.
- **Holds for.** 1.99.
- **Pinned by.** `test-runs-test-control-bin-exe` (the file name, `argv[0]` and `current_exe()` of `ctl-extra`, whose crate name is `ctl_extra`); `test-runs-test-control` (the same from the integration test); `loose-ends-names` (two packages with a bin of the same name). Rust: `rewrite::tests::uplifted_bin_of_the_owners_package`, `compile::tests::uplifted_bin_is_stored_under_its_cargo_name`, `golden::tests::bin_exe_compared_by_file_name`.
- **If it changes.** A path that is no unit's output fails planning loudly; rustc names that do not end in the traits' executable suffix fail planning; a different uplifted name fails the fixture's name assertions.

### U9. `-Zembed-metadata=no` on nightly

- **Assumption.** When both Cargo and rustc are nightly, Cargo passes `-Zembed-metadata=no` to libraries that benefit, so their rlibs carry no metadata, and gives dependents both `--extern name=lib….rlib` and `--extern name=lib….rmeta`.
- **Where.** `crates/breakbulk-format/src/deps.rs`: `embeds_no_metadata`, `Graph::unit_deps` (linking units then take every `rmeta` below them).
- **Upstream.** cargo `src/compiler/build_context/target_info.rs`, `should_embed_metadata` ("Enable -Zembed-metadata=no by default if both cargo and rustc are nightly"; checked for this page in a 0.102 tree; stable `0.100.0` defaults to embedding); spike A, surprise S10.
- **Holds for.** Nightly 1.101.
- **Pinned by.** `plan-walking-skeleton-nightly`, `plan-directives-nightly` (products link against metadata-free rlibs). Rust: `tests::manifests_reach_what_crate_deps_lists` (format).
- **If it changes.** If Cargo did it on stable too, links fail with missing metadata unless the flag is detected, which it is by argv, not by version.

### U10. `CARGO_TARGET_TMPDIR`

- **Assumption.** `CARGO_TARGET_TMPDIR` is compile-time env of integration tests and benches only, naming a directory inside Cargo's target directory that must be writable when the test runs.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `TARGET_TMPDIR` (the relative `target/tmp`), `rewrite_env`; `lib/test-runs.nix` `workdirScript` (a private working directory with it writable, for binaries that contain the string).
- **Upstream.** The Cargo book (environment variables for crates); cargo `src/compiler/mod.rs`.
- **Holds for.** The window.
- **Pinned by.** `test-runs-test-control` (the run, and a copy of the binary run in a scratch directory), `test-runs-test-control-app` (two runs of a test app at once), `test-runs-test-wrapper` (with a test wrapper). Checked by hand with the test-control fixture's `env` test run: it passes with `sandbox = false`.
- **If it changes.** A test that writes there fails.

### U11. What Cargo prepares around a build script's `OUT_DIR`

- **Assumption.** Before it runs build scripts, Cargo creates `<profile>/examples` in both layouts and `<profile>/deps` in the classic one, so a script that walks up from `OUT_DIR` finds them. In the new layout `examples` is the artifact directory's, which `cargo check` does not create; breakbulk creates it for every run, because Cargo's `check` and `build` share a run's directory (and breakbulk's check and build plans share the run). A classic unit directory is `<package>-<hash>`, a new-layout one the bare hash, so a `-` in its name tells the layouts apart. Cargo puts `<profile>` and `<profile>/deps` on a test's (and `cargo run`'s) dynamic-library path, after the build scripts' search paths. The profile directory in `OUT_DIR` is `debug` or `release` for `dev`, `test`, `release` and `bench`, the same as the run's `PROFILE`, and the profile's own name for a custom profile.
- **Where.** `crates/breakbulk-unit/src/run.rs`: `prepare_out_dir`, `files_outside`, `target_dirs`; `directives.rs`: `BuildOutput::target_dirs`; `lib/test-runs.nix` (a test's library path); `crates/breakbulk-plan/src/graph.rs`: `out_dir_rel` (the run's `OUT_DIR` with the profile directory named after `PROFILE`, so a custom profile that inherits `release` shares its runs with `release`).
- **Upstream.** cargo `0.100.0` `src/compiler/layout.rs`: `BuildDirLayout::prepare` (`deps`, `.fingerprint` and `examples` only in the classic layout; `incremental` and `build` always), `Layout::new` and `ArtifactDirLayout::prepare` (`<profile>/examples` of the artifact directory, for every command but `cargo check`); `src/compiler/build_runner/mod.rs`, `BuildRunner::prepare_units` (`must_take_artifact_dir_lock`); `src/compiler/compilation.rs`, `fill_env` (the native search paths, then `root_output`, then `deps_output`); `src/workspace/profiles.rs`, `predefined_dir_names`, `get_dir_name`; `src/compiler/custom_build.rs`, `build_work` (`PROFILE` from the profile's root). The same in cargo `3c747ea3e`. Checked for this page.
- **Holds for.** 1.99 (classic layout) and the new layout of nightly 1.101, by check; the `cargo check` exception by source.
- **Pinned by.** `plan-out-dir-walk` (nixpkgs' Cargo 1.99: a build script that walks up to `<target>/<profile>` writes there and into `deps/`, the files are listed as written outside `OUT_DIR`, `examples/` exists, and the test run finds both directories on its library path, as under `cargo test`); `plan-out-dir-walk-nightly` (nightly Cargo, new layout: the run has `<profile>/examples` and no `<profile>/deps`); `products-variants` (a custom profile that inherits `release` gives the same units as `release`, build-script runs included). Rust: `run::tests::out_dir_inside_a_copy_of_cargos_layout`, `run::tests::target_dirs_are_profile_and_deps_with_files`.
- **If it changes.** A script that walks up from `OUT_DIR` fails to find a directory, or a test fails to load a library its build script copied next to the binaries; `plan-out-dir-walk` fails. A different profile directory gives other run paths and remaps than Cargo's; `products-variants` and the goldens fail.

## Rustflags, linkers and config

### C1. One rustflags source

- **Assumption.** Cargo takes target rustflags from exactly one source, the first of `CARGO_ENCODED_RUSTFLAGS`, `RUSTFLAGS`, `target.<triple>` with every matching `target.'cfg(…)'`, and `build.rustflags`, and concatenates arrays only within one key.
- **Where.** `crates/breakbulk-plan/src/spec.rs`: `RustflagsKey::choose`, `ProjectConfig::effective`, `config_text`, `Prepared::apply` (confirms in the trace).
- **Upstream.** cargo `src/compiler/build_context/target_info.rs`, `extra_args`; spike A, surprise S14.
- **Holds for.** The window.
- **Pinned by.** `same-triple-build` (a project `[build] rustflags` plus the spec's); `loose-ends-devshell`. Rust: `spec::tests::key_choice`.
- **If it changes.** The spec's or the project's flags go missing; `Prepared::apply` fails planning naming them.

### C2. cfg rounds

- **Assumption.** Cargo computes target rustflags without `cfg(…)` keys, asks `rustc --print=cfg` with those flags, adds the matching `cfg(…)` keys, and repeats once more if that changed the flags, keeping the last query's flags; it drops `proc_macro` from the answer.
- **Where.** `crates/breakbulk-plan/src/spec.rs`: `ProjectConfig::effective`, `cfg_flags`, `target_cfg`, `CfgExpr` (see #30).
- **Upstream.** cargo `src/compiler/build_context/target_info.rs`, `TargetInfo::new`, `not_user_specific_cfg`.
- **Holds for.** 1.99.
- **Pinned by.** `loose-ends-cfg-rustflags` (a spec flag turning on a `target.'cfg(…)'` key; product equals local `cargo run`). Rust: `spec::tests::cfg_keys_see_the_rustflags`, `spec::tests::cfg_expressions`.
- **If it changes.** Spec flags land under a key Cargo then ignores; `Prepared::apply` fails planning.

### C3. `--target <host>` keeps rustflags off host units

- **Assumption.** With `--target` given, even the host triple, `[build]` and `[target.<host>]` rustflags reach target units only; build scripts, proc macros and host rlibs get none, and host runs get `CARGO_ENCODED_RUSTFLAGS=''`.
- **Where.** `crates/breakbulk-plan/src/trace.rs`: `selection_args` (always `--target`); the static and same-triple presets.
- **Upstream.** Spike A ("Does `--target <host>` keep rustflags off host units?").
- **Holds for.** The window.
- **Pinned by.** `same-triple-build-script`, `static-glibc-build-script`, `static-musl-x86_64-build-script` (build scripts stay dynamic); `plan-build-dep-leak`.
- **If it changes.** `+crt-static` reaches build scripts, which crash; the checks fail.

### C4. Linkers on every unit, and on same-triple host units

- **Assumption.** Cargo passes `-C linker=` to every compile, rlibs included; when host and target are the same triple, it gives host units (build scripts, proc macros, host rlibs) the target's linker and every run `RUSTC_LINKER=<target linker>` (`target-applies-to-host` defaults to true, and nightly's `-Zhost-config` still gives host rlibs the target linker).
- **Where.** `crates/breakbulk-plan/src/spec.rs`: `Prepared::apply` (checks one `-C linker` per target unit, rewrites host units' and runs'), `linker_args`.
- **Upstream.** cargo `0.100.0` `src/compiler/mod.rs`, `add_codegen_linker` (target linker unless `for_host() && !target_applies_to_host`; checked for this page); `build_context/target_info.rs`, `RustcTargetData::new`; spike A, surprise S15.
- **Holds for.** The window.
- **Pinned by.** `same-triple-eval`, `same-triple-build`, `same-triple-build-script`, `same-triple-test`; `linux-portable-glibc` (host units keep the host linker, asserted on the plan).
- **If it changes.** `Prepared::apply` fails planning naming the unit.

### C5. Cargo's environment configuration for the dev shell

- **Assumption.** `CARGO_TARGET_<TRIPLE>_<KEY>` (triple uppercased, `-` and `.` as `_`), `CARGO_BUILD_RUSTFLAGS`, `CARGO_BUILD_TARGET` and `CARGO_PROFILE_<P>_TRIM_PATHS` act as the matching `--config` keys; an environment list is split on whitespace and appended after the config files' list for the same key.
- **Where.** `crates/breakbulk-plan/src/spec.rs`: `target_env_var`, `Prepared::cargo_env`; `lib.rs`: `cargo_env`, `trim_paths_var`.
- **Upstream.** cargo `src/context/mod.rs`, `GlobalContext::get_cv_with_env` ("Lists are always merged"), `ConfigKey::as_env_key`.
- **Holds for.** 1.99; nightly 1.101 for trim-paths.
- **Pinned by.** `loose-ends-devshell` (a local build in the shell gives the plan's `-C metadata` values); `loose-ends-devshell-trim-paths`. Rust: `spec::tests::cargo_env_for_the_dev_shell`.
- **If it changes.** Local builds in the dev shell stop matching the plan; the checks fail.

### C6. Apple links from Linux

- **Assumption.** rustc calls a linker named `rust-lld` or `lld` on an Apple target as lld with `-flavor darwin` and nothing infers that flavor from the name `ld64.lld`; it passes `SDKROOT` as `-syslibroot` to such a linker; lld's Mach-O writer zeroes object modification times in the debug map unless `ZERO_AR_DATE=0`; cc-rs passes `-isysroot` only for Xcode's clang or a target other than macOS, so the preset's CFLAGS give it.
- **Where.** `lib/presets/linker.nix`: `rustLldLinker`, `ld64LldLinker`, `linkerFeatures`; `lib/presets/darwin.nix`.
- **Upstream.** rustc_target `spec/mod.rs`, `infer_linker_hints`; rustc_codegen_ssa `back/linker.rs`, `get_linker` (`Command::lld`), `back/link.rs`, `add_apple_sdk`, `get_apple_sdk_root` (1.99.1; checked for this page); lld `MachO/Driver.cpp`, `Config.h` (`zeroModTime = true`; LLVM 21.1.8); cc 1.11.1 `src/lib.rs`, `add_default_flags`, `apple_sdk_root_inner`.
- **Holds for.** rust-overlay 1.99.0 with LLD 23.1.1, nixpkgs' lld 23.1.3; SDK 14.4.
- **Pinned by.** `darwin-aarch64` (products link against the SDK, `with-c` compiles C against its headers, `framework` links CoreFoundation), `darwin-x86_64`, `darwin-eval` (the linker's path and kind).
- **If it changes.** rustc calls the linker as a C compiler and the link fails, or C code compiles for the build machine; the checks fail.

## trim-paths and path remapping

### P1. trim-paths availability and default

- **Assumption.** The `trim-paths` profile setting is stable from Cargo 1.101 (nightly 1.101 included) and a hard error before; its values are `none`, `object` and `all`, and its default is `none` for every profile, `release` included.
- **Where.** `lib/toolchain-facts.nix`: `capabilitySince.trimPaths`; `crates/breakbulk-plan/src/trim_paths.rs`: `decide`; `lib.rs`: `plan_with_cargo_env` (a Cargo that rejects the setting fails planning, and the error names `workspaces.<ws>.toolchain.facts.capabilities.trimPaths = false`).
- **Upstream.** cargo `3c747ea3e` `src/workspace/features.rs` (`stable, trim_paths, "1.101"`), `Profile::default_release`; cargo `TomlTrimPaths`; spike A, "trim-paths".
- **Holds for.** 1.95–1.99 (rejected), nightly 1.101.
- **Pinned by.** `products-trim-paths`, `loose-ends-devshell-trim-paths` (nightly sets it, 1.99 does not); `target-traits` (`testToolchainCapabilities`). A nightly 1.101 from before stabilization has the capability by its version but rejects the setting; it is outside the window and needs the override.
- **If it changes.** A stable release gaining it earlier is harmless (breakbulk keeps its own remaps); a default other than `none` would be detected in the trace (P2).

### P2. trim-paths detection and remap forms

- **Assumption.** Under trim-paths Cargo passes `--remap-path-scope=<scope>` and `--remap-path-prefix` pairs for the package (`<workspace root>=.`, `<package root>=/cargo/deps/<name>-<version>`, a `$CARGO_HOME` git checkout `=/cargo/git/<id>/<rev>`, a registry source `=/cargo/registry/<id>`), the build directory (`<build-dir>=/cargo/build-dir`, which user rustflags never produce) and the sysroot (`<sysroot>/lib/rustlib/src/rust=/rustc/<commit>`); rustc uses one remap when several match, so breakbulk adds none of its own.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `has_cargo_trim_paths`, `trace_trims_paths`, `convert_args` (expands the build-directory pair per `OUT_DIR`), `build_dir_remaps`, `trim_paths`; `golden.rs` (git and registry forms equal to the vendored form).
- **Upstream.** cargo `3c747ea3e` `src/compiler/trim_paths.rs`: `trim_paths_args`, `package_remap`, `git_checkout`, `build_dir_remap`, `sysroot_remap`; spike A.
- **Holds for.** Nightly 1.101.
- **Pinned by.** `products-trim-paths`; `git-multi-workspace-golden-nightly`. Rust: `graph::trim_tests::cargo_trim_paths_detected`, `golden::tests::trim_paths_forms`.
- **If it changes.** A new form leaves a scratch path in a plan (validation fails) or a remap Cargo applies that breakbulk does not expand; `products-trim-paths` fails on source references.

### P3. trim-paths hashes outside path crates without their path

- **Assumption.** Under trim-paths a path crate outside the workspace root is hashed without its absolute path.
- **Where.** `crates/breakbulk-plan/src/lib.rs`: `plan_with_cargo_env` (no location check when the trace trims paths).
- **Upstream.** cargo `src/workspace/source_id.rs`, `SourceId::stable_hash` ("not hashed at all"; c82e769); `compute_metadata`.
- **Holds for.** Nightly 1.101.
- **Pinned by.** `products-trim-paths` (one `-C metadata` in both workspaces and at two other skeleton locations).
- **If it changes.** The skeleton location would matter again; the check fails.

### P4. A `--config` profile setting replaces the project's

- **Assumption.** `--config profile.<p>.trim-paths=…` overrides the manifest's and config files' setting, so breakbulk passes it only when the project mentions `trim-paths` nowhere under `[profile]`, in the workspace root's `Cargo.toml` or in its Cargo config as Cargo merges it (included files and the variant's `cargoConfig` too, T6); a per-package override can turn it on for some packages only.
- **Where.** `crates/breakbulk-plan/src/trim_paths.rs`: `declared`, `in_table`, `decide`; `spec.rs`: `ProjectConfig::trim_paths_keys`; `trace.rs`: `with_trim_paths`; `graph.rs`: `Builder::trim_paths` (fails on a mix).
- **Upstream.** Cargo's config precedence; spike A ("Setting it by default").
- **Holds for.** Nightly 1.101.
- **Pinned by.** `products-trim-paths` (a workspace that sets it keeps its scope); `products-trim-paths-cc` (one package only fails planning); `repository-devshell-trim-paths-files`; `repository-trim-paths-included` (set in an included config file). Rust: `trim_paths::tests::*`.
- **If it changes.** The project's own setting would be lost or ignored; the checks fail.

### P5. trim-paths reaches build scripts and cc-rs

- **Assumption.** Under trim-paths Cargo gives build-script runs `CARGO_TRIM_PATHS_SCOPE` (on 1.101 always, `none` when off) and `CARGO_TRIM_PATHS_REMAP`, the same pairs `:`-separated, the build-directory pair included; cc-rs from 1.3.0 turns each pair into `-fmacro-prefix-map` and, for `object` or `all`, `-fdebug-prefix-map`.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `run_unit`, `without_build_dir_remap`, `TRIM_PATHS_REMAP_VAR`; `crates/breakbulk-format/src/render.rs` (the run's C prefix maps in Cargo's names).
- **Upstream.** cargo `src/compiler/custom_build.rs`; cc-rs `src/lib.rs`, `add_trim_paths_flags` (PR #1794; checked in 1.11.1).
- **Holds for.** Nightly 1.101 with cc-rs 1.11.1.
- **Pinned by.** `products-trim-paths-cc` (a C file's `__FILE__` and debug info read `./cfile/c/where.c`). Rust: `tests::run_prefix_maps_follow_cargo_under_trim_paths` (format).
- **If it changes.** C objects name source views or differ from a local build; the check fails.

### P6. `--remap-path-scope`

- **Assumption.** rustc takes `--remap-path-scope` from 1.95, and with `macro,diagnostics` it remaps panic locations, `file!()` and diagnostics but keeps real paths in debug info; a rustc without the option rejects it while parsing options, before acting on `--print`.
- **Where.** `lib/toolchain-facts.nix`: `capabilitySince.remapPathScope`, `probe`; `crates/breakbulk-instantiate` (scope per product kind); `crates/breakbulk-unit/src/compile.rs`.
- **Upstream.** rustc_driver_impl `lib.rs`, `handle_options`; rustc_session `config.rs`, `parse_remap_path_scope`; checked on rust-overlay 1.94.0 (rejects), 1.95.0, 1.99.0, nightly 1.101 and nixpkgs 1.99.0 (accept).
- **Holds for.** 1.95 to nightly 1.101.
- **Pinned by.** `target-traits` (`testToolchainCapabilities`: the probe agrees with the version table on 1.94 and 1.95); `products-source-paths`, `products-source-paths-dwp`, `products-debug-info`. Rust: `tests::shipped_remap_scope` (instantiate).
- **If it changes.** Shipped binaries keep source paths or lose debugger paths; the products checks fail.

### P7. rustc maps standard-library paths to rust-src

- **Assumption.** When the toolchain ships `rust-src`, rustc names the standard library's files by the local copy's path (`<sysroot>/lib/rustlib/src/rust/…`) instead of `/rustc/<commit-hash>/…`, and `rustc -vV` names the commit (`commit-hash:`), so remapping that copy back to `/rustc/<hash>` restores Cargo's paths.
- **Where.** `crates/breakbulk-plan/src/trace.rs`: `rust_src_remap`; plan header `remap.rustSrc`.
- **Upstream.** cargo `0.97.0` `core/compiler/mod.rs`, `sysroot_remap`; in a 0.102 tree, `src/compiler/trim_paths.rs` (trim-paths adds the same remap, and `/rustc/<version>` when rustc names no commit, where breakbulk adds none; checked for this page).
- **Holds for.** 1.99.
- **Pinned by.** `products-rust-src` (the product references no toolchain path).
- **If it changes.** Every product references the toolchain; the check fails.

## Unit execution and outputs

### X1. rustc's JSON diagnostics

- **Assumption.** With `--error-format=json`, rustc writes one JSON object per stderr line, diagnostics carry their text in `rendered`, artifact notifications have `"$message_type":"artifact"`, future-incompatibility reports have `future_incompat_report`, and the unused-dependency reports that `--json=unused-externs-silent` asks for have `"$message_type":"unused_extern"`. Nightly Cargo 1.101 asks for those on every compile, with `--force-warn=unused_crate_dependencies` so that rustc writes them; stable 1.99 asks only under `-Zcargo-lints`.
- **Where.** `crates/breakbulk-unit/src/diag.rs`: `classify`.
- **Upstream.** rustc's JSON output format (rustc book, "JSON Output"); rustc 1.99.0 `compiler/rustc_errors/src/json.rs` (`EmitTyped`, `emit_unused_externs`), `compiler/rustc_metadata/src/creader.rs`, `report_unused_deps` (a line only when the lint `unused_crate_dependencies` is not `allow`). cargo `3c747ea3e` `src/compiler/mod.rs`: `add_error_format_and_color` (`unused-externs-silent` always), `build_base_args` (`--force-warn=unused_crate_dependencies`); cargo `0.100.0` the same function (`unused-externs-silent` only with `cargo_lints`). Checked for this page.
- **Holds for.** 1.99 (nixpkgs' rustc); nightly 1.101 for `unused_extern`.
- **Pinned by.** `plan-diagnostics`: two compile units of the `diagnostics` fixture, run by hand with real rustc, log rustc's rendered warning (`unused variable`) and error (`E0308`) and no `{"$message_type"` line. `plan-diagnostics-nightly`: the same with nightly Cargo and rustc, whose units ask for `unused_extern` lines (the check fails if they stop asking). Rust: `diag::tests::*` check hand-written lines.
- **If it changes.** Build logs are raw JSON again; `plan-diagnostics` or `plan-diagnostics-nightly` fails.

### X2. Which debuginfo side files a link writes

- **Assumption.** On `*-windows-msvc` rustc passes `/DEBUG` to the linker for every linked crate whatever `-C debuginfo` and `-C strip` say, so a `.pdb` is always written (UEFI's MSVC-style link too); on an ELF target whose rustc spec supports split debuginfo (`supported-split-debuginfo`), with debuginfo on, `-C split-debuginfo=packed` writes one `.dwp` per linked output and `unpacked` one `.dwo` per object, for an rlib too (with `packed` an rlib keeps its DWARF objects inside); the last `-C debuginfo` wins and `-g` means full; Cargo passes `-C split-debuginfo` only with `-C debuginfo`, and tolerates the side files' absence during the trace. On an Apple target, with debuginfo on and `packed`, rustc runs `dsymutil` from `PATH` after the link, which writes a `<output>.dSYM` directory; Cargo passes `unpacked` there whenever debuginfo is on, which a later `-C split-debuginfo=packed` in the rustflags overrides.
- **Where.** `crates/breakbulk-plan/src/target_spec.rs`: `debuginfo` (which artifacts a target's spec implies); `crates/breakbulk-format/src/plan.rs`: `writes_debuginfo_side_files`, `DebugArtifactWhen`; `lib/target-traits.nix`: `debugArtifacts` (install's side-file globs); `crates/breakbulk-format/src/render.rs`: `output_rules`; `crates/breakbulk-unit/src/compile.rs`: `collect_outputs`.
- **Upstream.** rustc_codegen_ssa `back/linker.rs`, `MsvcLinker::debuginfo` (1.95 through master), `back/link.rs`, `link_natively` (dsymutil, thorin) and `preserve_objects_for_their_debuginfo`; rustc_session `session.rs`, `split_debuginfo` (the target's default) and the `SplitDebugInfoUnstablePlatform` check; rustc_session `config.rs`, `select_debuginfo`; rustc_target `spec/json.rs`, `Target::to_json` (only non-default options printed); cargo `src/compiler/mod.rs`, `build_base_args`; spike A, surprise S9.
- **Holds for.** 1.99 (msvc, ELF, Apple cross-built from Linux); the window for the trace.
- **Pinned by.** `debug-outputs`, `msvc-debug-outputs`, `msvc-x86_64-pdb`, `products-source-paths-dwp`, `products-source-paths-dwo` (the libraries' `.dwo` files reach the product), `products-cdylib-debug-packed`, `products-cdylib-debug-unpacked` (only those reach it, not a cdylib dependency's own `.dwp`). `target-traits-rustc` (the traits' `debugArtifacts` against the same reading of `--print all-target-specs-json`). Rust: `target_spec::tests::built_in_targets` (plan), `tests::debuginfo_side_files`, `tests::debug_output_only_where_side_files`, `tests::per_object_debug_files_only_with_unpacked` (format), `compile::tests::debug_side_files_go_to_debug` (unit); `darwin-aarch64`, `darwin-x86_64` (the `.dSYM` of each Apple product, with its UUID).
- **If it changes.** A unit without a `debug` output discards side files with a warning, or one with it has an empty output; the checks fail.

### X3. Names of uplifted side files

- **Assumption.** Cargo uplifts a bin's `.dwp` as `<bin>.dwp`, while `.pdb` and `.dwo` keep rustc's names, which the binaries record. The `.dwo` names are absolute (rustc's `--out-dir`, not remapped in the scopes breakbulk sets), and gdb opens an absolute DWO name only as given, so a product's `.dwo` files are reachable only packed into a `.dwp`. gdb looks for a `.dwp` only as `<objfile>.dwp`, next to the objfile (before and after resolving symlinks), next to its separate debug file, or by that base name in `debug-file-directory`, so an archive's `.dwp` is found only once packed into the linking program's. `llvm-dwp` packs DWARF 4 and DWARF 5 units (`-C dwarf-version=5`); binutils' `dwp` packs only DWARF 4 and, given DWARF 5 units, writes a `.dwp` with none in it and exits 0.
- **Where.** `lib/products.nix`: `mkLinked` (`debug` output); `lib/stage-helpers/default.nix`: `packDwo`, `splitDebug`, `install`.
- **Upstream.** cargo `src/compiler/build_runner/compilation_files.rs` (uplifting); rustc's link output names; gdb 17.2 `gdb/dwarf2/read.c`, `cutu_reader::open_dwo_file` (an absolute name is tried as is, never under `debug-file-directory`), `open_and_init_dwp_file`, `open_dwp_file` and `try_open_dwop_file` (the `.dwp` search); binutils 2.46 `gold/dwp.cc` (`Dwo_name_info_reader`, `Unit_reader`: the unit's ID only from `DW_AT_GNU_dwo_id`, the section table only DWARF 4's).
- **Holds for.** 1.99.
- **Pinned by.** `products-source-paths-dwp` (gdb finds the `.dwp`); `products-source-paths-dwo` (gdb reads the dependency's arguments from packDwo's `.dwp`, and not without it, naming the absolute `/build/out/…` DWO paths); `products-source-paths-dwo5` (the same with DWARF 5); `products-debug-info-keep` (the `.dwp` next to the binary, through symlinks); `products-staticlib-dwp` (an archive's `.dwp` packed into a C program's); `msvc-x86_64-pdb` (`llvm-symbolizer` with the `.pdb` beside the `.exe`).
- **If it changes.** Debuggers do not find the side files; the checks fail.

### X4. rustc's link temp directory

- **Assumption.** rustc links from a randomly named directory `<out-dir>/rustcXXXXXX` next to the output and passes files in it (`symbols.o`, extracted objects) by absolute path; a response file holds one argument per line, quoted when needed.
- **Where.** `lib/presets/lld-link-stable.sh` (copies those inputs to a fixed path so the PDB, and so the `.exe`, are reproducible); `lib/presets/linker.nix`: `lldLinkLinker`.
- **Upstream.** rustc 1.99.1 `compiler/rustc_codegen_ssa/src/back/link.rs` (`TempDirBuilder::new().prefix("rustc")`); [spikes/msvc.md](https://github.com/schlarpc/breakbulk/blob/spikes-archive/docs/spikes/msvc.md), "Determinism".
- **Holds for.** 1.99 (rust-overlay), the msvc and uefi fixtures' toolchains.
- **Pinned by.** `msvc-x86_64-relink` (HEAVY: the Windows SDK): the msvc fixture's bin unit, with debug info, linked by hand twice with the same output paths gives byte-identical `.exe` and `.pdb`, and the wrapper copied at least one `rustcXXXXXX` input (`symbols.o`); with plain lld-link in the wrapper's place, the two links differ (negative control). `nix run .#test-rebuild -- uefi`: both UEFI triples' `.efi` and `.pdb` rebuild byte-identical with the `uefi` preset.
- **If it changes.** msvc `.exe`, UEFI `.efi` and their `.pdb` are no longer reproducible; `msvc-x86_64-relink` fails (a renamed directory leaves the wrapper nothing to copy).

### X5. Sysroot layout

- **Assumption.** `rustc --print sysroot` names a directory with `lib/rustlib/src/rust` (when `rust-src` is installed) and the target's shared libraries in `lib/rustlib/<target>/lib`.
- **Where.** `crates/breakbulk-plan/src/trace.rs`: `rust_src_remap`, `sysroot`; `crates/breakbulk-plan/src/build_std.rs`; `lib/test-runs.nix`: `testLibs`.
- **Upstream.** rustc's sysroot layout; rustup and rust-overlay components.
- **Holds for.** 1.99, nightly 1.101.
- **Pinned by.** `products-rust-src`, `loose-ends-test-libs`, `products-rustc-private`, `test-runs-test-control`, `build-std`.
- **If it changes.** Test runs miss `libstd-*.so` or products reference the toolchain; the checks fail.

### X6. rustdoc merges the files crates share

- **Assumption.** rustdoc commands run one after another into one output folder merge their cross-crate files: each reads the search index, `crates.js` and the implementor lists the earlier ones wrote there, and writes them back with its own crate added. Cargo removes a crate's own folder before documenting it. `.lock` in the output folder is rustdoc's lock file, which nothing reads afterwards.
- **Where.** `crates/breakbulk-unit/src/docs.rs`: `docs` (one folder for every command, the crate's folder removed first, `LOCK_FILE` removed at the end).
- **Upstream.** rustdoc 1.99.0 `src/librustdoc/html/render/write_shared.rs`: `write_shared` (`.lock` from `flock::Lock::new`), and the reading of each cross-crate file when `read_rendered_cci` is set, which it is unless `--merge` says otherwise; `src/librustdoc/config.rs` (`--merge`, `--parts-out-dir` and `--include-parts-dir` are unstable). cargo `0.100.0` `src/compiler/mod.rs`, `rustdoc` ("Remove output from a previous build"). Checked for this page.
- **Holds for.** 1.99.
- **Pinned by.** `products-docs` (the docs derivation's folder is byte-identical to plain `cargo doc`'s with `.lock` removed; base's implementor list holds util's implementation).
- **If it changes.** The docs miss a crate in the search index or the implementor lists, or differ from Cargo's; `products-docs` fails.

## Tests and doctests at run time

### R1. Test-process environment

- **Assumption.** `cargo test` gives a test process, of its recorded compile-time env, only `CARGO`, `CARGO_MANIFEST_DIR`, `CARGO_MANIFEST_PATH`, `CARGO_PKG_*` and `CARGO_BIN_EXE_*`, plus the `rustc-env` values of its package's build script and the project's `[env]` below all of these, and runs it in the package directory.
- **Where.** `crates/breakbulk-instantiate/src/runtime-env.json`; `crates/breakbulk-instantiate/src/dynamic.rs`: `is_runtime_var`, `test_spec`.
- **Upstream.** cargo `0.97.0` `ops/cargo_test.rs` (`unit_output` env from `artifact::get_env`), `core/compiler/compilation.rs`, `fill_env`; `script_metas`.
- **Holds for.** 1.96 by source, 1.99 by check.
- **Pinned by.** `test-runs-test-control` (runtime env, cwd, `rustc-env`); `loose-ends-config-env`; `test-runs-test-control-bin-exe`. Rust: `tests::dynamic::test_spec_of_a_test_root` (instantiate).
- **If it changes.** Tests that read a variable at run time fail, or pass in breakbulk and fail under `cargo test`.

### R2. `CARGO_BIN_EXE_*` for bins Cargo did not build

- **Assumption.** Cargo sets `CARGO_BIN_EXE_<bin>` on integration tests for every bin of the package, also one whose required features are off, pointing at a file that does not exist.
- **Where.** `crates/breakbulk-plan/src/graph.rs`: `rewrite_env`, `bin_not_linked`, `NOT_BUILT_BIN_DIR`. Only a bin `cargo metadata` lists for the package and no compile links gets the path that does not exist; any other path that names no unit is an error.
- **Upstream.** cargo `0.100.0` `src/compiler/artifact.rs`, `get_env` (filters targets on `is_bin()` only; checked for this page).
- **Holds for.** 1.99.
- **Pinned by.** `plan-bin-exe-not-built`, `plan-custom-target-test-plan`. Rust: `graph::error_tests::bin_exe_of_a_json_target`.
- **If it changes.** If Cargo stopped setting it, the planner keeps nothing (harmless); if it set it differently, planning fails on a path that names no unit.

### R3. The doctest command line

- **Assumption.** Cargo passes the target runner of the doctest's compile kind to rustdoc as `--test-runtool R --test-runtool-arg A …` right after `--test-run-directory D` and, for a target unit, `--target T`, and libtest arguments as `--test-args A` after the `-L` list. The planner keeps the traced runner's place as a runner slot, so only the order of `--test-args` and the `-L` list is assumed at build time.
- **Where.** `crates/breakbulk-doctest/src/doctest.rs`: invocation building (the runner slot, the test arguments); `crates/breakbulk-plan/src/graph.rs`: `doctests` (the platform), `convert_args` (the runner slot); `lib/test-runs.nix`: `runnersByPlatform`.
- **Upstream.** cargo `src/ops/cargo_test.rs`, `run_doc_tests`; spike A, surprise S8.
- **Holds for.** 1.99.
- **Pinned by.** `test-runs-runner` (a doctest runs through the target runner); `test-runs-doctests`; `cross-doctests-aarch64` (a proc macro's doctest runs without qemu, a library's under it). Rust: `doctest::tests::invocation_places_runner_search_paths_and_test_args`, `a_host_doctest_gets_the_hosts_runner_after_the_run_directory`.
- **If it changes.** rustdoc rejects the arguments or ignores the target runner; the checks fail.

### R4. nextest's reuse-build inputs

- **Assumption.** nextest 0.9.146, given `--binaries-metadata` and `--cargo-metadata`, runs each test binary from the binary list at its path as is; takes the test's working directory, `CARGO_MANIFEST_DIR` and `CARGO_PKG_*` from the package's entry in the Cargo metadata; adds nothing to the dynamic-library path when the list names no base output directory, linked paths or libdirs; needs `<workspace root>/Cargo.toml` to exist; and checks the names `binary()` and `binary_id()` filtersets use against each package's targets. The filtersets `deps()` and `rdeps()` use guppy's `depends_on` (transitive, any dependency kind, true from a package to itself), and guppy matches each resolve edge to a declared dependency by the dependency's name and version requirement.
- **Where.** `lib/test-runners.nix`: `nextest`, `metadataJq` (the binary list and the Cargo metadata of one test run, from the path-package graph of `crates/breakbulk-instantiate/src/test_spec.rs`).
- **Upstream.** nextest `cargo-nextest-0.9.146` (`8af696d`): `cargo-nextest/src/dispatch/core/base.rs` (`<workspace root>/Cargo.toml` must exist); `nextest-runner/src/list/test_list.rs`, `from_binary_list`; `nextest-runner/src/test_command.rs` (`current_dir`, `CARGO_MANIFEST_DIR`, `CARGO_PKG_*` from the package); `nextest-runner/src/list/rust_build_meta.rs`; `nextest-filtering/src/expression.rs`, `ParseContextCache`; `nextest-filtering/src/compile.rs` (`depends_on`). guppy 0.17.26 (`3f7c2dd`, the version nextest locks): `guppy/src/graph/build.rs`, `DependencyReqs::matches_for` (the name, then `cargo_version_matches`, then the dependency kinds). Checked for this page.
- **Holds for.** nextest 0.9.146 (nixpkgs).
- **Pinned by.** `test-runs-nextest` (retries, a slow-timeout override, a default filter naming other packages, junit, package env from the synthesized metadata; an override on `package(nx) and binary(flaky)` applies to that binary only, and one on `rdeps(other)` to `nx` and not to `solo`); `test-runs-nextest-repo`; `repository-nextest-unrelated-version` (the metadata names other packages by name only). `deps()` runs in no check; it uses the same edge matching as `rdeps()`.
- **If it changes.** nextest rejects the metadata or a filterset, or a filter applies to other binaries; the checks fail.

## Toolchains, linkers and targets

### L1. rustc's self-contained lld arguments

- **Assumption.** Where rustc links with its bundled `rust-lld` ([L11](#l11-where-rustc-links-with-its-bundled-lld)), it passes exactly `-B<sysroot>/lib/rustlib/<host>/bin/gcc-ld` and `-fuse-ld=lld` to the C driver (also inside an `@file`), and the stable opt-out is a rustflag (`-C linker-features=-lld`) that cannot reach build scripts. `rust-lld` names its LLVM checkout in `.comment` (`Linker: LLD 23.1.1 (/checkout/src/llvm-project/llvm …)`); nixpkgs' lld does not.
- **Where.** `lib/presets/linker.nix`: `driverWrapper` (drops both, for cc, lld, mold, clang-lld, mingw-lld and zig).
- **Upstream.** `rustc --print link-args`, checked with 1.95 and 1.99.
- **Holds for.** 1.95, 1.99.
- **Pinned by.** `static-glibc-product`, `static-glibc-build-script`, `static-musl-x86_64-build-script`, `native-link-runs-lld`, `sys-native-aarch64`, `riscv64-run` (rustc 1.99 from rust-overlay picks lld; every ELF's `.comment` names an LLD without `llvm-project`).
- **If it changes.** Links bypass the Nix linker wrapper (no rpaths, no hardening); the checks fail.

### L2. `wasm32-wasip2` linking

- **Assumption.** rustc's `wasm32-wasip2` target spec names `wasm-component-ld`, rustc puts its own `lib/rustlib/<host>/bin` first on the linker's `PATH`, `-flavor wasm` comes first, and the target's `crt1-command.o` is only among the self-contained objects, so self-contained linking must stay on.
- **Where.** `lib/presets/linker.nix`: `componentLinker`; `lib/presets/wasip2.nix`.
- **Upstream.** rustc_codegen_ssa `back/linker.rs`, `get_linker`; rustc_target `targets/wasm32_wasip2.rs`, `crt_objects.rs`.
- **Holds for.** 1.99.
- **Pinned by.** `wasip2-linker`, `wasip2-run`, `wasip2-test-lib`, `wasip2-test-bin`, `wasip2-test-it`.
- **If it changes.** wasip2 links fail or produce modules without `_start`; the checks fail.

### L3. The Rust-to-wasi-sdk table

- **Assumption.** Each Rust release bundles, for `wasm32-wasip2`, the wasi-libc of one wasi-sdk release: 30 for 1.95–1.96, 33 for 1.97–1.99, 34 for 1.100–1.102.
- **Where.** `lib/wasi-sdk.nix`: `table`, `versionFor`, `sysrootFor`; `lib/toolchain-facts.nix`: `wasiSdkVersion`.
- **Upstream.** rust-lang/rust `src/ci/docker/host-x86_64/dist-various-2/Dockerfile` (`WASI_SDK_PATH`), `src/bootstrap/src/lib.rs` `wasi_libdir`; `e845ed8cc9c0` (wasi-sdk 34, 2026-08-25). Checked by hand: `libc.a` byte-identical for 1.95, 1.96, 1.97, 1.99, 1.100 beta, 1.101 nightly.
- **Holds for.** 1.95 to 1.101; 1.100 and 1.102 from beta and master.
- **Pinned by.** `wasi-sdk-table`: the table's sysroot `libc.a` equals rustc's self-contained `libc.a` for wasm32-wasip2, byte for byte, for 1.95.0, 1.96.1, 1.97.0, 1.99.1 and the current beta and nightly at the pinned rust-overlay; `wasip2-linker` (1.99 → 33, through the preset); `presets-per-workspace` (1.96 → 30, the lookup).
- **If it changes.** C code compiles against headers of another wasi-libc than the one linked; `wasi-sdk-table` fails.

### L4. The Rust-to-LLVM table and `rustc -vV`

- **Assumption.** Official Rust builds use LLVM 20 for 1.90, 21 for 1.91–1.94, 22 for 1.95–1.98 and 23 for 1.99–1.101 (nixpkgs' rustc names its own in `llvmPackages`); `rustc -vV` prints `release:`, `LLVM version:`, `host:` and `commit-hash:` lines.
- **Where.** `lib/llvm-versions.nix`: `table`, `lookup`, `verifiedThrough`; `lib/toolchain-facts.nix`: `probe`; `crates/breakbulk-plan/src/trace.rs`: `run` (host), `rust_src_remap` (commit).
- **Upstream.** `rustc -vV` of every rust-overlay stable 1.90.0–1.99.1 and nightly 1.101 at the pinned rust-overlay.
- **Holds for.** 1.90 to nightly 1.101.
- **Pinned by.** `llvm-versions`: `rustc -vV` of the first and last release of every row (1.90.0, 1.91.0, 1.94.1, 1.95.0, 1.98.1, 1.99.0, 1.99.1) and of the current beta and nightly at the pinned rust-overlay equals `lookup`; `target-traits` (`testToolchainFacts`: the probe path); every plan check (`host:`).
- **If it changes.** Presets use LLVM tools of another major than rustc's; for LTO and wasm the linker may not read rustc's output. `llvm-versions` fails, also when rust-overlay's beta or nightly passes `verifiedThrough`.

### L5. Cross-language LTO

- **Assumption.** With `-C linker-plugin-lto`, rustc emits LLVM bitcode that `lld` from the LLVM release matching rustc's links, driven by that release's clang (`clang-lld`) or by nixpkgs' wrapped cc (`lld`), together with C code compiled to bitcode by that release's clang (`-flto=thin`) and archived by its `llvm-ar`.
- **Where.** `lib/presets/linker.nix`: `linkerKind` (`clang-lld`, `lld`), `lldLinker`, `builtinKinds.lld`; `lib/presets/default.nix`: `linuxGnuWith` (`crossLanguageLto`: `cc`, `cxx`, `ar`, `cflags`, `cxxflags`).
- **Upstream.** The rustc book, "Linker-plugin-based LTO".
- **Holds for.** 1.99 (LLVM 23) on x86_64 Linux.
- **Pinned by.** `cross-lto` and `cross-lto-lld` (`linkerKind = "lld"`): the build script's archive holds bitcode; the C function is inlined into its Rust caller and has no symbol left; without the option, the symbol and the call are there; the archive and the binary rebuild byte for byte.
- **If it changes.** The preset fails to link, or links without LTO.

### L6. musl links Rust's self-contained crt

- **Assumption.** For `-musl` targets rustc links crt objects, `libc.a` and `libunwind.a` from its self-contained directory by default, and `-C link-self-contained=no` fails with nixpkgs' musl, which has no `libunwind.a`.
- **Where.** `lib/presets/default.nix`: `impl.linuxMusl`.
- **Upstream.** rustc_target `spec/base/linux_musl.rs` (self-contained linking inferred for musl); observed with the preset (field names not re-read for this page).
- **Holds for.** 1.99.
- **Pinned by.** `static-musl-x86_64-product`, `static-musl-x86_64-run`, `static-musl-x86_64-test`, `static-musl-aarch64-product`, `static-musl-aarch64-test`, `static-pkgconfig-musl-run`.
- **If it changes.** musl products fail to link or are not static; the checks fail.

### L7. `+crt-static` glibc is static-pie

- **Assumption.** On a `-gnu` target, `-C target-feature=+crt-static` with rustc's default relocation model (pic) links a static-pie executable.
- **Where.** `lib/presets/default.nix`: `impl.staticGlibc` (`relocationModel`).
- **Upstream.** rustc_target's linux-gnu specs (static-pie support); observed with the preset and lld 23 (field names not re-read for this page). With `-C relocation-model=static` the executable is non-PIE (`EXEC`): it runs when linked by lld or GNU ld, and crashes at startup when linked by mold 3.0.0, which `chooseLinker` rejects (`staticNonPie`).
- **Holds for.** 1.99.
- **Pinned by.** `static-glibc-product` (no `INTERP`, no `NEEDED`), `static-glibc-run`, `static-glibc-test`; `static-glibc-nonpie-run`, `static-glibc-nonpie-nixpkgs-run` (non-PIE, lld and GNU ld); `presets-eval` (`linkerKindChoice`: mold with `relocationModel = "static"` fails).
- **If it changes.** Products are dynamic or crash at start; the checks fail.

### L8. windows-gnu link specs

- **Assumption.** rustc's windows-gnu specs link through a gcc-style driver with `-lmsvcrt`, ask for `-l:libpthread.a` with `+crt-static`, and pass `--dynamicbase` themselves.
- **Where.** `lib/presets/windows-gnu.nix`; `lib/presets/linker.nix`: `mingwLinker` (drops GCC's `-pie`).
- **Upstream.** rustc_target `spec/base/windows_gnu.rs`.
- **Holds for.** 1.99.
- **Pinned by.** `windows-gnu-run`, `windows-gnu-test`, `windows-gnullvm-run`, `windows-gnullvm-test`, `windows-gnullvm-aarch64-build`, `windows-dll-test`.
- **If it changes.** MinGW links fail or need DLLs wine does not find; the checks fail.

### L9. wasm32 default target features

- **Assumption.** Since 1.87 rustc enables `bulk-memory`, `multivalue`, `mutable-globals`, `nontrapping-float-to-int`, `reference-types` and `sign-ext` on `wasm32-unknown-unknown` by default, so `wasm-opt` must be told it may use them.
- **Where.** `lib/stage-helpers/default.nix`: `wasmOpt` (`features`).
- **Upstream.** rustc's `CARGO_CFG_TARGET_FEATURE` for the target.
- **Holds for.** 1.99.
- **Pinned by.** `stages-wasm-opt-features` (a module using `memory.copy`); `stages-wasm-web`.
- **If it changes.** A new default feature makes `wasm-opt` reject modules; the check fails if the fixture uses it.

### L10. Toolchain capabilities from versions and probes

- **Assumption.** A cargo allows unstable features exactly when `cargo -Zunstable-options help` succeeds, run as the planner runs Cargo (without `RUSTC_BOOTSTRAP`); [`remapPathScope`](options/workspaces.md#workspacesnametoolchainfactscapabilitiesremappathscope) (P6) and [`trimPaths`](options/workspaces.md#workspacesnametoolchainfactscapabilitiestrimpaths) (P1) follow the versions given there. A package's `version` is read as the release only when it looks like one (`<major>.<minor>.<patch>[-…]`); otherwise the toolchain is probed. fenix's component packages carry the channel manifest's date as `version` (fenix `5161c3b`, `lib/mk-toolchain.nix`), and its combined toolchains carry none.
- **Where.** `lib/toolchain-facts.nix`: `releaseOf`, `capabilitySince`, `of`; `crates/breakbulk-format/src/capabilities.rs`; `crates/breakbulk-plan/src/trace.rs`: `nightly_features_allowed`.
- **Upstream.** cargo `src/workspace/features.rs`: `channel()` (release channel, `RUSTC_BOOTSTRAP=1` as `dev`, `dev` without a channel) and `CliUnstable::parse` (any `-Z` flag fails unless `nightly_features_allowed`); `src/bin/cargo/cli.rs` (`-Zhelp` and `-V` print before that check).
- **Holds for.** The window.
- **Pinned by.** `target-traits` (`testToolchainCapabilities`: rust-overlay 1.94, 1.95, 1.97, 1.99 and nightly, nixpkgs 1.99, with and without versions, and with a fenix-style date for a version); `differential-errors` (nixpkgs' cargo, a `dev` build) and `differential-errors-1_95` (stable), `differential-nightly`, `plan-directives-nightly`. Rust: `capabilities::tests::json_shape`.
- **If it changes.** A feature is turned on for a toolchain that rejects it, or left off; planning or units fail.

### L11. Where rustc links with its bundled lld

- **Assumption.** A rustc links a target with its bundled lld (linker flavor `gnu-lld-cc`, self-contained linker) only when it is a rust-lang build (rustup, rust-overlay, fenix) whose host is `x86_64-unknown-linux-gnu`, and then for `x86_64-unknown-linux-gnu` from 1.90 (nightly from 1.80) and for every target on the base linux-gnu spec (`*-linux-gnu*`, not musl) from 1.92. nixpkgs' rustc (`--disable-lld`, nixpkgs' LLVM) never does. breakbulk's default Linux linker kind follows it: `lld` there, `cc` elsewhere.
- **Where.** `lib/presets/linker.nix`: `rustcPicksLld`, `defaultKind`; `lib/toolchain-facts.nix`: `bundledLld`.
- **Upstream.** rust-lang/rust `compiler/rustc_target/src/spec/targets/x86_64_unknown_linux_gnu.rs` (1.80 to 1.91: `CFG_USE_SELF_CONTAINED_LINKER`) and `spec/base/linux_gnu.rs` (1.92 on: `CFG_DEFAULT_LINKER_SELF_CONTAINED_LLD_CC`); `src/bootstrap/src/core/config/toml/rust.rs` (1.89: on for the dev and nightly channels only; 1.90: every channel, host `x86_64-unknown-linux-gnu`, not with an external `llvm-config`), `core/config/toml/target.rs`, `default_linux_linker_overrides`, and `build_steps/compile.rs` (1.95); nixpkgs `pkgs/development/compilers/rust/rustc.nix` (`--disable-lld`). Checked for this page.
- **Holds for.** 1.89 to nightly 1.101, by check.
- **Pinned by.** `linker-kind-rustc`: the kind for seven Linux targets against `rustc --print target-spec-json` of rust-overlay's 1.89, 1.90, 1.91, 1.92, 1.99 and current nightly, and nixpkgs' rustc; `presets-eval` (`linkerKinds`, the version rule).
- **If it changes.** Products link with another linker than `cargo build` uses, with a different layout and `.comment`; `linker-kind-rustc` fails.

### G1. Target-trait base fields are rustc's cfg

- **Assumption.** For built-in targets, `target_vendor`, `target_os`, `target_env`, `target_abi` and `target_family` follow from the target name as `lib/target-traits.nix` parses it.
- **Where.** `lib/target-traits.nix`: `parse`, `resolve`.
- **Upstream.** `rustc --print cfg --target <t>` for every built-in target.
- **Holds for.** nixpkgs rustc 1.99: 248 of 321 targets known, all agreeing.
- **Pinned by.** `target-traits-rustc`; `target-traits`.
- **If it changes.** A new or renamed target parses wrongly; the check fails on the next rustc bump.

### G2. File-name traits are rustc's target spec

- **Assumption.** `executableSuffix`, `sharedLibraryPrefix`/`Suffix` and `staticLibraryPrefix`/`Suffix` equal rustc's target-spec `exe_suffix`, `dll_prefix`/`dll_suffix` and `staticlib_prefix`/`staticlib_suffix`.
- **Where.** `lib/target-traits.nix`: derived fields; used by `install`'s globs and the root file names of `mkProducts`. The planner takes the executable suffix from its rustc's target spec, and the installed executables (`packages`, `tests`, `benches`) from their own file names.
- **Upstream.** `rustc --print file-names --crate-type <t> --target <t>`.
- **Holds for.** nixpkgs rustc 1.99, all 248 known targets.
- **Pinned by.** `target-traits-rustc`.
- **If it changes.** Products are installed under wrong names; the check fails.

### G3. The dynamic-library variable per OS

- **Assumption.** A process running natively on the target finds shared libraries through `LD_LIBRARY_PATH` on Linux and most Unix, `PATH` on Windows and `DYLD_FALLBACK_LIBRARY_PATH` on Apple, as Cargo's `dylib_path_envvar` says.
- **Where.** `lib/target-traits.nix`: `dylibPathVar`, `dylibPathSep`; `lib/test-runs.nix`: `dylibPathOf`.
- **Upstream.** cargo-util `paths::dylib_path_envvar`.
- **Holds for.** Linux, by check. Windows targets always run under wine, whose variable (`WINEPATH`) the runner declares; Apple test binaries run only on a Mac builder, which none of the checks has (#13). No check pins the Windows and Apple rows, and none can on the flake's Linux builders: `PATH` matters only to a Windows binary running on Windows, and `DYLD_FALLBACK_LIBRARY_PATH` only to an Apple binary running on macOS.
- **Pinned by.** `test-runs-test-control`, `test-runs-dylib-rule` (Linux); `windows-dll-test`, `windows-dll-needs-dll` (the runner's own variable).
- **If it changes.** Tests cannot load their build scripts' libraries.

### G4. Object format and linker traits are rustc's target spec

- **Assumption.** `objectFormat` is the spec's `binary-format` (`coff` as `pe`, `mach-o` as `macho`; `wasm` for every `is-like-wasm` target, whose `binary-format` may say `elf`, as WALI's does); `isApple` is `is-like-darwin`; `isWasm` is `is-like-wasm`; `isMsvc` or `isUefi` holds exactly where the `linker-flavor` is `msvc` or `msvc-lld`; `debugArtifacts` is what the planner reads from the spec (X2).
- **Where.** `lib/target-traits.nix`: derived fields; read at evaluation time by the presets, the linker and runner choice, and the debug stages.
- **Upstream.** `rustc -Z unstable-options --print all-target-specs-json` (with `RUSTC_BOOTSTRAP=1`); rustc_target `spec/json.rs` prints only non-default options.
- **Holds for.** nixpkgs rustc 1.99, 255 known targets.
- **Pinned by.** `target-traits-rustc`.
- **If it changes.** A preset, linker or debug stage is chosen for the wrong platform; the check fails on the next rustc bump.

### G5. Tool-name traits are nixpkgs' and the tools' spelling

- **Assumption.** The `nixpkgsSystem` trait names a nixpkgs platform whose `rust.rustcTarget` is the target's triple: a `pkgsCross` attribute from a table, else the triple with nixpkgs' CPU name (riscv64gc as `riscv64`, armv7 as `armv7l`) as `crossSystem.config`. `qemuArch` is nixpkgs' `qemuArch` for that platform; `zigArch` and `zigAbi` name a target zig has a glibc for, and `zigMcpu` is rustc's target features for that Arm triple in zig's feature names; `xwinArch` is one of xwin's four architecture names.
- **Where.** `lib/target-traits.nix`: `nixpkgsSystems`, the derived fields, `nixpkgsPlatform`; read by `presetHelpers.targetPkgsFor`, `linuxPortable`, the `qemu-user` runner and the msvc preset.
- **Upstream.** nixpkgs `lib/systems/examples.nix`, `lib/systems/parse.nix` (`cpuTypes`), `lib/systems/default.nix` (`qemuArch`, `rust.rustcTarget`); `zig targets`, zig's `lib/std/Target/arm.zig` (feature names, the `baseline` CPU); rustc's `compiler/rustc_target/src/spec/targets/arm*_unknown_linux_gnueabi*.rs` (`features`); xwin's `--arch` values.
- **Holds for.** The flake's nixpkgs and its zig 0.17. nixpkgs rejects `powerpc64-unknown-linux-gnu` as a `config` (it spells the ABI, `gnuabielfv1`), so the table names `ppc64-elfv1`; zig ships no glibc for big-endian powerpc64.
- **Pinned by.** `target-traits` (`testNixpkgsSystems`: every table entry and several fallbacks elaborate to their own triple with the trait's `qemuArch`; `testZigArches`: `zig targets` has a glibc for every table triple's `zigArch` and `zigAbi`; `testZigMcpus`: zig accepts every `zigMcpu` and the object's Arm attributes are the CPU, FPU and NEON rustc's spec names; `linux-portable-armv7` links and runs an armv7 gnueabihf product). `msvc-sdk` and the msvc builds run xwin with `x86_64` and `aarch64`; `x86` and `aarch` are only breakbulk's copy of xwin's list (`lib/xwin-sdk.nix`).
- **If it changes.** A renamed example or CPU makes the target's package set fail at evaluation, with the message naming `traits.nixpkgsSystem`; a platform elaborating to another triple fails the check.

## Fetching, vendoring and root prediction

### F1. `Cargo.lock` layout

- **Assumption.** `Cargo.lock` lists `[[package]]` entries with `name`, `version`, `source` (`registry+…`, `sparse+…`, `git+<url>?<ref>#<commit>`) and `checksum` (in version 1, in `[metadata]` instead).
- **Where.** `lib/lockfile.nix`; `lib/fetch.nix`.
- **Upstream.** cargo `src/ops/lockfile.rs` and the resolver's encodable format (not documented as a public format).
- **Holds for.** Lockfile versions 1 to 4.
- **Pinned by.** `lib-unit`; `vendor-collision`, `git-revisions-sharing` (real Cargo accepts `--frozen` against the vendor directory).
- **If it changes.** Fetching fails at evaluation, or Cargo rejects the vendor directory.

### F2. Package id spelling

- **Assumption.** Cargo's package id for a lockfile entry is its source (git without the locked revision, with `git+` and the reference query), then `#name@version`, or `#version` alone when the name equals the URL's last path segment.
- **Where.** `lib/workspace.nix`: `crateId`.
- **Upstream.** cargo-util-schemas `0.11.0` `core/package_id_spec.rs`, `impl Display for PackageIdSpec`.
- **Holds for.** 1.99.
- **Pinned by.** `repository-pkgid-short`, `git-revisions-package-ids`.
- **If it changes.** `crateSrc` references name no fetched source; instantiation fails.

### F3. Directory sources and source replacement

- **Assumption.** A directory source needs a `.cargo-checksum.json` per crate (`{"files":{},"package":<checksum>}` is accepted and the lockfile checksum is verified), reads only immediate subdirectories and skips dot directories; a git source is replaced by `[source."git+<url>?<ref>"]` with matching `git` and reference keys; a git package inside its repository is found as Cargo finds it.
- **Where.** `lib/vendor.nix`; `lib/fetch.nix`.
- **Upstream.** cargo `src/sources/directory.rs`, `DirectorySource::update`; `src/sources/config.rs`, `SourceConfigMap::load`; `src/ops/cargo_vendor.rs`; crane's vendoring.
- **Holds for.** 1.99; nightly 1.101 for the git-inheritance goldens.
- **Pinned by.** `vendor-collision`, `git-revisions-sharing`, `git-multi-workspace-build`, `git-multi-workspace-layout`.
- **If it changes.** Offline planning fails loudly.

### F4. Workspace inheritance in vendored git crates

- **Assumption.** `find_workspace_root` walks the lexical ancestors of a manifest path (symlinks are not resolved), and a `package.workspace` pointer makes Cargo read `[workspace]` from that file without checking membership.
- **Where.** `lib/vendor.nix` (stub one level up; `.breakbulk-workspace-<hash>` pointers).
- **Upstream.** cargo `0.100.0` `src/workspace/workspace.rs`, `find_workspace_root_with_loader`, `find_root_iter`; `src/workspace/parser/mod.rs`, `load_inheritable_fields`; [git-multi-workspace.md](https://github.com/schlarpc/breakbulk/blob/spikes-archive/docs/spikes/git-multi-workspace.md).
- **Holds for.** 1.95, 1.99, nightly 1.101.
- **Pinned by.** `vendor-git-inherit`, `git-multi-workspace-build`, `git-multi-workspace-golden`, `git-multi-workspace-golden-1_95`, `git-multi-workspace-golden-nightly`.
- **If it changes.** Inheriting git crates fail to load.

### F5. The skeleton is enough for Cargo

- **Assumption.** Cargo plans a workspace from its manifests, lockfile, config files and empty target files, and derives `CARGO_PKG_README` from whether a README file exists, not from its contents.
- **Where.** `lib/skeleton.nix`.
- **Upstream.** cargo `src/workspace/parser/mod.rs`, `default_readme_from_package_root`.
- **Holds for.** 1.99.
- **Pinned by.** `skeleton` (`cargo metadata` over the skeleton equals over the real tree); every plan check.
- **If it changes.** Plans differ from real builds (a golden fails) or tracing fails.

### F6. Root prediction

- **Assumption.** Cargo's target auto-discovery and per-kind defaults are as `lib/roots.nix` implements them, and `cargo test` doc-tests a member's library when `doctest` is on and a crate type is `lib`, `rlib` or `proc-macro`.
- **Where.** `lib/roots.nix`.
- **Upstream.** cargo `0.100.0` `src/workspace/parser/targets.rs` (function by function), `src/workspace/manifest.rs`, `Target::doctestable`.
- **Holds for.** 1.99.
- **Pinned by.** `roots-metadata-fixtures`, `roots-metadata-crates-io`, `roots-plans`.
- **If it changes.** An unpredicted root, or one predicted for the other platform, fails instantiation loudly, and so does an unpredicted doctest. Until the prediction is fixed, the workspace's [`roots`](options/workspaces.md#workspacesnamerootsbuild) option (`roots.build`, `.test`, `.bench`, `.doctests`) replaces it (`repository-roots-override`, and `roots-override` in `nix run .#test-dynamic`).

### F7. build-std

- **Assumption.** With `[unstable] build-std`, Cargo resolves the standard library's own workspace with the project's source configuration, so its crates.io dependencies must be in the offline vendor directory; `rust-src` ships them vendored with checksums in `library/vendor`; Cargo passes its own `-Z` flags to std's units.
- **Where.** `crates/breakbulk-plan/src/build_std.rs`; `trace.rs`: `std_vendor`, `run` (std's `cargo metadata`); `rewrite.rs`: `add_std_vendor`.
- **Upstream.** cargo `src/compiler/standard_lib.rs`, `resolve_std`.
- **Holds for.** Nightly 1.101 with `rust-src`.
- **Pinned by.** `build-std`, `build-std-deps`. Rust: `build_std::tests::merged_directory`.
- **If it changes.** build-std planning fails offline.

### F8. Source prediction

- **Assumption.** rustc reads, for a crate, the files of its module tree by the rules of `rustc_expand/src/module.rs` and the files `include!`, `include_str!` and `include_bytes!` name, relative to the including file, and fails on any module or include it cannot read. Clippy's `lint_groups_priority` reads `Cargo.toml` from the compile's working directory, which Cargo makes the workspace root for a member and the package directory for a path package outside it: the `[lints]` and `[workspace.lints]` of that one file, never a non-root member's own `[lints]`; it skips the lint without a word when the file is missing. proc-macro-crate, find-crate and bevy_macro_utils read the dependent's `Cargo.toml` from `CARGO_MANIFEST_DIR`; proc-macro-crate also reads its workspace's, which it finds with `cargo locate-project --workspace` when `CARGO` is set.
- **Where.** `crates/breakbulk-predict/src/lib.rs`: `predict_crate`; `view.rs`: `outcome`, `materialize`; `lib/workspace.nix`: `clippyKeep` (a clippy variant's views, and its predicted views' keep); `lib/source-views.nix`: `defaultSteps` (`extraFiles`); `lib/sys-defaults-dependents.nix` (the curated `predictSources.keep` and `predictSources.pathArguments` entries).
- **Upstream.** rustc 1.99.0 (`b940084`): `compiler/rustc_expand/src/module.rs` (`mod_dir_path`, `mod_file_path`, `mod_file_path_from_attr`, `default_submod_path`), `compiler/rustc_builtin_macros/src/source_util.rs` (`expand_include`, `expand_include_str`, `expand_include_bytes`); clippy in the same tree, `clippy_lints/src/cargo/lint_groups_priority.rs` (`check`: `load_file(Path::new("Cargo.toml"))`, a path relative to the process's working directory, then the file's `lints` and `workspace.lints`); cargo `0.100.0` `src/util/workspace.rs` (`path_args`: the working directory is the workspace root for a path package under it, else the package root). proc-macro-crate 3.5.0 `src/lib.rs` (`crate_name`, `workspace_manifest_path`); find-crate 0.7.1 `src/lib.rs`; bevy_macro_utils 0.20.1 `src/bevy_manifest.rs` (panics without the file). Checked for this page.
- **Holds for.** 1.99 and nightly 1.101 for rustc's rules, by check; clippy's read for nixpkgs' 1.99, by check; the crates at the versions named, by check.
- **Pinned by.** `predict-rustc-reads` (the `predict-rustc` fixture, one file per module rule and include form: every file in rustc's dep-info is in the predicted view, and rustc compiles the crate in that view alone, with nixpkgs' rustc and rust-overlay's nightly); `repository-predict-sources` (a crate with modules, `include_str!`, a build script and a proc macro that reads a file builds from its predicted views; a missed read fails naming `predictSources.keep`). `products-variants-clippy-lint-groups` (a member taking a `[workspace.lints]` with a group at a lint's priority fails its clippy units naming the group, with predicted views and without, and a member with the same conflict in its own `[lints]` passes, as plain `cargo clippy` does on both, in the same check). `repository-curated-keeps` (the `curated-keeps` fixture, a proc macro per crate asking it for its own name in the caller's `Cargo.toml`: with source prediction each caller builds and prints the name, and without that crate's keep its compile fails, with proc-macro-crate's and find-crate's errors and bevy_macro_utils' panic; and the `pathArguments` entries: pest_derive's grammar, a snapbox `file![…]` snapshot read by a predicted test compile's run, and stand-in crates named after wit-bindgen, wasmtime, wiggle, deno_core and testing_macros whose macros read files under the caller's `CARGO_MANIFEST_DIR`, and without pest_derive's or deno_core's entry the compile fails naming the file). Rust: `tests::*` in `crates/breakbulk-predict/src/tests.rs` check hand-written trees.
- **If it changes.** A file rustc reads that the prediction misses fails the compile, naming the file, with a hint at `predictSources.keep`; `predict-rustc-reads` fails. A crate that only tests whether a file exists changes behavior without an error; for clippy's `Cargo.toml`, `products-variants-clippy-lint-groups` fails.

### F9. Workspace membership

- **Assumption.** A workspace's members are the directories `workspace.members` matches (a pattern that matches nothing is kept as written), the root package, and transitively every `path` dependency, of any kind and target, of a member whose directory lies inside the workspace root; minus those under a `workspace.exclude` entry that are not also under an explicit `members` entry (a component-wise prefix test).
- **Where.** `lib/manifest.nix`: `workspace` (`expandMember`, `isExcluded`, `walk`), `memberPackages`.
- **Upstream.** cargo `0.100.0` `src/workspace/workspace.rs`: `find_members`, `find_path_deps`, `members_paths`, `expand_member_path`, `WorkspaceRootConfig::is_excluded` (`Path::starts_with`). Checked for this page.
- **Holds for.** 1.99.
- **Pinned by.** `roots-metadata-fixtures` (the members of `roots-layouts`, with a glob, an exclude, a path dependency through `workspace.dependencies` and a nested virtual manifest, equal those of `cargo metadata`); `skeleton` (excluded crates and other non-members are absent from the skeleton, and `cargo metadata` over it equals the real tree's). Nix: `testMembers`, `testMemberPackages` (`lib-unit`) check hand-written expectations.
- **If it changes.** A member breakbulk does not know has no predicted roots, or a non-member gets some; instantiation fails on an unpredicted root, and `roots-metadata-fixtures` fails.

### F10. Which `--features` a selected package accepts

- **Assumption.** `cargo … -p <pkg> --features <f>` accepts `f` for a selected member when it is one of the member's `[features]` or optional dependencies, `<member>/<one of those>`, or `<dep>/<anything>` (also `<dep>?/…`) for a dependency named as the manifest's dependency tables key it; a feature that no selected member accepts fails the run.
- **Where.** `lib/manifest.nix`: `acceptsFeature` (public as `breakbulk.lib.acceptsFeature`, for a `variantDefaults` function module that gives a package-selecting variant only the features it accepts), `featureFacts` (the facts of `workspaces.<ws>.members`). `lib/cargo-commands.nix`: `invocationsOf`, which gives each package's command of a `featureUnification = "package"` plan the features it accepts. Otherwise breakbulk filters no features: Cargo rejects what a `-p` run does not accept.
- **Upstream.** cargo `0.100.0` `src/workspace/workspace.rs`: `Workspace::collect_matching_features`, `members_with_features_new` and `missing_feature_spelling_suggestions` ("none of the selected packages contains these features"). Checked for this page.
- **Holds for.** nixpkgs' Cargo 1.99, by check.
- **Pinned by.** `accepts-feature-cargo` (`cargo check -p core --features <f>` over the `accepts-feature` fixture, for each case of `testAcceptsFeature`: the values Cargo lets past its rule, by its "does not contain this feature" error, are the ones `acceptsFeature` accepts). Nix: `testAcceptsFeature` (`lib-unit`) checks the copy against the same cases by hand; `products-variants-per-target` plans package-scope runs whose `variantDefaults` features a function module chooses with it.
- **If it changes.** A user's function drops a feature Cargo would accept, so the variant builds without it; or it keeps one Cargo rejects, and planning fails loudly.

### F11. A `-p` plan unifies features over the selected packages

- **Assumption.** Cargo activates features for the packages a command selects (`-p`, or every member with `--workspace`) and what they depend on, and for nothing else: a dependency that two members use with different features is built once with both under `--workspace`, and with one member's alone under `-p <member>`. So a variant that selects some packages can build them differently from the workspace's plan: `breakbulk.lib.variants.tools`' `-p tool` product, which another package's settings use, is not always byte-identical to the default variant's `tool`, as with `cargo run -p tool` or an artifact dependency. Project config can change the rule (`resolver.feature-unification`, unstable).
- **Where.** `lib/variants.nix`: `tools`; `lib/cargo-commands.nix` (a variant's `packages` as `-p` per package, and with `featureUnification = "package"` one command per package); `crates/breakbulk-plan/src/merge.rs`, which keeps a unit two commands trace alike once: Cargo's `-C metadata` hashes the unit's features, profile, mode, kind, target, rustc version and dependencies, not the selection, and `CARGO_PRIMARY_PACKAGE` is set on the units of selected packages only.
- **Upstream.** cargo `0.100.0` `src/ops/resolve.rs`: `resolve_ws_with_opts` (`FeatureUnification::Selected` resolves the selected specs together), `FeatureResolver::resolve` with those specs; `src/resolver/features.rs`: `do_resolve` (`members_with_features(specs, …)`, activating from each selected member only); `src/workspace/workspace.rs`: `resolve_feature_unification` (`Selected` unless `-Zfeature-unification` and the config say otherwise); `src/compiler/build_runner/compilation_files.rs`: `compute_metadata` (no selection in the hash); `src/compiler/build_runner/mod.rs`: `is_primary_package`. Checked for this page.
- **Holds for.** 1.99, by check.
- **Pinned by.** `plan-select-feature-unification` (`feature-unification` without its config: `shared` has fa+fb under `--workspace` and fa under `-p a`, and the two products print their sets); `products-variants-package-unification` (a package-mode variant's units are the units of one `packages = [ <pkg> ]` variant per package, root units included, its products their bytes, and b's test binary lacks a's dev-dependency feature, which the default variant gives it); `plan-package-unification-golden*` (each command against `cargo build -p <pkg> -vv` and `cargo test -p <pkg> -vv` on 1.95, 1.99 and nightly).
- **If it changes.** Tools products and the default variant's agree, or differ in other ways; nothing breaks, and the check fails.

## Build-script crates

### E1. pkg-config-rs and `PKG_CONFIG_ALL_STATIC`

- **Assumption.** With `PKG_CONFIG_ALL_STATIC=1`, pkg-config-rs passes `--static` to pkg-config and prints `rustc-link-lib=static=…` for a library whose archive lies in a non-system directory, with no rule of its own for musl.
- **Where.** `lib/presets/default.nix`: `staticLinking`; `lib/presets/linux-portable.nix`.
- **Upstream.** pkg-config `0.3.34`, `infer_static`, `is_static_available`.
- **Holds for.** pkg-config 0.3.34.
- **Pinned by.** `static-pkgconfig-musl-product`, `static-pkgconfig-musl-run`, `linux-portable-native-glibc`.
- **If it changes.** Static products link shared libraries or miss private dependencies; the checks fail.

### E2. cc-rs passes `--target=<Rust triple>`

- **Assumption.** cc-rs passes `--target=<Rust triple>` to a clang-like compiler, which `zig cc` cannot parse.
- **Where.** `lib/presets/linux-portable.nix` (the zig wrapper drops it).
- **Upstream.** cc-rs `src/lib.rs` (target flags for clang).
- **Holds for.** cc-rs as locked by the fixture.
- **Pinned by.** `linux-portable-glibc` (C compiled by a build script with `zig cc`).
- **If it changes.** Harmless if dropped; another spelling makes zig fail, and the check fails.

### E3. cmake-rs reads nothing from `CMakeFiles` after the run

- **Assumption.** Nothing reads a CMake build tree's `CMakeFiles` directory after the build script that configured it: the `cmake` crate reads `CMakeCache.txt` and `Makefile` back only within the same run, and dependents link the installed or built libraries, which lie outside it.
- **Where.** `lib/sys-defaults-dependents.nix`: the curated `cmake` entry, whose `buildScript.outDirRemove` rule makes `breakbulk-unit` (`run::remove_out_dir_state`) delete `CMakeFiles` next to a `CMakeCache.txt` in a direct dependent's run output, because CMake's configure log names randomly named try-compile directories.
- **Upstream.** cmake-rs 0.1.58 (`6319069`) `src/lib.rs`: `Config::build` (`CMakeCache.txt` to decide whether to configure, `Makefile` for the jobserver), `maybe_clear` (`CMakeCache.txt`); no other read of the build tree. Checked for this page.
- **Holds for.** cmake 0.1.58, as locked by the `sys-native` fixture.
- **Pinned by.** `plan-cmake-reproducible` (cm-sys's run without `CMakeFiles`, with its built and installed `libcm.a`, and two builds of the run equal); `plan-sys-native` (the product, which links cm-sys's library, runs as plain Cargo's does). `repository-cmake-out-dir-remove` (the rule reaches cm-sys's run and no other). Rust: `run::tests::out_dir_remove_rules_apply_beside_their_file_only`.
- **If it changes.** A build script or dependent that reads `CMakeFiles` fails on a missing file; the checks fail when cm-sys is affected. Such a package turns the rule off with `packages.<name>.buildScript.outDirRemove = lib.mkForce [ ];`.

## nixpkgs' compiler wrappers

### N1. What the wrappers read from the environment

- **Assumption.** nixpkgs' compiler and linker wrappers, with `NIX_ENFORCE_PURITY=1` (which every env capture holds), take a path as pure only under `NIX_STORE`, `NIX_BUILD_TOP`, `/tmp` or `TMPDIR` (or `TMP`, `TEMP`, `TEMPDIR`), and drop `-L` and `-I` arguments with other absolute paths; the compiler wrapper fails on an unset `NIX_STORE`. The bintools setup hook appends `-L<input>/lib` (and `lib64`) to `NIX_LDFLAGS` plus the input's role suffix, empty for `buildInputs`, when the directory holds a `lib*` file; the linker wrapper turns those into `-L` and rpaths. The compiler wrapper splits `NIX_CFLAGS_COMPILE` into words on whitespace, without quoting, and puts the words after the command's own arguments.
- **Where.** `crates/breakbulk-unit/src/env.rs`: `PASSED_BASE` (`NIX_STORE`, `NIX_BUILD_TOP`, `TMPDIR`), `LINK_VARS`, `capture_layer` (other packages' `NIX_LDFLAGS` for a linking unit), `env-separators.json` (the flag lists), `CFlags` (`-frandom-seed` and `-ffile-prefix-map` words added to `NIX_CFLAGS_COMPILE`).
- **Upstream.** nixpkgs `1d06008` `pkgs/build-support/wrapper-common/utils.bash`, `badPath`; `cc-wrapper/cc-wrapper.sh` (`set -u`; the purity filter on `-n "$NIX_STORE"`; `extraAfter` with `$NIX_CFLAGS_COMPILE` unquoted); `bintools-wrapper/ld-wrapper.sh` (the purity filter, `-L` and rpaths); `bintools-wrapper/setup-hook.sh`, `bintoolsWrapper_addLDVars`. Checked for this page.
- **Holds for.** The pinned nixpkgs.
- **Pinned by.** `native-link-runs` (app's bin links a library only through foo-sys's capture's `NIX_LDFLAGS`, and runs with an empty environment through the rpath the linker wrapper recorded); `plan-sys-native` (openssl, cmake, bindgen and cc builds through captures); `unit-smoke` (a build script compiles C through the capture's compiler wrapper: the unit's `-frandom-seed` and `-ffile-prefix-map` reach the compiler as words, and the archive names its source only by the remapped path); `plan-c-seed`; `env-capture-vars` (`NIX_ENFORCE_PURITY=1`, `NIX_LDFLAGS` with the library's `-L`).
- **If it changes.** C compiles fail or lose their prefix maps, or a dependent's link misses a library or its rpath; the checks fail.

## Gaps

Assumptions that no flake check pins, or pins for some cases only. Each has an issue with the exit criterion "a test that fails if this assumption changes".

None at present.

Smaller unpinned details that are harmless if they change are noted in their entries: rustflags in `-C metadata` (U4), the incremental setting in `-C metadata` (U5), the `config`-over-`config.toml` rule (T6, guarded at plan time), and the non-Linux rows of G3.

## Keeping this page current

- A new place in the code that relies on Cargo or rustc behavior beyond a documented format gets an entry here, with its test, and a row in the summary table in the entry's place; the status line counts both. `docs-assumptions-summary` fails when the table, the entries and the counts disagree.
- When a new release joins the window (the rust-overlay versions in `tests/plan`, `tests/differential` and the version tables), update "Holds for".
- When an issue in [Gaps](#gaps) is closed, move the entry's test into "Pinned by".
