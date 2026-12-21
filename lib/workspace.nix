# One workspace on one target in one variant: fetch -> skeleton -> vendor
# -> plan -> instantiate -> units -> root products. mkRepository calls it
# once per (workspace, target, variant); it is not exported, and keeps no
# arguments beyond what mkRepository and the planner fixtures need
# (tests/lib/workspace.nix gives it to tests).
#
#   ws = mkWorkspace pkgs {
#     root = ./.;                      # the repository root
#     path = ".";                      # the workspace, relative to root
#     toolchain = { inherit (pkgs) rustc cargo; };
#     # toolchain.capabilities = { remapPathScope = false; };  overrides
#     # (lib/toolchain-facts.nix); null values are ignored
#     target = "x86_64-unknown-linux-gnu";
#     # rustcTarget = ./my-board.json;  with target = "my-board": a `.json`
#     # target spec, passed to Cargo as `<name>.json` (target-traits.nix
#     # rustcTargetArg); `target` names everything else
#     profile = "dev";
#     testProfile = "test";            # the test plan's (default: profile)
#     features = [ ];
#   };
#
#   ws.packages.<bin>          the bin, installed as $out/bin/<bin><exe suffix>
#   ws.roots."<pkg>/<kind>/<target>"   build-plan roots (instantiate.nix rootShape),
#                              e.g. "c/cdylib/c" for a library's cdylib
#   ws.tests."<pkg>/<kind>/<target>"   test-plan roots
#   ws.testBins."<root>"       test-plan roots installed as $out/bin/<target><exe suffix>
#   ws.installExecutable root  a root installed as $out/bin/<target><exe suffix>
#   ws.plans.{build,test,doc}  the plan derivations ($out/plan.json)
#   ws.cargoEnv                the dev shell's cargo-env.json (no planning)
#   ws.units.{build,test,doc}  every unit derivation, by unit id
#   ws.buildScriptRuns.{build,test}   the `flags` outputs of every
#                              build-script run of the plan
#   ws.docs                    the doc plan's docs (`cargo doc`'s folder);
#                              `docsNoDeps = true` (the default) traces
#                              `cargo doc --no-deps`
#   ws.capabilities            the toolchain's capabilities, as the planner
#                              and breakbulk-instantiate get them
#
# Arguments added for mkRepository (lib/repository.nix), all optional:
#   select = [ "<pkg>" ];      plan with -p for each instead of --workspace
#   testSelect = [ "<pkg>" ];  the test plan's -p list (default: select)
#   benchSelect = [ "<pkg>" ]; the bench plan's -p list (default: select)
#   noDefaultFeatures, allFeatures   passed to the planner
#   featureUnification = "selected";  or "package": each plan but the doc
#                              plan traces one Cargo command per selected
#                              package (lib/cargo-commands.nix)
#   variant = "<name>";        the variant's name in root stubs' messages
#   batchName = "<ws>-<triple>";  what derivations several variants share
#                              are named after (default: `name`)
#   sharePlans = true;         whether `planShares` gives keys (below)
#   planned = [ "build" … ];   the plan kinds the variant reads, which
#                              alone get keys (null: every kind)
#   variantSettings = false;   whether a `variant.<v>` layer of some
#                              package's settings applies to this variant
#   batches.<kind> = { plan; inst; }   a plan several variants' commands
#                              share (another variant's `mkBatch`), used in
#                              place of this variant's own; its `inst` has
#                              `members.<variant>`
#   packageOverrides."<name>@<version>" = { host = { env; envCapture; };
#     target = { ... }; }      as breakbulk.instantiate takes them
#   targetEnv = { };           the target spec's env (target units only)
#   planning = { pkgs; tools; toolchain = { rustc; cargo; clippy; };
#     paths; pathsOption; }    where the planning derivations run (the
#                              repository's `planning.pkgs`, lib/planning.nix);
#                              each defaults to the units' own; `paths`,
#                              further store paths with their planning builds
#                              (`toolchain.planning.paths`)
# Path packages outside the workspace root (in the skeleton's closure) get
# source views too, keyed by their directory like members.
#   ws.testRuns.<pkg>.<binary> test-run derivations (lib/test-runs.nix)
#   ws.testApps.<pkg>.<binary> test apps, for `nix run` (lib/test-apps.nix)
#   ws.doctests.<pkg>          doctest derivations
#   ws.checks."test/<pkg>/<binary>", ."doctest/<pkg>"
#                              enabled test runs and doctests, flat
#   ws.planShares.<kind> = { key; member; }   for mkRepository's grouping:
#                              plans of equal `key` (null: never shared)
#                              can be one derivation; `member`, this
#                              variant's part of it
#   ws.mkBatch kind { <variant> = member; … }   that plan, with this
#                              variant's settings: { plan; inst; }
#   ws.commands.<kind>         the variant's Cargo commands of each plan
#                              (lib/cargo-commands.nix), also of a plan
#                              it shares
#   ws.benchRuns.<pkg>.<binary>, ws.benchChecks   with `bench`: the bench
#                              plan's runs, and the enabled ones
#
# Test options (set by mkRepository's module options): `runner` (null or a
# list), `testSystem`, `packages.<name>` (settings with `runs`, each run's
# settings: lib/package-settings.nix), `ca` (default:
# breakbulk.nixFeatures.defaultCa), `nixFeatures` (the record every use of
# a Nix feature is checked against, lib/nix-features.nix),
# `checkout` (the user's checkout of the repository root, for test apps).
{
  lib,
  util,
  lockfile,
  roots,
  sourceViews,
  envCapture,
  skeleton,
  instantiate,
  planRoots,
  mkFetch,
  mkVendor,
  defaultTools,
  mkPlan,
  mkCargoEnv,
  mkMetadataCargo,
  planningLib,
  testRuns,
  testApps,
  dynamic,
  toolchainFacts,
  featureGates,
  targetTraitsLib,
  packageSettings,
  cargoCommands,
  manifest,
}:
pkgs:
{
  root,
  path ? ".",
  toolchain ? { inherit (pkgs) rustc cargo; },
  target ? targetTraitsLib.nativeTriple pkgs,
  rustcTarget ? target,
  profile ? "dev",
  # The test plan's profile in a build variant (lib/cargo-commands.nix);
  # a check variant traces its test plan with `profile`.
  testProfile ? profile,
  features ? [ ],
  fetchArgs ? { },
  configs ? [ ],
  # The variant's Cargo configuration, as the content of a config file
  # (`variants.<v>.cargoConfig`): both plans' Cargo gets it as one
  # `--config` file. Store paths in it reach the units that name them.
  cargoConfig ? { },
  # extraSources.<package name> = [ "<path from the repository root>" ]
  extraSources ? { },
  # packages.<name>: a member's settings, as mkRepository evaluates them
  # (lib/package-settings.nix), every option set, and `runs`, its runs'
  # settings (`runsOf` there); `sources` is the package's list of
  # source-view functions (lib/source-views.nix). A path package without
  # an entry has the options' defaults. Its env captures and env come in
  # `packageOverrides`.
  packages ? { },
  tools ? defaultTools pkgs,
  name ? "breakbulk",
  select ? [ ],
  # The test and bench plans' selections, when they differ
  # (`variants.<v>.tests`, `variants.<v>.benches`).
  testSelect ? select,
  benchSelect ? select,
  noDefaultFeatures ? false,
  allFeatures ? false,
  featureUnification ? "selected",
  variant ? profile,
  batchName ? name,
  sharePlans ? true,
  planned ? null,
  variantSettings ? false,
  batches ? { },
  # The `roots` option: `{ build; test; bench; doctests; }`, each a list
  # that replaces the prediction from the manifests, or null (or absent)
  # to keep it. build, test, bench: root names (`<pkg>/<kind>/<target>`);
  # doctests: the packages whose libraries `cargo test` doc-tests.
  rootNames ? { },
  packageOverrides ? { },
  targetEnv ? { },
  runner ? null,
  testSystem ? null,
  ca ? featureGates.defaultCa,
  checkout ? null,
  # How unit derivations reach Nix: "ifd" (units.json, imported) or
  # "dynamic" (an outer derivation writes them through builder-rpc-v0;
  # lib/dynamic.nix).
  delivery ? "ifd",
  nixFeatures ? featureGates.standalone {
    inherit ca;
    dynamic = delivery == "dynamic";
  },
  # `--remap-path-scope` per kind of unit, `{ host; target; test; }`
  # (products.remapScope; lib/instantiate.nix); null remaps every scope.
  remapScope ? {
    host = null;
    target = null;
    test = null;
  },
  # The table of build-script failure hints, a JSON file
  # (`sysDefaults.buildScriptHints`; lib/instantiate.nix).
  buildScriptHints ? ./build-script-hints.json,
  # The derivations made from the build plan's roots, a function of them
  # (instantiate's `planProducts`): mkRepository passes the products
  # and their stages.
  planProducts ? _: [ ],
  # How source paths are hidden (`workspaces.<ws>.sourcePaths`): "auto",
  # "cargo", "remap" or "keep".
  sourcePaths ? "auto",
  # The target's traits (lib/target-traits.nix `resolve`); mkRepository
  # passes them with the user's `targets.<triple>.traits` merged in.
  traits ? targetTraitsLib.resolve { triple = target; },
  # How test processes find shared libraries ({ var; sep; } or null;
  # lib/test-runs.nix dylibPathOf): mkRepository passes the runner's.
  testDylibPath ? testRuns.dylibPathOf { inherit traits runner; },
  # The target's package set for the stages of test-run binaries (or
  # null; lib/test-runs.nix testPlatforms): mkRepository passes
  # `targets.<triple>.packageSet`.
  testPackageSet ? if target == targetTraitsLib.nativeTriple pkgs then pkgs else null,
  # The test settings of the build machine's triple, { triple; runner;
  # testSystem; dylibPath; }, which host units' tests (a proc macro's) run
  # with (lib/test-runs.nix testPlatforms): mkRepository passes the native
  # target's.
  hostTest ? testRuns.defaultHost {
    inherit
      pkgs
      target
      runner
      testSystem
      ;
    dylibPath = testDylibPath;
  },
  # Variants (lib/variants.nix): `mode` is build or check, which picks
  # the Cargo command of each plan (lib/cargo-commands.nix).
  # `rustcWrapper` and `rustcWorkspaceWrapper` are Cargo's
  # `build.rustc-wrapper` and `build.rustc-workspace-wrapper` (executable
  # paths, or null), each checked against rustc's sysroot (`variantOption`,
  # where they are set, is named when one does not match). `wrapperEnv`:
  # env kept only on the units the workspace wrapper runs on.
  # `wrapperConfig`: `{ search; dirVar; workingDirFiles; }`, the files the
  # workspace wrapper reads (`variants.<v>.wrapperConfig`). `sideFiles`:
  # the extensions of the files a wrapper writes beside a crate file that
  # its unit keeps there. `bench` adds a bench plan (`cargo bench
  # --no-run`): ws.benches, ws.plans.bench, ws.units.bench.
  mode ? "build",
  rustcWrapper ? null,
  rustcWorkspaceWrapper ? null,
  wrapperEnv ? { },
  wrapperConfig ? { },
  variantOption ? null,
  sideFiles ? [ ],
  bench ? false,
  # The doc plan's `cargo doc --no-deps` (`variants.<v>.docs.noDeps`).
  docsNoDeps ? true,
  # The target's toolchain spec (from lib/repository.nix):
  #   spec = { rustflags; linker; hostLinker; }  for the planner (mkPlan)
  #   specTools.<name> = <store path>  tool paths the spec puts in the plan
  #   hostEnv = { };                    the host spec's env (host units only)
  #   targetPackageSet                  the target units' env capture's pkgs
  #   targetStdenv, hostStdenv          the captures' stdenvs (null: the sets')
  spec ? null,
  specTools ? { },
  hostEnv ? { },
  targetPackageSet ? pkgs,
  targetStdenv ? null,
  hostStdenv ? null,
  # The workspace's vendor directory (mkVendor) for planning, and the one
  # for the units' system; mkRepository passes them once per workspace, so
  # its targets and variants do not each evaluate them again.
  vendor ? null,
  unitVendor ? null,
  # The package set, breakbulk's tools and the toolchain planning runs
  # with (lib/planning.nix); the units' own by default.
  planning ? { },
  # The toolchain of the host units (`{ rustc; cargo; clippy; }`), when
  # `toolchain` adds a standard library to it (lib/target-toolchain.nix):
  # the plan names it in their place.
  hostToolchain ? toolchain,
}:
let
  wsDir = util.normalizeRel path;
  # The settings of a package that `packages` does not list, with its
  # runs' (lib/package-settings.nix).
  defaultSettings =
    let
      e = packageSettings.evaluate {
        layers = [ ];
        defaults = packageSettings.contextDefaults { inherit ca; };
      };
    in
    e.config // { inherit (e) runs; };
  system = pkgs.stdenv.buildPlatform.system;

  planningPkgs = planning.pkgs or pkgs;
  planningTools = planning.tools or tools;
  planningToolchain = planning.toolchain or toolchain;
  planningSystem = planningPkgs.stdenv.buildPlatform.system;

  fetch = mkFetch pkgs fetchArgs;
  lockPath = root + "/${util.joinRel wsDir "Cargo.lock"}";
  entries = lockfile.read lockPath;
  unusedPatches = lockfile.readUnusedPatches lockPath;
  vendored =
    if vendor != null then
      vendor
    else
      mkVendor planningPkgs {
        fetch = mkFetch planningPkgs fetchArgs;
        inherit entries unusedPatches;
      };
  skel = skeleton.mkSkeleton planningPkgs { inherit root wsDir; };

  # Cargo's package id for a lockfile entry: the source (for git, with its
  # `git+` protocol and reference query, without the locked revision), then
  # `#name@version`, or `#version` alone when the name equals the URL's last
  # path segment (cargo-util-schemas 0.11.0, `core/package_id_spec.rs`,
  # `impl Display for PackageIdSpec`), as for a git dependency on
  # github.com/<owner>/<crate>.
  crateId =
    e:
    let
      url = lib.head (lib.splitString "?" (lib.removePrefix "sparse+" e.parsed.url));
      parts = lib.splitString "/" url;
      # scheme:, "", host, path segments…; a URL without a path has the
      # single empty segment.
      last = if lib.length parts > 3 then lib.last parts else "";
      base = if e.parsed.kind == "git" then "git+${e.parsed.id}" else e.source;
    in
    if last == e.name then "${base}#${e.version}" else "${base}#${e.name}@${e.version}";
  crates = lib.listToAttrs (
    map (e: lib.nameValuePair (crateId e) (fetch.crateSource e).path) (lockfile.remoteEntries entries)
  );
  # Each package's settings for its views: `extraSources` and those of
  # `packages.<name>` (`test`, `sources`).
  viewSettings = name: (packages.${name} or { }) // { extraSources = extraSources.${name} or [ ]; };
  views = sourceViews.workspaceViews {
    inherit root wsDir;
    packages = lib.genAttrs (lib.attrNames packages ++ lib.attrNames extraSources) viewSettings;
    targetsOf = dir: memberTargets.${dir} or [ ];
    extraKeep = workingDirFiles wsDir;
    # A package outside the workspace root needs none in its base view:
    # its working directory is its own directory, which its view holds.
    extraFiles = workingDirFiles wsDir;
    runCommand = pkgs.runCommandLocal;
    inherit predictOne;
  };
  # A package with a `sourceOverlay` has its predicted views made by a
  # derivation each, with the overlay on top. Not with the others' (one
  # derivation over every predicted view, imported at evaluation, or the
  # outer derivation's in dynamic-derivation mode): the overlay is a
  # derivation over the predicted view, which those make too late for
  # instantiation to name. With `ca`, a view whose files stay the same
  # leaves its units unchanged.
  predictOne =
    spec:
    derivation (
      {
        name = util.sourceViewName;
        inherit system;
        builder = "${tools.breakbulk-predict}/bin/breakbulk-predict";
        args = [
          "--one"
          (builtins.toFile "predict.json" (builtins.toJSON (spec // { key = "source"; })))
          "--out"
          (placeholder "out")
        ];
      }
      // lib.optionalAttrs ca (
        featureGates.caAttrs nixFeatures "the predicted views of `${name}`'s overlaid packages (`ca`)"
      )
    );
  # The files the workspace wrapper reads from the compiles' working
  # directory (`cwd`: the workspace root for a member, the package
  # directory for a package outside it), in every view, predicted or not:
  # clippy's `lint_groups_priority` reads `Cargo.toml` there, and skips the
  # lint without a word when it is missing. The base view, not only a
  # predicted keep: a predicted view can only narrow its base.
  workingDirFiles =
    cwd:
    lib.optionals (rustcWorkspaceWrapper != null) (
      map (util.joinRel cwd) (wrapperConfig.workingDirFiles or [ ])
    );
  memberTargets = lib.listToAttrs (
    map (p: lib.nameValuePair p.dir p.targets) (lib.attrValues wsRoots)
  );
  # Path packages Cargo loads from outside the workspace root.
  closureDirs = skel.passthru.description.packages;
  memberDirs = lib.catAttrs "dir" (lib.attrValues views);
  outsideViews = lib.genAttrs (lib.filter (d: !(lib.elem d memberDirs)) closureDirs) (
    dir:
    let
      pkgName =
        (builtins.fromTOML (builtins.readFile (root + "/${util.joinRel dir "Cargo.toml"}"))).package.name;
    in
    # Not tested, so no test view; test-only paths still stay out.
    sourceViews.packageViews {
      inherit root;
      name = pkgName;
      pkgDir = dir;
      memberDirs = closureDirs;
      settings = viewSettings pkgName;
      # No per-target views for a package whose targets cannot be
      # predicted (outsideRoots' note): the package's view stands in.
      targets =
        let
          r = builtins.tryEval (lib.deepSeq outsideRoots.${pkgName}.targets outsideRoots.${pkgName}.targets);
        in
        if outsideRoots ? ${pkgName} && r.success then r.value else [ ];
      tested = false;
      runCommand = pkgs.runCommandLocal;
      # No `extraKeep`: Cargo runs the workspace wrapper on members only,
      # and keeping its files here would make this package's units differ
      # from the same units in a variant without the wrapper.
      inherit predictOne;
    }
    // {
      name = pkgName;
    }
  );
  allViews = lib.mapAttrs' (n: v: lib.nameValuePair v.dir (v // { name = n; })) views // outsideViews;
  # The views a plan's units can read, by directory (instantiate's
  # `sources.workspace`), and the members' views of their test units
  # (`sources.workspaceTest`): those of the packages the plan can contain
  # (`canContain`), for the reason `overridesFor` gives: a view can name a
  # product (`sourceOverlay`).
  viewsFor =
    reach:
    let
      keep = lib.filterAttrs (_: v: canContain reach v.name) allViews;
    in
    {
      workspace = lib.mapAttrs (_: v: v.src) keep;
      workspaceTest = lib.mapAttrs (_: v: v.testSrc) (lib.filterAttrs (_: v: v ? testSrc) keep);
      # A predicted view's key is listed with the view it narrows as its
      # value; instantiate's `sources.predicted` gives the predicted one.
      workspaceTargets = lib.filterAttrs (_: ts: ts != { }) (lib.mapAttrs (_: v: v.targetSrc) keep);
      workspaceTestTargets = lib.filterAttrs (_: ts: ts != { }) (
        lib.mapAttrs (_: v: v.targetTestSrc or { }) keep
      );
      # What each view left out, by key (instantiate's
      # `sources.removed`), for hints.
      removed = lib.filterAttrs (_: r: r != [ ]) (byKey (v: v.removed) keep);
      # For each predicted view, what the unit's own view left out, by key
      # (instantiate's `sources.fallbackRemoved`): empty lists too, which
      # say that the view is predicted.
      fallbackRemoved = byKey (v: v.fallbackRemoved or { }) keep;
    };
  # A package-view attribute (`{ build; test; }`, each by identity, `""`
  # for the package's own) of each view of `views`, by instantiation key.
  byKey =
    field: views:
    lib.concatMapAttrs (
      dir: v:
      let
        at =
          prefix: rs:
          lib.mapAttrs' (
            i: r: lib.nameValuePair (if i == "" then "${prefix}:${dir}" else "${prefix}:${dir}#${i}") r
          ) rs;
      in
      at "src" ((field v).build or { }) // at "test-src" ((field v).test or { })
    ) views;
  # Predicted views (`predictSources`), by instantiation key: `spec`, what
  # breakbulk-predict narrows; `value`, the view, from one derivation over
  # every predicted view of the workspace (import from derivation); and
  # `fellBack`, "true" when prediction fell back, from the same.
  # Dynamic-derivation mode's outer derivation makes the views from the
  # specs instead and never reads `value` or `fellBack`. A view whose
  # prediction falls back is the view it would have narrowed.
  specsByKey =
    field:
    lib.concatMapAttrs (
      dir: v:
      let
        at = prefix: specs: lib.mapAttrs' (t: spec: lib.nameValuePair "${prefix}:${dir}#${t}" spec) specs;
      in
      at "src" (v.${field}.build or { }) // at "test-src" (v.${field}.test or { })
    ) allViews;
  predictedAll = specsByKey "predicted";
  # `explainPredictions`: what each predicted unit's view holds, or why it
  # falls back, as text. A derivation of its own, not predictOut's
  # result.json: it covers `sourceOverlay` packages, whose views predictOut
  # does not make, and reads the same in both delivery modes.
  explainPredictions = derivation {
    name = "${name}-explain-predictions";
    system = planningSystem;
    builder = "${planningTools.breakbulk-predict}/bin/breakbulk-predict";
    args = [
      "--explain"
      (builtins.toFile "predict.json" (
        builtins.toJSON (
          lib.mapAttrsToList (key: spec: removeAttrs spec [ "fallback" ] // { inherit key; }) (
            specsByKey "explained"
          )
        )
      ))
      "--out"
      (placeholder "out")
    ];
  };
  # Named after `batchName`: variants with the same views have one.
  predictOut = derivation {
    name = "${batchName}-predicted-views";
    system = planningSystem;
    builder = "${planningTools.breakbulk-predict}/bin/breakbulk-predict";
    args = [
      "--spec"
      # Without each view's fallback, which this derivation does not read:
      # a view prediction narrows need not be made unless it falls back.
      (builtins.toFile "predict.json" (
        builtins.toJSON (
          lib.mapAttrsToList (key: spec: removeAttrs spec [ "fallback" ] // { inherit key; }) predictedAll
        )
      ))
      "--out"
      (placeholder "out")
    ];
  };
  # In dynamic-derivation mode only `repo.explainSharing` reaches this
  # read (through IFD mode's units), and it imports by design, outside the
  # record; the outputs never read `value` there.
  predictResult = builtins.fromJSON (
    featureGates.readOutput (
      if nixFeatures.dynamicDerivations or false then
        nixFeatures // { importFromDerivation = true; }
      else
        nixFeatures
    ) "the predicted views of `${name}`" "${predictOut}/result.json"
  );
  predictedFor =
    kind: reach:
    let
      dirs = lib.attrNames (lib.filterAttrs (_: v: canContain reach v.name) allViews);
    in
    lib.mapAttrs
      (key: spec: {
        inherit spec;
        value =
          let
            r = predictResult.${key};
          in
          if r ? view then
            builtins.path {
              path = "${predictOut}/${r.view}";
              name = util.sourceViewName;
            }
          else
            spec.fallback;
        fellBack = if predictResult.${key} ? view then "false" else "true";
      })
      (
        lib.filterAttrs (
          key: _:
          let
            m = builtins.match "([a-z-]+):([^#]*)#.*" key;
          in
          lib.elem (lib.elemAt m 1) dirs && (lib.head m == "src" || kind == "test" || kind == "bench")
        ) predictedAll
      );
  # With a workspace wrapper whose `wrapperConfig` names a variable: each
  # member's tree of the wrapper's config files, by directory
  # (instantiate's `sources.wrapperConfig`).
  wrapperConfigTrees =
    lib.optionalAttrs (rustcWorkspaceWrapper != null && wrapperConfig.dirVar or null != null)
      (
        lib.genAttrs memberDirs (
          dir:
          sourceViews.wrapperConfigTree {
            inherit root;
            pkgDir = dir;
            names = wrapperConfig.search or [ ];
          }
        )
      );

  # With a workspace wrapper whose `wrapperConfig.cargoMetadata` selects
  # members: the `cargo` that answers `cargo metadata` for this workspace,
  # by the directory of each selected member (instantiate's
  # `sources.wrapperCargo`).
  wrapperCargo =
    let
      select = wrapperConfig.cargoMetadata or false;
      readToml = dir: builtins.fromTOML (builtins.readFile (root + "/${util.joinRel dir "Cargo.toml"}"));
      wsLints = ((readToml wsDir).workspace or { }).lints or { };
      lintsOf =
        m:
        let
          own = m.lints or { };
        in
        if own.workspace or false then wsLints else own;
      selected = lib.filterAttrs (
        name: v:
        if builtins.isBool select then
          select
        else
          select {
            inherit name;
            inherit (v) dir;
            lints = lintsOf (readToml v.dir);
          }
      ) views;
      # Built and run on the units' system, as the units that take it.
      cargo = mkMetadataCargo pkgs {
        skeleton = skeleton.mkSkeleton pkgs { inherit root wsDir; };
        vendor =
          if unitVendor != null then unitVendor else mkVendor pkgs { inherit fetch entries unusedPatches; };
        inherit wsDir;
        inherit (toolchain) cargo rustc;
      };
    in
    lib.optionalAttrs (rustcWorkspaceWrapper != null) (
      lib.mapAttrs' (_: v: lib.nameValuePair v.dir cargo) selected
    );

  # The package directory of each test binary's run view, by package name
  # and `<kind>/<name>`, or null when the run reads its package's test
  # view. Test runs use it as their working directory and runtime
  # CARGO_MANIFEST_DIR.
  runDirs = lib.mapAttrs (_: v: v.runDirs) views;
  # What each test binary's run view left out, by package name and
  # `<kind>/<name>`, for the hints of a failed run.
  runRemoved = lib.mapAttrs (
    _: v: lib.mapAttrs (_: own: own ++ elsewhere v.removed.build."") v.runRemoved
  ) views;
  # What the view of a package's non-test units left out, for a path into
  # that view from a unit with another view (a library builds a path from
  # its `CARGO_MANIFEST_DIR`, and its test reads it).
  elsewhere = map (r: r // { elsewhere = true; });

  # `packages` with the function values of their test env applied
  # (testRuns.resolveTestEnv) for one kind of run. `filesOf` gives the
  # files such a run of a package reads, from the package's views, and
  # `workspaceRoot` is the package's Cargo workspace root in them: this
  # workspace's for a member; for a path package outside it, the
  # workspace it belongs to, else its own directory. Test runs read the
  # "run" view, doctests and test apps the test view, a test app with
  # `checkout` the checkout. A package outside the workspace has only its
  # "build" view, which its test units read.
  closureWsRoots = (skeleton.packageClosure { inherit root wsDir; }).wsRootOf;
  testEnvIn =
    filesOf:
    testRuns.resolveTestEnv (lib.mapAttrs' (
      dir: v:
      let
        d = if views ? ${v.name} then wsDir else closureWsRoots.${dir} or null;
        rel = if d == null then dir else d;
      in
      lib.nameValuePair v.name {
        workspaceRoot = if rel == "" then filesOf v else "${filesOf v}/${rel}";
      }
    ) allViews) settingsByName;
  # Every path package's settings, by name.
  settingsByName = lib.mapAttrs' (
    _: v: lib.nameValuePair v.name (packages.${v.name} or defaultSettings)
  ) allViews;
  runPackages = testEnvIn (v: "${v.runSrc or v.src}");
  viewPackages = testEnvIn (v: "${v.testSrc or v.src}");
  appPackages =
    if checkout == null then viewPackages else testEnvIn (_: lib.removeSuffix "/" (toString checkout));

  # What the toolchain can do (lib/toolchain-facts.nix), with the
  # toolchain's own overrides: the one place the planner's and
  # breakbulk-instantiate's capabilities come from.
  capabilities =
    (toolchainFacts.of {
      inherit pkgs nixFeatures;
      inherit (toolchain) rustc cargo;
      capabilities = toolchain.capabilities or { };
      planning = {
        pkgs = planningPkgs;
        inherit (planningToolchain) rustc cargo;
      };
    }).capabilities;

  # Check variants link nothing: no roots, no test runs.
  checking = mode == "check";

  # The plans the variant traces, each with its Cargo command, profile,
  # selection and whether it runs the wrappers (lib/cargo-commands.nix).
  commands = cargoCommands.plans {
    inherit
      mode
      profile
      testProfile
      select
      testSelect
      benchSelect
      bench
      docsNoDeps
      features
      noDefaultFeatures
      allFeatures
      featureUnification
      ;
    # What each member accepts as a feature, for its own command's share
    # of the variant's features.
    members = lib.mapAttrs (_: p: manifest.featureFacts (manifest.readManifest root p.dir)) wsRoots;
  };

  # breakbulk-plan's `--trim-paths`.
  trimPaths =
    {
      auto = "auto";
      cargo = "on";
      remap = "off";
      keep = "off";
    }
    .${sourcePaths};

  # Written here rather than by `pkgs.formats.toml`, a derivation that
  # planning would wait for. Without context, as the spec's file:
  # planning never runs what it names, and the units that name a store
  # path get it as a tool (`cargoConfigTools`).
  cargoConfigText = util.toTOML cargoConfig;
  cargoConfigFile =
    if cargoConfig == { } then
      null
    else
      builtins.toFile "breakbulk-cargo-config.toml" (util.devirtualizeAndDiscard cargoConfigText);
  cargoConfigTools = lib.listToAttrs (
    lib.imap0 (i: p: lib.nameValuePair "cargo-config-${toString i}" p) (
      util.storePathsIn cargoConfigText
    )
  );

  # The build machine's dynamic-library path variable, `{ var; sep; }`
  # from its target traits: Cargo ran every recorded process with it, and
  # every unit's process reads it (the plan's `dylibPath`).
  buildDylibPath =
    let
      d = testRuns.dylibPathOf {
        traits = targetTraitsLib.resolve { triple = targetTraitsLib.nativeTriple pkgs; };
      };
    in
    if d == null then throw "breakbulk: the build machine has no dynamic-library path variable" else d;

  # The plan of kind `kind` tracing `invocations`, named after `name'`
  # (with `variantOption'` in the planner's messages).
  planFor =
    kind: invocations: name': variantOption':
    let
      c = commands.${kind};
      p = planningLib.forPlan {
        inherit pkgs planningPkgs toolchain;
        planning = planningToolchain;
        host = hostToolchain;
        rustcWrapper = if c.wrappers then rustcWrapper else null;
        rustcWorkspaceWrapper = if c.wrappers then rustcWorkspaceWrapper else null;
        variantOption = if variantOption != null then variantOption else "the variant";
        paths = planning.paths or [ ];
        pathsOption = planning.pathsOption or "toolchain.planning.paths";
        extraPaths = lib.optional (rustcTargetArg.storePath != null) {
          unit = rustcTargetArg.storePath;
          planning = planningTargetArg.storePath;
        };
      };
    in
    mkPlan planningPkgs {
      dylibPath = buildDylibPath;
      vendor = vendored;
      tools = planningTools;
      inherit (p) host storePaths hostStorePaths;
      inherit
        mode
        kind
        configs
        wsDir
        spec
        trimPaths
        invocations
        ;
      variantOption = variantOption';
      inherit (c) argv profile;
      target = planningTargetArg.arg;
      cargoConfig = cargoConfigFile;
      rustcWrapper = p.rustcWrapper or null;
      rustcWorkspaceWrapper = p.rustcWorkspaceWrapper or null;
      wrapperEnv = if c.wrappers && rustcWorkspaceWrapper != null then wrapperEnv else { };
      inherit (planningToolchain) cargo rustc;
      inherit capabilities;
      skeleton = skel;
      name = "${name'}-plan";
    };
  ownPlans = lib.mapAttrs (kind: c: planFor kind c.invocations name variantOption) commands;
  plans = lib.mapAttrs (kind: p: if batches ? ${kind} then batches.${kind}.plan else p) ownPlans;

  captures = {
    host = envCapture.base {
      inherit pkgs;
      platform = "host";
      stdenv = hostStdenv;
    };
    target = envCapture.base {
      pkgs = targetPackageSet;
      platform = "target";
      stdenv = targetStdenv;
    };
  };

  wsRoots = roots.workspaceRoots { inherit root wsDir; };
  # The predicted roots of a plan kind: every member's, and those of the
  # selected path packages outside the workspace. A member's roots are
  # predicted whatever the selection (the unselected ones are stubs); an
  # outside package's only when selected, since a plan without it has none.
  outsideRoots = skeleton.outsideRoots { inherit root wsDir; };
  # A plan's `-p` list (`[ ]`: `--workspace`).
  selectOf = kind: commands.${kind}.packages;
  rootsOf =
    kind:
    let
      sel = selectOf kind;
    in
    wsRoots // lib.filterAttrs (n: _: lib.elem n sel && !(wsRoots ? ${n})) outsideRoots;

  rustcTargetArg = targetTraitsLib.rustcTargetArg {
    inherit pkgs rustcTarget;
    name = target;
  };
  planningTargetArg = targetTraitsLib.rustcTargetArg {
    pkgs = planningPkgs;
    inherit rustcTarget;
    name = target;
  };

  # The toolchain's packages whose store paths a plan can name: rustc, its
  # sysroot (which Cargo puts on build scripts' library path), cargo, and
  # a rust-overlay toolchain's components (it is a symlinkJoin of them, and
  # Cargo records its own resolved path, `CARGO`, which lies in one).
  toolchainTools =
    prefix: tc:
    {
      "${prefix}rustc" = tc.rustc;
      "${prefix}rustc-sysroot" = tc.rustc.unwrapped or tc.rustc;
      "${prefix}cargo" = tc.cargo;
    }
    // lib.listToAttrs (
      lib.imap0 (i: p: lib.nameValuePair "${prefix}toolchain-component-${toString i}" p) (
        lib.unique ((tc.rustc.paths or [ ]) ++ (tc.cargo.paths or [ ]))
      )
    );
  hostDiffers = lib.any (n: hostToolchain.${n} != toolchain.${n}) [
    "rustc"
    "cargo"
  ];
  unitTools =
    toolchainTools "" toolchain
    # A path both toolchains have keeps its one name.
    // lib.optionalAttrs hostDiffers (
      lib.filterAttrs (
        _: p: !(lib.elem "${p}" (map (q: "${q}") (lib.attrValues (toolchainTools "" toolchain))))
      ) (toolchainTools "host-" hostToolchain)
    )
    // {
      breakbulk-unit = "${tools.breakbulk-unit}/bin/breakbulk-unit";
      breakbulk-doctest = "${tools.breakbulk-doctest}/bin/breakbulk-doctest";
      breakbulk-docs = "${tools.breakbulk-docs}/bin/breakbulk-docs";
      shell = "${pkgs.bash}/bin/bash";
    }
    // specTools
    // lib.optionalAttrs (rustcTargetArg.storePath != null) {
      rustc-target-spec = rustcTargetArg.storePath;
    }
    // cargoConfigTools
    // lib.optionalAttrs (rustcWrapper != null) { rustc-wrapper = "${rustcWrapper}"; }
    // lib.optionalAttrs (rustcWorkspaceWrapper != null) {
      rustc-workspace-wrapper = "${rustcWorkspaceWrapper}";
    };

  # Test runs also get breakbulk-hints, for their hints after a failure.
  # Not in `unitTools`, which instantiation reads: a breakbulk-hints change
  # would then re-instantiate every plan.
  testRunTools =
    unitTools
    // lib.optionalAttrs (tools ? breakbulk-hints) {
      breakbulk-hints = "${tools.breakbulk-hints}/bin/breakbulk-hints";
    };

  # The Rust toolchain's own store paths (rustc, its sysroot, cargo, and a
  # rust-overlay toolchain's components, rust-src among them), which no
  # product should reference: products' noSourceReferences looks for them.
  toolchainPaths = lib.unique (
    lib.attrValues (toolchainTools "" toolchain) ++ lib.attrValues (toolchainTools "" hostToolchain)
  );

  isDynamic = delivery == "dynamic";
  # Dynamic-derivation mode's builder, for the planning system.
  breakbulkDrv = planningTools.breakbulk-drv or (dynamic.mkBreakbulkDrv planningPkgs);
  # The libraries `cargo test` doc-tests (roots.nix `doc`, or
  # `rootNames.doctests`) among the selected packages: the test plan's
  # instantiation gives each a doctest wrapper, with its test
  # configuration (testRuns.doctestConfig), so it must know them up front.
  predictedDoctests = lib.filterAttrs (n: _: testSelect == [ ] || lib.elem n testSelect) (
    if rootNames.doctests or null != null then
      lib.genAttrs rootNames.doctests (_: { })
    else
      lib.filterAttrs (_: p: p.roots.doc != [ ]) (rootsOf "test")
  );
  # The package settings a plan's units can read: those of the packages the
  # plan can contain, which are its selection and everything Cargo.lock
  # says they depend on (any kind, any feature: a superset of the plan).
  # Not every package's: in dynamic-derivation mode the outer derivation
  # takes every value it is given as an input, so another package's
  # `env.X = <a product of this target>` would make the plan depend on
  # itself. A name Cargo.lock does not have (the standard library's
  # crates under -Zbuild-std) is kept.
  lockDeps = lib.foldl' (
    acc: e:
    acc
    // {
      ${e.name} = (acc.${e.name} or [ ]) ++ map (d: lib.head (lib.splitString " " d)) e.dependencies;
    }
  ) { } entries;
  # What a selection (`[ ]`: the workspace) can contain, for `canContain`:
  # null for everything.
  reachable =
    sel:
    if sel == [ ] then
      null
    else
      lib.listToAttrs (
        map (x: lib.nameValuePair x.key true) (
          builtins.genericClosure {
            startSet = map (n: { key = n; }) sel;
            operator = x: map (n: { key = n; }) (lockDeps.${x.key} or [ ]);
          }
        )
      );
  reachableFrom = lib.mapAttrs (kind: _: reachable (selectOf kind)) commands;
  canContain = reach: n: reach == null || reach ? ${n} || !(lockDeps ? ${n});
  overridesFor =
    reach:
    lib.filterAttrs (k: _: canContain reach (lib.head (lib.splitString "@" k))) (packageOverrides);

  # This variant's part of the instantiation of its plan of kind `kind`:
  # its commands, the packages they select (`[ ]`: the workspace), its
  # roots and doctests, and the name its root wrappers and plan-wide links
  # are named after, `<ws>-<triple>-<variant>` for the build plan, with
  # `-<kind>` for the others (in dynamic-derivation mode the name of each
  # plan's outer derivation).
  memberOf =
    kind:
    let
      c = commands.${kind};
    in
    {
      inherit (c) invocations packages;
      outerName = if kind == "build" then name else "${name}-${kind}";
      doctests = lib.optionalAttrs (kind == "test" && !checking) (
        lib.mapAttrs (
          pkg: _:
          testRuns.doctestConfig {
            inherit pkgs runner;
            packages = viewPackages;
            hostRunner = hostTest.runner;
          } pkg
        ) predictedDoctests
      );
      roots =
        if checking || kind == "doc" then
          null
        else
          planRoots {
            workspaceRoots = rootsOf kind;
            planKind = kind;
            inherit variant;
            names = rootNames.${kind} or null;
          };
      # Products are made from the build plan only.
      planProducts = if kind == "build" then planProducts else _: [ ];
    };

  # instantiate's arguments for a plan of kind `kind` whose units can be
  # the packages `reach` can contain, but those of its variants' parts.
  instArgs = kind: reach: {
    inherit (pkgs) coreutils;
    docs = kind == "doc";
    inherit nixFeatures;
    breakbulkInstantiate = planningTools.breakbulk-instantiate;
    inherit system planningSystem;
    sources = {
      inherit (viewsFor reach) workspace workspaceTargets;
      inherit crates;
      predicted = predictedFor kind reach;
      inherit (viewsFor reach) removed fallbackRemoved;
      wrapperConfig = wrapperConfigTrees;
      inherit wrapperCargo;
    }
    # The build and doc plans have no test units; the bench plan's
    # benches and harnesses in bench mode are.
    // lib.optionalAttrs (kind == "test" || kind == "bench") {
      inherit (viewsFor reach) workspaceTest workspaceTestTargets;
    };
    tools = unitTools;
    host = {
      envCapture = captures.host;
      env = hostEnv;
    };
    target = {
      envCapture = captures.target;
      env = targetEnv;
    };
    overrides = overridesFor reach;
    inherit remapScope sideFiles buildScriptHints;
    wrapperConfigVar = if wrapperConfigTrees == { } then null else wrapperConfig.dirVar;
    keepSourcePaths = sourcePaths == "keep";
    inherit capabilities;
  };
  instantiateAny =
    args:
    if isDynamic then dynamic.instantiate (args // { inherit breakbulkDrv; }) else instantiate args;

  # This variant's own instantiation of its plan of kind `kind`.
  ownInst =
    kind:
    let
      m = memberOf kind;
    in
    instantiateAny (
      instArgs kind reachableFrom.${kind}
      // {
        plan = "${ownPlans.${kind}}/plan.json";
        inherit (m)
          roots
          doctests
          outerName
          planProducts
          ;
        name = "${name}-${kind}-units";
      }
    );

  # The plans of other variants of this workspace and target can be one
  # derivation with this variant's when this key is equal ("Shared plans"
  # in docs/src/explanation/internals/planner.md): the plan derivation
  # without its commands, which has every setting the planner reads
  # (kind, profile, mode, wrappers and their env, `cargoConfig`, the
  # target spec and rustflags, the toolchain, the planning package set
  # and store paths, `sourcePaths`, `docs.noDeps`); the toolchain file and
  # the values instantiation gets but for the views, crate sources,
  # package settings and doctest settings; the wrapper's config files;
  # and, when a `variant.<v>` layer applies to some package's settings,
  # the variant's name, since those settings make the views, package
  # settings and doctest settings it leaves out. The doc plan's docs
  # derivation documents every crate of the plan once: never shared.
  batchKey =
    kind:
    let
      i = ownInst kind;
      covered =
        k:
        lib.any (p: lib.hasPrefix p k) [
          "src:"
          "test-src:"
          "fell-back:"
          "crate:"
          "override:"
          "doctest:"
        ];
      key = builtins.hashString "sha256" (
        builtins.unsafeDiscardStringContext (
          builtins.toJSON {
            plan = (planFor kind [ ] "breakbulk" null).drvPath;
            toolchains = i.files.toolchainsFile;
            inputs = lib.filterAttrs (k: _: !covered k) i.inputs;
            wrapperConfig = lib.optionalAttrs (rustcWorkspaceWrapper != null) {
              search = wrapperConfig.search or [ ];
              dirVar = wrapperConfig.dirVar or null;
              workingDirFiles = wrapperConfig.workingDirFiles or [ ];
            };
            settings = if variantSettings then variant else null;
          }
        )
      );
      # A plan whose settings fail to evaluate (a planning toolchain that
      # is not the workspace's) is its own, and fails where it is used.
      checked = builtins.tryEval key;
    in
    if !sharePlans || kind == "doc" || (planned != null && !(lib.elem kind planned)) then
      null
    else if checked.success then
      checked.value
    else
      null;
  planShares = lib.mapAttrs (kind: _: {
    key = batchKey kind;
    member = memberOf kind;
  }) commands;

  # The plan of kind `kind` that the variants of `members` (by name, each
  # its `planShares.<kind>.member`) share, with this variant's settings:
  # their commands in the order of their names, and one instantiation with
  # a member for each (instantiate's `members`).
  mkBatch =
    kind: members:
    let
      ids = lib.attrNames members;
      counts = map (id: lib.length members.${id}.invocations) ids;
      starts = lib.foldl' (acc: n: acc ++ [ (lib.last acc + n) ]) [ 0 ] counts;
      plan = planFor kind (lib.concatMap (id: members.${id}.invocations) ids) batchName variantOption;
      sels = map (id: members.${id}.packages) ids;
      reach =
        if lib.any (sel: sel == [ ]) sels then null else reachable (lib.unique (lib.concatLists sels));
    in
    {
      inherit plan;
      inst = instantiateAny (
        instArgs kind reach
        // {
          plan = "${plan}/plan.json";
          outerName = batchName;
          name = "${batchName}-${kind}-units";
          members = lib.listToAttrs (
            lib.imap0 (
              n: id:
              let
                m = members.${id};
              in
              lib.nameValuePair id {
                invocations = lib.genList (j: lib.elemAt starts n + j) (lib.elemAt counts n);
                inherit (m)
                  roots
                  doctests
                  outerName
                  planProducts
                  ;
                prefix =
                  if lib.hasPrefix "${batchName}-" m.outerName then
                    "${lib.removePrefix "${batchName}-" m.outerName}-"
                  else
                    throw "breakbulk: the variant `${id}` is named `${m.outerName}`, not after `${batchName}`";
              }
            ) ids
          );
        }
      );
    };

  # Each plan's instantiation, by kind: this variant's own, or its member
  # of a shared one.
  insts = lib.mapAttrs (
    kind: _:
    if batches ? ${kind} then
      let
        i = batches.${kind}.inst;
      in
      i.members.${variant}
      // {
        inherit (i) unitsJson delivery;
        outer = i.outer or null;
      }
    else
      ownInst kind
  ) commands;
  built = insts.build;
  tested = insts.test;
  benched = insts.bench;
  documented = insts.doc;
  ofEach = attr: lib.mapAttrs (_: i: i.${attr}) insts;

  # Put a root unit's single linked file at $out/bin/<target name><suffix>,
  # as Cargo uplifts an executable. Products and their stages are in
  # lib/repository.nix; this is only enough to run things. The suffix
  # (`.exe`, `.wasm`) is the file's own: everything from its first `.`,
  # since rustc's names (`<crate name>-<hash><suffix>`, a bin's
  # `<target name><suffix>`) have none before it (rustc takes only
  # alphanumerics and `_` in a crate name, and Cargo's crate name is the
  # target name with `-` as `_`).
  installExecutable =
    r:
    pkgs.runCommand r.breakbulkRoot.target { } ''
      # A test binary Cargo did not build is its stub's output (a file with
      # the reason).
      if [ ! -d ${r} ]; then
        ln -s ${r} $out
        exit 0
      fi
      files=(${r}/*)
      if [ ''${#files[@]} -ne 1 ]; then
        echo "expected one file in ${r}, found: ''${files[*]}" >&2
        exit 1
      fi
      b=''${files[0]##*/}
      suffix=
      case "$b" in *.*) suffix=".''${b#*.}" ;; esac
      install -D -m755 "''${files[0]}" "$out/bin/"${lib.escapeShellArg r.breakbulkRoot.target}"$suffix"
    '';

  tr = testRuns.mkTestRuns {
    inherit
      pkgs
      target
      runner
      testSystem
      runDirs
      runRemoved
      ca
      nixFeatures
      name
      traits
      ;
    dylibPath = testDylibPath;
    packageSet = testPackageSet;
    host = hostTest;
    packages = runPackages;
    inst = tested;
    workspaceDir = root + "/${wsDir}";
    tools = testRunTools;
  };

  benchTr = lib.optionalAttrs bench (
    testRuns.mkTestRuns {
      inherit
        pkgs
        target
        runner
        testSystem
        runDirs
        runRemoved
        ca
        nixFeatures
        traits
        ;
      dylibPath = testDylibPath;
      packageSet = testPackageSet;
      host = hostTest;
      name = "${name}-bench";
      kind = "bench";
      packages = runPackages;
      inst = benched;
      workspaceDir = root + "/${wsDir}";
      tools = testRunTools;
    }
  );

  bins = lib.filterAttrs (_: r: r.breakbulkRoot.kind == "bin" && !r.breakbulkRoot.test) built.roots;
