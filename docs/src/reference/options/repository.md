<!-- Generated from lib/modules by `nix run .#update-docs-options`; edit the option descriptions there. -->

# Repository-wide options

Settings for the whole repository.

## `ca`

Content-address post-link stages, checks and test runs, so that an
unchanged input does not re-run them\. Needs Nix’s ` ca-derivations `
experimental feature in the evaluator and the daemon\. The default
follows ` mode `: ` dynamic ` needs ` ca-derivations ` anyway, while Nix
code cannot tell whether it is on otherwise, and without it a
content-addressed derivation is an error that cannot be caught\.

*Type:*
boolean

*Default:*

```nix
mode == "dynamic"
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `checkGroups`

Named groups of checks, each an aggregate check in ` repo.checks `
(and the flake’s ` checks `) that builds what it holds as one
installable\. Each item is a glob over check names, where ` * `
matches within one ` / `-separated segment and ` ** ` any number of
segments, or a derivation to include as is\. A pattern that
starts with ` ! ` takes the checks it matches out of what the
group’s other patterns select, wherever it is in the list:
` [ "**" "!*/fmt" ] ` is every check but formatting\. A pattern
(with or without ` ! `) that matches no check is an error, as is a name that is already a
check, a prefix group (every proper prefix of a check name is
one) or ` all `\.

*Type:*
attribute set of list of (string or package)

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  clippy = [ "*/*/variant-clippy/**" ];
  fmt = [ "*/fmt" ];
  release = [ "host/*/variant-release/**" self.packages.x86_64-linux.docs ];
  notFmt = [ "**" "!*/fmt" ];
}

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `checks`

Your own checks, each a named leaf of ` repo.checks ` (and the
flake’s ` checks `), beside breakbulk’s: a name may hold ` / `, and
then makes groups as breakbulk’s names do (` lint/deny ` is in the
group ` lint `, [check groups](\.\./outputs\.md\#checks)), and
` checkGroups ` patterns match it\. A name that is already one of
breakbulk’s checks is an error\.

*Type:*
attribute set of package

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  "lint/deny" = pkgs.runCommand "deny" { } "cargo-deny … && touch $out";
}

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `crateSources`

Functions that supply the source of a registry or git dependency
instead of fetching it\. Each is called with the lockfile entry and
returns ` null ` to pass, or ` { path; subdir ? ""; } `: the crate is
the directory ` subdir ` of the tree ` path ` (a path, a derivation or
a fetched tree)\. They are tried in order and the first non-null
answer wins; the built-in fetchers (` registries `, ` git `) come
last\.

The entry has ` name `, ` version `, ` source ` (the ` Cargo.lock ` source
string), ` checksum ` (null for git), ` parsed.kind ` (` "registry" ` or
` "git" `), ` parsed.url `, and ` defaultSource `: the
` { path; subdir; } ` the built-in fetchers give, fetched only if
used\. Cargo checks a registry crate against the lockfile’s
checksum, which breakbulk gives a supplied crate whatever its
contents, so a patched crate needs no new lockfile\. See
[Supply or patch a crate’s source](\.\./\.\./how-to/crate-sources\.md)\.

*Type:*
list of function that evaluates to a(n) raw value

*Default:*

```nix
[ ]
```

*Example:*

````nix
[
  # A pre-vendored directory, as `cargo vendor` writes it.
  (entry:
    let dir = ./vendor + "/${entry.name}-${entry.version}"; in
    if builtins.pathExists dir then { path = dir; } else null)
  # A patched crate.
  (entry:
    if entry.name == "itoa" then {
      path = pkgs.applyPatches {
        name = "itoa-patched";
        src = entry.defaultSource.path;
        patches = [ ./itoa.patch ];
      };
      inherit (entry.defaultSource) subdir;
    } else null)
]

````

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `git`

Settings for git sources, keyed by the full ` Cargo.lock ` source
string (` git+<url>?<reference>#<revision> `) or by the URL alone\.
A source uses the entry under its source string if there is one,
else the one under its URL; the two are not merged\. A source
string names one locked revision, as a hash needs; a URL covers
every revision locked from it\. See
[Use git dependencies](\.\./\.\./how-to/git-dependencies\.md)\.

*Type:*
attribute set of (submodule)

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  "https://github.com/me/repo".subdirs.mycrate = "crates/mycrate";
  "git+https://github.com/me/serde?rev=abc#abc0123".hash = "sha256-…";
}

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `git.<name>.hash`

