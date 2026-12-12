# Planning on another system (`planning.pkgs`, lib/planning.nix).
#
#   nix build -f tests/planning planning-elsewhere
#
# Checks (flake checks on x86_64-linux; nothing is built for aarch64-linux):
#
#   planning-elsewhere  aarch64-linux units planned on this machine: the
#                       plans are built here, name aarch64-linux's host and
#                       toolchain only, and give aarch64-linux unit
#                       derivations; the toolchain check is in repo.checks
#                       then, and only then
#   planning-default    `planning.pkgs = pkgs` gives the same plans, units
#                       and products as leaving it unset, whatever
#                       `toolchain.planning.paths` holds
#   planning-errors     the evaluation errors: a toolchain breakbulk cannot
#                       find for the planning system, a wrapper built for
#                       the units' system without its planning build in
#                       `toolchain.planning.paths`, a pair there of two
#                       packages, for the wrong system or contradicting
#                       another, another pointer width
#   planning-toolchain-check
#                       `<ws>/planning-toolchain` passes for a planning
#                       toolchain of the workspace's release and fails,
#                       printing both, for another
#   planning-target-std a target that adds its standard library
#                       (`targets.<triple>.toolchain.std`), planned here:
#                       its plans are built here without the standard
#                       library, name the units' added toolchain in target
#                       units only, and their host units are the native
#                       plans'
#
# `compare` is for tests/planning/run.sh (`nix run .#test-planning-system`),
# which plans the same repositories on aarch64-linux itself (binfmt or a
# builder) and checks that the plans, unit derivations, products and a
# NixOS configuration's toplevel are the same as planned here.
let
  lock = (builtins.fromJSON (builtins.readFile ../../flake.lock)).nodes;
  fetch =
    n:
    fetchTarball {
      url = "https://github.com/${n.owner}/${n.repo}/archive/${n.rev}.tar.gz";
      sha256 = n.narHash;
    };
