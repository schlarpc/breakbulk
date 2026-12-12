# Instantiation in IFD mode: run `breakbulk-instantiate` over a
# plan in a derivation, import its `units.json`, and turn each entry into a
# unit derivation, and each root's wrapper into a derivation: the same
# root shape as dynamic-derivation mode's (`rootShape`).
#
#   inst = breakbulk.instantiate { ... };
#   inst.units.<unit id>        the unit derivations (fixed point)
#   inst.roots."<package>/<kind>/<target>"
#                               a root (`rootShape`)
#   inst.doctests.<package>     the predicted doctests (`rootShape`)
#   inst.docs                   doc plans: the docs (`cargo doc`'s folder);
#                               null for other plans
#   inst.allUnits               a derivation on every output of every unit
#   inst.buildScriptRuns        { runsFile; }: a file listing the `flags`
#                               output of every build-script run, read at
#                               build time
#   inst.unitsJson              the instantiate derivation (its output is
#                               units.json)
#
# With `members` (a plan several variants' commands share): `inst.members.<id>`
# has each variant's roots, doctests, docs, allUnits, buildScriptRuns,
# units (by the keys its own commands give them), rootUnits, doctestDrvs
# and wrappers, which are what a plan of its own commands gives.
#
# The instantiate derivation sees only names and tool paths, never a value
# with string context: units.json names every input by key, and this file
# substitutes the real value, with its context, for each key. So importing
# units.json realises the plan and the breakbulk-instantiate binary and
# nothing else: no toolchain, crate source, env capture or override value is
# built, and a source edit or a changed env value does not rerun the
# instantiate derivation at all (only the plan's and the keys' changes do).
# See crates/breakbulk-instantiate/src/output.rs for the format.
{
  lib,
  featureGates,
  util,
}:
let
  inherit (builtins)
    fromJSON
    isAttrs
    isPath
    isString
    stringLength
    substring
    toFile
    toJSON
    unsafeDiscardStringContext
    ;

  # A value as a string, keeping its context. Paths are copied to the store
  # (`toString` of a path would give its original location).
  str = v: if isPath v || isAttrs v then "${v}" else toString v;

  # The inside of a JSON string literal; `toJSON` keeps the context.
  jsonInside =
    s:
    let
      j = toJSON s;
    in
    substring 1 (stringLength j - 2) j;

  platforms = [
    "host"
    "target"
  ];

  # What the plan's `empty` references resolve in: repository paths in the
  # units of registry and git crates, which have no source view. This
  # directory, copied with every entry left out. Not nixpkgs'
  # emptyDirectory: that is built with stdenv and changes with nixpkgs,
  # and with it every unit that names it. This store path depends only on
  # its name and its (empty) contents.
  emptyDir = builtins.path {
    name = "empty";
    path = ./.;
    filter = _: _: false;
  };

  # breakbulk_format::plan::RootKind, as it serializes.
  rootKinds = [
    "lib"
    "bin"
    "cdylib"
    "dylib"
    "staticlib"
    "example"
    "test"
    "bench"
  ];