The NAR hash of the fetched tree (` builtins.fetchGit `’s
` narHash `, not crane’s ` outputHashes `)\. Optional: with a
hash, the fetch is fixed-output and a binary cache can
serve it; without one, every fresh machine clones the
source during evaluation\.

*Type:*
null or string

*Default:*

```nix
null
```

*Example:*

```nix
"sha256-5mLf4B3zTZwv3wKgdixL/QJuTuouPlpm01rMFAZ8D6Y="
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `git.<name>.subdirs`

Where a crate lives inside the tree, by crate name\. Skips
the walk over the tree’s ` Cargo.toml ` files\.

*Type:*
attribute set of string

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  mycrate = "crates/mycrate";
}
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `git.<name>.submodules`

Whether to fetch submodules\. Cargo checks out the
submodules of git dependencies\.

*Type:*
boolean

*Default:*

```nix
true
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `git.<name>.tree`

A tree to use instead of fetching: a local checkout, a
fetched tree such as a flake input, or a test fixture\.
Crates are found in it as in a fetched one\.

*Type:*
null or absolute path

*Default:*

```nix
null
```

*Example:*

```nix
inputs.my-fork
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `mode`

How unit derivations reach Nix\. ` ifd `: breakbulk-instantiate writes
units\.json, which Nix imports (import-from-derivation)\. ` dynamic `:
an outer derivation writes the unit derivations through Nix’s
` builder-rpc-v0 ` interface and products reach them with Nix’s
` outputOf ` builtin (needs Nix 2\.36 or later with the
` dynamic-derivations ` and ` ca-derivations ` experimental features)\.
The default is the evaluator’s: ` dynamic ` where it can, ` ifd `
elsewhere\. A daemon or builder older than the evaluator fails with
Nix’s own “missing system features” error naming ` builder-rpc-v0 `;
set ` ifd ` then\. Unit derivations are identical in both modes;
products are not (they are resolved at build time in ` dynamic `), so
teams that mix Nix versions should pin the mode\.
[` repo.nixFeatures `](\.\./outputs\.md\#nixfeatures) lists the Nix
features the evaluation may use\.

In ` ifd `, evaluating another system’s outputs builds its plans, which
needs a builder for that system: ` nix flake check --all-systems ` and
` nix flake show --all-systems ` fail on a Linux machine for darwin
outputs (“Required system”)\. Plain ` nix flake check ` and ` nix flake show ` evaluate only the current system’s ` packages ` and ` checks `,
but ` nix flake check ` evaluates every ` nixosConfigurations ` entry:
one whose ` pkgs ` is for another system plans on that system, and
fails the same way without a builder for it (so does a deploy
tool that evaluates it)\. ` dynamic ` evaluates every system without
builders\. With ` ifd `, list only the systems you can build on (the
common ` nix-systems/default ` includes darwin), and have a
configuration for another system plan on yours
([` planning.pkgs `](\#planningpkgs)) or take packages cross-built on
yours
([Use a flake with several systems](\.\./\.\./how-to/multi-system\.md\#nixos-configurations-for-another-system))\.

*Type:*
one of “ifd”, “dynamic”

*Default:*
` "dynamic" ` when the evaluator has dynamic derivations (Nix’s
` outputOf ` builtin) and is Nix 2\.36 or later, else ` "ifd" `

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `planning.pkgs`

The package set planning is built with, and so the system it runs
on: the skeleton, the vendor directory, breakbulk’s tools, the
toolchain probes, the plans, instantiation and source prediction\.
Units, products, checks and test runs are built with ` pkgs `\.

Set it to plan on another system than ` pkgs `’, of the same
operating system and pointer width: a NixOS configuration for aarch64-linux whose
packages come from this repository, evaluated on x86_64-linux in
` ifd ` mode, then plans on x86_64-linux and builds nothing for
aarch64-linux to evaluate\. The planner runs each workspace’s
[` toolchain.planning `](workspaces\.md\#workspacesnametoolchainplanning),
that toolchain built for this system; rustc answers Cargo as the
units’ host, and the plan names the units’ toolchain, so the
plan, the unit derivations and the products are the same as when
planning on ` pkgs `’ system\.
` repo.checks."<ws>/planning-toolchain" ` checks that the two
toolchains are one release\. Evaluating on a third system then
needs a builder for this one
([Use a flake with several systems](\.\./\.\./how-to/multi-system\.md\#nixos-configurations-for-another-system))\.

In ` dynamic ` mode evaluation plans nothing either way; the plans
and the outer derivations are built on this system, which must
then have a builder with ` builder-rpc-v0 `\.

*Type:*
raw value

*Default:*

```nix
pkgs
```

*Example:*

```nix
import nixpkgs { system = "x86_64-linux"; }
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `registries`

