#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
# Xcode Cloud runs this after it clones the repository, before it builds (docs/TESTFLIGHT.md). It does what a
# developer's Mac has in App/Signing.local.xcconfig, which git ignores, and takes the version from the tag.
# Xcode Cloud gives the team (CI_TEAM_ID), the tag (CI_TAG) and the build number itself.
set -eu
cd "$(dirname "$0")/.."

# The team, and the GPU in the background for the develop after a take (App/Signing.xcconfig): a paid team signs it.
# A workflow whose environment sets TONALITE_NO_BACKGROUND_GPU builds without, should Apple refuse the entitlement.
{
    echo "// Written by ci_scripts/ci_post_clone.sh."
    if [ -n "${CI_TEAM_ID:-}" ]; then echo "DEVELOPMENT_TEAM = $CI_TEAM_ID"; fi
    if [ -z "${TONALITE_NO_BACKGROUND_GPU:-}" ]; then echo "CODE_SIGN_ENTITLEMENTS = Tonalite.entitlements"; fi
} > Signing.local.xcconfig

# Which build this is, for the top of Settings (App/Signing.xcconfig).
{
    echo "// Written by ci_scripts/ci_post_clone.sh."
    echo "TONALITE_COMMIT = $(printf %s "${CI_COMMIT:-}" | cut -c1-7)"
    echo "TONALITE_BUILT_BY = Xcode Cloud"
} > Build.local.xcconfig
# Xcode Cloud's own build number, so that each build reads apart in Settings and in TestFlight.
if [ -n "${CI_BUILD_NUMBER:-}" ]; then
    sed -i '' "s/CURRENT_PROJECT_VERSION = [^;]*;/CURRENT_PROJECT_VERSION = $CI_BUILD_NUMBER;/" Tonalite.xcodeproj/project.pbxproj
fi

# A tag vX.Y.Z is version X.Y.Z; any other build keeps the project's. A letter after it (v0.2.8b, the owner,
# 2026-12-28) is another build of the same version: Apple takes numbers alone as a version, and tells the builds
# apart by the build number above.
case "${CI_TAG:-}" in
    v[0-9]*.[0-9]*.[0-9]*)
        version="$(printf '%s' "${CI_TAG#v}" | sed 's/[a-z]*$//')"
        sed -i '' "s/MARKETING_VERSION = [^;]*;/MARKETING_VERSION = $version;/" Tonalite.xcodeproj/project.pbxproj
        echo "Version $version, from the tag $CI_TAG"
        ;;
esac

# Xcode 26 ships the Metal compiler as a separate download; the engine's shaders need it.
xcrun metal --version > /dev/null 2>&1 || xcodebuild -downloadComponent MetalToolchain
