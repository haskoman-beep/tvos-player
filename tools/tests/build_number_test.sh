#!/usr/bin/env bash
# Build numbers of the CI (tools/build_number.sh) and their use in the workflow.
# Run: bash tools/tests/build_number_test.sh   (prints "ok" and exits 0 only when everything holds)
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
failures=0
fail() { echo "FAIL $*"; failures=$((failures + 1)); }
expect() { # <arguments> <expected output>
  local got; got=$(bash tools/build_number.sh $1 2>/dev/null)
  [ "$got" = "$2" ] || fail "build_number.sh $1: expected '$2', got '$got'"
}
# The same examples as in AppUpdateTests.swift (the app applies the same rule).
expect 382 382
expect 384 384
expect 385 1385
expect "--run 384" 384
expect "--run 1385" 385
for bad in "" abc "38 5" "-1"; do
  bash tools/build_number.sh "$bad" > /dev/null 2>&1 && fail "accepted '$bad'"
done
# The raw run number must not reach a version, tag, title or note again.
grep -nE 'GITHUB_RUN_NUMBER|github\.run_number' .github/workflows/build.yml | grep -v 'build_number\.sh "\$GITHUB_RUN_NUMBER"' | grep -vE '^[0-9]+: *#' \
  && fail "build.yml uses the raw run number"
[ "$failures" = 0 ] && echo ok
exit "$failures"
