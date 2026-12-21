# Ready-made test wrappers (`packages.<name>.test.wrapper`; "Test
# wrappers" in docs/src/reference/presets.md). Each is a function from
# its options to a function from a package set to the program, which a
# test run calls with the package set of the machine that runs it.
#
#   packages.deno.test.wrapper = breakbulk.lib.wrappers.cargoTargetLayout { };
#
# A wrapper is started as `<wrapper> <binary> <args…>` in the package
# directory, with BREAKBULK_SOURCE_ROOT and BREAKBULK_NEXT set (lib/test-runs.nix
# `launchWords`).
{ lib, util }:
{
  # The binary where Cargo puts it, for tests that find the repository from
  # their own path (`std::env::current_exe()`, walking up to `target`): a
  # fresh directory in $TMPDIR holding a symbolic link per entry of the
  # source view's root, and `target/<profile>/deps/` holding the binary,
  # which then starts from there; the working directory stays the package
  # directory. A copy (or a hard link, when the file system allows one),
  # not a symbolic link: `current_exe()` resolves symbolic links. The
  # directory is removed when the binary exits, so the wrapper waits for
  # it instead of replacing its own process, and passes INT and TERM on
  # to it.
  #
  # Each bin the environment names in `CARGO_BIN_EXE_<bin>` (an existing
  # file) is put at `target/<profile>/<file name>` the same way, and the
  # variable names it there, so `parent().parent()` of it is the target
  # directory. The test's compile-time value (`env!`) is the same store
  # path: the copy of the test binary has it replaced, byte for byte, by
  # the new path padded with `/` to the old one's length. Not a shorter
  # string ended early: `env!` gives a `&str` whose length is compiled
  # into the code. The rewrite is skipped, with a warning, when the new
  # path is the longer, and on Darwin, where editing a signed binary's
  # bytes makes the kernel refuse to run it.
  #
  # `extraFiles` (an attribute set, or a function of the package set to
  # one) puts more files in the layout, last: a path below its root to a
  # file or directory (a path, a derivation, a store path's string). A
  # file is placed as the bins are, a directory as a symbolic link. A
  # directory of the source view on the way to one is made a real
  # directory of symbolic links to its entries, one level at a time, so
  # the file can go inside it without copying the rest.
  cargoTargetLayout =
    args@{
      profile ? "debug",
      extraFiles ? { },
      ...
    }:
    let
      bad = lib.attrNames (
        removeAttrs args [
          "profile"
          "extraFiles"
        ]
      );
      where = "breakbulk.lib.wrappers.cargoTargetLayout";
      checkKey =
        p:
        let
          parts = lib.splitString "/" p;
        in
        if lib.hasPrefix "/" p || lib.any (c: c == "" || c == "." || c == "..") parts then
          throw "${where}: extraFiles.\"${p}\" is not a path below the layout's root (relative, without `.`, `..` or empty components)"
        else
          p;
    in
    if bad != [ ] then
      throw "${where}: unknown argument ${lib.concatStringsSep ", " bad}; it takes profile and extraFiles"
    else
      pkgs:
      let
        files = if lib.isFunction extraFiles then extraFiles pkgs else extraFiles;
        placeExtra = lib.concatStrings (
          lib.mapAttrsToList (
            p: v: "__bb_extra ${lib.escapeShellArg "${v}"} ${lib.escapeShellArg (checkKey p)}\n"
          ) files
        );
      in
      pkgs.writeShellScript "breakbulk-cargo-target-layout" ''
        set -euo pipefail
        bin=$1
        shift
        if [ -z "''${BREAKBULK_SOURCE_ROOT:-}" ]; then
          echo "cargoTargetLayout: BREAKBULK_SOURCE_ROOT is not set" >&2
          exit 1
        fi
        PATH=${
          lib.makeBinPath [
            pkgs.coreutils
            pkgs.gnused
            pkgs.gnugrep
          ]
        }''${PATH:+:$PATH}
        ${util.forwardSignalsScript "${pkgs.coreutils}/bin/env"}
        repo=$(mktemp -d "''${TMPDIR:-/tmp}/breakbulk-repo.XXXXXX")
        trap 'rm -rf "$repo"' EXIT
        for e in "$BREAKBULK_SOURCE_ROOT"/* "$BREAKBULK_SOURCE_ROOT"/.[!.]* "$BREAKBULK_SOURCE_ROOT"/..?*; do
          [ -e "$e" ] || [ -L "$e" ] || continue
          [ "''${e##*/}" = target ] || ln -s "$e" "$repo/"
        done
        # A real file at $2 (`current_exe()`), with the contents of $1.
        __bb_place() {
          ln "$1" "$2" 2> /dev/null || cp "$1" "$2"
        }
        deps=$repo/target/${profile}/deps
        mkdir -p "$deps"
        # The CARGO_BIN_EXE_* bins: their new values (for `env`) and the sed
        # script that puts those in the test binary.
        binEnv=()
        script=()
        while IFS= read -r -d "" kv; do
          case $kv in CARGO_BIN_EXE_*=*) ;; *) continue ;; esac
          name=''${kv%%=*}
          old=''${kv#*=}
          [ -f "$old" ] || continue
          new=$repo/target/${profile}/''${old##*/}
          __bb_place "$old" "$new"
          pad=$((''${#old} - ''${#new}))
          if [ "$pad" -lt 0 ]; then
            echo "cargoTargetLayout: env!(\"$name\") stays $old in the test binary: $new is longer" >&2
          elif ${lib.boolToString (!pkgs.stdenv.hostPlatform.isDarwin)} && grep -qaF -- "$old" "$bin"; then
            new=$repo/$(printf "%''${pad}s" "" | tr ' ' /)''${new#"$repo"/}
            script+=(-e "s|$(printf '%s' "$old" | sed 's/[].*^$|\[]/\\&/g')|$(printf '%s' "$new" | sed 's/[\\&|]/\\&/g')|g")
          fi
          binEnv+=("$name=$new")
        done < <(env -0)
        dest=$deps/''${bin##*/}
        if [ ''${#script[@]} -gt 0 ]; then
          LC_ALL=C sed "''${script[@]}" "$bin" > "$dest"
          chmod +x "$dest"
        else
          __bb_place "$bin" "$dest"
        fi
        # Each directory on the way to $repo/$1, as a real directory.
        __bb_open() {
          local d=$repo rest=$1 c src e
          while [ -n "$rest" ]; do
            c=''${rest%%/*}
            if [ "$c" = "$rest" ]; then rest=; else rest=''${rest#*/}; fi
            d=$d/$c
            if [ -L "$d" ] && [ -d "$d" ]; then
              src=$(readlink "$d")
              rm "$d"
              mkdir "$d"
              for e in "$src"/* "$src"/.[!.]* "$src"/..?*; do
                [ -e "$e" ] || [ -L "$e" ] || continue
                ln -s "$e" "$d/"
              done
            else
              mkdir -p "$d"
            fi
          done
        }
        __bb_extra() {
          local dest=$repo/$2
          case $2 in */*) __bb_open "''${2%/*}" ;; esac
          if [ -L "$dest" ]; then
            rm "$dest"
          elif [ -e "$dest" ]; then
            echo "cargoTargetLayout: extraFiles.\"$2\": the layout already has it" >&2
            exit 1
          fi
          if [ -d "$1" ]; then ln -s "$1" "$dest"; else __bb_place "$1" "$dest"; fi
        }
        ${placeExtra}
        __bb_run "''${binEnv[@]}" "$BREAKBULK_NEXT" "$dest" "$@"
      '';
}
