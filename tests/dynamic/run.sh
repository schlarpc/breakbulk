#!/usr/bin/env bash
# Dynamic-derivation mode against IFD mode, on Nix 2.36 in a private store.
#
#   tests/dynamic/run.sh [fixture ...]        (default: every fixture but
#                                             planning-system)
#
# planning-system (aarch64-linux units planned here) runs only when named:
# it needs an aarch64-linux builder or binfmt emulation, which the other
# fixtures do not, and under emulation its first run builds breakbulk's
# tools and the units for aarch64-linux, well over the few minutes it adds
# once they are built (16 s).
#   nix run .#test-dynamic -- [fixture ...]
#
# The system Nix (any version) builds each fixture in IFD mode first, so
# that everything upstream of the units (toolchains, crate sources, env
# captures, plans, breakbulk's tools) is in the system store. Those paths,
# and nothing downstream of a unit, are copied into a private chroot store.
# Nix 2.36 (the flake's nixpkgs' `nixVersions.nix_2_36`) then builds, in
# that store:
#
#   1. the fixture in dynamic-derivation mode: the outer derivations write
#      and build every unit, then products and test runs;
#   2. the fixture in IFD mode: units.json is imported, and every unit is
#      already valid.
#
# and checks that
#
#   - every unit .drv path the outer derivations wrote equals IFD mode's,
#     for the build and the test plan, and both modes have the same units;
#     so does every doctest .drv path, and the doc fixtures' docs
#     derivation's;
#   - every product has the same bytes in both modes;
#   - every test run and doctest succeeded in both modes, with the same
#     test outcomes (libtest's `test … ok` lines, nextest's status lines
#     without timings), and both modes have the same repo.checks, all built;
#   - the test apps of test-control and test-wrapper behave the same in
#     both modes;
#   - gdb, given a split-debuginfo product's debug output, shows a
#     dependency's source and arguments in both modes;
#   - with run-files-ca-off: each test run's input closure is the same in
#     both modes, but for dynamic mode's run specs and the jq it reads
#     them with, and does not hold the
#     package's whole source view where it has a "run" view;
#   - repo.explainSharing works in dynamic mode;
#   - with doctests: `nix log` of each check, test run or doctest, in
#     both modes, prints its test result;
#   - walking-skeleton, doctests and derivation-root, in both modes with
#     `ca` off and on, build with only the Nix features their
#     repo.nixFeatures lists;
#   - derivation-root (a `root` that is a derivation's output), in dynamic
#     mode without import from derivation, fails saying building `root`
#     needs it;
#   - with declared-paths: the plans' `buildScriptPaths` checks fail
#     naming a build-dependency's and a dev-dependency's missing paths, and
#     pass with them allowed (`declaredPaths` in default.nix);
#   - with test-cutoff (a settings edit and a source edit) and test-options:
#     a test run whose inputs' contents an edit leaves unchanged is not
#     re-run (`cutoff` in default.nix).
#
# The system daemon's configuration and /etc/nix are not touched: Nix 2.36
# runs as the calling user against `local?root=$WORK/store` with its own
# nix.conf (NIX_CONF_DIR), no substituters, `sandbox = true`.
#
# Environment:
#   WORK        scratch directory (default: $TMPDIR/breakbulk-dynamic);
#               kept between runs, so later runs are incremental (a full
#               run: ~20 min with a new WORK, ~5 min reused). Its store
#               is read-only: `chmod -R u+w "$WORK"` before deleting it.
#   NIX_DYNAMIC a Nix with builder-rpc-v0 (its out path, with bin/nix);
#               default: `nix` in tests/dynamic, the flake's nixpkgs'
#               nixVersions.nix_2_36. A Nix master build works too:
#               $(nix build --print-out-paths github:NixOS/nix/<rev>#nix-cli)
#   REPO        the breakbulk checkout (default: this script's ../..)
#   JOBS        max-jobs for NIX_DYNAMIC (default: nproc, the CPUs this
#               process may use; cores 4)
set -euo pipefail

