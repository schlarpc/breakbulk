# End-to-end fixture checks for the traced planner, in IFD mode:
# mkWorkspace (tests/lib/workspace.nix) plans each fixture with the real
# cargo, instantiates the plan, builds the units, and compares the
# products' behaviour with a plain `cargo build` of the same fixture.
#
#   nix build -f tests/plan walking-skeleton
#
# Attributes are derivations (flake checks). `workspaces.<fixture>` exposes
# each mkWorkspace result for debugging.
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
}:
let
  inherit (pkgs) lib;
  mkWorkspace = import ../lib/workspace.nix { inherit lib breakbulk; };
  fixtures = ../fixtures;
  target = pkgs.stdenv.hostPlatform.rust.rustcTarget;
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

  # A run unit's OUT_DIR: inside its `out`, at `outDir` (#23).
  outDirOf =
    run:
    "${run.out}/${
      (builtins.fromJSON (builtins.unsafeDiscardStringContext run.drvAttrs.BREAKBULK_UNIT)).outDir or ""
    }";

  # The `diagnostics` checks over `ws`, the diagnostics fixture's
  # workspace; `extra` is more shell, run after the units.
  diagnosticsCheck =
    name: ws: extra:
    let
      unitOf =
        n:
        (lib.findFirst (u: u.name == "${n}-0.1.0-lib") (throw "diagnostics: no ${n} unit") (
          lib.attrValues ws.units.build
        )).drvAttrs.BREAKBULK_UNIT;
    in
    pkgs.runCommand name
      {
        warns = unitOf "warns";
        broken = unitOf "broken";
      }
      ''
        result=$out
        run() { BREAKBULK_UNIT="$1" out=$TMPDIR/$2-o rlib=$TMPDIR/$2-rlib rmeta=$TMPDIR/$2-rmeta flags=$TMPDIR/$2-f \
          ${tools.breakbulk-unit}/bin/breakbulk-unit; }
        run "$warns" warns 2> warns.log || { cat warns.log; echo "warns failed" >&2; exit 1; }
        if run "$broken" broken 2> broken.log; then
          echo "the broken unit succeeded; it must fail" >&2
          exit 1
        fi
        cat warns.log broken.log
        # Cargo asks for `diagnostic-rendered-ansi`: the text is colored.
        for f in warns broken; do sed 's/\x1b\[[0-9;]*m//g' $f.log > $f.txt; done
        grep -q 'warning: unused variable: `unused`' warns.txt
        grep -q 'error\[E0308\]: mismatched types' broken.txt
        if grep -q '{"\$message_type"' warns.log broken.log; then
          echo "raw rustc JSON in a unit log" >&2
          exit 1
        fi
        ${extra}
        mkdir -p $result
        cp warns.log broken.log $result/
      '';

  # Plain cargo over the same sources, offline against the same vendor
  # directory: the reference products. Run outside $HOME (the sandbox).
  cargoBuild =
    {
      fixture,
      ws,
      command ? "build",
      install,
      # Native inputs the fixture's build scripts need.
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
    }:
    pkgs.runCommandCC "${fixture}-cargo-${command}"
      {
        nativeBuildInputs = [
          pkgs.cargo
          pkgs.rustc
        ]
        ++ nativeBuildInputs;
        inherit buildInputs;
      }
      ''
        export CARGO_HOME=$TMPDIR/cargo-home
        cp -r --no-preserve=mode ${fixtures + "/${fixture}"} ws
        cd ws
        cargo ${command} --offline --frozen --target ${target} \
          --config ${ws.vendor.configFile} 2> build.log || { cat build.log; exit 1; }
        mkdir -p $out
        cp build.log $out/
        t=target/${target}/debug
        ${install}
      '';

  # The trace golden test: real `cargo build -v` (or `cargo test --no-run
  # -v`) over the real sources at the plan's skeleton location, compared
  # unit by unit with the traced plan rendered into the same layout.
  golden =
    {
      fixture,
      ws,
      kind ? "build",
      cargoArgs ? [ "--workspace" ],
      toolchain ? { inherit (pkgs) cargo rustc; },
      nativeBuildInputs ? [ ],
      buildInputs ? [ ],
    }:
    pkgs.runCommandCC "${fixture}-golden-${kind}"
      {
        nativeBuildInputs = [
          toolchain.cargo
          toolchain.rustc
        ]
        ++ nativeBuildInputs;
        inherit buildInputs;
      }
      ''
        export CARGO_HOME=$TMPDIR/cargo-home
        cp -r --no-preserve=mode ${fixtures + "/${fixture}"} "$NIX_BUILD_TOP/skeleton"
        cd "$NIX_BUILD_TOP/skeleton"
        common=(--frozen --offline --config ${ws.vendor.configFile})
        # When the planner turned Cargo's trim-paths on (Cargo >= 1.101 and
        # the project did not), the reference build does the same.
        if grep -q '"trimPathsDefault":true' ${ws.plans.${kind}}/plan.json; then
          common+=(--config 'profile.dev.trim-paths="all"')
        fi
        cargo metadata --format-version 1 "''${common[@]}" > $TMPDIR/metadata.json
        cargo ${if kind == "build" then "build" else "test --no-run"} -v \
          ${lib.escapeShellArgs cargoArgs} "''${common[@]}" \
          --target ${target} --profile dev \
          --config "build.target-dir=\"$TMPDIR/target\"" 2> build.log || { cat build.log; exit 1; }
        mkdir -p $out
        cp build.log $out/
        ${tools.breakbulk-plan}/bin/breakbulk-plan-golden \
          --plan ${ws.plans.${kind}}/plan.json --log build.log \
          --target-dir $TMPDIR/target --metadata $TMPDIR/metadata.json | tee $out/report
      '';

  walking-skeleton = mk "walking-skeleton" { };
  build-dep-leak-ws = mk "build-dep-leak" { };

  # What sys-native's build scripts need, for breakbulk (per package) and
  # for the plain cargo references (all at once).
  sysNativeInputs = {
    nativeBuildInputs = [
      pkgs.pkg-config
      pkgs.cmake
      pkgs.rustPlatform.bindgenHook
    ];
    buildInputs = [ pkgs.openssl ];
  };
  # In breakbulk.instantiate's shape, as mkRepository makes them of
  # `packages.<name>.{nativeInputs,inputs,env}`.
  sysNativeOverrides =
    lib.mapAttrs
      (
        name: o:
        lib.optionalAttrs (o ? outDirRemove) { inherit (o) outDirRemove; }
        // lib.genAttrs [ "host" "target" ] (platform: {
          env = o.env or { };
          envCapture = breakbulk.envCapture.forPackage {
            inherit pkgs platform name;
            inherit (o) nativeInputs;
            inputs = o.inputs or [ ];
          };
        })
      )
      {
        openssl-sys = {
          nativeInputs = p: [ p.pkg-config ];
          inputs = p: [ p.openssl ];
          env.BB_MARKER = "ssl";
        };
        # As `sysDefaults.dependents.cmake` gives a direct dependent.
        cm-sys = {
          nativeInputs = p: [ p.cmake ];
          outDirRemove = [
            {
              beside = "CMakeCache.txt";
              path = "CMakeFiles";
            }
          ];
        };
        bg-sys.nativeInputs = p: [ p.rustPlatform.bindgenHook ];
      };
  sysNativeArgs.packageOverrides = sysNativeOverrides;
  sysNative = mk "sys-native" sysNativeArgs;

  # The other releases of the supported window for the golden test, from
  # rust-overlay when the package set has it (the flake's does): the oldest
  # stable (1.95), one between, and the latest nightly (new build-directory
  # layout, -Zembed-metadata=no). nixpkgs' own cargo (1.99) is the latest
  # stable, tested by the checks above.
  goldenToolchains = lib.optionalAttrs (pkgs ? rust-bin) (
    lib.mapAttrs
      (_: tc: {
        cargo = tc;
        rustc = tc;
      })
      {
        "1_95" = pkgs.rust-bin.stable."1.95.0".minimal;
        "1_97" = pkgs.rust-bin.stable."1.97.0".minimal;
        nightly = pkgs.rust-bin.nightly.latest.minimal;
      }
  );
  # The golden test of a fixture's build and test plans on each of them:
  # `<fixture>-golden-<label>` and `<fixture>-golden-<label>-test`.
  # `args` go to mkWorkspace; `goldenArgs` to `golden` (native inputs).
  goldenOn =
    fixture: args: goldenArgs:
    lib.concatMapAttrs (
      v: toolchain:
      let
        ws = mk fixture (args // { inherit toolchain; });
        n = "${fixture}-golden-${v}";
      in
      {
        ${n} = golden ({ inherit fixture ws toolchain; } // goldenArgs);
        "${n}-test" = golden (
          {
            inherit fixture ws toolchain;
            kind = "test";
          }
          // goldenArgs
        );
      }
    ) goldenToolchains;

  # `featureUnification = "package"` (package-unification): each command
  # of the build and test plans, against the real `cargo build -p <pkg>
  # -vv` (`cargo test --no-run -p <pkg> -vv`, and `cargo test -p <pkg>
  # -vv` for the doctests) of that package alone, argv and env unit by
  # unit (`breakbulk-plan-golden --env --invocation`), on nixpkgs' Cargo
  # and goldenToolchains' 1.95 and nightly:
  # `package-unification-golden[-<label>][-test]`.
  packageGolden =
    let
      fixture = "package-unification";
      one =
        label: toolchain: kind:
        let
          ws = mk fixture {
            inherit toolchain;
            featureUnification = "package";
          };
          plan = "${ws.plans.${kind}}/plan.json";
          invocations = (readPlan ws kind).invocations;
        in
        pkgs.runCommandCC "${fixture}-golden${lib.optionalString (label != null) "-${label}"}-${kind}"
          {
            nativeBuildInputs = [
              toolchain.cargo
              toolchain.rustc
            ];
          }
          ''
            export CARGO_HOME=$TMPDIR/cargo-home
            cp -r --no-preserve=mode ${fixtures + "/${fixture}"} "$NIX_BUILD_TOP/skeleton"
            cd "$NIX_BUILD_TOP/skeleton"
            export RUSTC=${toolchain.rustc}/bin/rustc RUSTDOC=${toolchain.rustc}/bin/rustdoc
            common=(--frozen --offline --config ${ws.vendor.configFile} --target ${target} --profile dev -vv)
            if grep -q '"trimPathsDefault":true' ${plan}; then
              common+=(--config 'profile.dev.trim-paths="all"')
            fi
            cargo metadata --format-version 1 --frozen --offline --config ${ws.vendor.configFile} \
              > $TMPDIR/metadata.json
            mkdir -p $out
            ${lib.concatImapStrings (
              n: inv:
              let
                i = toString (n - 1);
                t = "$TMPDIR/t-${i}";
              in
              ''
                args=(${lib.escapeShellArgs inv.args})
                ${
                  if kind == "build" then
                    ''
                      cargo build "''${args[@]}" "''${common[@]}" --config "build.target-dir=\"${t}\"" \
                        > $out/${i}.stdout 2> $out/${i}.log || { cat $out/${i}.log; exit 1; }
                      docs=()
                    ''
                  else
                    ''
                      cargo test --no-run "''${args[@]}" "''${common[@]}" --config "build.target-dir=\"${t}\"" \
                        > $out/${i}.stdout 2> $out/${i}.log || { cat $out/${i}.log; exit 1; }
                      cargo test "''${args[@]}" "''${common[@]}" --config "build.target-dir=\"${t}\"" \
                        > $out/${i}.doc.stdout 2> $out/${i}.doc.log || { cat $out/${i}.doc.log; exit 1; }
                      docs=(--doc-log $out/${i}.doc.log)
                    ''
                }
                echo "invocation ${i}: ''${args[*]}" | tee -a $out/report
                ${tools.breakbulk-plan}/bin/breakbulk-plan-golden --env --invocation ${i} "''${docs[@]}" \
                  --plan ${plan} --log $out/${i}.log --target-dir ${t} \
                  --metadata $TMPDIR/metadata.json | tee -a $out/report
              ''
            ) invocations}
            [ ${toString (lib.length invocations)} = 3 ]
          '';
      on =
        label: toolchain:
        let
          n = "${fixture}-golden${lib.optionalString (label != null) "-${label}"}";
        in
        {
          ${n} = one label toolchain "build";
          "${n}-test" = one label toolchain "test";
        };
    in
    on null {
      inherit (pkgs) cargo rustc;
    }
    // lib.concatMapAttrs on (
      lib.filterAttrs (
        l: _:
        lib.elem l [
          "1_95"
          "nightly"
        ]
      ) goldenToolchains
    );

  # A plan, read at evaluation time (IFD).
  readPlan =
    ws: kind:
    builtins.fromJSON (
      builtins.unsafeDiscardStringContext (builtins.readFile "${ws.plans.${kind}}/plan.json")
    );

  directivesPackages = [
    "a-sys"
    "b-sys"
    "c"
    "pm"
    "hostdep"
    "app"
    "oldsyn"
  ];
  directives = mk "directives" {
    # Every build script includes ../common/build_common.rs.
    extraSources = lib.genAttrs directivesPackages (_: [ "../common" ]);
  };
  walking-skeleton-cargo = cargoBuild {
    fixture = "walking-skeleton";
    ws = walking-skeleton;
    install = "install -D $t/walking-skeleton $out/bin/walking-skeleton";
  };

  # package-named-build: the run's `outDir` is Cargo's OUT_DIR relative to
  # the build directory, `<triple>/debug/build/build<sep><hash>/out` (`-` in
  # the classic layout, `/` in the new one). With trim-paths (`remapped`),
  # app prints the generated file under Cargo's build-directory remap.
  namedBuild =
    name: ws: sep: remapped:
    let
      units = (readPlan ws "build").units;
      runs = lib.filter (id: lib.hasPrefix "r-build-" id) (lib.attrNames units);
      run = lib.head runs;
      tag = lib.removePrefix "r-build-" run;
      outDir = units.${run}.outDir or "";
      want = "${target}/debug/build/build${sep}${tag}/out";
    in
    assert lib.assertMsg (lib.length runs == 1) "${name}: runs ${builtins.toJSON runs}";
    assert lib.assertMsg (outDir == want) "${name}: outDir is `${outDir}`, not `${want}`";
    pkgs.runCommand "${name}-check" { app = ws.packages.app; } ''
      got=$($app/bin/app)
      echo "$got"
      ${
        if remapped then
          ''[ "$got" = ${lib.escapeShellArg "42 /cargo/build-dir/${want}/gen.rs"} ]''
        else
          ''[ "''${got%% *}" = 42 ]''
      }
      mkdir -p $out
      echo "$got" > $out/output
    '';
in
{
  workspaces = {
    inherit walking-skeleton directives;
  };

  # One bin, one registry dependency (itoa) and one build script (cfg, env,
  # a generated file in OUT_DIR), end to end; the product's output equals
  # plain cargo's.
  walking-skeleton =
    pkgs.runCommand "walking-skeleton-check"
      {
        bb = walking-skeleton.packages.walking-skeleton;
        ref = walking-skeleton-cargo;
      }
      ''
        got=$($bb/bin/walking-skeleton)
        want=$($ref/bin/walking-skeleton)
        echo "breakbulk: $got"
        echo "cargo:     $want"
        [ "$got" = "$want" ]
        [ "$got" = "walking-skeleton 42 cfg-on hello-from-build-script debug" ]
        mkdir -p $out
        echo "$got" > $out/output
      '';

  walking-skeleton-golden = golden {
    fixture = "walking-skeleton";
    ws = walking-skeleton;
  };

  # A package named `build` with a build script, classic layout.
  package-named-build = namedBuild "package-named-build" (mk "package-named-build" { }) "-" false;
  walking-skeleton-golden-test = golden {
    fixture = "walking-skeleton";
    ws = walking-skeleton;
    kind = "test";
  };

  # Placement of every directive kind equals Cargo's, for every unit of the
  # build and test plans (the golden comparison expands each splice with
  # the real build scripts' output).
  directives-golden = golden {
    fixture = "directives";
    ws = directives;
  };
  directives-golden-test = golden {
    fixture = "directives";
    ws = directives;
    kind = "test";
  };

  # The products run as plain cargo's do: links chains, DEP_* metadata, a
  # proc macro and a build-dependency with build scripts, `cargo:` syntax.
  directives =
    let
      testPlan = readPlan directives "test";
      doctestUnits = lib.filterAttrs (_: u: u.kind == "doctest") testPlan.units;
      # One traced `rustdoc --test` per library (proc macro included), with
      # the search paths of every run as one searchPathsOf splice.
      doctestsOk =
        lib.attrNames doctestUnits == map (p: "d-${p}") (lib.sort lib.lessThan directivesLibs)
        && lib.all (d: lib.length (lib.filter (a: builtins.isAttrs a && a ? searchPathsOf) d.args) == 1) (
          lib.attrValues doctestUnits
        );
      directivesLibs = lib.remove "app" directivesPackages;
      ref = cargoBuild {
        fixture = "directives";
        ws = directives;
        install = ''
          install -D $t/app $out/bin/app
          install -D $t/app-tool $out/bin/app-tool
        '';
      };
    in
    assert lib.assertMsg doctestsOk "directives: the test plan's doctests are not one per library";
    pkgs.runCommand "directives-check"
      {
        app = directives.packages.app;
        tool = directives.packages.app-tool;
        it = directives.testBins."c/test/it";
        ex = directives.testBins."c/example/ex";
        inherit ref;
      }
      ''
        for b in app app-tool; do
          d=$app; [ $b = app ] || d=$tool
          got=$($d/bin/$b); want=$($ref/bin/$b)
          echo "$b: breakbulk '$got', cargo '$want'"
          [ "$got" = "$want" ]
        done
        [ "$($app/bin/app)" = "a_sys 42 2" ]
        $it/bin/it | tee it.log
        grep -q 'test result: ok. 1 passed' it.log
        [ "$($ex/bin/ex)" = "a_sys" ]
        mkdir -p $out
      '';

  # Build-dependency link directives stay on the host: every splice of a
  # target unit names a target run; helper's run is host-only; shared runs
  # once per platform. The product runs as cargo's does; golden passes.
  build-dep-leak =
    let
      plan = readPlan build-dep-leak-ws "build";
      inherit (plan) units;
      pkgOf = id: lib.head (lib.splitString "#" (lib.last (lib.splitString "/" units.${id}.package)));
      runsOf = name: lib.filter (id: units.${id}.kind == "run" && pkgOf id == name) (lib.attrNames units);
      spliceRuns =
        u:
        map (a: a.splice) (lib.filter (a: builtins.isAttrs a && a ? splice) u.args)
        ++ map (s: s.splice) (u.envSplices or [ ])
        ++ (u.dylibPathFrom or [ ]);
      compiles = lib.filterAttrs (_: u: u.kind == "compile") units;
      leaks = lib.filterAttrs (
        _: u: u.platform == "target" && lib.any (r: units.${r}.platform != "target") (spliceRuns u)
      ) compiles;
      platforms = ids: lib.sort lib.lessThan (map (id: units.${id}.platform) ids);
      hostRuns = name: lib.filter (id: units.${id}.platform == "host") (runsOf name);
      appBin = units.${(lib.findFirst (r: r.target == "app") null plan.roots).unit};
      checks = {
        "no target unit splices a host run" = leaks == { };
        # Both run once per platform: helper is a workspace member too, so
        # `--workspace` also builds it for the target.
        "helper and shared run once per platform" =
          lib.all
            (
              n:
              platforms (runsOf n) == [
                "host"
                "target"
              ]
            )
            [
              "helper"
              "shared"
            ];
        "the host runs reach host units only" = lib.all (u: u.platform == "host") (
          lib.attrValues (
            lib.filterAttrs (
              _: u: lib.any (r: lib.elem r (hostRuns "helper" ++ hostRuns "shared")) (spliceRuns u)
            ) compiles
          )
        );
        "the app links nothing of helper" = !lib.any (r: lib.elem r (runsOf "helper")) (spliceRuns appBin);
        "app's build script finds the host runs' libraries" =
          lib.sort lib.lessThan (units.${lib.head (runsOf "app")}.dylibPathFrom or [ ])
          == lib.sort lib.lessThan (hostRuns "helper" ++ hostRuns "shared");
      };
      failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
      ref = cargoBuild {
        fixture = "build-dep-leak";
        ws = build-dep-leak-ws;
        install = "install -D $t/app $out/bin/app";
      };
    in
    pkgs.runCommand "build-dep-leak-check"
      {
        app = build-dep-leak-ws.packages.app;
        inherit ref;
        golden = golden {
          fixture = "build-dep-leak";
          ws = build-dep-leak-ws;
        };
        failed = lib.concatStringsSep "\n" failed;
      }
      ''
        if [ -n "$failed" ]; then echo "failed: $failed"; exit 1; fi
        got=$($app/bin/app); want=$($ref/bin/app)
        echo "breakbulk '$got', cargo '$want'"
        [ "$got" = "$want" ] && [ "$got" = "app 42 35" ]
        mkdir -p $out
        cp $golden/report $out/
      '';

  # Every crate type's outputs are present and usable: the cdylib and the
  # staticlib from C, the rlib and the proc macro from the bin.
  crate-types =
    let
      ws = mk "crate-types" { };
      ref = cargoBuild {
        fixture = "crate-types";
        inherit ws;
        install = "install -D $t/app $out/bin/app";
      };
    in
    pkgs.runCommandCC "crate-types-check"
      {
        app = ws.packages.app;
        cdylib = ws.roots."both/cdylib/both";
        staticlib = ws.roots."stat/staticlib/stat";
        golden = golden {
          fixture = "crate-types";
          inherit ws;
        };
        inherit ref;
      }
      ''
        got=$($app/bin/app); want=$($ref/bin/app)
        echo "breakbulk '$got', cargo '$want'"
        [ "$got" = "$want" ] && [ "$got" = "app 42 from-proc-macro" ]
        ls -l $cdylib $staticlib
        cc ${fixtures + "/crate-types/cuser/main.c"} $cdylib/libboth.so $staticlib/libstat*.a \
          -lpthread -ldl -lm -o cuser
        [ "$(LD_LIBRARY_PATH=$cdylib ./cuser)" = "c 42 7" ]
        mkdir -p $out
        cp $golden/report $out/
      '';

  # The build plan's product lacks the dev-dependency's feature; the test
  # plan's binaries (bin harness, integration test, and the bin built for
  # CARGO_BIN_EXE_app) have it.
  dev-dep-features =
    let
      ws = mk "dev-dep-features" { };
      featFlags =
        kind:
        lib.any (
          u:
          u.kind == "compile"
          && u.crate.name == "feat"
          && lib.elem "feature=\"extra\"" (lib.filter builtins.isString u.args)
        ) (lib.attrValues (readPlan ws kind).units);
    in
    assert lib.assertMsg (!featFlags "build") "dev-dep-features: the build plan enables `extra`";
    assert lib.assertMsg (featFlags "test") "dev-dep-features: the test plan lacks `extra`";
    pkgs.runCommand "dev-dep-features-check"
      {
        app = ws.packages.app;
        harness = ws.testBins."app/bin-test/app";
        it = ws.testBins."app/test/it";
        featTest = ws.testBins."feat/lib-test/feat";
        golden = golden {
          fixture = "dev-dep-features";
          inherit ws;
        };
        goldenTest = golden {
          fixture = "dev-dep-features";
          inherit ws;
          kind = "test";
        };
      }
      ''
        [ "$($app/bin/app)" = "extra=false" ]
        $harness/bin/app | tee log
        grep -q 'dev_dependency_feature_is_on_in_tests ... ok' log
        $it/bin/it | tee log
        grep -q 'test result: ok. 2 passed' log
        $featTest/bin/feat
        mkdir -p $out
        cat $golden/report $goldenTest/report > $out/report
      '';

  # A build script killed by a signal fails its run unit, naming the
  # signal. The run unit's BREAKBULK_UNIT is executed by hand, so the check
  # can expect the failure. Its table of failure hints is a custom one,
  # which recognizes the line the script prints before it aborts.
  build-script-signal =
    let
      ws = mk "build-script-signal" {
        buildScriptHints = builtins.toFile "build-script-hints.json" (
          builtins.toJSON {
            recognizers.abort-crate = {
              fingerprint.lines = [ "cargo::rustc-cfg=*" ];
              errors = [
                {
                  pattern = "*never_{}";
                  hint = "the script printed never_{0}; see `{opt}.env`";
                }
              ];
            };
          }
        );
      };
      runs = lib.filter (u: lib.hasSuffix "-build-run-debug" u.name) (lib.attrValues ws.units.build);
      run =
        assert lib.length runs == 1;
        lib.head runs;
    in
    pkgs.runCommand "build-script-signal-check" { unit = run.drvAttrs.BREAKBULK_UNIT; } ''
      result=$out
      if BREAKBULK_UNIT="$unit" out=$TMPDIR/o flags=$TMPDIR/f \
          ${tools.breakbulk-unit}/bin/breakbulk-unit 2> err; then
        echo "the run unit succeeded; it must fail" >&2
        exit 1
      fi
      cat err
      grep -q 'failed to run custom build command for `build-script-signal v0.1.0`' err
      grep -q 'signal: 6, SIGABRT' err
      grep -q 'hint: the script printed never_reached; see `packages.build-script-signal.env`' err
      mkdir -p $result
      cp err $result/
    '';

  # #23: the run's OUT_DIR is inside its `out`, at the traced Cargo's path
  # (classic layout with nixpkgs' Cargo 1.99), with `<profile>/deps` and
  # `<profile>/examples` beside it. A build script that walks up to `<target>/<profile>` writes
  # there and into `deps/`; the bin includes a file from OUT_DIR; the files
  # outside OUT_DIR are listed in the run's `flags/target-files.json`, and
  # the test run finds both directories on its library path, as under
  # `cargo test`.
  out-dir-walk =
    let
      ws = mk "out-dir-walk" { packages.out-dir-walk.test.postRun = ''cp "$log" "$out/log"''; };
      run = lib.findFirst (
        u: u.name == "out-dir-walk-0.1.0-build-run-debug"
      ) (throw "out-dir-walk: no run") (lib.attrValues ws.units.build);
    in
    pkgs.runCommand "out-dir-walk-check"
      {
        bin = ws.packages.out-dir-walk;
        runOut = run.out;
        runFlags = run.flags;
        testRun = ws.testRuns.out-dir-walk.library_path;
      }
      ''
        [ "$($bin/bin/out-dir-walk)" = walked=true ]
        cat $runFlags/target-files.json
        [ "$(cat $runFlags/target-files.json)" = '["${target}/debug/deps/walked.txt","${target}/debug/walked.txt"]' ]
        [ -f $runOut/${target}/debug/build/out-dir-walk-*/out/generated.rs ]
        [ -d $runOut/${target}/debug/examples ]
        grep -q 'test result: ok. 1 passed' $testRun/log
        touch $out
      '';

  # #34: breakbulk-unit turns rustc's JSON diagnostics into its rendered
  # text. With a real rustc, a warning and an error in two compile units
  # (run by hand, as above) appear as rustc renders them, and no raw JSON
  # line (`{"$message_type"`) reaches the log.
  diagnostics = diagnosticsCheck "diagnostics-check" (mk "diagnostics" { }) "";

  # breakbulk's binaries are built from narrow sources and trimmed
  # lockfiles, so an edit to the planner leaves breakbulk-unit (an input of
  # every unit) and breakbulk-shim alone, and so do an edit to
  # breakbulk-unit's integration tests or dev-dependencies and a lockfile
  # change outside its closure. Computes the tools' derivations from copies
  # of the repository (IFD: a copy is a derivation) and compares .drv paths
  # with the real ones:
  #   - `edited`: a line added to breakbulk-plan's main.rs, to
  #     breakbulk-format's lib.rs and to breakbulk-unit's tests/smoke.rs; a
  #     dev-dependency added to breakbulk-unit; tokio (breakbulk-drv's
  #     alone) bumped; a new registry dependency of breakbulk-plan's;
  #   - `unitDep`: zmij (serde_json's, so breakbulk-unit's) bumped.
  # Builds every real tool too.
  tools-narrow =
    let
      repo = lib.fileset.toSource {
        root = ../..;
        fileset = lib.fileset.unions [
          ../../Cargo.toml
          ../../Cargo.lock
          ../../crates
        ];
      };
      bump = name: ''
        sed -i '/^name = "${name}"$/{n;s/^version = .*/version = "1.999.0"/}' $out/Cargo.lock
        grep -qx 'version = "1.999.0"' $out/Cargo.lock
      '';
      copy =
        name: script:
        let
          drv = pkgs.runCommand "breakbulk-${name}-repo" { } ''
            cp -r --no-preserve=mode ${repo} $out
            ${script}
          '';
        in
        # Realise the copy (IFD), then use it as a path value.
        builtins.seq (builtins.readDir drv) (/. + builtins.unsafeDiscardStringContext drv.outPath);
      edited = copy "edited" (
        ''
          echo '// edited' >> $out/crates/breakbulk-plan/src/main.rs
          echo '// edited' >> $out/crates/breakbulk-format/src/lib.rs
          echo '// edited' >> $out/crates/breakbulk-doctest/src/doctest.rs
          echo '// edited' >> $out/crates/breakbulk-docs/src/docs.rs
          echo '// edited' >> $out/crates/breakbulk-unit/tests/smoke.rs
          echo 'tempfile = "3"' >> $out/crates/breakbulk-unit/Cargo.toml
          sed -i '/^\[dependencies\]$/a plan-only = "1"' $out/crates/breakbulk-plan/Cargo.toml
          sed -i '/^name = "breakbulk-plan"$/,/^\]$/s/^dependencies = \[$/&\n "plan-only",/' $out/Cargo.lock
          printf '\n[[package]]\nname = "plan-only"\nversion = "1.0.0"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "%064d"\n' 0 >> $out/Cargo.lock
          grep -q '"plan-only",' $out/Cargo.lock
        ''
        + bump "tokio"
      );
      unitDep = copy "unit-dep" (bump "zmij");
      real = import ../../lib/tools.nix { inherit lib; } pkgs;
      toolsOf = root: import ../../lib/tools.nix { inherit lib root; } pkgs;
      other = toolsOf edited;
      bumped = toolsOf unitDep;
      same =
        a: b: n:
        a.${n}.drvPath == b.${n}.drvPath;
      checks = {
        "breakbulk-unit unchanged" = same real other "breakbulk-unit";
        "breakbulk-hints unchanged" = same real other "breakbulk-hints";
        "breakbulk-doctest changed" = !same real other "breakbulk-doctest";
        "breakbulk-docs changed" = !same real other "breakbulk-docs";
        "breakbulk-shim unchanged" = same real other "breakbulk-shim";
        "breakbulk-plan changed" = !same real other "breakbulk-plan";
        "breakbulk-instantiate changed" = !same real other "breakbulk-instantiate";
        "breakbulk-drv changed" = !same real other "breakbulk-drv";
        "breakbulk-plan's lockfile has its new dependency" = lib.hasInfix "\"plan-only\"" (
          builtins.readFile other.breakbulk-plan.lockFile
        );
        "breakbulk-unit changed by its dependency's bump" = !same real bumped "breakbulk-unit";
        "breakbulk-unit's source has only itself and breakbulk-hints" =
          real.breakbulk-unit.crates == [
            "breakbulk-hints"
            "breakbulk-unit"
          ];
        "breakbulk-hints's source has only itself" = real.breakbulk-hints.crates == [ "breakbulk-hints" ];
        "breakbulk-doctest's source has breakbulk-unit's and itself" =
          real.breakbulk-doctest.crates == [
            "breakbulk-doctest"
            "breakbulk-hints"
            "breakbulk-unit"
          ];
      };
      failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) checks);
    in
    assert lib.assertMsg (failed == [ ]) "tools-narrow: ${lib.concatStringsSep ", " failed}";
    pkgs.runCommand "tools-narrow-check"
      {
        tools = lib.attrValues real;
        nativeBuildInputs = [ pkgs.python3 ];
        lock = real.breakbulk-shim.lockFile;
      }
      ''
        check() {
          if cmp -s $lock "$1"; then echo "$1 is not edited" >&2; exit 1; fi
          python3 ${../../lib/lock-shrunk.py} $lock "$1"
        }
        # Cargo's copy may only lose packages and edges.
        sed '/^name = "serde_core"$/,/^\]$/{/ "serde_derive",/d}' $lock > lost-edge
        check lost-edge
        awk -v RS= -v ORS='\n\n' '!/\nname = "itoa"\n/' $lock | sed '/^ "itoa",$/d' > lost-package
        check lost-package
        cat $lock > added-package
        printf '\n[[package]]\nname = "extra"\nversion = "1.0.0"\n' >> added-package
        sed '/^name = "proc-macro2"$/,/^\]$/s/^dependencies = \[$/&\n "itoa",/' $lock > added-edge
        sed '/^name = "itoa"$/{n;s/^version = .*/version = "1.999.0"/}' $lock > changed-version
        sed '/^name = "itoa"$/,/^$/s/^checksum = .*/checksum = "0"/' $lock > changed-checksum
        for f in added-package added-edge changed-version changed-checksum; do
          if check $f 2> $f.err; then
            echo "lock-shrunk.py accepted $f" >&2
            exit 1
          fi
          cat $f.err
        done
        echo ${lib.escapeShellArg (lib.concatStringsSep "\n" (lib.attrNames checks))} > $out
      '';

  # `-sys` crates with native inputs declared per package: pkg-config
  # (openssl-sys), cmake (cm-sys), bindgen and cc (bg-sys). Each package's
  # env capture and env reach only that package's units (read from every
  # unit derivation of both plans); `plain`'s build script sees none of
  # their variables; the product runs as plain cargo's does.
  sys-native =
    let
      ws = sysNative;
      captureOf = n: sysNativeOverrides.${n}.target.envCapture;
      expect = {
        openssl-sys = {
          capture = captureOf "openssl-sys";
          marker = "ssl";
        };
        cm-sys = {
          capture = captureOf "cm-sys";
          marker = null;
        };
        bg-sys = {
          capture = captureOf "bg-sys";
          marker = null;
        };
      };
      base = {
        capture = ws.captures.target;
        marker = null;
      };
      # The package a unit derivation belongs to, from its name
      # (`<package>-<version>-<kind>`).
      pkgOf =
        d: lib.findFirst (n: builtins.match "${n}-[0-9].*" d.name != null) null (lib.attrNames expect);
      unitOf =
        d:
        let
          u = builtins.fromJSON (builtins.unsafeDiscardStringContext d.drvAttrs.BREAKBULK_UNIT);
        in
        u // { env = import ../lib/unit-env.nix { inherit lib; } u; };
      wrong = lib.concatLists (
        lib.mapAttrsToList (
          kind: units:
          lib.concatMap (
            d:
            let
              u = unitOf d;
              p = pkgOf d;
              want = if p == null then base else expect.${p};
              capture = builtins.unsafeDiscardStringContext "${want.capture}";
            in
            lib.optional (u.envCapture or null != capture || u.env.BB_MARKER or null != want.marker)
              "${kind}: ${d.name} (capture ${u.envCapture or "none"}, BB_MARKER ${
                toString (u.env.BB_MARKER or null)
              })"
          ) (lib.attrValues units)
        ) ws.units
      );
      captures = lib.mapAttrs (_: e: e.capture) expect;
      ref = cargoBuild (
        {
          fixture = "sys-native";
          inherit ws;
          install = "install -D $t/app $out/bin/app";
        }
        // sysNativeInputs
      );
    in
    assert lib.assertMsg (
      wrong == [ ]
    ) "sys-native: units with the wrong capture or env:\n${lib.concatStringsSep "\n" wrong}";
    assert lib.assertMsg (
      lib.length (lib.unique (lib.attrValues captures ++ [ base.capture ])) == 4
    ) "sys-native: the captures are not distinct";
    pkgs.runCommand "sys-native-check"
      {
        app = ws.packages.app;
        inherit ref;
        golden = golden (
          {
            fixture = "sys-native";
            inherit ws;
          }
          // sysNativeInputs
        );
      }
      ''
        got=$($app/bin/app); want=$($ref/bin/app)
        echo "breakbulk '$got', cargo '$want'"
        [ "$got" = "openssl=3+ cm=42 bg=7 plain-saw=none" ]
        [ "''${want% plain-saw=*}" = "''${got% plain-saw=*}" ]
        mkdir -p $out
        cp $golden/report $out/
      '';

  # C objects with debug info record the compiler's switches, including
  # `-frandom-seed`. The seed is the unit's plan key, so a unit whose
  # derivation changes without its content changing (here: one extra
  # attribute, standing in for a new breakbulk-unit or env capture) builds
  # byte-identical C archives. cm-sys builds with cmake, bg-sys with cc.
  c-seed =
    let
      runOf =
        p:
        lib.findFirst (d: d.name == "${p}-0.1.0-build-run-debug") (throw "no run unit for ${p}") (
          lib.attrValues sysNative.units.build
        );
      salted = d: derivation (d.drvAttrs // { breakbulkSalt = "c-seed"; });
      pair = p: {
        a = runOf p;
        b = salted (runOf p);
      };
      cm = pair "cm-sys";
      bg = pair "bg-sys";
    in
    pkgs.runCommand "c-seed-check"
      {
        nativeBuildInputs = [ pkgs.binutils ];
        cmA = outDirOf cm.a;
        cmB = outDirOf cm.b;
        bgA = outDirOf bg.a;
        bgB = outDirOf bg.b;
      }
      ''
        [ "$cmA" != "$cmB" ] && [ "$bgA" != "$bgB" ]
        check() {
          a=$1; b=$2
          echo "comparing $a with $b"
          cmp "$a" "$b"
          # Not vacuous: the objects record a seed (in DW_AT_producer, in
          # compressed debug sections), and it is the plan key.
          rm -rf x && mkdir x && (cd x && ar x "$a")
          readelf --debug-dump=info x/*.o | grep -o -- '-frandom-seed=[^ ]*' | sort -u | tee seeds
          grep -q -- '-frandom-seed=r-' seeds
        }
        check $cmA/lib/libcm.a $cmB/lib/libcm.a
        check $bgA/libbg.a $bgB/libbg.a
        mkdir -p $out
      '';

  # cm-sys leaves the cmake crate's build tree in OUT_DIR;
  # breakbulk-unit removes its `CMakeFiles` (the configure log names
  # randomly named try-compile directories), so two builds of the run give
  # the same tree, except for the output's own path (a salted copy of the
  # derivation stands in for `nix build --rebuild`, which a check cannot
  # run). The rest of the tree stays.
  cmake-reproducible =
    let
      run = lib.findFirst (d: d.name == "cm-sys-0.1.0-build-run-debug") (throw "no cm-sys run") (
        lib.attrValues sysNative.units.build
      );
      salted = derivation (run.drvAttrs // { breakbulkSalt = "cmake-reproducible"; });
    in
    pkgs.runCommand "cmake-reproducible"
      {
        a = run.out;
        b = salted.out;
        outDir = lib.removePrefix "${run.out}/" (outDirOf run);
      }
      ''
        o=$a/$outDir
        [ -f $o/build/CMakeCache.txt ] && [ -f $o/build/libcm.a ] && [ -f $o/lib/libcm.a ]
        [ ! -e $o/build/CMakeFiles ]
        norm() {
          cp -r --no-preserve=mode "$1" "$2"
          grep -rlF "$1" "$2" | while read -r f; do
            sed -i "s|$1|@out@|g" "$f"
          done
        }
        norm $a ta
        norm $b tb
        diff -r ta tb
        mkdir -p $out
        (cd $a && find . | sort) > $out/files
      '';

  # Cargo gives an integration test CARGO_BIN_EXE_<bin> for every bin of
  # its package, also one it does not build because a required feature is
  # off. The plan points it at a path that does not exist (as Cargo's does
  # not), and the test, which runs the built bin and checks the other is
  # absent, passes.
  bin-exe-not-built =
    let
      ws = mk "bin-exe-not-built" { };
      plan = readPlan ws "test";
      envs = lib.concatMap (u: lib.optional (u ? env.CARGO_BIN_EXE_extra) u.env.CARGO_BIN_EXE_extra) (
        lib.attrValues plan.units
      );
    in
    assert lib.assertMsg (
      envs == [ "/breakbulk/not-built/extra" ]
    ) "bin-exe-not-built: CARGO_BIN_EXE_extra is ${builtins.toJSON envs}";
    pkgs.runCommand "bin-exe-not-built-check" { t = ws.testBins."tool/test/run"; } ''
      $t/bin/run | tee log
      grep -q 'test result: ok. 2 passed' log
      mkdir -p $out
      cp log $out/
    '';

  # An example built as an rlib does not link: its unit's inputs are its
  # dependencies' rmeta outputs (what lies below comes from their
  # manifests), as Cargo gives it only metadata. The bin example links and
  # takes every rlib.
  rlib-example =
    let
      ws = mk "rlib-example" { };
      units = lib.attrValues ws.units.test;
      byDrv = lib.listToAttrs (
        map (u: lib.nameValuePair (builtins.unsafeDiscardStringContext u.drvPath) u.name) units
      );
      spec = u: builtins.fromJSON (builtins.unsafeDiscardStringContext u.drvAttrs.BREAKBULK_UNIT);
      unitOf =
        name:
        lib.findSingle (
          u: (spec u).crate.name or null == name
        ) (throw "rlib-example: no unit ${name}") (throw "rlib-example: several units ${name}") units;
      # The unit outputs a unit's spec names, as "<unit name>:<output>".
      inputs =
        name:
        lib.sort lib.lessThan (
          lib.concatLists (
            lib.mapAttrsToList (
              drv: c: lib.optionals (byDrv ? ${drv}) (map (o: "${byDrv.${drv}}:${o}") (c.outputs or [ ]))
            ) (builtins.getContext (unitOf name).drvAttrs.BREAKBULK_UNIT)
          )
        );
      plugin = inputs "plugin";
      runner = inputs "runner";
    in
    assert lib.assertMsg (
      plugin == [
        "mid-0.1.0-lib:rmeta"
        "plug-0.1.0-lib:rmeta"
      ]
    ) "rlib-example: the rlib example's inputs are ${builtins.toJSON plugin}";
    assert lib.assertMsg (
      runner == [
        "leaf-0.1.0-lib:rlib"
        "mid-0.1.0-lib:rlib"
        "plug-0.1.0-lib:rlib"
      ]
    ) "rlib-example: the bin example's inputs are ${builtins.toJSON runner}";
    pkgs.runCommand "rlib-example-check"
      {
        plugin = (unitOf "plugin").rlib;
        runner = (unitOf "runner").out;
        golden = golden {
          fixture = "rlib-example";
          inherit ws;
          kind = "test";
        };
      }
      ''
        ls $plugin/libplugin-*.rlib
        [ "$($runner/runner)" = "runner 42" ]
        mkdir -p $out
        echo ${lib.escapeShellArg (builtins.toJSON { inherit plugin runner; })} > $out/report
        cat $golden/report >> $out/report
      '';

  # A cargo wrapped like rust-overlay's (which exports LD_LIBRARY_PATH for
  # libsecret): Cargo appends its own process's value to every dynamic
  # library path it sets, and that value is the planner's, so it must not
  # reach the plan (field trials: it failed planning with "not a declared
  # toolchain input"). The marker is a store path no unit may name.
  inherited-dylib-path =
    let
      marker = pkgs.writeTextDir "lib/marker" "";
      cargo =
        (pkgs.symlinkJoin {
          name = "cargo-wrapped";
          paths = [ pkgs.cargo ];
          postBuild = ''
            rm $out/bin/cargo
            cat > $out/bin/cargo <<EOF
            #!${pkgs.runtimeShell}
            export LD_LIBRARY_PATH=${marker}/lib\''${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}
            exec ${pkgs.cargo}/bin/cargo "\$@"
            EOF
            chmod +x $out/bin/cargo
          '';
        })
        // {
          paths = [ pkgs.cargo ];
        };
      toolchain = {
        inherit cargo;
        inherit (pkgs) rustc;
      };
      ws = mk "walking-skeleton" { inherit toolchain; };
      # Compiles with host plugin dependencies (proc macros, build
      # dependencies with build scripts) get those runs' paths after the
      # inherited value.
      dir = mk "directives" {
        inherit toolchain;
        extraSources = lib.genAttrs directivesPackages (_: [ "../common" ]);
      };
      units = lib.concatMap (p: lib.attrValues p.units) [
        (readPlan ws "build")
        (readPlan dir "build")
        (readPlan dir "test")
      ];
      dylibs = lib.concatMap (u: lib.optional (u ? env.LD_LIBRARY_PATH) u.env.LD_LIBRARY_PATH) units;
      leaked = lib.filter (
        v: lib.hasInfix (builtins.unsafeDiscardStringContext "${marker}") (builtins.toJSON v)
      ) dylibs;
    in
    assert lib.assertMsg (dylibs != [ ]) "inherited-dylib-path: no unit has LD_LIBRARY_PATH";
    assert lib.assertMsg (leaked == [ ]) "inherited-dylib-path: ${builtins.toJSON leaked}";
    pkgs.runCommand "inherited-dylib-path-check"
      {
        bb = ws.packages.walking-skeleton;
        app = dir.packages.app;
      }
      ''
        $bb/bin/walking-skeleton | grep -q '^walking-skeleton 42 '
        [ "$($app/bin/app)" = "a_sys 42 2" ]
        mkdir -p $out
        echo ${lib.escapeShellArg (builtins.toJSON dylibs)} > $out/report
      '';

  # The test plan: the bin's test harness, built from `cargo test --no-run`.
  walking-skeleton-test =
    pkgs.runCommand "walking-skeleton-test-check"
      { t = walking-skeleton.testBins."walking-skeleton/bin-test/walking-skeleton"; }
      ''
        $t/bin/walking-skeleton | tee log
        grep -q 'test tests::build_script_reached_the_test_harness ... ok' log
        grep -q 'test result: ok. 1 passed' log
        mkdir -p $out
        cp log $out/
      '';

  # Assumption F11: Cargo unifies features over the selected packages
  # only. `--workspace` builds `shared` once with fa+fb (a and b both
  # select it); `-p a` with fa alone, and a's product sees only fa. The
  # fixture without its `resolver.feature-unification` config.
  select-feature-unification =
    let
      sharedFeatures =
        ws:
        map
          (
            u:
            lib.concatStringsSep "+" (
              lib.sort lib.lessThan (
                map (a: lib.removeSuffix "\"" (lib.removePrefix "feature=\"" a)) (
                  lib.filter (a: builtins.isString a && lib.hasPrefix "feature=\"" a) u.args
                )
              )
            )
          )
          (
            lib.filter (u: u.kind == "compile" && u.crate.name == "shared" && u.platform == "target") (
              lib.attrValues (readPlan ws "build").units
            )
          );
      root =
        /.
        + builtins.unsafeDiscardStringContext (
          builtins.path {
            name = "feature-unification";
            path = fixtures + "/feature-unification";
            filter = p: _: baseNameOf p != ".cargo";
          }
        );
      whole = mk "feature-unification" { inherit root; };
      selected = mk "feature-unification" {
        inherit root;
        select = [ "a" ];
      };
      got = {
        workspace = sharedFeatures whole;
        a = sharedFeatures selected;
      };
    in
    assert lib.assertMsg (
      got == {
        workspace = [ "fa+fb" ];
        a = [ "fa" ];
      }
    ) "select-feature-unification: ${builtins.toJSON got}";
    pkgs.runCommand "select-feature-unification-check"
      {
        whole = whole.packages.a;
        selected = selected.packages.a;
      }
      ''
        $whole/bin/a | tee whole
        $selected/bin/a | tee selected
        grep -qx 'a fa+fb 5' whole
        grep -qx 'a fa 2' selected
        mkdir -p $out
        cp whole selected $out/
      '';
}
// packageGolden
// goldenOn "walking-skeleton" { } { }
// goldenOn "directives" {
  extraSources = lib.genAttrs directivesPackages (_: [ "../common" ]);
} { }
// goldenOn "build-dep-leak" { } { }
// goldenOn "crate-types" { } { }
// goldenOn "dev-dep-features" { } { }
// goldenOn "sys-native" sysNativeArgs sysNativeInputs
# Nightly Cargo and rustc (rust-overlay's latest): the new build-directory
# layout and `-Zembed-metadata=no`. The golden tests of the walking skeleton
# and the directives fixture, and their products, which link against rlibs
# that carry no metadata.
// lib.optionalAttrs (pkgs ? rust-bin) (
  let
    tc = pkgs.rust-bin.nightly.latest.minimal;
    toolchain = {
      cargo = tc;
      rustc = tc;
    };
    ws = mk "walking-skeleton" { inherit toolchain; };
    dir = mk "directives" {
      inherit toolchain;
      extraSources = lib.genAttrs directivesPackages (_: [ "../common" ]);
    };
    goldens =
      fixture: w:
      lib.genAttrs [ "build" "test" ] (
        kind:
        golden {
          inherit fixture toolchain kind;
          ws = w;
        }
      );
    wsG = goldens "walking-skeleton" ws;
    dirG = goldens "directives" dir;
    fu = mk "feature-unification" { inherit toolchain; };
    fuG = goldens "feature-unification" fu;
    pnb = mk "package-named-build" { inherit toolchain; };
    pnbG = goldens "package-named-build" pnb;
    # The feature sets `shared`'s library is compiled with in a plan, one
    # entry per compile unit, sorted.
    sharedFeatures =
      kind:
      lib.sort lib.lessThan (
        map
          (
            u:
            lib.concatStringsSep "+" (
              lib.sort lib.lessThan (
                map (a: lib.removeSuffix "\"" (lib.removePrefix "feature=\"" a)) (
                  lib.filter (a: builtins.isString a && lib.hasPrefix "feature=\"" a) u.args
                )
              )
            )
          )
          (
            lib.filter (u: u.kind == "compile" && u.crate.name == "shared" && u.platform == "target") (
              lib.attrValues (readPlan fu kind).units
            )
          )
      );
  in
  {
    # Assumption X1 on nightly: Cargo 1.101 passes `unused-externs-silent`
    # and `--force-warn=unused_crate_dependencies` to every compile, so
    # rustc writes an `unused_extern` line for each; breakbulk-unit drops it.
    diagnostics-nightly =
      diagnosticsCheck "diagnostics-nightly-check" (mk "diagnostics" { inherit toolchain; })
        ''
          # Not vacuous: both units ask rustc for the lines.
          for u in "$warns" "$broken"; do
            case "$u" in
              *unused-externs-silent*) ;;
              *) echo "a unit does not pass unused-externs-silent" >&2; exit 1 ;;
            esac
            case "$u" in
              *--force-warn=unused_crate_dependencies*) ;;
              *) echo "a unit does not pass --force-warn=unused_crate_dependencies" >&2; exit 1 ;;
            esac
          done
        '';

    # #3: nightly `resolver.feature-unification = "package"` in the
    # project's config. Cargo builds `shared` once per selected package's
    # feature set (a: fa, b: fb, shared itself: none) instead of once with
    # fa+fb; the plan has the same units (golden, both plans), and each
    # product sees its own set. The doctest of `shared` is traced, although
    # `cargo test --doc --workspace` would fail on the bin-only members in
    # this mode.
    feature-unification =
      let
        build = sharedFeatures "build";
        doctests = lib.attrNames (lib.filterAttrs (_: u: u.kind == "doctest") (readPlan fu "test").units);
      in
      assert lib.assertMsg (
        build == [
          ""
          "fa"
          "fb"
        ]
      ) "feature-unification: build plan's shared units have ${builtins.toJSON build}";
      assert lib.assertMsg (
        doctests == [ "d-shared" ]
      ) "feature-unification: doctests ${builtins.toJSON doctests}";
      pkgs.runCommand "feature-unification-check"
        {
          a = fu.packages.a;
          b = fu.packages.b;
          t = fu.testBins."shared/lib-test/shared";
          doctest = fu.doctests.shared;
          g = fuG.build;
          gt = fuG.test;
        }
        ''
          [ "$($a/bin/a)" = "a fa 2" ]
          [ "$($b/bin/b)" = "b fb 2" ]
          $t/bin/shared | grep -q 'test result: ok. 1 passed'
          mkdir -p $out
          cat $g/report $gt/report > $out/report
        '';
    # #39: a package with nightly `package.forced-target` would build for
    # another target inside this target's plan; planning fails naming it.
    forced-target =
      let
        failure = pkgs.testers.testBuildFailure (mk "forced-target" { inherit toolchain; }).plans.build;
      in
      pkgs.runCommand "forced-target-check" { inherit failure; } ''
        cat $failure/testBuildFailure.log
        grep -qF 'package `forced` builds for `wasm32-unknown-unknown`' $failure/testBuildFailure.log
        grep -qF 'package.forced-target' $failure/testBuildFailure.log
        touch $out
      '';
    # A custom target (a `.json` spec, here x86_64 Linux with an `.elf`
    # executable suffix and only packed split debuginfo) and no traits:
    # the plan takes the bin's stored name and the debuginfo side files
    # from the spec, as the planner's rustc reads it. Planning only; the
    # spec has no standard library to build against.
    custom-target-plan =
      let
        board = mk "walking-skeleton" {
          inherit toolchain;
          target = "my-board";
          rustcTarget = ./my-board.json;
          configs = [
            "unstable.json-target-spec=true"
            "build.rustflags=[\"-Zunstable-options\"]"
          ];
        };
        p = readPlan board "build";
        bins = lib.concatMap (u: lib.attrNames (u.uplifted or { })) (lib.attrValues p.units);
        expected = {
          splitDefault = "off";
          artifacts = [
            {
              suffix = ".dwp";
              when = "split-packed";
            }
          ];
        };
      in
      assert lib.assertMsg (
        p.target.debuginfo == expected
      ) "custom-target-plan: target.debuginfo is ${builtins.toJSON p.target.debuginfo}";
      assert lib.assertMsg (
        bins == [ "walking-skeleton.elf" ]
      ) "custom-target-plan: stored bins ${builtins.toJSON bins}";
      pkgs.runCommand "custom-target-plan-check" { } "touch $out";
    # The test plan of the same target with a toolchain spec (a linker and
    # rustflags): Cargo reads them from `[target.my-board]`, the spec's
    # file stem, and the integration test's CARGO_BIN_EXE_tool names the
    # bin unit, which is under `my-board/` in Cargo's target directory.
    # CARGO_BIN_EXE_extra (required features off) is still not built.
    custom-target-test-plan =
      let
        board = mk "bin-exe-not-built" {
          inherit toolchain;
          target = "my-board";
          rustcTarget = ./my-board.json;
          configs = [
            "unstable.json-target-spec=true"
            "build.rustflags=[\"-Zunstable-options\"]"
          ];
          spec = {
            rustflags = [
              "--cfg"
              "board"
            ];
            linker = "${pkgs.stdenv.cc}/bin/cc";
            hostLinker = null;
          };
        };
        p = readPlan board "test";
        envOf = var: lib.concatMap (u: lib.optional (u ? env.${var}) u.env.${var}) (lib.attrValues p.units);
        tool = envOf "CARGO_BIN_EXE_tool";
        bins = lib.attrNames (
          lib.filterAttrs (_: u: !(u.test or false) && lib.elem "tool.elf" (u.outputs.bin or [ ])) p.units
        );
        # A spec file whose stem is not the target's name.
        misnamed =
          builtins.tryEval
            (breakbulk.targetTraits.rustcTargetArg {
              inherit pkgs;
              name = "other-board";
              rustcTarget = ./my-board.json;
            }).arg;
      in
      assert lib.assertMsg (lib.hasSuffix "-my-board-target-spec/my-board.json" p.target.arg)
        "custom-target-test-plan: the plan's target is ${p.target.arg}";
      assert lib.assertMsg (!misnamed.success) "custom-target-test-plan: a misnamed spec was accepted";
      assert lib.assertMsg (
        lib.length bins == 1
      ) "custom-target-test-plan: units storing `tool.elf`: ${builtins.toJSON bins}";
      assert lib.assertMsg (
        tool == [
          [
            {
              out = lib.head bins;
              output = "bin";
              file = "tool.elf";
            }
          ]
        ]
      ) "custom-target-test-plan: CARGO_BIN_EXE_tool is ${builtins.toJSON tool}";
      assert lib.assertMsg (envOf "CARGO_BIN_EXE_extra" == [ "/breakbulk/not-built/extra" ])
        "custom-target-test-plan: CARGO_BIN_EXE_extra is ${builtins.toJSON (envOf "CARGO_BIN_EXE_extra")}";
      pkgs.runCommand "custom-target-test-plan-check" { } "touch $out";
    walking-skeleton-nightly =
      pkgs.runCommand "walking-skeleton-nightly-check"
        {
          bb = ws.packages.walking-skeleton;
          t = ws.testBins."walking-skeleton/bin-test/walking-skeleton";
          g = wsG.build;
          gt = wsG.test;
        }
        ''
          [ "$($bb/bin/walking-skeleton)" = "walking-skeleton 42 cfg-on hello-from-build-script debug" ]
          $t/bin/walking-skeleton | grep -q 'test result: ok. 1 passed'
          mkdir -p $out
          cat $g/report $gt/report > $out/report
        '';
    directives-nightly =
      pkgs.runCommand "directives-nightly-check"
        {
          app = dir.packages.app;
          it = dir.testBins."c/test/it";
          g = dirG.build;
          gt = dirG.test;
        }
        ''
          [ "$($app/bin/app)" = "a_sys 42 2" ]
          $it/bin/it | grep -q 'test result: ok. 1 passed'
          mkdir -p $out
          cat $g/report $gt/report > $out/report
        '';
    # A package named `build` with a build script, new layout: its
    # directory `build/build/<hash>` is not mistaken for the profile's
    # `build`.
    package-named-build-nightly = namedBuild "package-named-build-nightly" pnb "/" true;
    # `out-dir-walk` in the new layout: the run's OUT_DIR is
    # `<profile>/build/out-dir-walk/<hash>/out`, and around it the script
    # finds `<profile>/examples` (the artifact directory's) but no
    # `<profile>/deps`, as under nightly Cargo.
    out-dir-walk-nightly =
      let
        w = mk "out-dir-walk" { inherit toolchain; };
        run = lib.findFirst (
          u: u.name == "out-dir-walk-0.1.0-build-run-debug"
        ) (throw "out-dir-walk: no run") (lib.attrValues w.units.build);
      in
      pkgs.runCommand "out-dir-walk-nightly-check"
        {
          bin = w.packages.out-dir-walk;
          runOut = run.out;
          runFlags = run.flags;
        }
        ''
          [ "$($bin/bin/out-dir-walk)" = walked=true ]
          [ "$(cat $runFlags/target-files.json)" = '["${target}/debug/walked.txt"]' ]
          [ -f $runOut/${target}/debug/build/out-dir-walk/*/out/generated.rs ]
          [ -d $runOut/${target}/debug/examples ]
          [ ! -e $runOut/${target}/debug/deps ]
          touch $out
        '';
    package-named-build-nightly-golden = pnbG.build;
  }
)
