{
  description = "breakbulk: one Nix derivation per Cargo unit";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The systems this flake's outputs are defined for (the nix-systems
    # pattern): x86_64-linux and aarch64-linux. A consumer
    # overrides the list with `inputs.breakbulk.inputs.systems.follows` (or
    # `.url`) pointing at another nix-systems flake, e.g. its own.
    systems.url = "github:nix-systems/default-linux";
    # `nix fmt` (treefmtFor) and the pre-push hook (`nix develop` installs
    # it). Development only: nothing in `lib` uses them.
    treefmt-nix = {
      url = "github:numtide/treefmt-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    git-hooks = {
      url = "github:cachix/git-hooks.nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{
      self,
      nixpkgs,
      rust-overlay,
      ...
    }:
    let
      systems = import inputs.systems;
      forAllSystems =
        f:
        nixpkgs.lib.genAttrs systems (
          system:
          f (
            import nixpkgs {
              inherit system;
              overlays = [ rust-overlay.overlays.default ];
            }
          )
        );
      # `nix fmt` (treefmt-nix): Rust and every Nix file. `checks.<system>.formatting`
      # fails on unformatted files, and the pre-push hook runs the same
      # formatters on the files being pushed.
      treefmtFor =
        pkgs:
        inputs.treefmt-nix.lib.evalModule pkgs {
          projectRootFile = "flake.nix";

          programs.rustfmt = {
            enable = true;
            edition = "2024";
          };
          programs.nixfmt.enable = true;

          settings.excludes = [
            # Test fixtures are inputs to tests that edit them by line or compare
            # their store paths, and some are deliberately written one way (the
            # rustfmt fixtures). They are formatted, if at all, by their tests.
            "tests/**/fixture/**"
            "tests/**/fixtures/**"
            "tests/fixtures/**"
          ];
        };
      # Pre-push, not pre-commit: formatting is checked once per push, so
      # work-in-progress commits stay cheap. `nix develop` installs it.
      gitHooksFor =
        pkgs:
        inputs.git-hooks.lib.${pkgs.stdenv.hostPlatform.system}.run {
          src = ./.;
          default_stages = [ "pre-push" ];
          hooks.treefmt = {
            enable = true;
            package = (treefmtFor pkgs).config.build.wrapper;
          };
        };
      # The documentation site (docs/default.nix).
      docsFor =
        pkgs:
        import ./docs {
          inherit pkgs;
          optionsCommonMark =
            (self.lib.mkRepository {
              inherit pkgs;
              root = ./tests/fixtures/walking-skeleton;
            }).optionsDoc.optionsCommonMark;
          inherit (self.lib) stageHelpers;
        };
    in
    {
      # The evaluation-time library (see lib/default.nix).
      # Its default tools are built with this flake's nixpkgs (#41).
      lib = import ./lib {
        inherit (nixpkgs) lib;
        inherit nixpkgs;
      };

      # breakbulk built by breakbulk (tests/self-host):
      # breakbulk-bb-<package>, each with bin/<program>. The binaries plans
      # and units use still come from lib/tools.nix (the bootstrap). The
      # names are listed here: the products' names come from the plan,
      # and listing the flake's packages must not plan (IFD).
      packages = forAllSystems (
        pkgs:
        let
          selfBuilt =
            (import ./tests/self-host {
              inherit pkgs;
              breakbulk = self.lib;
            }).selfBuilt;
        in
        nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "breakbulk-bb-${n}" v) selfBuilt
        # The documentation site: nix build .#docs-site
        // {
          docs-site = (docsFor pkgs).site;
        }
        # For a project's .envrc: `use breakbulk` (lib/direnvrc.nix).
        // {
          direnvrc = import ./lib/direnvrc.nix pkgs;
        }
        # The xwin `xwinSdk` runs, for `nix run …#xwin -- list`.
        // {
          xwin = self.lib.xwinSdk.xwinFor pkgs;
        }
      );

      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.cargo
            pkgs.rustc
            pkgs.clippy
            pkgs.rustfmt
            pkgs.rust-analyzer
          ]
          ++ (gitHooksFor pkgs).enabledPackages;
          inherit ((gitHooksFor pkgs)) shellHook;
        };
      });

      # `nix fmt`: treefmtFor.
      formatter = forAllSystems (pkgs: (treefmtFor pkgs).config.build.wrapper);

      # HEAVY and opt-in: dynamic-derivation mode against IFD mode, on
      # nixpkgs' Nix 2.36 in a private chroot store under $WORK (default
      # $TMPDIR/breakbulk-dynamic). Not a flake check: it runs a second Nix
      # against its own store, which a sandboxed build cannot.
      #   nix run .#test-dynamic -- [fixture ...]
      apps = forAllSystems (
        pkgs:
        {
          # Regenerate docs/src/reference/options from the modules and
          # docs/src/reference/stage-helpers.md from the stage helpers
          # (checked by docs-options-fresh). Run from the checkout's root.
          update-docs-options = {
            type = "app";
            program = toString (docsFor pkgs).updateOptions;
          };
          test-dynamic = {
            type = "app";
            program = toString (
              pkgs.writeShellScript "test-dynamic" ''
                export PATH=$PATH:${
                  nixpkgs.lib.makeBinPath [
                    pkgs.python3
                    pkgs.coreutils
                    pkgs.gnused
                    pkgs.diffutils
                    pkgs.findutils
                    pkgs.gnugrep
                  ]
                }
                export REPO=''${REPO:-${self}}
                exec ${pkgs.bash}/bin/bash "$REPO/tests/dynamic/run.sh" "$@"
              ''
            );
          };
          # Content-addressed test cutoff: private store
          # with ca-derivations on the command line only.
          #   nix run .#test-cutoff
          test-cutoff = {
            type = "app";
            program = toString (
              pkgs.writeShellScript "test-cutoff" ''
                export PATH=$PATH:${
                  nixpkgs.lib.makeBinPath [
                    pkgs.coreutils
                    pkgs.gnused
                    pkgs.diffutils
                    pkgs.findutils
                    pkgs.gnugrep
                  ]
                }
                export REPO=''${REPO:-${self}}
                exec ${pkgs.bash}/bin/bash "$REPO/tests/test-cutoff/run.sh" "$@"
              ''
            );
          };
          # Test-run stages and runFiles under content addressing.
          #   nix run .#test-options
          test-options = {
            type = "app";
            program = toString (
              pkgs.writeShellScript "test-options" ''
                export PATH=$PATH:${
                  nixpkgs.lib.makeBinPath [
                    pkgs.coreutils
                    pkgs.gnused
                    pkgs.diffutils
                    pkgs.findutils
                    pkgs.gnugrep
                  ]
                }
                export REPO=''${REPO:-${self}}
                exec ${pkgs.bash}/bin/bash "$REPO/tests/test-options/run.sh" "$@"
              ''
            );
          };
          # HEAVY: builds every fixture's products and a sample of its units,
          # then rebuilds them with `nix build --rebuild` and compares bytes.
          #   nix run .#test-rebuild -- [--targets REGEX] [--every N] [fixture ...] [-- nix options]
          test-rebuild = {
            type = "app";
            program = toString (
              pkgs.writeShellScript "test-rebuild" ''
                export PATH=$PATH:${
                  nixpkgs.lib.makeBinPath [
                    pkgs.coreutils
                    pkgs.gnused
                    pkgs.diffutils
                    pkgs.gnugrep
                    pkgs.jq
                  ]
                }
                export REPO=''${REPO:-${self}}
                # Built on the first difference only: diffoscope's closure is large.
                export DIFFOSCOPE_DRV=''${DIFFOSCOPE_DRV:-${builtins.unsafeDiscardOutputDependency pkgs.diffoscopeMinimal.drvPath}}
                exec ${pkgs.bash}/bin/bash "$REPO/tests/rebuild/run.sh" "$@"
              ''
            );
          };
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.buildPlatform.system == "x86_64-linux") {
          # aarch64-linux units planned here against planned on
          # aarch64-linux (tests/planning/run.sh): needs binfmt emulation or
          # an aarch64-linux builder, so it is not a flake check.
          #   nix run .#test-planning-system [-- nix options]
          test-planning-system = {
            type = "app";
            program = toString (
              pkgs.writeShellScript "test-planning-system" ''
                export PATH=$PATH:${
                  nixpkgs.lib.makeBinPath [
                    pkgs.coreutils
                    pkgs.diffutils
                    pkgs.jq
                  ]
                }
                export REPO=''${REPO:-${self}}
                exec ${pkgs.bash}/bin/bash "$REPO/tests/planning/run.sh" "$@"
              ''
            );
          };
          # The Android fixture's tests on the Android emulator, with KVM
          # (tests/presets/android-emulator.nix): downloads the NDK, the
          # emulator and a system image (unfree), so it is not a flake
          # check. Arguments go to nix-store.
          #   nix run .#test-android-emulator [-- --max-jobs 2]
          test-android-emulator = {
            type = "app";
            program = toString (
              import ./tests/presets/android-emulator.nix {
                inherit pkgs;
                breakbulk = self.lib;
              }
            );
          };
          # linuxPortable (zig) binaries in a real glibc 2.17 userland: pulls
          # CentOS 7.9 from Docker Hub (~75 MB) and builds OpenSSL with zig
          # cc, so it is not a flake check. Arguments go to nix-store.
          #   nix run .#test-linux-portable-container [-- --max-jobs 2 --cores 4]
          test-linux-portable-container =
            let
              checks =
                (import ./tests/presets/extra-targets.nix {
                  inherit pkgs;
                  breakbulk = self.lib;
                }).containerChecks;
              # The .drv files only: the checks are built when the app runs,
              # not when it is built.
              drvs = nixpkgs.lib.mapAttrsToList (
                n: d: "${n}=${builtins.unsafeDiscardOutputDependency d.drvPath}"
              ) checks;
            in
            {
              type = "app";
              program = toString (
                pkgs.writeShellScript "test-linux-portable-container" ''
                  set -euo pipefail
                  status=0
                  for nd in ${nixpkgs.lib.escapeShellArgs drvs}; do
                    name=''${nd%%=*}
                    printf '\n== %s\n' "$name" >&2
                    if out=$(nix-store --realise "''${nd#*=}" "$@"); then
                      echo "ok: $name $out" >&2
                    else
                      echo "FAIL: $name" >&2
                      status=1
                    fi
                  done
                  exit $status
                ''
              );
            };
        }
      );

      # Library tests. `roots-metadata-crates-io` uses import-from-derivation
      # and downloads from crates.io; `vendor-collision` fetches two GitHub
      # repositories during evaluation. `instantiate` and `instantiate-eval`
      # (IFD) build the unit-smoke plan through breakbulk-instantiate; that
      # plan targets x86_64-unknown-linux-gnu. Env capture builds a cross
      # toolchain.
      checks = forAllSystems (
        pkgs:
        import ./tests/nix {
          inherit pkgs;
          breakbulk = self.lib;
        }
        # The systems come from the `systems` input: with
        # another list in its place, the outputs follow it.
        // {
          # Every Rust and Nix file is formatted (`nix fmt`).
          formatting = (treefmtFor pkgs).config.build.check self;
          # Every internal link and fragment of the documentation site.
          docs-site-links = (docsFor pkgs).links;
          # The committed options pages are what the modules generate, and
          # the stage helpers page what the helpers generate.
          docs-options-fresh = (docsFor pkgs).optionsFresh;
          # assumptions.md's summary table and status line match its entries.
          docs-assumptions-summary = (docsFor pkgs).assumptionsSummary;

          # Every fixture is in `nix run .#test-rebuild`'s catalog or
          # skipped with a reason (evaluation only).
          rebuild-catalog = pkgs.writeText "rebuild-catalog" (
            builtins.toJSON
              (import ./tests/rebuild {
                inherit pkgs;
                breakbulk = self.lib;
              }).names
          );

          flake-systems =
            let
              other = (import ./flake.nix).outputs (
                inputs
                // {
                  self = throw "flake-systems: self is not used";
                  systems = builtins.toFile "systems.nix" ''[ "riscv64-linux" ]'';
                }
              );
              names = map (o: builtins.attrNames other.${o}) [
                "packages"
                "devShells"
                "apps"
                "checks"
                "formatter"
              ];
            in
            assert nixpkgs.lib.assertMsg (nixpkgs.lib.all (
              n: n == [ "riscv64-linux" ]
            ) names) "flake-systems: outputs do not follow the systems input: ${builtins.toJSON names}";
            assert builtins.attrNames self.checks == import inputs.systems;
            pkgs.runCommand "flake-systems" { } "touch $out";

          # #41: without `tools`, a repository's tools come from this flake's
          # nixpkgs, so a consumer whose nixpkgs builds them differently
          # (here: another rustPlatform) gets the same tools, and its units
          # use them. `mkTools` with each consumer's nixpkgs gives different
          # tools (the check is not vacuous).
          default-tools =
            let
              inherit (nixpkgs) lib;
              other = import nixpkgs {
                inherit (pkgs.stdenv.hostPlatform) system;
                overlays = [
                  rust-overlay.overlays.default
                  (f: p: {
                    rustPlatform = p.makeRustPlatform {
                      rustc = p.rust-bin.stable."1.95.0".minimal;
                      cargo = p.rust-bin.stable."1.95.0".minimal;
                    };
                  })
                ];
              };
              paths = ts: lib.mapAttrs (_: d: d.outPath) (lib.filterAttrs (_: lib.isDerivation) ts);
              native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
              units =
                extra:
                lib.mapAttrs (_: u: u.drvPath)
                  (self.lib.mkRepository (
                    {
                      pkgs = other;
                      root = ./tests/fixtures/walking-skeleton;
                      modules = [ { workspaces.main.variants.default.profile = "dev"; } ];
                    }
                    // extra
                  )).workspaces.main.internal.instances.${native}.default.units.build;
            in
            assert lib.assertMsg (
              paths (self.lib.defaultTools pkgs) == paths (self.lib.defaultTools other)
            ) "default-tools: the default tools depend on the consumer's nixpkgs";
            assert lib.assertMsg (
              paths (self.lib.mkTools pkgs) != paths (self.lib.mkTools other)
            ) "default-tools: both nixpkgs build the same tools; the check proves nothing";
            assert lib.assertMsg (
              units { } == units { tools = self.lib.defaultTools pkgs; }
            ) "default-tools: the units do not use the default tools";
            assert lib.assertMsg (
              units { } != units { tools = self.lib.mkTools other; }
            ) "default-tools: the units do not depend on the tools; the check proves nothing";
            pkgs.runCommand "default-tools" { } "touch $out";
        }
        // import ./tests/env-capture {
          inherit pkgs;
          breakbulk = self.lib;
        }
        # Toolchain-preset building blocks. HEAVY: msvc-sdk downloads the
        # MSVC CRT and Windows SDK (unfree, ~250 MB); wasm-bindgen-build
        # compiles a wasm-bindgen-cli.
        # allowUnfree is scoped: only this package set, used only for the
        # SDK, admits unfree packages, and only the one named xwin-sdk.
        // import ./tests/presets {
          inherit pkgs;
          breakbulk = self.lib;
          xwinPkgs = import nixpkgs {
            system = pkgs.stdenv.hostPlatform.system;
            config.allowUnfreePredicate = p: nixpkgs.lib.getName p == "xwin-sdk";
          };
          # Apple's macOS SDK, for the Darwin-from-Linux checks
          # (tests/presets/darwin.nix). Apple's agreement authorizes it
          # only on Apple-branded computers; fetching it here, on Linux
          # builders, is this repository's author's own decision, not a
          # breakbulk default (presets.darwin requires `sdk` there).
          appleSdkPkgs = import nixpkgs {
            system = pkgs.stdenv.hostPlatform.system;
            config.allowUnfreePredicate = p: nixpkgs.lib.getName p == "macOS-SDK";
          };
          # The Android NDK, for the Android checks
          # (tests/presets/android.nix): licensed under the Android SDK
          # License Agreement, which fetching it here accepts for this
          # repository's tests; presets.android requires `ndk`.
          ndkPkgs = import nixpkgs {
            system = pkgs.stdenv.hostPlatform.system;
            config.allowUnfreePredicate = p: nixpkgs.lib.getName p == "android-ndk";
          };
        }
        # Post-link stages and helpers (stages-*). stages-wasm-web
        # downloads a rust-overlay toolchain with the wasm32 target.
        // import ./tests/stages {
          inherit pkgs;
          breakbulk = self.lib;
        }
        // nixpkgs.lib.optionalAttrs (pkgs.stdenv.buildPlatform.system == "x86_64-linux") (
          let
            t = import ./tests/instantiate {
              inherit pkgs;
              breakbulk = self.lib;
            };
            p = import ./tests/plan {
              inherit pkgs;
              breakbulk = self.lib;
            };
            r = import ./tests/repository {
              inherit pkgs;
              breakbulk = self.lib;
            };
            d = import ./tests/differential {
              inherit pkgs;
              breakbulk = self.lib;
            };
          in
          {
            instantiate = t.check;
            # breakbulk builds itself; the self-built programs give
            # byte-identical plans, units.json and products (IFD).
            self-host =
              (import ./tests/self-host {
                inherit pkgs;
                breakbulk = self.lib;
              }).self-host;
            # Directive differential test: 32 random workspaces, real
            # `cargo build -vv` and `cargo test --no-run -vv` against the
            # traced plans, argv and env per unit. No network.
            differential = d.differential;
            instantiate-eval = t.eval-checks;
          }
          # Planning on another system (`planning.pkgs`): aarch64-linux
          # units planned here, the default unchanged, the errors.
          // builtins.removeAttrs (import ./tests/planning {
            inherit pkgs;
            breakbulk = self.lib;
            rustOverlay = rust-overlay.overlays.default;
          }) [ "compare" ]
          # The same on rust-overlay's 1.95, 1.97 and nightly, 6 seeds each.
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "differential-${n}" v) d.versions
          # Directive error paths against real Cargo, on the same releases:
          # differential-errors (nixpkgs' Cargo), differential-errors-<label>.
          // nixpkgs.lib.mapAttrs' (
            n: v:
            nixpkgs.lib.nameValuePair (
              "differential-errors" + nixpkgs.lib.optionalString (n != "default") "-${n}"
            ) v
          ) d.errors
          # End-to-end fixtures through the traced planner (IFD).
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "plan-${n}" v) (
            builtins.removeAttrs p [ "workspaces" ]
          )
          # mkRepository: sharing, invalidation and override tests.
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "repository-${n}" v) (
            builtins.removeAttrs r [ "repos" ]
          )
          # A git source locked at two revisions by different workspaces;
          # git package ids against real Cargo's (a local repository).
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "git-revisions-${n}" v) (
            builtins.removeAttrs
              (import ./tests/git-revisions {
                inherit pkgs;
                breakbulk = self.lib;
              })
              [
                "repos"
                "repo"
                "lockfiles"
              ]
          )
          # [patch] entries nothing uses ([[patch.unused]]): vendored, so
          # planning and a Cargo given the vendor directory resolve them.
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "patch-unused-${n}" v) (
            builtins.removeAttrs
              (import ./tests/patch-unused {
                inherit pkgs;
                breakbulk = self.lib;
              })
              [
                "repos"
                "repo"
                "lockfile"
              ]
          )
          # One git source, crates from two inheriting workspaces: argv
          # and CARGO_PKG_* against real Cargo over a local repository;
          # the same source through builtins.fetchGit (lazy trees).
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "git-multi-workspace-${n}" v) (
            builtins.removeAttrs
              (import ./tests/git-multi-workspace {
                inherit pkgs;
                breakbulk = self.lib;
              })
              [
                "repo"
                "repoUrl"
                "rev"
                "ws"
              ]
          )
          # A rustflag and an env value naming a path in a fetchGit tree
          # (lazy trees): stable plan and units, real paths.
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "lazy-strings-${n}" v) (
            builtins.removeAttrs (import ./tests/lazy-strings {
              inherit pkgs;
              breakbulk = self.lib;
            }) [ "repo" ]
          )
          # Stable test-run inputs for content-addressed cutoff (decision
          # 61), built input-addressed; the CA check itself needs
          # ca-derivations: tests/test-cutoff/run.sh (private store).
          // (
            let
              t = import ./tests/test-cutoff {
                inherit pkgs;
                breakbulk = self.lib;
              };
            in
            {
              test-cutoff-stable-inputs = t.stable-inputs;
              test-cutoff-run-inputs = t.run-inputs;
            }
          )
          # Test runs, doctests and test apps over the doctests and
          # test-control fixtures (IFD).
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "test-runs-${n}" v) (
            builtins.removeAttrs
              (import ./tests/test-runs {
                inherit pkgs;
                breakbulk = self.lib;
              })
              [
                "workspaces"
                "repos"
              ]
          )
          # Products through stages, source paths, products as inputs and
          # variants through mkRepository (IFD).
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "products-${n}" v) (
            builtins.removeAttrs
              (import ./tests/products {
                inherit pkgs;
                breakbulk = self.lib;
              })
              [
                "repos"
                "modules"
              ]
          )
          # Loose ends: [env] in test runs, test.sourceScope, the dev
          # shell's Cargo env config, wasm embedding.
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "loose-ends-${n}" v) (
            builtins.removeAttrs (import ./tests/loose-ends {
              inherit pkgs;
              breakbulk = self.lib;
            }) [ "workspaces" ]
          )
          # Test-run options: a debug-stripped copy (test.stages) and a
          # narrowed working directory (test.runFiles). The CA check:
          # tests/test-options/run.sh.
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "test-options-${n}" v) (
            builtins.removeAttrs (import ./tests/test-options {
              inherit pkgs;
              breakbulk = self.lib;
            }) [ "runs" ]
          )
          # Native libraries at the link steps of the packages that link a
          # `-sys` crate.
          // nixpkgs.lib.mapAttrs' (n: v: nixpkgs.lib.nameValuePair "native-link-${n}" v) (
            builtins.removeAttrs (import ./tests/native-link {
              inherit pkgs;
              breakbulk = self.lib;
            }) [ "repo" ]
          )
          # Dynamic-derivation mode's outer-derivation builder compiles (its
          # behaviour needs Nix 2.36: `nix run .#test-dynamic`).
          // {
            breakbulk-drv = self.lib.dynamic.mkBreakbulkDrv pkgs;
          }
          # Content addressing and `outputOf` are used only through their
          # gates (lib/nix-features.nix), which check them against
          # repo.nixFeatures.
          // {
            nix-features-gates = pkgs.runCommand "nix-features-gates" { lib = ./lib; } ''
              if grep -rnE '__contentAddressed|builtins\.outputOf' "$lib" | grep -v "^$lib/nix-features.nix:"; then
                echo "the lines above use a Nix feature outside lib/nix-features.nix" >&2
                exit 1
              fi
              touch $out
            '';
          }
        )
      );
    };
}
