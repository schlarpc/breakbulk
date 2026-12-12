<!-- Generated from lib/modules by `nix run .#update-docs-options`; edit the option descriptions there. -->

# Target options

`targets.<triple>`: a target's toolchain, for every workspace that builds it.

## `targets`

Toolchain specs per target triple, for every workspace that builds
the triple (` workspaces.<ws>.targets `)\. Each workspace’s spec is
these definitions together with its own
` workspaces.<ws>.targets.<triple> `, evaluated with that workspace’s
toolchain, so a preset uses each workspace’s rustc\. A triple whose
preset needs no arguments gets it without an entry here, and with
entries that set other fields: the native triple, when the ` pkgs `
given to mkRepository is Linux, gets ` presets.linux ` (glibc) or
` presets.linuxStatic ` (musl); another Linux ` -gnu ` triple
` presets.linux `, a ` -musl ` one ` presets.linuxStatic `, a Windows
` -gnu ` or ` -gnullvm ` one ` presets.windows `, ` wasm32-wasip2 `
` presets.wasmComponent `, a UEFI triple ` presets.uefi `, and a
bare-metal triple that rustc links with lld ` presets.bareMetal `\. A triple
whose preset needs arguments or a choice (` -msvc `, macOS,
Android, wasm32 without WASI) fails at evaluation, naming the preset, unless
the target sets a ` preset `, a ` linker `, or ` preset = null `\. Any
other triple, and one with ` preset = null `, uses an empty spec (the
toolchain as Cargo finds it)\.

*Type:*
attribute set of module

*Default:*

```nix
{ }
```

*Declared by:*
 - [lib/modules/targets\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/targets.nix)

## `targets.<name>.packageSet`

The nixpkgs package set for this platform: the target units’
env capture uses its stdenv, and ` packages.<name>.inputs `
functions are called with it for target units\. ` null `: ` pkgs `
itself for the native triple; for any other triple there is no
package set (msvc, wasm32-unknown-unknown), the env capture
comes from the build platform, and package inputs are an
error\.

*Type:*
null or raw value

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.ar`

The archiver build scripts use for this target (` AR_<triple> `)\.

*Type:*
null or string or absolute path or package

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.bindgen.extraClangArgs`

Extra libclang arguments for bindgen (` BINDGEN_EXTRA_CLANG_ARGS_<triple> `)\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.bindgen.libclang`

The libclang bindgen loads in this target’s build-script runs: a
package or directory whose ` lib ` directory holds it
(` LIBCLANG_PATH `)\. The presets that set it pick the libclang of
the LLVM they compile C with, unless the workspace’s
` Cargo.lock ` has a bindgen release that cannot read it
(` presetHelpers.chooseLibclang `)\. ` null `: none is set, and
clang-sys searches (an input such as
` rustPlatform.bindgenHook ` sets one)\.

*Type:*
null or package or string

*Default:*

```nix
null
```

*Example:*

```nix
lib.getLib pkgs.llvmPackages_21.libclang
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.canRunTests`

Whether this target’s test binaries can run here, through
` runner ` or on ` testSystem `’s builders\. When false, its test runs
and doctests are not in ` checks ` and its test apps are not in
` apps `; a test run built anyway fails, naming the options that
would give it a runner\.

*Type:*
boolean

*Default:*

```nix
config.runner != false
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.cc`

The C compiler build scripts use for this target (` CC_<triple> `)\.

*Type:*
null or string or absolute path or package

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.cflags`

