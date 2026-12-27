#!/bin/bash
set -euo pipefail

app=${1:?Usage: verify-app-architecture.sh /path/to/Rei.app}
verify_arm64() {
    local architectures
    architectures=$(xcrun lipo -archs "$1")
    if [[ "$architectures" != arm64 ]]; then
        echo "Expected arm64 only for $1, found: $architectures" >&2
        exit 65
    fi
}

executable=$(plutil -extract CFBundleExecutable raw -o - "$app/Contents/Info.plist")
verify_arm64 "$app/Contents/MacOS/$executable"
for framework in "$app/Contents/Frameworks/"*.framework; do
    [[ -d "$framework" ]] || continue
    binary=$(plutil -extract CFBundleExecutable raw -o - "$framework/Resources/Info.plist")
    verify_arm64 "$framework/$binary"
done
"$(dirname "$0")/verify_media_tools.sh" "$app/Contents/MacOS/ffmpeg"
