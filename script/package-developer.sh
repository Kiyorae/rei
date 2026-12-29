#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
    echo "Usage: $0 <app-path> <output-directory>" >&2
    exit 64
fi
app_path=$1
output_directory=$2
info_plist="$app_path/Contents/Info.plist"

extract_plist_key() {
    local plist=$1 key=$2
    if command -v plutil >/dev/null 2>&1; then
        plutil -extract "$key" raw -o - "$plist"
    else
        python3 - "$plist" "$key" <<'PY'
import plistlib, sys
with open(sys.argv[1], "rb") as fh:
    data = plistlib.load(fh)
value = data.get(sys.argv[2], "")
if not isinstance(value, str):
    sys.exit(1)
print(value)
PY
    fi
}

version=$(extract_plist_key "$info_plist" CFBundleShortVersionString)
build_number=$(extract_plist_key "$info_plist" CFBundleVersion)
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$build_number" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid application version or build number." >&2
    exit 65
fi

if [[ "$(uname -s)" == Darwin ]]; then
    "$(dirname "$0")/verify-app-architecture.sh" "$app_path"
elif command -v lipo >/dev/null 2>&1; then
    verify_arm64() {
        local archs
        archs=$(lipo -archs "$1")
        # LLVM lipo can print a trailing space after the architecture.
        if [[ ! "$archs" =~ ^[[:space:]]*arm64[[:space:]]*$ ]]; then
            echo "Expected arm64 only for $1, found: $archs" >&2
            exit 65
        fi
    }
    executable=$(extract_plist_key "$info_plist" CFBundleExecutable)
    for binary in "$app_path/Contents/MacOS/$executable" "$app_path/Contents/MacOS/ffmpeg"; do
        verify_arm64 "$binary"
    done
    for framework in "$app_path/Contents/Frameworks/"*.framework; do
        [[ -d "$framework" ]] || continue
        fw_exec=$(extract_plist_key "$framework/Resources/Info.plist" CFBundleExecutable)
        verify_arm64 "$framework/$fw_exec"
    done
fi

artifact="Rei-v${version}-${build_number}-developer.zip"
mkdir -p "$output_directory"
for name in "$artifact" SHA256SUMS; do
    if [[ -e "$output_directory/$name" ]]; then
        echo "Refusing to overwrite developer artifact: $output_directory/$name" >&2
        exit 73
    fi
done
staging_root=$(mktemp -d "${TMPDIR:-/tmp}/rei-developer.XXXXXX")
cleanup() { rm -rf -- "$staging_root"; }
trap cleanup EXIT

# Sign a copy so packaging never changes the build product or its release identity.
if [[ "$(uname -s)" == Darwin ]]; then
    ditto "$app_path" "$staging_root/Rei.app"
    for framework in "$staging_root/Rei.app/Contents/Frameworks/"*.framework; do
        [[ -d "$framework" ]] || continue
        codesign --force --sign - --timestamp=none "$framework"
    done
    codesign --force --sign - --timestamp=none "$staging_root/Rei.app/Contents/MacOS/ffmpeg"
    codesign --force --sign - --timestamp=none "$staging_root/Rei.app"
    codesign --verify --deep --strict "$staging_root/Rei.app"
    ditto -c -k --sequesterRsrc --keepParent "$staging_root/Rei.app" "$output_directory/$artifact"
    (cd "$output_directory" && shasum -a 256 "$artifact" > SHA256SUMS)
else
    cp -a "$app_path" "$staging_root/Rei.app"
    for framework in "$staging_root/Rei.app/Contents/Frameworks/"*.framework; do
        [[ -d "$framework" ]] || continue
        rcodesign sign "$framework"
    done
    rcodesign sign "$staging_root/Rei.app/Contents/MacOS/ffmpeg"
    rcodesign sign "$staging_root/Rei.app"
    abs_output=$(cd "$output_directory" && pwd -P)
    python3 - "$staging_root" "$abs_output/$artifact" <<'PY'
import os, stat, sys, zipfile

root, out_zip = sys.argv[1], sys.argv[2]
bundle = os.path.join(root, "Rei.app")
with zipfile.ZipFile(out_zip, "w", compression=zipfile.ZIP_DEFLATED) as zf:
    for dirpath, dirnames, filenames in os.walk(bundle):
        dirnames.sort()
        filenames.sort()
        rel_dir = os.path.relpath(dirpath, root)
        if os.path.islink(dirpath):
            target = os.readlink(dirpath)
            zi = zipfile.ZipInfo(rel_dir)
            zi.create_system = 3
            zi.external_attr = (stat.S_IFLNK | 0o777) << 16
            zf.writestr(zi, target)
            dirnames[:] = []
            continue
        dir_stat = os.lstat(dirpath)
        dir_info = zipfile.ZipInfo(rel_dir + "/")
        dir_info.create_system = 3
        dir_info.external_attr = (stat.S_IFDIR | stat.S_IMODE(dir_stat.st_mode)) << 16 | 0x10
        zf.writestr(dir_info, b"")
        for name in filenames:
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, root)
            st = os.lstat(full)
            if stat.S_ISLNK(st.st_mode):
                zi = zipfile.ZipInfo(rel)
                zi.create_system = 3
                zi.external_attr = (stat.S_IFLNK | 0o777) << 16
                zf.writestr(zi, os.readlink(full))
            else:
                zi = zipfile.ZipInfo.from_file(full, rel)
                zi.create_system = 3
                zi.external_attr = (stat.S_IFREG | stat.S_IMODE(st.st_mode)) << 16
                with open(full, "rb") as fh:
                    zf.writestr(zi, fh.read(), compress_type=zipfile.ZIP_DEFLATED)
PY
    (
        cd "$output_directory"
        if command -v shasum >/dev/null 2>&1; then
            shasum -a 256 "$artifact" > SHA256SUMS
        else
            sha256sum "$artifact" > SHA256SUMS
        fi
    )
fi
printf 'Developer app: %s/%s\n' "$output_directory" "$artifact"