The registries crates are downloaded from, by name\. A lockfile
entry from a registry not listed here is an error\. ` crates-io ` is
defined field by field at ` mkDefault ` priority, so a definition of
one of its fields replaces just that field: a mirror of crates\.io
sets ` crates-io.dl `\. The name labels the registry in the Cargo
configuration that replaces it with its vendor directory\.

*Type:*
attribute set of (submodule)

*Default:*

```nix
{
  crates-io = {
    index = "https://github.com/rust-lang/crates.io-index";
    dl = "https://static.crates.io/crates/{crate}/{crate}-{version}.crate";
  };
}

```

*Example:*

```nix
{
  crates-io.dl = "https://crates-mirror.example/{crate}/{crate}-{version}.crate";
  my = {
    index = "sparse+https://my-registry.example/index/";
    dl = "https://my-registry.example/api/v1/crates/{crate}/{version}/download";
  };
}

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `registries.<name>.dl`

Download URL template, as in the registry’s ` config.json `
(` {crate} `, ` {version} `, ` {prefix} `, ` {lowerprefix} `,
` {sha256-checksum} `)\. ` Cargo.lock ` records only the index,
and reading ` config.json ` would need a fetch during
evaluation\. A mirror is a different ` dl `\.

*Type:*
string

*Example:*

```nix
"https://my-registry.example/api/v1/crates/{crate}/{version}/download"
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `registries.<name>.fetch`

How to download one crate: a function of the build
machine’s package set that returns a fetcher with
` fetchurl `’s interface\. The fetcher is called with ` name `,
` url ` (from ` dl `) and ` sha256 ` (the lockfile’s checksum)
and returns the ` .crate ` file as a fixed-output
derivation\. Change it to authenticate\.

breakbulk does not handle secrets\. A credential reaches
the fetch only through an environment variable that the
fetch names as impure, which Nix reads from the daemon’s
environment or its ` impure-env ` setting, or through a
netrc file the daemon reads (see
[Fetch from a mirror or a private registry](\.\./\.\./how-to/registries\.md))\.

*Type:*
function that evaluates to a(n) function that evaluates to a(n) package

*Default:*

```nix
pkgs: pkgs.fetchurl
```

*Example:*

```nix
pkgs: args: pkgs.fetchurl (args // {
  netrcImpureEnvVars = [ "MY_REGISTRY_TOKEN" ];
  netrcPhase = ''
    echo "machine my-registry.example password $MY_REGISTRY_TOKEN" > netrc
  '';
})

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `registries.<name>.index`

The registry’s index URL as it appears in ` Cargo.lock `
(with or without the ` registry+ ` prefix; sparse registries
keep ` sparse+ `)\. It says which lockfile entries the
registry serves; crates\.io’s sparse index
(` sparse+https://index.crates.io/ `) counts as its git one\.

*Type:*
string

*Example:*

```nix
"sparse+https://my-registry.example/index/"
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.packages`

