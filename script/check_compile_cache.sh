#!/bin/bash
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd -P)
cd "$root"
mkdir -p .build
scratch=$(mktemp -d "$root/.build/cache-check.XXXXXX")
threshold=${CACHE_HIT_MINIMUM:-99}
configuration=${CACHE_CONFIGURATION:-Debug}
invalidation_check=${CACHE_INVALIDATION_CHECK:-1}
edit_hit_minimum=80
edit_miss_maximum=20
case "$configuration" in Debug|Release) ;; *) echo 'CACHE_CONFIGURATION must be Debug or Release.' >&2; exit 2 ;; esac
case "$invalidation_check" in 0|1) ;; *) echo 'CACHE_INVALIDATION_CHECK must be 0 or 1.' >&2; exit 2 ;; esac
if ! awk -v value="$threshold" 'BEGIN { exit !(value ~ /^[0-9]+(\.[0-9]+)?$/) }'; then
    echo "CACHE_HIT_MINIMUM must be a number: $threshold" >&2
    exit 2
fi
case "${CACHE_PRODUCT:-app}" in
    app)
        action=(build)
        destination=generic/platform=macOS
        product="Build/Products/$configuration/Rei.app"
        edit_file=Sources/ReiUI/Native/AboutViewController.swift
        edit_literal='Rei for macOS'
        binaries=(
            "$product/Contents/MacOS/Rei"
            "$product/Contents/MacOS/Rei.debug.dylib"
        )
        ;;
    tests)
        action=(--package-tests build-for-testing)
        destination="platform=macOS,arch=arm64"
        product="Build/Products/$configuration/ReiTests.xctest"
        edit_file=Tests/ReiTests/PlatformServiceTests.swift
        edit_literal='Expected a message event'
        binaries=("$product/Contents/MacOS/ReiTests")
        ;;
    *) echo 'CACHE_PRODUCT must be app or tests.' >&2; exit 2 ;;
esac

if [[ -n "${CACHE_BUILD_JOBS:-}" ]]; then
    action+=(-jobs "$CACHE_BUILD_JOBS")
fi

worktrees=()
cleanup() {
    for tree in "${worktrees[@]}"; do
        if [[ -e "$tree/.git" ]]; then git worktree remove --force "$tree" 2>/dev/null || true; fi
    done
    rm -rf "$scratch/cas" "$scratch/media" "$scratch/source.tar" "$scratch/inputs"
}
trap cleanup EXIT

measure() {
    awk '
        /^note: [0-9]+ hits? \/ [0-9]+ cacheable tasks?/ { hits = $2; tasks = $5 }
        END { printf "%d %d\n", hits, tasks }
    ' "$1"
}

copy_tree() {
    local src=$1 dst=$2
    if command -v ditto >/dev/null 2>&1 && ditto --noextattr --norsrc "$src" "$dst" 2>/dev/null; then
        return
    fi
    rm -rf "$dst"
    mkdir -p "$(dirname "$dst")"
    cp -R "$src" "$dst"
}

prepare_tree() {
    local tree=$1
    git worktree add --quiet --detach --no-checkout "$tree" HEAD
    worktrees+=("$tree")
    tar -xf "$scratch/source.tar" -C "$tree"
    git ls-files --deleted -z | while IFS= read -r -d '' path; do
        rm -f -- "$tree/$path"
    done
    mkdir -p "$tree/.build/media-dependencies"
    copy_tree "$scratch/media" "$tree/.build/media-dependencies/bundle"
}

build_tree() {
    local label=$1 tree=$2
    local log="$scratch/$label.log"
    printf 'Building %s with fresh DerivedData. Log: %s\n' "$label" "$log"
    PROJECT="$tree/Rei.xcodeproj" REI_CAS_PATH="$scratch/cas" DERIVED_DATA_PATH="$tree/.build/xcode" \
        "$tree/script/xcode.sh" "${action[@]}" -configuration "$configuration" \
        -destination "$destination" \
        ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=YES \
        > "$log" 2>&1 || {
            grep -E 'error:|CAS operation failed|Cannot allocate memory' "$log" | tail -20 >&2 || true
            tail -40 "$log" >&2
            exit 1
        }
}

