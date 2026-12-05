#!/usr/bin/env bash
# Offline checks of tools/atv_install.mjs: never touches the network or a device.
# Run: bash tools/tests/atv_install_check.sh   (prints "ok" and exits 0 only when all five checks hold)
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOL="$ROOT/tools/atv_install.mjs"
SCRATCH="${TMPDIR:-${HOME}/.cache}/atv-install-check"
mkdir -p "$SCRATCH"
DIR="$(mktemp -d "$SCRATCH/atv-check.XXXXXX")"
export TMPDIR="$DIR"
IPA="$DIR/Player-1-abc1234.ipa"
printf 'not a real ipa\n' > "$IPA"
SUM="$(sha256sum "$IPA" | cut -d' ' -f1)"

failures=0
expect() { # <name> <expected exit> <actual exit>
  if [ "$2" != "$3" ]; then echo "FAIL $1: expected exit $2, got $3"; failures=$((failures + 1)); fi
}

out="$(node "$TOOL" --check "$IPA" 2>&1)"; code=$?
expect "check without SHA256SUMS" 0 "$code"
case "$out" in *"$SUM"*) ;; *) echo "FAIL check without SHA256SUMS: hash not printed"; failures=$((failures + 1)) ;; esac

printf '%s  %s\n' "$SUM" "$(basename "$IPA")" > "$DIR/SHA256SUMS"
node "$TOOL" --check "$IPA" > /dev/null 2>&1; expect "check with matching entry" 0 $?

printf '%s  %s\n' "0000000000000000000000000000000000000000000000000000000000000000" "$(basename "$IPA")" > "$DIR/SHA256SUMS"
node "$TOOL" --check "$IPA" > /dev/null 2>&1; expect "check with wrong entry" 4 $?

node "$TOOL" --check "$DIR/missing.ipa" > /dev/null 2>&1; expect "check of a missing file" 2 $?

rm -f "$DIR/SHA256SUMS"
env -u ATV_BASE node "$TOOL" "$IPA" > /dev/null 2>&1; expect "install without ATV_BASE" 2 $?

# Remove only what this script created.
rm -f "$IPA" "$DIR/SHA256SUMS"
rmdir "$DIR" 2>/dev/null

if [ "$failures" -eq 0 ]; then echo ok; exit 0; fi
exit 1