in
rec {
  instantiate =
    {
      # The breakbulk-instantiate package (with bin/breakbulk-instantiate).
      breakbulkInstantiate,
      # The system that builds units, and the one that runs the
      # instantiate derivation (`planning.pkgs`'s, lib/planning.nix).
      system,
      planningSystem ? system,
      # plan.json: a path, or a string such as "${planDrv}/plan.json".
      plan,
      # sources.workspace."<dir relative to the repository root>" = source view
      # sources.workspaceTest."<dir>" = the wider view of that package's test
      #   units (`test.sourceScope`): the compile units plan.json marks
      #   `test`, and doctests
      # sources.workspaceTargets."<dir>"."<kind>/<name>" = the view of
      #   one Cargo target's units, in place of `workspace` for them (a
      #   build-script run's is its script's target)
      # sources.workspaceTestTargets."<dir>"."<kind>/<name>" = the same
      #   in place of `workspaceTest`
      # sources.predicted."<key>" = { spec; value; }: the keys (listed in
      #   workspaceTargets or workspaceTestTargets) whose views source
      #   prediction narrows (`predictSources`): `spec`, breakbulk-predict's
      #   ViewSpec (dynamic-derivation mode makes the view from it), and
      #   `value`, the view (IFD mode; never read in dynamic mode)
      # sources.wrapperConfig."<dir>" = a member's tree of the workspace
      #   wrapper's config files (sourceViews.wrapperConfigTree), for `wrapperConfigVar`
      # sources.wrapperCargo."<dir>" = the `cargo` (in `bin/cargo`) that a
      #   member's units the workspace wrapper runs on get as `CARGO`
      #   (mkMetadataCargo; `variants.<v>.wrapperConfig.cargoMetadata`)
      # sources.removed."<key>" = [ { step; paths; } ... ]: what each
      #   `sources` step (or `predictSources`) left out of the view of
      #   that key, the paths relative to the root (sourceViews.pipeline),
      #   for a hint when a unit fails reading one
      # sources.fallbackRemoved."<key>" = [ … ]: for each key of `predicted`,
      #   what the unit's own view left out, which it sees when prediction
      #   falls back; `predicted."<key>".fellBack` ("true" or "false", IFD
      #   mode; dynamic-derivation mode's outer derivation gives it) says
      #   whether it did
      # sources.crates."<Cargo package id>" = fetched crate source
      sources ? { },
      # Tool name to a store path or a path inside one. Must include
      # `breakbulk-unit` (the builder executable) and `shell` (bash, for root
      # stubs). Every literal store path in the plan must start with one.
      tools,
      # The toolchain spec per platform: env values, and the base env
      # capture (an env.json file) or null.
      host ? { },
      target ? { },
      # overrides."<name>" or ."<name>@<version>" = {
      #   host = { env = { }; envCapture = null; };   # env values: a value
      #   target = { env = { }; envCapture = null; };  # or { append; sep; }
      #   outDirRemove = [ { beside; path; } ];  # buildScript.outDirRemove
      # }
      # with package-wide and per-triple settings already merged per platform.
      overrides ? { },
      # { variant = "<name>"; roots = [ { package; target; kind; test;
      # platform; requiredFeatures; } ]; } (see predictedRoots), or null to take the
      # plan's roots as they are.
      roots ? null,
      # The `--remap-path-scope` of each kind of unit, `{ host; target; test; }`
      # (products.remapScope), each null for every scope. See inputs.rs
      # `RemapScope`.
      remapScope ? { },
      # `sourcePaths = "keep"`: no remaps of breakbulk's own.
      keepSourcePaths ? false,
      # The extensions of the side files that compile units run through a
      # wrapper keep beside their crate files (`variants.<v>.sideFiles`).
      sideFiles ? [ ],
      # The table of build-script failure hints (a JSON file,
      # breakbulk_unit::run::recognize::Table), which every build-script run
      # names, or null for none.
      buildScriptHints ? null,
      # The variable that names a unit's directory in its package's tree of
      # wrapper config files (`sources.wrapperConfig`), on the units the
      # workspace wrapper (the `rustc-workspace-wrapper` tool) runs on.
      wrapperConfigVar ? null,
      # The toolchain's capabilities (`breakbulk.toolchainFacts.of`'s
      # `capabilities`): whether rustc takes `--remap-path-scope`.
      capabilities,
      name ? "breakbulk-units",
      # What the root wrappers are named after (`<outerName>-<output>`, as
      # dynamic-derivation mode's outer derivation names them), and the
      # coreutils they run with.
      outerName ? name,
      coreutils,
      # Test plans: the predicted doctests, package name -> its test
      # configuration (testRuns.doctestConfig: `runners`, `args`, `env`,
      # `postRun`), which its rendered doctest names as input values.
      doctests ? { },
      # A plan of several variants' commands: by id (a variant name), each
      # `{ invocations; roots; doctests; outerName; prefix; planProducts; }`
      # in place of the arguments of those names: its commands (indices
      # into the plan's), its roots and doctests, the name its plan-wide
      # links are named after, and what its wrappers' outputs start with
      # (`outerName` here is what every wrapper's name starts with, so a
      # member's are `<outerName>-<prefix><output>`). Null: the plan is
      # one variant's.
      members ? null,
      # Doc plans: the plan has a docs derivation.
      docs ? false,
      # The derivations made from this plan's roots, as a function of the
      # roots (`roots` of the result): `[ product ] ++ its stages`, for
      # the check that no input names one (`samePlanCheck`).
      planProducts ? _: [ ],
      storeDir ? builtins.storeDir,
      # The record importing units.json is checked against
      # (lib/nix-features.nix; repo.nixFeatures, from mkRepository).
      nixFeatures ? featureGates.standalone { },
    }:
    let
      workspace = sources.workspace or { };
      workspaceTest = sources.workspaceTest or { };
      workspaceTargets = sources.workspaceTargets or { };
      workspaceTestTargets = sources.workspaceTestTargets or { };
      wrapperConfig = sources.wrapperConfig or { };
      wrapperCargo = sources.wrapperCargo or { };
      predicted = sources.predicted or { };
      removed = sources.removed or { };
      # Only those of keys here: instantiation names an input for each.
      fallbackRemoved = lib.filterAttrs (k: _: predicted ? ${k}) (sources.fallbackRemoved or { });
      crates = sources.crates or { };
      spec =
        p:
        {
          env = { };
          envCapture = null;
        }
        // p;
      platformSpec = { inherit host target; };
      ovPlatform = o: p: spec (o.${p} or { });

      # --- the instantiate derivation's inputs: keys and tool paths only ---

      noCtx = v: util.devirtualizeAndDiscard (str v);
      # An env attribute set's inputs: each variable's value under
      # `<valueKey>:<name>`, and the separator it appends with (empty: it
      # replaces) under `<sepKey>:<name>` (breakbulk_unit::env::LayerValue).
      # A value is `{ append; sep; }` or a value (types.nix `envSpec`); which
      # one is read only when the unit is substituted, after units.json,
      # so that a value can be a product of this plan.
      envInputs =
        valueKey: sepKey: env:
        let
          isAppend = v: builtins.isAttrs v && v ? append && !lib.isDerivation v;
        in
        lib.mapAttrs' (k: v: lib.nameValuePair "${valueKey}:${k}" (if isAppend v then v.append else v)) env
        // lib.mapAttrs' (k: v: lib.nameValuePair "${sepKey}:${k}" (if isAppend v then v.sep else "")) env;
      platformJson = s: {
        env = lib.attrNames (spec s).env;
        envCapture = (spec s).envCapture != null;
      };
      sourcesFile = toFile "sources.json" (
        toJSON (
          {
            workspace = lib.attrNames workspace;
            crates = lib.attrNames crates;
          }
          // lib.optionalAttrs (workspaceTest != { }) { workspaceTest = lib.attrNames workspaceTest; }
          // lib.optionalAttrs (workspaceTargets != { }) {
            workspaceTargets = lib.mapAttrs (_: lib.attrNames) workspaceTargets;
          }
          // lib.optionalAttrs (workspaceTestTargets != { }) {
            workspaceTestTargets = lib.mapAttrs (_: lib.attrNames) workspaceTestTargets;
          }
          // lib.optionalAttrs (wrapperConfig != { }) { wrapperConfig = lib.attrNames wrapperConfig; }
          // lib.optionalAttrs (wrapperCargo != { }) { wrapperCargo = lib.attrNames wrapperCargo; }
          // lib.optionalAttrs (removed != { }) { inherit removed; }
          // lib.optionalAttrs (fallbackRemoved != { }) { inherit fallbackRemoved; }
        )
      );
      toolchainsFile = toFile "toolchains.json" (
        toJSON (
          {
            inherit system storeDir;
            inherit capabilities;
            tools = lib.mapAttrs (_: noCtx) tools;
            host = platformJson host;
            target = platformJson target;
          }
          // {
            remapScope = lib.filterAttrs (_: v: v != null) remapScope;
          }
          // lib.optionalAttrs keepSourcePaths { inherit keepSourcePaths; }
          // lib.optionalAttrs (sideFiles != [ ]) { inherit sideFiles; }
          // lib.optionalAttrs (wrapperConfigVar != null) { inherit wrapperConfigVar; }
          // lib.optionalAttrs (buildScriptHints != null) { buildScriptHints = true; }
        )
      );
      overridesFile = toFile "overrides.json" (toJSON {
        packages = lib.mapAttrs (
          _: o:
          lib.genAttrs platforms (p: platformJson (ovPlatform o p))
          // lib.optionalAttrs ((o.outDirRemove or [ ]) != [ ]) { inherit (o) outDirRemove; }
        ) overrides;
      });
      # Each member: one variant's with no id and every command without
      # `members`.
      memberList =
        if members == null then
          [
            {
              id = "";
              invocations = null;
              inherit
                roots
                doctests
                outerName
                planProducts
                ;
              prefix = "";
            }
          ]
        else
          lib.mapAttrsToList (id: m: m // { inherit id; }) members;
      allDoctests = lib.foldl' (acc: m: acc // m.doctests) { } memberList;
      rootListOf = m: if m.roots == null then [ ] else m.roots.roots;
      outerJsonOf =
        m:
        outerOf {
          inherit outerName docs;
          inherit (m) prefix;
          roots = rootListOf m;
          doctests = lib.attrNames m.doctests;
        };
      rootsFile = toFile "roots.json" (toJSON roots);
      outerFile = toFile "outer.json" (toJSON (outerJsonOf (lib.head memberList)));
      membersFile = toFile "members.json" (
        toJSON (
          map (m: {
            inherit (m) id invocations roots;
            outer = outerJsonOf m;
          }) memberList
        )
      );

      unitsJson = derivation {
        name = "${name}.json";
        system = planningSystem;
        builder = "${breakbulkInstantiate}/bin/breakbulk-instantiate";
        args = [
          "--plan"
          plan
          "--sources"
          sourcesFile
          "--toolchains"
          toolchainsFile
          "--overrides"
          overridesFile
        ]
        ++ (
          if members != null then
            [
              "--members"
              membersFile
            ]
          else
            lib.optionals (roots != null) [
              "--roots"
              rootsFile
            ]
            ++ [
              "--outer"
              outerFile
            ]
        );
      };

      json = fromJSON (
        featureGates.readOutput nixFeatures "the units of `${name}` (units.json)" unitsJson
      );

      # --- substitution -----------------------------------------------------

      # Every key units.json may name, with its value as given: a string,
      # path or derivation (`str` gives the value units take).
      givenInputs =
        lib.mapAttrs' (d: v: lib.nameValuePair "src:${d}" v) workspace
        // lib.mapAttrs' (d: v: lib.nameValuePair "test-src:${d}" v) workspaceTest
        // lib.concatMapAttrs (
          d: ts: lib.mapAttrs' (t: v: lib.nameValuePair "src:${d}#${t}" v) ts
        ) workspaceTargets
        // lib.concatMapAttrs (
          d: ts: lib.mapAttrs' (t: v: lib.nameValuePair "test-src:${d}#${t}" v) ts
        ) workspaceTestTargets
        // lib.mapAttrs (_: p: p.value) predicted
        // lib.mapAttrs' (k: p: lib.nameValuePair "fell-back:${k}" p.fellBack) (
          lib.filterAttrs (k: _: fallbackRemoved ? ${k}) predicted
        )
        // lib.mapAttrs' (d: v: lib.nameValuePair "wrapper-config:${d}" v) wrapperConfig
        // lib.mapAttrs' (d: v: lib.nameValuePair "wrapper-cargo:${d}" v) wrapperCargo
        // lib.mapAttrs' (id: v: lib.nameValuePair "crate:${id}" v) crates
        // {
          "empty-dir" = emptyDir;
          "wrapper:coreutils" = coreutils;
        }
        // lib.optionalAttrs (buildScriptHints != null) {
          "build-script-hints" = buildScriptHints;
        }
        # Each doctest's test configuration (lib.rs `keys::doctest`).
        // lib.concatMapAttrs (
          pkg: attrs: lib.mapAttrs' (k: v: lib.nameValuePair "doctest:${pkg}:${k}" v) attrs
        ) allDoctests
        // lib.mapAttrs' (n: v: lib.nameValuePair "tool:${n}" v) tools
        // lib.concatMapAttrs (
          p: s:
          envInputs "env:${p}" "envsep:${p}" (spec s).env
          // lib.optionalAttrs ((spec s).envCapture != null) { "capture:${p}" = (spec s).envCapture; }
        ) platformSpec
        // lib.concatMapAttrs (
          pkg: o:
          lib.concatMapAttrs (
            p: _:
            let
              s = ovPlatform o p;
            in
            envInputs "override:${pkg}:env:${p}" "override:${pkg}:envsep:${p}" s.env
            // lib.optionalAttrs (s.envCapture != null) { "override:${pkg}:capture:${p}" = s.envCapture; }
          ) platformSpec
        ) overrides;
      # Every key units.json may name, with its value (and context).
      inputs = lib.mapAttrs (_: str) givenInputs;
      # Checked once per key, when a unit first takes it.
      checkedInputs = lib.mapAttrs (k: v: samePlanCheck k (checkInput k v)) inputs;

      input =
        set: k:
        set.${k}
          or (throw "breakbulk: units.json names the input `${k}`, which was not given to instantiate");

      # The units, nodes, wrappers and root shape, substituting `values`.
      # Made twice: with the checked inputs (what the result gives), and
      # with the unchecked ones (`raw`), the same derivations, which
      # `samePlanCheck` compares a value with while a unit taking it is
      # being made. The checked ones cannot serve: making the plan's
      # derivations forces every key's check, this one among them.
      substitute =
        values:
        let
          valuesJson = lib.mapAttrs (_: jsonInside) values;
          part =
            p:
            if isString p then
              p
            else if p ? unit then
              # A weak reference names a path the unit reaches through its
              # dependencies' references (their manifests), not as an input.
              (if p.weak or false then unsafeDiscardStringContext else lib.id) drvs.${p.unit}.${p.output}.outPath
            else if p.json or false then
              input valuesJson p.input
            else
              input values p.input;

          value = v: if isAttrs v then lib.concatMapStrings part v.parts else v;

          # A unit always has `passAsFile`, empty when its text is short:
          # were the attribute present only for long texts, the names of a
          # unit's attributes, and so selecting any of its outputs, would
          # need its substituted text, which can name a product of another
          # plan.
          drvAttrs =
            d:
            let
              attrs = lib.mapAttrs (_: value) d.attrs;
            in
            attrs
            // lib.optionalAttrs (d.attrs ? BREAKBULK_UNIT) {
              passAsFile = lib.optional (
                stringLength attrs.BREAKBULK_UNIT > json.passAsFileAbove
              ) "BREAKBULK_UNIT";
            };
          mkDrv = d: derivation (drvAttrs d);

          units =
            assert lib.assertMsg (
              json.version == 5
            ) "breakbulk: units.json version ${toString json.version} is not supported";
            lib.mapAttrs (_: mkDrv) json.units;
          # What parts name: units, and the stubs, doctests and docs the
          # wrappers link (`nodes`, whose keys are no unit ids).
          drvs = units // lib.mapAttrs (_: mkDrv) (json.nodes or { });
          wrappers = lib.mapAttrs (_: mkDrv) (json.wrappers or { });
          shapes = lib.listToAttrs (
            map (
              m:
              lib.nameValuePair m.id (rootShape {
                inherit
                  system
                  coreutils
                  docs
                  ;
                inherit (m) outerName prefix;
                roots = rootListOf m;
                shell = tools.shell;
                doctests = lib.attrNames m.doctests;
                wrapperOf =
                  _: what: output:
                  (wrappers.${output} or (throw "breakbulk: units.json has no wrapper for the ${what}")).outPath;
              })
            ) memberList
          );
        in
        {
          inherit
            units
            drvs
            wrappers
            shapes
            ;
        };
      inherit (substitute checkedInputs)
        units
        drvs
        wrappers
        shapes
        ;
      raw = substitute inputs;

      # The derivations no input may name, by name: the plan's roots and
      # what is made from them (`planProducts`), every member's. Names are
      # known without making a derivation, so a plan derivation is made
      # (from `raw`) only when a value names a derivation of the same name.
      planDrvsByName = lib.groupBy (d: d.name) (
        lib.concatMap (
          m: lib.attrValues raw.shapes.${m.id}.roots ++ m.planProducts raw.shapes.${m.id}.roots
        ) memberList
      );
      # A key's value, or an error when its string context names an output
      # of one of the plan's derivations: dynamic-derivation mode's outer
      # derivation takes every input of the plan, so the plan would
      # depend on itself there. The values settings put in an env capture
      # or a view (their `breakbulkMadeFrom`) are checked with it, since
      # the capture's or view's own context names only itself. A plan
      # derivation that a unit taking the key is part of never gets here:
      # making the value is an infinite recursion already. So of the plain
      # values only a package's env is read: every root's own units take
      # the toolchain's and the target's, and reading the plan's names
      # costs an evaluation of its products.
      packageEnvKey = key: builtins.match "override:[^:]*:env:.*" key != null;
      samePlanCheck =
        key: v:
        let
          given = givenInputs.${key};
          madeFrom = if isAttrs given then given.breakbulkMadeFrom or [ ] else [ ];
          outputsNamed = x: lib.attrNames (lib.filterAttrs (_: c: c ? outputs) (builtins.getContext (str x)));
          # `<store dir>/<32-character hash>-<name>.drv`
          drvName = d: lib.removeSuffix ".drv" (substring 33 (-1) (baseNameOf d));
          ofPlan = lib.filter (
            d: lib.any (c: unsafeDiscardStringContext c.drvPath == d) (planDrvsByName.${drvName d} or [ ])
          ) (lib.concatMap outputsNamed (lib.optional (packageEnvKey key) v ++ madeFrom));
        in
        if ofPlan == [ ] then v else throw (samePlanMessage key outerName (drvName (lib.head ofPlan)));

      # What one member's keys in units.json start with.
      at = id: if id == "" then "" else "${id}:";
      under =
        id: attrs:
        lib.mapAttrs' (k: v: lib.nameValuePair (lib.removePrefix (at id) k) v) (
          lib.filterAttrs (k: _: lib.hasPrefix (at id) k) attrs
        );
      memberOut =
        m:
        let
          nodes = under m.id drvs;
          own = if m.id == "" then units else lib.mapAttrs (_: k: units.${k}) json.members.${m.id};
          shape = shapes.${m.id};
        in
        {
          units = own;
          # The unit derivations, under the name dynamic-derivation mode
          # gives them (explainSharing).
          ifdUnits = own;
          # A member's: each unit's key in `units` to its key in the plan;
          # null for an instantiation of one variant.
          unitKeys = if m.id == "" then null else json.members.${m.id};
          # Test plans: each doctest derivation the wrappers link, by
          # package (their attributes, for tests that run one by hand).
          doctestDrvs = lib.mapAttrs' (k: d: lib.nameValuePair (lib.removePrefix "doctest:" k) d) (
            lib.filterAttrs (k: _: lib.hasPrefix "doctest:" k) nodes
          );
          # Doc plans: the docs derivation the docs' wrapper links.
          docsDrv = nodes.docs or null;
          # Each root's unit output, or null for one Cargo did not build
          # (its wrapper's `root`), for tests and debugging.
          rootUnits = lib.mapAttrs (_: r: if r ? unit then units.${r.unit}.${r.output} else null) (
            if m.id == "" then json.roots else under m.id json.roots
          );
          # The wrapper derivations, by the output name dynamic-derivation
          # mode submits them as (`units.drv`, `<package>.<kind>.<target>.drv`),
          # for tests.
          wrappers =
            let
              o = outerJsonOf m;
              names =
                lib.attrValues o.outputs
                ++ lib.attrValues o.doctests
                ++ [
                  o.units
                  o.runs
                ]
                ++ lib.optional (o ? docs) o.docs;
            in
            lib.listToAttrs (
              map (n: lib.nameValuePair (lib.removePrefix m.prefix n) wrappers.${n}) (
                lib.filter (n: wrappers ? ${n}) names
              )
            );
          inherit (shape)
            roots
            doctests
            docs
            allUnits
            buildScriptRuns
            ;
        };
    in
    lib.optionalAttrs (members == null) (memberOut (lib.head memberList))
    // lib.optionalAttrs (members != null) {
      members = lib.listToAttrs (map (m: lib.nameValuePair m.id (memberOut m)) memberList);
    }
    // {
      inherit unitsJson;
      delivery = "ifd";
      # For dynamic-derivation mode (lib/dynamic.nix), which runs the same
      # instantiation inside its outer derivation: the files given to
      # breakbulk-instantiate, and every input key's value with its context.
      # Neither forces units.json.
      files = {
        inherit
          sourcesFile
          toolchainsFile
          overridesFile
          rootsFile
          outerFile
          membersFile
          ;
      };
      inherit memberList;
      inherit inputs;
      # The predicted views' specs by key, for dynamic-derivation mode's
      # outer derivation, which makes those views itself: `inputs` has
      # them too, but from import from derivation.
      predictedSpecs = lib.mapAttrs (_: p: p.spec) predicted;
      # The keys whose `fell-back:<key>` input the outer derivation gives.
      fellBackKeys = lib.attrNames fallbackRemoved;
    };

  # An input value, or an error when its string context depends on all
  # outputs of a derivation (a `drvPath` string, `builtins.unsafeDiscardOutputDependency`'s
  # opposite): dynamic-derivation mode's outer derivation cannot pass that
  # to a unit (values.json names outputs), so neither mode does.
  checkInput =
    key: v:
    let
      all = lib.attrNames (lib.filterAttrs (_: c: c.allOutputs or false) (builtins.getContext v));
    in
    if all == [ ] then
      v
    else
      throw "breakbulk: the input `${key}` depends on all outputs of ${lib.head all} (a `drvPath` string); a unit cannot take that: name an output's path instead (the derivation itself, or `.out`)";

  # samePlanCheck's error: input `key` of the plan `plan` names `drv` (a
  # derivation name), a root of the plan or made from one.
  samePlanMessage =
    key: plan: drv:
    let
      parts = lib.splitString ":" key;
      at = lib.elemAt parts;
      n = lib.length parts;
      pkg = lib.head (lib.splitString "@" (at 1));
      layers = "`packages.${pkg}`, its `${
        if at 3 == "host" then "forHost" else "forTarget"
      }` or a `target.<triple>` layer";
      setting =
        if at 0 == "override" && n == 5 && at 2 == "env" then
          "the env variable `${at 4}` of ${at 1}'s ${at 3} units (`env` of ${layers})"
        else if at 0 == "override" && n == 4 && at 2 == "capture" then
          "a value in the `inputs` or `nativeInputs` of ${at 1}'s ${at 3} units (${layers})"
        else if lib.hasPrefix "src:" key || lib.hasPrefix "test-src:" key then
          "a `sourceOverlay` value of the package in `${lib.head (lib.splitString "#" (lib.removePrefix "src:" (lib.removePrefix "test-" key)))}`"
        else
          "the input `${key}`";
    in
    "breakbulk: ${setting} names `${drv}`, which the plan `${plan}` builds. That plan's units take this setting, so the plan would depend on itself (an infinite recursion in dynamic-derivation mode). Take the product from another plan: for a package of the same workspace, import `breakbulk.lib.variants.tools { packages = [ … ]; }` in the workspace's `imports` and use `repo.workspaces.<ws>.tools.<pkg>`.";

  # The output name of a root's or doctest's wrapper (`n` a root name, or
  # `<package>/doctest`): `<package>.<kind>.<target>.drv`. A dynamic
  # derivation's output must be a valid derivation name, and both modes
  # name wrappers alike. Package and target names cannot contain `.` or
  # `/`.
  outputName =
    n:
    let
      o = "${lib.replaceStrings [ "/" ] [ "." ] n}.drv";
    in
    if builtins.match "[A-Za-z0-9+._?=-]+" o != null && !(lib.hasPrefix "." o) then
      o
    else
      throw "breakbulk: the root `${n}` has a name that cannot be a derivation output name";

  # outer.json without `leave` or `submit`: every predicted root's wrapper
  # (`roots`, in predictedRoots' shape), each predicted doctest's
  # (`doctests`, package names), the docs' (`docs`), and the `units.drv`
  # and `runs.drv` ones. Root outputs always have a `.` before `.drv`, and
  # package names none, so no two can be named alike.
  outerOf =
    {
      outerName,
      roots,
      doctests,
      docs,
      prefix ? "",
    }:
    {
      name = outerName;
      outputs = lib.listToAttrs (
        map (
          r:
          let
            n = rootName r;
          in
          lib.nameValuePair n "${prefix}${outputName n}"
        ) roots
      );
      doctests = lib.genAttrs doctests (pkg: "${prefix}${outputName "${pkg}/doctest"}");
      units = "${prefix}units.drv";
      runs = "${prefix}runs.drv";
    }
    // lib.optionalAttrs docs { docs = "${prefix}docs.drv"; };

  # What a plan's instantiation gives, from its wrappers, in both delivery
  # modes: each wrapper's output (`wrapperOf package what output`, a store
  # path string; `package` is null for the plan-wide ones) is a directory
  # read at build time (crates/breakbulk-instantiate/src/shape.rs).
  #
  #   roots."<pkg>/<kind>/<target>"   a small derivation symlinking the
  #                        wrapper's `root`, with `breakbulkRoot` = { package;
  #                        target; kind; test; platform; requiredFeatures;
  #                        wrapper; } (the prediction's, which
  #                        instantiation checks against the plan; test runs
  #                        pick their system by `platform`). A product root
  #                        Cargo did not build (required features) fails
  #                        with the reason; a test root's is the stub, which
  #                        succeeds and logs it.
  #   doctests.<pkg>       a small derivation linking the doctest's output
  #                        (its `log`) and printing that log, so that `nix
  #                        log` of it shows the doctests' output; or a log
  #                        saying why the plan has no doctest for the
  #                        package; `breakbulkDoctest`
  #   docs                 the docs derivation's output, or null
  #   allUnits             building it builds every unit of the plan
  #                        (`$out/units` lists their outputs): what check
  #                        variants build
  #   buildScriptRuns      { runsFile; }: a file listing the `flags` output
  #                        of every build-script run of the plan, on both
  #                        platforms, and building nothing else
  rootShape =
    {
      system,
      shell,
      coreutils,
      outerName,
      roots,
      doctests,
      docs,
      wrapperOf,
      # What the wrappers' outputs start with (instantiate's `members`).
      prefix ? "",
    }:
    let
      storeName = s: lib.replaceStrings [ "/" ] [ "-" ] s;
      # The plan-wide links are not named `<outerName>-<output>` like the
      # wrappers they link, nor `<outerName>` like dynamic mode's outer
      # derivation: build output would show two derivations of one name.
      planWide = what: "${outerName}-${what}";
      # Each builder below ends with a builtin (`exit $?`), not the
      # coreutils command: bash runs the last command of `-c` in its own
      # place, coreutils close stdout and stderr just before they exit, and
      # the Nix daemon takes that EOF for the end of the build and SIGKILLs
      # a builder that has not exited yet (NixOS/nix#2176). With the
      # builtin last, bash keeps the log open until it exits itself.
      link =
        name: what: output:
        derivation {
          inherit name system;
          target = wrapperOf null what output;
          builder = shell;
          args = [
            "-c"
            ''${coreutils}/bin/ln -s "$target" "$out"; exit $?''
          ];
        };
      mkRoot =
        r:
        let
          n = rootName r;
          wrapper = wrapperOf r.package "root `${n}`" "${prefix}${outputName n}";
        in
        derivation {
          name = storeName "${r.package}-${r.kind}${
            lib.optionalString (r.test && r.kind != "test") "-test"
          }-${r.target}";
          inherit system wrapper;
          builder = shell;
          # A product root Cargo did not build has no `root`, only the
          # reason (`not-built`): fail with it.
          args = [
            "-c"
            ''
              if [ ! -e "$wrapper/root" ]; then
                printf 'error: %s\n' "$(<"$wrapper/not-built")" >&2
                exit 1
              fi
              ${coreutils}/bin/ln -s "$wrapper/root" "$out"
              exit $?
            ''
          ];
        }
        // {
          breakbulkRoot = {
            inherit (r)
              package
              target
              kind
              test
              platform
              ;
            # Whether Cargo builds the root is known at build time only
            # (the wrapper's `not-built`).
            requiredFeatures = r.requiredFeatures or null;
            inherit wrapper;
          };
        };
      mkDoctest =
        pkg:
        let
          wrapper = wrapperOf pkg "doctest of `${pkg}`" "${prefix}${outputName "${pkg}/doctest"}";
        in
        derivation {
          name = storeName "${pkg}-doctest";
          inherit system wrapper;
          builder = shell;
          args = [
            "-c"
            ''
              if [ -e "$wrapper/root" ]; then
                ${coreutils}/bin/ln -s "$wrapper/root" "$out"
                if [ -e "$out/log" ]; then ${coreutils}/bin/cat "$out/log"; fi
              else
                ${coreutils}/bin/mkdir "$out"
                printf 'skipped: %s\n' "$(<"$wrapper/not-built")" > "$out/log"
                ${coreutils}/bin/cat "$out/log"
              fi
              exit $?
            ''
          ];
        }
        // {
          breakbulkDoctest = {
            package = pkg;
            inherit wrapper;
          };
        };
      docsOut = derivation {
        name = planWide "html";
        inherit system;
        wrapper = wrapperOf null "docs" "${prefix}docs.drv";
        builder = shell;
        args = [
          "-c"
          ''${coreutils}/bin/ln -s "$wrapper/root" "$out"; exit $?''
        ];
      };
      allRuns = link (planWide "build-script-runs") "runs" "${prefix}runs.drv";
    in
    {
      roots = lib.listToAttrs (map (r: lib.nameValuePair (rootName r) (mkRoot r)) roots);
      doctests = lib.genAttrs doctests mkDoctest;
      docs = if docs then docsOut else null;
      allUnits = link (planWide "all-units") "units" "${prefix}units.drv";
      buildScriptRuns = {
        runsFile = "${allRuns}/runs";
      };
    };

  # A root name as instantiation names roots: `<package>/<kind>/<target>`,
  # with `-test` added to the kind of test roots other than test targets
  # (`root_name` in breakbulk-instantiate). Package and target names have
  # no `/`.
  rootNameRegex =
    let
      kinds = lib.concatStringsSep "|" rootKinds;
    in
    "([^/]+)/(${kinds}|(${lib.concatStringsSep "|" (lib.remove "test" rootKinds)})-test)/([^/]+)";

  # A root's name (rootNameRegex) from its predicted form.
  rootName =
    r: "${r.package}/${if r.test && r.kind != "test" then "${r.kind}-test" else r.kind}/${r.target}";

  # The roots of one plan kind, in the shape `instantiate` takes: `names`
  # (the `roots` option's list for the kind) when given, else the
  # prediction from the manifests. An entry of `names` is a root name or
  # `{ name; platform; }`. A bare name, or a null platform, takes the
  # platform the prediction gives that root, else `target`.
  planRoots =
    {
      workspaceRoots,
      planKind,
      variant,
      names ? null,
    }:
    let
      predicted = predictedRoots { inherit workspaceRoots planKind variant; };
      byName = lib.listToAttrs (map (r: lib.nameValuePair (rootName r) r) predicted.roots);
      named =
        e:
        let
          n = if builtins.isString e then e else e.name;
          m = builtins.match rootNameRegex n;
          kind = builtins.elemAt m 1;
          base = lib.removeSuffix "-test" kind;
          p = byName.${n} or { };
          given = if builtins.isAttrs e then e.platform or null else null;
        in
        if m == null then
          throw "breakbulk: `${n}` is not a root name (`<package>/<kind>/<target>`, the kind one of ${lib.concatStringsSep ", " rootKinds}, with `-test` for test roots)"
        else
          {
            package = builtins.elemAt m 0;
            target = builtins.elemAt m 3;
            kind = base;
            test = kind == "test" || base != kind;
            requiredFeatures = p.requiredFeatures or null;
            platform = if given != null then given else p.platform or "target";
          };
    in
    if names == null then
      predicted
    else
      {
        inherit variant;
        roots = map named names;
      };

  # The predicted roots of one plan kind ("build", "test" or "bench"), in the
  # shape `instantiate` takes, from roots.workspaceRoots.
  #
  # A library is a root of a build plan once per linkable crate type
  # (cdylib, dylib, staticlib). In the test and bench plans its own unit-test
  # binary is a root of kind `lib` (`<pkg>/lib-test/<target>`).
  predictedRoots =
    {
      workspaceRoots,
      planKind,
      variant,
    }:
    let
      one =
        pkg: r:
        let
          base = {
            package = pkg;
            target = r.name;
            requiredFeatures = r.requiredFeatures;
            test = r.mode != "build";
            # Cargo builds a target for the build machine (a proc macro's
            # unit tests) as a host unit (`CompileKind::for_target`).
            platform = if r.forHost then "host" else "target";
          };
        in
        if r.kind == "lib" then
          if r.mode == "build" then
            map (k: base // { kind = k; }) (
              lib.filter (k: lib.elem k r.crateTypes) [
                "cdylib"
                "dylib"
                "staticlib"
              ]
            )
          else
            # The library's own test harness (`--test` on the lib target).
            [ (base // { kind = "lib"; }) ]
        else
          [ (base // { inherit (r) kind; }) ];
    in
    {
      inherit variant;
      roots = lib.concatLists (
        lib.mapAttrsToList (pkg: p: lib.concatMap (one pkg) p.roots.${planKind}) workspaceRoots
      );
    };
}