Flags for this target’s C code (` CFLAGS_<triple> `)\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.checks`

Checks on this target’s products, where ` on ` names a stage
(` linked ` for the raw link output)\. They merge over the default
checks every product gets: ` noSourceReferences ` (unless the
variant’s ` sourcePaths ` is ` "keep" `) and ` buildScriptFiles `\.
` buildScriptFiles ` fails when a build script
placed files next to the binaries (Cargo’s ` target/<profile> `,
where ` cargo run ` finds them; libraries sdl2-sys ` bundled ` copies,
Tauri’s resources) and the product does not include them, which
the ` stageHelpers.buildScriptFiles ` stage does (\#23)\.
` null ` removes a check\. Checks appear
in ` repo.checks ` as ` <ws>/<triple>/<pkg>/<name> `\.

*Type:*
attribute set of (null or submodule)

*Default:*

```nix
{ }
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.checks.<name>.enable`

Whether the check exists\. A definition ` null ` sets it to false\.

*Type:*
boolean

*Default:*

```nix
true
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.checks.<name>.ca`

false: the check’s derivation stays input-addressed when the
repository’s ` ca ` is on, and its ` run ` may return something that
is not a derivation (which cannot be made content-addressed)\.

*Type:*
boolean

*Default:*

```nix
true
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.checks.<name>.on`

The stage whose output the check reads (` linked ` for the raw link output); null: the product\.

*Type:*
null or string

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.checks.<name>.run`

` { input, product, target, pkgs }: <derivation> `, which fails when the check does\.

*Type:*
raw value

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.cxx`

The C++ compiler build scripts use for this target (` CXX_<triple> `)\.

*Type:*
null or string or absolute path or package

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.cxxflags`

Flags for this target’s C++ code (` CXXFLAGS_<triple> `)\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.debugInfo`

What this target’s products do with debug info,
for every package of the target, because the units are shared\.
The stages each value puts first after ` linked ` are the traits’
` debugStages ` entry for it; a value the traits have no entry for
is an evaluation error\. A target of another format (wasm) gets
“split” or “strip” by giving the entry, as
` traits.debugStages.strip = [ { name = "strip"; run = …; } ] `\.
The built-in entries:

 - ` "split" `: the ` packDwo ` and ` splitDebug ` stages, first after
   ` linked `; ` splitDebug ` moves it to a ` debug ` output (` $debug/lib/debug/.build-id/… `); the
   target’s links get a GNU build ID, and shipped units remap
   source paths only in panic messages, ` file!() ` and diagnostics,
   so the debug info names the real sources\. ELF and Mach-O (no
   ` packDwo `): on Apple targets the debug info is the link’s
   ` .dSYM `, which goes to the ` debug ` output, and the binary’s
   debug map is removed\.
 - ` "keep" `: the ` packDwo ` stage on an ELF target, else none;
   every source path is remapped, so the debug info stays in the
   file without naming store paths\. msvc’s ` .pdb ` is a separate
   file already and goes to the ` debug ` output\.
 - ` "strip" `: the ` strip ` stage (` strip --strip-debug `), first
   after ` linked `; every source path is remapped, and no ` .dwo `
   file or packed ` .dwp ` ships\. ELF and Mach-O\. The stage still
   has a ` debug ` output whenever ` linked ` has one, which may be
   empty\.

` packDwo ` packs the ` .dwo ` files of ` split-debuginfo = "unpacked" ` into ` <file>.dwp ` in the ` debug ` output\.

` null `: the target’s traits’ ` debugInfo `: ` "split" ` on Linux
and Android ELF targets and Apple targets, ` "keep" ` elsewhere\.

*Type:*
null or one of “split”, “keep”, “strip”

*Default:*

```nix
null
```

*Example:*

```nix
"keep"
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.env`

Environment added to this target’s units only (layer 4 of the
unit environment contract; which units are on which
[side](\.\./\.\./explanation/configuration\.md\#host-and-target-sides)),
never through Cargo’s ` [env] `, so build-script compiles and proc
macros (host units) do not see it\.
A string (or path, package, number, boolean) replaces the
variable’s value from the layers below, the env capture’s included; a
list of them is appended to it, joined with the variable’s separator
(` envSeparators `; by default ` : ` for search paths and unknown names, a
space for flag lists such as ` NIX_CFLAGS_COMPILE `; see
[the table](\.\./unit-builder\.md\#list-variables))\. Lists from every
layer concatenate; ` lib.mkForce ` keeps only its own definition\.

The variables’ names are read before their values, so ` lib.mkIf `
goes around the whole set (` env = lib.mkIf cond { FOO = "x"; } `): on
one value (` env.FOO = lib.mkIf false "x" `) it does not remove the
variable, and reading it is an error\.

*Type:*
lazy attribute set of (string or absolute path or package or signed integer or boolean) (replaces) or list of them (appends)

*Default:*

```nix
{ }
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.envSeparators`

The separator a variable’s lists are joined with, by name, for
this target’s ` env `\. Without an entry, the built-in
table’s ([list variables](\.\./unit-builder\.md\#list-variables)),
else ` : `\.

*Type:*
lazy attribute set of string

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  CMAKE_PREFIX_PATH = ":";
}
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linker`