in
{
  vendor = vendored;
  inherit
    plans
    tools
    captures
    toolchainPaths
    planShares
    mkBatch
    commands
    ;
  skeleton = skel;
  # What Cargo is given as `--target`.
  rustcTarget = rustcTargetArg.arg;
  # The toolchain spec as Cargo env config, for the dev shell; independent
  # of the plans, so the shell opens even when planning fails.
  cargoEnv = mkCargoEnv pkgs {
    configSkeleton = skeleton.mkConfigSkeleton pkgs { inherit root wsDir; };
    inherit
      wsDir
      tools
      spec
      trimPaths
      capabilities
      ;
    target = rustcTargetArg.arg;
    profiles = lib.unique ([ profile ] ++ lib.optional (!checking) testProfile);
    inherit (toolchain) rustc;
    name = "${name}-cargo-env";
  };
  sources = {
    workspace = lib.mapAttrs (_: v: v.src) allViews;
    # The tested members' test views, by directory.
    workspaceTest = lib.mapAttrs (_: v: v.testSrc) (lib.filterAttrs (_: v: v ? testSrc) allViews);
    # Per-target views (packageViews' `targetSrc`, `targetTestSrc`), by
    # directory.
    workspaceTargets = lib.mapAttrs (_: v: v.targetSrc) allViews;
    workspaceTestTargets = lib.mapAttrs (_: v: v.targetTestSrc) (
      lib.filterAttrs (_: v: v ? targetTestSrc) allViews
    );
    # Predicted views, by key. IFD mode only: in dynamic-derivation mode
    # the outer derivation makes them, and they are not known here.
    predicted = lib.optionalAttrs (delivery != "dynamic") (
      lib.mapAttrs (_: p: p.value) (predictedFor "test" reachableFrom.test)
    );
    # What each predicted view narrows (breakbulk-predict's ViewSpec), by
    # key, in both modes.
    predictedSpecs = lib.mapAttrs (_: p: p.spec) (predictedFor "test" reachableFrom.test);
    inherit crates;
  };
  roots = built.roots;
  tests = tested.roots;
  # IFD mode: the test plan's doctest derivations (instantiate.nix
  # `doctestDrvs`).
  doctestDrvs = tested.doctestDrvs or { };
  docsDrv = documented.docsDrv or null;
  # IFD mode: each root's unit output, by root name (instantiate.nix
  # `rootUnits`).
  rootUnits = {
    build = built.rootUnits or { };
    test = tested.rootUnits or { };
  };
  units = ofEach "units";
  unitsJson = ofEach "unitsJson";
  # The `flags` outputs of every build-script run of the build and test
  # plans, on both platforms: `{ runsFile; }`, a file listing them at
  # build time (instantiate.nix `rootShape`).
  buildScriptRuns = {
    build = built.buildScriptRuns;
    test = tested.buildScriptRuns;
  };
  inherit delivery capabilities explainPredictions;
  # Dynamic-derivation mode: the outer derivations, by plan kind.
  outer = lib.optionalAttrs isDynamic (ofEach "outer");
  # The unit derivations through IFD mode, for explainSharing (in
  # dynamic-derivation mode they import units.json: lib/dynamic.nix
  # `ifdUnits`).
  ifdUnits = ofEach "ifdUnits";
  # The plan key of each unit of `ifdUnits`, by plan kind: null for a plan
  # of the variant's own, whose keys are the plan's.
  unitKeys = ofEach "unitKeys";
  # A derivation per plan kind that builds every unit (in
  # dynamic-derivation mode ws.units is not known at evaluation time).
  allUnits = ofEach "allUnits";
  # The doc plan's documentation, `cargo doc`'s folder: `<crate>/index.html`
  # per documented crate, `crates.js`, `search.index/`, `static.files/`, ….
  docs = documented.docs;
  # Bench-plan roots (benches and harnesses in bench mode), by root name.
  benches = if bench then benched.roots else { };
  # Runs of the bench plan's binaries, with their `bench` run settings
  # (each once with `--test` by default), by package, then binary key as
  # in testRuns; `benchChecks`: the enabled ones, as testRuns' `checks`.
  benchRuns = benchTr.runs or { };
  benchChecks = benchTr.checks or { };
  packages = lib.mapAttrs' (
    _: r: lib.nameValuePair r.breakbulkRoot.target (installExecutable r)
  ) bins;
  testRuns = tr.runs;
  testApps = testApps.mkTestApps {
    inherit
      pkgs
      checkout
      name
      ;
    packages = appPackages;
    testRuns = tr;
  };
  inherit (tr) doctests checks;
  # Test binaries by root name, installed as $out/bin/<target><suffix>.
  testBins = lib.mapAttrs (_: installExecutable) tested.roots;
  inherit installExecutable;
}
