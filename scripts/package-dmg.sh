#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
skip_build=false
make_zip=false
version=""
build_number=""
build_args=(--release)
while (( $# )); do
    case "$1" in
        --skip-build) skip_build=true ;;
        --zip) make_zip=true ;;
        --version|--build-number)
            if (( $# < 2 )) || [[ -z "$2" || "$2" == --* ]]; then
                echo "Missing value after $1" >&2
                exit 2
            fi
            if [[ "$1" == --version ]]; then version="$2"; else build_number="$2"; fi
            build_args+=("$1" "$2")
            shift ;;
        *) echo "Usage: $0 [--skip-build] [--version VERSION] [--build-number N] [--zip]" >&2; exit 2 ;;
    esac
    shift
done

bundle=build/StageInsert.app
if [[ "$skip_build" == false ]]; then
    ./scripts/build.sh "${build_args[@]}"
fi
executable="$bundle/Contents/MacOS/StageInsert"
if [[ ! -x "$executable" ]]; then
    echo "$bundle is missing. Run ./scripts/build.sh --release first." >&2
    exit 1
fi

plist="$bundle/Contents/Info.plist"
bundle_version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
bundle_build="$(plutil -extract CFBundleVersion raw "$plist")"
if [[ -n "$version" && "$version" != "$bundle_version" ||
      -n "$build_number" && "$build_number" != "$bundle_build" ]]; then
    echo "Bundle is version $bundle_version (build $bundle_build), which differs from the requested metadata." >&2
    exit 2
fi
version="$bundle_version"
if [[ ! "$version" =~ ^[0-9][A-Za-z0-9.+-]*$ ]]; then
    echo "Invalid bundle version: $version" >&2
    exit 2
fi

lipo -verify_arch arm64 "$executable"
lipo -verify_arch arm64 "$bundle/Contents/Frameworks/libStageInsertEngine.dylib"
lipo -verify_arch arm64 "$bundle/Contents/Helpers/StageInsertScanner"
codesign --verify --deep --strict "$bundle"
rpaths="$(otool -l "$executable" | awk '/cmd LC_RPATH/ { getline; getline; sub(/^[[:space:]]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print }')"
if [[ "$rpaths" != '@executable_path/../Frameworks' ]]; then
    echo "Unexpected release runpaths: $rpaths" >&2
    exit 1
fi

staging="$(mktemp -d "${TMPDIR:-/tmp}/stageinsert-dmg.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT

bg_args=("$staging")
if [[ -n "${STAGEINSERT_CODESIGN_IDENTITY:-}" ]]; then
    bg_args+=(--signed)
fi
swift scripts/generate-dmg-background.swift "${bg_args[@]}"

if command -v dmgbuild >/dev/null 2>&1; then
    dmgbuild_cmd=(dmgbuild)
elif python3 -c 'import dmgbuild' >/dev/null 2>&1; then
    dmgbuild_cmd=(python3 -m dmgbuild)
elif command -v uvx >/dev/null 2>&1; then
    dmgbuild_cmd=(uvx --from dmgbuild dmgbuild)
else
    echo "dmgbuild is required to package StageInsert.dmg. Install it with 'pip install dmgbuild' or 'brew install uv'." >&2
    exit 1
fi

artifact="build/StageInsert-${version}-arm64"
rm -f -- "$artifact.dmg"
"${dmgbuild_cmd[@]}" \
    -s scripts/dmgbuild-settings.py \
    -D "app=$PWD/$bundle" \
    -D "background=$staging/dmg-background.png" \
    -D "volume_icon=$PWD/App/Resources/StageInsert.icns" \
    "StageInsert" \
    "$artifact.dmg"
hdiutil verify "$artifact.dmg" >/dev/null

if [[ "$make_zip" == true ]]; then
    archive_dir="$(mktemp -d "$PWD/build/stageinsert-zip.XXXXXX")"
    trap 'rm -rf -- "$staging" "$archive_dir"' EXIT
    ditto -c -k --sequesterRsrc --keepParent "$bundle" "$archive_dir/StageInsert.zip"
    mv -f "$archive_dir/StageInsert.zip" "$artifact.zip"
fi