The linker for this target’s units (` target.<triple>.linker ` in
Cargo config)\. A store path\. The preset sets it from
` linkerKind `; a value here wins over both\.

*Type:*
null or string or absolute path or package

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKind`

Which kind of linker the preset builds for this target’s units
only: host units (build scripts, proc macros) take theirs from
[` workspaces.<ws>.host `](workspaces\.md\#workspacesnamehost), even
on the build machine’s own triple\. ` null `: the linker rustc itself picks
for the triple and Rust release, always through nixpkgs’ wrapped
C compiler: ` lld ` on Linux where rustc links with its bundled
lld, ` cc ` (the C compiler’s default, GNU ld) on other Linux
targets; ` lld-link `, ` wasm-ld `, ` wasm-component-ld ` or
` mingw-lld ` on Windows, UEFI and wasm; on macOS from a Linux
machine, ` rust-lld ` (the toolchain’s own) or ` ld64.lld ` (nixpkgs’,
for a toolchain without one); ` ndk ` (the NDK’s clang) on Android\.
A kind that cannot link for this
target, or with the preset’s other settings (` mold ` with
` crossLanguageLto `), is an evaluation error\. The preset reads it,
so it needs a ` preset `\. A name in ` linkerKinds `\.

*Type:*
null or string

*Default:*

```nix
null
```

*Example:*

```nix
"mold"
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKinds`

The linker kinds ` linkerKind ` may name: breakbulk’s own
(` breakbulk.lib.presetHelpers.builtinKinds `: ` cc `, ` lld `, ` mold `,
` clang-lld `, ` zig `, ` lld-link `, ` wasm-ld `, ` wasm-component-ld `,
` mingw-lld `, ` rust-lld `, ` ld64.lld `, ` ld.lld `), whose fields are set with
` lib.mkDefault `, and any added here or by a preset\. A kind is
chosen only by name; the default kind for a target is
breakbulk’s rule (` breakbulk.lib.presetHelpers.linkerKind `)\.

*Type:*
attribute set of (submodule)

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  wild = {
    on = traits: traits.isLinux;
    what = "Linux";
    build = { packageSet, ... }: breakbulk.lib.presets.ccDriverLinker {
      inherit packageSet;
      cc = (packageSet.stdenvAdapters.useWildLinker packageSet.stdenv).cc;
      flag = "-fuse-ld=wild";
    };
  };
}

```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKinds.<name>.bitcode`

Whether the linker reads rustc’s LLVM bitcode, as ` crossLanguageLto ` (` -C linker-plugin-lto `) needs\.

*Type:*
boolean

*Default:*

```nix
false
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKinds.<name>.build`

` args: path `: the linker\. ` args ` is ` { pkgs; packageSet; llvm; lld; zig; ndk; triple; traits; } `: mkRepository’s
` pkgs `, the package set whose C toolchain drives the link,
nixpkgs’ LLVM packages of rustc’s major release (the
toolchain’s facts), an ` lld ` package a preset passes, or
null, linuxPortable’s ` zig cc `, and presets\.android’s
` { clang; target; } `\. A C compiler driver
with a flag is ` breakbulk.lib.presets.ccDriverLinker { packageSet; flag; } `\.

*Type:*
raw value

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKinds.<name>.incompatible`

` ctx: null or message `: why the kind cannot link in this
context, which is an evaluation error naming the kind\.
` ctx ` is ` { triple; traits; lto; staticNonPie; zig; ndk; } `
(` staticNonPie `: the link makes non-PIE static glibc
executables; ` zig `: linuxPortable’s ` zig cc `, or null;
` ndk `: presets\.android’s NDK clang and ` --target `, or
null)\.

*Type:*
raw value

*Default:*

```nix
_: null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKinds.<name>.lld`

