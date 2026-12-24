#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
skip_build=false
version=""
while (( $# )); do
    case "$1" in
        --skip-build) skip_build=true ;;
        --version)
            if (( $# < 2 )); then
                echo "Missing version after --version" >&2
                exit 2
            fi
            version="$2"
            shift ;;
        *) echo "Usage: $0 [--skip-build] [--version VERSION]" >&2; exit 2 ;;
    esac
    shift
done

bundle=build/StageInsert.app
if [[ "$skip_build" == false && ! -x "$bundle/Contents/MacOS/StageInsert" ]]; then
    ./scripts/build.sh --release
fi
if [[ ! -x "$bundle/Contents/MacOS/StageInsert" ]]; then
    echo "$bundle is missing. Run ./scripts/build.sh first." >&2
    exit 1
fi

if [[ -z "$version" ]]; then
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$bundle/Contents/Info.plist" 2>/dev/null || true)"
fi
version="${version:-0.1.0}"
if [[ ! "$version" =~ ^[0-9][A-Za-z0-9.+-]*$ ]]; then
    echo "Invalid version: $version" >&2
    exit 2
fi
lipo -verify_arch arm64 "$bundle/Contents/MacOS/StageInsert"

staging="$(mktemp -d "${TMPDIR:-/tmp}/stageinsert-dmg.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
ditto "$bundle" "$staging/StageInsert.app"
ln -s /Applications "$staging/Applications"

image="build/StageInsert-${version}-arm64.dmg"
hdiutil create -volname "StageInsert" -srcfolder "$staging" -ov -format UDZO "$image"
