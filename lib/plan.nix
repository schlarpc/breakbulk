# The plan derivation: skeleton + vendor directory + toolchain -> plan.json
# (docs/src/explanation/internals/planner.md).
#
#   plan = breakbulk.mkPlan pkgs {
#     skeleton;              # breakbulk.mkSkeleton output (repository-root shaped)
#     wsDir = "";            # the workspace, relative to the repository root
#     vendor;                # breakbulk.mkVendor output
#     cargo; rustc;          # the toolchain (rustc provides bin/rustc and bin/rustdoc)
#     tools;                 # breakbulk.mkTools pkgs
#     argv = [ "test" ];     # the traced Cargo command (lib/cargo-commands.nix)
#     kind = "build";        # the plan's kind: "test", "bench", "doc" (a label)
#     mode = "build";        # or "check" (the variant's; a label)
#     rustcWrapper = null;   # Cargo's build.rustc-wrapper (an executable path)
#     rustcWorkspaceWrapper = null;  # build.rustc-workspace-wrapper
#     wrapperEnv = { };      # env kept only where the workspace wrapper runs
#     variantOption = null;  # where the variant is set, for messages
#     target = "x86_64-unknown-linux-gnu";
#     profile = "dev";
#     # The Cargo commands traced into one plan (lib/cargo-commands.nix):
#     # each `{ packages = [ ]; features = [ ]; allFeatures = false;
#     # noDefaultFeatures = false; }`, `packages = [ ]` meaning --workspace.
#     invocations = [ { } ];
#     configs = [ ];         # extra --config files or values (toolchain spec)
#     cargoConfig = null;    # the variant's Cargo config file (TOML), or null
#     capabilities = null;   # the toolchain's capabilities (null: toolchainFacts')
#     trimPaths = "auto";    # Cargo's trim-paths: "auto", "on" or "off"
#     # Planning for units built on another system (lib/planning.nix
#     # forPlan): their host triple, and each store path built for this
#     # plan's system (`cargo`, `rustc`, a custom target's spec) with the
#     # units' build of it.
#     host = null;
#     storePaths = [ { planning = "/nix/store/…"; unit = "/nix/store/…"; } ];
#     # The same for host units only, when another toolchain builds them
#     # (a target's toolchain that adds a standard library to the
#     # workspace's): applied first.
#     hostStorePaths = [ ];
#   };
#   "${plan}/plan.json"
#
# The derivation runs sandboxed like any other. The skeleton is copied to
# $NIX_BUILD_TOP/skeleton, which is /build/skeleton with the default
# sandbox-build-dir: the canonical location ("Fixed skeleton location").
# breakbulk-plan fails when the skeleton is elsewhere and a path crate lies
# outside the workspace root, because Cargo would then hash its absolute
# path into `-C metadata`.
{
  lib,
  toolchainFacts,
  util,
}:
{
  mkPlan =
    pkgs:
    {
      skeleton,
      wsDir ? "",
      vendor,
      cargo,
      rustc,
      tools,
      argv,
      kind ? "build",
      target,
      profile ? "dev",
      invocations ? [ { } ],
      configs ? [ ],
      # The variant's own Cargo configuration (`cargoConfig`), a TOML file:
      # Cargo gets it with `--config`, and the planner's reader of the
      # project's config takes it as the highest layer.
      cargoConfig ? null,
      # The toolchain spec for the planner (crates/breakbulk-plan/src/spec.rs):
      # { rustflags; linker; hostLinker; }, or null. Passed without string
      # context: planning never runs the tools it names.
      spec ? null,
      name ? "breakbulk-plan",
      mode ? "build",
      rustcWrapper ? null,
      rustcWorkspaceWrapper ? null,
      wrapperEnv ? { },
      variantOption ? null,
      # The toolchain's capabilities (lib/toolchain-facts.nix), or null for
      # toolchainFacts' own for this rustc and cargo.
      capabilities ? null,
      # Cargo's trim-paths: "auto" (on when the toolchain
      # has it, unless the project declares it), "on" or "off".
      trimPaths ? "auto",
      # The planning machine's dynamic-library path variable, `{ var; sep; }`
      # (testRuns.dylibPathOf of its target traits): the plan's `dylibPath`.
      dylibPath,
      # The units' host triple when they build on another system than this
      # plan, or null. Strings without context, as `spec`'s: planning never
      # runs the units' toolchain.
      host ? null,
      storePaths ? [ ],
      hostStorePaths ? [ ],
    }:
    let
      inv =
        i:
        {
          packages = [ ];
          features = [ ];
          allFeatures = false;
          noDefaultFeatures = false;
        }
        // i;
      # One command as the flags of its own; several as `--invocation`
      # each.
      invocationArgs =
        if lib.length invocations == 1 then
          let
            i = inv (lib.head invocations);
          in
          lib.concatMap (f: [
            "--features"
            f
          ]) i.features
          ++ lib.optional i.allFeatures "--all-features"
          ++ lib.optional i.noDefaultFeatures "--no-default-features"
          ++ lib.concatMap (p: [
            "-p"
            p
          ]) i.packages
        else
          lib.concatMap (i: [
            "--invocation"
            (builtins.toJSON (inv i))
          ]) invocations;
      caps =
        if capabilities != null then
          capabilities
        else
          (toolchainFacts.of { inherit pkgs rustc cargo; }).capabilities;
      args = [
        "--cargo"
        "${cargo}/bin/cargo"
        "--rustc"
        "${rustc}/bin/rustc"
        "--rustdoc"
        "${rustc}/bin/rustdoc"
        "--shim"
        "${tools.breakbulk-shim}/bin/breakbulk-shim"
        "--workspace"
        wsDir
        "--canonical-root"
        "/build/skeleton"
        "--kind"
        kind
        "--target"
        target
        "--profile"
        profile
        "--config"
        "${vendor.configFile}"
        "--forbid"
        "${vendor.dir}"
        "--capabilities"
        (toolchainFacts.capabilitiesFile caps)
        "--dylib-path-var"
        dylibPath.var
        "--dylib-path-sep"
        dylibPath.sep
      ]
      ++ lib.optionals (vendor.cratesIo != null) [
        "--crates-io-source"
        vendor.cratesIo.source
        "--crates-io-directory"
        vendor.cratesIo.directory
      ]
      ++ lib.concatMap (a: [
        "--cargo-arg"
        a
      ]) argv
      ++ lib.optionals (mode != "build") [
        "--mode"
        mode
      ]
      ++ lib.optionals (trimPaths != "auto") [
        "--trim-paths"
        trimPaths
      ]
      ++ lib.optionals (rustcWrapper != null) [
        "--rustc-wrapper"
        "${rustcWrapper}"
      ]
      ++ lib.optionals (rustcWorkspaceWrapper != null) [
        "--rustc-workspace-wrapper"
        "${rustcWorkspaceWrapper}"
      ]
      ++ lib.concatLists (
        lib.mapAttrsToList (k: v: [
          "--wrapper-env"
          "${k}=${v}"
        ]) wrapperEnv
      )
      ++ lib.optionals (variantOption != null) [
        "--variant-option"
        variantOption
      ]
      ++ invocationArgs
      ++ lib.concatMap (c: [
        "--config"
        "${c}"
      ]) configs
      ++ lib.optionals (cargoConfig != null) [
        "--cargo-config"
        "${cargoConfig}"
      ]
      ++ lib.optionals (spec != null) [
        "--spec"
        (builtins.toFile "breakbulk-spec.json" (util.devirtualizeAndDiscard (builtins.toJSON spec)))
      ]
      ++ lib.optionals (host != null) [
        "--host"
        host
      ]
      ++ lib.concatMap (p: [
        "--store-path"
        (util.devirtualizeAndDiscard "${p.planning}=${p.unit}")
      ]) storePaths
      ++ lib.concatMap (p: [
        "--host-store-path"
        (util.devirtualizeAndDiscard "${p.planning}=${p.unit}")
      ]) hostStorePaths;
    in
    pkgs.runCommand "${name}-${kind}"
      {
        passthru = {
          inherit
            kind
            target
            profile
            mode
            ;
        };
      }
      ''
        cp -r --no-preserve=mode ${skeleton} "$NIX_BUILD_TOP/skeleton"
        mkdir -p $out
        ${tools.breakbulk-plan}/bin/breakbulk-plan ${lib.escapeShellArgs args} \
          --skeleton "$NIX_BUILD_TOP/skeleton" \
          --scratch "$NIX_BUILD_TOP/scratch" \
          --forbid "$NIX_BUILD_TOP" \
          --forbid "$HOME" \
          --out $out/plan.json
      '';

  # A `cargo` that answers `cargo metadata --format-version 1`, with or
  # without `--no-deps`, for one workspace, and runs the toolchain's
  # `cargo` for anything else: the `CARGO` of the units a workspace
  # wrapper that runs `cargo metadata` runs on (clippy's `cargo` lint group,
  # through cargo_metadata's `MetadataCommand`, which takes `$CARGO` and
  # passes exactly these arguments; `wrapperConfig.cargoMetadata`). Cargo
  # cannot load the workspace from a unit's source view, which holds one
  # member, and a view with every member's manifest and targets would
  # rebuild every unit it is given on any edit to them; this runs Cargo
  # once, over the planning skeleton and the vendor directory, which have
  # everything `cargo metadata` reads. The paths in it are the skeleton's,
  # which clippy's lints do not read.
  #
  #   breakbulk.mkMetadataCargo pkgs { skeleton; wsDir; vendor; cargo; rustc; }
  #   "''${drv}/bin/cargo"
  mkMetadataCargo =
    pkgs:
    {
      skeleton,
      wsDir ? "",
      vendor,
      cargo,
      rustc,
      name ? "breakbulk-metadata-cargo",
    }:
    pkgs.runCommand name { } ''
      cp -r --no-preserve=mode ${skeleton} "$NIX_BUILD_TOP/skeleton"
      cd "$NIX_BUILD_TOP/skeleton"/${lib.escapeShellArg wsDir}
      export HOME="$NIX_BUILD_TOP/home" CARGO_HOME=${vendor.cargoHome} RUSTC=${rustc}/bin/rustc
      mkdir -p $out/bin
      ${cargo}/bin/cargo metadata --format-version 1 --frozen --no-deps > $out/metadata-no-deps.json
      ${cargo}/bin/cargo metadata --format-version 1 --frozen > $out/metadata.json
      cat > $out/bin/cargo <<EOF
      #!${pkgs.runtimeShell}
      if [ "\$#" = 3 ] || { [ "\$#" = 4 ] && [ "\$4" = --no-deps ]; }; then
        if [ "\$1 \$2 \$3" = "metadata --format-version 1" ]; then
          exec ${pkgs.coreutils}/bin/cat $out/metadata\''${4:+-no-deps}.json
        fi
      fi
      exec ${cargo}/bin/cargo "\$@"
      EOF
      chmod +x $out/bin/cargo
      exit 0
    '';

  # The dev shell's `cargo-env.json`: the native toolchain spec as Cargo
  # environment configuration, as the planner passes it with `--config`
  # (crates/breakbulk-plan/src/spec.rs `CargoEnv`), and
  # CARGO_PROFILE_<P>_TRIM_PATHS=all for each of `profiles` (the build and
  # the test plan's) when the planner would turn Cargo's
  # trim-paths on (the same rule, from the workspace root's
  # Cargo.toml and the config files, read as TOML; a file that does not
  # parse is a warning; the toolchain's `trimPaths` capability). Computed
  # apart from the plan, from those files and `rustc --print cfg` only, so
  # the dev shell still opens while a manifest is broken and planning fails.
  #
  #   breakbulk.mkCargoEnv pkgs { configSkeleton; wsDir; rustc; tools; target; spec; capabilities; profiles; trimPaths; }
  #   "''${drv}/cargo-env.json"
  mkCargoEnv =
    pkgs:
    {
      # lib/skeleton.nix mkConfigSkeleton: the config files only.
      configSkeleton,
      wsDir ? "",
      rustc,
      tools,
      target,
      spec ? null,
      name ? "breakbulk-cargo-env",
      # With the toolchain's capabilities (lib/toolchain-facts.nix): the
      # trim-paths variable for each of `profiles` (mkPlan's `trimPaths`).
      # Without: none.
      capabilities ? null,
      profiles ? [ "dev" ],
      trimPaths ? "auto",
    }:
    let
      args = [
        "--cargo-env-only"
        "--rustc"
        "${rustc}/bin/rustc"
        "--workspace"
        wsDir
        "--target"
        target
      ]
      ++ lib.optionals (capabilities != null) [
        "--capabilities"
        (toolchainFacts.capabilitiesFile capabilities)
        "--trim-paths"
        trimPaths
      ]
      ++ lib.optionals (capabilities != null) (
        lib.concatMap (p: [
          "--profile"
          p
        ]) profiles
      )
      ++ lib.optionals (spec != null) [
        "--spec"
        (builtins.toFile "breakbulk-spec.json" (util.devirtualizeAndDiscard (builtins.toJSON spec)))
      ];
    in
    pkgs.runCommand name { } ''
      cp -r --no-preserve=mode ${configSkeleton} "$NIX_BUILD_TOP/skeleton"
      mkdir -p $out
      ${tools.breakbulk-plan}/bin/breakbulk-plan ${lib.escapeShellArgs args} \
        --skeleton "$NIX_BUILD_TOP/skeleton" \
        --scratch "$NIX_BUILD_TOP/scratch" \
        --cargo-env $out/cargo-env.json
    '';

  # The project's `build.target` (breakbulk-plan --build-target-only), from
  # the same config files as mkCargoEnv; read by import-from-derivation to
  # choose a workspace's default target (`workspaces.<ws>.defaultTarget`).
  #   breakbulk.mkBuildTarget pkgs { configSkeleton; wsDir; tools; }
  #   "''${drv}/build-target.json"   { "buildTarget": [ … ] | null }
  mkBuildTarget =
    pkgs:
    {
      configSkeleton,
      wsDir ? "",
      tools,
      name ? "breakbulk-build-target",
    }:
    pkgs.runCommand name { } ''
      cp -r --no-preserve=mode ${configSkeleton} "$NIX_BUILD_TOP/skeleton"
      mkdir -p $out
      ${tools.breakbulk-plan}/bin/breakbulk-plan --build-target-only \
        --skeleton "$NIX_BUILD_TOP/skeleton" --workspace ${lib.escapeShellArg wsDir} \
        --out $out/build-target.json
    '';
}
