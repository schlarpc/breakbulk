# Your first project

In this tutorial you build a small Rust program with breakbulk, run its
tests through Nix, and open a development shell. You need Nix with flakes
enabled.

## 1. Make a Cargo project

```sh
cargo new app
cd app
cargo generate-lockfile
git init
git add .
```

breakbulk needs a `Cargo.lock`, and `cargo new` does not write one.
Nix flakes see only files that git knows about, so `git add` every new
file before you build.

## 2. Add a flake

Create `flake.nix` next to `Cargo.toml`:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    breakbulk.url = "github:schlarpc/breakbulk";
  };

  outputs = { self, nixpkgs, breakbulk }:
    let
      system = "x86_64-linux";
      repo = breakbulk.lib.mkRepository {
        pkgs = nixpkgs.legacyPackages.${system};
        root = self;
      };
    in
    {
      packages.${system}.default = repo.workspaces.default.packages.app;
      checks.${system} = repo.checks;
      apps.${system} = repo.apps;
      devShells.${system}.default = repo.workspaces.default.devShell;
    };
}
```

Change `system` if you are not on x86_64 Linux.

`mkRepository` takes the repository (`root`) and finds the Cargo workspace
at its root. That workspace is called `default`. `packages.app` is the
`app` package from `Cargo.toml`.

Run `git add flake.nix`.

### Following your nixpkgs

Flakes often add `inputs.breakbulk.inputs.nixpkgs.follows = "nixpkgs"`.
For breakbulk, that choice decides which nixpkgs builds its own tools
(`breakbulk-plan`, `breakbulk-unit`, …):

| | Tools built with | First build | When you update nixpkgs |
| --- | --- | --- | --- |
| No `follows` (as above) | breakbulk's pinned nixpkgs | Tools come from a cache that has breakbulk's pin, or build once per breakbulk version, shared by all your projects | Tools stay the same |
| `follows = "nixpkgs"` | your nixpkgs | Tools compile from source (a few minutes of Rust) unless a cache has that exact build | Tools rebuild |

`breakbulk-unit` is an input of every unit, so a new build of it rebuilds
every unit too. Your own crates still use your nixpkgs either way: the
Rust toolchain, the C compiler and the libraries come from the `pkgs` you
pass to `mkRepository`.

## 3. Build

```sh
nix build
./result/bin/app
```

The program prints `Hello, world!`.

The first build runs Cargo once to record its plan, then builds each unit
as its own derivation. Run `nix build` again: nothing rebuilds.

## 4. Run the tests

Add a test to `src/main.rs`:

```rust
#[test]
fn adds() {
    assert_eq!(2 + 2, 4);
}
```

Then:

```sh
nix flake check
```

`repo.checks` builds every product and runs every test binary, each in its
own derivation. When something fails, add `--keep-going`: Nix stops at
the first failure without it, and reports every failure with it.

To run one test binary on your machine instead, outside the sandbox, use
its app from `repo.apps`. It is named as its check; arguments after `--`
go to the test binary:

```sh
nix run .#default/x86_64-unknown-linux-gnu/app/test/bin/app -- adds
```

## 5. Use the development shell

```sh
nix develop
cargo build
```

In the shell, plain `cargo` sees the same configuration as breakbulk's
planner. Use it for the edit-compile loop; use `nix build` for results you
keep or share.

To enter the shell automatically when you `cd` into the project, [set up
direnv](../how-to/direnv.md).

## 6. Lint, format and build for another target

Settings go in modules, passed to `mkRepository`. This step adds a
clippy check, a format check, and a static build for
`x86_64-unknown-linux-musl`. nixpkgs' `rustc` has the standard library
for your own machine only, so the flake takes a toolchain from
[rust-overlay](https://github.com/oxalica/rust-overlay) that also has
musl's. Its `default` profile includes clippy and rustfmt. Replace
`flake.nix` with:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    breakbulk.url = "github:schlarpc/breakbulk";
    rust-overlay.url = "github:oxalica/rust-overlay";
    rust-overlay.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = { self, nixpkgs, breakbulk, rust-overlay }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        overlays = [ rust-overlay.overlays.default ];
      };
      rust = pkgs.rust-bin.stable.latest.default.override {
        targets = [ "x86_64-unknown-linux-musl" ];
      };
      repo = breakbulk.lib.mkRepository {
        inherit pkgs;
        root = self;
        modules = [{
          workspaces.default = {
            toolchain = { rustc = rust; cargo = rust; };
            targets = {
              x86_64-unknown-linux-gnu = { };
              x86_64-unknown-linux-musl = { };
            };
            fmt.enable = true;
            imports = [
              (breakbulk.lib.variants.clippy { args = [ "-D" "warnings" ]; })
            ];
          };
          targets.x86_64-unknown-linux-musl.preset = breakbulk.lib.presets.linuxStatic;
        }];
      };
    in
    {
      packages.${system} = {
        default = repo.workspaces.default.packages.app;
        static = repo.workspaces.default.target.x86_64-unknown-linux-musl.packages.app;
      };
      checks.${system} = repo.checks;
      apps.${system} = repo.apps;
      devShells.${system}.default = repo.workspaces.default.devShell;
    };
}
```

- `targets` lists every triple the workspace is built for. Listing
  musl replaces the default list, so your own machine's triple is
  listed too. It stays the default target: `packages.app` is still its
  build.
- `linuxStatic` links musl statically. A
  [preset](../reference/presets.md) per triple chooses the linker and
  the C toolchain.
- `fmt.enable` adds the check `default/fmt`, which runs `cargo fmt
  --check`.
- The clippy variant lints the workspace's packages, in the check
  `default/<triple>/variant-clippy/check` of each target.

Build the static program and the checks:

```sh
nix build .#static
file result/bin/app
nix flake check --keep-going
```

`file` reports a `static-pie linked` executable. The checks now include
both targets' test runs, the format check and the clippy checks.

[Port a crane flake](../how-to/port-from-crane.md#cranes-functions)
maps crane's checks to breakbulk's, and [Build for another
target](../how-to/targets.md) covers other triples, including Windows
with [MSVC](../how-to/targets.md#windows-msvc).

## Next steps

- To move an existing project from crane, with several workspaces or
  toolchains, see [Port a crane flake](../how-to/port-from-crane.md).
- To port a workspace of hundreds of crates, follow [Port a large
  workspace](../how-to/port-large-workspace.md).
- Every setting is a module option. See the
  [module options](../reference/options.md).
- To build for another target, choose a [preset](../reference/presets.md).
