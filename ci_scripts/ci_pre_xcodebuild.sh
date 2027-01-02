#!/bin/sh

# Xcode Cloud runs tests on a machine that has the ci_scripts folder but not
# the rest of the repository. CopyPolicyTests and ClipboardConsolidationTests
# read the package's source files, so put those files back where the tests look
# for them. AppInfoPlistTests reads the app's Info.plist. PackageSources and
# App-Info.plist in ci_scripts are symbolic links, which Xcode Cloud makes
# available on the test machine.

set -eu

[ "${CI_XCODEBUILD_ACTION:-}" = "test-without-building" ] || exit 0

scripts=$(cd "$(dirname "$0")" && pwd)
sources="$scripts/PackageSources"
repository="${CI_PRIMARY_REPOSITORY_PATH:-$(dirname "$scripts")}"
destination="$repository/StowerPackage/Sources"

if [ ! -f "$repository/Stower/Info.plist" ]; then
    mkdir -p "$repository/Stower"
    cp -L "$scripts/App-Info.plist" "$repository/Stower/Info.plist"
fi

if [ -d "$destination/StowerFeatureV2" ]; then
    echo "Package sources are already in $destination"
    exit 0
fi

if [ ! -d "$sources/StowerFeatureV2" ]; then
    echo "error: package sources are missing from $sources" >&2
    ls -la "$scripts" >&2
    exit 1
fi

mkdir -p "$destination"
cp -RL "$sources/." "$destination/"
echo "Copied $(find "$destination" -name '*.swift' | wc -l | tr -d ' ') Swift files to $destination"
