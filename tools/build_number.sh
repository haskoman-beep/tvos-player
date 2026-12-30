#!/usr/bin/env bash
# Build number of a CI run, and back. Runs from 385 on are numbered 1000 higher than the run, so CI builds stand above
# the test builds built and numbered locally (up to 400): the app compares these numbers before it offers an update.
# Older runs keep their number (releases up to build-382). The app applies the same rule to the run number it reads
# from the GitHub API: `GitHubBuilds.buildNumber(run:)` in AppUpdate.swift; change both together.
#
# Usage: tools/build_number.sh RUN          run number → build number   (385 → 1385)
#        tools/build_number.sh --run BUILD  build number → run number   (1385 → 385)
set -euo pipefail
first=385 offset=1000
back=0
if [ "${1:-}" = --run ]; then back=1; shift; fi
n=${1:-}
case "$n" in ''|*[!0-9]*) echo "build_number: not a number: '$n'" >&2; exit 2 ;; esac
if [ "$back" = 1 ]; then
  if [ "$n" -ge $((first + offset)) ]; then n=$((n - offset)); fi
elif [ "$n" -ge "$first" ]; then
  n=$((n + offset))
fi
echo "$n"
