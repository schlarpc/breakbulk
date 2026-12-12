# Where planning runs: the repository's `planning.pkgs` and each
# workspace's `toolchain.planning` ("Planning on another system" in
# docs/src/explanation/internals/planner.md).
#
# The planning derivations (skeleton, vendor directory, breakbulk's tools,
# toolchain probes, plan, instantiation, prediction) are built with the
# planning package set; units with `pkgs`. When the two are for different
# systems, the planner runs the planning toolchain, rustc answers Cargo as
# the units' host, and the plan names the units' toolchain, so the plan is
# the same bytes wherever it is made.
#
#   planning.elsewhere { pkgs; planningPkgs; }      planning runs on another system
#   planning.toolchainDefault { … name; }           `toolchain.planning.<name>`'s default
#   planning.checkPaths { … option; } paths         `toolchain.planning.paths`, checked
#   planning.forPlan { … }                          what mkPlan gets: host, store
#                                                   paths (the host units' too),
#                                                   wrappers for the planning machine
#   planning.toolchainCheck { … }                   the check that both toolchains are one
{
  lib,
  util,
  targetTraits,
}:
let
  systemOf = p: p.stdenv.buildPlatform.system;

  # Not across operating systems or pointer widths: Cargo's own platform
  # decides some of what it records (the dynamic-library path variable it
  # sets, cargo `paths::dylib_path_envvar`; the sandbox's build directory),
  # and its width some of what it hashes into `-C metadata` (the workspace
  # wrapper's path, `compute_metadata`, through std's `Hash for Path`,
  # which rotates a `usize`).
  elsewhere =
    { pkgs, planningPkgs }:
    let
      kernel = p: p.stdenv.buildPlatform.parsed.kernel.name;
      bits = p: p.stdenv.buildPlatform.parsed.cpu.bits;
    in
    if kernel planningPkgs != kernel pkgs || bits planningPkgs != bits pkgs then
      throw "breakbulk: planning.pkgs is for ${systemOf planningPkgs}, the units' package set for ${systemOf pkgs}: planning runs on another system only of the same operating system and pointer width, as Cargo records and hashes some of its own platform's"
    else
      systemOf planningPkgs != systemOf pkgs;

  # The packages of a toolchain whose store paths the plan can name, by
  # position: rustc, its sysroot, cargo, and a rust-overlay toolchain's
  # components (a symlinkJoin, whose `CARGO` Cargo resolves into one).
  packagesOf =
    tc:
    [
      tc.rustc
      (tc.rustc.unwrapped or tc.rustc)
      tc.cargo
    ]
    ++ (tc.rustc.paths or [ ])
    ++ (tc.cargo.paths or [ ]);

  # The store path without its hash.
  nameOf = p: builtins.substring 33 (-1) (baseNameOf (builtins.unsafeDiscardStringContext "${p}"));

  # Each store path of the units' toolchain with the planning toolchain's,
  # `{ unit; planning; }`, both strings with their context.
  # A package and its build for the other system have one name, but for
  # the host triple in it (rust-overlay's components:
  # `rustc-1.95.0-x86_64-unknown-linux-gnu`).
  storePaths =
    {
      pkgs,
      planningPkgs,
      toolchain,
      planning,
      # Further packages, by name (`clippy`), when a wrapper names them.
      extra ? [ ],
      # Whether each pair must be one package built for two systems; not
      # for the host units' toolchain, which the plan's adds a standard
      # library to under another name.
      sameNames ? true,
    }:
    let
      units = packagesOf toolchain ++ map (n: toolchain.${n}) extra;
      plans = packagesOf planning ++ map (n: planning.${n}) extra;
      asUnits =
        builtins.replaceStrings
          [ (targetTraits.nativeTriple planningPkgs) ]
          [
            (targetTraits.nativeTriple pkgs)
          ];
      pair =
        u: p:
        if sameNames && nameOf u != asUnits (nameOf p) then
          throw "breakbulk: the planning toolchain does not match the workspace's: ${nameOf p} (${util.devirtualizeAndDiscard "${p}"}) stands where the workspace's toolchain has ${nameOf u}; set workspaces.<ws>.toolchain.planning to the same toolchain built for the planning system"
        else
          {
            unit = "${u}";
            planning = "${p}";
          };
    in
    if lib.length units != lib.length plans then
      throw "breakbulk: the planning toolchain has ${toString (lib.length plans)} packages (${
        lib.concatMapStringsSep ", " nameOf plans
      }), the workspace's ${toString (lib.length units)} (${
        lib.concatMapStringsSep ", " nameOf units
      }); set workspaces.<ws>.toolchain.planning to the same toolchain built for the planning system"
    else
      lib.unique (lib.zipListsWith pair units plans);
