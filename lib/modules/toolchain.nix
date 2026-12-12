# The options of a Rust toolchain: a workspace's
# (`workspaces.<ws>.toolchain`, defaults nixpkgs') and a target's
# (`targets.<triple>.toolchain`, defaults the workspace's, plus `std`).
# lib/target-toolchain.nix makes what each plan builds with from these.
{ lib }:
let
  inherit (lib) types mkOption;
  util = import ../util.nix { inherit lib; };
  planningLib = import ../planning.nix {
    inherit lib util;
    targetTraits = import ../target-traits.nix { inherit lib; };
  };

  capabilityDocs = {
    remapPathScope = ''
      rustc takes `--remap-path-scope` (default: rustc 1.95 or later).
      Without it, every unit remaps every path scope, so debug info names
      no real source paths even where it is split off.
    '';
    trimPaths = ''
      Cargo has the `trim-paths` profile setting (default: Cargo 1.101 or
      later, nightly 1.101 included). The planner then turns it on when the
      project has not.
    '';
  };
in
{
  # The submodule type. `base`: the workspace's toolchain (its evaluated
  # options) for a target's (`forTarget`), whose options default to it;
  # a workspace's defaults to nixpkgs'. `option`: where it is set, for
  # messages and docs. `base` is read only by the defaults, so the options'
  # documentation needs none.
  toolchainType =
    {
      pkgs,
      planningPkgs,
      forTarget ? false,
      base ? null,
      option,
    }:
    let
      # What the workspace's toolchain has for `name`, when `tc`'s
      # `field` is the workspace's too.
      inherited = tc: field: forTarget && tc.${field} == base.${field};
    in
    types.submodule (tc: {
      options = {
        rustc = mkOption {
          type = types.package;
          default = if forTarget then base.rustc else pkgs.rustc;
          defaultText =
            if forTarget then
              lib.literalMD "the workspace's (`workspaces.<ws>.toolchain.rustc`)"
            else
              lib.literalExpression "pkgs.rustc";
          description = "rustc (with `bin/rustc` and `bin/rustdoc`).";
        };
        cargo = mkOption {
          type = types.package;
          default = if forTarget then base.cargo else pkgs.cargo;
          defaultText =
            if forTarget then
              lib.literalMD "the workspace's (`workspaces.<ws>.toolchain.cargo`)"
            else
              lib.literalExpression "pkgs.cargo";
          description = "cargo (with `bin/cargo`).";
        };
        clippy = mkOption {
          type = types.package;
          # Derivations compare by output path. A toolchain other
          # than nixpkgs' (rust-overlay, fenix's combined ones)
          # carries its own clippy-driver; nixpkgs' clippy is built
          # for nixpkgs' rustc only.
          default =
            if inherited tc.config "rustc" then
              base.clippy
            else if tc.config.rustc == pkgs.rustc then
              pkgs.clippy
            else
              tc.config.rustc;
          defaultText = lib.literalExpression (
            lib.optionalString forTarget "if rustc is the workspace's then the workspace's clippy else "
            + "if rustc == pkgs.rustc then pkgs.clippy else rustc"
          );
          description = ''
            clippy (with `bin/clippy-driver`), for clippy variants
            ([`breakbulk.lib.variants.clippy`](../presets.md#clippy)).
            It must be built for the same rustc: planning compares
            `clippy-driver <rustc> --print sysroot` with rustc's
            sysroot and fails when they differ. The default is
            nixpkgs' clippy with nixpkgs' rustc, and `rustc` itself
            otherwise, as a rustup-style toolchain with the clippy
            component (rust-overlay's default profile, fenix's
            `toolchain`) has `bin/clippy-driver`.
          '';
        };
        planning = mkOption {
          type = types.submodule (p: {
            options =
              lib.genAttrs
                [
                  "rustc"
                  "cargo"
                  "clippy"
                ]
                (
                  n:
                  mkOption {
                    type = types.package;
                    default =
                      if inherited tc.config n then
                        base.planning.${n}
                      else
                        planningLib.toolchainDefault {
                          inherit pkgs planningPkgs;
                          toolchain = tc.config;
                          planning = p.config;
                          name = n;
                          option = "${option}.planning.${n}";
                        };
                    defaultText = lib.literalMD (
                      lib.optionalString forTarget "the workspace's when `${n}` is the workspace's; else "
                      + "`${n}` when [`planning.pkgs`](repository.md#planningpkgs) is for the units' system; "
                      + "on another system, `planning.pkgs.${n}` when `${n}` is `pkgs.${n}`"
                      + lib.optionalString (n == "clippy") ", and `planning.rustc` when `clippy` is `rustc`"
                      + "; else required"
                    );
                    description = "The ${
                      if forTarget then "target's" else "workspace's"
                    } `${n}` built for the planning system.";
                  }
                )
              // {
                paths = mkOption {
                  type = types.listOf (
                    types.submodule {
                      options = {
                        unit = mkOption {
                          type = types.package;
                          description = "The store path the units name: a package of the units' package set.";
                        };
                        planning = mkOption {
                          type = types.package;
                          description = "The same package built for the planning system.";
                        };
                      };
                    }
                  );
                  default = [ ];
                  apply = planningLib.checkPaths {
                    inherit pkgs planningPkgs;
                    option = "${option}.planning.paths";
                  };
                  example = lib.literalExpression ''
                    [ { unit = pkgs.sccache; planning = planningPkgs.sccache; } ]
                  '';
                  description = ''
                    Store paths the planner runs besides the toolchain,
                    each with its build for the planning system: the
                    packages a variant's `rustcWrapper` or
                    `rustcWorkspaceWrapper` names (sccache, a lint
                    driver). Planning on another system runs the
                    `planning` one, and the plan names `unit`, so the
                    plan is the same bytes as one made on the units'
                    system (Cargo hashes the workspace wrapper's path
                    into its members' `-C metadata`). Each pair must be
                    one package: the same name but for the host triple
                    in it, and each built for its system. A wrapper that
                    names a store path not here or in the toolchain is
                    an evaluation error. On the units' own system these
                    are not read.${lib.optionalString forTarget " This target's plans use these and the workspace's."}
                  '';
                };
              };
          });
          default = { };
          example = lib.literalExpression ''
            {
              rustc = planningPkgs.rust-bin.stable."1.95.0".minimal;
              cargo = planningPkgs.rust-bin.stable."1.95.0".minimal;
            }
          '';
          description = ''
            The toolchain the planner runs: this toolchain built
            for the system of [`planning.pkgs`](repository.md#planningpkgs).
            Planning on another system than the units' needs it, as
            the planner runs rustc, cargo and the variants' rustc
            drivers there; breakbulk finds nixpkgs' own toolchain in
            `planning.pkgs`, and any other must be given (a
            rust-overlay toolchain: the same `rust-bin` expression
            in the planning package set). Its `rustc -vV` must be
            this toolchain's but for the `host:` line, and its `cargo
            -V` the same:
            `repo.checks."<ws>/planning-toolchain"` checks both${lib.optionalString forTarget " (`<ws>/<triple>/planning-toolchain` for a target's own)"}.
          '';
        };
        facts = mkOption {
          type = types.submodule {
            options =
              let
                # A target whose rustc (and, for capabilities, cargo) is
                # the workspace's has the workspace's facts.
                fact =
                  n: same:
                  mkOption {
                    default = if same then base.facts.${n} else null;
                    defaultText =
                      if forTarget then
                        lib.literalMD "the workspace's when rustc is the workspace's; else `null`"
                      else
                        null;
                  };
                sameRustc = inherited tc.config "rustc";
                sameBoth = sameRustc && inherited tc.config "cargo";
              in
              {
                llvmMajor = fact "llvmMajor" sameRustc // {
                  type = types.nullOr types.int;
                  example = 23;
                  description = ''
                    The major release of the LLVM inside rustc: the
                    LLVM tools presets take from nixpkgs (lld,
                    clang, lld-link, llvm-ar) are of this release.
                    `null`: nixpkgs' rustc's own `llvmPackages`, else
                    breakbulk's table of Rust releases
                    (`breakbulk.lib.llvmVersions`), else `rustc -vV`.
                  '';
                };
                llvmPackages = fact "llvmPackages" sameRustc // {
                  type = types.nullOr types.raw;
                  example = lib.literalExpression "pkgs.llvmPackages_23";
                  description = ''
                    The nixpkgs LLVM package set those tools come from
                    (it also gives `llvmMajor`). `null`: nixpkgs'
                    rustc's own, else `pkgs.llvmPackages_<llvmMajor>`.
                  '';
                };
                bundledLld = fact "bundledLld" sameRustc // {
                  type = types.nullOr types.bool;
                  description = ''
                    Whether the toolchain ships its own lld
                    (`rust-lld`, and `gcc-ld` for the C driver), as
                    rust-lang's builds do: where rustc then links
                    Linux targets with it, the presets link with
                    nixpkgs' lld (the `lld` linker kind), and macOS
                    targets link with the toolchain's `rust-lld`.
                    `null`: false for a rustc with `llvmPackages`
                    (nixpkgs', built with `--disable-lld`), true
                    otherwise.
                  '';
                };
                wasiSdkVersion = fact "wasiSdkVersion" sameRustc // {
                  type = types.nullOr types.str;
                  example = "33";
                  description = ''
                    The wasi-sdk release whose wasi-libc the
                    toolchain bundles for `wasm32-wasip2`: C code
                    compiles against its headers
                    (`presets.wasmComponent { withC = true; }`).
                    `null`: from breakbulk's table of Rust releases
                    (lib/wasi-sdk.nix).
                  '';
                };
                capabilities = mkOption {
                  type = types.submodule {
                    options = lib.mapAttrs (
                      n: doc:
                      mkOption {
                        type = types.nullOr types.bool;
                        default = if sameBoth then base.facts.capabilities.${n} else null;
                        defaultText =
                          if forTarget then
                            lib.literalMD "the workspace's when rustc and cargo are the workspace's; else `null`"
                          else
                            null;
                        description = doc;
                      }
                    ) capabilityDocs;
                  };
                  default = { };
                  example = lib.literalExpression "{ remapPathScope = false; }";
                  description = ''
                    What this toolchain can do, where breakbulk would
                    otherwise decide it from the rustc and cargo
                    versions (or, for a toolchain whose `version`
                    attribute is missing or not a Rust release, such
                    as fenix's, by asking them through
                    import-from-derivation). The planner and the
                    instantiator read nothing else. Whether Cargo
                    allows unstable features is not one of them: the
                    planner asks the cargo it runs.
                  '';
                };
              };
          };
          default = { };
          example = lib.literalExpression "{ llvmMajor = 22; bundledLld = false; }";
          description = ''
            Facts about this toolchain that breakbulk would
            otherwise read from its attributes, its own tables or
            the toolchain itself (`breakbulk.lib.toolchainFacts.of`).
            Set one only for a source-built, forked or patched
            toolchain those misjudge; `null` keeps breakbulk's own
            answer. Presets read the result as `toolchain.facts`${
              if forTarget then
                "."
              else
                ", so one setting here serves every target whose rustc is the workspace's."
            }
          '';
        };
      }
      // lib.optionalAttrs (!forTarget) {
        rustfmt = mkOption {
          type = types.package;
          default = if tc.config.rustc == pkgs.rustc then pkgs.rustfmt else tc.config.rustc;
          defaultText = lib.literalExpression "if rustc == pkgs.rustc then pkgs.rustfmt else rustc";
          description = ''
            rustfmt (with `bin/rustfmt` and `bin/cargo-fmt`), for the
            `fmt` check. Formatting differs between rustfmt releases,
            and `rustfmt.toml` options can need a nightly one, so it
            defaults to the workspace's own toolchain as `clippy` does:
            nixpkgs' rustfmt with nixpkgs' rustc, and `rustc` itself
            otherwise (a rustup-style toolchain with the rustfmt
            component has both programs).
          '';
        };
      }
      // lib.optionalAttrs forTarget {
        std = mkOption {
          type = types.nullOr types.package;
          default = null;
          example = lib.literalExpression "pkgsCross.aarch64-multiplatform.buildPackages.rustc.unwrapped";
          description = ''
            The target's standard library, added to `rustc`: a package
            with `lib/rustlib/<triple>/`, built by this rustc (rustc
            rejects a standard library another compiler built). breakbulk
            makes a toolchain whose sysroot is rustc's with that directory
            added, and the plan's target units build with it. The host
            units (build scripts, proc macros and their dependencies)
            build with `rustc` as given, so with the workspace's rustc
            they are the same derivations as in every other plan of the
            workspace.

            For nixpkgs' rustc, nixpkgs' cross toolchain has one:
            `pkgsCross.<platform>.buildPackages.rustc.unwrapped` (nixpkgs
            builds it with the build machine's rustc, and its binary cache
            has the common ones). For a rust-overlay toolchain, the same
            release with the target
            (`rust-bin.stable."<version>".minimal.override { targets = [ "<triple>" ]; }`)
            has one.
          '';
        };
      };
    });
}
