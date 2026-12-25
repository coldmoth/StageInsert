#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
configuration=debug
version=""
build_number=""
while (( $# )); do
    case "$1" in
        --release) configuration=release ;;
        --version|--build-number)
            if (( $# < 2 )) || [[ -z "$2" || "$2" == --* ]]; then
                echo "Missing value after $1" >&2
                exit 2
            fi
            if [[ "$1" == --version ]]; then version="$2"; else build_number="$2"; fi
            shift ;;
        *) echo "Usage: $0 [--release] [--version VERSION] [--build-number N]" >&2; exit 2 ;;
    esac
    shift
done
if [[ -z "$version" ]]; then
    version="$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)"
fi
if [[ -z "$build_number" ]]; then
    build_number="$(git rev-list --count HEAD 2>/dev/null || true)"
fi
version="${version:-0.1.0}"
build_number="${build_number:-1}"
if [[ ! "$version" =~ ^[0-9][A-Za-z0-9.+-]*$ || ! "$build_number" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid version or build number: $version ($build_number)" >&2
    exit 2
fi

engine_dir="$PWD/build/engine"
engine_configuration=RelWithDebInfo
if [[ "$configuration" == release ]]; then
    engine_dir="$PWD/build/engine-release"
    engine_configuration=Release
fi
if [[ ! -f "$engine_dir/build.ninja" ]] ||
   ! grep -Eq '^CMAKE_OSX_DEPLOYMENT_TARGET:[^=]+=14\.0$' "$engine_dir/CMakeCache.txt" ||
   ! grep -Eq "^CMAKE_BUILD_TYPE:[^=]+=$engine_configuration$" "$engine_dir/CMakeCache.txt"; then
    cmake -S Engine -B "$engine_dir" -G Ninja -DCMAKE_BUILD_TYPE="$engine_configuration" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
fi
cmake --build "$engine_dir" --target StageInsertEngine StageInsertScanner
export STAGEINSERT_ENGINE_DIR="$engine_dir"
swift build --package-path App -c "$configuration"
binary_dir="$(swift build --package-path App -c "$configuration" --show-bin-path)"
sparkle="$binary_dir/Sparkle.framework"
if [[ ! -d "$sparkle" ]]; then
    sparkle="$(find App/.build/artifacts -type d -name Sparkle.framework -print -quit)"
fi
if [[ ! -d "$sparkle" ]]; then
    echo "Sparkle.framework was not found in the SwiftPM build or artifacts." >&2
    exit 1
fi

staging="$(mktemp -d "$PWD/build/stageinsert-app.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
bundle="$staging/StageInsert.app"
mkdir -p "$bundle/Contents/"{MacOS,Frameworks,Helpers,Resources}
executable="$bundle/Contents/MacOS/StageInsert"
install -m 755 "$binary_dir/StageInsert" "$executable"
install -m 755 "$engine_dir/libStageInsertEngine.dylib" "$bundle/Contents/Frameworks/libStageInsertEngine.dylib"
install -m 755 "$engine_dir/StageInsertScanner" "$bundle/Contents/Helpers/StageInsertScanner"
install -m 644 App/Resources/StageInsert.icns "$bundle/Contents/Resources/StageInsert.icns"
framework="$bundle/Contents/Frameworks/Sparkle.framework"
ditto "$sparkle" "$framework"

if [[ "$configuration" == release ]]; then
    read_rpaths() {
        otool -l "$executable" | awk '/cmd LC_RPATH/ { getline; getline; sub(/^[[:space:]]*path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print }'
    }
    install_name_tool -delete_rpath "$engine_dir" "$executable"
    swift_toolchain_usr="$(dirname "$(dirname "$(xcrun --find swift)")")"
    rpaths="$(read_rpaths)"
    while IFS= read -r rpath; do
        case "$rpath" in
            @loader_path|/usr/lib/swift|"$swift_toolchain_usr"/lib/swift*)
                install_name_tool -delete_rpath "$rpath" "$executable" ;;
        esac
    done <<< "$rpaths"
    rpaths="$(read_rpaths)"
    if [[ "$rpaths" != '@executable_path/../Frameworks' ]]; then
        echo "Unexpected release runpaths: $rpaths" >&2
        exit 1
    fi
fi

plist="$bundle/Contents/Info.plist"
cat > "$plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>StageInsert</string>
    <key>CFBundleDisplayName</key><string>StageInsert</string>
    <key>CFBundleIdentifier</key><string>org.stageinsert.StageInsert</string>
    <key>CFBundleExecutable</key><string>StageInsert</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>StageInsert</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>StageInsert uses audio input to process live inserts.</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>StageInsert Session</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSItemContentTypes</key><array><string>org.stageinsert.session</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>org.stageinsert.session</string>
            <key>UTTypeDescription</key><string>StageInsert Session</string>
            <key>UTTypeConformsTo</key><array><string>public.json</string><string>public.data</string></array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key><array><string>stageinsert</string></array>
            </dict>
        </dict>
    </array>
    <key>SUEnableAutomaticChecks</key><true/>
    <key>SUAllowsAutomaticUpdates</key><false/>
</dict>
</plist>
PLIST
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert CFBundleVersion -string "$build_number" "$plist"
plutil -insert SUFeedURL -string "${STAGEINSERT_FEED_URL:-https://github.com/coldmoth/StageInsert/releases/latest/download/appcast.xml}" "$plist"
public_key="${STAGEINSERT_SPARKLE_PUBLIC_KEY:-}"
if [[ -z "$public_key" && -f App/Resources/sparkle_eddsa_pub.txt ]]; then
    public_key="$(< App/Resources/sparkle_eddsa_pub.txt)"
fi
public_key="$(printf '%s' "$public_key" | tr -d '[:space:]')"
if [[ -n "$public_key" ]]; then
    plutil -insert SUPublicEDKey -string "$public_key" "$plist"
fi

identity="${STAGEINSERT_CODESIGN_IDENTITY:-}"
if [[ -z "$identity" && "$configuration" == debug ]]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null |
        awk '/"StageInsert Local Dev"[[:space:]]*$/ && !found { print $2; found = 1 }')" || identity=""
fi
sparkle_version="$framework/Versions/B"
for component in XPCServices/Downloader.xpc XPCServices/Installer.xpc Updater.app Autoupdate; do
    if [[ -e "$sparkle_version/$component" ]]; then
        codesign --force --sign "${identity:--}" "$sparkle_version/$component"
    fi
done
codesign --force --sign "${identity:--}" "$framework/Versions/B"
codesign --force --sign "${identity:--}" "$bundle/Contents/Frameworks/libStageInsertEngine.dylib"
codesign --force --sign "${identity:--}" "$bundle/Contents/Helpers/StageInsertScanner"
codesign --force --sign "${identity:--}" "$bundle"
codesign --verify --deep --strict "$bundle"

rm -rf -- build/StageInsert.app
mv "$bundle" build/StageInsert.app