here=$(dirname "$(readlink -f "$0")")
REPO=${REPO:-$(readlink -f "$here/../..")}
WORK=${WORK:-${TMPDIR:-/tmp}/breakbulk-dynamic}
JOBS=${JOBS:-$(nproc)}
if [ $# -gt 0 ]; then
  fixtures=("$@")
else
  fixtures=(
    walking-skeleton derivation-root directives embed config-env doctests test-control
    test-options test-threads required-features all-required nextest out-dir-walk
    source-paths-dwo source-paths-dwp
    crate-types dev-dep-features build-dep-leak bin-exe-not-built rlib-example
    sys-native feature-unification package-unification castaway-variants clippy-conf test-cutoff
    multi-ws outside-reads own-view stamps missing-input test-only target-views named-paths nul-sources predict-sources curated-keeps sources
    view-hints pkgid-short snapshots target-toolchain-std target-toolchain-own
    post-link product-meta source-paths trim-paths trim-paths-cc variants
    variants-coverage variants-driver cargo-config benches stdpaths git-multi-workspace git-revisions patch-unused
    build-std build-std-deps same-triple static-musl static-glibc
    static-pkgconfig cross-lto cross-lto-off uefi sys-native-aarch64 cross-doctests-aarch64
    static-glibc-nonpie static-glibc-nonpie-nixpkgs linker-kind-mold
    wasm-browser wasm-component wasip2 riscv64 linux-portable
    windows-gnullvm-aarch64 windows-gnu windows-dll-staged linux-portable-native
    msvc msvc-post-link
    test-home test-closure test-wrapper doctest-false optional-dependency exclusive-features
    cdylib-debug ui-dist build-script-outputs manifest-dir nested-cargo rustc-private lazy-strings
    declared-paths run-files-ca-off roots-override docs docs-deps source-overlay
    same-workspace-products package-named-build lint-groups-priority cargo-lint-group
  )
fi

say() { printf '\n== [%s, +%dm] %s\n' "$(date +%T)" $((SECONDS / 60)) "$*" >&2; }
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

mkdir -p "$WORK"
if [ -z "${NIX_DYNAMIC:-}" ]; then
  NIX_DYNAMIC=$(nix-build "$REPO/tests/dynamic" --no-out-link -A nix)
fi
"$NIX_DYNAMIC/bin/nix" --version

# --- the system side -------------------------------------------------------

sysbuild() { nix-build "$REPO/tests/dynamic" --no-out-link --arg mode '"ifd"' "$@"; }

say "building the fixtures in IFD mode with the system Nix"
copy=()
copy+=("$(sysbuild -A prereqs.tools)")
# The nixpkgs and rust-overlay the test expression imports, so that
# NIX_DYNAMIC need not download them.
for input in nixpkgs rust-overlay; do
  copy+=("$(nix-instantiate --eval --raw -E "
    let n = (builtins.fromJSON (builtins.readFile $REPO/flake.lock)).nodes.\"$input\".locked;
    in fetchTarball { url = \"https://github.com/\${n.owner}/\${n.repo}/archive/\${n.rev}.tar.gz\"; sha256 = n.narHash; }")")
done
case $REPO in /nix/store/*) copy+=("$REPO") ;; esac
# Every fixture in one evaluation: evaluating a fixture alone costs up to
# ~17 s (most of it shared with other fixtures: cross and static package
# sets), every fixture together under a minute.
sysAttrs=()
for f in "${fixtures[@]}"; do sysAttrs+=(-A "prereqs.$f" -A "build.$f" -A "unitDrvs.$f"); done
mapfile -t sysOut < <(sysbuild "${sysAttrs[@]}")
[ ${#sysOut[@]} -eq $((3 * ${#fixtures[@]})) ] || fail "the system Nix built ${#sysOut[@]} paths for ${#fixtures[@]} fixtures"
sysDrvs=()
sysUnits=()
for i in "${!fixtures[@]}"; do
  copy+=("${sysOut[3 * i]}")
  echo "${fixtures[i]} (system, IFD): ${sysOut[3 * i + 1]}" >&2
  sysDrvs+=("$(nix-store -q --deriver "${sysOut[3 * i + 1]}")")
  sysUnits+=("${sysOut[3 * i + 2]}")
done
# Everything the fixtures' builds depend on that is not a unit and not
# downstream of one.
mapfile -t up < <(
  nix derivation show -r "${sysDrvs[@]}" | python3 -c '
import json, sys
drvs = json.load(sys.stdin)
drvs = drvs.get("derivations", drvs)
def full(p):
    return p if p.startswith("/") else "/nix/store/" + p
drvs = {full(k): v for k, v in drvs.items()}
unit = {p for f in sys.argv[1:] for kind in json.load(open(f)).values() for p in kind.values()}
def inputs(d):
    i = d.get("inputs")
    if isinstance(i, dict) and "drvs" in i:
        return [full(x) for x in i["drvs"]], [full(x) for x in i.get("srcs", [])]
    return [full(x) for x in d.get("inputDrvs", {})], [full(x) for x in d.get("inputSrcs", [])]
tainted = {}
def taint(p):
    if p not in tainted:
        tainted[p] = True  # cycles cannot happen; guard anyway
        tainted[p] = p in unit or any(taint(q) for q in inputs(drvs[p])[0] if q in drvs)
    return tainted[p]
import subprocess
# `nix derivation show` leaves out the path of a fixed output; the store
# knows it. Without them NIX_DYNAMIC re-fetches every fixed output, and
# some (the Windows SDK) can no longer be fetched.
unnamed = []
for p, d in drvs.items():
    if not taint(p):
        for o in d.get("outputs", {}).values():
            if o.get("path"):
                print(full(o["path"]))
            elif "hash" in o:
                unnamed.append(p)
    for s in inputs(d)[1]:
        print(s)
if unnamed:
    sys.stdout.flush()
    subprocess.run(["nix-store", "-q", "--outputs", *sorted(set(unnamed))], check=True)
' "${sysUnits[@]}" | sort -u
)
for p in "${up[@]}"; do
  [ -e "$p" ] && copy+=("$p")
done

# --- the private store ------------------------------------------------------

mkdir -p "$WORK/etc" "$WORK/cache" "$WORK/store"
# The system Nix's other systems (planning-system's aarch64-linux units, by
# binfmt emulation or as the system Nix has them).
cat >"$WORK/etc/nix.conf" <<EOF
experimental-features = nix-command ca-derivations dynamic-derivations
extra-platforms = $(nix config show extra-platforms 2>/dev/null || true)
sandbox = true
substituters =
build-users-group =
max-jobs = $JOBS
cores = 4
EOF
: >"$WORK/etc/empty.conf"
export NIX_CONF_DIR="$WORK/etc" NIX_USER_CONF_FILES="$WORK/etc/empty.conf" XDG_CACHE_HOME="$WORK/cache"
unset NIX_REMOTE NIX_PATH
STORE="local?root=$WORK/store"
nixm() { "$NIX_DYNAMIC/bin/nix" --store "$STORE" "$@"; }

mapfile -t copy < <(printf '%s\n' "${copy[@]}" | sort -u)
say "copying ${#copy[@]} paths (and their closures) into $WORK/store"
# The system Nix reads them; NIX_DYNAMIC writes the private store. On stdin:
# every fixture's paths together are too many for one command line.
printf '%s\n' "${copy[@]}" | "$NIX_DYNAMIC/bin/nix" copy --no-check-sigs --to "$STORE" --stdin

mbuild() { nixm build -f "$REPO/tests/dynamic" --no-link --print-out-paths "$@"; }
real() { printf '%s%s' "$WORK/store" "$1"; }

# Each mode's builds and evaluations for every fixture at once, so that
# the fixtures share one evaluation and Nix builds them in parallel: each
# mode's `batch` links every fixture's build (and IFD mode's unitDrvs),
# and the evaluations go to $WORK/batch. `select` keeps an attribute
# set's fixtures, for `--apply`.
select="builtins.intersectAttrs { $(printf '"%s" = null; ' "${fixtures[@]}")}"
mkdir -p "$WORK/batch"
say "dynamic-derivation mode, every fixture (NIX_DYNAMIC)"
dynBatch=$(mbuild --keep-going --argstr only "${fixtures[*]}" --arg mode '"dynamic"' -L batch)
dynBatch=$(real "$dynBatch")
say "IFD mode, every fixture (NIX_DYNAMIC)"
# With `ca`, as dynamic mode always is: a product that names another
# product's path (an rpath, debug info) has the same bytes only when
# that path is content-addressed in both modes.
ifdBatch=$(mbuild --keep-going --argstr only "${fixtures[*]}" --arg mode '"ifd"' --arg ca true batch)
ifdBatch=$(real "$ifdBatch")
say "outer derivations, mayDiffer and explainSharing, every fixture"
nixm eval --json -f "$REPO/tests/dynamic" --arg mode '"dynamic"' outer \
  --apply "o: builtins.mapAttrs (f: builtins.mapAttrs (k: d: d.drvPath)) ($select o)" >"$WORK/batch/outer.json"
nixm eval --json -f "$REPO/tests/dynamic" --arg mode '"ifd"' mayDiffer >"$WORK/batch/may-differ.json"
nixm eval --json -f "$REPO/tests/dynamic" --arg mode '"dynamic"' explain --apply "$select" >"$WORK/batch/explain.json"
field() { python3 -c 'import json, sys; v = json.load(open(sys.argv[1])); [v := v.get(k, "") for k in sys.argv[2:]]; print(v if isinstance(v, str) else json.dumps(v))' "$@"; }

status=0
for f in "${fixtures[@]}"; do
  say "$f: comparing the modes"
  dyn=$(readlink "$dynBatch/build/$f")
  ifd=$(readlink "$ifdBatch/build/$f")

  # Unit .drv paths: IFD mode's from units.json, dynamic mode's from the
  # outer derivations' build logs, per outer derivation: variants whose
  # plans are one derivation have one outer derivation, which writes the
  # units of all of them (by the plan's keys, their doctests under
  # `<variant>:`), so it is compared with every unit of those variants, by
  # .drv path. Units whose names match mayDiffer (downstream of an
  # embedded product) may differ.
  ifdUnits=$(real "$(readlink "$ifdBatch/unitDrvs/$f")")
  mayDiffer=$(field "$WORK/batch/may-differ.json" "$f")
  mapfile -t outers < <(python3 -c 'import json, sys; print("\n".join(sorted(set(json.load(open(sys.argv[1]))[sys.argv[2]].values()))))' "$WORK/batch/outer.json" "$f")
  for outer in "${outers[@]}"; do
    nixm log "$outer" | sed -n 's/^breakbulk-drv: wrote \([^ ]*\) \(.*\)$/\1 \2/p' >"$WORK/units.dynamic"
    if ! python3 - "$ifdUnits" "$WORK/batch/outer.json" "$f" "$outer" "$WORK/units.dynamic" "$mayDiffer" <<'EOF'; then
import json, re, sys
units, outers, fixture, outer, dynf, may = sys.argv[1:]
may = re.compile(may) if may else None
keys = sorted(k for k, o in json.load(open(outers))[fixture].items() if o == outer)
ifd = {p for k in keys for p in json.load(open(units))[k].values()}
def unit(key):
    # A unit, a doctest or the docs, also under a variant's `<id>:`.
    return re.fullmatch(r"(?:[^:]+:)?(?:[cr]-[^:]*|doctest:.*|docs)", key) and not re.match(r"(?:[^:]+:)?(?:stub|wrapper):", key)
dyn = {l.split(" ", 1)[1] for l in open(dynf).read().splitlines() if unit(l.split(" ", 1)[0])}
def name(p):
    return p.rsplit("/", 1)[-1].split("-", 1)[1]
same = ifd & dyn
allowed = sorted({name(p) for p in ifd ^ dyn if may and may.search(name(p))})
bad = sorted(f"  {'IFD' if p in ifd else 'dynamic'} only: {p}" for p in ifd ^ dyn if not (may and may.search(name(p))))
label = f"{', '.join(keys)}: {len(same)} unit .drv paths identical in both modes"
if allowed:
    label += f"; {len(allowed)} downstream of an embedded product differ, as expected ({', '.join(allowed)})"
print(label, file=sys.stderr)
# No unit matching is a failure, unless the plan has no units in either
# mode (a test plan of packages that all set `test = false`).
if bad or (not same and (ifd or dyn)):
    print("FAIL: unit .drv paths differ:\n" + "\n".join(bad), file=sys.stderr)
    sys.exit(1)
EOF
      status=1
    fi
  done

  # Products: the same bytes. Dynamic mode's docs are a link to the docs
  # derivation's output, through its wrapper: compared where it leads.
  follow() {
    local p=$1
    while [ -L "$p" ]; do p=$(real "$(readlink "$p")"); done
    printf '%s' "$p"
  }
  for p in "$(real "$dyn")"/products/*/*/*/*; do
    [ -L "$p" ] || continue
    name=${p#"$(real "$dyn")/products/"}
    a=$(follow "$(real "$(readlink "$p")")")
    b=$(follow "$(real "$(readlink "$(real "$ifd")/products/$name")")")
    ha=$(nix hash path "$a")
    hb=$(nix hash path "$b")
    if [ "$ha" = "$hb" ]; then
      echo "$f: product $name identical in both modes ($ha)" >&2
    else
      echo "FAIL: $f: product $name differs: $a ($ha) vs $b ($hb)" >&2
      diff -r "$a" "$b" || true
      status=1
    fi
  done
  # Test runs, doctests and checks: built (so passed) in both modes, the
  # same sets.
  for what in runs doctests checks; do
    for m in dyn ifd; do
      d=$(real "${!m}")/$what
      if [ -d "$d" ]; then (cd "$d" && find . -mindepth 1 | sort); fi >"$WORK/$f-$what.$m"
    done
    if diff -u "$WORK/$f-$what.ifd" "$WORK/$f-$what.dyn"; then
      echo "$f: $(grep -c . "$WORK/$f-$what.ifd") $what entries built in both modes" >&2
    else
      echo "FAIL: $f: different $what" >&2
      status=1
    fi
  done
  # The same test outcomes: each log's result lines, timings removed.
  if ! python3 - "$WORK/store" "$(real "$ifd")" "$(real "$dyn")" <<'EOF'; then
import os, re, sys
store, ifd, dyn = sys.argv[1:]
line = re.compile(r"^(test .* \.\.\. .*|\s*(PASS|FAIL|SKIP|TRY \d+ \w+|SIGSEGV|TIMEOUT|TMT|SLOW|SIGKILL)\b.*|.*skipped: .*)$")
def resolve(p):
    # Follow symlinks inside the private store (absolute /nix/store targets).
    for _ in range(40):
        if not os.path.islink(p):
            return p
        t = os.readlink(p)
        p = store + t if t.startswith("/nix/store/") else os.path.join(os.path.dirname(p), t)
    raise SystemExit(f"symlink loop at {p}")
def outcomes(root):
    out = {}
    for sub in ("runs", "doctests", "apps"):
        top = resolve(os.path.join(root, sub))
        for dirpath, dirs, files in os.walk(top):
            for n in dirs + files:
                p = os.path.join(dirpath, n)
                rel = os.path.join(sub, os.path.relpath(p, top))
                t = resolve(p)
                for log in (t, os.path.join(t, "log"), os.path.join(t, "tests")):
                    if os.path.isfile(log):
                        with open(log, errors="replace") as fh:
                            ls = [re.sub(r"\[[^\]]*\]", "[]", l.rstrip()) for l in fh if line.match(l.rstrip())]
                        out[rel] = sorted(set(ls))
                        break
    return out
a, b = outcomes(ifd), outcomes(dyn)
bad = [k for k in sorted(set(a) | set(b)) if a.get(k) != b.get(k)]
for k in bad:
    print(f"  {k}:\n    IFD     {a.get(k)}\n    dynamic {b.get(k)}", file=sys.stderr)
n = sum(len(v) for v in a.values())
print(f"{len(a)} logs, {n} test outcomes: {'identical' if not bad else 'DIFFERENT'} in both modes", file=sys.stderr)
# No log at all is a failure only when there are runs or doctests to read.
linked = any(
    os.path.islink(os.path.join(d, n))
    for sub in ("runs", "doctests")
    for d, ds, fs in os.walk(os.path.join(ifd, sub))
    for n in ds + fs
)
sys.exit(1 if bad or (linked and not a) else 0)
EOF
    echo "FAIL: $f: different test outcomes" >&2
    status=1
  fi
  # Test-run input closures (`closures/` in build.<fixture>): the same
  # paths in both modes. A path of the same name with other bytes differs;
  # one with the same bytes (a run spec, `runInfo` in lib/test-runs.nix,
  # copied from a wrapper) is the same.
  if [ -d "$(real "$ifd")/closures" ] || [ -d "$(real "$dyn")/closures" ]; then
    if ! python3 - "$WORK/store" "$(real "$ifd")/closures" "$(real "$dyn")/closures" <<'EOF'; then
import os, subprocess, sys
store, ifd, dyn = sys.argv[1:]
def closures(top):
    # Each run's entry links a closure listing's output (an absolute
    # /nix/store path, inside the private store).
    out = {}
    for d, ds, fs in os.walk(top):
        for n in ds + fs:
            p = os.path.join(d, n)
            if os.path.islink(p):
                listing = store + os.readlink(p)
                out[os.path.relpath(p, top)] = open(os.path.join(listing, "closure")).read().split()
    return out
def name(p):
    return p.rsplit("/", 1)[-1].split("-", 1)[1]
def nar(p):
    return subprocess.run(["nix", "hash", "path", store + p], check=True, capture_output=True, text=True).stdout.strip()
a, b = closures(ifd), closures(dyn)
bad = []
if not a or set(a) != set(b):
    bad.append(f"  runs: IFD {sorted(a)}, dynamic {sorted(b)}")
for k in sorted(set(a) & set(b)):
    x, y = set(a[k]), set(b[k])
    byName = lambda s: {name(p): p for p in s}
    nx, ny = byName(x - y), byName(y - x)
    for n in sorted(set(nx) | set(ny)):
        p, q = nx.get(n), ny.get(n)
        if p and q and nar(p) == nar(q):
            continue
        bad.append(f"  {k}: IFD {p}, dynamic {q}")
print(f"{len(a)} test-run closures: {'the same' if not bad else 'DIFFERENT'} in both modes", file=sys.stderr)
print("\n".join(bad), file=sys.stderr)
sys.exit(1 if bad else 0)
EOF
      echo "FAIL: $f: different test-run closures" >&2
      status=1
    fi
  fi
  # explainSharing in dynamic mode (through IFD mode's units.json).
  if [ "$(field "$WORK/batch/explain.json" "$f")" = true ]; then
    echo "$f: explainSharing works in dynamic-derivation mode" >&2
  else
    echo "FAIL: $f: explainSharing in dynamic-derivation mode" >&2
    status=1
  fi
done

# Content-addressed cutoff of test runs (`cutoff.<name>` in default.nix),
# as tests/test-cutoff and tests/test-options check it in IFD mode. The
# store is kept between runs, so the edit is new on each run: what the
# second build builds shows what the edit re-ran.
edit=$(date +%s)
for c in test-cutoff test-cutoff-source test-options; do
  case " ${fixtures[*]} " in *" ${c%-source} "*) ;; *) continue ;; esac
  say "$c: test-run cutoff in dynamic-derivation mode (edit $edit)"
  cbuild() { mbuild --arg mode '"dynamic"' --argstr cutoffEdit "$edit" "$@"; }
  attrs=(kept)
  ok=1
  if ! cbuild "${attrs[@]/#/cutoff.$c.before.}" >"$WORK/cutoff-before.out" 2>"$WORK/cutoff-before.log"; then
    tail -30 "$WORK/cutoff-before.log" >&2
    ok=0
  elif ! cbuild "${attrs[@]/#/cutoff.$c.after.}" >"$WORK/cutoff-after.out" 2>"$WORK/cutoff-after.log"; then
    tail -30 "$WORK/cutoff-after.log" >&2
    ok=0
  fi
  if [ $ok = 1 ]; then
    grep -o "building '[^']*'" "$WORK/cutoff-after.log" | sed 's/^building //' >"$WORK/cutoff-after.built" || true
    echo "built after the edit:" >&2
    sed 's/^/  /' "$WORK/cutoff-after.built" >&2
    drv() { nixm path-info --derivation -f "$REPO/tests/dynamic" --arg mode '"dynamic"' --argstr cutoffEdit "$edit" "cutoff.$c.$1"; }
    keptName=$(basename "$(drv before.kept)" | cut -d- -f2-)
    # Not vacuous: the edit changed the run's derivation.
    if [ "$(drv before.kept)" = "$(drv after.kept)" ]; then
      echo "the edit did not change the kept run's derivation (vacuous)" >&2
      ok=0
    fi
    if [ "$(head -1 "$WORK/cutoff-before.out")" != "$(head -1 "$WORK/cutoff-after.out")" ]; then
      echo "the kept run has a new output path" >&2
      ok=0
    fi
    if grep -qF "$keptName" "$WORK/cutoff-after.built"; then
      echo "the kept run ($keptName) was re-run" >&2
      ok=0
    fi
    # The binary's copy out of its wrapper (`-bin`) is the strip stage's
    # input here; when the copy comes out the same, the stage is not
    # rebuilt, and the copy alone shows the edit reached the binary.
    case $c in
      test-cutoff | test-cutoff-source)
        grep -Eq 'alpha-lib-alpha-bin(-strip)?\.drv' "$WORK/cutoff-after.built" || {
          echo "alpha's test binary was not copied again (vacuous)" >&2
          ok=0
        }
        ;;
      test-options)
        grep -Eq 'app-data-bin(-strip)?\.drv' "$WORK/cutoff-after.built" || {
          echo "the stripped copy was not rebuilt (vacuous)" >&2
          ok=0
        }
        ;;
    esac
  fi
  if [ $ok = 1 ]; then
    echo "$c: the kept test run was not re-run after the edit" >&2
  else
    echo "FAIL: $c: test-run cutoff in dynamic-derivation mode" >&2
    status=1
  fi
done

# repo.nixFeatures is all Nix must allow: each of these fixtures, in each
# mode with `ca` off and on, builds with `experimental-features` set to
# exactly the features its record lists and `allow-import-from-derivation`
# to its `importFromDerivation`, and its dev shell instantiates with the
# same settings. walking-skeleton imports nothing in dynamic mode, its
# dev shell included; doctests has doctests (`outputOf`); derivation-root
# imports its `root` in both modes.
nixFeaturesFixtures=(walking-skeleton doctests derivation-root)
for f in "${nixFeaturesFixtures[@]}"; do
  case " ${fixtures[*]} " in *" $f "*) ;; *) continue ;; esac
  for mode in ifd dynamic; do
    for ca in false true; do
      record=$(nixm eval --json -f "$REPO/tests/dynamic" --arg mode "\"$mode\"" --arg ca "$ca" "nixFeatures.$f")
      read -r ifdAllowed features < <(python3 -c '
import json, sys
r = json.loads(sys.argv[1])
names = {"caDerivations": "ca-derivations", "dynamicDerivations": "dynamic-derivations"}
print("true" if r["importFromDerivation"] else "false", " ".join(n for k, n in names.items() if r[k]))
' "$record")
      say "$f: mode = $mode, ca = $ca: experimental-features = \"$features\", allow-import-from-derivation = $ifdAllowed"
      if "$NIX_DYNAMIC/bin/nix-build" --store "$STORE" "$REPO/tests/dynamic" --no-out-link \
        --option experimental-features "$features" --option allow-import-from-derivation "$ifdAllowed" \
        --arg mode "\"$mode\"" --arg ca "$ca" -A "build.$f" >"$WORK/features.log" 2>&1; then
        echo "$f: builds with exactly $record" >&2
      else
        tail -30 "$WORK/features.log" >&2
        echo "FAIL: $f (mode = $mode, ca = $ca) needs more than $record" >&2
        status=1
      fi
      if "$NIX_DYNAMIC/bin/nix-instantiate" --store "$STORE" "$REPO/tests/dynamic" \
        --option experimental-features "$features" --option allow-import-from-derivation "$ifdAllowed" \
        --arg mode "\"$mode\"" --arg ca "$ca" -A "devShell.$f" >"$WORK/features.log" 2>&1; then
        echo "$f: its dev shell instantiates with exactly $record" >&2
      else
        tail -30 "$WORK/features.log" >&2
        echo "FAIL: $f's dev shell (mode = $mode, ca = $ca) needs more than $record" >&2
        status=1
      fi
    done
  done
done

# `nix log` of each test run and doctest of doctests' repo.checks, in both
# modes as the batch built them, prints its output: a test run's own, and
# a doctest check's, which links the doctest derivation through its
# wrapper, the doctests' (`rootShape` in lib/instantiate.nix).
case " ${fixtures[*]} " in
  *" doctests "*)
    for mode in dynamic ifd; do
      say "doctests: nix log of each check (mode = $mode)"
      modeArgs=(--arg mode "\"$mode\"")
      [ "$mode" = ifd ] && modeArgs+=(--arg ca true)
      mapfile -t checkDrvs < <(nixm eval --json -f "$REPO/tests/dynamic" "${modeArgs[@]}" repos.doctests.checks \
        --apply 'cs: builtins.mapAttrs (_: d: { drv = d.drvPath; group = d.breakbulkCheckGroup or false; }) cs' | python3 -c '
import json, re, sys
for n, d in sorted(json.load(sys.stdin).items()):
    if not d["group"] and re.search(r"/(test|bench)/|/doctest$", n):
        print(n, d["drv"])
')
      doctestChecks=0
      for line in "${checkDrvs[@]}"; do
        name=${line%% *}
        drv=${line#* }
        if ! nixm log "$drv" >"$WORK/check.log" 2>"$WORK/check.err"; then
          cat "$WORK/check.err" >&2
          echo "FAIL: doctests ($mode): nix log $name" >&2
          status=1
        elif ! grep -q '^test result: ok\.' "$WORK/check.log"; then
          cat "$WORK/check.log" >&2
          echo "FAIL: doctests ($mode): nix log $name has no test result" >&2
          status=1
        else
          case $name in */doctest) doctestChecks=$((doctestChecks + 1)) ;; esac
        fi
      done
      if [ "$doctestChecks" -eq 0 ]; then
        echo "FAIL: doctests ($mode): no doctest check (vacuous)" >&2
        status=1
      else
        echo "doctests ($mode): nix log shows each of ${#checkDrvs[@]} checks' test result, $doctestChecks doctests" >&2
      fi
    done
    ;;
esac

# Without import from derivation, derivation-root fails building its
# `root`, and the error says so (not a missing Cargo.lock).
case " ${fixtures[*]} " in
  *" derivation-root "*)
    say "derivation-root without import from derivation (dynamic-derivation mode)"
    if mbuild --option allow-import-from-derivation false --arg mode '"dynamic"' build.derivation-root \
      >"$WORK/derivation-root.log" 2>&1; then
      echo "FAIL: derivation-root built without import from derivation" >&2
      status=1
    elif grep -qF "while building mkRepository's \`root\`" "$WORK/derivation-root.log" &&
      grep -qF "allow-import-from-derivation' is disabled" "$WORK/derivation-root.log"; then
      echo "derivation-root without import from derivation: fails naming \`root\`" >&2
    else
      tail -30 "$WORK/derivation-root.log" >&2
      echo "FAIL: derivation-root without import from derivation failed otherwise" >&2
      status=1
    fi
    ;;
