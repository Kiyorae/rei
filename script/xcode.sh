#!/bin/sh
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)

# Match the Makefile: when only Command Line Tools are selected, a single
# installed Xcode is unambiguous and can be used without changing xcode-select.
if [ -z "${DEVELOPER_DIR:-}" ] && ! xcodebuild -version >/dev/null 2>&1; then
    xcode_count=0
    for candidate in /Applications/Xcode*.app/Contents/Developer; do
        [ -d "$candidate" ] || continue
        xcode_count=$((xcode_count + 1))
        xcode_candidate=$candidate
    done
    if [ "$xcode_count" -eq 1 ]; then
        DEVELOPER_DIR=$xcode_candidate
        export DEVELOPER_DIR
    fi
fi

derived=${DERIVED_DATA_PATH:-"$root/.build/xcode"}
mkdir -p "$derived"
derived=$(cd "$derived" && pwd -P)

if [ "${1:-}" = --package-tests ]; then
    shift
    set -- -workspace "$root/Configuration/PackageTests.xcworkspace" -scheme ReiTests "$@"
    export TEST_RUNNER_REI_TEST_FFMPEG="$root/.build/media-dependencies/bundle/ffmpeg"
    for name in REI_INTEROP_PYTHON REI_CONTENT_PREVIEW_DIRECTORY REI_WORKSPACE_PREVIEW_DIRECTORY \
        REI_LIVE_MILKY_API_PORT REI_LIVE_MILKY_TOKEN REI_LIVE_MILKY_SELF_ID REI_LIVE_MILKY_WEBHOOK_URL \
        REI_LIVE_MILKY_EXPECT_WEBSOCKET; do
        if value=$(printenv "$name"); then export "TEST_RUNNER_$name=$value"; fi
    done
else
    set -- -project "${PROJECT:-$root/Rei.xcodeproj}" -scheme "${SCHEME:-Rei App}" "$@"
fi

if [ -n "${REI_SOURCE_PACKAGES_DIR:-}" ]; then
    set -- -clonedSourcePackagesDirPath "$REI_SOURCE_PACKAGES_DIR" \
        -disableAutomaticPackageResolution -skipPackageUpdates \
        -skipMacroValidation -skipPackagePluginValidation "$@"
fi

if [ -n "${REI_XCODE_JOBS:-}" ]; then
    set -- -jobs "$REI_XCODE_JOBS" "$@"
fi

exec xcodebuild -derivedDataPath "$derived" -onlyUsePackageVersionsFromResolvedFile \
    -xcconfig "$root/Configuration/CompilationCache.xcconfig" \
    "REI_WORKTREE_ROOT=$root" "REI_DERIVED_DATA=$derived" \
    "REI_CAS_PATH=${REI_CAS_PATH:-$HOME/Library/Developer/Xcode/CompilationCache.noindex}" "$@"
