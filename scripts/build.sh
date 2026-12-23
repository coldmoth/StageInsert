#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
case "${1:-}" in
    "") configuration=debug ;;
    --release) configuration=release ;;
    *) echo "Usage: $0 [--release]" >&2; exit 2 ;;
esac
if (( $# > 1 )); then
    echo "Usage: $0 [--release]" >&2
    exit 2
fi

if [[ ! -f build/engine/build.ninja ]] ||
   ! grep -Eq '^CMAKE_OSX_DEPLOYMENT_TARGET:[^=]+=14\.0$' build/engine/CMakeCache.txt; then
    cmake -S Engine -B build/engine -G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
fi
# Let Ninja check source, header and CMake dependencies before reusing the dylib.
cmake --build build/engine --target StageInsertEngine StageInsertScanner
swift build --package-path App -c "$configuration"
binary_dir="$(swift build --package-path App -c "$configuration" --show-bin-path)"

bundle=build/StageInsert.app
mkdir -p "$bundle/Contents/"{MacOS,Frameworks,Helpers}
install -m 755 "$binary_dir/StageInsert" "$bundle/Contents/MacOS/StageInsert"
install -m 755 build/engine/libStageInsertEngine.dylib "$bundle/Contents/Frameworks/libStageInsertEngine.dylib"
install -m 755 build/engine/StageInsertScanner "$bundle/Contents/Helpers/StageInsertScanner"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>StageInsert</string>
    <key>CFBundleIdentifier</key><string>org.stageinsert.StageInsert</string>
    <key>CFBundleExecutable</key><string>StageInsert</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>StageInsert uses audio input to process live inserts.</string>
</dict>
</plist>
PLIST
identity="${STAGEINSERT_CODESIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null |
        awk '/"StageInsert Local Dev"[[:space:]]*$/ && !found { print $2; found = 1 }')" || identity=""
fi
codesign --force --deep --sign "${identity:--}" "$bundle"