Default settings for a package, by crate name: a module with the
options of ` packages.<name> `, whose ` package ` argument is the
package’s lockfile entry (` { name, version, ... } `)\. They are the
lowest layer
([layer order](\.\./\.\./explanation/configuration\.md\#shared-settings-and-layer-order)):
lists concatenate with those of ` packages.<name> `, env attributes
merge, and a single value there wins over one here\.

They name nixpkgs libraries, so they apply only where a package
set exists: host units always (the build machine’s), target units
only when ` targets.<triple>.packageSet ` exists (or the target is
the native one)\. On other targets (msvc, wasm32-unknown-unknown)
those crates build their bundled copies\.

The curated entries are defined at ` mkDefault ` priority, so a
plain definition replaces one: ` null ` turns it off, a module
replaces it, and ` sysDefaults.packages = lib.mkForce { } ` drops
them all\. They are listed below with what each sets
(lib/sys-defaults\.nix)\. A package is named by its attribute in the
package set (` pkg-config ` is ` p.pkg-config `), and “for versions”
settings apply to the locked versions that Cargo version
requirement matches\. No entry sets a variable that switches a
crate from its bundled C library to the system’s; set one per
package to opt in\.

 - ` alsa-sys `: native inputs ` pkg-config `, inputs ` alsa-lib `
 - ` atk-sys `: native inputs ` pkg-config `, inputs ` atk `
 - ` aws-lc-sys `: for versions ` <0.42.0 `, native inputs ` cmake `, ` env.AWS_LC_SYS_CMAKE_BUILDER = "1" `
 - ` cairo-rs `: inputs ` cairo `
 - ` cairo-sys-rs `: native inputs ` pkg-config `, inputs ` cairo `
 - ` capnp-rpc `: native inputs ` capnproto `
 - ` cargo `: inputs ` openssl `, ` zlib `, ` curl `
 - ` curl-sys `: native inputs ` pkg-config `, inputs ` zlib `, ` curl `
 - ` dbus `: native inputs ` pkg-config `, inputs ` dbus `
 - ` evdev-sys `: native inputs ` pkg-config `, inputs ` libevdev `
 - ` expat-sys `: native inputs ` cmake `
 - ` foundationdb `: inputs ` foundationdb `
 - ` foundationdb-sys `: inputs ` foundationdb `
 - ` freetype-sys `: for versions ` <0.21.0 `, native inputs ` cmake `; for versions ` >=0.21.0 `, native inputs ` pkg-config `, inputs ` freetype `
 - ` fuser `: native inputs ` pkg-config `, inputs ` fuse3 `
 - ` gdk-pixbuf `: inputs ` dbus-glib `, ` gdk-pixbuf `
 - ` gdk-pixbuf-sys `: native inputs ` pkg-config `, inputs ` gdk-pixbuf `
 - ` gdk-sys `: native inputs ` pkg-config `, inputs ` gtk3 `
 - ` gdk4-sys `: native inputs ` pkg-config `, inputs ` gtk4 `
 - ` gdkx11-sys `: native inputs ` pkg-config `, inputs ` gtk3 `
 - ` gio-sys `: native inputs ` pkg-config `, inputs ` dbus-glib `
 - ` glib-sys `: native inputs ` pkg-config `, inputs ` glib `
 - ` gobject-sys `: native inputs ` pkg-config `, inputs ` dbus-glib `
 - ` graphene-sys `: native inputs ` pkg-config `, ` gobject-introspection `, inputs ` graphene `
 - ` gsk4-sys `: native inputs ` pkg-config `, inputs ` gtk4 `
 - ` gtk-sys `: native inputs ` pkg-config `, inputs ` gtk3 `
 - ` gtk4-sys `: native inputs ` pkg-config `, inputs ` gtk4 `
 - ` javascriptcore-rs-sys `: native inputs ` pkg-config `, inputs ` webkitgtk_4_1 `
 - ` libdbus-sys `: native inputs ` pkg-config `, inputs ` dbus `
 - ` libgit2-sys `: native inputs ` pkg-config `, inputs ` openssl `, ` zlib `, ` libgit2 `
 - ` libseat-sys `: native inputs ` pkg-config `, inputs ` seatd `
 - ` libsqlite3-sys `: native inputs ` pkg-config `, inputs ` sqlite `
 - ` libssh2-sys `: native inputs ` pkg-config `, inputs ` openssl `, ` zlib `, ` libssh2 `
 - ` libudev-sys `: native inputs ` pkg-config `, inputs ` udev `
 - ` libz-sys `: native inputs ` pkg-config `, inputs ` zlib `
 - ` nettle-sys `: native inputs ` pkg-config `, ` rustPlatform.bindgenHook `, inputs ` nettle `
 - ` openssl `: inputs ` openssl `
 - ` openssl-sys `: native inputs ` pkg-config `, inputs ` openssl `
 - ` opentelemetry-proto `: native inputs ` protobuf `
 - ` pam-sys `: inputs ` linux-pam `
 - ` pango-sys `: native inputs ` pkg-config `, inputs ` pango `
 - ` pangocairo-sys `: native inputs ` pkg-config `, inputs ` pango `
 - ` pq-sys `: native inputs ` pkg-config `, inputs ` libpq `
 - ` prost-wkt-types `: native inputs ` protobuf `
 - ` rdkafka-sys `: native inputs ` pkg-config `, inputs ` rdkafka `
 - ` rink `: inputs ` gmp `
 - ` sequoia-guide `: inputs ` gmp `
 - ` sequoia-ipc `: inputs ` gmp `
 - ` sequoia-openpgp `: inputs ` gmp `
 - ` sequoia-openpgp-ffi `: inputs ` gmp `
 - ` sequoia-sq `: inputs ` sqlite `, ` gmp `
 - ` sequoia-store `: native inputs ` capnproto `, inputs ` sqlite `, ` gmp `
 - ` sequoia-tool `: native inputs ` capnproto `, inputs ` sqlite `, ` gmp `
 - ` servo-fontconfig-sys `: native inputs ` pkg-config `, inputs ` freetype `, ` fontconfig `
 - ` soup3-sys `: native inputs ` pkg-config `, inputs ` libsoup_3 `
 - ` thrussh-libsodium `: native inputs ` pkg-config `, inputs ` libsodium `
 - ` tonic-reflection `: native inputs ` protobuf `
 - ` webkit2gtk-sys `: native inputs ` pkg-config `, inputs ` webkitgtk_4_1 `
 - ` xcb `: inputs ` python3 `
 - ` zstd-sys `: native inputs ` pkg-config `, inputs ` zstd `

*Type:*
attribute set of (null or module)

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  libsqlite3-sys = null;  # no curated inputs
  zstd-sys = { inputs = p: [ p.zstd ]; };  # replaces the curated entry
}

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints`

What a failed build-script run is searched for, to add hints
after its output: failures of common crates when a tool or
library is missing from the sandbox (` recognizers `), a program
not found that a known package provides (` notFound `, ` tools `),
and a download (` network `, ` downloaders `)\. The hints never
change the result\. Patterns: ` * ` matches any text and ` {} ` any
non-empty text, which a hint names as ` {0} `; variable patterns
also match after a ` HOST_ ` or ` TARGET_ ` prefix\.

The table reaches every build-script run as one file, read only
after a failure: changing it rebuilds build-script runs, not
compiles\. The curated entries are defined at ` mkDefault `
priority, so a plain definition replaces one: a recognizer or
tool set to ` null ` is turned off, and a list or hint replaces
the curated one\. They are listed in
[Build-script failure hints](\.\./build-script-hints\.md)\.

*Type:*
submodule

*Default:*

```nix
{ }
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.downloaders`

Programs whose name, as a word outside a ` cargo: ` directive, shows a download\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.network`

Lowercase text of a line that shows a build script downloading or failing to reach the network\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.networkHint`

The hint for a download; ` {opt} ` is the package’s option prefix\.

*Type:*
string

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.notFound`

Text of a line that says a program was not found\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers`

Failures of common crates, by the crate name the hints name\.

*Type:*
attribute set of (null or (submodule))

*Default:*

```nix
{ }
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.about`

What the entry recognizes, for its readers; not used\.

*Type:*
null or string

*Default:*

```nix
null
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.covers`

Variable patterns of the variables the crate declares and normally leaves unset: counted, not listed, after its failure\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.errors`

Error lines and their hints; the first pattern a line matches decides its hint\.

*Type:*
list of (submodule)

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.errors.*.env`

Value patterns by variable name: the rule applies only to a run whose environment matches every one\.

*Type:*
attribute set of string

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  CARGO_CFG_TARGET_FEATURE = "*crt-static*";
}
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.errors.*.hint`

The hint; ` {opt} ` is the package’s option prefix (` packages.<name> `)\.

*Type:*
string

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.errors.*.pattern`

A line pattern; ` {} ` captures text the hint names as ` {0} `\.

*Type:*
string

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.fingerprint.lines`

Line patterns: the crate ran when the script printed a matching line\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.recognizers.<name>.fingerprint.vars`

Variable patterns: the crate ran when the script declared a matching ` rerun-if-env-changed ` variable\.

*Type:*
list of string

*Default:*

```nix
[ ]
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.toolHint`

The hint for a tool not found: ` {tool} `, ` {attr} ` and ` {opt} ` name the tool, its attribute and the package’s option prefix\.

*Type:*
string

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.buildScriptHints.tools`

Programs build scripts run, by the name they run, and the attribute of the package set that provides each\.

*Type:*
attribute set of (null or string)

*Default:*

```nix
{ }
```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `sysDefaults.dependents`

Default settings for the packages that depend on a crate, by the
crate’s name: a function of the crate’s lockfile entry (` { name, version, direct, buildDependency, ... } `) that returns a module
with the options of ` packages.<name> ` (whose ` package ` argument is
the dependent’s lockfile entry), or ` lib.mkIf ` of one (no
settings when false)\. They apply to every package of a
workspace’s ` Cargo.lock `, from the registry, git or a path, that
has the crate among its dependencies of any kind
(dev-dependencies too), directly or through other crates\. Two
arguments narrow that: ` direct ` is ` true ` when the dependent’s
` Cargo.lock ` entry names the crate itself, and ` buildDependency `
when the crate’s library code runs in a path package’s build
script: its own ` Cargo.toml ` names the crate under
` [build-dependencies] ` (or a ` [target.<cfg>.build-dependencies] `
table, renamed with ` package ` too), or names a path package there
that has the crate in its ` [dependencies] `, directly or through
more path packages (a local crate that wraps ` bindgen `)\. It is
always ` false ` for a registry or git package, and does not follow
a registry or git crate’s dependencies: their manifests are not
read at evaluation\. The manifests are read only by a function that
uses the argument\. They are a layer
over ` sysDefaults.packages ` and under ` memberDefaults `
([layer order](\.\./\.\./explanation/configuration\.md\#shared-settings-and-layer-order))\.

The curated entries are defined at ` mkDefault ` priority, so a
plain definition replaces one: ` null ` turns it off, a function
replaces it, and ` sysDefaults.dependents = lib.mkForce { } ` drops
them all\. They are: ` autocfg `, ` bevy_macro_utils `, ` bindgen `, ` cmake `, ` cxx-build `, ` deno_core `, ` expect-test `, ` find-crate `, ` glib-build-tools `, ` insta `, ` lalrpop `, ` pest_derive `, ` proc-macro-crate `, ` rstest `, ` slint-build `, ` snapbox `, ` tauri-build `, ` testing_macros `, ` vergen `, ` vergen-lib `, ` wasmtime `, ` wiggle `, ` wit-bindgen `\.
` insta ` sets ` INSTA_WORKSPACE_ROOT ` to the workspace root of the
run’s files and ` INSTA_UPDATE = "no" `, in test runs and doctests
(see [Run snapshot tests](\.\./\.\./how-to/snapshot-tests\.md))\.
` autocfg `, ` bindgen `, ` cxx-build `, ` glib-build-tools `, ` lalrpop `,
` slint-build `, ` tauri-build `, ` vergen ` and ` vergen-lib ` print
` rerun-if-changed ` directives from their library code, which
source prediction cannot read: for a package that build-depends
on one, they set
[` predictSources.buildScriptRuns `](packages\.md\#packagesnamepredictsourcesbuildscriptruns)
to ` false `\. ` cmake ` gives each package that depends on it
directly a
[` buildScript.outDirRemove `](packages\.md\#packagesnamebuildscriptoutdirremove)
rule that deletes CMake’s ` CMakeFiles ` beside its
` CMakeCache.txt `\. ` proc-macro-crate `, ` find-crate ` and
` bevy_macro_utils ` keep the ` Cargo.toml ` their macros read in
predicted views
([` predictSources.keep `](packages\.md\#packagesnamepredictsourceskeep)),
and ` pest_derive `, ` wit-bindgen `, ` wasmtime `, ` snapbox `, ` rstest `,
` testing_macros ` and ` deno_core ` name the macros of theirs that
read the files their arguments name
([` predictSources.pathArguments `](packages\.md\#packagesnamepredictsourcespatharguments))
for their direct dependents; ` wiggle `’s keep every ` .witx ` file\.

*Type:*
attribute set of (null or (function that evaluates to a(n) module))

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  insta = null;  # no INSTA_* variables in test runs
  my-fixtures = _: { test.env.FIXTURES = run: "${run.workspaceRoot}/fixtures"; };
}

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `wasmBindgen.hashes`

wasm-bindgen-cli versions to build from crates\.io, by version,
merged over breakbulk’s table (` lib/wasm-bindgen-hashes.nix `),
for a workspace whose locked ` wasm-bindgen ` is in neither that
table nor nixpkgs
([` workspaces.<ws>.tools.wasmBindgen `](workspaces\.md\#workspacesnametoolswasmbindgen))\.

*Type:*
attribute set of (submodule)

*Default:*

```nix
{ }
```

*Example:*

```nix
{
  "0.2.123" = { hash = "sha256-…"; cargoHash = "sha256-…"; };
}

```

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `wasmBindgen.hashes.<name>.cargoHash`

The hash of its vendored dependencies (` buildRustPackage `’s ` cargoHash `)\.

*Type:*
string

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)

## `wasmBindgen.hashes.<name>.hash`

The hash of ` fetchCrate { pname = "wasm-bindgen-cli"; version; } `\.

*Type:*
string

*Declared by:*
 - [lib/modules/top\.nix](https://github.com/schlarpc/breakbulk/blob/main/lib/modules/top.nix)
