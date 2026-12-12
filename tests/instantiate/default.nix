# Instantiation in IFD mode, driven by the hand-written plan of
# tests/unit-smoke: plan.json -> breakbulk-instantiate -> units.json ->
# derivations, built and run.
#
#   nix-build tests/instantiate -A check
#
# Attributes:
#   check        builds the plan's root through instantiation and runs it;
#                builds the skipped-test stub; builds the units and runs
#                wrappers with their lists repeated to about 200 KiB, past
#                Linux's 128 KiB limit for one environment string
#   eval-checks  evaluation-time assertions (needs IFD):
#                - BREAKBULK_UNIT of every unit equals what
#                  tests/unit-smoke/default.nix renders directly (with unit
#                  output paths mapped between the two);
#                - re-instantiating from a reformatted plan (a different
#                  instantiate derivation) gives the same unit .drv paths;
#                - a new source view for smokeapp, or a new env value,
#                  leaves the instantiate derivation unchanged, and changes
#                  only the units that use it;
#                - tools, sources and env captures that cannot be built do
#                  not stop instantiation: nothing but the plan and the
#                  instantiate binary is realised before units.json is read;
#                - stubs for predicted roots the plan lacks,
#                  predictedRoots over the fixture's manifests, and
#                  planRoots with the `roots` option's names.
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
  smoke = import ../unit-smoke { inherit pkgs; };
  system = pkgs.stdenv.buildPlatform.system;

  inherit (breakbulk.mkTools pkgs) breakbulk-instantiate;

  # The smoke plan names rustc by a token; a real plan has its store path.
  # Context is dropped, as a plan derivation's output would carry none here.
  planText =
    rustc:
    builtins.unsafeDiscardStringContext (
      builtins.replaceStrings [ "@bb:rustc@" ] [ "${rustc}/bin/rustc" ] (
        builtins.readFile ../unit-smoke/plan.json
      )
    );
  plan = builtins.toFile "plan.json" (planText pkgs.rustc);

  predicted = {
    variant = "dev";
    roots = [
      {
        package = "smokeapp";
        target = "smokeapp";
        kind = "bin";
        test = false;
        platform = "target";
        requiredFeatures = null;
      }
      {
        package = "smokeapp";
        target = "admin-cli";
        kind = "bin";
        test = false;
        platform = "target";
        requiredFeatures = [ "cli" ];
      }
      {
        package = "smokeapp";
        target = "it";
        kind = "test";
        test = true;
        platform = "target";
        requiredFeatures = null;
      }
    ];
  };

  args = {
    breakbulkInstantiate = breakbulk-instantiate;
    inherit system plan;
    sources.workspace = {
      smokelib = smoke.src;
      smokeapp = smoke.src;
    };
    tools = {
      rustc = pkgs.rustc;
      breakbulk-unit = "${smoke.breakbulk-unit}/bin/breakbulk-unit";
      shell = "${pkgs.bash}/bin/bash";
    };
    host.envCapture = smoke.capture;
    target.envCapture = smoke.capture;
    roots = predicted;
    inherit (pkgs) coreutils;
    # No `--remap-path-scope`, as in unit-smoke's direct rendering, which
    # gives no unit a scope (host units would otherwise get one).
    capabilities =
      (breakbulk.toolchainFacts.of {
        inherit pkgs;
        inherit (pkgs) rustc cargo;
      }).capabilities
      // {
        remapPathScope = false;
      };
  };

  inst = breakbulk.instantiate args;
  app = inst.roots."smokeapp/bin/smokeapp";
  run = inst.units.r-smokelib-63aa584f9c6a6c6c;

  ids = lib.attrNames smoke.units;
  drvPaths = i: lib.genAttrs ids (id: i.units.${id}.drvPath);
  outPathsOf = i: lib.concatMap (id: map (o: i.units.${id}.${o}.outPath) i.units.${id}.outputs) ids;

  # --- re-instantiation ------------------------------------------------------

  # The same plan, reformatted: a different file, so a different
  # instantiate derivation that really runs again.
  reformatted = breakbulk.instantiate (
    args
    // {
      plan = builtins.toFile "plan-compact.json" (
        builtins.toJSON (builtins.fromJSON (planText pkgs.rustc))
      );
    }
  );

  # smokeapp gets its own source view; a target env value is added in both.
  withEnv = v: {
    target = {
      envCapture = smoke.capture;
      env.SMOKE_MARKER = v;
    };
  };
  # Env layers given as lists (`{ append; sep; }`) and as values reach the
  # unit as layers 4 and 5, each value with the separator it appends with
  # (empty: it replaces); breakbulk-unit folds them.
  listEnv = breakbulk.instantiate (
    args
    // {
      target = {
        envCapture = smoke.capture;
        env = {
          PATH = {
            append = "${pkgs.hello}/bin";
            sep = ":";
          };
          PKG_CONFIG_PATH = {
            append = "/spec";
            sep = ":";
          };
          SMOKE_MARKER = "spec";
        };
      };
      overrides.smokelib.target.env = {
        PATH = {
          append = "${pkgs.cowsay}/bin";
          sep = ":";
        };
        NIX_CFLAGS_COMPILE = {
          append = "-DFROM_OVERRIDE";
          sep = " ";
        };
        PKG_CONFIG_PATH = "/override";
        SMOKE_MARKER = "override";
      };
    }
  );
  listEnvLib = builtins.fromJSON (
    builtins.unsafeDiscardStringContext (unitText listEnv "c-a0e9aa7440d71279")
  );
  envA = breakbulk.instantiate (args // withEnv "a");
  envB = breakbulk.instantiate (args // withEnv "b \"quoted\"\n");
  appView = breakbulk.instantiate (
    args
    // {
      sources.workspace = args.sources.workspace // {
        smokeapp = builtins.path {
          path = ../unit-smoke/fixture;
          name = "unit-smoke-app-source";
        };
      };
    }
  );

  # Tools, sources and captures that fail to build. Instantiation and the
  # unit .drv paths must not need any of them built.
  broken = name: pkgs.runCommand "broken-${name}" { } "echo ${name} must not be built; exit 1";
  brokenRustc = broken "rustc";
  unbuildable = breakbulk.instantiate (
    args
    // {
      plan = builtins.toFile "plan-broken.json" (planText brokenRustc);
      tools = args.tools // {
        rustc = brokenRustc;
        breakbulk-unit = "${broken "breakbulk-unit"}/bin/breakbulk-unit";
        shell = "${broken "shell"}/bin/bash";
      };
      sources.workspace = {
        smokelib = broken "smokelib-source";
        smokeapp = broken "smokeapp-source";
      };
      host.envCapture = broken "host-capture";
      target.envCapture = broken "target-capture";
    }
  );

  unitText = i: id: i.units.${id}.drvAttrs.BREAKBULK_UNIT;
  changed = a: b: lib.filter (id: a.units.${id}.drvPath != b.units.${id}.drvPath) ids;

  assertions = {
    # The same unit text as direct rendering: map this instantiation's unit
    # output paths to unit-smoke's (its derivations have other names). The
    # remap list is sorted by path, so its order follows the store hashes.
    same-as-direct-rendering = lib.all (
      id:
      let
        parse =
          s:
          let
            j = builtins.fromJSON (builtins.unsafeDiscardStringContext s);
          in
          j // { remap = lib.sort lib.lessThan (j.remap or [ ]); };
      in
      parse (builtins.replaceStrings (outPathsOf inst) (outPathsOf smoke) (unitText inst id))
      == parse (unitText smoke id)
    ) ids;
    names =
      map (id: inst.units.${id}.name) ids == [
        "smokelib-0.1.0-build-script-host"
        "smokelib-0.1.0-lib"
        "smokeapp-0.1.0-bin"
        "smokelib-0.1.0-build-run-debug"
      ];
    stable-across-reinstantiation =
      reformatted.unitsJson.drvPath != inst.unitsJson.drvPath && drvPaths reformatted == drvPaths inst;
    env-values-do-not-rerun-instantiate =
      envA.unitsJson.drvPath == envB.unitsJson.drvPath
      # The build script compiles for the host: unchanged.
      &&
        changed envA envB == [
          "c-a0e9aa7440d71279"
          "c-a6654c0a89d81026"
          "r-smokelib-63aa584f9c6a6c6c"
        ]
      && lib.hasInfix ''"SMOKE_MARKER":{"sep":"","value":"b \"quoted\"\n"}'' (
        unitText envB "c-a6654c0a89d81026"
      );
    env-layers =
      listEnvLib.envLayers == [
        {
          PATH = {
            value = "${pkgs.hello}/bin";
            sep = ":";
          };
          PKG_CONFIG_PATH = {
            value = "/spec";
            sep = ":";
          };
          SMOKE_MARKER = {
            value = "spec";
            sep = "";
          };
        }
        {
          PATH = {
            value = "${pkgs.cowsay}/bin";
            sep = ":";
          };
          NIX_CFLAGS_COMPILE = {
            value = "-DFROM_OVERRIDE";
            sep = " ";
          };
          PKG_CONFIG_PATH = {
            value = "/override";
            sep = "";
          };
          SMOKE_MARKER = {
            value = "override";
            sep = "";
          };
        }
      ]
      # The values keep their context: both PATH entries are inputs.
      &&
        lib.all
          (
            p:
            builtins.getContext (unitText listEnv "c-a0e9aa7440d71279")
              ? ${builtins.unsafeDiscardStringContext p.drvPath}
          )
          [
            pkgs.hello
            pkgs.cowsay
          ];
    source-views-do-not-rerun-instantiate =
      appView.unitsJson.drvPath == inst.unitsJson.drvPath
      && changed inst appView == [ "c-a6654c0a89d81026" ];
    nothing-else-realised = builtins.deepSeq (drvPaths unbuildable) true;
    builder = inst.units.c-a6654c0a89d81026.builder == "${smoke.breakbulk-unit}/bin/breakbulk-unit";
    # A short unit text stays in the environment; the attribute is there
    # all the same.
    no-pass-as-file = inst.units.c-a6654c0a89d81026.drvAttrs.passAsFile == [ ];
    # The fixture's own prediction for the build plan is the one root above.
    predicted-from-manifests =
      (breakbulk.predictedRoots {
        workspaceRoots = breakbulk.roots.workspaceRoots { root = ../unit-smoke/fixture; };
        planKind = "build";
        variant = "dev";
      }) == {
        variant = "dev";
        roots = [ (builtins.head predicted.roots) ];
      };
    # The `roots` option's names replace the prediction; a predicted root
    # keeps its required features and platform, an unpredicted one is on
    # the target unless the entry says otherwise.
    named-roots =
      let
        workspaceRoots = breakbulk.roots.workspaceRoots { root = ../unit-smoke/fixture; };
        args = {
          inherit workspaceRoots;
          planKind = "build";
          variant = "dev";
        };
      in
      (breakbulk.planRoots (
        args
        // {
          names = [
            "smokeapp/bin/smokeapp"
            "other/test/it"
            {
              name = "other/lib-test/other";
              platform = "host";
            }
          ];
        }
      )).roots == [
        (lib.findFirst (r: r.target == "smokeapp") null (breakbulk.predictedRoots args).roots)
        {
          package = "other";
          target = "it";
          kind = "test";
          test = true;
          requiredFeatures = null;
          platform = "target";
        }
        {
          package = "other";
          target = "other";
          kind = "lib";
          test = true;
          requiredFeatures = null;
          platform = "host";
        }
      ];
    # Each root is its wrapper's `root`, named after the plan
    # (`outerName`, as in dynamic-derivation mode); what Cargo built is
    # known at build time (`check`).
    wrappers =
      lib.hasSuffix "-breakbulk-units-smokeapp.bin.smokeapp" app.breakbulkRoot.wrapper
      && builtins.getContext app.breakbulkRoot.wrapper != { };
  };
  failed = lib.attrNames (lib.filterAttrs (_: ok: !ok) assertions);

  # A wrapper whose list `attr` is its own repeated until it is about 200 KiB,
  # the size of deno's clippy plan and over Linux's 128 KiB limit for one
  # environment string (a plan that large has as many distinct units, too
  # many to build here).
  repeated =
    output: attr:
    let
      d = inst.wrappers.${output}.drvAttrs;
      copies = 200 * 1024 / lib.stringLength d.${attr} + 1;
    in
    derivation (d // { ${attr} = lib.concatStrings (lib.replicate copies d.${attr}); });
  longUnits = repeated "units.drv" "units";
  longRuns = repeated "runs.drv" "runs";
in
{
  inherit
    breakbulk-instantiate
    inst
    unbuildable
    assertions
    ;

  eval-checks =
    if failed == [ ] then
      pkgs.runCommand "instantiate-eval-checks" { } "touch $out"
    else
      throw "tests/instantiate: failed: ${lib.concatStringsSep ", " failed}";

  # The root built through instantiation runs, and keeps no source or
  # OUT_DIR path; the skipped-test stub builds and logs its reason.
  check =
    pkgs.runCommand "instantiate-check"
      {
        disallowedReferences = [
          smoke.src
          run.out
        ];
      }
      ''
        mkdir -p $out/bin
        cp ${app}/smokeapp $out/bin/smokeapp
        $out/bin/smokeapp | tee $out/log
        grep -qx 'smoke ok: hello-from-build 42 c=6' $out/log
        grep -q 'smoke_cfg' ${run.flags}/directives.json
        [ "$(readlink ${app.breakbulkRoot.wrapper}/root)" = ${inst.units.c-a6654c0a89d81026.out} ]
        grep -qx '`it` was skipped: .*' ${inst.roots."smokeapp/test/it"}
        grep -qx '`admin-cli` was not built by Cargo in variant `dev`: required features `\[cli\]` not enabled' \
          ${inst.roots."smokeapp/bin/admin-cli".breakbulkRoot.wrapper}/not-built
        [ "$(wc -c < ${longRuns}/runs)" -gt $((128 * 1024)) ]
        [ "$(wc -c < ${longUnits}/units)" -gt $((128 * 1024)) ]
        [ "$(sort -u ${longRuns}/runs)" = "$(cat ${inst.buildScriptRuns.runsFile})" ]
        [ "$(sort -u ${longUnits}/units)" = "$(sort ${inst.allUnits}/units)" ]
      '';
}
