# The Cargo command each plan of a variant traces ("Invocation" in
# docs/src/explanation/internals/planner.md): one row per plan kind, one
# argv per variant mode. Everything that differs between the plans of one
# variant is a field of its row; mkWorkspace maps over the rows, and the
# planner gets the argv (`--cargo-arg`) with the kind and mode as labels.
#
#   cargoCommands.plans {
#     mode;                      # "build" or "check"
#     profile; testProfile;      # the variant's
#     select; testSelect; benchSelect;   # -p lists ([ ]: --workspace)
#     bench;                     # whether the variant has a bench plan
#     docsNoDeps;                # `cargo doc --no-deps`
#     features; noDefaultFeatures; allFeatures;   # the variant's
#     featureUnification;        # "selected" or "package"
#     members;                   # { <name> = manifest.featureFacts …; }
#   }
#   => { <kind> = { argv; profile; packages; invocations; wrappers; }; }
#
# for the kinds the variant plans. `wrappers`: whether the plan runs the
# variant's rustc wrappers and gets its wrapper env. `invocations`: the
# Cargo commands the plan traces, each `{ packages; features;
# noDefaultFeatures; allFeatures; }` (`breakbulk-plan --invocation`):
# one with the plan's selection and the variant's feature flags, or with
# `featureUnification = "package"` one per selected package, so that
# each package's features are resolved as `cargo build -p <pkg>` resolves
# them.
{ lib, manifest }:
let
  # Each row: `argv.<mode>`, a function of the variant's settings, or
  # absent when the kind has no form in that mode; `profile` and
  # `packages`, functions of the settings; `wrappers`; `when`, whether the
  # variant plans the kind at all.
  rows = {
    build = {
      argv = {
        build = _: [ "build" ];
        check = _: [ "check" ];
      };
    };
    # Plain `cargo test`, not `cargo test --no-run` and then `cargo test
    # --doc`: `--no-run` stops before the doctests, and `--doc` doc-tests
    # other libraries than `cargo test` does (also those with `doctest =
    # false`), whose dependencies' build-script runs then reach every
    # doctest's `-L` list. Cargo starts each test binary through the
    # planner's runner, which does nothing, and then asks rustdoc for the
    # doctests. The check form selects what `cargo test` builds, not
    # `--all-targets`, which adds the benches, so that check and build
    # variants of a workspace have the same units: `--tests` is the
    # targets `cargo test` tests (`Target::tested`), `--examples` the
    # examples it builds. Not `--lib --bins` too: `--lib` fails when no
    # selected package has a library, and `cargo test` builds the plain
    # library and bins only as what the tests depend on.
    test = {
      argv = {
        build = _: [ "test" ];
        check = _: [
          "check"
          "--tests"
          "--examples"
        ];
      };
      # `cargo check` has one profile, as `cargo clippy` does.
      profile = s: if s.mode == "build" then s.testProfile else s.profile;
      packages = s: s.testSelect;
    };
    bench = {
      argv.build = _: [
        "bench"
        "--no-run"
      ];
      packages = s: s.benchSelect;
      when = s: s.bench;
    };
    # `cargo doc` in every mode: rustdoc reads check-mode units, which a
    # check variant's plans share. No wrappers: the units rustdoc reads are
    # then a plain check variant's, and docs are nothing a lint or a
    # verifier can fail.
    #
    # One command whatever `featureUnification` says: the docs derivation
    # writes one directory per crate, and a dependency that two commands
    # document with different features would be two.
    doc = {
      argv = rec {
        build = s: [ "doc" ] ++ lib.optional s.docsNoDeps "--no-deps";
        check = build;
      };
      wrappers = false;
      perPackage = false;
    };
  };

  # The commands of a plan of selection `sel` ([ ]: the workspace). Per
  # package, each gets the variant's features that the package accepts,
  # as Cargo gives each selected member of one command
  # (`Workspace::collect_matching_features`), and the feature flags when
  # it is a member: a package outside the workspace takes none (Cargo
  # rejects them for a command that selects no member). A feature that no
  # selected package accepts is the error Cargo gives the one command.
  invocationsOf =
    s: perPackage: sel:
    let
      one = {
        packages = sel;
        inherit (s) features noDefaultFeatures allFeatures;
      };
      packages = if sel == [ ] then lib.attrNames s.members else sel;
      facts = p: s.members.${p} or null;
      accepted =
        p:
        lib.optionals (facts p != null) (
          lib.filter (manifest.acceptsFeature ((facts p) // { name = p; })) s.features
        );
      unaccepted = lib.filter (f: !lib.any (p: lib.elem f (accepted p)) packages) s.features;
      perPkg = map (p: {
        packages = [ p ];
        features = accepted p;
        noDefaultFeatures = facts p != null && s.noDefaultFeatures;
        allFeatures = facts p != null && s.allFeatures;
      }) packages;
    in
    if s.featureUnification == "selected" || !perPackage then
      [ one ]
    else if unaccepted != [ ] then
      throw "breakbulk: with featureUnification = \"package\", each selected package gets the variant's features it accepts, and none of ${lib.concatStringsSep ", " packages} accepts ${
        lib.concatMapStringsSep ", " (f: "`${f}`") unaccepted
      }"
    else
      perPkg;

  plans =
    s:
    lib.mapAttrs
      (
        _: r:
        let
          packages = (r.packages or (s: s.select)) s;
        in
        {
          argv = r.argv.${s.mode} s;
          profile = (r.profile or (s: s.profile)) s;
          inherit packages;
          invocations = invocationsOf s (r.perPackage or true) packages;
          wrappers = r.wrappers or true;
        }
      )
      (
        lib.filterAttrs (
          kind: r:
          (r.when or (_: true)) s
          && (r.argv ? ${s.mode} || throw "breakbulk: a ${s.mode} variant has no `${kind}` plan")
        ) rows
      );
in
{
  inherit rows plans;
  # Every plan kind, for outputs keyed by kind.
  kinds = lib.attrNames rows;
}
