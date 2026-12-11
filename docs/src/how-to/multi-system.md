# Use a flake with several systems

Many flakes define outputs for several systems, for example with the
`nix-systems/default` input, which includes macOS, or a NixOS
configuration for a Raspberry Pi. In IFD mode (the default on stable
Nix), breakbulk can only evaluate the outputs of systems you can build
on.

## Why

In IFD mode, check and package names come from the plans. Planning runs
Cargo with the target system's rustc as the host compiler, so it must run
on that system. A command that evaluates every system's outputs therefore
needs a builder for each one:

| Command | IFD mode | Dynamic-derivation mode |
| --- | --- | --- |
| `nix flake check`, `nix flake show` | fine: other systems are left out | fine |
| `nix flake check --all-systems`, `nix flake show --all-systems` | fails with `Required system: 'aarch64-darwin'` while planning for that system | other systems' check names and `drvPath`s evaluate |
| `nix flake check` with a `nixosConfigurations` entry for another system | fails with `Required system: 'aarch64-linux'` (see [below](#nixos-configurations-for-another-system)) | fine |
| `nix eval .#packages.aarch64-linux.app.drvPath`, a deploy tool that evaluates another system's configuration | fails the same way | fine |

## What to do

- In IFD mode, list only the systems you can build on. Use your own list
  instead of `nix-systems/default`, or a list without the systems you have
  no builder for.
- Or use dynamic-derivation mode (`mode = "dynamic"`, the default on a Nix
  with dynamic derivations), where evaluating another system's outputs
  needs no builder for it.

See [`mode`](../reference/options/repository.md#mode).

## NixOS configurations for another system

`nix flake check` evaluates every `nixosConfigurations` entry, whatever
its system. A configuration for another system that builds breakbulk
packages with its own `pkgs` makes breakbulk plan on that system:

```nix
nixosConfigurations.board = nixpkgs.lib.nixosSystem {
  modules = [
    ({ pkgs, ... }: {
      nixpkgs.hostPlatform = "aarch64-linux";
      environment.systemPackages = [
        # Plans with aarch64-linux `pkgs`: needs an aarch64-linux builder
        # (or binfmt emulation) just to evaluate.
        (breakbulk.lib.mkRepository { inherit pkgs; root = self; })
          .workspaces.default.packages.app
      ];
    })
  ];
};
```

On an x86_64-linux machine without an aarch64-linux builder, `nix flake
check` then fails while it evaluates the configuration:

```
checking NixOS configuration 'nixosConfigurations.board'...
error: Cannot build '/nix/store/…-breakbulk-skeleton.drv'.
       Required system: 'aarch64-linux' with features {}
```

The same happens to `nix eval` or `nix build` of the configuration, and
to a deploy tool such as deploy-rs that evaluates it on your workstation.
Evaluation needs the builder, not only building: in IFD mode breakbulk
imports its plans while Nix evaluates, so Nix builds them then.

You have three ways out:

- Build the configuration's packages on your own machine as a cross
  target, as below. Evaluation and building then need no aarch64-linux
  builder.
- Give Nix an aarch64-linux builder: a remote builder, or binfmt
  emulation (`boot.binfmt.emulatedSystems = [ "aarch64-linux" ];` on a
  NixOS machine). Planning then runs there, during evaluation.
- Use dynamic-derivation mode, where evaluation plans nothing.

### A configuration that takes cross-built packages

Make the repository with your own machine's `pkgs`, list the board's
triple as a target (see [Build for another target](targets.md)), and
pass its products into the configuration:

```nix
outputs = { self, nixpkgs, breakbulk, rust-overlay }:
  let
    pkgs = import nixpkgs {
      system = "x86_64-linux";
      overlays = [ rust-overlay.overlays.default ];
    };
    rust = pkgs.rust-bin.stable.latest.minimal.override {
      targets = [ "aarch64-unknown-linux-gnu" ];
    };
    repo = breakbulk.lib.mkRepository {
      inherit pkgs;
      root = self;
      modules = [{
        workspaces.default.toolchain = { rustc = rust; cargo = rust; };
        workspaces.default.targets.aarch64-unknown-linux-gnu = { };
      }];
    };
    board = repo.workspaces.default.target.aarch64-unknown-linux-gnu.packages;
  in
  {
    nixosConfigurations.board = nixpkgs.lib.nixosSystem {
      modules = [
        {
          nixpkgs.hostPlatform = "aarch64-linux";
          environment.systemPackages = [ board.app ];
        }
        # … the rest of the configuration
      ];
    };
  };
```

Planning and every build of `app` now run on x86_64-linux, so `nix flake
check` evaluates the configuration on that machine with no other
builder. The configuration names the x86_64-linux machine in its own
code: it is evaluated the same way on every machine, so evaluating it on
another system needs an x86_64-linux builder instead.

The cross-built packages differ from native ones:

- Their C libraries come from nixpkgs' cross package set
  (`pkgsCross.aarch64-multiplatform`): the binary's interpreter is that
  set's glibc, and a `-sys` crate links that set's library. The
  system's closure holds these next to the native glibc and libraries
  the rest of the configuration uses. Binary caches may not have them
  (see [Trade-offs](../explanation/trade-offs.md#costs)).
- Tests of the target run under qemu-user on the build machine, as for
  any cross target.
