# The libclang bindgen loads in a target's build-script runs
# (`targets.<t>.bindgen.libclang`, `LIBCLANG_PATH`): one function for
# every preset that sets it.
#
#   chooseLibclang { pkgs; llvm; lock ? null; limits ? bindgenLimits; }
#     -> a package whose `lib` directory holds libclang
#
# `llvm` is the LLVM the preset compiles C with (rustc's), so bindgen
# parses headers as the target's clang does. Its libclang is the choice
# unless a `bindgen` in `lock` (the workspace's Cargo.lock entries) cannot
# read that release's AST: then it is nixpkgs' newest libclang that every
# locked bindgen reads (`llvmPackages_<n>` of `pkgs`, `n` at most the
# lowest limit). Without a lock (a spec evaluated for no workspace) it is
# `llvm`'s.
#
# `limits` (`bindgenLimits` below): `{ below; maxMajor; }` rows, each a
# bindgen release and the newest libclang major the releases before it
# read correctly.
{ lib }:
let
  # bindgen before 0.72.1 takes `clang_getTypeDeclaration` of a record
  # type to be its definition. From clang 22 (llvm-project #147835) it is
  # the declaration that named the type, so a struct declared before its
  # definition (`typedef struct S S; struct S { … };`, as in ffmpeg's
  # headers) comes out opaque (`_address: u8`),
  # and only the bindings' layout assertions catch it. 0.72.1 takes the
  # declaration's definition (bindgen `clang.rs`, `Type::declaration`).
  # No 0.69, 0.70 or 0.71 release has that change.
  bindgenLimits = [
    {
      below = "0.72.1";
      maxMajor = 21;
    }
  ];

  # The lowest libclang major limit of the bindgen versions in `lock`, or
  # null.
  limitFor =
    limits: lock:
    let
      versions = map (e: e.version) (lib.filter (e: e.name == "bindgen") lock);
      applying = lib.filter (r: lib.any (v: lib.versionOlder v r.below) versions) limits;
      majors = map (r: r.maxMajor) applying;
    in
    if applying == [ ] then null else lib.foldl' lib.min (lib.head majors) majors;

  chooseLibclang =
    {
      pkgs,
      llvm,
      lock ? null,
      limits ? bindgenLimits,
    }:
    let
      preferred = lib.getLib llvm.libclang;
      major = lib.toInt (lib.versions.major llvm.libclang.version);
      limit = if lock == null then null else limitFor limits lock;
      # Down from the limit: nixpkgs keeps a handful of LLVM releases.
      older = lib.filter (n: pkgs ? "llvmPackages_${toString n}") (lib.genList (i: limit - i) 10);
    in
    if limit == null || major <= limit then
      preferred
    else if older != [ ] then
      lib.getLib pkgs."llvmPackages_${toString (lib.head older)}".libclang
    else
      throw "breakbulk: the workspace's Cargo.lock has a bindgen that reads libclang ${toString limit} or older only (`presetHelpers.bindgenLimits`), and nixpkgs has no llvmPackages_${toString limit} or older; update bindgen, or set `targets.<triple>.bindgen.libclang`";
in
{
  inherit bindgenLimits chooseLibclang;
}
