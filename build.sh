#!/bin/bash
set -euo pipefail
shopt -s nullglob

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
output_dir="${1:-$project_dir/build}"
mkdir -p -- "$output_dir"
output_dir="$(cd -- "$output_dir" && pwd)"
app_path="$output_dir/Margin Study.app"
sources=("$project_dir"/Sources/*.swift)

if (( ${#sources[@]} == 0 )); then
    printf '%s\n' 'No Swift files found in Sources.' >&2
    exit 1
fi

if [[ -e "$app_path" || -L "$app_path" ]]; then
    if [[ -L "$app_path" ]] || [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_path/Contents/Info.plist" 2>/dev/null || true)" != 'com.local.marginstudy' ]]; then
        printf 'Output path is already in use: %s\n' "$app_path" >&2
        exit 1
    fi
fi

scratch_root="${TMPDIR:-/private/tmp}"
staging="$(mktemp -d "${scratch_root%/}/margin-study.XXXXXXXX")"
publication=""
cleanup() {
    rm -rf -- "$staging"
    if [[ -z "$publication" ]]; then
        return
    fi
    if [[ -d "$publication/previous.app" && ! -e "$app_path" ]]; then
        if ! mv -- "$publication/previous.app" "$app_path"; then
            printf 'Previous build remains at %s\n' "$publication/previous.app" >&2
            return
        fi
    fi
    rm -rf -- "$publication"
}
trap cleanup EXIT

staged_app="$staging/Margin Study.app"
mkdir -p -- "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources"
cp -X -- "$project_dir/Resources/Info.plist" "$staged_app/Contents/Info.plist"

xcrun --sdk macosx swiftc \
    -swift-version 5 -target arm64-apple-macos14.0 -parse-as-library -O \
    -module-cache-path "$staging/module-cache" \
    "${sources[@]}" -o "$staged_app/Contents/MacOS/MarginStudy"

xcrun --sdk macosx swift -module-cache-path "$staging/module-cache" \
    "$project_dir/Resources/MakeIcon.swift" "$staged_app/Contents/Resources/AppIcon.icns"

# Finder metadata and resource forks invalidate app signatures.
xattr -dr com.apple.FinderInfo "$staged_app"
xattr -dr com.apple.ResourceFork "$staged_app"
codesign --force --sign - "$staged_app"
codesign --verify --strict "$staged_app"

publication="$(mktemp -d "$output_dir/.margin-study.XXXXXXXX")"
ready_app="$publication/ready"
ditto --noextattr --norsrc "$staged_app" "$ready_app"
codesign --verify --strict "$ready_app"

if [[ -d "$app_path" ]]; then
    mv -- "$app_path" "$publication/previous.app"
fi
mv -- "$ready_app" "$app_path"

# Finder metadata can be attached when the signed bundle gets its final .app name.
if ! {
    xattr -dr com.apple.FinderInfo "$app_path" &&
        xattr -dr com.apple.ResourceFork "$app_path" &&
        codesign --verify --strict "$app_path"
}; then
    if ! mv -- "$app_path" "$publication/rejected.app"; then
        printf 'Could not remove the unverified build at %s. Staged files remain at %s\n' "$app_path" "$publication" >&2
        publication=""
    fi
    exit 1
fi

printf '%s\n' "$app_path"
