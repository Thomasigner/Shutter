#!/bin/bash
# Builds a Release copy of Shutter, signs Shutter.zip for the updater and publishes it on GitHub.
#
#   scripts/release.sh 1.1.0 --notes-file notes.md
#   scripts/release.sh 1.1.0 notes.md
#
# Without notes, GitHub generates them from the commits since the last release.

set -euo pipefail

repo=Thomasigner/Shutter

usage() {
    echo "usage: scripts/release.sh <version> [--notes-file <file> | <file>]" >&2
    exit 64
}

[[ $# -ge 1 ]] || usage
version=${1#v}
shift
notes=
while [[ $# -gt 0 ]]; do
    case $1 in
        --notes-file) [[ $# -ge 2 ]] || usage; notes=$2; shift 2 ;;
        -*) usage ;;
        *) notes=$1; shift ;;
    esac
done

[[ $version =~ ^[0-9]+(\.[0-9]+){1,3}$ ]] || { echo "Version should look like 1.2.0, got '$version'" >&2; exit 64; }
[[ -z $notes || -f $notes ]] || { echo "No notes file at $notes" >&2; exit 66; }

root=$(cd "$(dirname "$0")/.." && pwd)
tag=v$version

if [[ -n $(git -C "$root" status --porcelain) ]]; then
    echo "The working tree has uncommitted changes. Commit or stash them first." >&2
    exit 1
fi
if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
    echo "$tag is already released." >&2
    exit 1
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

echo "Building Shutter $version…"
xcodebuild -project "$root/Shutter.xcodeproj" -scheme Shutter -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/dd" -quiet build

app=$work/dd/Build/Products/Release/Shutter.app
built=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
if [[ $built != "$version" ]]; then
    echo "The build is version $built, not $version. Update MARKETING_VERSION in the project first." >&2
    exit 1
fi

zip=$work/Shutter.zip
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
swift "$root/scripts/sign-update.swift" "$zip" > "$zip.sig"

args=(--repo "$repo" --title "Shutter $version" --target "$(git -C "$root" rev-parse HEAD)")
if [[ -n $notes ]]; then
    args+=(--notes-file "$notes")
else
    args+=(--generate-notes)
fi

gh release create "$tag" "$zip" "$zip.sig" "${args[@]}"
