# The toolchain spec of one target platform, for one workspace.
# Repository-wide definitions (`targets.<triple>`) and a workspace's own
# (`workspaces.<ws>.targets.<triple>`) are both modules of this kind;
# `breakbulk.evalTargetSpec` evaluates them together once per (workspace,
# target), with `name` the triple, `workspaceToolchain` the workspace's
# toolchain and `toolchain` the target's (its `toolchain` option, resolved),
# then again with the `preset` they chose imported (see
# lib/modules/targets.nix for how the fields reach units).
{
  lib,
  name,
  config,
  pkgs,
  breakbulk,
  breakbulkPresets,
  workspaceToolchain,
  breakbulkPlanningPkgs,
  ...
}:
let
  inherit (lib) types mkOption;
  inherit (import ./toolchain.nix { inherit lib; }) toolchainType;

  targetTraits = import ../target-traits.nix { inherit lib; };
  util = import ../util.nix { inherit lib; };
  bt = import ./types.nix { inherit lib; };
  tool = types.nullOr (
    types.oneOf [
      types.str
      types.path
      types.package
    ]
  );
in
{
  options = {
    toolchain = mkOption {
      type = toolchainType {
        inherit pkgs;
        planningPkgs = breakbulkPlanningPkgs;
        forTarget = true;
        base = workspaceToolchain;
        option = "targets.${name}.toolchain";
      };
      default = { };
      example = lib.literalExpression ''
        # nixpkgs' rustc, with the standard library nixpkgs builds with it
        # for its aarch64 cross toolchain.
        { std = pkgsCross.aarch64-multiplatform.buildPackages.rustc.unwrapped; }
      '';
      description = ''
        The toolchain this target's plans build with. By default the
        workspace's ([`workspaces.<ws>.toolchain`](workspaces.md#workspacesnametoolchain)),
        whose rustc may lack the target's standard library: `std` adds
        it. Cargo runs one rustc for a plan's host units (build scripts,
        proc macros and their dependencies) and its target units, so:

        - With `std` alone, the target units build with the workspace's
          rustc and the added standard library, and the host units with
          the workspace's rustc as it is: they are the same derivations as
          in the workspace's other plans.
        - With a `rustc` of its own, the target's plans build every unit
          with it, host units included, which are then this target's
          own. Their linker is chosen for this rustc
          ([`workspaces.<ws>.host.linker`](workspaces.md#workspacesnamehostlinker)).

        Presets pick tools for this toolchain (its `facts`), so a preset
        sets none of it. The dev shell has the toolchain of
        [`devShell.target`](workspaces.md#workspacesnamedevshelltarget).
      '';
    };
    preset = mkOption {
      type = types.nullOr types.deferredModule;
      # A target whose preset needs no options gets it unless another
      # preset is set (`targetTraits.presetRule`): on Linux the native
      # target gets `presets.linux` (glibc `pkgs`) or
      # `presets.linuxStatic` (musl `pkgs`), so the native linker is
      # nixpkgs' wrapped cc, as on every other target, instead of rustc's
      # bundled rust-lld; a cross Linux, MinGW, wasip2 or UEFI target gets
      # the preset its triple determines.
      default =
        let
          d = targetTraits.defaultPreset {
            inherit pkgs;
            inherit (config) traits;
            triple = name;
          };
        in
        if d != null then breakbulkPresets.${d} else null;
      defaultText = lib.literalMD ''
        for the native triple, `breakbulk.lib.presets.linux` when the `pkgs`
        given to mkRepository is Linux with glibc,
        `breakbulk.lib.presets.linuxStatic` when it is Linux with musl
        (`pkgs.pkgsMusl`); for another Linux `-gnu` triple
        `breakbulk.lib.presets.linux`, a Linux `-musl` triple
        `breakbulk.lib.presets.linuxStatic`, a Windows `-gnu` or `-gnullvm`
        triple `breakbulk.lib.presets.windows`, `wasm32-wasip2`
        `breakbulk.lib.presets.wasmComponent`, a UEFI triple
        `breakbulk.lib.presets.uefi`, a bare-metal triple whose rustc spec
        links with lld `breakbulk.lib.presets.bareMetal`; `null` otherwise, which is an
        evaluation error for `-msvc`, macOS, Android and wasm32 without
        WASI unless `linker` is set
      '';
      example = lib.literalExpression "breakbulk.lib.presets.windows { inherit sdk; }";
      description = ''
        A toolchain preset: a module of this target spec, which the spec
        imports (`breakbulk.lib.presets.*`, a preset with its options bound,
        such as `breakbulk.lib.presets.windows { inherit sdk; }`, or a module
        of your own). It is evaluated once per workspace that builds this
        triple, with the module arguments `pkgs`, `name` (the triple) and
        `toolchain` (the target's `toolchain`, with its facts), and reads the target's other
        options (`config.traits`, `config.linkerKind`, …). The built-in
        presets set their fields with `lib.mkDefault` (lists
        concatenate; use `lib.mkForce` to replace one), so fields set
        here override them, and their `stages` field by field. Set
        `null` to use no preset on a target that has a default one, or
        that would need one (rustc's own linker choice and the C
        toolchain Cargo finds). The preset is chosen before it is
        imported, so a preset cannot choose another one.
      '';
    };
    traits = mkOption {
      type = types.attrsOf types.anything;
      default = { };
      apply =
        t:
        targetTraits.resolve {
          triple = name;
          traits = t;
        };
      example = lib.literalExpression ''
        # A board breakbulk has no built-in traits for (a custom target
        # spec): an ELF bare-metal target.
        { os = "none"; env = ""; abi = "eabihf"; }
      '';
      description = ''
        Facts about this target platform that override or extend the
        built-in ones breakbulk reads from the triple
        (`breakbulk.lib.targetTraits.resolve`); the option's value is the
        resolved traits, which presets read as `config.traits`. Every
        platform-dependent decision reads them: the linker kind, the
        default debug handling, the install layout and file names,
        debuginfo side files, the dynamic-library path of test processes,
        static linking. Base
        fields (`arch`, `vendor`, `os`, `env`, `abi`, `families`, as
        rustc's `target_*` cfg values) recompute the derived ones
        (`isLinux`, `objectFormat`, `executableSuffix`, `dylibPathVar`, …);
        derived fields set here win over the computed ones. The names
        tools give the target are derived fields too: `nixpkgsSystem`
        (the nixpkgs platform the presets import the target's package set
        for: a `pkgsCross` attribute name, or a `crossSystem` such as
        `{ config = "armv7l-unknown-linux-musleabihf"; }`), `zigArch`,
        `zigAbi` and `zigMcpu` (`zig cc -target`, `-mcpu`), `qemuArch` (qemu-user) and `xwinArch` (the
        msvc SDK's library directories); set one where a tool spells
        the target otherwise. A triple with
        no built-in traits (a custom target, a `.json` target spec given
        as `rustcTarget`, an uncommon OS) needs at least the base fields here; reading any
        trait of it otherwise fails with a message naming this option.
      '';
    };
    rustcTarget = mkOption {
      type = types.oneOf [
        types.path
        types.str
      ];
      default = name;
      defaultText = lib.literalMD "the target's name";
      example = lib.literalExpression "./boards/my-board.json";
      description = ''
        What rustc and Cargo are given as `--target`: the target's name (a
        triple rustc knows), or a `.json` target spec whose file is named
        after the target (`targets.my-board.rustcTarget =
        ./boards/my-board.json`). Cargo names a `.json` target by its file
        stem: it reads the target's configuration from
        `[target.my-board]` and `CARGO_TARGET_MY_BOARD_*`, and build
        scripts get `TARGET=my-board`. Everything breakbulk derives from
        the target (derivation names, `CC_<name>` and the other per-target
        variables, the Cargo config of `linker` and `rustflags`) uses the
        name, so a file with another stem is an error. Cargo gets a copy
        of the file named `<name>.json`. A `.json` target has no built-in
        traits; set `traits`.
      '';
    };
    packageSet = mkOption {
      type = types.nullOr types.raw;
      default = null;
      description = ''
        The nixpkgs package set for this platform: the target units'
        env capture uses its stdenv, and `packages.<name>.inputs`
        functions are called with it for target units. `null`: `pkgs`
        itself for the native triple; for any other triple there is no
        package set (msvc, wasm32-unknown-unknown), the env capture
        comes from the build platform, and package inputs are an
        error.
      '';
    };
    linker = mkOption {
      type = tool;
      default = null;
      description = ''
        The linker for this target's units (`target.<triple>.linker` in
        Cargo config). A store path. The preset sets it from
        `linkerKind`; a value here wins over both.
      '';
    };
    linkerKind = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "mold";
      apply =
        k:
        if k == null || config.linkerKinds ? ${k} then
          k
        else
          throw "breakbulk: targets.\"${name}\".linkerKind = \"${k}\" is not a linker kind; known: ${lib.concatStringsSep ", " (lib.attrNames config.linkerKinds)} (add one to `targets.\"${name}\".linkerKinds`)";
      description = ''
        Which kind of linker the preset builds for this target's units
        only: host units (build scripts, proc macros) take theirs from
        [`workspaces.<ws>.host`](workspaces.md#workspacesnamehost), even
        on the build machine's own triple. `null`: the linker rustc itself picks
        for the triple and Rust release, always through nixpkgs' wrapped
        C compiler: `lld` on Linux where rustc links with its bundled
        lld, `cc` (the C compiler's default, GNU ld) on other Linux
        targets; `lld-link`, `wasm-ld`, `wasm-component-ld` or
        `mingw-lld` on Windows, UEFI and wasm; on macOS from a Linux
        machine, `rust-lld` (the toolchain's own) or `ld64.lld` (nixpkgs',
        for a toolchain without one); `ndk` (the NDK's clang) on Android.
        A kind that cannot link for this
        target, or with the preset's other settings (`mold` with
        `crossLanguageLto`), is an evaluation error. The preset reads it,
        so it needs a `preset`. A name in `linkerKinds`.
      '';
    };
    linkerKinds = bt.linkerKindsOption;
    cc = mkOption {
      type = tool;
      default = null;
      description = "The C compiler build scripts use for this target (`CC_<triple>`).";
    };
    cxx = mkOption {
      type = tool;
      default = null;
      description = "The C++ compiler build scripts use for this target (`CXX_<triple>`).";
    };
    ar = mkOption {
      type = tool;
      default = null;
      description = "The archiver build scripts use for this target (`AR_<triple>`).";
    };
    cflags = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Flags for this target's C code (`CFLAGS_<triple>`).";
    };
    cxxflags = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Flags for this target's C++ code (`CXXFLAGS_<triple>`).";
    };
    bindgen.extraClangArgs = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = "Extra libclang arguments for bindgen (`BINDGEN_EXTRA_CLANG_ARGS_<triple>`).";
    };
    bindgen.libclang = mkOption {
      type = types.nullOr (types.either types.package types.str);
      default = null;
      example = lib.literalExpression "lib.getLib pkgs.llvmPackages_21.libclang";
      description = ''
        The libclang bindgen loads in this target's build-script runs: a
        package or directory whose `lib` directory holds it
        (`LIBCLANG_PATH`). The presets that set it pick the libclang of
        the LLVM they compile C with, unless the workspace's
        `Cargo.lock` has a bindgen release that cannot read it
        (`presetHelpers.chooseLibclang`). `null`: none is set, and
        clang-sys searches (an input such as
        `rustPlatform.bindgenHook` sets one).
      '';
    };
    cEnv = mkOption {
      type = types.raw;
      internal = true;
      visible = false;
      readOnly = true;
      description = "The per-target variables cc-rs and bindgen read, from `cc`, `cxx`, `ar`, `cflags`, `cxxflags`, `bindgen.extraClangArgs` and `bindgen.libclang`.";
    };
    rustflags = mkOption {
      type = types.listOf types.str;
      default = [ ];
      description = ''
        Extra rustflags for this target's units, passed to Cargo with
        `--config` under the key the project itself uses
        (`build.rustflags` or `target.<triple>.rustflags`), so both sets
        arrive. Host units never get them.
      '';
    };
    env = mkOption {
      type = bt.envAttrs;
      default = { };
      description = ''
        Environment added to this target's units only (layer 4 of the
        unit environment contract; which units are on which
        [side](../../explanation/configuration.md#host-and-target-sides)),
        never through Cargo's `[env]`, so build-script compiles and proc
        macros (host units) do not see it.
        ${bt.envNote}
      '';
    };
    envSeparators = mkOption {
      type = types.lazyAttrsOf bt.envSeparator;
      default = { };
      example = {
        CMAKE_PREFIX_PATH = ":";
      };
      description = ''
        The separator a variable's lists are joined with, by name, for
        this target's `env`. Without an entry, the built-in
        table's ([list variables](../unit-builder.md#list-variables)),
        else `:`.
      '';
    };
    runner = mkOption {
      type = bt.runner;
      default = null;
      example = lib.literalExpression ''
        {
          program = breakbulk.lib.runners.qemuUser { pkgs = pkgs.buildPackages; arch = "arm"; };
          args = [ "-L" "''${sysroot}" ];
        }
      '';
      description = ''
        The target runner: the program that runs this target's test
        binaries (wine, wasmtime, qemu-user, …), as Cargo's
        `target.<triple>.runner`. The preset sets it. Not the test runner
        ([`packages.<name>.test.runner`](packages.md#packagesnametestrunner)),
        which starts a binary in its run, under this one.

        ${bt.runnerNote}
      '';
    };
    canRunTests = mkOption {
      type = types.bool;
      default = config.runner != false;
      defaultText = lib.literalExpression "config.runner != false";
      description = ''
        Whether this target's test binaries can run here, through
        `runner` or on `testSystem`'s builders. When false, its test runs
        and doctests are not in `checks` and its test apps are not in
        `apps`; a test run built anyway fails, naming the options that
        would give it a runner.
      '';
    };
    testSystem = mkOption {
      type = types.nullOr types.str;
      default = null;
      example = "aarch64-linux";
      description = "The Nix system that runs this target's test runs, so Nix sends them to native builders. `null`: the build machine's.";
    };
    stdenv = mkOption {
      type = types.nullOr types.raw;
      default = null;
      example = lib.literalExpression "pkgs.clangStdenv";
      description = ''
        The stdenv whose setup hooks the target units' environment
        capture records (its C compiler, wrapper flags, hardening), for
        the base capture and every package's own. `null`: the package
        set's stdenv (`packageSet.stdenv`, or the build machine's for a
        target without a package set). It must build for this target.
        `presets.darwin` sets it, unless given `deploymentTarget`, to
        the build machine's with a hook that exports rustc's
        `MACOSX_DEPLOYMENT_TARGET`; a stdenv set here replaces that.
      '';
    };
    stages = mkOption {
      type = bt.stages;
      default = { };
      example = lib.literalExpression ''
        {
          # Strip the symbol tables too, after debug info is split off.
          stripAll = { after = "splitDebug"; run = breakbulk.lib.stageHelpers.strip { all = true; }; };
        }
      '';
      description = ''
        Post-link stages for this target's products, merged over the
        stages `debugInfo` inserts; a preset may define some (the wasm
        presets' wasm-bindgen and componentize chains, the darwin
        preset's `adhocSign`). Definitions merge field by field, as
        submodules do: `stages.wasmOpt.after = "mine"` keeps the preset's
        `run`. `null` removes a stage (`enable = false`). A stage runs
        before `install` and sees the flat link
        output, unless it is ordered after `install` (`after =
        "install"`, or after such a stage); then it sees the installed
        layout (`bin/`, `lib/`, `pkg/`), the place for wrappers and
        packaging. A stage with no `after` runs after the stages
        `debugInfo` inserts, unless it is ordered before one of them.
        Package settings (`packages.<name>.stages`) merge
        over these, a package's values winning at equal priority. Neither
        may remove the `splitDebug` or `strip` stage
        `debugInfo` inserts or add `splitDebug` where it inserts none; set
        `debugInfo` instead. `packDwo` is an ordinary stage: `null`
        removes it.
      '';
    };
    checks = mkOption {
      type = bt.checks;
      default = { };
      description = ''
        Checks on this target's products, where `on` names a stage
        (`linked` for the raw link output). They merge over the default
        checks every product gets: `noSourceReferences` (unless the
        variant's `sourcePaths` is `"keep"`) and `buildScriptFiles`.
        `buildScriptFiles` fails when a build script
        placed files next to the binaries (Cargo's `target/<profile>`,
        where `cargo run` finds them; libraries sdl2-sys `bundled` copies,
        Tauri's resources) and the product does not include them, which
        the `stageHelpers.buildScriptFiles` stage does (#23).
        `null` removes a check. Checks appear
        in `repo.checks` as `<ws>/<triple>/<pkg>/<name>`.
      '';
    };
    debugInfo = mkOption {
      type = types.nullOr (
        types.enum [
          "split"
          "keep"
          "strip"
        ]
      );
      default = null;
      example = "keep";
      description = ''
        What this target's products do with debug info,
        for every package of the target, because the units are shared.
        The stages each value puts first after `linked` are the traits'
        `debugStages` entry for it; a value the traits have no entry for
        is an evaluation error. A target of another format (wasm) gets
        "split" or "strip" by giving the entry, as
        `traits.debugStages.strip = [ { name = "strip"; run = …; } ]`.
        The built-in entries:

        - `"split"`: the `packDwo` and `splitDebug` stages, first after
          `linked`; `splitDebug` moves it to a `debug` output (`$debug/lib/debug/.build-id/…`); the
          target's links get a GNU build ID, and shipped units remap
          source paths only in panic messages, `file!()` and diagnostics,
          so the debug info names the real sources. ELF and Mach-O (no
          `packDwo`): on Apple targets the debug info is the link's
          `.dSYM`, which goes to the `debug` output, and the binary's
          debug map is removed.
        - `"keep"`: the `packDwo` stage on an ELF target, else none;
          every source path is remapped, so the debug info stays in the
          file without naming store paths. msvc's `.pdb` is a separate
          file already and goes to the `debug` output.
        - `"strip"`: the `strip` stage (`strip --strip-debug`), first
          after `linked`; every source path is remapped, and no `.dwo`
          file or packed `.dwp` ships. ELF and Mach-O. The stage still
          has a `debug` output whenever `linked` has one, which may be
          empty.

        `packDwo` packs the `.dwo` files of `split-debuginfo =
        "unpacked"` into `<file>.dwp` in the `debug` output.

        `null`: the target's traits' `debugInfo`: `"split"` on Linux
        and Android ELF targets and Apple targets, `"keep"` elsewhere.
      '';
    };
  };

  config = {
    cEnv =
      let
        e = util.tripleEnvSuffix name;
        flags = lib.concatStringsSep " ";
      in
      lib.filterAttrs (_: v: v != null) {
        "CC_${e}" = config.cc;
        "CXX_${e}" = config.cxx;
        "AR_${e}" = config.ar;
      }
      // lib.optionalAttrs (config.cflags != [ ]) {
        "CFLAGS_${e}" = flags config.cflags;
      }
      // lib.optionalAttrs (config.cxxflags != [ ]) {
        "CXXFLAGS_${e}" = flags config.cxxflags;
      }
      // lib.optionalAttrs (config.bindgen.extraClangArgs != [ ]) {
        "BINDGEN_EXTRA_CLANG_ARGS_${e}" = flags config.bindgen.extraClangArgs;
      }
      // lib.optionalAttrs (config.bindgen.libclang != null) {
        LIBCLANG_PATH = "${config.bindgen.libclang}/lib";
      };
    linkerKinds = lib.mapAttrs (
      _: lib.mapAttrs (_: lib.mkDefault)
    ) breakbulk.presetHelpers.builtinKinds;
    # Between a preset's defaults and a user's `linker`, which still wins:
    # without a preset nothing reads `linkerKind`.
    linker = lib.mkIf (config.linkerKind != null && config.preset == null) (
      lib.mkOverride 999 (
        throw "breakbulk: `targets.${name}.linkerKind` needs a `preset` on the target, which builds the linker of that kind"
      )
    );
  };
}