./script/build_media_tools.sh
copy_tree .build/media-dependencies/bundle "$scratch/media"
git ls-files --cached --others --exclude-standard -z | while IFS= read -r -d '' path; do
    if [[ -e "$path" || -L "$path" ]]; then printf '%s\0' "$path"; fi
done > "$scratch/inputs"
tar -cf "$scratch/source.tar" --null -T "$scratch/inputs"
printf 'Source snapshot: %s\n' "$(shasum -a 256 "$scratch/source.tar" | awk '{print $1}')"

prepare_tree "$scratch/first"
prepare_tree "$scratch/second checkout"
build_tree first "$scratch/first"
build_tree second "$scratch/second checkout"

read -r first_hits first_tasks <<< "$(measure "$scratch/first.log")"
read -r second_hits second_tasks <<< "$(measure "$scratch/second.log")"
if [[ "$first_tasks" -eq 0 || "$second_tasks" -eq 0 ]]; then
    echo 'No Xcode cache metrics found.' >&2
    exit 1
fi
printf 'Cold build: %d/%d hits (%.2f%%)\n' "$first_hits" "$first_tasks" \
    "$(awk -v h="$first_hits" -v t="$first_tasks" 'BEGIN { print 100 * h / t }')"
awk -v hits="$second_hits" -v tasks="$second_tasks" -v threshold="$threshold" 'BEGIN {
    printf "Cross-worktree cache: %d/%d (%.2f%%); minimum %s%%\n", hits, tasks, 100 * hits / tasks, threshold
    exit !(100 * hits / tasks >= threshold)
}'

if [[ "$invalidation_check" -eq 1 ]]; then
    tree="$scratch/third"
    prepare_tree "$tree"
    if [[ ! -f "$tree/$edit_file" ]]; then
        echo "Expected invalidation source is missing: $edit_file" >&2
        exit 2
    fi
    marker="rei-cache-check-$$-$(date +%s)"
    xcrun python3 - "$tree/$edit_file" "$edit_literal" "$marker" <<'PY'
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
literal = sys.argv[2]
marker = sys.argv[3]
text = path.read_text(encoding="utf-8")
count = text.count(literal)
if count != 1:
    sys.exit(f"Expected one literal to edit in {path}, found {count}")
path.write_text(text.replace(literal, f"{literal} {marker}"), encoding="utf-8")
PY
    if ! grep -Fq -- "$marker" "$tree/$edit_file"; then
        echo "Could not edit $edit_file for the invalidation check." >&2
        exit 1
    fi

    build_tree third "$tree"
    read -r edit_hits edit_tasks <<< "$(measure "$scratch/third.log")"
    edit_misses=$((edit_tasks - edit_hits))
    if [[ "$edit_tasks" -eq 0 || "$edit_misses" -le 0 ]]; then
        echo "Editing $edit_file did not produce a cache miss: $edit_hits/$edit_tasks hits." >&2
        exit 1
    fi
    printf 'Edit pass: %d/%d hits (%.2f%%), %d misses\n' "$edit_hits" "$edit_tasks" \
        "$(awk -v h="$edit_hits" -v t="$edit_tasks" 'BEGIN { print 100 * h / t }')" "$edit_misses"
    awk -v hits="$edit_hits" -v tasks="$edit_tasks" -v threshold="$edit_hit_minimum" -v limit="$edit_miss_maximum" 'BEGIN {
        if (100 * hits / tasks < threshold) {
            printf "A single source edit invalidated too much: %.2f%% hits, minimum %s%%\n", 100 * hits / tasks, threshold
            exit 1
        }
        if (100 * (tasks - hits) / tasks > limit) {
            printf "A single source edit left too few cache hits: %.2f%% misses, maximum %s%%\n", 100 * (tasks - hits) / tasks, limit
            exit 1
        }
    }'

    found=0
    for binary in "${binaries[@]}"; do
        if [[ -f "$tree/.build/xcode/$binary" ]] && LC_ALL=C grep -a -q -F -- "$marker" "$tree/.build/xcode/$binary"; then
            found=1
            break
        fi
    done
    if [[ "$found" -ne 1 ]]; then
        echo "The edited literal is absent from the built Mach-O product: ${binaries[*]}" >&2
        exit 1
    fi
    printf 'Edited literal verified in the compiled product.\n'
fi
