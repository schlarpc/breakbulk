# breakbulk's evaluation-time Nix library.
#
#   breakbulk = import ./lib { inherit lib; };
#
# Pure parts (no pkgs): util, lockfile, manifest, roots, sourceViews,
# skeleton.describe. Parts that create derivations take pkgs:
#   breakbulk.envCapture.forPackage { pkgs; platform; name; nativeInputs; inputs; }
#   breakbulk.mkFetch pkgs { registries; git; crateSources; }
#   breakbulk.mkVendor pkgs { fetch; entries; ... }
#   breakbulk.mkSkeleton pkgs { root; wsDir; }
#   breakbulk.xwinSdk { pkgs; crt; sdk; arches; hash; }   (unfree; FOD)
#   breakbulk.appleSdk { pkgs; version; }   (unfree; nixpkgs' FOD)
#   breakbulk.androidNdk { pkgs; version; }   (unfree; androidenv's archive)
#   breakbulk.wasmBindgen.forLockfile { pkgs; lockfile; }
#   breakbulk.mkProduct { name; linked; stages; checks; target; pkgs; … }
#     (= breakbulk.stages.mkProduct; helpers in breakbulk.stageHelpers)
# Instantiation (IFD mode; no pkgs): breakbulk.instantiate { ... },
# breakbulk.predictedRoots { ... }, breakbulk.planRoots { ... } (the
# prediction, or the `roots` option's names). Dynamic-derivation mode:
# breakbulk.dynamic.{instantiate, mkBreakbulkDrv, available}
# (lib/dynamic.nix). The Nix features each uses, and their gates:
# breakbulk.nixFeatures (lib/nix-features.nix).
# Planning and the minimal end-to-end entry:
#   breakbulk.mkTools pkgs                breakbulk's own binaries
#   breakbulk.defaultTools pkgs           the ones mkRepository uses without
#                                         `tools` (see `defaultTools` below)
#   breakbulk.mkPlan pkgs { ... }         the plan derivation (lib/plan.nix)
#   breakbulk.mkCargoEnv pkgs { ... }     the dev shell's cargo-env.json (lib/plan.nix)
#   breakbulk.mkBuildTarget pkgs { ... }  the project's build.target (lib/plan.nix)
#   breakbulk.mkMetadataCargo pkgs { ... }  a `cargo` answering `cargo metadata` (lib/plan.nix)
#   breakbulk.planning                    planning on another system (lib/planning.nix)
# The module-system entry point:
#   breakbulk.mkRepository { pkgs; root; modules; }  (lib/repository.nix)
#   breakbulk.modules           the option declarations (lib/modules)
#   breakbulk.sysDefaults       the curated -sys crate settings, by name
#   breakbulk.sysDefaultsDependents  the curated settings for a crate's
#                               dependents, by the crate's name
#   breakbulk.versionReq        Cargo version requirements (matches req ver)
#   breakbulk.whenVersion req m package settings `m` for matching versions only
#   breakbulk.acceptsFeature member f  whether `cargo -p <member> --features f`
#                               takes `f` (`member`: workspaces.<ws>.members.<name>)
#   breakbulk.packageSettings   the evaluation of package settings layers
#   breakbulk.sourceSteps       the constructors of the built-in `sources` entries
#   breakbulk.flakeModule       a flake-parts module wrapping mkRepository
# Toolchains: breakbulk.presets.<name> (lib/presets: target-spec modules),
#   breakbulk.evalTargetSpec { pkgs; triple; toolchain; modules; },
#   breakbulk.targetToolchain (lib/target-toolchain.nix: a target's toolchain),
#   breakbulk.presetHelpers (the functions presets are built from),
#   breakbulk.runners (lib/runners.nix), breakbulk.llvmVersions.
# Tests: breakbulk.testRuns.mkTestRuns { ... } (test runs and doctests),
#   breakbulk.testApps.mkTestApps { ... } (test apps, for `nix run`),
#   breakbulk.wrappers.<name> { … } (ready-made test wrappers, lib/wrappers.nix),
#   breakbulk.testRunners.{direct, nextest} (test runners, lib/test-runners.nix)
{
  lib,
  # breakbulk's own locked nixpkgs (the flake's `nixpkgs` input), or null
  # (`import ./lib` without a flake).
  nixpkgs ? null,
}:
let
  util = import ./util.nix { inherit lib; };
  featureGates = import ./nix-features.nix { inherit lib; };
  checkGroups = import ./check-groups.nix { inherit lib util; };
  targetTraits = import ./target-traits.nix { inherit lib; };
  lockfile = import ./lockfile.nix { inherit lib util; };
  manifest = import ./manifest.nix { inherit lib util; };
  roots = import ./roots.nix { inherit lib util manifest; };
  sourceViews = import ./source-views.nix { inherit lib util manifest; };
  envCapture = import ./env-capture.nix { inherit lib; };
  skeleton = import ./skeleton.nix {
    inherit
      lib
      util
      manifest
      roots
      ;
  };
  instantiateLib = import ./instantiate.nix { inherit lib featureGates util; };
  inherit (instantiateLib)
    instantiate
    predictedRoots
    planRoots
    ;
  wasmBindgen = import ./wasm-bindgen.nix { inherit lib lockfile; };
  stages = import ./stages.nix {
    inherit
      lib
      util
      wasmBindgen
      targetTraits
      featureGates
      ;
  };
  testRuns = import ./test-runs.nix {
    inherit
      lib
      stages
      util
      targetTraits
      runners
      featureGates
      ;
  };
  products = import ./products.nix {
    inherit
      lib
      stages
      targetTraits
      featureGates
      ;
  };
  buildScriptPaths = import ./build-script-paths.nix { inherit lib; };
  packageSettings = import ./package-settings.nix {
    inherit lib;
    inherit (stages) helpers;
  };
  versionReq = import ./modules/version-req.nix { inherit lib; };
  variants = import ./variants.nix { inherit lib manifest; };
  cargoCommands = import ./cargo-commands.nix { inherit lib manifest; };
  testApps = import ./test-apps.nix {
    inherit lib;
    testRunsLib = testRuns;
  };
  dynamic = import ./dynamic.nix {
    inherit
      lib
      instantiateLib
      util
      featureGates
      ;
  };
  llvmVersions = import ./llvm-versions.nix { inherit lib util toolchainFacts; };
  wasiSdk = import ./wasi-sdk.nix { inherit lib util toolchainFacts; };
  toolchainFacts = import ./toolchain-facts.nix {
    inherit
      lib
      util
      llvmVersions
      wasiSdk
      featureGates
      ;
  };
  runners = import ./runners.nix { inherit lib; };
  planningLib = import ./planning.nix { inherit lib util targetTraits; };
  targetToolchain = import ./target-toolchain.nix { inherit lib toolchainFacts planningLib; };
  inherit (import ./modules/toolchain.nix { inherit lib; }) toolchainType;
  wrappers = import ./wrappers.nix { inherit lib util; };
  testRunners = import ./test-runners.nix { inherit lib util; };
  presetsLib = import ./presets {
    inherit
      lib
      util
      targetTraits
      toolchainFacts
      llvmVersions
      runners
      wasiSdk
      appleSdk
      androidNdk
      ;
    stageHelpers = stages.helpers;
  };
  inherit (presetsLib) presets;
  appleSdk = import ./apple-sdk.nix { inherit lib; };
  androidNdk = import ./android-ndk.nix { inherit lib; };

  # The spec of one target (lib/modules/target-spec.nix) with `toolchain`
  # (a workspace's: `{ rustc; cargo; facts; … }`, the rest its defaults):
  # `modules` (the repository's and the workspace's definitions)
  # evaluated, then again with the `preset` they chose imported. Not one
  # evaluation: a module's imports cannot depend on the options it
  # defines. `first` is the evaluation before the preset. `toolchain` of
  # the result is the target's (lib/target-toolchain.nix), from the
  # definitions before the preset: presets read it, so none sets it. The
  # module argument `toolchain` is that, with the facts resolved
  # (`toolchainFacts.of`, with `facts` as overrides).
  evalTargetSpec =
    {
      pkgs,
      triple,
      toolchain ? { },
      modules ? [ ],
      specialArgs ? { },
      # The workspace the spec is for, `{ name; tools; lock; }`
      # (mkRepository passes it; `lock` its Cargo.lock entries), or null:
      # presets read its tools (wasmWeb's runner) and its lock (the
      # libclang choice).
      workspace ? null,
      # The planning package set (`planning.pkgs`), where the toolchain's
      # `planning` build is probed for facts; null: the toolchain itself.
      planningPkgs ? null,
    }:
    let
      pp = if planningPkgs == null then pkgs else planningPkgs;
      # The workspace's toolchain with its options' defaults, as the
      # target's toolchain defaults to it.
      workspaceToolchain =
        (lib.evalModules {
          modules = [
            {
              options.toolchain = lib.mkOption {
                type = toolchainType {
                  inherit pkgs;
                  planningPkgs = pp;
                  option = "workspaces.<ws>.toolchain";
                };
                default = { };
              };
              config.toolchain = toolchain;
            }
          ];
        }).config.toolchain;
      resolved = targetToolchain.resolve {
        inherit pkgs planningPkgs triple;
        workspace = workspaceToolchain;
        target = first.config.toolchain;
      };
      first = lib.evalModules {
        modules = [ ./modules/target-spec.nix ] ++ modules;
        specialArgs = {
          inherit pkgs workspace workspaceToolchain;
          breakbulkPlanningPkgs = pp;
          toolchain = resolved;
          name = triple;
          breakbulk = self;
          breakbulkPresets = presets;
        }
        // util.checkSpecialArgs {
          what = "evalTargetSpec";
          names = [
            "pkgs"
            "workspace"
            "workspaceToolchain"
            "breakbulkPlanningPkgs"
            "toolchain"
            "name"
            "breakbulk"
            "breakbulkPresets"
          ];
          inherit specialArgs;
        };
      };
      inherit (first.config) preset;
    in
    first.extendModules { modules = lib.optional (preset != null) preset; }
    // {
      inherit first;
      toolchain = resolved;
    };

  mkFetch =
    pkgs:
    import ./fetch.nix {
      inherit
        lib
        pkgs
        util
        featureGates
        lockfile
        manifest
        ;
    };

  mkVendor =
    pkgs:
    (import ./vendor.nix {
      inherit
        lib
        pkgs
        util
        lockfile
        manifest
        ;
    }).mkVendor;

  mkTools = import ./tools.nix { inherit lib; };

  # The tools mkRepository uses unless given `tools` (#41):
  # built with breakbulk's own locked nixpkgs for the build platform, so
  # they are the same store paths in every project at a given breakbulk
  # version, whatever nixpkgs the project uses (and a binary cache of them
  # works for everyone). `legacyPackages` is evaluated once per system and
  # shared by every repository in the evaluation. Without a locked
  # nixpkgs (`import ./lib`), or for a system it has no packages for, the
  # tools are built with `pkgs`, as `mkTools pkgs`. A flake consumer who
  # wants their own nixpkgs sets `inputs.breakbulk.inputs.nixpkgs.follows`,
  # or passes `tools = breakbulk.mkTools pkgs`.
  defaultTools =
    pkgs:
    let
      system = pkgs.stdenv.buildPlatform.system;
    in
    if nixpkgs != null && nixpkgs ? legacyPackages.${system} then
      mkTools nixpkgs.legacyPackages.${system}
    else
      mkTools pkgs;
  inherit (import ./plan.nix { inherit lib toolchainFacts util; })
    mkPlan
    mkCargoEnv
    mkMetadataCargo
    mkBuildTarget
    ;

  # mkRepository's per-(workspace, target, variant) function. It is not
  # exported: its arguments are mkRepository's internals, not an interface.
  # tests/lib/workspace.nix builds it from the same parts.
  mkWorkspace = import ./workspace.nix {
    inherit
      lib
      util
      lockfile
      roots
      sourceViews
      envCapture
      skeleton
      instantiate
      planRoots
      mkFetch
      mkVendor
      defaultTools
      mkPlan
      mkCargoEnv
      mkMetadataCargo
      planningLib
      testRuns
      testApps
      dynamic
      toolchainFacts
      featureGates
      packageSettings
      cargoCommands
      manifest
      ;
    targetTraitsLib = targetTraits;
  };

  mkRepository = import ./repository.nix {
    inherit
      lib
      util
      lockfile
      manifest
      envCapture
      mkFetch
      mkVendor
      defaultTools
      mkWorkspace
      dynamic
      products
      buildScriptPaths
      presets
      targetTraits
      toolchainFacts
      featureGates
      planningLib
      ;
    variantsLib = variants;
    breakbulkLib = self;
  };
  self = {
    # `breakbulk.lib.<x>` reads the same whether `breakbulk` is the flake
    # (in flake.nix, where an inline module closes over the input) or this
    # library (the module argument in a module file), so one snippet works
    # in both places.
    lib = self;
    inherit
      mkRepository
      instantiate
      predictedRoots
      planRoots
      util
      lockfile
      manifest
      roots
      sourceViews
      skeleton
      envCapture
      mkFetch
      mkVendor
      mkTools
      defaultTools
      mkPlan
      mkCargoEnv
      mkMetadataCargo
      mkBuildTarget
      dynamic
      checkGroups
      evalTargetSpec
      cargoCommands
      ;
    nixFeatures = featureGates;
    planning = planningLib;
    inherit targetToolchain;
    # The constructors of the built-in `sources` entries.
    sourceSteps = sourceViews.steps;

    mkSkeleton = skeleton.mkSkeleton;

    modules = import ./modules;
    # imports = [ breakbulk.lib.flakeModule ]; in a flake-parts flake.
    flakeModule = import ./modules/flake-parts.nix { inherit mkRepository; };
    sysDefaults = (import ./sys-defaults.nix { inherit lib; }).modules;
    sysDefaultsDependents = import ./sys-defaults-dependents.nix { inherit lib; };
    inherit versionReq packageSettings;

    # `packages.<name> = breakbulk.whenVersion ">=0.42" { … }`: package
    # settings for the locked versions that match a Cargo version
    # requirement only. Any module: the condition is on its import.
    whenVersion =
      req: module:
      if !versionReq.isReq req then
        throw "breakbulk.whenVersion: `${req}` is not a Cargo version requirement"
      else
        { package, ... }: { imports = lib.optional (versionReq.matches req package.version) module; };

    inherit (manifest) acceptsFeature;

    xwinSdk = import ./xwin-sdk.nix { inherit lib; };
    inherit appleSdk androidNdk;

    inherit
      wasmBindgen
      stages
      testRuns
      testApps
      wrappers
      testRunners
      products
      variants
      ;

    # Toolchain presets: breakbulk.presets.{linux, linuxStatic,
    # linuxPortable, windows, darwin, android, wasmWeb, wasmComponent, uefi}, named for their
    # purpose, the mechanism from the triple; runners; the Rust to
    # LLVM version table; the Rust to wasi-sdk table (lib/wasi-sdk.nix).
    # The functions presets are built from: `chooseLinker`, `linkerKind`,
    # `targetPkgsFor`, ….
    # Target traits (lib/target-traits.nix): `resolve { triple; traits; }`,
    # `parse`, `nativeTriple`, `rustcTargetArg`.
    presetHelpers = presetsLib.helpers;
    inherit
      targetTraits
      presets
      runners
      llvmVersions
      wasiSdk
      toolchainFacts
      ;
    inherit (stages) mkProduct;
    stageHelpers = stages.helpers;
  };
in
self
