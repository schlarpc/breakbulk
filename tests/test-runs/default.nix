# Test runs, doctests and test apps (lib/test-runs.nix, lib/test-apps.nix)
# over the `doctests`, `doctest-false` and `test-control` fixtures, through
# mkWorkspace (IFD mode, native target). Wired into the flake's checks as
# `test-runs-*`.
#
#   nix build -f tests/test-runs doctests
#
#   doctests                every doctest derivation passes, its output
#                           holds its `log` with no `postRun`, and the set of
#                           `test … ok|ignored` lines equals plain
#                           `cargo test`'s (dev-dependency,
#                           should_panic, compile_fail, no_run, ignore,
#                           rustc-env and rustc-cfg from a build script, an
#                           edition-2024 crate with merged doctests)
#   doctest-false             doctests as plain `cargo test` selects them:
#                           none for a library with `doctest = false`, so
#                           nothing builds its dev-dependency for the host,
#                           and the other doctests' `-L` list names only the
#                           runs `cargo test` has; a proc macro's test and
#                           doctest run for the host; the same plan for a
#                           cross target (the host's runner)
#   test-control            every enabled test run passes; the skip list
#                           kept the network test out; #[ignore] tests are
#                           reported ignored; the required-features test is
#                           a skipped stub; runtime env, cwd, rustc-env,
#                           dynamic-library path, CARGO_TARGET_TMPDIR
#                           (writable in the run's working directory, and
#                           relative: a copy of the binary run in a scratch
#                           directory makes ./target/tmp), test.env,
#                           test.path, RUST_TEST_THREADS
#   test-control-stable-dylibs   the env binary's dylib-path test passes
#                           with the stable (content-addressed) copies of
#                           the build scripts' library directories
#   test-control-include-ignored   `--include-ignored` in test.args runs the
#                           ignored tests
#   test-control-skip-list  changing one binary's skip list changes that
#                           test run's derivation only (drv paths compared)
#   test-control-bin-exe    CARGO_BIN_EXE_ctl in the integration test's
#                           compile env names the test plan's `ctl` bin unit
#                           (not a test harness), and that unit runs; bin
#                           units store their files under Cargo's uplifted
#                           names (`ctl-extra`, not rustc's
#                           `ctl_extra-<hash>`), which argv[0] and
#                           current_exe() give; the harness keeps rustc's
#                           hashed name
#   test-control-app        the test apps run outside a test run, as `nix
#                           run` runs a derivation: the network binary with
#                           a filter, and the env binary against a checkout
#                           at /build/checkout, in a private working
#                           directory removed on exit, twice at once
#   test-control-repo-apps  repo.apps: every test app of every build
#                           variant (a disabled run's and a `checks =
#                           false` variant's too), named as its test run's
#                           check, in the flake app shape; two of them run
#   runner                  test runs start the binary through the runner;
#                           doctests pass it as --test-runtool(-arg)
#   nextest                 `testRunners.nextest` over the nextest
#                           fixture: retries, a per-test slow-timeout that
#                           terminates a hung attempt, a default filter
#                           naming another package, junit, package env from
#                           the synthesized metadata; no config file; an
#                           override on `package(nx) and binary(flaky)`
#                           applies to that binary only, and one on
#                           `rdeps(other)` to `nx` and not to `solo`
#   nextest-repo            the same through the module options, with the
#                           workspace's .config/nextest.toml found by default
#   dylib-rule              testRuns.dylibJq over hand-written
#                           directives.json files: a test process gets the
#                           paths each run classified as inside its own
#                           `out` or an upstream (`DEP_*`) run's `out`, the
#                           rule compiles, runs and doctests use; files
#                           without `inBuildDir` read as `inOutDir`; a value
#                           kept by one run survives another run's
#                           unclassified copy; sorted by path component and
#                           deduplicated, kind prefix stripped
#   test-threads            over the `test-threads` fixture: the `one`
#                           test, which fails unless RUST_TEST_THREADS is
#                           1, passes with it set through `test.env`,
#                           `test.binaries.<bin>.env` and the project's
#                           `[env]`, with libtest and with nextest;
#                           without a setting, RUST_TEST_THREADS and
#                           nextest's thread count are NIX_BUILD_CORES; a
#                           nextest profile's `test-threads` and
#                           NEXTEST_TEST_THREADS win over that default
#   post-run                a run's `$out` is empty by default; the
#                           package's `test.postRun` and the binary's
#                           run in that order after a passing run and see
#                           `$log`; the doctest run gets the package's
#                           snippet
#   home                    over the `test-home` fixture: a test and a
#                           doctest that write under $HOME and the user
#                           cache directory pass with no setting, in a
#                           fresh, empty home in $TMPDIR with
#                           XDG_CACHE_HOME unset; without the `home` entry
#                           of `test.preRun` the run fails, and with
#                           `test.doctest.env.HOME =
#                           "/homeless-shelter"` the doctest fails
#   test-wrapper            over the `test-wrapper` fixture, whose tests
#                           find the repository from current_exe():
#                           with wrappers.cargoTargetLayout from
#                           memberDefaults, the unit and integration tests
#                           pass (the latter also in its private working
#                           directory for CARGO_TARGET_TMPDIR), and so does
#                           its test app, which leaves nothing behind; the
#                           bin CARGO_BIN_EXE_locate-tool names, in env!
#                           and at run time alike, is a real file in
#                           target/debug beside the test's deps, whose
#                           parent's parent is a writable target directory;
#                           the wrapper's extraFiles are in the layout (a
#                           product's bin copied into target/debug, a file
#                           inside the view's crates/locate, a directory),
#                           and keys outside it are evaluation errors;
#                           under nextest too; under a runner, the runner
#                           starts the moved binary; with the wrapper on
#                           one binary only (`test.binaries.<key>`), the
#                           other fails
#   signal-forwarding       cargoTargetLayout and a test app with a private
#                           working directory, which wait for the binary:
#                           INT or TERM sent to them reaches it, they exit
#                           with its status and remove their directory
#   test-closure            over the `test-closure` fixture: a test run and
#                           a doctest depend on no build-script run outside
#                           their closure (`quiet`'s on nothing of
#                           `greeter`); `greeter`'s test starts its bin,
#                           which loads the shared library its build script
#                           built, and passes
#   test-binary-keys        `test.binaries` keys: unknown ones (in
#                           `packages.<name>`, its `target.<triple>` and
#                           `variant.<v>` layers and `memberDefaults`)
#                           fail evaluation with a
#                           message naming the valid keys; a key for the
#                           required-features test, which only one variant
#                           builds, is accepted and reaches that run
#   doctest-settings        over the `doctest-off` fixture:
#                           `memberDefaults.test.doctest.enable = false`
#                           leaves the failing doctest out of repo.checks
#                           (`all` builds) with the check groups unchanged,
#                           and `doctests.<pkg>` stays; a package's `true`
#                           wins over it, and its doctest `args`, `env` and
#                           `postRun` reach its doctest run;
#                           `test.doctest.wrapper` and `.runner` (in a
#                           function module too) are assertion errors
#                           naming their file, the package's `test.wrapper`
#                           is not
#   binary-enable          over the same fixture:
#                           `memberDefaults.test.binaries.smoke.enable =
#                           false` with `true` for `checked`: only
#                           checked's smoke run is in repo.checks, and
#                           both runs stay buildable; with `lib.mkForce
#                           false` in memberDefaults (smoke and doctest),
#                           checked's `true` loses
#
# `workspaces` exposes the mkWorkspace results for debugging; `repos` the
# mkRepository results that tests/dynamic builds in both modes.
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
  # Modules added to `repos` (tests/dynamic sets `mode`).
  extraModules ? [ ],
}:
let
  inherit (pkgs) lib;
  mkWorkspace = import ../lib/workspace.nix { inherit lib breakbulk; };
  fixtures = ../fixtures;
  tools = breakbulk.mkTools pkgs;

  mk =
    fixture: args:
    mkWorkspace pkgs (
      {
        root = fixtures + "/${fixture}";
        inherit tools;
        name = fixture;
      }
      // args
    );

  readPlan =
    ws: kind:
    builtins.fromJSON (
      builtins.unsafeDiscardStringContext (builtins.readFile "${ws.plans.${kind}}/plan.json")
    );

  # --- doctests -------------------------------------------------------------

  # A run's raw output in `$out/log`, which is otherwise empty.
  keepLogRun = ''cp "$log" "$out/log"'';

  # The checks below read the runs' output, so they keep it.
  keepLog =
    names:
    lib.genAttrs names (_: {
      test.postRun = keepLogRun;
    });

  # No `postRun`: a doctest's output holds its log without one.
  doctestsWs = mk "doctests" { };

  # Plain `cargo test` over the same sources (which have no other tests).
  cargoDoctests =
    pkgs.runCommandCC "doctests-cargo-test"
      {
        nativeBuildInputs = [
          pkgs.cargo
          pkgs.rustc
        ];
      }
      ''
        export CARGO_HOME=$TMPDIR/cargo-home
        cp -r --no-preserve=mode ${fixtures + "/doctests"} ws
        cd ws
        cargo test --offline --frozen --workspace 2>&1 | tee $TMPDIR/log
        mkdir -p $out
        cp $TMPDIR/log $out/log
      '';

  doctests =
    let
      d = doctestsWs.doctests;
    in
    assert lib.assertMsg (
      lib.attrNames d == [
        "dd"
        "e2024"
        "helper"
      ]
    ) "doctests: expected one doctest derivation per library, got ${toString (lib.attrNames d)}";
    pkgs.runCommand "test-runs-doctests"
      {
        logs = map (p: "${d.${p}}/log") (lib.attrNames d);
        ref = cargoDoctests;
      }
      ''
        lines() { grep -hE '^test .* \.\.\. ' "$@" | sort; }
        lines $logs > got
        lines $ref/log > want
        echo "breakbulk:"; cat got
        diff -u want got
        grep -q 'dd/src/lib.rs - (line 3) ... ok' got            # dev-dependency
        grep -q 'checked_half (line 36) ... ok' got               # should_panic
        grep -q 'double (line 19) - compile fail ... ok' got
        grep -q 'double (line 14) ... ok' got                     # rustc-env
        grep -q 'cfg_on (line 46) ... ok' got                     # rustc-cfg
        grep -q 'e2024/src/lib.rs - inc (line 18) - should panic ... ok' got
        [ "$(grep -c '^test e2024' got)" = 4 ]
        mkdir -p $out
        cp got $out/
      '';

  # --- doctest-false -----------------------------------------------------------

  doctestFalseWs = mk "doctest-false" {
    packages = keepLog [
      "d"
      "pmt"
    ];
  };

  # The planner run directly on the `doctest-false` fixture for another
  # target than the host: `pmt`'s tests run for the host, through the
  # host's runner.
  doctestFalseCross =
    let
      target =
        if pkgs.stdenv.hostPlatform.isAarch64 then
          "x86_64-unknown-linux-gnu"
        else
          "aarch64-unknown-linux-gnu";
    in
    pkgs.runCommand "doctest-false-plan-${target}" { } ''
      sk=$NIX_BUILD_TOP/skeleton
      cp -r --no-preserve=mode ${fixtures + "/doctest-false"} $sk
      mkdir -p $out
      ${tools.breakbulk-plan}/bin/breakbulk-plan \
        --cargo ${pkgs.cargo}/bin/cargo --rustc ${pkgs.rustc}/bin/rustc \
        --rustdoc ${pkgs.rustc}/bin/rustdoc --shim ${tools.breakbulk-shim}/bin/breakbulk-shim \
        --skeleton $sk --canonical-root /build/skeleton \
        --dylib-path-var LD_LIBRARY_PATH --dylib-path-sep : \
        --kind test --cargo-arg test --target ${target} --profile dev \
        --scratch $NIX_BUILD_TOP/scratch \
        --capabilities ${
          breakbulk.toolchainFacts.capabilitiesFile
            (breakbulk.toolchainFacts.of {
              inherit pkgs;
              inherit (pkgs) rustc cargo;
            }).capabilities
        } \
        --forbid $NIX_BUILD_TOP --forbid $HOME \
        --out $out/plan.json
    '';

  # Doctests as plain `cargo test` selects them: `pm` (`doctest = false`,
  # its doctest does not compile) gets none, so nothing builds `d` for the
  # host, and the doctests' `-L` list names `d`'s target run only, as
  # Cargo's does. `pmt`'s test and doctest run for the host and pass. The
  # same for a cross target, where the host's runner differs from the
  # target's.
  doctestFalse =
    let
      plan = readPlan doctestFalseWs "test";
      cross = builtins.fromJSON (
        builtins.unsafeDiscardStringContext (builtins.readFile "${doctestFalseCross}/plan.json")
      );
      runsOf = p: lib.attrNames (lib.filterAttrs (_: u: u.kind == "run") p.units);
      doctestsOf = p: lib.filterAttrs (_: u: u.kind == "doctest") p.units;
      searchPathsOf =
        p:
        lib.mapAttrs (
          _: d: lib.concatMap (a: a.searchPathsOf or [ ]) (lib.filter builtins.isAttrs d.args)
        ) (doctestsOf p);
      checks = p: {
        "doctests of d and pmt only" =
          lib.attrNames (doctestsOf p) == [
            "d-d"
            "d-pmt"
          ];
        "one run of d, for the target" =
          map (r: p.units.${r}.platform) (runsOf p) == [ "target" ]
          && lib.hasPrefix "r-d-" (lib.head (runsOf p));
        "every doctest's search paths are that run's" = lib.all (v: v == runsOf p) (
          lib.attrValues (searchPathsOf p)
        );
        "no runtool in a doctest" = lib.all (
          d: !lib.any (a: a == "--test-runtool" || a == "--test-runtool-arg") d.args
        ) (lib.attrValues (doctestsOf p));
      };
      failed =
        lib.attrNames (lib.filterAttrs (_: ok: !ok) (checks plan))
        ++ map (n: "cross: ${n}") (lib.attrNames (lib.filterAttrs (_: ok: !ok) (checks cross)));
    in
    assert lib.assertMsg (failed == [ ]) "doctest-false: ${lib.concatStringsSep ", " failed}";
    assert lib.assertMsg (
      lib.attrNames doctestFalseWs.doctests == [
        "d"
        "pmt"
      ]
    ) "doctest-false: doctest derivations ${toString (lib.attrNames doctestFalseWs.doctests)}";
    pkgs.runCommand "test-runs-doctest-false"
      {
        d = doctestFalseWs.doctests.d;
        pmt = doctestFalseWs.doctests.pmt;
        pmtTest = doctestFalseWs.testRuns.pmt."lib/pmt";
      }
      ''
        grep -q 'd/src/lib.rs - double (line 3) ... ok' $d/log
        grep -q 'pmt/src/lib.rs - (line 3) ... ok' $pmt/log
        grep -q 'test tests::host_test ... ok' $pmtTest/log
        mkdir -p $out
      '';

  # --- test-control -----------------------------------------------------------

  ctlTest = {
    postRun = keepLogRun;
    env.CTL_EXPECT_NIX = "1";
    # A function of the test machine's package set.
    path = p: [ p.hello ];
    binaries.net.args = [
      "--skip"
      "needs_network"
    ];
  };
  ctl = mk "test-control" { packages.ctl.test = ctlTest; };

  testControl =
    let
      r = ctl.testRuns.ctl;
      stub = r.needs_feat;
    in
    assert lib.assertMsg (
      lib.attrNames r == [
        "bin/ctl"
        "bin_exe"
        "env"
        "ignored"
        "lib/ctl"
        "needs_feat"
        "net"
      ]
    ) "test-control: unexpected test binaries ${toString (lib.attrNames r)}";
    assert lib.assertMsg (
      lib.attrNames ctl.checks == [
        "doctest/ctl"
        "test/ctl/bin/ctl"
        "test/ctl/bin_exe"
        "test/ctl/env"
        "test/ctl/ignored"
        "test/ctl/lib/ctl"
        "test/ctl/needs_feat"
        "test/ctl/net"
      ]
    ) "test-control: unexpected checks ${toString (lib.attrNames ctl.checks)}";
    pkgs.runCommand "test-runs-test-control"
      {
        lib_ = r."lib/ctl";
        net = r.net;
        envRun = r.env;
        envBin = r.env.passthru.binary;
        ignored = r.ignored;
        binExe = r.bin_exe;
        bin = r."bin/ctl";
        inherit stub;
        doctest = ctl.doctests.ctl;
      }
      ''
        grep -q 'test tests::answer_is_42 ... ok' $lib_/log
        grep -q 'test tests::ignored_unit ... ignored' $lib_/log
        grep -q 'test offline_ok ... ok' $net/log
        ! grep -q needs_network $net/log
        grep -q 'test result: ok. 1 passed; 0 failed; 0 ignored; 0 measured; 1 filtered out' $net/log
        grep -q 'test slow ... ignored, slow' $ignored/log
        for t in runtime_env dylib_path_has_only_out_dir_search_paths target_tmpdir_is_writable target_tmpdir_can_be_created test_config; do
          grep -q "test $t ... ok" $envRun/log
        done
        # CARGO_TARGET_TMPDIR is relative: a copy of the binary run by hand
        # elsewhere makes it under its working directory.
        mkdir scratch
        cp $envBin/* scratch/
        (cd scratch && ./env-* --exact target_tmpdir_can_be_created)
        [ -f scratch/target/tmp/created ]
        grep -q 'test runs_the_bin ... ok' $binExe/log
        grep -q 'test bin_exe_at_run_time ... ok' $binExe/log
        grep -q 'test bin_has_its_cargo_name ... ok' $binExe/log
        grep -q 'running 0 tests' $bin/log
        grep -q '`needs_feat` was skipped: not built by Cargo' $stub
        grep -q 'running 0 tests' $doctest/log
        mkdir -p $out
      '';

  # The env binary's dylib-path test with the stable inputs that
  # content-addressed test runs use (testRuns.runInfo `stable`), built
  # input-addressed as stock Nix cannot build CA: the build script's
  # library directory is on the path as a copy, which the test accepts.
  testControlStableDylibs =
    let
      root = ctl.testRuns.ctl.env.passthru.root;
      stable = breakbulk.testRuns.runInfo {
        inherit pkgs;
        name = "test-control-test-spec";
        inherit (root.breakbulkRoot) wrapper;
        dylibPath = {
          var = "LD_LIBRARY_PATH";
          sep = ":";
        };
        stable = true;
      };
    in
    pkgs.runCommand "test-runs-test-control-stable-dylibs"
      {
        spec = stable.out;
        specDylibs = stable.dylibs;
      }
      ''
        info=$spec/breakbulk-root.json
        ${breakbulk.testRuns.envScript {
          jq = "${pkgs.jq}/bin/jq";
          extra = [ ];
          stable = true;
          dylibPath = {
            var = "LD_LIBRARY_PATH";
            sep = ":";
          };
        }}
        case :$LD_LIBRARY_PATH: in
          *:$specDylibs/dylib/*) ;;
          *) echo "no stable copy on $LD_LIBRARY_PATH" >&2; exit 1 ;;
        esac
        files=(${root}/*)
        cd "$CARGO_MANIFEST_DIR"
        "''${files[0]}" --exact dylib_path_has_only_out_dir_search_paths | tee $TMPDIR/log
        grep -q 'test dylib_path_has_only_out_dir_search_paths ... ok' $TMPDIR/log
        mkdir -p $out
        cp $TMPDIR/log $out/
      '';

  # `--include-ignored` in test.args reaches every binary of the package.
  ctlIgnored = mk "test-control" {
    packages.ctl.test = ctlTest // {
      args = [ "--include-ignored" ];
    };
  };
  testControlIncludeIgnored =
    pkgs.runCommand "test-runs-test-control-include-ignored"
      {
        ignored = ctlIgnored.testRuns.ctl.ignored;
        lib_ = ctlIgnored.testRuns.ctl."lib/ctl";
      }
      ''
        grep -q 'test slow ... ok' $ignored/log
        grep -q 'test tests::ignored_unit ... ok' $lib_/log
        mkdir -p $out
      '';

  # A changed skip list for `net` changes that run's derivation only.
  ctlSkip = mk "test-control" {
    packages.ctl.test = ctlTest // {
      binaries.net.args = [
        "--skip"
        "needs_network"
        "--skip"
        "nothing_else"
      ];
    };
  };
  testControlSkipList =
    let
      drvs = ws: lib.mapAttrs (_: d: d.drvPath) ws.checks;
      a = drvs ctl;
      b = drvs ctlSkip;
      changed = lib.attrNames (lib.filterAttrs (n: p: b.${n} != p) a);
      unitsSame =
        lib.mapAttrs (_: d: d.drvPath) ctl.units.test == lib.mapAttrs (_: d: d.drvPath) ctlSkip.units.test;
    in
    assert lib.assertMsg (lib.attrNames a == lib.attrNames b) "skip list: check sets differ";
    assert lib.assertMsg (
      changed == [
        "test/ctl/net"
      ]
    ) "skip list: expected only test/ctl/net to change, changed: ${toString changed}";
    assert lib.assertMsg unitsSame "skip list: unit derivations changed";
    pkgs.runCommand "test-runs-test-control-skip-list" { } ''
      echo "changed: ${toString changed}" > $out
    '';

  # CARGO_BIN_EXE_ctl names the bin unit of the test plan, which is the
  # plain `ctl` bin (no --test), and that unit's file runs. The unit
  # stores each bin under Cargo's uplifted name, without rustc's hash:
  # `ctl-extra` (crate name `ctl_extra`) sees that name as argv[0] and as
  # current_exe().
  testControlBinExe =
    let
      plan = readPlan ctl "test";
      itRoot = lib.findFirst (r: r.kind == "test" && r.target == "bin_exe") null plan.roots;
      it = plan.units.${itRoot.unit};
      ref = it.env.CARGO_BIN_EXE_ctl;
      piece = lib.head ref;
      binUnit = plan.units.${piece.out};
      isPlainBin =
        binUnit.kind == "compile"
        && binUnit.crate.name == "ctl"
        && binUnit.crate.types == [ "bin" ]
        && !(lib.elem "--test" binUnit.args)
        && piece.output == "bin"
        && lib.length ref == 1;
      binDrv = ctl.units.test.${piece.out};
      buildBin = ctl.rootUnits.build."ctl/bin/ctl";
      extra = lib.head it.env."CARGO_BIN_EXE_ctl-extra";
      extraUnit = plan.units.${extra.out};
      names = [
        piece.file
        extra.file
        (lib.head binUnit.outputs.bin)
        (lib.head extraUnit.outputs.bin)
      ];
      # The test harness keeps rustc's hashed name, as under Cargo.
      harness = lib.head it.outputs.bin;
    in
    assert lib.assertMsg isPlainBin
      "CARGO_BIN_EXE_ctl does not name the plain ctl bin unit: ${builtins.toJSON ref}";
    assert lib.assertMsg (
      names == [
        "ctl"
        "ctl-extra"
        "ctl"
        "ctl-extra"
      ]
      && lib.attrNames (extraUnit.uplifted or { }) == [ "ctl-extra" ]
      && lib.hasPrefix "ctl_extra-" extraUnit.uplifted.ctl-extra
      && lib.hasPrefix "ctl-" (binUnit.uplifted.ctl or "")
    ) "the bin units do not store their files under Cargo's uplifted names: ${builtins.toJSON names}";
    assert lib.assertMsg (
      lib.hasPrefix "bin_exe-" harness && !(it ? uplifted)
    ) "the test harness is not under rustc's name: ${harness}";
    pkgs.runCommand "test-runs-test-control-bin-exe"
      {
        bin = "${binDrv.out}/${piece.file}";
        extra = "${ctl.units.test.${extra.out}.out}/${extra.file}";
        sameAsBuildPlan = lib.boolToString (binDrv.drvPath == buildBin.drvPath);
      }
      ''
        [ "$($bin)" = "ctl says hi 42" ]
        # argv[0] and current_exe(), as the unit's file name.
        [ "$($extra)" = "$(printf 'ctl-extra\nctl-extra')" ]
        echo "the test plan's ctl bin unit is the build plan's: $sameAsBuildPlan" | tee $out
      '';

  # Test apps run outside the sandbox; here they run inside a check to
  # test their setup: the network binary with the skipped test filtered
  # out, and the env binary against a checkout of the fixture.
  # A function of the run in `test.env` gets the checkout's workspace
  # directory (the fixture is its own workspace, at the checkout's root).
  # The network binary's `appArgs` skip its network test, so its app
  # passes without arguments.
  ctlCheckout = mk "test-control" {
    packages.ctl.test = ctlTest // {
      env = ctlTest.env // {
        CTL_ROOT = run: "${run.workspaceRoot}/root";
      };
      binaries.net = ctlTest.binaries.net // {
        appArgs = [
          "--skip"
          "needs_network"
        ];
      };
    };
    checkout = "/build/checkout/";
  };
  # The program `nix run` runs for a derivation (src/nix/app.cc: `outPath`,
  # `/bin/`, `meta.mainProgram`); a check cannot call `nix run` itself.
  nixRunProgram =
    drv:
    assert lib.assertMsg (lib.isDerivation drv) "a test app is not a derivation";
    "${drv.outPath}/bin/${drv.meta.mainProgram}";
  testControlApp =
    pkgs.runCommand "test-runs-test-control-app"
      {
        net = nixRunProgram ctl.testApps.ctl.net;
        envApp = nixRunProgram ctlCheckout.testApps.ctl.env;
        netAppArgs = nixRunProgram ctlCheckout.testApps.ctl.net;
      }
      ''
        $net --skip needs_network | tee net.log
        grep -q 'test offline_ok ... ok' net.log
        cp -r --no-preserve=mode ${fixtures + "/test-control"} /build/checkout
        $netAppArgs | tee net-app-args.log
        grep -q 'test offline_ok ... ok' net-app-args.log
        ! grep -q needs_network net-app-args.log
        export CTL_EXPECT_NIX=1 NIX_BUILD_CORES=$NIX_BUILD_CORES RUST_TEST_THREADS=$NIX_BUILD_CORES
        $envApp --show-output | tee env.log
        grep -q 'CARGO_MANIFEST_DIR=/build/checkout$' env.log
        grep -qF 'CTL_ROOT=/build/checkout/root' $envApp
        # The binary uses CARGO_TARGET_TMPDIR: a private working directory of
        # links to the checkout's package directory, removed on exit. Two
        # runs at once each get their own.
        grep -q 'cwd=/build/breakbulk-run\.' env.log
        grep -q 'test result: ok. 5 passed' env.log
        $envApp --exact target_tmpdir_is_writable > a.log &
        $envApp --exact target_tmpdir_is_writable > b.log &
        wait %1
        wait %2
        grep -q 'test target_tmpdir_is_writable ... ok' a.log
        grep -q 'test target_tmpdir_is_writable ... ok' b.log
        if [ -n "$(find /build -maxdepth 1 -name 'breakbulk-run.*')" ]; then
          echo "a test app left its working directory behind" >&2
          exit 1
        fi
        mkdir -p $out
        cp net.log env.log $out/
      '';

  # repo.apps over the same fixture through mkRepository: every test app
  # of every build variant, named as its test run's check, a disabled run's
  # and a `checks.tests = false` variant's included; each in the flake app shape,
  # its program the one `nix run` runs for the variant's test app.
  ctlRepo = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixtures + "/test-control";
    modules = [
      {
        workspaces.main = {
          path = ".";
          variants.default.profile = "dev";
          variants.unchecked = {
            profile = "dev";
            checks = {
              products = false;
              tests = false;
            };
          };
        };
        packages.ctl.test = ctlTest // {
          binaries = ctlTest.binaries // {
            ignored.enable = false;
          };
        };
      }
    ];
  };
  testControlRepoApps =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      apps = ctlRepo.apps;
      tests = [
        "bin/ctl"
        "bin_exe"
        "env"
        "ignored"
        "lib/ctl"
        "needs_feat"
        "net"
      ];
      want = lib.concatMap (p: map (t: "main/${native}/${p}ctl/test/${t}") tests) [
        ""
        "variant-unchecked/"
      ];
      checkNames = lib.attrNames (
        lib.filterAttrs (n: c: lib.hasInfix "/test/" n && !(c.breakbulkCheckGroup or false)) ctlRepo.checks
      );
      discard = builtins.unsafeDiscardStringContext;
      net = apps."main/${native}/ctl/test/net";
      variantNet = ctlRepo.workspaces.main.target.${native}.variants.default.testApps.ctl.net;
    in
    assert lib.assertMsg (
      lib.attrNames apps == lib.sort lib.lessThan want
    ) "test-control-repo-apps: apps ${toString (lib.attrNames apps)}";
    assert lib.assertMsg (
      checkNames == [
        "main/${native}/ctl/test/bin/ctl"
        "main/${native}/ctl/test/bin_exe"
        "main/${native}/ctl/test/env"
        "main/${native}/ctl/test/lib/ctl"
        "main/${native}/ctl/test/needs_feat"
        "main/${native}/ctl/test/net"
      ]
    ) "test-control-repo-apps: test-run checks ${toString checkNames}";
    assert lib.assertMsg (lib.all (
      a: a.type == "app" && lib.isString a.program && lib.isString a.meta.description
    ) (lib.attrValues apps)) "test-control-repo-apps: an app is not in the flake app shape";
    assert lib.assertMsg (
      discard net.program == discard (nixRunProgram variantNet)
    ) "test-control-repo-apps: ${net.program} is not the variant's test app";
    pkgs.runCommand "test-runs-test-control-repo-apps"
      {
        net = net.program;
        ignored = apps."main/${native}/variant-unchecked/ctl/test/ignored".program;
      }
      ''
        $net --skip needs_network | tee net.log
        grep -q 'test offline_ok ... ok' net.log
        $ignored | tee ignored.log
        grep -q 'test slow ... ignored, slow' ignored.log
        mkdir -p $out
        cp net.log ignored.log $out/
      '';

  # A runner that announces itself, then runs the program. Test runs start
  # the binary through it. rustdoc gets it as --test-runtool and shows a
  # doctest's output only when it fails, so the doctest is run by hand
  # (as build-script-signal in tests/plan does) with a runner that
  # announces itself and fails.
  runner = pkgs.writeShellScript "announcing-runner" ''
    echo "runner: $(basename "$1")" >&2
    exec "$@"
  '';
  failingRunner = pkgs.writeShellScript "failing-runner" ''
    echo "failing runner: $*" >&2
    exit 3
  '';
  ctlRunner = mk "test-control" {
    packages.ctl.test = ctlTest;
    runner = [ runner ];
  };
  testRunner =
    pkgs.runCommand "test-runs-runner"
      {
        quick = ctlRunner.testRuns.ctl.ignored;
        unit = doctestsWs.doctestDrvs.helper.drvAttrs.BREAKBULK_UNIT;
        testRunner = builtins.toJSON {
          target = [
            "${failingRunner}"
            "--flag"
          ];
        };
        nativeBuildInputs = [ pkgs.jq ];
      }
      ''
        grep -q '^runner: ignored-' $quick/log
        grep -q 'test quick ... ok' $quick/log
        result=$out
        unit=$(jq -c --arg r "$testRunner" '.test.runners = $r' <<< "$unit")
        if BREAKBULK_UNIT="$unit" out=$TMPDIR/o \
            ${tools.breakbulk-doctest}/bin/breakbulk-doctest 2> err; then
          cat err
          echo "the doctest succeeded under a failing runner" >&2
          exit 1
        fi
        cat err
        grep -q -- '--test-runtool ${failingRunner} --test-runtool-arg --flag' err
        grep -q 'failing runner: --flag /' err
        grep -q 'triple (line 3) ... FAILED' err
        grep -q 'error: doctests of `helper` failed' err
        mkdir -p $result
        cp err $result/
      '';
  # --- nextest -------------------------------------------------------------

  # nextest's store (the `ci` profile's junit) reaches `$out` through
  # `test.postRun`.
  keepJunit = {
    postRun = ''
      ${keepLogRun}
      cp -r "$TMPDIR/nextest-ws/target/nextest" "$out/nextest"
    '';
  };
  nxWs = mk "nextest" {
    packages.nx.test = keepJunit // {
      runner = breakbulk.testRunners.nextest {
        profile = "ci";
        configFile = fixtures + "/nextest/.config/nextest.toml";
      };
      env.NX_FROM_TEST_ENV = "yes";
      env.NX_EXPECT_NIX = "1";
    };
    packages.other.test = {
      postRun = keepLogRun;
      runner = breakbulk.testRunners.nextest { };
    };
    packages.solo.test = keepJunit // {
      runner = breakbulk.testRunners.nextest {
        profile = "ci";
        configFile = fixtures + "/nextest/.config/nextest.toml";
      };
    };
  };

  nextest =
    let
      r = nxWs.testRuns;
    in
    assert lib.assertMsg (
      lib.attrNames r.nx == [
        "flaky"
        "lib/nx"
      ]
    ) "nextest: unexpected test binaries ${toString (lib.attrNames r.nx)}";
    pkgs.runCommand "test-runs-nextest"
      {
        flaky = r.nx.flaky;
        nxLib = r.nx."lib/nx";
        other = r.other."lib/other";
        solo = r.solo."lib/solo";
      }
      ''
        cat $flaky/log
        # Retries: the flaky test failed once and passed on the second try.
        grep -E 'TRY 2 PASS .*nx::flaky flaky_once' $flaky/log
        # slow-timeout terminate-after (a per-test override) killed the hung
        # first attempt; the retry passed.
        grep -E 'TRY 1 TMT .*nx::flaky hangs_once' $flaky/log
        grep -E 'TRY 2 PASS .*nx::flaky hangs_once' $flaky/log
        # The profile's default filter (naming the other package) left a
        # test out.
        grep -q '1 test skipped via profile.ci.default-filter' $flaky/log
        ! grep -q 'excluded_always_fails' $flaky/log
        # Package env from the synthesized metadata, test.env, the profile.
        grep -E 'PASS .*nx::flaky runtime_env' $flaky/log
        # junit from the profile's config, put in the output by postRun.
        grep -q 'testsuite name="nx::flaky"' $flaky/nextest/ci/junit.xml
        grep -E 'PASS .*nx unit_ok|PASS .*nx tests::unit_ok' $nxLib/log
        # No configuration file: nextest's defaults.
        grep -E 'PASS .*other tests::adds' $other/log
        # `package(nx) and binary(flaky)`: success output shown for the
        # flaky binary's tests, not for the library's.
        grep -q nx-runtime-env-success-output $flaky/log
        ! grep -q nx-unit-success-output $nxLib/log
        # `rdeps(other)`: success output kept in junit for nx, which
        # depends on other, and not for solo.
        grep -q nx-unit-success-output $nxLib/nextest/ci/junit.xml
        grep -E 'PASS .*solo tests::solo_ok' $solo/log
        grep -q 'testsuite name="solo"' $solo/nextest/ci/junit.xml
        ! grep -q solo-success-output $solo/nextest/ci/junit.xml
        mkdir -p $out
        cp $flaky/log $out/
      '';

  # The same through the module options: `test.runner` with a profile,
  # and the configuration file found at the workspace's
  # `.config/nextest.toml`.
  nxRepo = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixtures + "/nextest";
    modules = [
      {
        workspaces.main = {
          variants.default.profile = "dev";
          memberDefaults.test.postRun = keepLogRun;
        };
        packages.nx.test.runner = breakbulk.testRunners.nextest { profile = "ci"; };
      }
    ];
  };
  nextestRepo =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      r = nxRepo.workspaces.main.target.${native}.variants.default.testRuns;
    in
    pkgs.runCommand "test-runs-nextest-repo"
      {
        flaky = r.nx.flaky;
        other = r.other."lib/other";
      }
      ''
        grep -q 'nextest profile: ci' $flaky/log
        grep -q '1 test skipped via profile.ci.default-filter' $flaky/log
        grep -E 'TRY 2 PASS .*nx::flaky flaky_once' $flaky/log
        # `other` keeps libtest.
        grep -q 'test result: ok. 1 passed' $other/log
        ! grep -q 'Nextest run ID' $other/log
        mkdir -p $out
      '';

  # Two runs' directives.json, as breakbulk-unit writes them.
  dylibRule =
    let
      a = pkgs.writeText "a-directives.json" (
        builtins.toJSON {
          libraryPaths = [
            {
              value = "native=/s/a-out/lib";
              inOutDir = true;
              inBuildDir = true;
            }
            # Inside b's `out`, which a received through `DEP_B_ROOT`.
            {
              value = "/s/b-out/shared";
              inOutDir = false;
              inBuildDir = true;
            }
            # Outside every `out`: inBuildDir is not written when false.
            {
              value = "native=/usr/lib";
              inOutDir = false;
            }
            # Inside b's `out` without a DEP_* route: not kept.
            {
              value = "/s/b-out/other";
              inOutDir = false;
            }
          ];
        }
      );
      # Written before inBuildDir existed.
      b = pkgs.writeText "b-directives.json" (
        builtins.toJSON {
          libraryPaths = [
            {
              value = "/s/b-out/shared";
              inOutDir = true;
            }
            {
              value = "all=/s/b-out/a";
              inOutDir = true;
            }
          ];
        }
      );
    in
    pkgs.runCommand "test-runs-dylib-rule" { nativeBuildInputs = [ pkgs.jq ]; } ''
      got=$(jq -rn ${lib.escapeShellArg breakbulk.testRuns.dylibJq} ${a} ${b})
      # Sorted as PathBuf: the root before `all=`, before `native=`.
      want=/s/b-out/shared:/s/b-out/a:/s/a-out/lib
      if [ "$got" != "$want" ]; then
        echo "dylib-rule: got $got, want $want" >&2
        exit 1
      fi
      mkdir -p $out
    '';

  # The same settings as the workspace's default, with one
  # package overriding it back to libtest.
  nxWsRepo = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixtures + "/nextest";
    modules = [
      {
        workspaces.main = {
          variants.default.profile = "dev";
          memberDefaults.test = {
            runner = breakbulk.testRunners.nextest { profile = "ci"; };
            postRun = keepLogRun;
          };
        };
        packages.other.test.runner = breakbulk.testRunners.direct;
      }
    ];
  };
  nextestWorkspaceDefault =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      r = nxWsRepo.workspaces.main.target.${native}.variants.default.testRuns;
    in
    pkgs.runCommand "test-runs-nextest-workspace-default"
      {
        flaky = r.nx.flaky;
        other = r.other."lib/other";
      }
      ''
        grep -q 'nextest profile: ci' $flaky/log
        grep -E 'TRY 2 PASS .*nx::flaky flaky_once' $flaky/log
        grep -q 'test result: ok. 1 passed' $other/log
        ! grep -q 'Nextest run ID' $other/log
        mkdir -p $out
      '';

  # --- test threads --------------------------------------------------------

  # One workspace per way of setting the thread count. Every test run of
  # every workspace must pass: `one` asserts 1 everywhere, the others
  # assert only where their marker is set.
  testThreadsRepo =
    let
      ws = path: test: {
        inherit path;
        variants.default.profile = "dev";
        memberDefaults.test = test // {
          postRun = keepLogRun;
        };
      };
      nx = test: test // { runner = breakbulk.testRunners.nextest { }; };
      oneThread.RUST_TEST_THREADS = "1";
      binary = {
        binaries.one.env = oneThread;
        binaries.cores.env.TT_EXPECT_DEFAULT = "1";
      };
    in
    breakbulk.mkRepository {
      inherit pkgs tools;
      root = fixtures + "/test-threads";
      modules = [
        {
          workspaces = {
            env = ws "plain" { env = oneThread; };
            binary = ws "plain" binary;
            config = ws "env-config" { };
            nextest-env = ws "plain" (nx {
              env = oneThread;
            });
            nextest-binary = ws "plain" (
              nx (
                lib.recursiveUpdate binary {
                  binaries.nextest_one.env = {
                    NEXTEST_TEST_THREADS = "1";
                    TT_EXPECT_NEXTEST_ONE = "1";
                  };
                }
              )
            );
            nextest-config = ws "env-config" (nx { });
            nextest-profile = ws "plain" {
              env = oneThread;
              binaries.nextest_one.env.TT_EXPECT_NEXTEST_ONE = "1";
              runner = breakbulk.testRunners.nextest {
                configFile = pkgs.writeText "nextest.toml" ''
                  [profile.default]
                  test-threads = 1
                '';
              };
            };
          };
        }
      ]
      ++ extraModules;
    };
  testThreads =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      runs = lib.concatMapAttrs (
        w: v:
        lib.mapAttrs' (n: d: lib.nameValuePair (lib.replaceStrings [ "-" ] [ "_" ] "${w}_${n}") d) (
          removeAttrs v.target.${native}.variants.default.testRuns.tt [ "lib/tt" ]
        )
      ) testThreadsRepo.workspaces;
    in
    assert lib.assertMsg (
      lib.attrNames runs == [
        "binary_cores"
        "binary_nextest_one"
        "binary_one"
        "config_one"
        "env_cores"
        "env_nextest_one"
        "env_one"
        "nextest_binary_cores"
        "nextest_binary_nextest_one"
        "nextest_binary_one"
        "nextest_config_one"
        "nextest_env_cores"
        "nextest_env_nextest_one"
        "nextest_env_one"
        "nextest_profile_cores"
        "nextest_profile_nextest_one"
        "nextest_profile_one"
      ]
    ) "test-threads: unexpected test runs ${toString (lib.attrNames runs)}";
    pkgs.runCommand "test-runs-test-threads" runs ''
      for r in $env_one $binary_one $config_one; do
        grep -q 'test one_thread ... ok' $r/log
      done
      grep -q 'test default_threads ... ok' $binary_cores/log
      for r in $nextest_env_one $nextest_binary_one $nextest_config_one $nextest_profile_one; do
        grep -E 'PASS .*tt::one one_thread' $r/log
      done
      grep -E 'PASS .*tt::cores default_threads' $nextest_binary_cores/log
      grep -E 'PASS .*tt::nextest_one nextest_one_thread' $nextest_binary_nextest_one/log
      grep -E 'PASS .*tt::nextest_one nextest_one_thread' $nextest_profile_nextest_one/log
      mkdir -p $out
    '';

  # --- post-run --------------------------------------------------------------

  postRunRepo = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixtures + "/test-control";
    modules = [
      {
        workspaces.main.variants.default.profile = "dev";
        packages.ctl.test = lib.recursiveUpdate ctlTest {
          postRun = ''
            grep -q '^test result: ok' "$log"
            echo package >> "$out/order"
          '';
          binaries.env.postRun = ''
            echo binary >> "$out/order"
          '';
        };
      }
      # A second definition, conditional on the version: after the first.
      { packages.ctl = breakbulk.whenVersion "0.1.0" { test.postRun = keepLogRun; }; }
    ];
  };
  postRun =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      t = postRunRepo.workspaces.main.target.${native};
    in
    pkgs.runCommand "test-runs-post-run"
      {
        plain =
          (mk "test-control" { packages.ctl.test = removeAttrs ctlTest [ "postRun" ]; }).testRuns.ctl.env;
        envRun = t.variants.default.testRuns.ctl.env;
        net = t.variants.default.testRuns.ctl.net;
        doctest = t.variants.default.doctests.ctl;
      }
      ''
        # Without postRun, the output is an empty directory.
        [ -z "$(ls -A $plain)" ]
        # Package (both layers' snippets), then binary.
        [ "$(cat $envRun/order)" = "$(printf 'package\nbinary')" ]
        grep -q 'test result: ok' $envRun/log
        [ "$(cat $net/order)" = package ]
        [ "$(cat $doctest/order)" = package ]
        grep -q 'test result: ok' $doctest/log
        mkdir -p $out
      '';

  # --- test wrappers -----------------------------------------------------------

  # The test-wrapper fixture finds the repository from current_exe(), which
  # holds only under wrappers.cargoTargetLayout.
  # Its `extraFiles` test: the product's bin as a helper program, a
  # file inside the source view's `crates/locate`, a directory, the last
  # from the package set the wrapper is called with.
  layout = breakbulk.wrappers.cargoTargetLayout {
    profile = "debug";
    extraFiles = p: {
      "target/debug/extra-tool" = "${testWrapperRepo.workspaces.main.packages.locate}/bin/locate-tool";
      "crates/locate/extra/note.txt" = pkgs.writeText "note.txt" "an extra file\n";
      "third_party/prebuilt" = p.writeTextDir "note.txt" "an extra directory\n";
    };
  };
  # extraFiles keys that are not below the layout's root.
  badExtraFiles =
    map
      (
        k:
        builtins.tryEval ((breakbulk.wrappers.cargoTargetLayout { extraFiles.${k} = "/x"; } pkgs).drvPath)
      )
      [
        "/abs"
        "a/../b"
        "a//b"
        "./a"
      ];
  testWrapperRepo = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixtures + "/test-wrapper";
    modules = [
      {
        workspaces.main.variants.default.profile = "dev";
        workspaces.main.memberDefaults.test = {
          postRun = keepLogRun;
          wrapper = layout;
        };
        packages.locate.test.sourceScope = [ "../../repo-marker.txt" ];
      }
    ]
    ++ extraModules;
  };
  # A runner that prints the path it was given, then runs it.
  pathRunner = pkgs.writeShellScript "path-runner" ''
    echo "runner: $1" >&2
    exec "$@"
  '';
  wrapperWs =
    test:
    mk "test-wrapper" {
      packages.locate.test = {
        postRun = keepLogRun;
        sourceScope = [ "../../repo-marker.txt" ];
      }
      // test;
    };
  testWrapper =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      t = testWrapperRepo.workspaces.main.target.${native};
      withRunner = mk "test-wrapper" {
        packages.locate.test = {
          postRun = keepLogRun;
          sourceScope = [ "../../repo-marker.txt" ];
          wrapper = layout;
        };
        runner = [ pathRunner ];
      };
      nx = wrapperWs {
        runner = breakbulk.testRunners.nextest { };
        wrapper = layout;
      };
      # Only the library's unit tests get the wrapper; the integration
      # test, without it, cannot find the repository.
      perBinary = wrapperWs { binaries."lib/locate".wrapper = layout; };
    in
    assert lib.assertMsg (lib.all (
      r: !r.success
    ) badExtraFiles) "test-wrapper: an extraFiles key outside the layout was accepted";
    pkgs.runCommand "test-runs-test-wrapper"
      {
        lib_ = t.variants.default.testRuns.locate."lib/locate";
        it = t.variants.default.testRuns.locate.locate;
        app = nixRunProgram t.variants.default.testApps.locate.locate;
        runnerRun = withRunner.testRuns.locate.locate;
        nxLib = nx.testRuns.locate."lib/locate";
        nxIt = nx.testRuns.locate.locate;
        perBinaryLib = perBinary.testRuns.locate."lib/locate";
        perBinaryIt = pkgs.testers.testBuildFailure perBinary.testRuns.locate.locate;
      }
      ''
        grep -q 'test tests::finds_the_repository ... ok' $lib_/log
        for t in finds_the_repository_from_current_exe runs_in_the_package_directory bin_exe_is_in_the_target_directory extra_files_are_in_the_layout target_tmpdir_is_writable; do
          grep -q "test $t ... ok" $it/log
          grep -q "PASS .* locate::locate $t" $nxIt/log
        done
        grep -q 'PASS .* tests::finds_the_repository' $nxLib/log
        # The wrapper is outermost: the runner starts the moved binary.
        grep -q '^runner: /build/breakbulk-repo\.[^/]*/target/debug/deps/locate-' $runnerRun/log
        grep -q 'test target_tmpdir_is_writable ... ok' $runnerRun/log
        grep -q 'test tests::finds_the_repository ... ok' $perBinaryLib/log
        grep -q 'test finds_the_repository_from_current_exe ... FAILED' $perBinaryIt/testBuildFailure.log
        grep -q 'test target_tmpdir_is_writable ... ok' $perBinaryIt/testBuildFailure.log
        $app | tee app.log
        grep -q 'test result: ok. 5 passed' app.log
        if [ -n "$(find /build -maxdepth 1 -name 'breakbulk-r*.*')" ]; then
          echo "the test app left a directory behind" >&2
          exit 1
        fi
        mkdir -p $out
      '';

  # Scripts that wait for the test binary instead of `exec`ing it, to
  # remove a directory afterwards: cargoTargetLayout and a test app with a
  # private working directory. INT or TERM sent to the script alone reaches
  # the binary, the script exits with its status, and the directory is
  # gone.
  signalForwarding =
    let
      # Traps both signals (it could not trap one ignored on entry), says
      # it is ready, and waits; "target/tmp" in it gives a test app a
      # private working directory.
      child = pkgs.writeShellScript "signal-child" ''
        # target/tmp
        trap 'echo INT > "$SIG_MARK"; exit 130' INT
        trap 'echo TERM > "$SIG_MARK"; exit 143' TERM
        touch "$SIG_READY"
        while :; do sleep 0.1; done
      '';
      next = pkgs.writeShellScript "signal-next" ''exec "$@"'';
      app = pkgs.writeShellScript "signal-app" ''
        set -euo pipefail
        files=(${child})
        ${breakbulk.testRuns.appRunScript {
          inherit pkgs;
          dir = "$SIG_PKGDIR";
          command = ''"''${files[0]}"'';
        }}
      '';
    in
    pkgs.runCommand "test-runs-signal-forwarding" { } ''
      set -euo pipefail
      mkdir -p src pkg
      export BREAKBULK_SOURCE_ROOT=$PWD/src BREAKBULK_NEXT=${next} SIG_PKGDIR=$PWD/pkg
      n=0
      # Started with `&`, a script would ignore INT on entry.
      check() {
        local sig=$1 want=$2
        shift 2
        n=$((n + 1))
        export TMPDIR=$PWD/tmp-$n SIG_MARK=$PWD/mark-$n SIG_READY=$PWD/ready-$n
        mkdir "$TMPDIR"
        env --default-signal=INT "$@" &
        pid=$!
        for _ in $(seq 100); do [ -e "$SIG_READY" ] && break; sleep 0.1; done
        test -e "$SIG_READY"
        kill -s "$sig" "$pid"
        status=0
        wait "$pid" || status=$?
        echo "$* after $sig: status $status, child got $(cat "$SIG_MARK")"
        [ "$status" = "$want" ]
        [ "$(cat "$SIG_MARK")" = "$sig" ]
        test -z "$(ls -A "$TMPDIR")"
      }
      for s in INT:130 TERM:143; do
        check "''${s%:*}" "''${s#*:}" ${layout pkgs} ${child}
        check "''${s%:*}" "''${s#*:}" ${app}
      done
      mkdir -p $out
    '';

  # --- home ------------------------------------------------------------------

  # TH_EXPECT_NIX makes the fixture check that its home is fresh, empty and
  # in $TMPDIR; HOME itself is not set.
  homeRepo = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixtures + "/test-home";
    modules = [
      {
        workspaces.main.variants.default.profile = "dev";
        packages.th.test = {
          postRun = keepLogRun;
          env.TH_EXPECT_NIX = "1";
        };
      }
    ]
    ++ extraModules;
  };
  # The doctest derivation has no `overrideAttrs` for testBuildFailure, so
  # the strict doctest is run by hand, as in `runner`, with the
  # derivation's own test env.
  home =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      t = homeRepo.workspaces.main.target.${native};
      # A run keeps Nix's HOME without the `home` entry; a doctest, which
      # runs no `preRun`, with it in its env.
      strict = mk "test-home" {
        packages.th.test = {
          preRun.home = null;
          doctest.env.HOME = "/homeless-shelter";
        };
      };
    in
    pkgs.runCommand "test-runs-home"
      {
        run = t.variants.default.testRuns.th.home;
        doctest = t.variants.default.doctests.th;
        strictRun = pkgs.testers.testBuildFailure strict.testRuns.th.home;
        # Its test env (in its `test`) sets HOME back.
        unit = strict.doctestDrvs.th.drvAttrs.BREAKBULK_UNIT;
      }
      ''
        grep -q 'test writes_home_and_cache ... ok' $run/log
        grep -Eq 'write_home_and_cache \(line [0-9]+\) \.\.\. ok' $doctest/log
        cat $strictRun/testBuildFailure.log
        grep -q 'cannot create /homeless-shelter/.config/th' $strictRun/testBuildFailure.log
        result=$out
        if BREAKBULK_UNIT="$unit" out=$TMPDIR/o \
            ${tools.breakbulk-doctest}/bin/breakbulk-doctest 2> err; then
          cat err
          echo "the doctest succeeded with HOME=/homeless-shelter" >&2
          exit 1
        fi
        cat err
        grep -Eq 'write_home_and_cache \(line [0-9]+\) \.\.\. FAILED' err
        grep -q 'cannot create /homeless-shelter/.config/th' err
        mkdir -p $result
      '';

  # --- test closure ------------------------------------------------------------

  testClosureRepo = breakbulk.mkRepository {
    inherit pkgs tools;
    root = fixtures + "/test-closure";
    modules = [
      {
        workspaces.main = {
          variants.default.profile = "dev";
          memberDefaults.test.postRun = keepLogRun;
        };
      }
    ]
    ++ extraModules;
  };
  # A test run and a doctest take only the build-script runs below them:
  # nothing of `greeter` is in the closure of `quiet`'s test run or
  # doctest derivation, and `greeter`'s test, which starts its bin, finds
  # the library the build script built.
  testClosure =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      t = testClosureRepo.workspaces.main.target.${native};
      quiet = t.variants.default.testRuns.quiet."lib/quiet";
    in
    pkgs.runCommand "test-runs-test-closure"
      {
        nativeBuildInputs = [ pkgs.jq ];
        quietSpec = quiet.drvAttrs.spec;
        exportReferencesGraph = [
          "quiet-run"
          quiet.drvPath
          "quiet-doctest"
          t.variants.default.doctests.quiet.drvPath
        ];
        greeter = t.variants.default.testRuns.greeter.runs_bin;
        quietRun = quiet;
        quietDoctest = t.variants.default.doctests.quiet;
      }
      ''
        for g in quiet-run quiet-doctest; do
          if grep greeter $g; then
            echo "$g depends on greeter" >&2
            exit 1
          fi
        done
        if ! jq -e '.testSpec | .dylibFlags == [] and .envFlags == []' $quietSpec/breakbulk-root.json; then
          echo "quiet's test run names build-script runs" >&2
          exit 1
        fi
        grep -q 'test runs_bin ... ok' $greeter/log
        grep -q 'test tests::adds ... ok' $quietRun/log
        grep -q 'quiet/src/lib.rs - (line 3) ... ok' $quietDoctest/log
        mkdir -p $out
      '';

  # --- test binary keys ------------------------------------------------------

  keysRepo =
    modules:
    breakbulk.mkRepository {
      inherit pkgs tools;
      root = fixtures + "/test-control";
      modules = [
        {
          workspaces.main.variants = {
            default.profile = "dev";
            extra = {
              profile = "dev";
              features = [ "extra" ];
            };
          };
        }
      ]
      ++ modules;
    };
  testBinaryKeys =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      failed = r: map (a: a.message) (lib.filter (a: !a.assertion) r.config.assertions);
      ctlKeys = "`bin/ctl`, `bin/ctl-extra`, `bin_exe`, `env`, `ignored`, `lib/ctl`, `needs_feat`, `net`";
      # `needs_feat` needs the `extra` feature: only the `extra` variant
      # builds it.
      good = keysRepo [
        {
          packages.ctl.test.binaries.needs_feat.args = [ "--exact" ];
          packages.ctl.target.${native}.test.binaries."lib/ctl".enable = false;
          workspaces.main.memberDefaults.test.binaries.net.enable = false;
        }
      ];
      variants = good.workspaces.main.target.${native}.variants;
      bad = keysRepo [
        {
          _file = "/checks/keys.nix";
          packages.ctl.test.binaries = {
            lib.enable = false;
            ctl.enable = false;
            net.enable = false;
          };
          packages.ctl.target.${native}.test.binaries.needs-feat.enable = false;
          packages.ctl.variant.extra.target.${native}.test.binaries.net-x.enable = false;
          workspaces.main.memberDefaults.test.binaries.bin.enable = false;
        }
      ];
      want = [
        "breakbulk: packages.ctl.target.${native}.test.binaries (set in `/checks/keys.nix'): `needs-feat` names no test or bench binary of `ctl` in workspaces.main; the test and bench binaries are ${ctlKeys}"
        "breakbulk: packages.ctl.test.binaries (set in `/checks/keys.nix'): `ctl`, `lib` name no test or bench binary of `ctl` in workspaces.main; the test and bench binaries are ${ctlKeys}"
        "breakbulk: packages.ctl.variant.extra.target.${native}.test.binaries (set in `/checks/keys.nix'): `net-x` names no test or bench binary of `ctl` in workspaces.main; the test and bench binaries are ${ctlKeys}"
        "breakbulk: workspaces.main.memberDefaults.test.binaries (set in `/checks/keys.nix'): `bin` names no test or bench binary of any member of workspaces.main; the test and bench binaries are ${ctlKeys}"
      ];
    in
    assert lib.assertMsg (
      failed good == [ ]
    ) "test-binary-keys: valid keys rejected: ${builtins.toJSON (failed good)}";
    assert lib.assertMsg (
      variants.extra.testRuns.ctl.needs_feat.passthru.breakbulkTest.args == [ "--exact" ]
    ) "test-binary-keys: needs_feat should be a run with its args in extra";
    assert lib.assertMsg (failed bad == want) "test-binary-keys: got ${builtins.toJSON (failed bad)}";
    assert lib.assertMsg (
      !(builtins.tryEval (lib.attrNames bad.checks)).success
    ) "test-binary-keys: repo.checks read despite an unknown key";
    pkgs.runCommand "test-runs-test-binary-keys" { } ''
      echo ok > $out
    '';

  # --- doctest settings ------------------------------------------------------

  doctestRepo =
    modules:
    breakbulk.mkRepository {
      inherit pkgs tools;
      root = fixtures + "/doctest-off";
      modules = [ { workspaces.main.variants.default.profile = "dev"; } ] ++ modules ++ extraModules;
    };
  # Off for every member, back on for `checked`, which needs its own
  # arguments and environment.
  doctestOffRepo = doctestRepo [
    {
      workspaces.main.memberDefaults.test = {
        doctest.enable = false;
        postRun = keepLogRun;
      };
      packages.checked.test = {
        postRun = ''echo package >> "$out/order"'';
        doctest = {
          enable = true;
          args = [
            "--skip"
            "skipped_by_args"
          ];
          env.DOCTEST_ENV = "yes";
          postRun = ''echo doctest >> "$out/order"'';
        };
      };
    }
  ];
  doctestSettings =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      p = "main/${native}";
      c = doctestOffRepo.checks;
      base = (doctestRepo [ ]).checks;
      isGroup = cs: n: cs.${n}.breakbulkCheckGroup or false;
      groups = cs: lib.filter (isGroup cs) (lib.attrNames cs);
      leaves = cs: lib.filter (n: !(isGroup cs n)) (lib.attrNames cs);
      t = doctestOffRepo.workspaces.main.target.${native};
      # What a doctest cannot honour is an error under `test.doctest`,
      # in a function module too; the package's own is not.
      failed = r: map (a: a.message) (lib.filter (a: !a.assertion) r.config.assertions);
      refused = doctestRepo [
        {
          _file = "/checks/doctest.nix";
          packages.checked.test = {
            wrapper = "/bin/package-wrapper";
            doctest.wrapper = "/bin/doctest-wrapper";
          };
          packages.unchecked.test.doctest =
            { lib, ... }:
            {
              runner = lib.mkDefault "nextest";
            };
        }
      ];
      refusedWant = [
        "breakbulk: `test.doctest.wrapper` of `checked` in workspaces.main (set in `/checks/doctest.nix'): a doctest run has no wrapper; rustdoc compiles and runs each example itself (the package's `test.wrapper` does not apply to doctests either)"
        "breakbulk: `test.doctest.runner` of `unchecked` in workspaces.main (set in `/checks/doctest.nix'): a doctest run has no runner; rustdoc compiles and runs each example itself (the package's `test.runner` does not apply to doctests either)"
      ];
    in
    assert lib.assertMsg (
      leaves base == lib.sort lib.lessThan (leaves c ++ [ "${p}/unchecked/doctest" ])
      && c ? "${p}/checked/doctest"
    ) "doctest-settings: checks ${toString (leaves c)}, without the settings ${toString (leaves base)}";
    assert lib.assertMsg (
      groups c == groups base
    ) "doctest-settings: groups ${toString (groups c)}, without the settings ${toString (groups base)}";
    assert lib.assertMsg (
      lib.attrNames c.all.passthru.entries == leaves c
    ) "doctest-settings: all holds ${toString (lib.attrNames c.all.passthru.entries)}";
    assert lib.assertMsg (
      t.variants.default.doctests ? unchecked
    ) "doctest-settings: doctests.unchecked is gone";
    assert lib.assertMsg (
      failed refused == refusedWant
    ) "doctest-settings: refused settings: ${builtins.toJSON (failed refused)}";
    pkgs.runCommand "test-runs-doctest-settings"
      {
        all = c.all;
        checked = t.variants.default.doctests.checked;
      }
      ''
        cat $checked/log
        grep -q 'checked/src/lib.rs - one (line 3) ... ok' $checked/log
        ! grep -q 'skipped_by_args (line' $checked/log
        [ "$(cat $checked/order)" = "$(printf 'package\ndoctest')" ]
        mkdir -p $out
      '';
  # Off for every member, back on for `checked`.
  binaryEnable =
    let
      native = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      p = "main/${native}";
      repo = doctestRepo [
        {
          workspaces.main.memberDefaults.test.binaries.smoke.enable = false;
          packages.checked.test.binaries.smoke.enable = true;
        }
      ];
      smoke = lib.filter (lib.hasSuffix "/test/smoke") (lib.attrNames repo.checks);
      runs = repo.workspaces.main.target.${native}.variants.default.testRuns;
      # `lib.mkForce` in memberDefaults wins over a package's plain `true`,
      # for test binaries and doctests alike.
      forced = doctestRepo [
        {
          workspaces.main.memberDefaults.test = {
            binaries.smoke.enable = lib.mkForce false;
            doctest.enable = lib.mkForce false;
          };
          packages.checked.test = {
            binaries.smoke.enable = true;
            doctest.enable = true;
          };
        }
      ];
      forcedOff = lib.filter (n: lib.hasSuffix "/test/smoke" n || lib.hasSuffix "/doctest" n) (
        lib.attrNames forced.checks
      );
    in
    assert lib.assertMsg (
      forcedOff == [ ]
    ) "binary-enable: forced off, yet in repo.checks: ${toString forcedOff}";
    assert lib.assertMsg (
      smoke == [ "${p}/checked/test/smoke" ]
    ) "binary-enable: smoke runs in repo.checks: ${toString smoke}";
    assert lib.assertMsg (
      runs.checked ? smoke && runs.unchecked ? smoke
    ) "binary-enable: a smoke run is gone";
    pkgs.runCommand "test-runs-binary-enable" { run = repo.checks."${p}/checked/test/smoke"; } ''
      touch $out
    '';
in
{
  workspaces = {
    inherit doctestsWs ctl nxWs;
  };
  repos = {
    test-threads = testThreadsRepo;
    home = homeRepo;
    test-closure = testClosureRepo;
    test-wrapper = testWrapperRepo;
  };
  test-wrapper = testWrapper;
  signal-forwarding = signalForwarding;
  test-closure = testClosure;
  post-run = postRun;
  inherit home;
  doctest-settings = doctestSettings;
  binary-enable = binaryEnable;
  test-binary-keys = testBinaryKeys;
  test-threads = testThreads;
  dylib-rule = dylibRule;
  inherit nextest;
  nextest-repo = nextestRepo;
  nextest-workspace-default = nextestWorkspaceDefault;
  runner = testRunner;
  inherit doctests;
  doctest-false = doctestFalse;
  test-control = testControl;
  test-control-stable-dylibs = testControlStableDylibs;
  test-control-include-ignored = testControlIncludeIgnored;
  test-control-skip-list = testControlSkipList;
  test-control-bin-exe = testControlBinExe;
  test-control-app = testControlApp;
  test-control-repo-apps = testControlRepoApps;
}