esac

# A check variant (no roots) builds every unit through `units.drv`.
case " ${fixtures[*]} " in
  *" walking-skeleton "*)
    say "check variant (dynamic-derivation mode)"
    if c=$(mbuild --arg mode '"dynamic"' checkVariant); then
      echo "check variant: $(cat "$(real "$c")"/* 2>/dev/null | wc -l) entries" >&2
    else
      echo "FAIL: the check variant did not build" >&2
      status=1
    fi
    ;;
esac

# With a `roots.build` that leaves out tool's bin, roots-override's build
# plan has a root that was not predicted: the outer derivation fails,
# naming it.
case " ${fixtures[*]} " in
  *" roots-override "*)
    say "roots-override with a root left out (dynamic-derivation mode)"
    if mbuild --arg mode '"dynamic"' unpredicted >"$WORK/unpredicted.log" 2>&1; then
      echo "FAIL: roots-override built with a root left out" >&2
      status=1
    elif grep -qF 'the plan has roots that were not predicted: tool/bin/tool' "$WORK/unpredicted.log"; then
      echo "roots-override with a root left out: fails with the unpredicted root" >&2
    else
      tail -30 "$WORK/unpredicted.log" >&2
      echo "FAIL: roots-override with a root left out failed otherwise" >&2
      status=1
    fi
    ;;
