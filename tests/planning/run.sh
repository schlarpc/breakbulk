#!/usr/bin/env bash
# Planning on another system against planning on the units' own system,
# for aarch64-linux units planned on this x86_64-linux machine
# (tests/planning/default.nix, `compare`):
#
#   tests/planning/run.sh [-- nix options]
#   nix run .#test-planning-system
#
# 1. Planned here, with no aarch64-linux builder (`extra-platforms` and
#    `builders` empty): every plan, unit and product of the fixtures, and a
#    NixOS configuration's toplevel, evaluate.
# 2. Planned on aarch64-linux itself (binfmt emulation or a builder): the
#    plans are the same bytes, and the units, products and toplevel the
#    same derivations.
# 3. The toolchain check (`<ws>/planning-toolchain`), which runs both
#    toolchains' rustc and cargo, passes.
#
# Step 2 and 3 build breakbulk's planning tools for aarch64-linux, so they
# are slow under emulation (about 20 minutes the first time).
#
# Environment: REPO, the breakbulk checkout (default: this script's ../..).
set -euo pipefail

here=$(dirname "$(readlink -f "$0")")
REPO=${REPO:-$(readlink -f "$here/../..")}
if [ "${1:-}" = -- ]; then shift; fi

say() { printf '\n== [%s] %s\n' "$(date +%T)" "$*" >&2; }
fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
ev() { nix-instantiate --read-write-mode --eval --strict --json "$REPO/tests/planning" "$@"; }
hereOnly=(--option extra-platforms '' --option builders '')

say "planned here, without an aarch64-linux builder"
planned=$(ev -A compare.planned "${hereOnly[@]}" "$@")
nixosPlanned=$(ev -A compare.nixos.planned "${hereOnly[@]}" "$@")
echo "toplevel: $nixosPlanned" >&2

say "planned on aarch64-linux"
native=$(ev -A compare.native "$@")
nixosNative=$(ev -A compare.nixos.native "$@")

say "comparing"
for f in $(jq -r 'keys[]' <<<"$planned"); do
  for part in plans units products; do
    a=$(jq -S --arg f "$f" --arg p "$part" '.[$f][$p]' <<<"$planned")
    b=$(jq -S --arg f "$f" --arg p "$part" '.[$f][$p]' <<<"$native")
    if [ "$a" != "$b" ]; then
      diff <(printf '%s\n' "$b") <(printf '%s\n' "$a") | head -40 >&2 || true
      fail "$f: the $part differ between planning on aarch64-linux (<) and here (>)"
    fi
  done
  echo "ok: $f: $(jq --arg f "$f" '[.[$f].units[][] | length] | add' <<<"$planned") units, the same plans and products" >&2
done
[ "$nixosPlanned" = "$nixosNative" ] || fail "the NixOS toplevel differs: $nixosNative (aarch64-linux), $nixosPlanned (here)"
echo "ok: the NixOS toplevel is the same: $nixosPlanned" >&2

say "the planning toolchain check"
nix-build "$REPO/tests/planning" -A compare.toolchainCheck --no-out-link "$@" >/dev/null
echo "ok: the toolchains are one" >&2
echo PASS >&2
exit 0
