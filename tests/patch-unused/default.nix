# `[patch]` entries nothing depends on (tests/fixtures/patch-unused):
# Cargo.lock lists them as `[[patch.unused]]`, and Cargo still loads each
# from its source, so the vendor directory holds them too. Wired into the
# flake's checks as `patch-unused-*`.
#
#   nix build -f tests/patch-unused build
#
#   repo        the fixture's repository (repo/) as one commit on `main`
#               with a fixed date, so its id is the one the lockfile names
#   lockfile    Cargo.lock as real Cargo writes it against that repository,
#               with crates.io replaced by a directory holding r/
#   build       the consumer builds and runs; the fixture's Cargo.lock is
#               real Cargo's, with every kind of unused patch: two git
#               sources (one the workspace uses, one it does not), a path
#               crate and a crates.io crate
#   vendored    real Cargo, given only the vendor directory's CARGO_HOME
#               (as a nested Cargo or the dev shell is), resolves and
#               builds the consumer offline without the repository
#   unsupplied  without `crateSources`, the crates.io crate fails
#               evaluation: Cargo.lock has no checksum to fetch it by
#
# The repository sits at file:///build/gitdep, inside the sandbox's build
# directory, where `repo` is copied before real Cargo fetches from it.
# breakbulk never fetches it: `git.<url>.tree` maps the URL to repo/.
{
  pkgs ? import (
    let
      n = (builtins.fromJSON (builtins.readFile ../../flake.lock)).nodes.nixpkgs.locked;
    in
    fetchTarball {
      url = "https://github.com/${n.owner}/${n.repo}/archive/${n.rev}.tar.gz";
      sha256 = n.narHash;
    }
  ) { },
  breakbulk ? import ../../lib { inherit (pkgs) lib; },
  # Modules added to the repository (tests/dynamic sets `mode`).
  extraModules ? [ ],
}:
let
  inherit (pkgs) lib;
  fixture = ../fixtures/patch-unused;
  native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
  tools = breakbulk.mkTools pkgs;

  url = "file:///build/gitdep";
  rev = "9e677957af16300fffc24f5e4d012bddec4af158";

  gitEnv = ''
    export HOME=$TMPDIR GIT_CONFIG_NOSYSTEM=1
    export GIT_AUTHOR_NAME=breakbulk GIT_AUTHOR_EMAIL=breakbulk@example.invalid
    export GIT_COMMITTER_NAME=breakbulk GIT_COMMITTER_EMAIL=breakbulk@example.invalid
  '';

  repo = pkgs.runCommand "patch-unused-repo" { nativeBuildInputs = [ pkgs.git ]; } ''
    ${gitEnv}
    git init -q -b main work
    cd work
    cp -r --no-preserve=mode ${fixture}/repo/. .
    git add -A
    GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z git commit -qm repo
    got=$(git rev-parse HEAD)
    [ "$got" = ${rev} ] || { echo "commit is $got, the lockfile names ${rev}" >&2; exit 1; }
    git clone -q --bare . $out
    exit $?
  '';

  # Real Cargo over the real repository, crates.io replaced by a directory
  # holding r/ (with no checksum: Cargo.lock has none for an unused
  # patch), from the consumer's directory.
  realCargo = ''
    ${gitEnv}
    export CARGO_HOME=$TMPDIR/cargo-home
    [ "$NIX_BUILD_TOP" = /build ] || { echo "needs sandbox-build-dir = /build" >&2; exit 1; }
    cp -r --no-preserve=mode ${repo} /build/gitdep
    mkdir -p $TMPDIR/crates-io/r-1.0.0 $CARGO_HOME
    cp -r ${fixture}/r/. $TMPDIR/crates-io/r-1.0.0
    echo '{"files":{},"package":null}' > $TMPDIR/crates-io/r-1.0.0/.cargo-checksum.json
    printf '[source.crates-io]\nreplace-with = "local"\n[source.local]\ndirectory = "%s"\n' \
      $TMPDIR/crates-io > $CARGO_HOME/config.toml
    cp -r --no-preserve=mode ${fixture}/consumer /build/consumer
    cd /build/consumer
  '';

  lockfile =
    pkgs.runCommand "patch-unused-lockfile"
      {
        nativeBuildInputs = [
          pkgs.cargo
          pkgs.git
        ];
      }
      ''
        ${realCargo}
        rm -f Cargo.lock
        cargo generate-lockfile
        cp Cargo.lock $out
        exit $?
      '';

  module = {
    workspaces.main = {
      path = "consumer";
      variants.default.profile = "dev";
    };
    git.${url}.tree = fixture + "/repo";
  };
  # crates.io's r, which nothing fetches.
  supplyR = {
    crateSources = [ (e: if e.name == "r" then { path = fixture + "/r"; } else null) ];
  };

  repository = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixture;
    modules = [
      module
      supplyR
    ]
    ++ extraModules;
  };
  unsuppliedRepository = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixture;
    modules = [ module ];
  };

  vendor = repository.workspaces.main.vendor;
in
{
  repos = { inherit repository unsuppliedRepository; };
  inherit repo lockfile;

  build =
    pkgs.runCommand "patch-unused-build"
      {
        consumer = repository.workspaces.main.packages.consumer;
        inherit lockfile;
      }
      ''
        diff -u $lockfile ${fixture}/consumer/Cargo.lock
        [ "$($consumer/bin/consumer)" = "a 1.0.0" ]
        touch $out
        exit $?
      '';

  vendored =
    pkgs.runCommandCC "patch-unused-vendored"
      {
        nativeBuildInputs = [
          pkgs.cargo
          pkgs.rustc
        ];
      }
      ''
        export HOME=$TMPDIR CARGO_HOME=${vendor.cargoHome}
        cp -r --no-preserve=mode ${fixture}/consumer $TMPDIR/consumer
        cd $TMPDIR/consumer
        cargo metadata --format-version 1 --frozen > /dev/null
        cargo build --frozen --config "build.target-dir=\"$TMPDIR/target\""
        [ "$($TMPDIR/target/debug/consumer)" = "a 1.0.0" ]
        touch $out
        exit $?
      '';

  unsupplied =
    assert lib.assertMsg (
      !(builtins.tryEval unsuppliedRepository.workspaces.main.vendor.dir.drvPath).success
    ) "patch-unused: the vendor directory without `crateSources` for r evaluates";
    pkgs.runCommand "patch-unused-unsupplied" { } ''
      touch $out
      exit $?
    '';
}
