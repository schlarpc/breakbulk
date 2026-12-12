# Targets and toolchains

A target is not a special case in breakbulk. Each one is a toolchain
spec, usually from a [preset](../reference/presets.md), chosen by the
target triple. For example, `x86_64-unknown-linux-musl` with
`presets.linuxStatic` gives nixpkgs' musl cross toolchain, its C
compiler as the linker, and qemu (or a native builder) to run the tests.

To set a target up, see [Build for another target](../how-to/targets.md).
This page explains what each kind of target gets, and why.

## What works

| Target | Toolchain | Linker | Tests run on |
| --- | --- | --- | --- |
| `x86_64-unknown-linux-gnu` | yours | rustc's choice: lld or GNU ld | the build machine |
| `aarch64-unknown-linux-gnu` | yours + nixpkgs cross | rustc's choice: lld or GNU ld | an aarch64 builder, else qemu-user |
| `riscv64gc-unknown-linux-gnu` | yours + nixpkgs cross | rustc's choice: lld or GNU ld | qemu-user |
| `{x86_64,aarch64}-unknown-linux-musl` | yours + nixpkgs musl cross | GNU ld | a native builder, else qemu-user |
| your own triple, static glibc | yours + static archives | rustc's choice: lld or GNU ld | the build machine |
| your own triple, old glibc (`linuxPortable`) | yours + `zig cc` | zig | the build machine's `ld.so` |
| `{x86_64,aarch64}-pc-windows-msvc` | yours + xwin SDK (unfree) | lld-link | wine (x86_64); none (aarch64) |
| `x86_64-pc-windows-gnu`, `-gnullvm` | yours + nixpkgs mingw-w64 cross | lld, through the MinGW C driver | wine |
| `aarch64-pc-windows-gnullvm` | yours + nixpkgs LLVM mingw-w64 cross | lld, through the MinGW C driver | none |
| `{aarch64,x86_64}-apple-darwin`, on Linux | yours + Apple's macOS SDK (unfree, yours to pass) + nixpkgs' clang | `rust-lld` (or nixpkgs' `ld64.lld`) | none, or a Mac builder (`nativeBuilder`) |
| `{aarch64,armv7,x86_64,i686}-linux-android*` | yours + the Android NDK (unfree, yours to pass) | the NDK's clang and lld | a device or emulator through adb, outside the sandbox only |
| `wasm32-unknown-unknown` | yours, with the target | wasm-ld | Node (wasm-bindgen's runner), headless Chromium or Firefox, or wasmtime |
| `wasm32-wasip2` | yours, with the target | rustc's wasm-component-ld | wasmtime |
| `{x86_64,aarch64}-unknown-uefi` | yours, with the target | lld-link | none |
| `x86_64-unknown-none` (build-std) | a nightly with `rust-src` | the toolchain's `rust-lld`, or nixpkgs' `ld.lld` | none: no `test` crate, so test binaries do not compile |

For a preset's target, "none" means nothing on the build machine runs the
target's programs: the preset sets `targets.<triple>.runner = false`.
The test binaries and doctests still build, but their runs fail with a
message naming `targets.<triple>.runner` and `testSystem`, and they are
not in `repo.checks`, so `nix flake check` checks what can be checked.
Setting a runner, or `testSystem` with `runner = null`, puts its runs back:
[`targets.<triple>.canRunTests`](../reference/options/targets.md#targetsnamecanruntests)
defaults to whether the runner is `false`, and can be set either way.
A runner may also say which variable the test process reads shared
libraries from, when it is not the target's (wine reads `WINEPATH`):
see [`targets.<triple>.runner`](../reference/options/targets.md#targetsnamerunner).

"Yours" means the toolchain you give the workspace (see below). macOS
targets build on Linux machines; building them on a Mac does not work
yet ([#13](https://github.com/schlarpc/breakbulk/issues/13)).

wasm tests run in Node by default. With `browser = "chromium"` or
`"firefox"`, every test runs in that headless browser, inside the Nix
sandbox:

| Sandbox gap | What the target runner does |
| --- | --- |
| No `/etc/fonts`: Chromium aborts in its font code once a page loads ("Unable to receive message from renderer") | Points `FONTCONFIG_FILE` at a fontconfig file with DejaVu fonts (the runner's `fonts` argument) |
| Chromium's own sandbox (user namespaces), a small `/dev/shm` | Nothing: wasm-bindgen-test-runner always starts Chromium with `--no-sandbox` and `--disable-dev-shm-usage`. The Nix sandbox still contains the browser. |
| No writable home | `HOME` and the browser profile live under `$TMPDIR` |

Details: [Target traits and presets](internals/toolchains.md).

## Bring your own toolchain

Any rustc and cargo pair works: nixpkgs' `rustPlatform`, rust-overlay or
fenix, including a toolchain made from your `rust-toolchain.toml`. Set it
as the workspace's
[`toolchain`](../reference/options/workspaces.md#workspacesnametoolchain).
breakbulk runs your own cargo, so resolver and lockfile behavior match
your local builds. A target can add its standard library to that
toolchain, or have one of its own
([A toolchain per target](../how-to/targets.md#a-toolchain-per-target)):
with an added standard library, build scripts and proc macros still
build with the workspace's rustc, and are shared with the other targets'
plans; with another rustc, Cargo builds them with it, as it builds
everything in one invocation with one rustc.

Nightly and build-std work when you bring a nightly. breakbulk's defaults
never need one.

Supported Cargo releases are a rolling window: about the last six months
of stable, plus the current nightly.

- Newer features (`--remap-path-scope`, `trim-paths`) have fallbacks.
  Whether a toolchain has them is decided once, as its
  [`capabilities`](../reference/options/workspaces.md#workspacesnametoolchainfactscapabilities),
  from its version or by asking it. A patched or forked toolchain can
  override them.
- Older toolchains, MSRV builds and forked toolchains may work, but are
  not tested.

## Linker selection

A preset picks the linker from the target's traits and your rustc. One
function makes the choice for every preset
(`presetHelpers.linkerKind`, used by `presetHelpers.chooseLinker`). The default is
the linker rustc itself would use for the triple and Rust release, so a
product links as with `cargo build`. Only the program differs: nixpkgs'
build of it, through nixpkgs' wrapped C compiler, never rustc's own
`rust-lld` (below).

| Target | Linker kind | Linker |
| --- | --- | --- |
| Linux, where rustc links with its bundled lld | `lld` | nixpkgs' lld for rustc's LLVM release, through the wrapped C compiler (`-fuse-ld=lld`) |
| other Linux targets | `cc` | the wrapped C compiler's own default: GNU ld |
| Linux, with cross-language LTO | `clang-lld` | clang with lld; C code compiled to bitcode by the same clang (`linkerKind = "lld"` works too) |
| Windows MSVC, UEFI | `lld-link` | `lld-link`, wrapped so that PDBs are reproducible |
| Windows MinGW (`-gnu`, `-gnullvm`) | `mingw-lld` | the MinGW C driver with lld |
| wasm | `wasm-ld`, `wasm-component-ld` | `wasm-ld`; on `wasm32-wasip2`, rustc's `wasm-component-ld` over it |
| macOS, on Linux, toolchain with `rust-lld` | `rust-lld` | the toolchain's own `rust-lld` as `ld64.lld` |
| macOS, on Linux, other toolchains | `ld64.lld` | nixpkgs' `ld64.lld` for rustc's LLVM release |
| `linuxPortable` | `zig` | zig's own linker (`zig cc`) |
| anything else | | none: the preset fails at evaluation and names `targets.<triple>.linker` |

rustc links with its bundled lld only where its build turns that on. The
rust-lang builds (rustup, rust-overlay, fenix) for an x86\_64 Linux build
machine do it for `x86_64-unknown-linux-gnu` from Rust 1.90 (on nightly
from 1.80), and for every `-linux-gnu` target from Rust 1.92. musl
targets, rust-lang's builds for other build machines, and nixpkgs' rustc
(built without lld) use the C compiler's default linker.

[`targets.<triple>.linkerKind`](../reference/options/targets.md#targetsnamelinkerkind)
switches to another kind, `mold` for example, for the target's units
only. Build scripts and proc macros, the host units, have one linker per
workspace, the same in every plan:
[`workspaces.<ws>.host.linkerKind`](../reference/options/workspaces.md#workspacesnamehostlinkerkind)
picks its kind. A
kind that cannot work with the target or the preset's settings is an
evaluation error: mold with `crossLanguageLto` (it does not read LLVM
bitcode), or mold with `linuxStatic`'s `relocationModel = "static"`
(mold 3.0.0 links non-PIE static glibc Rust programs that crash at
startup).
[`targets.<triple>.linker`](../reference/options/targets.md#targetsnamelinker)
and
[`workspaces.<ws>.host.linker`](../reference/options/workspaces.md#workspacesnamehostlinker)
override both with a program of your own.

The linker shows in the product. It records itself in the ELF
`.comment` section (`Linker: LLD 23.1.3`, `mold 3.0.0`; GNU ld records
nothing). Linkers lay out sections differently, so sizes differ too:
a large program linked with mold had a 3.9 MB larger symbol table than
with lld, and loaded sections about 1 MB smaller. To reproduce a build
made elsewhere byte for byte, use the same linker kind and the same
LLVM release.

On Linux the link goes through nixpkgs' wrapper, so its rpath handling,
`NIX_LDFLAGS` and hardening flags apply. That works because each unit's
environment carries what nixpkgs' setup hooks set (see [Per-package
overrides](configuration.md#per-package-overrides)).

Every LLVM tool comes from the LLVM release that matches rustc's. Only
nixpkgs' rustc says which LLVM it uses, so breakbulk keeps a table of
Rust release to LLVM release, and asks `rustc -vV` for a rustc newer than
the table.

### Never rustc's own `rust-lld`

Where rustc links with its bundled lld, it runs the C compiler with
`-fuse-ld=lld` and `-B…/gcc-ld`, which picks its own `rust-lld`. That
bypasses the Nix linker wrapper. rustc's opt-out is a rustflag, and
rustflags never reach build scripts. So every C-driver linker breakbulk
uses (GNU ld, lld, mold, clang with lld, MinGW, zig) drops those two
arguments, and the `lld` kind adds `-fuse-ld=lld` back with nixpkgs'
lld behind the wrapper.

The exception is bare metal (`x86_64-unknown-none`): rustc's target
spec links with lld directly, and nixpkgs has no C toolchain or linker
wrapper for it, so `presets.bareMetal` links as the spec does, with the
toolchain's own `rust-lld`, or with nixpkgs' `ld.lld` of rustc's LLVM
major for a toolchain that ships none (nixpkgs' rustc). The few
bare-metal targets whose spec links through a C compiler (AVR, MSP430,
Xtensa, …) get no preset. UEFI targets get the `uefi` preset without
any setting. rustc's own linker there is `rust-lld` as `lld-link`, which
puts the name of rustc's random temporary directory in the PDB, so the
`.efi` would differ on every build; the preset uses the same wrapped
`lld-link` as Windows MSVC.
macOS on Linux is another exception: there is no C driver to bypass,
rustc runs the linker directly, and `rust-lld` is the one linker whose
LLVM is always rustc's.

## Windows msvc

The `windows` preset packages the usual MSVC cross setup:

- the CRT and Windows SDK from `xwin`, as a pinned fixed-output derivation
  (unfree: Microsoft's license);
- `lld-link` for linking;
- `clang-cl` and `llvm-lib` for C code, with the SDK's include paths for
  cc (`-imsvc`) and for bindgen (`-isystem`);
- the libclang of the same LLVM for bindgen, or an older one when
  `Cargo.lock` has a bindgen release that cannot read it (bindgen before
  0.72.1 with libclang 22 or later);
- `RC` and `LIB` for resource compilers;
- optional static CRT (`crtStatic`);
- wine as the test runner.

`extraSdks` adds further SDKs, such as the Windows Driver Kit.

## macOS

On a Linux machine, the `darwin` preset builds macOS programs without a
Mac. nixpkgs has no Linux-to-macOS cross toolchain (its `cctools` does
not build for a Linux host), so the pieces come from elsewhere:

- **The SDK.** Apple's macOS SDK, which you pass as `sdk`. It is required
  on Linux, and breakbulk never fetches it there by default: Apple's
  agreement allows it only on Apple-branded computers.
  `breakbulk.lib.appleSdk` is nixpkgs' own download of it, marked unfree.
  rustc reads it from `SDKROOT` and gives it to the linker
  (`-syslibroot`), so a program can link Apple's frameworks
  (`CoreFoundation`, …).
- **The linker.** rustc links directly with an `ld64.lld`: the
  toolchain's own `rust-lld`, or nixpkgs' lld for a toolchain without one.
  The linker signs every arm64 binary ad hoc.
- **C code.** Unwrapped clang from rustc's LLVM release, with
  `--target=<triple> -isysroot <SDK>`. cc-rs adds the deployment
  target.
- **Deployment target.** `MACOSX_DEPLOYMENT_TARGET`, the oldest macOS a
  program runs on, for rustc and every C build system (cc-rs, CMake,
  autotools) alike. By default it is rustc's own value (macOS 11.0 on
  arm64, 10.12 on x86\_64), which every target unit's environment reads
  from `rustc --print deployment-target` when it builds, so it follows
  rustc releases. `deploymentTarget` sets another value.
- **Debug information.** In a macOS program, the debug information stays
  in the object files, and the binary keeps only a map of them, unless
  dsymutil gathers it into a `.dSYM` bundle. Cargo's default on Apple
  targets is `split-debuginfo = "unpacked"`, which skips dsymutil. The
  preset passes `-C split-debuginfo=packed` instead, so rustc runs LLVM's
  `dsymutil` at the link, and the unit keeps the `.dSYM`. It also
  replaces a profile's own `split-debuginfo = "unpacked"`: that leaves
  the debug information in the unit's object files, which the sandboxed
  build throws away, so nothing could ship it. `debugInfo` is
  `"split"` by default, as on Linux: the `splitDebug` stage moves the
  `.dSYM` to the `debug` output and removes the map, which names build
  paths.
- **Signing.** The `adhocSign` stage signs every executable and dylib
  again, with `rcodesign`, after `install`, so it comes last. It sets each
  file's identifier to its file name: `llvm-strip` and the linker sign
  with the name of the file they write, which in a stage can be a
  temporary one.
- **Tests.** Nothing on Linux runs macOS programs. Test binaries build;
  their runs need a Mac builder (`nativeBuilder`, which sets
  `testSystem`).

breakbulk's own checks inspect the products on Linux; none runs them on a Mac
yet ([#13](https://github.com/schlarpc/breakbulk/issues/13)).

## Android

Android has the Linux kernel but not a Linux userland: its C library is
bionic, its programs name its own loader (`/system/bin/linker64`), and
an app loads native code as shared libraries for one API level, its
`minSdkVersion`. So the target traits keep it apart (`isLinux` is false,
`kernel` is `linux`), and nixpkgs' Linux toolchains are not used:

- **The NDK.** The Android NDK, which you pass as `ndk`. It is licensed
  under the Android SDK License Agreement, so breakbulk never fetches it
  by default. `breakbulk.lib.androidNdk` downloads the release nixpkgs'
  `androidenv` pins, marked unfree, without the rest of the SDK.
- **C code and the linker.** The NDK's own clang, with
  `--target=<triple><apiLevel>`: the API level picks the sysroot's
  libraries and the `__ANDROID_API__` the headers see. The NDK's lld
  links, through that clang, always with a build ID, as the NDK's own
  build systems do. The compiler is named as the NDK's drivers
  (`aarch64-linux-android26-clang`), which tells cc-rs that it passes
  `--target` itself, so cc-rs adds none that would drop the API level.
  It also reads `NIX_CFLAGS_COMPILE`, as nixpkgs' wrapped compilers do,
  so the `-ffile-prefix-map` flags each unit adds there apply and C code
  names no store path. nixpkgs' wrapped NDK compiler is not used: its
  linker wrapper adds store paths as run paths.
- **C++.** cc-rs links its default C++ runtime for Android, the NDK's
  `libc++_shared.so`, which suits an app with several native libraries
  (the NDK's guidance). The device does not have it: an app ships it.
  So the `bundleLibraries` stage, after `install`, copies it next to the
  libraries that need it, and the test runner copies it to the device
  with the test binary. The NDK's clang names the file
  (`-print-file-name`), so breakbulk keeps no table of the NDK's layout.
- **bindgen.** `LIBCLANG_PATH` is the NDK's own libclang, the clang
  release that compiles the C code, and `CLANG_PATH` its clang, which
  bindgen asks for the system include directories: another clang on
  `PATH` would answer with a Linux C library's. The clang arguments are
  the target with its API level and the NDK's sysroot.
- **Debug information.** `debugInfo` is `"split"` by default, as on
  Linux: each library's and program's debug information goes to the
  `debug` output, by build ID, which is what Play Console's native debug
  symbols and crash reporters match. The `nativeDebugSymbols` stage adds
  the names Play Console takes, `native-debug-symbols/<abi>/<lib>.so.dbg`
  (symlinks to the build-ID files, with the ABI from the `androidAbi`
  trait), and `native-debug-symbols.zip` of them. The zip is built as
  `deterministicZip` builds one (fixed times and modes, entries in byte
  order), so it is reproducible and can be a build output.
- **Tests.** Nothing in the sandbox runs Android programs: qemu-user has
  no bionic and no Android loader. The runner is adb
  (`breakbulk.lib.runners.adb`), which needs a device or an emulator, so
  `canRunTests` is false: the test binaries build, their runs are not
  checks, and the test apps run them on a device. This repository's own
  `nix run .#test-android-emulator` runs the Android fixture's tests on
  an emulator.

## wasm

**Browser** (`wasmWeb`):

- The `wasm-bindgen-cli` version comes from `Cargo.lock` and must match
  exactly; a missing version is a clear error.
- C code compiles with an unwrapped clang for wasm32. A wrapped gcc can
  silently build host objects instead.

**Components** (`wasmComponent`):

- On `wasm32-unknown-unknown`, core modules become components with
  `wasm-tools component new`. They have no WASI imports. C code uses
  clang and nixpkgs' `wasilibc`, and the link uses that same wasi-libc.
- On `wasm32-wasip2`, std programs link straight to components with
  rustc's `wasm-component-ld`. The link keeps the wasi-libc bundled with
  Rust. C code compiles against the headers of the wasi-sdk release that
  Rust release bundles, so std, the C code and the library share one
  wasi-libc version.
- `wasm-opt` works on core modules, so it runs before componentizing.
- After `wasmComponentize`, the
  [`wasmMetadata`](../reference/stage-helpers.md#wasmmetadata) stage adds
  metadata to the component, by default the name, description, authors,
  license, repository, homepage and version from the package's
  `Cargo.toml`, as cargo-component does. It works on core modules too,
  and takes values computed in a derivation, such as a source revision.

## Static and musl

- **musl** targets use nixpkgs' musl cross toolchain with `crt-static`.
  The link uses Rust's own crt, `libc.a` and libunwind (nixpkgs' musl has
  no `libunwind.a`); C code compiles against nixpkgs' musl headers.
- **Static glibc** builds are static-pie, as `cargo build` makes them
  with `+crt-static`. `relocationModel = "static"` makes them non-PIE;
  that works with the `lld` and `cc` linker kinds, not with mold.
- A static build of your own triple still names that triple as the
  target. So the static settings (rustflags, static `pkg-config`, static
  archive paths) reach only target units, and build scripts and proc
  macros stay dynamic. On the host, those settings would make build
  scripts link `libc.a` and crash.

## Portable Linux

`linuxPortable` builds programs that run on other Linux distributions,
like Python's manylinux wheels:

- It links against an old glibc (2.17 by default), with `zig cc`.
- Everything Nix provides is linked statically. At run time the program
  loads only glibc's libraries, GCC's runtime (`libgcc_s.so.1`,
  `libstdc++.so.6`) and the system libraries you name
  (`systemLibraries`, such as `libGL.so.1`).
- Native library inputs come from the preset's own nixpkgs package set,
  which builds them, and the libraries they need, as static libraries
  with that `zig cc`. `pkg-config` runs in static mode.
- Two checks run on every product: one reads each binary's `NEEDED`
  entries, as auditwheel does, and fails on any other library; the other
  fails on any Nix store path in the product's files, which would not
  exist on another system.
- There is no bundling or rpath option: the product needs nothing next to
  it.

Tests run with the build machine's newer `ld.so`. A heavier check, run
outside `nix flake check`, also runs the product and its tests in a
CentOS 7 (glibc 2.17) container.

Details: [linuxPortable](internals/toolchains.md#linuxportable-zig).
