# What one target's plan builds with, from the workspace's toolchain
# (`workspaces.<ws>.toolchain`) and the target's (`targets.<triple>.toolchain`,
# lib/modules/toolchain.nix): the one place that decides it, for every
# target, built-in or not ("A toolchain per target" in
# docs/src/explanation/internals/planner.md).
#
#   targetToolchain.resolve { pkgs; planningPkgs; triple; workspace; target; }
#     -> { rustc; cargo; clippy; planning; facts;   the plan's: its target
#                                                   units, and the planner
#          host;                                    the host units': the same
#                                                   record, `rustc` as given
#                                                   (before `std`)
#          own; }                                   whether the target's rustc,
#                                                   cargo or clippy is not the
#                                                   workspace's
#   targetToolchain.withStd { pkgs; rustc; clippy; std; triple; } -> { rustc; clippy; }
#
# Cargo runs one rustc for every unit of an invocation, host and target
# (cargo `src/compiler/build_context/mod.rs`, `BuildContext::rustc`), so
# a plan is made with one toolchain. A target that adds a standard library
# (`std`) is planned with a toolchain whose sysroot has it; its host units
# then name the toolchain as given instead (the planner's
# `--host-store-path`), so they are the derivations every other plan with
# that toolchain has. That is sound because the added toolchain runs the
# same rustc binary, with the same `rustc -vV` (all Cargo hashes of rustc
# into `-C metadata`: `hash_rustc_version`), and the same host standard
# library.
{
  lib,
  toolchainFacts,
  planningLib,
}:
let
  # `rustc` with `std`'s `lib/rustlib/<triple>` in its sysroot, and the
  # same for clippy-driver: rustc finds its default sysroot from where
  # librustc_driver lies (rustc_session `filesearch.rs`,
  # `default_sysroot`, canonicalized), so a sysroot of symlinks needs
  # `--sysroot`, which a wrapper of each driver passes. `std = null`: the
  # sysroot as it is (a planning toolchain on another system, which plans
  # without the target's standard library and never builds it there).
  withStd =
    {
      pkgs,
      rustc,
      clippy,
      std,
      triple,
    }:
    let
      sysroot = pkgs.runCommandLocal "${rustc.name}-sysroot" { } (
        ''
          mkdir -p $out/lib/rustlib
          for e in ${rustc.unwrapped or rustc}/lib/rustlib/*; do
            ln -s "$e" $out/lib/rustlib/
          done
        ''
        + lib.optionalString (std != null) ''
          if [ ! -d ${std}/lib/rustlib/${triple}/lib ]; then
            echo "breakbulk: targets.${triple}.toolchain.std is ${std}, which has no lib/rustlib/${triple}/lib: it must be the target's standard library for this rustc" >&2
            exit 1
          fi
          rm -f $out/lib/rustlib/${triple}
          ln -s ${std}/lib/rustlib/${triple} $out/lib/rustlib/${triple}
        ''
      );
      # clippy-driver drops its first argument when that is rustc (its
      # `wrapper_mode`), so `--sysroot` goes after the arguments there.
      wrap =
        name: pkg:
        pkgs.runCommandLocal name
          {
            passthru = {
              unwrapped = sysroot;
            }
            // lib.optionalAttrs (pkg ? version) { inherit (pkg) version; }
            // lib.optionalAttrs (pkg ? llvmPackages) { inherit (pkg) llvmPackages; }
            // lib.optionalAttrs (pkg ? paths) { inherit (pkg) paths; };
          }
          ''
            mkdir -p $out/bin
            for p in ${pkg}/bin/*; do
              n=$(basename "$p")
              case "$n" in
                rustc | rustdoc | clippy-driver)
                  if [ "$n" = clippy-driver ]; then
                    run="exec $p \"\$@\" --sysroot ${sysroot}"
                  else
                    run="exec $p --sysroot ${sysroot} \"\$@\""
                  fi
                  {
                    echo "#!${pkgs.runtimeShell}"
                    echo 'for a; do case "$a" in --sysroot | --sysroot=*) exec '"$p"' "$@" ;; esac; done'
                    echo "$run"
                  } > "$out/bin/$n"
                  chmod +x "$out/bin/$n"
                  ;;
                *) ln -s "$p" "$out/bin/$n" ;;
              esac
            done
          '';
      wrapped = wrap "${rustc.name}-std" rustc;
    in
    {
      rustc = wrapped;
      clippy = if clippy == rustc then wrapped else wrap "${clippy.name}-std" clippy;
    };

  resolve =
    {
      pkgs,
      planningPkgs ? null,
      triple,
      # The workspace's toolchain and the target's, both evaluated
      # (lib/modules/toolchain.nix).
      workspace,
      target,
    }:
    let
      pp = if planningPkgs == null then pkgs else planningPkgs;
      given = {
        inherit (target)
          rustc
          cargo
          clippy
          ;
        # The target's own paths add to the workspace's: a pair is a fact
        # about a package, whatever toolchain runs it.
        planning = target.planning // {
          paths = lib.unique (workspace.planning.paths ++ target.planning.paths);
        };
        facts =
          (toolchainFacts.resolve {
            inherit pkgs planningPkgs;
            toolchain = {
              inherit (target)
                rustc
                cargo
                planning
                facts
                ;
            };
          }).facts;
      };
      units = withStd {
        inherit pkgs triple;
        inherit (target) rustc clippy std;
      };
      planning =
        if
          planningLib.elsewhere {
            inherit pkgs;
            planningPkgs = pp;
          }
        then
          withStd {
            pkgs = pp;
            inherit triple;
            inherit (target.planning) rustc clippy;
            std = null;
          }
        else
          units;
    in
    (
      if target.std or null == null then
        given
      else
        given
        // {
          inherit (units) rustc clippy;
          planning = given.planning // {
            inherit (planning) rustc clippy;
          };
        }
    )
    // {
      host = given;
      own = lib.any (n: target.${n} != workspace.${n}) [
        "rustc"
        "cargo"
        "clippy"
      ];
    };
in
{
  inherit withStd resolve;
}
