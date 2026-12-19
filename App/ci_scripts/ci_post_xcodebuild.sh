#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
# Xcode Cloud runs this after its build action (docs/TESTFLIGHT.md, "The full suite in Xcode Cloud"). In the workflow
# named "Full suite" alone, it runs what a release tag waits for on a Mac (docs/TESTING.md): the engine's regression
# run, then every test of the screens on a simulator with one photo of TestSets. Any failure fails the workflow; the
# lines of each result are in this script's log. In every other workflow (the TestFlight build) it does nothing.
set -u
case "${CI_WORKFLOW:-}" in
    *"Full suite"*) ;;
    *) exit 0 ;;
esac
cd "$(dirname "$0")/../.."
status=0

echo "== The engine: dev/regress"
TONALITE_REGRESS_OUT="${CI_DERIVED_DATA_PATH:-/tmp}/regress" ./dev/regress || status=1

echo "== The screens: dev/crawl, every test, one photo"
photo="${TMPDIR:-/tmp}/tonalite-crawl-photo.dng"
cp TestSets/pano-trees/IMG_4036.dng "$photo"
out="${CI_DERIVED_DATA_PATH:-/tmp}/crawl"
TONALITE_CRAWL_OUT="$out" dev/crawl "$photo" || status=1
grep -E "Test Case .*(passed|failed|skipped)|: error: -\[" "$out/xcodebuild.log" 2>/dev/null | sed 's/^.*Test Case/Test Case/' | cut -c1-240
[ -f "$out/report.md" ] && head -60 "$out/report.md"

echo "== Full suite: $([ $status = 0 ] && echo PASSED || echo FAILED)"
exit $status