in
{
  # rust-overlay's overlay, as the flake pins it, for the rust-overlay case.
  rustOverlay ? import (fetch lock.rust-overlay.locked),
  pkgs ? import (fetch lock.nixpkgs.locked) { overlays = [ rustOverlay ]; },
  breakbulk ? import ../../lib { inherit (pkgs) lib; },
  unitSystem ? "aarch64-linux",
}:
let
  inherit (pkgs) lib;
  fixtures = ../fixtures;
  units = import pkgs.path {
    system = unitSystem;
    overlays = [ rustOverlay ];
  };
  planningSystem = pkgs.stdenv.buildPlatform.system;
  tripleOf = p: p.stdenv.hostPlatform.rust.rustcTarget;
  unitTriple = tripleOf units;

  # A fixture's repository for the units of `p`, with a clippy variant (a
  # workspace wrapper, whose path Cargo hashes); `extra` modules on top.
  repoFor =
    p: fixture: extra:
    breakbulk.mkRepository {
      pkgs = p;
      tools = breakbulk.mkTools p;
      root = fixtures + "/${fixture}";
      modules = [
        {
          workspaces.main.variants.default.profile = "dev";
          workspaces.main.imports = [ (breakbulk.variants.clippy { }) ];
        }
      ]
      ++ extra;
    };
  # A rustc workspace wrapper that is not the toolchain's, built per
  # system.
  wrapperOf = p: p.writeShellScriptBin "bb-wrapper" ''exec "$@"'';

  # The repositories compared: a fixture, the toolchain of a package set
  # (`{ }`: nixpkgs'), and further modules and the packages
  # `toolchain.planning.paths` pairs, both of a package set.
  cases =
    lib.mapAttrs
      (
        _: c:
        {
          modules = _: [ ];
          paths = _: [ ];
        }
        // c
      )
      {
        same-triple = {
          fixture = "same-triple";
          toolchain = _: { };
        };
        walking-skeleton = {
          fixture = "walking-skeleton";
          toolchain = _: { };
        };
        # Plans of one Cargo command per package, whose units are merged.
        package-unification = {
          fixture = "package-unification";
          toolchain = _: { };
          modules = _: [ { workspaces.main.variants.default.featureUnification = "package"; } ];
        };
        # The default variant's workspace wrapper is a package of the units'
        # set, given for the planning system in `toolchain.planning.paths`.
        wrapper = {
          fixture = "same-triple";
          toolchain = _: { };
          modules = p: [
            { workspaces.main.variants.default.rustcWorkspaceWrapper = "${wrapperOf p}/bin/bb-wrapper"; }
          ];
          paths = p: [ (wrapperOf p) ];
        };
        # A rust-overlay toolchain, whose components name their host triple,
        # given for the planning system; clippy-driver is in its rustc.
        rust-overlay = {
          fixture = "same-triple";
          toolchain =
            p:
            let
              tc = p.rust-bin.stable."1.95.0".minimal.override { extensions = [ "clippy" ]; };
            in
            {
              rustc = tc;
              cargo = tc;
            };
        };
      };
  repoOf =
    name: extra:
    repoFor units cases.${name}.fixture (
      [ { workspaces.main.toolchain = cases.${name}.toolchain units; } ]
      ++ cases.${name}.modules units
      ++ extra
    );
  planned =
    name:
    repoOf name [
      {
        planning.pkgs = pkgs;
        workspaces.main.toolchain.planning = cases.${name}.toolchain pkgs // {
          paths = lib.zipListsWith (unit: planning: { inherit unit planning; }) (cases.${name}.paths units) (
            cases.${name}.paths pkgs
          );
        };
      }
    ];
  fixtureNames = lib.attrNames cases;

  planKinds = {
    default = [
      "build"
      "test"
      "doc"
    ];
    clippy = [ "build" ];
  };
  # Every plan, unit and product of a repository, as strings.
  summary =
    r:
    let
      triple = lib.head (lib.attrNames r.workspaces.main.target);
      vs = r.workspaces.main.target.${triple}.variants;
      inst = r.workspaces.main.internal.instances.${triple};
    in
    {
      plans = lib.mapAttrs (
        v: ks: lib.genAttrs ks (k: builtins.readFile "${vs.${v}.plans.${k}}/plan.json")
      ) planKinds;
      planDrvs = lib.mapAttrs (v: ks: lib.genAttrs ks (k: vs.${v}.plans.${k})) planKinds;
      units = lib.mapAttrs (
        v: ks:
        lib.genAttrs (lib.filter (k: k != "doc") ks) (
          k: lib.mapAttrs (_: u: u.drvPath) inst.${v}.units.${k}
        )
      ) planKinds;
      unitSystems = lib.unique (
        lib.concatMap (
          v:
          lib.concatMap (k: map (u: u.system) (lib.attrValues inst.${v}.units.${k})) [
            "build"
            "test"
          ]
        ) [ "default" ]
      );
      products = lib.mapAttrs (_: p: p.drvPath) r.workspaces.main.packages;
    };

  # A NixOS configuration for the units' system with a product of
  # same-triple, as how-to/multi-system.md shows it.
  nixosWith =
    extra:
    (import (pkgs.path + "/nixos/lib/eval-config.nix") {
      system = null;
      modules = [
        {
          nixpkgs.pkgs = units;
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "25.11";
          environment.systemPackages = [ (repoFor units "same-triple" extra).workspaces.main.packages.app ];
        }
      ];
    }).config.system.build.toplevel.drvPath;

  # The plan's literal store paths.
  storePathsIn =
    text:
    map lib.head (
      builtins.filter builtins.isList (builtins.split "(${builtins.storeDir}/[0-9a-z]{32}-[^/\"]+)" text)
    );
  plain = p: builtins.unsafeDiscardStringContext "${p}";

  # A case's toolchain for a package set, as store paths: rustc, its
  # sysroot, cargo, clippy and a rust-overlay toolchain's components.
  toolchainPaths =
    name: p:
    let
      tc = {
        inherit (p) rustc cargo clippy;
      }
      // cases.${name}.toolchain p;
    in
    lib.unique (
      map plain (
        [
          tc.rustc
          (tc.rustc.unwrapped or tc.rustc)
          tc.cargo
        ]
        ++ lib.optional (cases.${name}.toolchain p == { }) tc.clippy
        ++ (tc.rustc.paths or [ ])
      )
    );

  elsewhereCheck =
    let
      perFixture =
        fixture:
        let
          planningToolchain = toolchainPaths fixture pkgs;
          unitToolchain = toolchainPaths fixture units;
          s = summary (planned fixture);
          texts = lib.concatMap lib.attrValues (lib.attrValues s.plans);
          plans = map builtins.fromJSON texts;
          named = lib.unique (lib.concatMap storePathsIn texts);
          planDrvs = lib.concatMap lib.attrValues (lib.attrValues s.planDrvs);
          runs = lib.filter (u: u.kind == "run") (lib.concatMap (p: lib.attrValues p.units) plans);
        in
        assert lib.assertMsg (lib.all (
          d: d.system == planningSystem
        ) planDrvs) "planning-elsewhere: ${fixture}: a plan is not built on ${planningSystem}";
        assert lib.assertMsg (
          s.unitSystems == [ unitSystem ]
        ) "planning-elsewhere: ${fixture}: units built on ${toString s.unitSystems}";
        assert lib.assertMsg (lib.all (
          p: p.host == unitTriple
        ) plans) "planning-elsewhere: ${fixture}: a plan's host is not ${unitTriple}";
        assert lib.assertMsg (lib.intersectLists named planningToolchain == [ ])
          "planning-elsewhere: ${fixture}: the plans name the planning toolchain: ${toString (lib.intersectLists named planningToolchain)}";
        assert lib.assertMsg (lib.elem (lib.head unitToolchain) named)
          "planning-elsewhere: ${fixture}: the plans do not name the units' rustc";
        assert lib.assertMsg
          (
            lib.all (p: lib.elem (plain p) named) (cases.${fixture}.paths units)
            && lib.intersectLists named (map plain (cases.${fixture}.paths pkgs)) == [ ]
          )
          "planning-elsewhere: ${fixture}: the plans do not name the units' paths, or name the planning ones";
        # Every build script runs on the units' host; a host package's is
        # also built for it (same-triple's hostdep).
        assert lib.assertMsg (
          runs != [ ]
          && lib.all (
            u:
            u.env.HOST == unitTriple
            && (
              u.platform == "target" || u.env.CARGO_CFG_TARGET_ARCH == units.stdenv.hostPlatform.parsed.cpu.name
            )
          ) runs
        ) "planning-elsewhere: ${fixture}: a build-script run is not for ${unitTriple}";
        "${fixture}: ${toString (lib.length named)} store paths in ${toString (lib.length plans)} plans";
      # The toolchain check is in repo.checks with a planning toolchain of
      # its own, and only then.
      namesIn = r: lib.filter (lib.hasPrefix "main/planning") (lib.attrNames r.checks);
    in
    assert lib.assertMsg (
      namesIn (planned "walking-skeleton") == [ "main/planning-toolchain" ]
      && namesIn (repoOf "walking-skeleton" [ ]) == [ ]
    ) "planning-elsewhere: the planning toolchain check is missing, or there without planning.pkgs";
    pkgs.writeText "planning-elsewhere" (lib.concatMapStringsSep "\n" perFixture fixtureNames + "\n");

  defaultCheck =
    let
      same =
        fixture:
        let
          toolchain = {
            workspaces.main.toolchain = cases.${fixture}.toolchain pkgs;
          };
          modules = [ toolchain ] ++ cases.${fixture}.modules pkgs;
          unset = summary (repoFor pkgs cases.${fixture}.fixture modules);
          # Paths are not read on the units' system, not even checked:
          # these pairs would be errors on another.
          explicit = summary (
            repoFor pkgs cases.${fixture}.fixture (
              modules
              ++ [
                {
                  planning.pkgs = pkgs;
                  workspaces.main.toolchain.planning.paths =
                    map (unit: {
                      inherit unit;
                      planning = pkgs.cowsay;
                    }) (cases.${fixture}.paths pkgs)
                    ++ [
                      {
                        unit = pkgs.hello;
                        planning = pkgs.cowsay;
                      }
                    ];
                  targets.${tripleOf pkgs}.toolchain.planning.paths = [
                    {
                      unit = pkgs.cowsay;
                      planning = pkgs.hello;
                    }
                  ];
                }
              ]
            )
          );
        in
        assert lib.assertMsg (
          removeAttrs unset [ "planDrvs" ] == removeAttrs explicit [ "planDrvs" ]
          &&
            lib.mapAttrs (_: lib.mapAttrs (_: plain)) unset.planDrvs
            == lib.mapAttrs (_: lib.mapAttrs (_: plain)) explicit.planDrvs
        ) "planning-default: ${fixture}: `planning.pkgs = pkgs` changes the derivations";
        fixture;
    in
    pkgs.writeText "planning-default" (lib.concatMapStringsSep "\n" same fixtureNames + "\n");

  # The toolchain check, on this system: a planning toolchain of the
  # workspace's release passes, one of another release fails printing
  # both.
  toolchainCheckCheck =
    let
      ws = pkgs.rust-bin.stable."1.95.0".minimal;
      checkOf =
        planning:
        (repoFor pkgs "walking-skeleton" [
          {
            workspaces.main.toolchain = {
              rustc = ws;
              cargo = ws;
              inherit planning;
            };
          }
        ]).checks."main/planning-toolchain";
      same = checkOf (
        let
          tc = pkgs.rust-bin.stable."1.95.0".minimal.override { extensions = [ "clippy" ]; };
        in
        {
          rustc = tc;
          cargo = tc;
        }
      );
      other = pkgs.testers.testBuildFailure (checkOf {
        inherit (pkgs) rustc cargo;
      });
    in
    pkgs.runCommand "planning-toolchain-check" { } ''
      log=${other}/testBuildFailure.log
      for want in "is not the workspace's toolchain built for" \
        "release: ${pkgs.rustc.version}" "release: 1.95.0" "cargo 1.95.0"; do
        grep -F "$want" $log || { cat $log >&2; exit 1; }
      done
      echo ${same} > $out
    '';

  # Evaluation errors, in nested evaluations: builtins.tryEval does not
  # give the message. The library with the crates mkTools builds.
  source = lib.fileset.toSource {
    root = ../..;
    fileset = lib.fileset.unions [
      ../../lib
      ../../crates
      ../../Cargo.toml
      ../../Cargo.lock
    ];
  };
  errorsCheck =
    let
      expr = body: ''
        let
          pkgs = import ${pkgs.path} { system = "${planningSystem}"; };
          units = import ${pkgs.path} { system = "${unitSystem}"; };
          bb = import ${source}/lib { inherit (pkgs) lib; };
          repoWith = modules: bb.mkRepository {
            pkgs = units;
            root = ${fixtures + "/walking-skeleton"};
            modules = [ { planning.pkgs = pkgs; } ] ++ modules;
          };
          plan = r: r.workspaces.default.target.${unitTriple}.variants.default.plans.build.drvPath;
        in
        builtins.seq (${body}) "evaluated"
      '';
      cases = {
        ok = expr "plan (repoWith [ ])";
        toolchain = expr ''
          plan (repoWith [ { workspaces.default.toolchain = { rustc = units.hello; cargo = units.hello; }; } ])
        '';
        wrapper = expr ''
          plan (repoWith [ { workspaces.default.variants.default.rustcWorkspaceWrapper = "''${units.hello}/bin/hello"; } ])
        '';
        paired = expr ''
          plan (repoWith [ {
            workspaces.default.variants.default.rustcWorkspaceWrapper = "''${units.hello}/bin/hello";
            workspaces.default.toolchain.planning.paths = [ { unit = units.hello; planning = pkgs.hello; } ];
          } ])
        '';
        pairedTarget = expr ''
          plan (repoWith [ {
            workspaces.default.variants.default.rustcWorkspaceWrapper = "''${units.hello}/bin/hello";
            targets.${unitTriple}.toolchain.planning.paths = [ { unit = units.hello; planning = pkgs.hello; } ];
          } ])
        '';
        twoPackages = expr ''
          plan (repoWith [ { workspaces.default.toolchain.planning.paths = [ { unit = units.hello; planning = pkgs.cowsay; } ]; } ])
        '';
        wrongSystem = expr ''
          plan (repoWith [ { targets.${unitTriple}.toolchain.planning.paths = [ { unit = units.hello; planning = units.hello; } ]; } ])
        '';
        twice = expr ''
          plan (repoWith [ {
            workspaces.default.toolchain.planning.paths = [ { unit = units.hello; planning = pkgs.hello; } ];
            targets.${unitTriple}.toolchain.planning.paths = [ { unit = units.hello; planning = pkgs.hello.overrideAttrs { doCheck = false; }; } ];
          } ])
        '';
        width = expr ''
          (bb.mkRepository {
            pkgs = import ${pkgs.path} { system = "i686-linux"; };
            root = ${fixtures + "/walking-skeleton"};
            modules = [ { planning.pkgs = pkgs; } ];
          }).checks
        '';
      };
      want = {
        toolchain = "error: breakbulk: workspaces.default.toolchain.planning.rustc is not set: planning runs on ${planningSystem} (`planning.pkgs`), the units on ${unitSystem}";
        # The nested evaluation has its own store directory.
        wrapper = "-${units.hello.name}, built for ${unitSystem}; planning runs on ${planningSystem} (`planning.pkgs`) and runs the variant's wrappers, so each store path a wrapper names needs its build for ${planningSystem}: add `{ unit = <the package>; planning = <its build for ${planningSystem}>; }` to workspaces.default.toolchain.planning.paths (or targets.${unitTriple}.toolchain.planning.paths)";
        twoPackages = "error: breakbulk: workspaces.default.toolchain.planning.paths: the pair `{ unit = ";
        wrongSystem = "error: breakbulk: targets.${unitTriple}.toolchain.planning.paths: the planning path ";
        twice = "-${units.hello.name} has two planning builds, ";
        width = "planning runs on another system only of the same operating system and pointer width";
      };
    in
    pkgs.runCommand "planning-errors"
      (
        cases
        // {
          nativeBuildInputs = [ pkgs.nix ];
          passAsFile = lib.attrNames cases;
        }
      )
      ''
        export NIX_CONF_DIR=$TMPDIR/etc NIX_STATE_DIR=$TMPDIR/var/nix NIX_STORE_DIR=$TMPDIR/store
        export NIX_LOCALSTATE_DIR=$TMPDIR/var NIX_LOG_DIR=$TMPDIR/var/log/nix
        nix-store --init
        for ok in $okPath $pairedPath $pairedTargetPath; do
          [ "$(nix-instantiate --read-write-mode --eval $ok)" = '"evaluated"' ]
        done
        ${lib.concatStrings (
          lib.mapAttrsToList (n: msg: ''
            if nix-instantiate --read-write-mode --eval ${"$"}${n}Path 2> err; then
              echo "${n} evaluated" >&2
              exit 1
            fi
            grep -F ${lib.escapeShellArg msg} err || { cat err >&2; exit 1; }
          '') want
        )}
        touch $out
      '';

  targetStdCheck =
    let
      other = "x86_64-unknown-linux-gnu";
      r = repoFor units "same-triple" [
        {
          planning.pkgs = pkgs;
          workspaces.main.targets = {
            ${unitTriple} = { };
            ${other} = { };
          };
          targets = lib.genAttrs [ unitTriple other ] (_: {
            env.BB_MARKER = "target-only";
            rustflags = [
              "--cfg"
              "bb_marker_flag"
            ];
          });
        }
        { targets.${other}.toolchain.std = units.pkgsCross.gnu64.buildPackages.rustc.unwrapped; }
      ];
      inst = t: r.workspaces.main.internal.instances.${t}.default;
      hostDrvs =
        t:
        lib.concatMapAttrs (
          kind: plan:
          let
            p = builtins.fromJSON (builtins.readFile "${plan}/plan.json");
          in
          lib.mapAttrs' (
            id: _: lib.nameValuePair (inst t).units.${kind}.${id}.name (inst t).units.${kind}.${id}.drvPath
          ) (lib.filterAttrs (_: u: u.platform == "host" && (u.kind == "compile" || u.kind == "run")) p.units)
        ) (removeAttrs (inst t).plans [ "doc" ]);
      plans = lib.attrValues (removeAttrs (inst other).plans [ "doc" ]);
      texts = map (p: builtins.readFile "${p}/plan.json") plans;
      units' = lib.concatMap (t: lib.attrValues (builtins.fromJSON t).units) texts;
      named = lib.unique (lib.concatMap storePathsIn texts);
      planningToolchain = toolchainPaths "same-triple" pkgs;
      std = lib.filter (lib.hasSuffix "-std") named;
      withStd =
        platform:
        lib.filter (
          u:
          u.platform == platform
          && lib.any (lib.hasInfix "-std/") (lib.concatMap (lib.filter builtins.isString) [ u.program ])
        ) units';
    in
    assert lib.assertMsg (lib.all (
      p: p.system == planningSystem
    ) plans) "planning-target-std: a plan is not built on ${planningSystem}";
    assert lib.assertMsg
      (
        lib.intersectLists named planningToolchain == [ ]
        && lib.all (n: !(lib.hasInfix pkgs.stdenv.hostPlatform.system n)) std
      )
      "planning-target-std: the plans name the planning toolchain: ${toString (lib.intersectLists named planningToolchain)}";
    assert lib.assertMsg (
      std != [ ] && withStd "target" != [ ] && withStd "host" == [ ]
    ) "planning-target-std: the added toolchain is not named by target units only (${toString std})";
    assert lib.assertMsg (
      hostDrvs other == lib.filterAttrs (n: _: hostDrvs other ? ${n}) (hostDrvs unitTriple)
      && hostDrvs other != { }
    ) "planning-target-std: host units differ from the native plans'";
    pkgs.writeText "planning-target-std" "${toString (lib.attrNames (hostDrvs other))}\n";
in
{
  planning-elsewhere = elsewhereCheck;
  planning-target-std = targetStdCheck;
  planning-default = defaultCheck;
  planning-errors = errorsCheck;
  planning-toolchain-check = toolchainCheckCheck;

  # tests/planning/run.sh: the same repositories planned on each system.
  compare = {
    planned = lib.genAttrs fixtureNames (f: removeAttrs (summary (planned f)) [ "planDrvs" ]);
    native = lib.genAttrs fixtureNames (f: removeAttrs (summary (repoOf f [ ])) [ "planDrvs" ]);
    nixos = {
      planned = nixosWith [ { planning.pkgs = pkgs; } ];
      native = nixosWith [ ];
    };
    # The check that the two toolchains are one, which runs both.
    toolchainCheck = (planned "walking-skeleton").checks."main/planning-toolchain";
  };
}