` args: { name; version; patches; } `, the LLD the kind links
with, for the macOS SDK’s linker requirements (` args `:
` { rustc; llvm; } `), or null for a kind that is not an
Apple linker\.

*Type:*
null or raw value

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKinds.<name>.on`

` traits: bool `: whether the kind links for a target with these [traits](\.\./\.\./explanation/internals/toolchains\.md\#target-traits)\.

*Type:*
raw value

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.linkerKinds.<name>.what`

The targets ` on ` accepts, as messages name them (` "Linux" `)\.

*Type:*
string

*Default:*

```nix
"some"
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.preset`

A toolchain preset: a module of this target spec, which the spec
imports (` breakbulk.lib.presets.* `, a preset with its options bound,
such as ` breakbulk.lib.presets.windows { inherit sdk; } `, or a module
of your own)\. It is evaluated once per workspace that builds this
triple, with the module arguments ` pkgs `, ` name ` (the triple) and
` toolchain ` (the target’s ` toolchain `, with its facts), and reads the target’s other
options (` config.traits `, ` config.linkerKind `, …)\. The built-in
presets set their fields with ` lib.mkDefault ` (lists
concatenate; use ` lib.mkForce ` to replace one), so fields set
here override them, and their ` stages ` field by field\. Set
` null ` to use no preset on a target that has a default one, or
that would need one (rustc’s own linker choice and the C
toolchain Cargo finds)\. The preset is chosen before it is
imported, so a preset cannot choose another one\.

*Type:*
null or module

*Default:*
for the native triple, ` breakbulk.lib.presets.linux ` when the ` pkgs `
given to mkRepository is Linux with glibc,
` breakbulk.lib.presets.linuxStatic ` when it is Linux with musl
(` pkgs.pkgsMusl `); for another Linux ` -gnu ` triple
` breakbulk.lib.presets.linux `, a Linux ` -musl ` triple
` breakbulk.lib.presets.linuxStatic `, a Windows ` -gnu ` or ` -gnullvm `
triple ` breakbulk.lib.presets.windows `, ` wasm32-wasip2 `
` breakbulk.lib.presets.wasmComponent `, a UEFI triple
` breakbulk.lib.presets.uefi `, a bare-metal triple whose rustc spec
links with lld ` breakbulk.lib.presets.bareMetal `; ` null ` otherwise, which is an
evaluation error for ` -msvc `, macOS, Android and wasm32 without
WASI unless ` linker ` is set

*Example:*

```nix
breakbulk.lib.presets.windows { inherit sdk; }
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.runner`

