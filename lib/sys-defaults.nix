# Curated per-package defaults for common `-sys` crates (and a few others
# with native dependencies), seeded from nixpkgs'
# pkgs/build-support/rust/default-crate-overrides.nix (nixpkgs p7yx739q,
# the flake's pinned nixos-unstable). Only what breakbulk can express is
# copied: `nativeBuildInputs` -> nativeInputs, `buildInputs` -> inputs,
# derivation env -> env. By crate name, as data rather than modules, so
# that the option's description lists what each entry sets: packages by
# their attribute path in the package set of the unit's platform (as
# `nativeInputs`'s and `inputs`'s `p`), and `versions."<req>"` for
# settings of the locked versions a Cargo version requirement matches.
# `modules` are the `sysDefaults.packages.<name>` modules made from them,
# which lib/modules/top.nix defines at `mkDefault` priority.
#
# Left out, because they are not per-package inputs or env in breakbulk:
#  - `extraLinkFlags = [ "-L${zlib.out}/lib" ]` (cairo-sys-rs, libz-sys,
#    curl-sys, glib-sys, soup3-sys, webkit2gtk-sys): a link flag for the
#    crate's own rustc call, which buildRustCrate links with. The search
#    path a final binary needs comes from the build script's
#    `rustc-link-search`, which breakbulk splices like Cargo does.
#  - `propagatedBuildInputs` (curl-sys): nothing propagates between
#    breakbulk packages; each declares its own inputs.
#  - `prePatch`/`postPatch` (evdev-sys touching libevdev/.git when cross
#    compiling; proc-macro-crate >= 2.0 replacing `env::var("CARGO")`):
#    sources are never patched. proc-macro-crate does not need it here,
#    because units keep Cargo's `CARGO`.
#  - evdev-sys's cross-only native inputs (python3, autoconf, automake,
#    libtool; `buildPlatform != hostPlatform`): cross presets supply them.
#  - nettle-sys's `clang` build input and `LIBCLANG_PATH` become
#    `rustPlatform.bindgenHook`, which sets both.
#  - `crateBin` (rink): target discovery is Cargo's own.
#  - prost-build's `protobuf`: prost-build is a library that other crates'
#    build scripts call, so `protoc` is needed by those packages' build
#    scripts, not prost-build's units. Declare
#    `packages.<the crate whose build.rs calls prost-build>.nativeInputs`.
#    The entries for opentelemetry-proto, prost-wkt-types and
#    tonic-reflection are kept as nixpkgs has them (their own build
#    scripts compile protos).
#  - Switches that make a crate use a system library instead of the one it
#    bundles. They change what gets built behind the
#    project's back (for example rusqlite's `bundled` feature would be
#    ignored), so the library inputs are kept and the choice is left to
#    the crate's own features and the project. Removed from nixpkgs'
#    entries: `AWS_LC_SYS_USE_SYSTEM` (aws-lc-sys >= 0.42),
#    `LIBGIT2_SYS_USE_PKG_CONFIG` (libgit2-sys),
#    `LIBSQLITE3_SYS_USE_PKG_CONFIG` (libsqlite3-sys) and
#    `ZSTD_SYS_USE_PKG_CONFIG` (zstd-sys). Set them per package to opt
#    in, e.g. `packages.libsqlite3-sys.env.LIBSQLITE3_SYS_USE_PKG_CONFIG
#    = "1";`. `AWS_LC_SYS_CMAKE_BUILDER` (aws-lc-sys < 0.42) is kept: it
#    picks how the bundled library is built, not which library.
#  - aws-lc-sys >= 0.42's `aws-lc` input (with pkg-config). The build
#    script links a system AWS-LC that pkg-config or `OPENSSL_*` finds
#    unless `AWS_LC_SYS_USE_SYSTEM=0`, and no crate feature keeps the
#    bundled one, so the input alone is the switch. The system library is
#    a shared `libcrypto.so`, OpenSSL's soname too; the bundled one is
#    static with prefixed symbols. To opt in:
#    `packages.aws-lc-sys = { nativeInputs = p: [ p.pkg-config ];
#    inputs = p: [ p.aws-lc ]; env.AWS_LC_SYS_USE_SYSTEM = "1"; };`.
#
# Kept although the library input is a switch too (the build script
# probes for it and builds its bundled copy only when that fails):
# libz-sys, curl-sys and libgit2-sys prefer the system library by design,
# and their own features pick the bundled one (`static`, `static-curl`,
# `vendored`); servo-fontconfig-sys and evdev-sys have no bundled build
# that works without more tools (configure, autotools).
{ lib }:
let
  versionReq = import ./modules/version-req.nix { inherit lib; };
  entries = {
    alsa-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "alsa-lib" ];
    };
    # nixpkgs: force the cmake backend.
    aws-lc-sys.versions."<0.42.0" = {
      nativeInputs = [ "cmake" ];
      env.AWS_LC_SYS_CMAKE_BUILDER = "1";
    };
    cairo-rs.inputs = [ "cairo" ];
    cairo-sys-rs = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "cairo" ];
    };
    capnp-rpc.nativeInputs = [ "capnproto" ];
    cargo.inputs = [
      "openssl"
      "zlib"
      "curl"
    ];
    libz-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "zlib" ];
    };
    curl-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [
        "zlib"
        "curl"
      ];
    };
    dbus = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "dbus" ];
    };
    evdev-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "libevdev" ];
    };
    expat-sys.nativeInputs = [ "cmake" ];
    foundationdb-sys.inputs = [ "foundationdb" ];
    foundationdb.inputs = [ "foundationdb" ];
    # From 0.21 the build script requires freetype2 through pkg-config
    # unless the `bundled` feature is on. Before, it builds its bundled
    # copy (with cmake before 0.14) unless pkg-config finds freetype2, so
    # an input there would be the switch to the system library.
    freetype-sys.versions = {
      ">=0.21.0" = {
        nativeInputs = [ "pkg-config" ];
        inputs = [ "freetype" ];
      };
      "<0.21.0".nativeInputs = [ "cmake" ];
    };
    fuser = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "fuse3" ];
    };
    glib-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "glib" ];
    };
    gobject-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "dbus-glib" ];
    };
    gio-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "dbus-glib" ];
    };
    gdk-pixbuf.inputs = [
      "dbus-glib"
      "gdk-pixbuf"
    ];
    gdk-pixbuf-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "gdk-pixbuf" ];
    };
    gdk-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "gtk3" ];
    };
    gdkx11-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "gtk3" ];
    };
    gtk-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "gtk3" ];
    };
    gtk4-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "gtk4" ];
    };
    gdk4-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "gtk4" ];
    };
    gsk4-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "gtk4" ];
    };
    libgit2-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [
        "openssl"
        "zlib"
        "libgit2"
      ];
    };
    libseat-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "seatd" ];
    };
    libsqlite3-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "sqlite" ];
    };
    libssh2-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [
        "openssl"
        "zlib"
        "libssh2"
      ];
    };
    libdbus-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "dbus" ];
    };
    libudev-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "udev" ];
    };
    graphene-sys = {
      nativeInputs = [
        "pkg-config"
        "gobject-introspection"
      ];
      inputs = [ "graphene" ];
    };
    javascriptcore-rs-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "webkitgtk_4_1" ];
    };
    nettle-sys = {
      # nixpkgs adds clang and LIBCLANG_PATH for bindgen. bindgen runs in
      # the build-script run, which is on the side of the package it builds
      # for, and rustPlatform.bindgenHook sets LIBCLANG_PATH plus the clang
      # arguments bindgen needs to find the C headers.
      nativeInputs = [
        "pkg-config"
        "rustPlatform.bindgenHook"
      ];
      inputs = [ "nettle" ];
    };
    openssl.inputs = [ "openssl" ];
    openssl-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "openssl" ];
    };
    opentelemetry-proto.nativeInputs = [ "protobuf" ];
    pam-sys.inputs = [ "linux-pam" ];
    pango-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "pango" ];
    };
    pq-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "libpq" ];
    };
    prost-wkt-types.nativeInputs = [ "protobuf" ];
    rdkafka-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "rdkafka" ];
    };
    rink.inputs = [ "gmp" ];
    sequoia-openpgp.inputs = [ "gmp" ];
    sequoia-openpgp-ffi.inputs = [ "gmp" ];
    sequoia-ipc.inputs = [ "gmp" ];
    sequoia-guide.inputs = [ "gmp" ];
    pangocairo-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "pango" ];
    };
    sequoia-store = {
      nativeInputs = [ "capnproto" ];
      inputs = [
        "sqlite"
        "gmp"
      ];
    };
    sequoia-sq.inputs = [
      "sqlite"
      "gmp"
    ];
    sequoia-tool = {
      nativeInputs = [ "capnproto" ];
      inputs = [
        "sqlite"
        "gmp"
      ];
    };
    servo-fontconfig-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [
        "freetype"
        "fontconfig"
      ];
    };
    soup3-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "libsoup_3" ];
    };
    thrussh-libsodium = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "libsodium" ];
    };
    tonic-reflection.nativeInputs = [ "protobuf" ];
    webkit2gtk-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "webkitgtk_4_1" ];
    };
    xcb.inputs = [ "python3" ];
    zstd-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "zstd" ];
    };
    atk-sys = {
      nativeInputs = [ "pkg-config" ];
      inputs = [ "atk" ];
    };
  };

  # A package of the set by its attribute path, `rustPlatform.bindgenHook`.
  fromSet = p: map (a: lib.getAttrFromPath (lib.splitString "." a) p);
  settings =
    name: e:
    let
      unknown = lib.subtractLists [ "nativeInputs" "inputs" "env" ] (lib.attrNames e);
    in
    if unknown != [ ] then
      throw "sys-defaults.nix: ${name} has ${toString unknown}"
    else
      lib.optionalAttrs (e ? nativeInputs) { nativeInputs = p: fromSet p e.nativeInputs; }
      // lib.optionalAttrs (e ? inputs) { inputs = p: fromSet p e.inputs; }
      // lib.optionalAttrs (e ? env) { inherit (e) env; };
  toModule =
    name: e:
    let
      base = settings name (removeAttrs e [ "versions" ]);
    in
    if e ? versions then
      { package, ... }:
      {
        imports = [
          base
        ]
        ++ lib.concatLists (
          lib.mapAttrsToList (
            req: v:
            if !versionReq.isReq req then
              throw "sys-defaults.nix: ${name}: `${req}` is not a Cargo version requirement"
            else
              lib.optional (versionReq.matches req package.version) (settings name v)
          ) e.versions
        );
      }
    else
      base;

  code = s: "`${s}`";
  describeSettings =
    e:
    lib.concatStringsSep ", " (
      lib.optional (e ? nativeInputs) "native inputs ${lib.concatMapStringsSep ", " code e.nativeInputs}"
      ++ lib.optional (e ? inputs) "inputs ${lib.concatMapStringsSep ", " code e.inputs}"
      ++ lib.mapAttrsToList (n: v: code "env.${n} = \"${v}\"") (e.env or { })
    );
  describe =
    name: e:
    let
      base = removeAttrs e [ "versions" ];
    in
    "- `${name}`: "
    + lib.concatStringsSep "; " (
      lib.optional (base != { }) (describeSettings base)
      ++ lib.mapAttrsToList (req: v: "for versions `${req}`, ${describeSettings v}") (e.versions or { })
    );
in
{
  inherit entries;
  # `sysDefaults.packages.<name>` modules, whose `package` argument is the
  # lockfile entry.
  modules = lib.mapAttrs toModule entries;
  # Markdown, a list item per entry, for the option's description.
  description = lib.concatStringsSep "\n" (lib.mapAttrsToList describe entries);
}