in
{
  inherit elsewhere systemOf storePaths;

  # `toolchain.planning.paths` as given, each pair checked when planning
  # runs on another system: one package's two builds (one name but for
  # the host triple in it), each for its system where it is a derivation.
  checkPaths =
    {
      pkgs,
      planningPkgs,
      option,
    }:
    paths:
    let
      asUnits =
        builtins.replaceStrings
          [ (targetTraits.nativeTriple planningPkgs) ]
          [
            (targetTraits.nativeTriple pkgs)
          ];
      shown = p: util.devirtualizeAndDiscard "${p}";
      fix = "give each pair one package built for each system, `{ unit = pkgs.<name>; planning = planningPkgs.<name>; }`";
      builtFor = p: want: !(p ? system) || p.system == "builtin" || p.system == want;
      check =
        pair:
        let
          u = pair.unit;
          p = pair.planning;
        in
        if nameOf u != asUnits (nameOf p) then
          throw "breakbulk: ${option}: the pair `{ unit = ${shown u}; planning = ${shown p}; }` is two packages, ${nameOf u} and ${nameOf p}; ${fix}"
        else if !(builtFor u (systemOf pkgs)) then
          throw "breakbulk: ${option}: the unit path ${shown u} is built for ${u.system}, the units on ${systemOf pkgs}; ${fix}"
        else if !(builtFor p (systemOf planningPkgs)) then
          throw "breakbulk: ${option}: the planning path ${shown p} is built for ${p.system}, planning (`planning.pkgs`) on ${systemOf planningPkgs}; ${fix}"
        else
          pair;
    in
    if elsewhere { inherit pkgs planningPkgs; } then map check paths else paths;

  # `workspaces.<ws>.toolchain.planning.<name>`'s default: the workspace's
  # own when planning runs on its system; on another, nixpkgs' build of it
  # in the planning package set when the workspace's is nixpkgs'; for
  # clippy, a rustup-style toolchain's rustc (which carries clippy-driver)
  # when the workspace's clippy is its rustc; else an error naming the
  # option.
  toolchainDefault =
    {
      pkgs,
      planningPkgs,
      # The workspace's toolchain (`rustc`, `cargo`, `clippy`) and its
      # planning one (for clippy's rustc).
      toolchain,
      planning,
      name,
      option,
    }:
    if !(elsewhere { inherit pkgs planningPkgs; }) then
      toolchain.${name}
    else if toolchain.${name} == pkgs.${name} then
      planningPkgs.${name}
    else if name == "clippy" && toolchain.clippy == toolchain.rustc then
      planning.rustc
    else
      throw "breakbulk: ${option} is not set: planning runs on ${systemOf planningPkgs} (`planning.pkgs`), the units on ${systemOf pkgs}, and the workspace's ${name} is not nixpkgs' `pkgs.${name}`, so breakbulk cannot find its build for ${systemOf planningPkgs}; set it to the same toolchain built for ${systemOf planningPkgs} (with rust-overlay, `planningPkgs.rust-bin.stable.\"<version>\".minimal` from the planning package set)";

  # mkPlan's arguments for planning the units of `pkgs` with
  # `planningPkgs`: `host` (the units' host triple, or null on the same
  # system), `storePaths` (lib/plan.nix), and the variant's wrappers as
  # the planning machine runs them: each store path of the units'
  # toolchain as the planning toolchain's. On another system a wrapper
  # that names any other store path is an error: it is built for the
  # units' system, which planning does not run on.
  forPlan =
    {
      pkgs,
      planningPkgs,
      toolchain,
      planning,
      # The toolchain of the plan's host units, when not `toolchain`
      # (lib/target-toolchain.nix: `toolchain` adds a standard library to
      # it): `hostStorePaths` gives each planning path its build.
      host ? toolchain,
      rustcWrapper ? null,
      rustcWorkspaceWrapper ? null,
      variantOption ? "the variant",
      # Further store paths planning reads, `{ unit; planning; }`: one
      # derivation's builds for each system (a custom target's spec).
      extraPaths ? [ ],
      # `toolchain.planning.paths` (checked by `checkPaths`), read only
      # on another system, and the option the errors name.
      paths ? [ ],
      pathsOption ? "toolchain.planning.paths",
    }:
    let
      away = elsewhere { inherit pkgs planningPkgs; };
      wrappers = lib.filterAttrs (_: w: w != null) { inherit rustcWrapper rustcWorkspaceWrapper; };
      text = w: util.devirtualizeAndDiscard "${w}";
      extra = lib.filter (
        n:
        toolchain ? ${n}
        && lib.any (w: lib.hasInfix (util.devirtualizeAndDiscard "${toolchain.${n}}") (text w)) (
          lib.attrValues wrappers
        )
      ) [ "clippy" ];
      pairs =
        storePaths {
          inherit
            pkgs
            planningPkgs
            toolchain
            planning
            extra
            ;
        }
        ++ extraPaths
        ++ lib.optionals away (
          map (p: {
            unit = "${p.unit}";
            planning = "${p.planning}";
          }) paths
        );
      plain = s: util.devirtualizeAndDiscard s;
      differing =
        let
          ps = lib.filter (p: plain p.unit != plain p.planning) pairs;
          twice = lib.filterAttrs (_: ds: lib.length (lib.unique (map (p: plain p.planning) ds)) > 1) (
            lib.groupBy (p: plain p.unit) ps
          );
          u = lib.head (lib.attrNames twice);
        in
        if twice != { } then
          throw "breakbulk: ${pathsOption}: ${u} has two planning builds, ${
            lib.concatMapStringsSep " and " (p: plain p.planning) twice.${u}
          } (the toolchain's own pairs count too: `toolchain.planning`); give one"
        else
          ps;
      hostPairs =
        lib.optionals
          (lib.any (n: toolchain.${n} or null != host.${n} or null) [
            "rustc"
            "cargo"
            "clippy"
          ])
          (
            # Not the wrappers (clippy-driver): Cargo hashes the workspace
            # wrapper's path into members' `-C metadata`, so a host unit
            # keeps the one it was planned with. Nor `paths`: one build of
            # them serves host and target units alike.
            lib.filter (p: plain p.unit != plain p.planning) (storePaths {
              inherit
                pkgs
                planningPkgs
                planning
                ;
              toolchain = host;
              sameNames = false;
            })
          );
      # On the same system the wrapper keeps its own context: it may name
      # other programs, which run there.
      toPlanning =
        option: w:
        let
          mapped = builtins.replaceStrings (map (p: plain p.unit) differing) (map (p: p.planning) differing) (
            if away then text w else "${w}"
          );
          foreign = lib.filter (p: !(lib.elem p (map (q: plain q.planning) pairs))) (
            map plain (util.storePathsIn mapped)
          );
        in
        if differing == [ ] then
          w
        else if away && foreign != [ ] then
          throw "breakbulk: ${variantOption}.${option} names ${lib.head foreign}, built for ${systemOf pkgs}; planning runs on ${systemOf planningPkgs} (`planning.pkgs`) and runs the variant's wrappers, so each store path a wrapper names needs its build for ${systemOf planningPkgs}: add `{ unit = <the package>; planning = <its build for ${systemOf planningPkgs}>; }` to ${pathsOption} (the toolchain's clippy-driver has its own, `toolchain.planning.clippy`)"
        else
          mapped;
    in
    {
      host = if away then targetTraits.nativeTriple pkgs else null;
      storePaths = map (p: {
        unit = plain p.unit;
        planning = plain p.planning;
      }) differing;
      hostStorePaths = map (p: {
        unit = plain p.unit;
        planning = plain p.planning;
      }) hostPairs;
    }
    // lib.mapAttrs toPlanning wrappers;

  # A check that the planning toolchain is the workspace's built for
  # another system: `rustc -vV` the same but for its `host:` line, which
  # must name the units' host (what the planner's rustc answers as), and
  # `cargo -V` the same. Both outputs when they differ.
  toolchainCheck =
    {
      pkgs,
      planningPkgs,
      toolchain,
      planning,
      name,
      option,
    }:
    let
      host = targetTraits.nativeTriple pkgs;
      versions =
        p: tc: what:
        p.runCommand "${name}-${what}" { } ''
          export HOME=$TMPDIR CARGO_HOME=$TMPDIR/cargo-home
          mkdir $out
          ${tc.rustc}/bin/rustc -vV > $out/rustc
          ${tc.cargo}/bin/cargo -V > $out/cargo
        '';
      units = versions pkgs toolchain "units";
      planned = versions planningPkgs planning "planning";
    in
    pkgs.runCommand name { } ''
      sed 's/^host: .*/host: ${host}/' ${planned}/rustc > rustc
      if ! cmp -s ${units}/rustc rustc || ! cmp -s ${units}/cargo ${planned}/cargo; then
        {
          echo "breakbulk: ${option} is not the workspace's toolchain built for ${systemOf planningPkgs}: plans made with it are wrong for the units. Its rustc -vV and cargo -V (the host as the planner answers, ${host}):"
          cat rustc ${planned}/cargo
          echo "The workspace's toolchain's, on ${systemOf pkgs}:"
          cat ${units}/rustc ${units}/cargo
        } >&2
        exit 1
      fi
      touch $out
    '';
}