The target runner: the program that runs this target’s test
binaries (wine, wasmtime, qemu-user, …), as Cargo’s
` target.<triple>.runner `\. The preset sets it\. Not the test runner
([` packages.<name>.test.runner `](packages\.md\#packagesnametestrunner)),
which starts a binary in its run, under this one\.

The value is one of:

 - ` null `: the binary runs directly\.
 - a program: invoked as ` <runner> <binary> <args…> `, as Cargo invokes
   ` target.<triple>.runner `, with the run’s working directory,
   environment and ` $TMPDIR `\. It keeps any state it needs (a wine
   prefix, a browser profile) under ` $TMPDIR `; the runners in
   ` breakbulk.lib.runners ` use a private directory of their own, removed
   when the program exits, when ` $TMPDIR ` is unset or not the user’s
   (a test app)\.
 - a list of the program and its first arguments (Cargo’s array form)\.
 - ` { program; args ? [ ]; dylibPath ? null; } `: the program, its first
   arguments, and ` { var; sep; } `, the variable the test process reads
   shared-library directories from under this runner, when it is not
   the target’s: wine reads ` WINEPATH ` (` ; `-separated), not the
   Unix ` PATH ` (` breakbulk.lib.runners.wine ` gives this)\.
 - ` false `: nothing here runs the target’s programs (a preset’s value
   when it finds no runner)\. A test run fails, naming the options that
   give one, and ` canRunTests ` defaults to false\.

` breakbulk.lib.runners ` has runners for wine, qemu-user, wasmtime,
wasm-bindgen-test-runner and the build machine’s ELF loader\.

*Type:*
null or value false (singular enum) or string or absolute path or package or non-empty (list of (string or absolute path or package)) or (submodule)

*Default:*

```nix
null
```

*Example:*

```nix
{
  program = breakbulk.lib.runners.qemuUser { pkgs = pkgs.buildPackages; arch = "arm"; };
  args = [ "-L" "${sysroot}" ];
}

```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.rustcTarget`

What rustc and Cargo are given as ` --target `: the target’s name (a
triple rustc knows), or a ` .json ` target spec whose file is named
after the target (` targets.my-board.rustcTarget = ./boards/my-board.json `)\. Cargo names a ` .json ` target by its file
stem: it reads the target’s configuration from
` [target.my-board] ` and ` CARGO_TARGET_MY_BOARD_* `, and build
scripts get ` TARGET=my-board `\. Everything breakbulk derives from
the target (derivation names, ` CC_<name> ` and the other per-target
variables, the Cargo config of ` linker ` and ` rustflags `) uses the
name, so a file with another stem is an error\. Cargo gets a copy
of the file named ` <name>.json `\. A ` .json ` target has no built-in
traits; set ` traits `\.

*Type:*
absolute path or string

*Default:*
the target’s name

*Example:*

```nix
./boards/my-board.json
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.rustflags`

Extra rustflags for this target’s units, passed to Cargo with
` --config ` under the key the project itself uses
(` build.rustflags ` or ` target.<triple>.rustflags `), so both sets
arrive\. Host units never get them\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.stages`

Post-link stages for this target’s products, merged over the
stages ` debugInfo ` inserts; a preset may define some (the wasm
presets’ wasm-bindgen and componentize chains, the darwin
preset’s ` adhocSign `)\. Definitions merge field by field, as
submodules do: ` stages.wasmOpt.after = "mine" ` keeps the preset’s
` run `\. ` null ` removes a stage (` enable = false `)\. A stage runs
before ` install ` and sees the flat link
output, unless it is ordered after ` install ` (` after = "install" `, or after such a stage); then it sees the installed
layout (` bin/ `, ` lib/ `, ` pkg/ `), the place for wrappers and
packaging\. A stage with no ` after ` runs after the stages
` debugInfo ` inserts, unless it is ordered before one of them\.
Package settings (` packages.<name>.stages `) merge
over these, a package’s values winning at equal priority\. Neither
may remove the ` splitDebug ` or ` strip ` stage
` debugInfo ` inserts or add ` splitDebug ` where it inserts none; set
` debugInfo ` instead\. ` packDwo ` is an ordinary stage: ` null `
removes it\.

*Type:*
attribute set of (null or submodule)

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  # Strip the symbol tables too, after debug info is split off.
  stripAll = { after = "splitDebug"; run = breakbulk.lib.stageHelpers.strip { all = true; }; };
}

```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.stages.<name>.enable`

Whether the stage exists\. A definition ` null ` sets it to false\.

*Type:*
boolean

*Default:*

```nix
true
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.stages.<name>.after`

The stage or stages this one runs after\.

*Type:*
null, stage name or list of stage names

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.stages.<name>.before`

The stage or stages this one runs before\.

*Type:*
null, stage name or list of stage names

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.stages.<name>.ca`

false: the stage’s derivation stays input-addressed when the
repository’s ` ca ` is on, and its ` run ` may return something that
is not a derivation (which cannot be made content-addressed)\.

*Type:*
boolean

*Default:*

```nix
true
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.stages.<name>.run`

` { input, product, target, pkgs }: <derivation> `: the stage’s output from its input, the previous stage’s\.

*Type:*
raw value

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.stdenv`

The stdenv whose setup hooks the target units’ environment
capture records (its C compiler, wrapper flags, hardening), for
the base capture and every package’s own\. ` null `: the package
set’s stdenv (` packageSet.stdenv `, or the build machine’s for a
target without a package set)\. It must build for this target\.
` presets.darwin ` sets it, unless given ` deploymentTarget `, to
the build machine’s with a hook that exports rustc’s
` MACOSX_DEPLOYMENT_TARGET `; a stdenv set here replaces that\.

*Type:*
null or raw value

*Default:*

```nix
null
```

*Example:*

```nix
pkgs.clangStdenv
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.testSystem`

The Nix system that runs this target’s test runs, so Nix sends them to native builders\. ` null `: the build machine’s\.

*Type:*
null or string

*Default:*

```nix
null
```

*Example:*

```nix
"aarch64-linux"
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain`

The toolchain this target’s plans build with\. By default the
workspace’s ([` workspaces.<ws>.toolchain `](workspaces\.md\#workspacesnametoolchain)),
whose rustc may lack the target’s standard library: ` std ` adds
it\. Cargo runs one rustc for a plan’s host units (build scripts,
proc macros and their dependencies) and its target units, so:

 - With ` std ` alone, the target units build with the workspace’s
   rustc and the added standard library, and the host units with
   the workspace’s rustc as it is: they are the same derivations as
   in the workspace’s other plans\.
 - With a ` rustc ` of its own, the target’s plans build every unit
   with it, host units included, which are then this target’s
   own\. Their linker is chosen for this rustc
   ([` workspaces.<ws>.host.linker `](workspaces\.md\#workspacesnamehostlinker))\.

Presets pick tools for this toolchain (its ` facts `), so a preset
sets none of it\. The dev shell has the toolchain of
[` devShell.target `](workspaces\.md\#workspacesnamedevshelltarget)\.

*Type:*
submodule

*Default:*

```nix
{ }
```

*Example:*

```nix
# nixpkgs' rustc, with the standard library nixpkgs builds with it
# for its aarch64 cross toolchain.
{ std = pkgsCross.aarch64-multiplatform.buildPackages.rustc.unwrapped; }

```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.cargo`

cargo (with ` bin/cargo `)\.

*Type:*
package

*Default:*
the workspace’s (` workspaces.<ws>.toolchain.cargo `)

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.clippy`

clippy (with ` bin/clippy-driver `), for clippy variants
([` breakbulk.lib.variants.clippy `](\.\./presets\.md\#clippy))\.
It must be built for the same rustc: planning compares
` clippy-driver <rustc> --print sysroot ` with rustc’s
sysroot and fails when they differ\. The default is
nixpkgs’ clippy with nixpkgs’ rustc, and ` rustc ` itself
otherwise, as a rustup-style toolchain with the clippy
component (rust-overlay’s default profile, fenix’s
` toolchain `) has ` bin/clippy-driver `\.

*Type:*
package

*Default:*

```nix
if rustc is the workspace's then the workspace's clippy else if rustc == pkgs.rustc then pkgs.clippy else rustc
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts`

Facts about this toolchain that breakbulk would
otherwise read from its attributes, its own tables or
the toolchain itself (` breakbulk.lib.toolchainFacts.of `)\.
Set one only for a source-built, forked or patched
toolchain those misjudge; ` null ` keeps breakbulk’s own
answer\. Presets read the result as ` toolchain.facts `\.

*Type:*
submodule

*Default:*

```nix
{ }
```

*Example:*

```nix
{ llvmMajor = 22; bundledLld = false; }
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts.bundledLld`

Whether the toolchain ships its own lld
(` rust-lld `, and ` gcc-ld ` for the C driver), as
rust-lang’s builds do: where rustc then links
Linux targets with it, the presets link with
nixpkgs’ lld (the ` lld ` linker kind), and macOS
targets link with the toolchain’s ` rust-lld `\.
` null `: false for a rustc with ` llvmPackages `
(nixpkgs’, built with ` --disable-lld `), true
otherwise\.

*Type:*
null or boolean

*Default:*
the workspace’s when rustc is the workspace’s; else ` null `

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts.capabilities`

What this toolchain can do, where breakbulk would
otherwise decide it from the rustc and cargo
versions (or, for a toolchain whose ` version `
attribute is missing or not a Rust release, such
as fenix’s, by asking them through
import-from-derivation)\. The planner and the
instantiator read nothing else\. Whether Cargo
allows unstable features is not one of them: the
planner asks the cargo it runs\.

*Type:*
submodule

*Default:*

```nix
{ }
```

*Example:*

```nix
{ remapPathScope = false; }
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts.capabilities.remapPathScope`

rustc takes ` --remap-path-scope ` (default: rustc 1\.95 or later)\.
Without it, every unit remaps every path scope, so debug info names
no real source paths even where it is split off\.

*Type:*
null or boolean

*Default:*
the workspace’s when rustc and cargo are the workspace’s; else ` null `

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts.capabilities.trimPaths`

Cargo has the ` trim-paths ` profile setting (default: Cargo 1\.101 or
later, nightly 1\.101 included)\. The planner then turns it on when the
project has not\.

*Type:*
null or boolean

*Default:*
the workspace’s when rustc and cargo are the workspace’s; else ` null `

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts.llvmMajor`

The major release of the LLVM inside rustc: the
LLVM tools presets take from nixpkgs (lld,
clang, lld-link, llvm-ar) are of this release\.
` null `: nixpkgs’ rustc’s own ` llvmPackages `, else
breakbulk’s table of Rust releases
(` breakbulk.lib.llvmVersions `), else ` rustc -vV `\.

*Type:*
null or signed integer

*Default:*
the workspace’s when rustc is the workspace’s; else ` null `

*Example:*

```nix
23
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts.llvmPackages`

The nixpkgs LLVM package set those tools come from
(it also gives ` llvmMajor `)\. ` null `: nixpkgs’
rustc’s own, else ` pkgs.llvmPackages_<llvmMajor> `\.

*Type:*
null or raw value

*Default:*
the workspace’s when rustc is the workspace’s; else ` null `

*Example:*

```nix
pkgs.llvmPackages_23
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.facts.wasiSdkVersion`

The wasi-sdk release whose wasi-libc the
toolchain bundles for ` wasm32-wasip2 `: C code
compiles against its headers
(` presets.wasmComponent { withC = true; } `)\.
` null `: from breakbulk’s table of Rust releases
(lib/wasi-sdk\.nix)\.

*Type:*
null or string

*Default:*
the workspace’s when rustc is the workspace’s; else ` null `

*Example:*

```nix
"33"
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.planning`

The toolchain the planner runs: this toolchain built
for the system of [` planning.pkgs `](repository\.md\#planningpkgs)\.
Planning on another system than the units’ needs it, as
the planner runs rustc, cargo and the variants’ rustc
drivers there; breakbulk finds nixpkgs’ own toolchain in
` planning.pkgs `, and any other must be given (a
rust-overlay toolchain: the same ` rust-bin ` expression
in the planning package set)\. Its ` rustc -vV ` must be
this toolchain’s but for the ` host: ` line, and its ` cargo -V ` the same:
` repo.checks."<ws>/planning-toolchain" ` checks both (` <ws>/<triple>/planning-toolchain ` for a target’s own)\.

*Type:*
submodule

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  rustc = planningPkgs.rust-bin.stable."1.95.0".minimal;
  cargo = planningPkgs.rust-bin.stable."1.95.0".minimal;
}

```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.planning.cargo`

The target’s ` cargo ` built for the planning system\.

*Type:*
package

*Default:*
the workspace’s when ` cargo ` is the workspace’s; else ` cargo ` when [` planning.pkgs `](repository\.md\#planningpkgs) is for the units’ system; on another system, ` planning.pkgs.cargo ` when ` cargo ` is ` pkgs.cargo `; else required

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.planning.clippy`

The target’s ` clippy ` built for the planning system\.

*Type:*
package

*Default:*
the workspace’s when ` clippy ` is the workspace’s; else ` clippy ` when [` planning.pkgs `](repository\.md\#planningpkgs) is for the units’ system; on another system, ` planning.pkgs.clippy ` when ` clippy ` is ` pkgs.clippy `, and ` planning.rustc ` when ` clippy ` is ` rustc `; else required

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.planning.paths`

Store paths the planner runs besides the toolchain,
each with its build for the planning system: the
packages a variant’s ` rustcWrapper ` or
` rustcWorkspaceWrapper ` names (sccache, a lint
driver)\. Planning on another system runs the
` planning ` one, and the plan names ` unit `, so the
plan is the same bytes as one made on the units’
system (Cargo hashes the workspace wrapper’s path
into its members’ ` -C metadata `)\. Each pair must be
one package: the same name but for the host triple
in it, and each built for its system\. A wrapper that
names a store path not here or in the toolchain is
an evaluation error\. On the units’ own system these
are not read\. This target’s plans use these and the workspace’s\.

*Type:*
list of (submodule)

*Default:*

```nix
[ ]
```

*Example:*

```nix
[ { unit = pkgs.sccache; planning = planningPkgs.sccache; } ]

```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.planning.paths.*.planning`

The same package built for the planning system\.

*Type:*
package

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.planning.paths.*.unit`

The store path the units name: a package of the units’ package set\.

*Type:*
package

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.planning.rustc`

The target’s ` rustc ` built for the planning system\.

*Type:*
package

*Default:*
the workspace’s when ` rustc ` is the workspace’s; else ` rustc ` when [` planning.pkgs `](repository\.md\#planningpkgs) is for the units’ system; on another system, ` planning.pkgs.rustc ` when ` rustc ` is ` pkgs.rustc `; else required

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.rustc`

rustc (with ` bin/rustc ` and ` bin/rustdoc `)\.

*Type:*
package

*Default:*
the workspace’s (` workspaces.<ws>.toolchain.rustc `)

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.toolchain.std`

The target’s standard library, added to ` rustc `: a package
with ` lib/rustlib/<triple>/ `, built by this rustc (rustc
rejects a standard library another compiler built)\. breakbulk
makes a toolchain whose sysroot is rustc’s with that directory
added, and the plan’s target units build with it\. The host
units (build scripts, proc macros and their dependencies)
build with ` rustc ` as given, so with the workspace’s rustc
they are the same derivations as in every other plan of the
workspace\.

For nixpkgs’ rustc, nixpkgs’ cross toolchain has one:
` pkgsCross.<platform>.buildPackages.rustc.unwrapped ` (nixpkgs
builds it with the build machine’s rustc, and its binary cache
has the common ones)\. For a rust-overlay toolchain, the same
release with the target
(` rust-bin.stable."<version>".minimal.override { targets = [ "<triple>" ]; } `)
has one\.

*Type:*
null or package

*Default:*

```nix
null
```

*Example:*

```nix
pkgsCross.aarch64-multiplatform.buildPackages.rustc.unwrapped
```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)

## `targets.<name>.traits`

Facts about this target platform that override or extend the
built-in ones breakbulk reads from the triple
(` breakbulk.lib.targetTraits.resolve `); the option’s value is the
resolved traits, which presets read as ` config.traits `\. Every
platform-dependent decision reads them: the linker kind, the
default debug handling, the install layout and file names,
debuginfo side files, the dynamic-library path of test processes,
static linking\. Base
fields (` arch `, ` vendor `, ` os `, ` env `, ` abi `, ` families `, as
rustc’s ` target_* ` cfg values) recompute the derived ones
(` isLinux `, ` objectFormat `, ` executableSuffix `, ` dylibPathVar `, …);
derived fields set here win over the computed ones\. The names
tools give the target are derived fields too: ` nixpkgsSystem `
(the nixpkgs platform the presets import the target’s package set
for: a ` pkgsCross ` attribute name, or a ` crossSystem ` such as
` { config = "armv7l-unknown-linux-musleabihf"; } `), ` zigArch `,
` zigAbi ` and ` zigMcpu ` (` zig cc -target `, ` -mcpu `), ` qemuArch ` (qemu-user) and ` xwinArch ` (the
msvc SDK’s library directories); set one where a tool spells
the target otherwise\. A triple with
no built-in traits (a custom target, a ` .json ` target spec given
as ` rustcTarget `, an uncommon OS) needs at least the base fields here; reading any
trait of it otherwise fails with a message naming this option\.

*Type:*
attribute set of anything

*Default:*

```nix
{ }
```

*Example:*

```nix
# A board breakbulk has no built-in traits for (a custom target
# spec): an ELF bare-metal target.
{ os = "none"; env = ""; abi = "eabihf"; }

```

*Declared by:*
 - [lib/modules/target-spec\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/target-spec.nix)
