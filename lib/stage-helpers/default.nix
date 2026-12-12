# Stage and check helpers ("Stage helpers" in
# docs/src/explanation/internals/products.md).
#
# Every helper is usable two ways:
#
#   run = helpers.wasmOpt;                          # defaults
#   run = helpers.wasmOpt { flags = [ "-O3" ]; };   # configured
#
# A helper is a function of one attribute set. Called with the stage
# arguments (`{ input, product, target, pkgs }`, recognised by `input`) it
# builds the stage; called with anything else it returns the same helper
# with those options set. Options are module-system declarations
# (`mkOption`), checked with `lib.evalModules`; their descriptions are
# docs/src/reference/stage-helpers.md (`nix run .#update-docs-options`).
#
# A new helper:
#
#   myHelper = mkHelper {
#     name = "myHelper";
#     description = "What the stage does (Markdown).";
#     kind = "stage";            # or "check": used as `checks.<name>.run`
#     options.level = mkOption { type = types.int; default = 1; description = "…"; };
#   } (cfg: { input, product, pkgs, ... }: <derivation>);
#
# and its name in the attribute set at the end of this file.
#
# Conventions shared by all helpers:
# - `input` is a derivation whose output is a directory (the raw link output
#   or the previous stage). Symlinks in it are followed, so the `linked`
#   stage may be a symlink to a unit output. A plain-file input is accepted
#   and treated as a directory holding that one file.
# - The result is a `runCommand` derivation (so mkProduct can make it
#   content-addressed with overrideAttrs), named `<product>-<helper>`.
# - Nothing runs stdenv's fixup phase: no implicit strip, patchelf or
#   rpath shrinking happens anywhere.
# - Tools default to nixpkgs packages from the stage's `pkgs`; each helper
#   that uses one takes an option to replace it.
{
  lib,
  util,
  wasmBindgenCli,
  targetTraits,
}:
let
  inherit (lib)
    attrNames
    concatStringsSep
    escapeShellArg
    escapeShellArgs
    isAttrs
    isDerivation
    mapAttrsToList
    mkOption
    literalExpression
    types
    ;

  # A helper is an attribute set that can be called (`__functor`), so that
  # it carries its declaration: `name`, `description`, `kind` and
  # `options`, the evaluated option tree (as a module system's `options`),
  # from which the reference page is generated.
  mkHelper =
    {
      name,
      description,
      kind ? "stage",
      options ? { },
    }:
    impl:
    let
      known = attrNames options;
      # The options sit under the helper's name, so that the module
      # system's errors name `<helper>.<option>`.
      evalWith =
        given:
        lib.evalModules {
          modules = [
            { options.${name} = options; }
            {
              _file = "breakbulk.stageHelpers.${name} { … }";
              config.${name} = given;
            }
          ];
        };
      declared = (evalWith { }).options.${name};
      make =
        given:
        let
          cfg = (evalWith given).config.${name};
          # Every option forced, so that a wrong type fails even when this
          # use of the helper does not read the option.
          checked = lib.foldl' (acc: n: builtins.seq cfg.${n} acc) cfg known;
        in
        {
          inherit name description kind;
          options = declared;
          __functor =
            _: arg:
            if arg ? input then
              impl checked arg
            else
              let
                unknown = attrNames (removeAttrs arg known);
              in
              if unknown != [ ] then
                throw "breakbulk stage helper `${name}`: unknown option(s) ${concatStringsSep ", " unknown}; known options: ${
                  if known == [ ] then "(none)" else concatStringsSep ", " known
                }"
              else
                make (given // arg);
        };
    in
    assert lib.assertMsg
      (lib.elem kind [
        "stage"
        "check"
      ])
      "breakbulk stage helper `${name}`: kind must be \"stage\" or \"check\", not ${builtins.toJSON kind}";
    make { };

  # An option that replaces the nixpkgs package a helper runs.
  toolOption =
    attr:
    mkOption {
      type = types.nullOr types.package;
      default = null;
      description = "The package to run instead of `${attr}` from the stage's `pkgs`.";
    };
  toolOf =
    cfgValue: pkgs: attr:
    if cfgValue != null then cfgValue else pkgs.${attr};

  # A store path as a string, a path or a derivation. `str` comes first:
  # `package` would turn a store-path string into a derivation.
  storePathType = types.oneOf [
    types.str
    types.path
    types.package
  ];

  # The traits of a stage's target (lib/target-traits.nix): `target.traits`
  # when the product has them (mkRepository passes them, with the user's
  # `targets.<triple>.traits`), else the built-in ones of `target.triple`,
  # else of the platform the stage's `pkgs` build for.
  traitsOf =
    target: pkgs:
    target.traits or (targetTraits.resolve {
      triple = target.triple or (targetTraits.nativeTriple pkgs);
    });

  # Case arms that set `d` to the install directory (as `install` places
  # files) of a file named "$b": static libraries under lib/, shared
  # libraries under the traits' `sharedLibraryDir`, the rest under bin/.
  # `sfx` is a list of shell patterns, one of which follows the library's
  # name ("" for the file itself, `'.dwp'` for its side file).
  installDirCases =
    t: sfx:
    let
      arms =
        names:
        lib.concatMapStringsSep "|" (x: lib.concatMapStringsSep "|" (s: "*${x}${s}") sfx) (
          lib.unique names
        );
      shared = lib.optionals (t.sharedLibrarySuffix != "") [
        (escapeShellArg t.sharedLibrarySuffix)
        "${escapeShellArg t.sharedLibrarySuffix}.*"
      ];
      static = lib.optional (t.staticLibrarySuffix != "") (escapeShellArg t.staticLibrarySuffix);
    in
    lib.optionalString (shared != [ ] && sfx != [ ]) "${arms shared}) d=${t.sharedLibraryDir} ;;\n"
    + lib.optionalString (static != [ ] && sfx != [ ]) "${arms static}) d=lib ;;\n"
    + "*) d=bin ;;\n";

  # Copy the input into "$1" (created), following symlinks, writable.
  copyIn = input: ''
    copyIn() {
      mkdir -p "$1"
      if [ -d ${input} ]; then
        cp -RL --no-preserve=ownership ${input}/. "$1"/
      else
        cp -L ${input} "$1/$(basename ${input} | cut -d- -f2-)"
      fi
      chmod -R u+w "$1"
    }
  '';

  # The debug files so far go into a stage's `debug` output ("$1") in the
  # install layout: an earlier stage's `debug` output
  # (`product.earlierDebug`) as it is, else the debuginfo side files of
  # the product's link units (`.pdb` on msvc, `.dwp`/`.dwo` with
  # `split-debuginfo`, Apple's `.dSYM` directories), from the `linked`
  # stage's `debug` output (`product.linkedDebug`, when the product has
  # one), next to where their binary lands (`installDirCases`; a `.pdb`,
  # whose name drops its binary's suffix, under bin/).
  placeDebugFn =
    product: target: pkgs:
    let
      t = traitsOf target pkgs;
      sideSuffixes = map (a: escapeShellArg a.suffix) (
        lib.filter (a: !(a.perObject or false)) t.debugArtifacts
      );
    in
    ''
      placeDebug() {
        ${
          if (product.earlierDebug or null) != null then
            ''
              mkdir -p "$1"
              cp -R --no-preserve=ownership ${product.earlierDebug}/. "$1"/
              chmod -R u+w "$1"
            ''
          else if (product.linkedDebug or null) == null then
            "return 0"
          else
            ''
              local f b d
              for f in ${product.linkedDebug}/*; do
                [ -e "$f" ] || continue
                b=''${f##*/}
                case "$b" in
                  ${installDirCases t sideSuffixes}
                esac
                mkdir -p "$1/$d"
                cp -RL "$f" "$1/$d/$b"
                chmod -R u+w "$1/$d/$b"
              done
            ''
        }
      }
    '';

  isElfFn = ''
    isElf() { [ "$(head -c4 "$1" | od -An -tx1 | tr -d ' \n')" = 7f454c46 ]; }
    isAr() { [ "$(head -c7 "$1")" = '!<arch>' ]; }
  '';

  # A Mach-O file: thin (32- or 64-bit, little-endian) or universal. A
  # universal file shares its magic with Java class files, which give a
  # class file version (45 or more) where it gives an architecture count.
  # `machoType` prints a thin file's `filetype` (2 executable, 6 dylib,
  # 8 bundle, 1 object, …), "fat" for a universal one.
  isMachoFn = ''
    machoType() {
      local m n
      m=$(head -c4 "$1" | od -An -tx1 | tr -d ' \n')
      case "$m" in
        cffaedfe|cefaedfe) od -An -tu4 -j12 -N4 "$1" | tr -d ' \n' ;;
        cafebabe)
          n=$(od -An -tx1 -j4 -N4 "$1" | tr -d ' \n')
          case "$n" in
            000000[01][0-9a-f]|0000002[0-9a-c]) [ "$n" != 00000000 ] && echo fat ;;
          esac
          ;;
      esac
    }
    isMacho() { [ -n "$(machoType "$1")" ]; }
  '';

  # `contentUuid <file>` replaces a thin Mach-O file's UUID with one
  # computed from its bytes (the UUID zeroed, up to the code signature)
  # and its name, as the linker computes it from the whole file, and then
  # writes the file's signature again. Not removing the UUID: LLVM's
  # tools cannot, and dyld refuses a dylib without one, and an executable
  # without one once its SDK is macOS 26. The signature is written by
  # `llvm-objcopy`, in the form `llvm-strip` leaves (ad hoc, linker-signed,
  # under the file's name), not by `rcodesign`, one tool fewer.
  contentUuidFn = ''
    contentUuid() {
      local f=$1 hdr ncmds size off=0 i n cmd uuid="" sig="" end h b6 b8
      case "$(head -c4 "$f" | od -An -tx1 | tr -d ' \n')" in
        cffaedfe) hdr=32 ;;
        cefaedfe) hdr=28 ;;
        *) return 0 ;;
      esac
      read -r ncmds size < <(od -An -tu4 -j16 -N8 "$f")
      local -a w
      # Numbers only, so word splitting is the parse.
      w=($(od -An -tu4 -v -j"$hdr" -N"$size" "$f"))
      for ((n = 0; n < ncmds; n++)); do
        i=$((off / 4))
        cmd=''${w[i]}
        case "$cmd" in
          27) uuid=$((hdr + off + 8)) ;;
          29) sig=''${w[i + 2]} ;;
        esac
        off=$((off + w[i + 1]))
      done
      [ -n "$uuid" ] || return 0
      end=''${sig:-$(stat -c %s "$f")}
      head -c16 /dev/zero | dd of="$f" bs=1 seek="$uuid" conv=notrunc status=none
      h=$({ printf '%s\0' "''${f##*/}"; head -c "$end" "$f"; } | sha256sum | cut -c1-32)
      # RFC 9562 version 8 (custom) and variant bits.
      b6=$(printf '%02x' $(((0x''${h:12:2} & 0x0f) | 0x80)))
      b8=$(printf '%02x' $(((0x''${h:16:2} & 0x3f) | 0x80)))
      h=''${h:0:12}$b6''${h:14:2}$b8''${h:18}
      printf "$(printf '%s' "$h" | sed 's/../\\x&/g')" | dd of="$f" bs=1 seek="$uuid" conv=notrunc status=none
      [ -z "$sig" ] || llvm-objcopy "$f"
    }
  '';

  # Whether a stage that writes the debug files so far (`placeDebug`)
  # has any: its `debug` output is declared only then.
  hasDebugFiles =
    product: (product.earlierDebug or null) != null || (product.linkedDebug or null) != null;

  stageName = product: helper: "${product.name}-${helper}";

  # The binutils an ELF stage runs and its tools' prefix: the stage's
  # `binutils` option; else, for an ELF target with a package set
  # (`target.packageSet`), that set's C toolchain binutils, as its linker
  # is chosen (for the native target the stdenv's, in every closure
  # already); else (no package set: bare metal, a custom target) the
  # all-targets build, which reads and rewrites every ELF machine. Not the
  # LLVM matching rustc: a large new input for a cross Linux target, and
  # dropping debug sections does not depend on the LLVM release.
  binutilsFor =
    cfg: pkgs: target:
    let
      packageSet = target.packageSet or null;
      b =
        if cfg.binutils != null then
          cfg.binutils
        else if packageSet != null && (traitsOf target pkgs).objectFormat == "elf" then
          packageSet.stdenv.cc.bintools
        else
          pkgs.binutils-unwrapped-all-targets;
    in
    {
      package = b;
      prefix = b.targetPrefix or "";
    };
  binutilsOption = mkOption {
    type = types.nullOr types.package;
    default = null;
    description = ''
      The binutils to run on ELF files; a wrapped cross bintools' prefixed
      tools are found by its `targetPrefix`. By default the C toolchain
      binutils of the stage target's package set
      (`targets.<triple>.packageSet`, which the stages of mkRepository's
      products and test runs get), else `binutils-unwrapped-all-targets`
      from the stage's `pkgs`.
    '';
  };

  # Shell lines defining `splitMacho <file>` for splitDebug, after
  # `placeDebug "$debug"`: the `.dSYM` of a Mach-O file with a debug map
  # (stab entries, `llvm-nm -a`'s `-` lines) must be in `$debug` under
  # the file's name with the file's UUID; then the debug map goes. A
  # static archive is not a Mach-O file and keeps its objects' DWARF: the
  # final link decides.
  splitMachoFn = ''
    machoUuids() { llvm-dwarfdump --uuid "$1" | cut -d' ' -f2 | LC_ALL=C sort | tr '\n' ' '; }
    splitMacho() {
      local f=$1 rel=''${1#$out/} b=''${1##*/} dsym= d u
      if ! llvm-nm -a "$f" 2>/dev/null | grep '^[0-9a-f]* - ' > /dev/null; then
        echo "splitDebug: $rel: no debug map, left unchanged"
        return 0
      fi
      for d in bin lib; do
        if [ -d "$debug/$d/$b.dSYM" ]; then dsym=$debug/$d/$b.dSYM; fi
      done
      u=$(machoUuids "$f")
      if [ -z "$dsym" ] || [ "$(machoUuids "$dsym")" != "$u" ]; then
        echo "splitDebug: $rel has a debug map but no $b.dSYM with its UUID ($u); rustc writes one with -C split-debuginfo=packed and dsymutil on PATH, as presets.darwin sets them" >&2
        exit 1
      fi
      echo "splitDebug: $rel (UUID $u): debug info in ''${dsym#$debug/}"
      llvm-strip -S "$f"
    }
  '';

  # ---------------------------------------------------------------------
  # ELF

  packDwo =
    mkHelper
      {
        name = "packDwo";
        description = ''
          Packs the `.dwo` files that each ELF file and each `ar` archive
          names (`split-debuginfo = "unpacked"`) into `<file>.dwp` in the
          stage's `debug` output, with `llvm-dwp`, and drops the loose `.dwo`
          files. The `.dwp` goes under `bin/` or `lib/`, where the file
          lands in the install layout: `bin/app.dwp`, `lib/libfoo.so.dwp`,
          `lib/libfoo.a.dwp`. A file that already has a `<file>.dwp`
          (`"packed"`) keeps it. The output files are unchanged.

          The skeleton units name their `.dwo` files by rustc's absolute
          build path, which gdb opens as given and nowhere else, so loose
          `.dwo` files are of no use to a debugger. gdb finds `<binary>.dwp`
          next to the binary or next to its separate debug file
          (`splitDebug` moves it there). An archive's `.dwp` is for the
          program that links the archive: pack it with that program's own
          `.dwo` files into `<program>.dwp`.

          `targets.<triple>.debugInfo` inserts this stage on ELF targets:
          before `splitDebug` with `"split"`, alone with `"keep"`. It is an
          ordinary stage: configure it, replace it, or remove it with `null`
          to ship the loose `.dwo` files.
        '';
        options = {
          llvm = toolOption "llvm";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          target ? { },
          ...
        }:
        let
          t = traitsOf target pkgs;
          debug = hasDebugFiles product;
        in
        pkgs.runCommand (stageName product "packDwo")
          (
            {
              nativeBuildInputs = [ (toolOf cfg.llvm pkgs "llvm") ];
            }
            // lib.optionalAttrs debug {
              outputs = [
                "out"
                "debug"
              ];
            }
          )
          ''
            set -euo pipefail
            ${copyIn input}
            ${isElfFn}
            ${placeDebugFn product target pkgs}
            copyIn "$out"
            ${lib.optionalString debug ''
              mkdir -p "$debug"
              placeDebug "$debug"
              find "$out" -type f -print0 | LC_ALL=C sort -z | while IFS= read -r -d "" f; do
                isElf "$f" || isAr "$f" || continue
                b=''${f##*/}
                rel=''${f#$out/}
                if [ "$rel" != "$b" ]; then
                  # After `install`: the file's own directory.
                  d=''${rel%/*}
                else
                  case "$b" in
                    ${installDirCases t [ "" ]}
                  esac
                fi
                if [ -e "$debug/$d/$b.dwp" ]; then
                  continue
                fi
                # llvm-dwarfdump walks an archive's members. Not readelf:
                # LLVM's has no DWARF dump, and a target's binutils may be
                # LLVM's. Not binutils' dwp for packing: it reads only DWARF
                # 4's DW_AT_GNU_dwo_id, so from DWARF 5 units it writes a
                # .dwp with no units in it, and succeeds.
                dwos=()
                while IFS= read -r n; do
                  n=''${n##*/}
                  for dd in bin lib; do
                    if [ -f "$debug/$dd/$n" ]; then
                      dwos+=("$debug/$dd/$n")
                      break
                    fi
                  done
                done < <(llvm-dwarfdump --debug-info --recurse-depth=0 "$f" 2>/dev/null | sed -n 's/^[[:space:]]*DW_AT_\(GNU_\)\{0,1\}dwo_name[[:space:]]*("\(.*\)")$/\2/p' | LC_ALL=C sort -u)
                if [ ''${#dwos[@]} -gt 0 ]; then
                  echo "packDwo: $rel: packing ''${#dwos[@]} .dwo files into $d/$b.dwp"
                  mkdir -p "$debug/$d"
                  llvm-dwp -o "$debug/$d/$b.dwp" "''${dwos[@]}"
                fi
              done
              # Packed, or named by no file (an rlib member the link left
              # out).
              find "$debug" -name '*.dwo' -type f -delete
              find "$debug" -mindepth 1 -type d -empty -delete
            ''}
          ''
      );

  splitDebug =
    mkHelper
      {
        name = "splitDebug";
        description = ''
          Moves the debug information of every ELF file into the stage's
          `debug` output, at `lib/debug/.build-id/<xx>/<rest>.debug` (from
          the file's GNU build ID), where gdb and debuginfod look for it.
          The file keeps its symbol table and gets a `.gnu_debuglink`.
          A file without debug information is left as it is; one with debug
          information but no build ID fails the stage.

          A `<binary>.dwp` (`split-debuginfo = "packed"`, or `packDwo`'s)
          moves next to the `.debug` file, where gdb finds it, with a symlink
          at its place in the install layout. The other debug files so far
          (an earlier stage's `debug` output, else the link units') are kept.
          `targets.<triple>.debugInfo = "split"` inserts this stage, after
          `packDwo`.

          A Mach-O file (Apple targets) keeps no DWARF itself: its debug
          information is the `.dSYM` bundle dsymutil wrote at the link
          (`split-debuginfo = "packed"`, which `presets.darwin` sets), and the
          file holds only a debug map naming the link's object files. The
          `.dSYM` goes to the `debug` output next to where its file lands
          (`bin/app.dSYM`, `lib/libx.dylib.dSYM`), where lldb looks for it,
          and `llvm-strip -S` removes the debug map. A file with a debug map
          but no `.dSYM` of the same UUID fails the stage.
        '';
        options = {
          binutils = binutilsOption;
          llvm = toolOption "llvm";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          target ? { },
          ...
        }:
        let
          format = (traitsOf target pkgs).objectFormat;
          inherit (binutilsFor cfg pkgs target) package prefix;
        in
        pkgs.runCommand (stageName product "splitDebug")
          {
            outputs = [
              "out"
              "debug"
            ];
            # Only the tools of the target's object format, as `strip`.
            nativeBuildInputs =
              lib.optional (format != "macho") package
              ++ lib.optional (format != "elf") (toolOf cfg.llvm pkgs "llvm");
          }
          ''
            set -euo pipefail
            ${copyIn input}
            ${isElfFn}
            ${isMachoFn}
            ${placeDebugFn product target pkgs}
            copyIn "$out"
            mkdir -p "$debug"
            placeDebug "$debug"
            ${splitMachoFn}
            find "$out" -type f -print0 | LC_ALL=C sort -z | while IFS= read -r -d "" f; do
              if isMacho "$f"; then
                splitMacho "$f"
                continue
              fi
              isElf "$f" || continue
              if ! ${prefix}readelf -S -W "$f" | grep ' \.debug_info ' >/dev/null; then
                echo "splitDebug: ''${f#$out/}: no debug info, left unchanged"
                continue
              fi
              id=$(${prefix}readelf -n "$f" | sed -n 's/.*Build ID: \([0-9a-f]*\).*/\1/p' | head -n1)
              if [ "''${#id}" -lt 3 ]; then
                echo "splitDebug: ''${f#$out/} has debug info but no GNU build ID; link it with --build-id (breakbulk's presets pass a content-derived one)" >&2
                exit 1
              fi
              dir="$debug/lib/debug/.build-id/''${id:0:2}"
              dbg="$dir/''${id:2}.debug"
              if [ -e "$dbg" ]; then
                echo "splitDebug: two files have build ID $id" >&2
                exit 1
              fi
              mkdir -p "$dir"
              echo "splitDebug: ''${f#$out/} (build ID $id)"
              ${prefix}objcopy --only-keep-debug "$f" "$dbg"
              ${prefix}objcopy --strip-debug "$f"
              ${prefix}objcopy --add-gnu-debuglink="$dbg" "$f"
              b=''${f##*/}
              # gdb looks for `<binary>.dwp` next to the separate debug file
              # it found, under the binary's name (gdb 17.2,
              # gdb/dwarf2/read.c, open_and_init_dwp_file), so it moves there;
              # its install-layout place keeps a relative symlink.
              for d in bin lib; do
                if [ -f "$debug/$d/$b.dwp" ] && [ ! -L "$debug/$d/$b.dwp" ]; then
                  mv "$debug/$d/$b.dwp" "$dir/$b.dwp"
                  ln -s "../lib/debug/.build-id/''${id:0:2}/$b.dwp" "$debug/$d/$b.dwp"
                fi
              done
            done
          ''
      );

  strip =
    mkHelper
      {
        name = "strip";
        description = ''
          Runs `strip` on every ELF file: `--strip-debug`, or
          `--strip-all` with `all`. On a Mach-O executable, dylib or
          bundle it runs `llvm-strip`: `-S` (the debug map), or with `all`
          `--strip-all` on an executable and `-x` (local symbols) on a
          dylib or bundle, whose exported symbols other images bind to, as
          rustc's own `-C strip=symbols` does. It also drops the `.dwo` files from
          the debug files so far (`split-debuginfo = "unpacked"`), and the
          `<file>.dwp` of each ELF file it strips (`split-debuginfo =
          "packed"`, or `packDwo`'s): the skeleton units that name them are
          gone. A `.dwp` that `splitDebug` moved next to a `.debug` file
          stays, since that file keeps its skeleton units. When there are
          debug files, what is left of them is the stage's `debug` output.
          `targets.<triple>.debugInfo = "strip"` inserts this stage; with
          `ca`, `test.stages` runs it with `buildId = false` on each test
          binary.

          ELF files strip with `binutils`: by default the C toolchain
          binutils of the target's package set, for the native target
          already in every derivation's closure.
        '';
        options = {
          all = mkOption {
            type = types.bool;
            default = false;
            description = "Also remove the symbol tables (`--strip-all`), not only the debug information.";
          };
          buildId = mkOption {
            type = types.bool;
            default = true;
            description = ''
              Keep the GNU build ID (`.note.gnu.build-id`) of each ELF
              file. The linker computes it over the whole file, debug
              information included, so without it a file whose debug
              information alone changed strips to the same bytes, which
              lets a content-addressed test run skip a re-run. The Mach-O
              counterpart is the UUID (`LC_UUID`), which the linker also
              computes over the whole file, debug map included. LLVM's
              tools cannot remove it, and dyld needs it, so without
              `buildId` a thin Mach-O file gets a UUID computed from its
              stripped bytes and name instead, and its ad hoc signature
              is written again. A universal file keeps its UUIDs.
            '';
          };
          binutils = binutilsOption;
          llvm = toolOption "llvm";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          target ? { },
          ...
        }:
        let
          debug = hasDebugFiles product;
          format = (traitsOf target pkgs).objectFormat;
          inherit (binutilsFor cfg pkgs target) prefix;
          binutils = (binutilsFor cfg pkgs target).package;
        in
        pkgs.runCommand (stageName product "strip")
          (
            {
              # Only the tools of the target's object format: an LLVM is a
              # large input for an ELF target, binutils one for Mach-O.
              nativeBuildInputs =
                lib.optional (format != "macho") binutils
                ++ lib.optional (format != "elf") (toolOf cfg.llvm pkgs "llvm");
            }
            // lib.optionalAttrs debug {
              outputs = [
                "out"
                "debug"
              ];
            }
          )
          ''
            set -euo pipefail
            ${copyIn input}
            ${isElfFn}
            ${isMachoFn}
            ${contentUuidFn}
            ${placeDebugFn product target pkgs}
            copyIn "$out"
            ${lib.optionalString debug ''
              mkdir -p "$debug"
              placeDebug "$debug"
            ''}
            find "$out" -type f -print0 | LC_ALL=C sort -z | while IFS= read -r -d "" f; do
              t=$(machoType "$f" || true)
              case "$t" in
                "") ;;
                2|6|8|fat)
                  if [ "$t" = 2 ]; then
                    llvm-strip ${if cfg.all then "--strip-all" else "-S"} "$f"
                  else
                    llvm-strip ${if cfg.all then "-x" else "-S"} "$f"
                  fi
                  ${lib.optionalString (!cfg.buildId) ''[ "$t" = fat ] || contentUuid "$f"''}
                  continue ;;
                *) continue ;;
              esac
              isElf "$f" || continue
              ${prefix}strip ${if cfg.all then "--strip-all" else "--strip-debug"} ${
                lib.optionalString (!cfg.buildId) "--remove-section=.note.gnu.build-id"
              } "$f"
              ${lib.optionalString debug ''
                # splitDebug's `.dwp` is a symlink here, to the file next to
                # the `.debug` file, whose skeleton units still name it.
                b=''${f##*/}
                for d in bin lib; do
                  if [ -f "$debug/$d/$b.dwp" ] && [ ! -L "$debug/$d/$b.dwp" ]; then
                    rm "$debug/$d/$b.dwp"
                  fi
                done
              ''}
            done
            ${lib.optionalString debug ''
              find "$debug" -name '*.dwo' -type f -delete
              find "$debug" -mindepth 1 -type d -empty -delete
            ''}
          ''
      );

  patchelfRpath =
    mkHelper
      {
        name = "patchelfRpath";
        description = ''
          Adds run paths to every dynamically linked ELF file, so that it
          finds shared libraries loaded at run time (`dlopen`, or a
          library a build script placed next to it). Nothing shrinks the
          run paths afterwards.
        '';
        options = {
          libs = mkOption {
            type = types.nonEmptyListOf storePathType;
            example = literalExpression "[ pkgs.vulkan-loader \"$ORIGIN/../lib\" ]";
            description = ''
              The run paths to add, in order. A package or a path adds its
              `lib` directory; a string is added as it is.
            '';
          };
          patchelf = toolOption "patchelf";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          dirOf' = l: if isDerivation l || builtins.isPath l then "${l}/lib" else toString l;
          rpath = concatStringsSep ":" (map dirOf' cfg.libs);
        in
        pkgs.runCommand (stageName product "patchelfRpath")
          { nativeBuildInputs = [ (toolOf cfg.patchelf pkgs "patchelf") ]; }
          ''
            set -euo pipefail
            ${copyIn input}
            ${isElfFn}
            copyIn "$out"
            find "$out" -type f -print0 | LC_ALL=C sort -z | while IFS= read -r -d "" f; do
              isElf "$f" || continue
              # Static executables and objects have no dynamic section.
              patchelf --print-rpath "$f" >/dev/null 2>&1 || continue
              echo "patchelfRpath: ''${f#$out/}"
              patchelf --add-rpath ${escapeShellArg rpath} "$f"
            done
          ''
      );

  # ---------------------------------------------------------------------
  # Mach-O

  adhocSign =
    mkHelper
      {
        name = "adhocSign";
        description = ''
          Signs every Mach-O executable, dylib and bundle ad hoc with
          `rcodesign`, which macOS on Apple silicon requires before it
          runs one. The identifier is set explicitly: the file's name, or
          `identifiers.<name>`. Left to itself, a signer keeps the
          identifier already in the file, which the linker and
          `llvm-strip` set to the name of the file they wrote, and a stage
          may write under a temporary name.

          Any change to the file's bytes afterwards breaks the signature,
          so this runs last: `presets.darwin` adds it after `install`.
        '';
        options = {
          identifiers = mkOption {
            type = types.attrsOf types.str;
            default = { };
            example = literalExpression ''{ app = "com.example.app"; }'';
            description = "The identifier of each file, by file name. A file not named here is signed under its file name.";
          };
          rcodesign = toolOption "rcodesign";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        pkgs.runCommand (stageName product "adhocSign")
          { nativeBuildInputs = [ (toolOf cfg.rcodesign pkgs "rcodesign") ]; }
          ''
            set -euo pipefail
            ${copyIn input}
            ${isMachoFn}
            declare -A ids=(${
              concatStringsSep " " (
                mapAttrsToList (n: v: "[${escapeShellArg n}]=${escapeShellArg v}") cfg.identifiers
              )
            })
            copyIn "$out"
            find "$out" -type f -print0 | LC_ALL=C sort -z | while IFS= read -r -d "" f; do
              case "$(machoType "$f")" in
                2|6|8|fat) ;;
                *) continue ;;
              esac
              b=''${f##*/}
              id=''${ids[$b]:-$b}
              echo "adhocSign: ''${f#$out/} as $id"
              # -C /dev/null: no configuration file from the environment.
              rcodesign sign -C /dev/null --binary-identifier "$id" "$f" > /dev/null
            done
          ''
      );

  # ---------------------------------------------------------------------
  # wasm

  # The single core module in a stage directory.
  oneWasm = helper: ''
    mapfile -d "" wasms < <(find "$work" -type f -name '*.wasm' -print0 | LC_ALL=C sort -z)
    if [ "''${#wasms[@]}" -ne 1 ]; then
      echo "${helper}: expected exactly one .wasm file in the input, found ''${#wasms[@]}" >&2
      exit 1
    fi
    wasm="''${wasms[0]}"
  '';

  wasmBindgen =
    mkHelper
      {
        name = "wasmBindgen";
        description = ''
          Runs `wasm-bindgen` on the input's single `.wasm` file and
          writes its JavaScript glue and processed module to `pkg/`,
          which `install` keeps. The `wasmWeb` preset's first stage.
        '';
        options = {
          target = mkOption {
            type = types.str;
            default = "web";
            example = "nodejs";
            description = ''
              wasm-bindgen's `--target`: the kind of JavaScript to
              generate (`web`, `bundler`, `nodejs`, `deno`,
              `no-modules`, `module`, `experimental-nodejs-module`).
            '';
          };
          package = mkOption {
            type = types.nullOr types.package;
            default = null;
            example = literalExpression "pkgs.wasm-bindgen-cli_0_2_100";
            description = ''
              The wasm-bindgen CLI. It must be the version of the
              `wasm-bindgen` crate the module was built with.

              `null`: the product's `wasmBindgen`, which mkRepository's
              products have (the workspace's
              [`tools.wasmBindgen`](options/workspaces.md#workspacesnametoolswasmbindgen),
              also the wasmWeb preset's test runner). A product made with
              `mkProduct` without it gets the CLI matched from its
              Cargo.lock (`product.lockfile`, or `product.lockEntries`
              for parsed entries):

              1. The version, X.Y.Z, is the lockfile's `wasm-bindgen`
                 package from a registry. Evaluation fails when the
                 lockfile has none, several versions, or one from git or
                 a path.
              2. nixpkgs' `wasm-bindgen-cli_X_Y_Z` from the stage's
                 `pkgs`, when it has that attribute.
              3. Otherwise wasm-bindgen-cli X.Y.Z from crates.io, built
                 with the stage's `pkgs.rustPlatform`, when breakbulk's
                 table `lib/wasm-bindgen-hashes.nix` has its hashes.
              4. Otherwise evaluation fails, naming the version. Pass
                 the CLI here, for example
                 `breakbulk.lib.wasmBindgen.forVersion { inherit pkgs;
                 version = "X.Y.Z"; hashes."X.Y.Z" = { hash = …;
                 cargoHash = …; }; }`.
            '';
          };
          extraArgs = mkOption {
            type = types.listOf types.str;
            default = [ ];
            example = [ "--no-typescript" ];
            description = "More arguments for `wasm-bindgen`, before the input file.";
          };
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          cli =
            if cfg.package != null then
              cfg.package
            else if product ? wasmBindgen then
              product.wasmBindgen
            else if product ? lockfile then
              wasmBindgenCli.forLockfile {
                inherit pkgs;
                inherit (product) lockfile;
              }
            else if product ? lockEntries then
              wasmBindgenCli.forLockfile {
                inherit pkgs;
                entries = product.lockEntries;
              }
            else
              throw "breakbulk stage helper `wasmBindgen` (product `${product.name}`): no wasm-bindgen CLI; the product carries no `lockfile` or `lockEntries` to match it from, so pass `wasmBindgen { package = …; }`";
        in
        pkgs.runCommand (stageName product "wasmBindgen") { nativeBuildInputs = [ cli ]; } ''
          set -euo pipefail
          ${copyIn input}
          work=$TMPDIR/in
          copyIn "$work"
          ${oneWasm "wasmBindgen"}
          # pkg/: wasm-bindgen's layout, which install keeps.
          mkdir -p "$out/pkg"
          wasm-bindgen --target ${escapeShellArg cfg.target} --out-dir "$out/pkg" \
            ${escapeShellArgs cfg.extraArgs} "$wasm"
        ''
      );

  wasmOpt =
    mkHelper
      {
        name = "wasmOpt";
        description = ''
          Runs binaryen's `wasm-opt` on every `.wasm` file, in place. In
          the `wasmWeb` and `wasmComponent` presets.
        '';
        options = {
          flags = mkOption {
            type = types.listOf types.str;
            default = [ "-Oz" ];
            example = [ "-O3" ];
            description = "The optimisation arguments for `wasm-opt`.";
          };
          features = mkOption {
            type = types.listOf types.str;
            default = [
              "bulk-memory"
              "multivalue"
              "mutable-globals"
              "nontrapping-float-to-int"
              "reference-types"
              "sign-ext"
            ];
            description = ''
              The wasm features `wasm-opt` may assume, each passed as
              `--enable-<feature>`. The default is what rustc enables on
              `wasm32-unknown-unknown` since 1.87. wasm-opt's own default
              is the MVP, which rejects a Rust module that uses
              `memory.copy`.
            '';
          };
          binaryen = toolOption "binaryen";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        pkgs.runCommand (stageName product "wasmOpt")
          { nativeBuildInputs = [ (toolOf cfg.binaryen pkgs "binaryen") ]; }
          ''
            set -euo pipefail
            ${copyIn input}
            copyIn "$out"
            find "$out" -type f -name '*.wasm' -print0 | LC_ALL=C sort -z | while IFS= read -r -d "" f; do
              echo "wasmOpt: ''${f#$out/}"
              wasm-opt ${escapeShellArgs (cfg.flags ++ map (f: "--enable-${f}") cfg.features)} "$f" -o "$f.opt"
              mv "$f.opt" "$f"
            done
          ''
      );

  # ---------------------------------------------------------------------
  # wasm metadata (`wasm-tools metadata add`)

  # A value: a string, or a derivation or path whose file the stage reads
  # at build time. `str` first: `package` would turn a store-path string
  # into a derivation, and such a string stays literal.
  metadataValue = types.oneOf [
    types.str
    types.package
    types.path
  ];

  # The fields `wasm-tools metadata add` writes as one string, and the
  # `Cargo.toml` field each one defaults from (as cargo-component's
  # `add_component_metadata` fills them), or null for none.
  metadataStrings = {
    name = {
      what = "The module's or component's name, in the names section.";
      cargo = "name";
    };
    authors = {
      what = "The people or organisation responsible, a free-form string.";
      cargo = "authors";
    };
    description = {
      what = "A description.";
      cargo = "description";
    };
    licenses = {
      what = "The licenses, as an SPDX expression; wasm-tools fails on any other string.";
      cargo = "license";
    };
    source = {
      what = "A URL of the source code; wasm-tools fails on a string that is not a URL.";
      cargo = "repository";
    };
    homepage = {
      what = "A URL with more information; wasm-tools fails on a string that is not a URL.";
      cargo = "homepage";
    };
    revision = {
      what = "The source control revision.";
      cargo = null;
    };
    version = {
      what = "The version of the packaged software.";
      cargo = "version";
    };
  };

  # The defaults from a package's `[package]` table (`product.package`).
  # Cargo's `authors` is a list; cargo-component joins it with ",".
  cargoMetadataOf =
    pkg:
    lib.filterAttrs (_: v: v != null) (
      lib.mapAttrs (
        _: f:
        let
          v = if f.cargo == null then null else pkg.${f.cargo} or null;
        in
        if builtins.isList v then (if v == [ ] then null else concatStringsSep "," v) else v
      ) metadataStrings
    );

  # A field counts as set by its definition's priority, not its value: a
  # `null` the user sets leaves the field out, an unset field (also `null`)
  # takes the Cargo.toml default.
  defaultPrio = (lib.mkOptionDefault null).priority;

  producersOption =
    what: example:
    mkOption {
      type = types.attrsOf metadataValue;
      default = { };
      inherit example;
      description = "${what}, by name, as `NAME=VERSION` in the producers section.";
    };

  metadataOption = mkOption {
    type = types.submodule (
      { options, ... }:
      {
        freeformType = types.attrsOf (
          types.nullOr (
            types.oneOf [
              metadataValue
              (types.listOf metadataValue)
              (types.attrsOf metadataValue)
            ]
          )
        );
        options =
          lib.mapAttrs (
            _: f:
            mkOption {
              type = types.nullOr metadataValue;
              default = null;
              defaultText =
                if f.cargo == null then
                  literalExpression "null"
                else
                  lib.literalMD "the package's `${f.cargo}` from `Cargo.toml`${
                    lib.optionalString (f.cargo == "authors") ", joined with `,`"
                  }, with `cargoMetadata`; else `null`";
              description = "${f.what} `null` leaves it out.";
            }
          ) metadataStrings
          // {
            language = producersOption "Source languages" { Rust = "1.99.0"; };
            processedBy = producersOption "Tools that processed the module" { breakbulk = "0.1.0"; };
            sdk = producersOption "SDKs" { wasi-sdk = "25"; };
            explicit = mkOption {
              type = types.listOf types.str;
              internal = true;
              readOnly = true;
              description = "The string fields given, even as null, which `cargoMetadata` leaves alone.";
            };
          };
        config.explicit = lib.filter (n: options.${n}.highestPrio < defaultPrio) (
          attrNames metadataStrings
        );
      }
    );
    default = { };
    example = literalExpression ''
      {
        name = "app:core";
        revision = revisionFile;   # a derivation: its file's content
        processedBy.breakbulk = "0.1.0";
        homepage = null;           # not from Cargo.toml
      }
    '';
    description = ''
      Metadata for `wasm-tools metadata add`, which works on core
      modules and on components. Each field is passed as the flag of
      its name in kebab case: `processedBy` is `--processed-by`.

      - A string is passed as it is.
      - A derivation or a path is read when the stage runs: the flag
        gets its file's content, without one trailing newline. A string
        such as `"''${drv}"` is not read: it is passed as the store path
        it names.
      - A list is passed once per element.
      - An attribute set is passed once per entry, as `NAME=VERSION`.
      - `null` leaves the field out.

      Fields not listed here are passed the same way, for the flags of
      later wasm-tools versions. With `cargoMetadata`, each string field
      that has a `Cargo.toml` field and is not set here, not even to
      `null`, comes from the package's manifest.
    '';
  };

  cargoMetadataOption = mkOption {
    type = types.bool;
    default = true;
    description = ''
      Fill the `metadata` fields that are not set from the package's
      `Cargo.toml` (`product.package`), as cargo-component does:
      `name`, `authors` (joined with `,`), `description`, `licenses`
      (from `license`), `source` (from `repository`), `homepage` and
      `version`, each when the manifest has it. `false` adds only what
      `metadata` sets. A product without `package` (made with
      `mkProduct` directly) gets no defaults.
    '';
  };

  # The metadata to add: `metadata` with the defaults of `cargoMetadata`,
  # without nulls and empty sets.
  metadataOf =
    cfg: product:
    let
      given = removeAttrs cfg.metadata [
        "_module"
        "explicit"
      ];
      defaults = lib.optionalAttrs cfg.cargoMetadata (
        removeAttrs (cargoMetadataOf (product.package or { })) cfg.metadata.explicit
      );
    in
    lib.filterAttrs (_: v: v != null && v != { } && v != [ ]) (given // defaults);

  # Shell lines that set the array `meta` to the `wasm-tools metadata add`
  # arguments for a metadataOf result, reading derivations and paths when
  # the stage runs.
  metadataShell =
    helper: metadata:
    let
      flagOf =
        k:
        "--"
        + lib.concatMapStrings (c: if lib.toLower c != c then "-" + lib.toLower c else c) (
          lib.stringToCharacters k
        );
      isFile = v: isDerivation v || builtins.isPath v;
      # One argument: `prefix` and then the value.
      arg =
        flag: prefix: v:
        if isFile v then
          ''
            metaRead ${escapeShellArg "${v}"}
            meta+=(${escapeShellArg flag} ${escapeShellArg prefix}"$metaValue")''
        else
          "meta+=(${escapeShellArg flag} ${escapeShellArg (prefix + v)})";
      field =
        k: v:
        let
          flag = flagOf k;
        in
        if isAttrs v && !(isDerivation v) then
          mapAttrsToList (n: arg flag "${n}=") v
        else if builtins.isList v then
          map (arg flag "") v
        else
          [ (arg flag "" v) ];
    in
    ''
      # metaValue: the content of file "$1", without one trailing newline.
      metaRead() {
        if [ ! -f "$1" ]; then
          echo "${helper}: the metadata value $1 is not a file" >&2
          exit 1
        fi
        metaValue=$(cat "$1"; echo x)
        metaValue=''${metaValue%x}
        metaValue=''${metaValue%$'\n'}
      }
      meta=()
      ${concatStringsSep "\n" (lib.concatLists (mapAttrsToList field metadata))}
    '';

  wasmComponentize =
    mkHelper
      {
        name = "wasmComponentize";
        description = ''
          Makes a WebAssembly component from the input's single core
          module with `wasm-tools component new`. The module keeps its
          file name. In the `wasmComponent` preset's chain, `wasmMetadata`
          runs after it.
        '';
        options = {
          adapter = mkOption {
            type = types.nullOr (
              types.oneOf [
                types.package
                types.path
                (types.submodule {
                  options = {
                    name = mkOption {
                      type = types.str;
                      description = "The import module the adapter implements.";
                    };
                    module = mkOption {
                      type = types.either types.package types.path;
                      description = "The adapter module file.";
                    };
                  };
                })
              ]
            );
            default = null;
            example = literalExpression "{ name = \"wasi_snapshot_preview1\"; module = ./wasi_snapshot_preview1.reactor.wasm; }";
            description = ''
              An adapter module (`--adapt`) that implements imports of
              the core module not bound to WIT interfaces, such as
              `wasi_snapshot_preview1`. Either a module file, whose file
              name wasm-tools takes as the import module's name, or
              `{ name; module; }`, where `name` is the import module it
              implements.
            '';
          };
          wasmTools = toolOption "wasm-tools";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          adapt =
            if cfg.adapter == null then
              [ ]
            else if isAttrs cfg.adapter && !(isDerivation cfg.adapter) then
              [
                "--adapt"
                "${cfg.adapter.name}=${cfg.adapter.module}"
              ]
            else
              [
                "--adapt"
                "${cfg.adapter}"
              ];
        in
        pkgs.runCommand (stageName product "wasmComponentize")
          { nativeBuildInputs = [ (toolOf cfg.wasmTools pkgs "wasm-tools") ]; }
          ''
            set -euo pipefail
            ${copyIn input}
            work=$out
            copyIn "$out"
            ${oneWasm "wasmComponentize"}
            wasm-tools component new "$wasm" ${escapeShellArgs adapt} -o "$wasm.component"
            mv "$wasm.component" "$wasm"
          ''
      );

  wasmMetadata =
    mkHelper
      {
        name = "wasmMetadata";
        description = ''
          Adds `metadata` to every `.wasm` file in place with
          `wasm-tools metadata add`, which works on core modules and on
          components (on a component's outermost level). With
          `cargoMetadata`, the default, the fields not set come from the
          package's `Cargo.toml`, as cargo-component fills them. The
          `wasmComponent` preset's last stage before `install`, after
          `wasmComponentize`. With nothing to add it copies its input. It
          fails when the input has no `.wasm` file.
        '';
        options = {
          metadata = metadataOption;
          cargoMetadata = cargoMetadataOption;
          wasmTools = toolOption "wasm-tools";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          meta = metadataOf cfg product;
        in
        pkgs.runCommand (stageName product "wasmMetadata")
          { nativeBuildInputs = [ (toolOf cfg.wasmTools pkgs "wasm-tools") ]; }
          ''
            set -euo pipefail
            ${copyIn input}
            copyIn "$out"
            ${metadataShell "wasmMetadata" meta}
            mapfile -d "" wasms < <(find "$out" -type f -name '*.wasm' -print0 | LC_ALL=C sort -z)
            if [ "''${#wasms[@]}" -eq 0 ]; then
              echo "wasmMetadata: no .wasm file in the input" >&2
              exit 1
            fi
            [ "''${#meta[@]}" -gt 0 ] || exit 0
            for f in "''${wasms[@]}"; do
              echo "wasmMetadata: ''${f#$out/}"
              wasm-tools metadata add "''${meta[@]}" "$f" -o "$f.meta"
              mv "$f.meta" "$f"
            done
          ''
      );

  # ---------------------------------------------------------------------
  # Packaging

  # 1980-01-01T00:00:00Z, the earliest time a zip (DOS) timestamp can hold.
  zipEpoch = "315532800";

  deterministicZip =
    mkHelper
      {
        name = "deterministicZip";
        description = ''
          Packs the input's files into one zip file whose bytes depend
          only on the files' contents, names and execute bits: entries
          in byte order of their paths, every time 1980-01-01 00:00 UTC,
          modes 0644 or 0755, no owners, extra timestamps or directory
          entries. The output is a directory holding the zip file.
        '';
        options = {
          name = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "app-linux-x86_64.zip";
            description = "The zip file's name. `null`: `<product name>.zip`.";
          };
          zip = toolOption "zip";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          fileName = if cfg.name != null then cfg.name else "${product.name}.zip";
        in
        pkgs.runCommand (stageName product "zip") { nativeBuildInputs = [ (toolOf cfg.zip pkgs "zip") ]; }
          ''
            set -euo pipefail
            ${copyIn input}
            tree=$TMPDIR/tree
            copyIn "$tree"
            # Normalise everything zip records: modes (0644, or 0755 when any
            # execute bit is set), times, and entry order (byte order of the
            # path). -X drops uid/gid and extended timestamps, -D directory
            # entries; TZ=UTC because zip stores local time.
            find "$tree" -type d -exec chmod 0755 {} +
            find "$tree" -type f -perm /111 -exec chmod 0755 {} +
            find "$tree" -type f ! -perm /111 -exec chmod 0644 {} +
            find "$tree" -exec touch -h -d @${zipEpoch} {} +
            mkdir -p "$out"
            cd "$tree"
            find . -mindepth 1 -type f | sed 's|^\./||' | LC_ALL=C sort \
              | TZ=UTC zip -X -D -q -@ "$out"/${escapeShellArg fileName}
          ''
      );

  install =
    mkHelper
      {
        name = "install";
        description = ''
          Lays the flat link output out as an installed tree. Every product
          has this stage unless `install = null` removes it.

          A root's file (`product.rootFiles`) goes by its kind: a bin to
          `bin/`, a staticlib to `lib/`, a cdylib or dylib to the target
          traits' `sharedLibraryDir` (`bin/` on Windows and Cygwin, where
          DLLs are found beside the executable; `lib/` elsewhere). Other
          files (renamed or added by a stage, import libraries) go by the
          traits' suffixes: static libraries and `.rlib` to `lib/`, shared
          libraries to `sharedLibraryDir`, executables to `bin/`. Where
          executables have no suffix, an executable file goes to `bin/`. A
          suffix that executables and shared libraries share (`.wasm`)
          decides nothing. A debug side file (`.pdb`) goes next to the file
          of the same stem, else to `bin/`. Anything else stays at the top.
          Top-level directories are copied as they are, so `wasmBindgen`'s
          `pkg/` and a stage's `share/` are kept.

          The link units' debuginfo side files (`product.linkedDebug`:
          `.pdb`, `.dwp`, `.dwo`) go to a `debug` output in the same layout,
          so a `.pdb` sits in `$debug/bin` as its `.exe` does in `$out/bin`.
          Not when an earlier stage split debug information
          (`product.debugSplit`), whose `debug` output holds them, and not
          for wasm.
        '';
      }
      (
        _cfg:
        {
          input,
          product,
          target,
          pkgs,
          ...
        }:
        let
          t = traitsOf target pkgs;
          rootFiles = product.rootFiles or { };
          dirOfKind =
            k:
            if k == "bin" then
              "bin"
            else if k == "cdylib" || k == "dylib" then
              t.sharedLibraryDir
            else
              "lib";
          globOf =
            suffixes: lib.concatMapStringsSep "|" (x: "*${x}") (lib.unique (lib.filter (x: x != "") suffixes));
          ambiguous = t.executableSuffix != "" && t.executableSuffix == t.sharedLibrarySuffix;
          shared = lib.optionals (!ambiguous) [
            t.sharedLibrarySuffix
            "${t.sharedLibrarySuffix}.*"
          ];
          sideFiles = map (a: a.suffix) (
            lib.filter (a: !(a.perObject or false) && !(a.directory or false)) t.debugArtifacts
          );
          # File-name globs by destination; an import library (`.dll.lib`,
          # `.dll.a`) ends in the static suffix.
          globs = {
            lib = globOf (
              [
                t.staticLibrarySuffix
                ".rlib"
              ]
              ++ lib.optionals (t.sharedLibraryDir == "lib") shared
            );
            bin = globOf (
              lib.optional (!ambiguous) t.executableSuffix ++ lib.optionals (t.sharedLibraryDir == "bin") shared
            );
            side = globOf sideFiles;
          };
          # The side files go to install's own `debug` output when no earlier
          # stage split debug information (whose `debug` holds them already).
          debug = (product.linkedDebug or null) != null && !(product.debugSplit or false);
        in
        pkgs.runCommand (stageName product "install")
          (lib.optionalAttrs debug {
            outputs = [
              "out"
              "debug"
            ];
          })
          ''
            set -euo pipefail
            ${copyIn input}
            ${placeDebugFn product target pkgs}
            work=$TMPDIR/in
            copyIn "$work"
            mkdir -p "$out"
            ${lib.optionalString debug ''
              mkdir -p "$debug"
              placeDebug "$debug"
            ''}
            sides=()
            for f in "$work"/* "$work"/.[!.]*; do
              [ -e "$f" ] || continue
              b=$(basename "$f")
              if [ -d "$f" ]; then
                mkdir -p "$out/$b"; cp -R "$f"/. "$out/$b/"; continue
              fi
              case "$b" in
                ${lib.concatStrings (
                  lib.mapAttrsToList (n: k: "${lib.escapeShellArg n}) dest=${dirOfKind k} ;;\n") rootFiles
                )}
                ${lib.optionalString (globs.side != "") "${globs.side}) sides+=(\"$f\"); continue ;;"}
                ${lib.optionalString (globs.lib != "") "${globs.lib}) dest=lib ;;"}
                ${lib.optionalString (globs.bin != "") "${globs.bin}) dest=bin ;;"}
                ${
                  if t.executableSuffix == "" then
                    ''*) if [ -x "$f" ]; then dest=bin; else dest=.; fi ;;''
                  else
                    "*) dest=. ;;"
                }
              esac
              mkdir -p "$out/$dest"
              cp "$f" "$out/$dest/$b"
            done
            for f in "''${sides[@]}"; do
              b=$(basename "$f")
              dest=bin
              for d in bin lib; do
                if compgen -G "$out/$d/''${b%.*}.*" > /dev/null; then dest=$d; break; fi
              done
              mkdir -p "$out/$dest"
              cp "$f" "$out/$dest/$b"
            done
          ''
      );

  # The `flags` outputs of the build-script runs of the product's target
  # that its roots depend on, as shell words: `product.buildScriptFlags`
  # is `{ rootInfo; }`, the roots' `breakbulk-root.json` files that list
  # them at build time (mkRepository's products), or a list of them (a
  # product made with mkProduct directly).
  buildScriptFlagsWords =
    helperName: product: pkgs:
    let
      flags = product.buildScriptFlags or null;
    in
    if flags == null then
      throw "breakbulk stage helper `${helperName}`: this product does not know its target's build-script runs (`product.buildScriptFlags`; #23)"
    else if builtins.isList flags then
      lib.concatMapStringsSep " " (f: lib.escapeShellArg "${f}") flags
    else
      "$(${pkgs.buildPackages.jq}/bin/jq -r '(.buildScriptFlags // [])[]' ${lib.escapeShellArgs flags.rootInfo} | sort -u)";

  # Shell lines defining `placedFiles`, which prints, one per line, the
  # files the target's build scripts placed next to the binaries: the
  # regular files and symlinks directly in each `<profile>` copy a run's
  # `directives.json` names (`targetDirs`, the entries not ending in
  # `/deps`; #23). Cargo's `target/<profile>` holds them beside the bins,
  # where `cargo run` and a Windows loader find them.
  placedFilesFn = helperName: product: pkgs: ''
    placedFiles() {
      local f d
      for f in ${buildScriptFlagsWords helperName product pkgs}; do
        f=$f/directives.json
        ${pkgs.buildPackages.jq}/bin/jq -r '(.targetDirs // [])[] | select(endswith("/deps") | not)' "$f"
      done | while IFS= read -r d; do
        find "$d" -mindepth 1 -maxdepth 1 \( -type f -o -type l \)
      done | sort -u
    }
  '';

  buildScriptFiles =
    mkHelper
      {
        name = "buildScriptFiles";
        description = ''
          Copies the files the build scripts of the product's target
          placed next to the binaries (Cargo's `target/<profile>`, where
          `cargo run` and a Windows loader find them: shared libraries that
          sdl2-sys `bundled` or ort-sys `copy-dylibs` copy there, Tauri's
          external binaries and resources) into the product, beside its own
          files. `install` then lays them out with them: a DLL next to the
          `.exe` in `bin/`, a `.so` in `lib/`, where on Linux the binary
          needs a run path to find it (`patchelfRpath`). Symlinks are
          resolved. A file name the product already has fails the stage.
          Run it before `install`.
        '';
      }
      (
        _cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        pkgs.runCommand (stageName product "buildScriptFiles") { } ''
          set -euo pipefail
          ${copyIn input}
          ${placedFilesFn "buildScriptFiles" product pkgs}
          copyIn "$out"
          placedFiles | while IFS= read -r f; do
            b=''${f##*/}
            if [ -e "$out/$b" ]; then
              echo "buildScriptFiles: ${product.name} already has $b; a build script also placed $f" >&2
              exit 1
            fi
            cp -L "$f" "$out/$b"
            echo "buildScriptFiles: ${product.name}: $b (from $f)"
          done
        ''
      );

  # The store path a source lies in, not the source itself: a git crate's
  # source is a directory inside its tree, and a closure and a reference
  # scan know whole store paths only.
  sourceStoreRoot =
    s:
    let
      rel = lib.removePrefix "${builtins.storeDir}/" s;
    in
    if rel == s then s else "${builtins.storeDir}/${lib.head (lib.splitString "/" rel)}";
  sourceStoreRoots = l: lib.unique (map (s: sourceStoreRoot (util.devirtualizeAndDiscard "${s}")) l);

  # An extended regular expression matching `<storeDir>/<hash>-<name>`
  # for each of `names`. The name ends there: no store path name goes on
  # with a character the expression excludes after it. The hash is Nix's
  # base 32 (no e, o, t, u), so a hash blanked to `e`s no longer matches.
  namedStorePathRegex =
    names:
    "${lib.escapeRegex builtins.storeDir}/[0-9a-df-np-sv-z]{32}-(${concatStringsSep "|" (map lib.escapeRegex names)})([^A-Za-z0-9+._?=-]|$)";
  # The columns of the hash in such a match.
  hashColumns =
    let
      from = lib.stringLength builtins.storeDir + 2;
    in
    "${toString from}-${toString (from + 31)}";
  # The names a stage or check recognises sources by: `names`, or the
  # product's source views'.
  sourceNamesOf =
    names: product:
    if names != null then names else lib.optional (product ? sourceViewName) product.sourceViewName;

  # Where stage `self` goes to run on the flat link output in this
  # product: after its last other stage before `install`, before `install`
  # (when it has one). A check knows the order (`product.stageOrder`),
  # which may hold `self` already: a stage cannot run after itself.
  beforeInstallPosition =
    self: product:
    let
      order = lib.remove self (product.stageOrder or [ "install" ]);
      installAt = lib.lists.findFirstIndex (s: s == "install") null order;
      before = if installAt == null then order else lib.take installAt order;
    in
    lib.optionalString (before != [ ]) "after = \"${lib.last before}\"; "
    + lib.optionalString (lib.elem "install" order) "before = \"install\"; ";

  # Not part of `install` or of any default: a program that opens the path
  # at run time (`CARGO_MANIFEST_DIR/assets/…`) works only while the source
  # is in its closure.
  removeSourceReferences =
    mkHelper
      {
        name = "removeSourceReferences";
        description = ''
          Replaces the hash of every source store path in the product's
          files with `e`s of the same length, as nixpkgs'
          `remove-references-to` does, and changes nothing else. The
          product then no longer references its sources, and
          `noSourceReferences` passes. The usual cause of such a
          reference is `env!("CARGO_MANIFEST_DIR")` kept in a string:
          rustc's path remapping rewrites panic locations, `file!()` and
          debug information, not `env!` values.

          It finds source views by their store path name in the files,
          rather than from a list of their paths, so it does not depend
          on them: an edit that changes a view but no unit (a README)
          leaves the stage, the product and everything that uses the
          product as they were.

          Use it only when the program never reads the path: a program
          that opens `CARGO_MANIFEST_DIR/assets/…` at run time finds it
          only while the source is in its closure. It is never added on
          its own; add it per package, where `noSourceReferences`'s
          failure says (here, on Linux with `debugInfo = "split"`):

          ```nix
          packages.app.stages.removeSourceReferences = {
            after = "splitDebug";
            run = breakbulk.lib.stageHelpers.removeSourceReferences;
          };
          ```

          It edits bytes, so it breaks a code signature made before it
          (the linker signs every binary for Apple's arm64 targets):
          `presets.darwin`'s `adhocSign`, after `install`, signs it again.
        '';
        options.sources = mkOption {
          type = types.nullOr (types.listOf storePathType);
          default = null;
          description = ''
            Store paths whose hashes are replaced, besides those `names`
            finds. `null`: the product's `sourcePaths` (its crate sources
            and vendor directory).
          '';
        };
        options.names = mkOption {
          type = types.nullOr (types.listOf types.str);
          default = null;
          description = ''
            Store path names: the hash of every `<storeDir>/<hash>-<name>`
            in the product's files is replaced, there and wherever else
            in them it appears. `null`: the product's `sourceViewName`,
            the name of every source view.
          '';
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          sources = if cfg.sources != null then cfg.sources else product.sourcePaths or [ ];
          names = sourceNamesOf cfg.names product;
          hashes = map (s: lib.substring 0 32 (lib.removePrefix "${builtins.storeDir}/" s)) (
            lib.filter (lib.hasPrefix "${builtins.storeDir}/") (sourceStoreRoots sources)
          );
        in
        pkgs.runCommand (stageName product "removeSourceReferences")
          {
            hashes = concatStringsSep "\n" hashes + "\n";
            passAsFile = [ "hashes" ];
            namedRegex = lib.optionalString (names != [ ]) (namedStorePathRegex names);
          }
          ''
            set -euo pipefail
            ${copyIn input}
            copyIn "$out"
            filler=${lib.fixedWidthString 32 "e" ""}
            find "$out" -type f -print0 | LC_ALL=C sort -z > $TMPDIR/files
            # Every file's named paths first: one file may name a path in
            # full and another only its hash.
            {
              cat "$hashesPath"
              if [ -n "$namedRegex" ]; then
                while IFS= read -r -d "" f; do
                  # -a: a binary file is searched as text.
                  { LC_ALL=C grep -aoE "$namedRegex" "$f" || true; } | cut -c ${hashColumns}
                done < $TMPDIR/files
              fi
            } | { grep -x '[0-9a-z]\{32\}' || true; } | LC_ALL=C sort -u > $TMPDIR/hashes
            hashesPath=$TMPDIR/hashes
            script=()
            while IFS= read -r h; do
              script+=(-e "s|$h|$filler|g")
            done < "$hashesPath"
            [ ''${#script[@]} -gt 0 ] || exit 0
            while IFS= read -r -d "" f; do
              found=$(LC_ALL=C grep -aoFf "$hashesPath" "$f" | LC_ALL=C sort -u | tr '\n' ' ' || true)
              [ -n "$found" ] || continue
              echo "removeSourceReferences: ''${f#$out/}: $found"
              LC_ALL=C sed -i "''${script[@]}" "$f"
            done < $TMPDIR/files
          ''
      );

  # ---------------------------------------------------------------------
  # Build-script outputs

  # Shell lines defining the lookups of docs/src/reference/stage-functions.md
  # ("Build-script runs") over the runs `buildScriptFlagsWords` names.
  # They check at build time in both modes: in dynamic-derivation mode the
  # runs are known only then.
  buildScriptLookupsFn =
    helperName: product: pkgs:
    let
      jq = "${pkgs.buildPackages.jq}/bin/jq";
      p = product.name;
    in
    ''
      buildScriptRuns() {
        local f
        for f in ${buildScriptFlagsWords helperName product pkgs}; do
          ${jq} -c --arg flags "$f" '. + { flags: $flags }' "$f/metadata.json"
        done
      }
      buildScriptOutDir() {
        local runs n
        if [ $# -lt 1 ] || [ $# -gt 2 ]; then
          echo "buildScriptOutDir: usage: buildScriptOutDir <package> [<version>]" >&2
          return 1
        fi
        runs=$(buildScriptRuns | ${jq} -sc --arg p "$1" --arg v "''${2-}" \
          'map(select(.package == $p and ($v == "" or .version == $v)))') || return 1
        n=$(${jq} length <<< "$runs")
        if [ "$n" = 1 ]; then
          ${jq} -r '.[0].out' <<< "$runs"
          return 0
        elif [ "$n" = 0 ]; then
          echo "buildScriptOutDir: ${p} depends on no build-script run of $1''${2:+ $2}; the runs below it are of: $(buildScriptRuns | ${jq} -sr '[.[] | "\(.package) \(.version)"] | unique | if . == [] then "none" else join(", ") end')" >&2
        else
          echo "buildScriptOutDir: ${p} depends on several build-script runs of $1: $(${jq} -r '[.[] | "\(.package) \(.version) (OUT_DIR \(.out))"] | join(", ")' <<< "$runs"); name one by its version" >&2
        fi
        return 1
      }
      buildScriptMetadata() {
        local runs n
        if [ $# -ne 2 ]; then
          echo "buildScriptMetadata: usage: buildScriptMetadata <links> <key>" >&2
          return 1
        fi
        runs=$(buildScriptRuns | ${jq} -sc --arg l "$1" 'map(select(.links == $l))') || return 1
        n=$(${jq} length <<< "$runs")
        if [ "$n" = 0 ]; then
          echo "buildScriptMetadata: ${p} depends on no build-script run with links = \"$1\"; the links names below it: $(buildScriptRuns | ${jq} -sr '[.[] | .links // empty] | unique | if . == [] then "none" else join(", ") end')" >&2
          return 1
        elif [ "$n" != 1 ]; then
          echo "buildScriptMetadata: ${p} depends on several build-script runs with links = \"$1\": $(${jq} -r '[.[] | "\(.package) \(.version)"] | join(", ")' <<< "$runs")" >&2
          return 1
        fi
        if ! ${jq} -e --arg k "$2" 'any(.[0].metadata[]; .[0] == $k)' <<< "$runs" > /dev/null; then
          echo "buildScriptMetadata: the build script of $(${jq} -r '.[0] | "\(.package) \(.version)"' <<< "$runs") (links = \"$1\") printed no metadata key \"$2\"; its keys: $(${jq} -r '[.[0].metadata[][0]] | unique | if . == [] then "none" else join(", ") end' <<< "$runs")" >&2
          return 1
        fi
        ${jq} -r --arg k "$2" '[.[0].metadata[] | select(.[0] == $k)] | last | .[1]' <<< "$runs"
      }
    '';

  # A path relative to a directory, inside it.
  relativePathType =
    types.addCheck types.str (
      s: s != "" && !(lib.hasPrefix "/" s) && !(lib.elem ".." (lib.splitString "/" s))
    )
    // {
      description = "relative path without `..`";
    };

  buildScriptPath =
    mkHelper
      {
        name = "buildScriptPath";
        description = ''
          Copies a file or directory that a build script of the
          product's target made into the product, at `to`. Name it one
          of two ways:

          - `links` and `key`: the path a script publishes as `links`
            metadata (`cargo::metadata=<key>=<path>`), which a
            dependent's build script sees as `DEP_<LINKS>_<KEY>`. Cargo
            defines this interface, so prefer it where the script has
            one. wasmtime's C API publishes its headers so:
            `{ links = "wasmtime-c-api"; key = "include"; to = "include"; }`.
          - `package` and `from`: a path in the `OUT_DIR` of the
            package's build-script run, for a script without `links`.
            When the product's roots depend on two versions of the
            package, `version` says which; without it the stage fails
            naming them.

          The run is one of those the product's roots depend on
          ([Build-script runs](stage-functions.md#build-script-runs)).
          Symlinks are resolved. A path the product already has fails
          the stage. `install` keeps a top-level directory as it is, so
          the stage can run before `install` or after it.
        '';
        options = {
          links = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "wasmtime-c-api";
            description = "The `links` name of the package whose build script publishes the path. Set `key` with it.";
          };
          key = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "include";
            description = ''
              The metadata key whose value is the path, as the script
              prints it. When it prints the key more than once, the last
              value counts, as for `DEP_<LINKS>_<KEY>`.
            '';
          };
          package = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "wasmtime-c-api-impl";
            description = "The name of the package whose build script made the path. Set `from` with it.";
          };
          version = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "50.0.1";
            description = "The version of `package`. `null`: the one version the product's roots depend on.";
          };
          from = mkOption {
            type = types.nullOr relativePathType;
            default = null;
            example = "include";
            description = "The path relative to the run's `OUT_DIR`; `.` is the whole directory.";
          };
          to = mkOption {
            type = relativePathType;
            example = "include";
            description = "Where the path goes, relative to the top of the product.";
          };
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          byLinks = cfg.links != null || cfg.key != null;
          byPackage = cfg.package != null || cfg.version != null || cfg.from != null;
          complete =
            if byLinks then
              cfg.links != null && cfg.key != null && !byPackage
            else
              cfg.package != null && cfg.from != null;
          lookup =
            if byLinks then
              "buildScriptMetadata ${
                escapeShellArgs [
                  cfg.links
                  cfg.key
                ]
              }"
            else
              "buildScriptOutDir ${
                escapeShellArgs ([ cfg.package ] ++ lib.optional (cfg.version != null) cfg.version)
              }";
        in
        if !complete then
          throw "breakbulk stage helper `buildScriptPath` (product `${product.name}`): set `links` and `key`, or `package` and `from` (with `version` when needed), and not options of both"
        else
          pkgs.runCommand (stageName product "buildScriptPath") { } ''
            set -euo pipefail
            ${copyIn input}
            ${buildScriptLookupsFn "buildScriptPath" product pkgs}
            copyIn "$out"
            src=$(${lookup})
            ${
              if byLinks then
                ''
                  case $src in
                    /*) ;;
                    *)
                      echo "buildScriptPath: ${product.name}: the value of links metadata \"${cfg.key}\" is not an absolute path: $src" >&2
                      exit 1
                      ;;
                  esac
                ''
              else
                "src=$src/${escapeShellArg cfg.from}"
            }
            if [ ! -e "$src" ]; then
              echo "buildScriptPath: ${product.name}: $src does not exist" >&2
              exit 1
            fi
            dest=$out/${escapeShellArg cfg.to}
            if [ -e "$dest" ] || [ -L "$dest" ]; then
              echo "buildScriptPath: ${product.name} already has ${cfg.to}; the build script also made $src" >&2
              exit 1
            fi
            mkdir -p "$(dirname "$dest")"
            cp -RL --no-preserve=ownership "$src" "$dest"
            chmod -R u+w "$dest"
            echo "buildScriptPath: ${product.name}: ${cfg.to} (from $src)"
          ''
      );

  # ---------------------------------------------------------------------
  # Checks

  # The last line of a failing check's message: how to remove it. The
  # name comes from `product.checkName`, not the helper's name, because a
  # check may run a helper under another name (linuxPortable's
  # `portableLibraries`).
  removeCheckLine =
    helperName: product: when:
    "or, when ${product.name} ${when}: packages.${product.name}.checks.${
      product.checkName or helperName
    } = null;";

  buildScriptFilesIncluded =
    mkHelper
      {
        name = "buildScriptFilesIncluded";
        kind = "check";
        description = ''
          Fails when a build script of the product's target placed files
          next to the binaries (Cargo's `target/<profile>`, where `cargo run`
          and a Windows loader find them) and the product holds no file of
          that name. The message names the files, the `buildScriptFiles`
          stage that includes them, at its place in this product's stage
          order, and how to remove the check. Every product has it as the
          check `buildScriptFiles`; it passes when no build script placed
          anything.
        '';
      }
      (
        _cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          stanza = "packages.${product.name}.stages.buildScriptFiles = { ${beforeInstallPosition "buildScriptFiles" product}run = breakbulk.lib.stageHelpers.buildScriptFiles { }; };";
          removal = removeCheckLine "buildScriptFiles" product "does not need them at run time";
        in
        pkgs.runCommand "${product.name}-build-script-files" { inherit stanza removal; } ''
          set -euo pipefail
          ${placedFilesFn "buildScriptFilesIncluded" product pkgs}
          missing=()
          while IFS= read -r f; do
            [ -n "$f" ] || continue
            b=''${f##*/}
            if [ -z "$(find ${input}/ -name "$b" -print -quit)" ]; then
              missing+=("$b (from $f)")
            fi
          done < <(placedFiles)
          if [ ''${#missing[@]} -gt 0 ]; then
            {
              echo "buildScriptFiles: build scripts placed files next to the binaries, where cargo run finds them, but ${product.name} does not include them:"
              printf '  %s\n' "''${missing[@]}"
              echo "Include them: $stanza"
              echo "$removal"
            } >&2
            exit 1
          fi
          touch $out
        ''
      );

  # Paths are compared as strings, so they are not realised for the check.
  # Only toolchain paths found in the closure cost a scan for the
  # libraries the output loads.
  noSourceReferences =
    mkHelper
      {
        name = "noSourceReferences";
        kind = "check";
        description = ''
          Fails when the closure of the checked output (by default the
          product's main output) contains a source path or a Rust toolchain
          path: a std panic location that names rust-src, or an embedded
          `CARGO`, makes the whole toolchain a run-time dependency. Source
          views are recognised by their store path name, crate sources
          and the vendor directory by their paths. A separate `debug`
          output is not checked. Every product has this check unless it is
          removed.

          A source named only by files matching `sourcesAllowedIn` is
          allowed. One toolchain reference is allowed: a toolchain path
          holding a shared library the checked output loads (read from its
          files' ELF `NEEDED` entries and PE imports, looked up in the
          path's `lib`, `bin` and `lib/rustlib/<target>/{lib,bin}`). So a
          binary linked with `-C prefer-dynamic` may reference the sysroot
          whose `libstd-*.so` it loads; rustc's own component, cargo and
          rust-src never are. A rust-overlay toolchain's joined sysroot
          brings its rustc and cargo components along, so such a binary
          still fails there.

          The failure names, for each path it reports, the paths of the
          closure that reference it: the checked output itself (`directly`)
          or others, such as the workspace's vendor directory, which names
          every crate source. When a source is referenced, it says that
          `env!("CARGO_MANIFEST_DIR")` kept in a string is the usual cause,
          and names the `removeSourceReferences` stage, at its place in the
          product's stage order (or, when the product has that stage
          already, its `sources`), besides narrowing and removing the
          check.
        '';
        options =
          let
            paths =
              what: default:
              mkOption {
                type = types.nullOr (types.listOf storePathType);
                default = null;
                description = "The ${what} store paths. `null`: ${default}.";
              };
          in
          {
            sources = paths "source" "the product's `sourcePaths` (its crate sources and vendor directory)";
            names = mkOption {
              type = types.nullOr (types.listOf types.str);
              default = null;
              description = ''
                Store path names: a path of the closure with one of them is
                a source too. `null`: the product's `sourceViewName`, the
                name of every source view.
              '';
            };
            toolchain = paths "Rust toolchain" "the product's `toolchainPaths` (rustc, its sysroot, cargo, rust-src). `[ ]` checks sources only";
            sourcesAllowedIn = mkOption {
              type = types.nullOr (types.listOf types.str);
              default = null;
              example = [ "libapp-*.a" ];
              description = ''
                File name globs (in any directory) whose own references to
                sources are allowed; a source another file names still
                fails. `null`: the product's `sourcesAllowedIn` (each
                staticlib root's archive, whose objects keep their debug
                information for the final link).
              '';
            };
          };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          sources = if cfg.sources != null then cfg.sources else product.sourcePaths or [ ];
          names = sourceNamesOf cfg.names product;
          toolchain = if cfg.toolchain != null then cfg.toolchain else product.toolchainPaths or [ ];
          allowedIn =
            if cfg.sourcesAllowedIn != null then cfg.sourcesAllowedIn else product.sourcesAllowedIn or [ ];
          listFile = name: l: builtins.toFile name (concatStringsSep "\n" (sourceStoreRoots l) + "\n");
          checkName = product.checkName or "noSourceReferences";
          scrubbing = lib.elem "removeSourceReferences" (product.stageOrder or [ ]);
        in
        pkgs.runCommand "${product.name}-no-source-references"
          {
            closure = pkgs.closureInfo { rootPaths = [ input ]; };
            sourcesList = listFile "sources" sources;
            namedRegex = lib.optionalString (names != [ ]) "^${namedStorePathRegex names}";
            toolchainList = listFile "toolchain" toolchain;
            # readelf reads ELF of every architecture; objdump -p prints PE
            # imports ("DLL Name:").
            binutils = pkgs.buildPackages.binutils-unwrapped;
            allowedIn = concatStringsSep "\n" allowedIn;
            narrowing = "packages.${product.name}.checks.${checkName}.run = breakbulk.lib.stageHelpers.noSourceReferences { toolchain = [ ]; };";
            scrub =
              if scrubbing then
                "packages.${product.name}.stages.removeSourceReferences.run = breakbulk.lib.stageHelpers.removeSourceReferences { sources = [ <the paths that name them> ]; };"
              else
                "packages.${product.name}.stages.removeSourceReferences = { ${beforeInstallPosition "removeSourceReferences" product}run = breakbulk.lib.stageHelpers.removeSourceReferences; };";
            removal = removeCheckLine "noSourceReferences" product "may reference them";
          }
          ''
            set -euo pipefail
            allSources=$TMPDIR/sources
            {
              cat "$sourcesList"
              [ -z "$namedRegex" ] || grep -E "$namedRegex" "$closure/store-paths" || true
            } > "$allSources"
            bad=0
            badSource=0
            # Which closure path references which (`<ref> <path>` lines),
            # from closureInfo's registration: each path, its NAR hash and
            # size, an empty deriver, the number of references, then them.
            awk '
              st == 0 { p = $0; st = 1; next }
              st < 4 { st++; next }
              st == 4 { n = $0 + 0; st = n > 0 ? 5 : 0; next }
              { if ($0 != p) print $0 " " p; if (--n == 0) st = 0 }
            ' "$closure/registration" > $TMPDIR/referrers
            # How the checked output reaches closure path "$1": directly,
            # or through the paths that reference it.
            via() {
              local direct= others=() r
              while IFS= read -r r; do
                if [ "$r" = ${input} ]; then direct=1; else others+=("$r"); fi
              done < <(awk -v s="$1" '$1 == s { print $2 }' $TMPDIR/referrers | sort -u)
              if [ -n "$direct" ]; then
                printf 'directly'
                [ ''${#others[@]} -eq 0 ] || printf ' and '
              fi
              if [ ''${#others[@]} -gt 0 ]; then
                printf 'through %s' "''${others[0]}"
                for r in "''${others[@]:1}"; do printf ', %s' "$r"; done
              fi
            }
            # The shared libraries the checked output's files load (computed
            # once, on first use).
            needed=
            neededLibs() {
              [ -z "$needed" ] || return 0
              needed=$TMPDIR/needed
              find -L ${input} -type f | while IFS= read -r f; do
                { "$binutils/bin/readelf" -d "$f" 2>/dev/null || true; } \
                  | sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p'
                { "$binutils/bin/objdump" -p "$f" 2>/dev/null || true; } \
                  | sed -n 's/^[[:space:]]*DLL Name: *//p'
              done | sort -u > "$needed"
            }
            # Whether toolchain path "$1" holds a library the output loads.
            loadsFrom() {
              neededLibs
              local n d
              while IFS= read -r n; do
                [ -n "$n" ] || continue
                for d in "$1/lib" "$1/bin" "$1"/lib/rustlib/*/lib "$1"/lib/rustlib/*/bin; do
                  if [ -e "$d/$n" ]; then
                    echo "noSourceReferences: ${product.name} loads $n from the Rust toolchain's $1: allowed" >&2
                    return 0
                  fi
                done
              done < "$needed"
              return 1
            }
            while IFS= read -r s; do
              [ -n "$s" ] || continue
              if grep -qxF "$s" "$closure/store-paths"; then
                if [ -n "$allowedIn" ]; then
                  excludes=()
                  while IFS= read -r f; do excludes+=("--exclude=$f"); done <<< "$allowedIn"
                  # -a: an archive is binary, and grep would only say so.
                  if ! grep -RlqaF "''${excludes[@]}" "$s" ${input}; then
                    echo "noSourceReferences: ${product.name} references source $s only from files matching ${concatStringsSep ", " allowedIn}: allowed" >&2
                    continue
                  fi
                fi
                echo "noSourceReferences: ${product.name} (${builtins.unsafeDiscardStringContext "${input}"}) references source $s $(via "$s")" >&2
                bad=1
                badSource=1
              fi
            done < "$allSources"
            while IFS= read -r s; do
              [ -n "$s" ] || continue
              if grep -qxF "$s" "$closure/store-paths" && ! loadsFrom "$s"; then
                echo "noSourceReferences: ${product.name} (${builtins.unsafeDiscardStringContext "${input}"}) references the Rust toolchain $s $(via "$s")" >&2
                bad=1
              fi
            done < "$toolchainList"
            if [ "$bad" = 1 ]; then
              {
                echo "Source and toolchain paths must not reach shipped outputs; see \"Source paths and debug information\" in the breakbulk documentation: https://schlarpc.github.io/breakbulk/explanation/products.html#source-paths-and-debug-information"
                if [ "$badSource" = 1 ]; then
                  echo "A source path in a product usually comes from env!(\"CARGO_MANIFEST_DIR\") kept in a string, which rustc's path remapping does not rewrite."
                  ${
                    if scrubbing then
                      ''echo "The removeSourceReferences stage runs but leaves them: blank the hashes of the paths named above in its sources: $scrub"''
                    else
                      ''echo "When the program never reads that path, blank its hash: $scrub"''
                  }
                fi
                echo "A toolchain path is allowed only when it holds a shared library the product loads, such as libstd-*.so with -C prefer-dynamic."
                echo "Check sources only: $narrowing"
                echo "$removal"
              } >&2
              exit 1
            fi
            touch "$out"
          ''
      );
  # ---------------------------------------------------------------------
  # Run-time libraries

  # The sonames of glibc's own libraries, in every release since 2.17 (the
  # oldest a Rust std supports): what an ELF program for "any glibc Linux"
  # may load besides what it links statically, as manylinux's policy
  # (auditwheel) allows for Python wheels. GCC's runtime libraries are a
  # separate list (`gccRuntimeLibraries`). The dynamic loaders are matched
  # by name (`ld-linux-*.so.*`, `ld64.so.*`).
  glibcLibraries = [
    "libc.so.6"
    "libm.so.6"
    "libmvec.so.1"
    "libpthread.so.0"
    "libdl.so.2"
    "librt.so.1"
    "libutil.so.1"
    "libresolv.so.2"
    "libnsl.so.1"
    "libcrypt.so.1"
    "libanl.so.1"
    "libBrokenLocale.so.1"
    "libthread_db.so.1"
    "ld-linux-*.so.*"
    "ld-linux.so.*"
    "ld64.so.*"
  ];

  # GCC's runtime libraries, which manylinux's policy (PEP 599 and later)
  # also allows, since nearly every glibc system has them: the unwinder
  # and C++ standard library a C++ dependency built with g++ loads.
  # linuxPortable allows them by default; a Rust program
  # linked by zig needs neither (zig links its own unwinder).
  gccRuntimeLibraries = [
    "libgcc_s.so.1"
    "libstdc++.so.6"
  ];

  # Like auditwheel's policy check, it reads the files, not their
  # store-path references, so it holds for a library found anywhere at
  # run time.
  neededLibraries =
    mkHelper
      {
        name = "neededLibraries";
        kind = "check";
        description = ''
          Fails when an ELF file in the checked output names in `NEEDED`
          (the shared libraries the dynamic loader loads for it) a
          library that `allowed` does not match, naming the file, the
          library and `why`. It reads the files, as auditwheel reads a
          wheel, so it holds wherever the library is found at run time.
          `linuxPortable`'s `portableLibraries` check.
        '';
        options = {
          allowed = mkOption {
            type = types.listOf types.str;
            default = glibcLibraries;
            defaultText = literalExpression "breakbulk.lib.stageHelpers.glibcLibraries";
            example = literalExpression "breakbulk.lib.stageHelpers.glibcLibraries ++ breakbulk.lib.stageHelpers.gccRuntimeLibraries ++ [ \"libz.so.1\" ]";
            description = ''
              Shell glob patterns of the sonames a file may need.
              `breakbulk.lib.stageHelpers.glibcLibraries` lists glibc's own
              libraries in every release since 2.17 and its dynamic
              loaders; `gccRuntimeLibraries` lists `libgcc_s.so.1` and
              `libstdc++.so.6`, which manylinux's policy also allows.
            '';
          };
          why = mkOption {
            type = types.str;
            default = "";
            example = "a portable Linux binary loads only glibc's libraries";
            description = "Why other libraries are not allowed, for the failure message.";
          };
          binutils = binutilsOption;
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          target ? { },
          ...
        }:
        let
          inherit (binutilsFor cfg pkgs target) package prefix;
        in
        pkgs.runCommand (stageName product "neededLibraries")
          {
            nativeBuildInputs = [ package ];
            removal = removeCheckLine "neededLibraries" product "may load them";
          }
          ''
            set -euo pipefail
            ${isElfFn}
            allowed=(${escapeShellArgs cfg.allowed})
            why=${escapeShellArg (lib.optionalString (cfg.why != "") ": ${cfg.why}")}
            bad=0
            mkdir -p $out
            while IFS= read -r -d "" f; do
              isElf "$f" || continue
              rel=''${f#${input}/}
              while IFS= read -r lib; do
                ok=0
                for p in "''${allowed[@]}"; do
                  # Unquoted: a glob pattern.
                  if [[ $lib == $p ]]; then ok=1; break; fi
                done
                if [ "$ok" = 1 ]; then
                  echo "$rel: $lib" >> $out/needed
                else
                  echo "neededLibraries: ${product.name}: $rel needs $lib, which is not an allowed run-time library$why" >&2
                  bad=1
                fi
              done < <(${prefix}readelf -dW "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p')
            done < <(find -L ${input} -type f -print0 | LC_ALL=C sort -z)
            if [ "$bad" = 1 ]; then
              echo "$removal" >&2
              exit 1
            fi
            touch $out/needed
          ''
      );
  bundleLibraries =
    mkHelper
      {
        name = "bundleLibraries";
        description = ''
          Copies into the product the shared libraries its ELF files name
          in `NEEDED` that one of `from` holds, and those that the copies
          need in turn, into the install layout's library directory (the
          target's `sharedLibraryDir`). A library the product has already,
          or that no directory of `from` holds (the platform's own), is
          left alone. Runs after `install`, as a runtime that ships with
          the product: `presets.android` adds it for the NDK's
          `libc++_shared.so`, which an app ships next to the libraries
          that need it.
        '';
        options = {
          from = mkOption {
            type = types.listOf storePathType;
            example = literalExpression ''[ "''${ndk.sysroot}/usr/lib/aarch64-linux-android" ]'';
            description = "The directories to take libraries from, in order.";
          };
          binutils = binutilsOption;
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          target ? { },
          ...
        }:
        let
          inherit (binutilsFor cfg pkgs target) package prefix;
          libDir = (traitsOf target pkgs).sharedLibraryDir;
        in
        pkgs.runCommand (stageName product "bundleLibraries") { nativeBuildInputs = [ package ]; } ''
          set -euo pipefail
          ${copyIn input}
          ${isElfFn}
          copyIn "$out"
          from=(${escapeShellArgs (map toString cfg.from)})
          # Until a pass copies nothing: a copy may need more.
          more=1
          while [ "$more" = 1 ]; do
            more=0
            while IFS= read -r -d "" f; do
              isElf "$f" || continue
              while IFS= read -r lib; do
                if [ -n "$(find "$out" -name "$lib" -print -quit)" ]; then continue; fi
                for d in "''${from[@]}"; do
                  if [ -f "$d/$lib" ]; then
                    mkdir -p "$out/${libDir}"
                    cp -L "$d/$lib" "$out/${libDir}/$lib"
                    chmod u+w "$out/${libDir}/$lib"
                    echo "bundleLibraries: ''${f#$out/} needs $lib, from $d"
                    more=1
                    break
                  fi
                done
              done < <(${prefix}readelf -dW "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\]$/\1/p')
            done < <(find "$out" -type f -print0 | LC_ALL=C sort -z)
          done
        ''
      );

  nativeDebugSymbols =
    mkHelper
      {
        name = "nativeDebugSymbols";
        description = ''
          Names the debug files of the product's shared libraries as
          Play Console and the Android Gradle Plugin's
          `debugSymbolLevel = FULL` do: `<dir>/<abi>/<lib>.so.dbg` in the
          `debug` output, a relative symlink to the build-ID file
          `splitDebug` wrote for that library (`lib/debug/.build-id/…`,
          already the `--only-keep-debug` file AGP writes), and with `zip`,
          `<dir>.zip` holding those entries, the file Play Console's
          "native debug symbols" upload takes. The zip's bytes depend only
          on the files' contents and names, as `deterministicZip`'s do.

          Each cdylib and dylib root (`product.rootFiles`) is looked up by
          its GNU build ID; one without a build-ID debug file (no debug
          info, or `debugInfo` other than `"split"`) is left out, with a
          message. The product's files are left as they are.
          `presets.android` adds this stage after `install`.
        '';
        options = {
          dir = mkOption {
            type = types.str;
            default = "native-debug-symbols";
            description = "The directory in the `debug` output, and the zip file's name without `.zip`.";
          };
          abi = mkOption {
            type = types.nullOr types.str;
            default = null;
            example = "arm64-v8a";
            description = "The ABI directory. `null`: the target traits' `androidAbi`.";
          };
          zip = mkOption {
            type = types.bool;
            default = true;
            description = "Whether to write `<dir>.zip` too.";
          };
          binutils = binutilsOption;
          zipPackage = toolOption "zip";
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          target ? { },
          ...
        }:
        let
          t = traitsOf target pkgs;
          inherit (binutilsFor cfg pkgs target) package prefix;
          abi =
            if cfg.abi != null then
              cfg.abi
            else if t.androidAbi != null then
              t.androidAbi
            else
              throw "breakbulk.stageHelpers.nativeDebugSymbols: `${t.triple}` has no `androidAbi` trait; give the helper `abi`";
          libs = lib.attrNames (
            lib.filterAttrs (
              _: k:
              lib.elem k [
                "cdylib"
                "dylib"
              ]
            ) (product.rootFiles or { })
          );
          debug = hasDebugFiles product;
        in
        pkgs.runCommand (stageName product "nativeDebugSymbols")
          (
            {
              nativeBuildInputs = [ package ] ++ lib.optional cfg.zip (toolOf cfg.zipPackage pkgs "zip");
            }
            // lib.optionalAttrs debug {
              outputs = [
                "out"
                "debug"
              ];
            }
          )
          ''
            set -euo pipefail
            ${copyIn input}
            ${placeDebugFn product target pkgs}
            copyIn "$out"
            ${lib.optionalString debug ''
              mkdir -p "$debug"
              placeDebug "$debug"
              sym=${escapeShellArg cfg.dir}/${escapeShellArg abi}
              for name in ${escapeShellArgs libs}; do
                f=$(find "$out" -type f -name "$name" -print -quit)
                if [ -z "$f" ]; then
                  echo "nativeDebugSymbols: $name is not in the product" >&2
                  exit 1
                fi
                id=$(${prefix}readelf -n "$f" | sed -n 's/.*Build ID: \([0-9a-f]*\).*/\1/p' | head -n1)
                dbg=lib/debug/.build-id/''${id:0:2}/''${id:2}.debug
                if [ "''${#id}" -lt 3 ] || [ ! -f "$debug/$dbg" ]; then
                  echo "nativeDebugSymbols: $name has no build-ID debug file, left out"
                  continue
                fi
                mkdir -p "$debug/$sym"
                # Relative: from <dir>/<abi>/ back to the output's top.
                ln -s "../../$dbg" "$debug/$sym/$name.dbg"
                echo "nativeDebugSymbols: $sym/$name.dbg (build ID $id)"
              done
              ${lib.optionalString cfg.zip ''
                if [ -d "$debug/${cfg.dir}" ]; then
                  # deterministicZip's normalisation: 0644, the DOS epoch,
                  # byte order of the paths, no extra fields or directory
                  # entries; zip stores the symlinks' targets.
                  tree=$TMPDIR/symbols
                  cp -RL "$debug/${cfg.dir}" "$tree"
                  find "$tree" -type d -exec chmod 0755 {} +
                  find "$tree" -type f -exec chmod 0644 {} +
                  find "$tree" -exec touch -h -d @${zipEpoch} {} +
                  (cd "$tree" && find . -type f | sed 's|^\./||' | LC_ALL=C sort \
                    | TZ=UTC zip -X -D -q -@ "$debug"/${escapeShellArg "${cfg.dir}.zip"})
                fi
              ''}
            ''}
          ''
      );

  # Not Nix's reference scan, which sees only the hashes of the build's
  # inputs: this also finds paths outside the closure and paths whose
  # hash `remove-references-to` replaced with `eee…`.
  noStorePaths =
    mkHelper
      {
        name = "noStorePaths";
        kind = "check";
        description = ''
          Fails when a file in the checked output names a Nix store
          path anywhere in its bytes (any `<storeDir>/<32
          characters>-<name>` string), naming every file and path. A
          program for other systems must not look for a file in a store
          that is not there: a statically linked OpenSSL's `OPENSSLDIR`,
          a run path, an embedded tool path. `linuxPortable`'s
          `portableNoStorePaths` check.
        '';
        options = {
          allow = mkOption {
            type = types.listOf storePathType;
            default = [ ];
            example = [ "*-openssl-*-etc" ];
            description = ''
              The store paths a file may name: shell glob patterns
              matched against each whole path found
              (`/nix/store/<hash>-<name>…`, cut at the first character
              that cannot be in a store path name), or derivations and
              store paths, each matching itself and what lies below it.
            '';
          };
          why = mkOption {
            type = types.str;
            default = "";
            description = "Why store paths are not allowed, for the failure message.";
          };
        };
      }
      (
        cfg:
        {
          input,
          product,
          pkgs,
          ...
        }:
        let
          patterns = lib.concatMap (
            a:
            let
              s = util.devirtualizeAndDiscard (toString a);
            in
            # A store path matches itself and anything below it.
            if lib.hasPrefix "${builtins.storeDir}/" s && !(lib.hasInfix "*" s) then
              [
                s
                "${s}/*"
              ]
            else
              [ s ]
          ) cfg.allow;
        in
        pkgs.runCommand (stageName product "noStorePaths")
          {
            removal = removeCheckLine "noStorePaths" product "may name them";
          }
          ''
            set -euo pipefail
            allowed=(${escapeShellArgs patterns})
            why=${escapeShellArg (lib.optionalString (cfg.why != "") ": ${cfg.why}")}
            bad=0
            mkdir -p $out
            : > $out/allowed
            while IFS= read -r -d "" f; do
              rel=''${f#${input}/}
              while IFS= read -r p; do
                ok=0
                for a in "''${allowed[@]}"; do
                  # Unquoted: a glob pattern.
                  if [[ $p == $a ]]; then ok=1; break; fi
                done
                if [ "$ok" = 1 ]; then
                  echo "$rel: $p" >> $out/allowed
                else
                  echo "noStorePaths: ${product.name}: $rel names the Nix store path $p$why" >&2
                  bad=1
                fi
              done < <({ LC_ALL=C grep -aoE '${lib.escapeRegex builtins.storeDir}/[0-9a-z]{32}-[A-Za-z0-9+._?=/-]*' "$f" || true; } | LC_ALL=C sort -u)
            done < <(find -L ${input} -type f -print0 | LC_ALL=C sort -z)
            if [ "$bad" = 1 ]; then
              echo "A portable product must not name the Nix store; allow a path with \`stageHelpers.noStorePaths { allow = [ \"<glob>\" ]; }\`." >&2
              echo "$removal" >&2
              exit 1
            fi
          ''
      );
in
{
  # Whether a value is a helper made by mkHelper (the attribute set also
  # holds plain values, such as glibcLibraries).
  isHelper = v: isAttrs v && v ? __functor && v ? kind && v ? options;

  # The shell functions with which a stage script reads the build-script
  # runs below its product, from the stage arguments
  # (docs/src/reference/stage-functions.md, "Build-script runs").
  buildScriptLookups = { product, pkgs, ... }: buildScriptLookupsFn "buildScriptLookups" product pkgs;

  inherit
    mkHelper
    noStorePaths
    packDwo
    splitDebug
    strip
    patchelfRpath
    adhocSign
    wasmBindgen
    wasmOpt
    wasmComponentize
    wasmMetadata
    deterministicZip
    install
    buildScriptFiles
    buildScriptPath
    buildScriptFilesIncluded
    removeSourceReferences
    noSourceReferences
    neededLibraries
    bundleLibraries
    nativeDebugSymbols
    glibcLibraries
    gccRuntimeLibraries
    ;
}