esac

# With source prediction, manifest-dir's bin references its predicted
# view, which exists only once the outer derivation runs:
# noSourceReferences and removeSourceReferences know it by its name.
case " ${fixtures[*]} " in
  *" manifest-dir "*)
    say "manifest-dir with predictSources (dynamic-derivation mode)"
    if mbuild --arg mode '"dynamic"' manifestDirPredicted >"$WORK/manifest-dir-predicted.log" 2>&1; then
      echo "FAIL: noSourceReferences passed for a product that references its predicted view" >&2
      status=1
    elif grep -qE 'references source .*-breakbulk-source directly$' "$WORK/manifest-dir-predicted.log"; then
      echo "manifest-dir with predictSources: noSourceReferences names the predicted view" >&2
    else
      tail -30 "$WORK/manifest-dir-predicted.log" >&2
      echo "FAIL: manifest-dir with predictSources failed otherwise" >&2
      status=1
    fi
    say "manifest-dir with predictSources and removeSourceReferences (dynamic-derivation mode)"
    if mbuild --arg mode '"dynamic"' manifestDirPredictedScrubbed >"$WORK/manifest-dir-predicted-scrubbed.log" 2>&1; then
      echo "manifest-dir with predictSources: removeSourceReferences blanks the predicted view" >&2
    else
      tail -30 "$WORK/manifest-dir-predicted-scrubbed.log" >&2
      echo "FAIL: removeSourceReferences left the predicted view in manifest-dir" >&2
      status=1
    fi
    ;;
esac

# The plans' `buildScriptPaths` checks, failing and passing, read the runs
# through `runs.drv`.
case " ${fixtures[*]} " in
  *" declared-paths "*)
    say "declared-paths checks (dynamic-derivation mode)"
    if mbuild --arg mode '"dynamic"' -L declaredPaths >"$WORK/declared-paths.log" 2>&1; then
      echo "declared-paths: the plans' checks fail and pass as in IFD mode" >&2
    else
      tail -40 "$WORK/declared-paths.log" >&2
      echo "FAIL: declared-paths checks in dynamic-derivation mode" >&2
      status=1
    fi
    ;;
esac

[ $status -eq 0 ] && say "all fixtures: OK"
exit $status
