#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

ARCHITECTURES=()
ARCHIVE_NAME=Wink-macos.zip
if [[ "${1:-}" == "--universal" && $# -eq 1 ]]; then
    ARCHITECTURES=(arm64 x86_64)
    ARCHIVE_NAME=Wink-macos-universal.zip
elif [[ $# -ne 0 ]]; then
    echo "Usage: $0 [--universal]" >&2
    exit 1
fi

# Keep compiler and package caches within the checkout, including in restricted CI.
export CLANG_MODULE_CACHE_PATH="$PROJECT_ROOT/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PROJECT_ROOT/.build/ModuleCache"
DEPLOYMENT_TARGET="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$PROJECT_ROOT/Resources/Info.plist")"
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
EXPECTED_SDK="$SDK_VERSION"
[[ "$EXPECTED_SDK" == *.* ]] || EXPECTED_SDK="$EXPECTED_SDK.0"
# Pass -platform_version explicitly so SwiftPM/SwiftBuild stamps the active macOS SDK
# version into LC_BUILD_VERSION (required for macOS 26+ Liquid Glass adoption) instead
# of falling back to the deployment target.
SWIFT_BUILD_OPTIONS=(
    --disable-sandbox
    --cache-path "$PROJECT_ROOT/.build/cache"
    --config-path "$PROJECT_ROOT/.build/config"
    --security-path "$PROJECT_ROOT/.build/security"
    -Xlinker -platform_version -Xlinker macos -Xlinker "$DEPLOYMENT_TARGET" -Xlinker "$SDK_VERSION"
)
# Assemble and sign outside synced folders, where Finder metadata can invalidate signing.
APP_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wink-build.XXXXXX")"
trap 'rm -rf "$APP_WORK_DIR"' EXIT
APP_DIR="$APP_WORK_DIR/Wink.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
HOST_ARCH="$(uname -m)"
INTENTS_BUILD_DIR=""
if [[ ${#ARCHITECTURES[@]} -gt 0 ]]; then
    BINARIES=()
    for ARCHITECTURE in "${ARCHITECTURES[@]}"; do
        ARCH_OPTIONS=(--arch "$ARCHITECTURE" --scratch-path "$PROJECT_ROOT/.build/universal/$ARCHITECTURE")
        swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release "${ARCH_OPTIONS[@]}"
        ARCH_BUILD_DIR="$(swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release "${ARCH_OPTIONS[@]}" --show-bin-path)"
        BINARIES+=("$ARCH_BUILD_DIR/Wink")
        if [[ "$ARCHITECTURE" == "$HOST_ARCH" || -z "$INTENTS_BUILD_DIR" ]]; then
            INTENTS_BUILD_DIR="$ARCH_BUILD_DIR"
        fi
    done
    lipo -create "${BINARIES[@]}" -output "$APP_DIR/Contents/MacOS/Wink"
    lipo "$APP_DIR/Contents/MacOS/Wink" -verify_arch arm64
    lipo "$APP_DIR/Contents/MacOS/Wink" -verify_arch x86_64
else
    swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release
    INTENTS_BUILD_DIR="$(swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release --show-bin-path)"
    cp -X "$INTENTS_BUILD_DIR/Wink" "$APP_DIR/Contents/MacOS/Wink"
fi
cp -X "$PROJECT_ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp -X "$PROJECT_ROOT/Resources/Wink.sdef" "$APP_DIR/Contents/Resources/Wink.sdef"
mkdir -p "$APP_DIR/Contents/Resources/BrowserExtension"
for EXTENSION_FILE in manifest.json background.js bridge.mjs; do
    cp -X "$PROJECT_ROOT/BrowserExtension/$EXTENSION_FILE" "$APP_DIR/Contents/Resources/BrowserExtension/"
done
cp -X "$PROJECT_ROOT/LICENSE" "$APP_DIR/Contents/Resources/LICENSE.txt"
# SwiftPM does not emit the metadata macOS uses to discover Focus and Shortcuts.
INTENTS_GATHER_FLAGS=()
if [[ "$(xcrun swiftc -help-hidden 2>&1 || true)" == *"-const-gather-protocols-list"* ]]; then
    INTENTS_GATHER_FLAGS=(-const-gather-protocols-list "$APP_WORK_DIR/intents-protocols.json")
elif [[ "$(xcrun swiftc -frontend -help-hidden 2>&1 || true)" == *"-const-gather-protocols-file"* ]]; then
    INTENTS_GATHER_FLAGS=(-Xfrontend -const-gather-protocols-file -Xfrontend "$APP_WORK_DIR/intents-protocols.json")
fi
if INTENTS_PROCESSOR="$(xcrun --find appintentsmetadataprocessor 2>/dev/null)" &&
    xcrun --find xcodebuild >/dev/null 2>&1 &&
    INTENTS_VERSION="$(xcodebuild -version 2>/dev/null | awk '/^Build version/ { print $3 }')" &&
    [[ -n "$INTENTS_VERSION" ]] &&
    [[ "$("$INTENTS_PROCESSOR" --help 2>&1 || true)" == *"--swift-const-vals-list"* ]] &&
    [[ ${#INTENTS_GATHER_FLAGS[@]} -gt 0 ]]; then
    INTENTS_TOOLCHAIN="$(cd "$(dirname "$INTENTS_PROCESSOR")/../.." && pwd)"
    if [[ -d "$INTENTS_TOOLCHAIN/Toolchains/XcodeDefault.xctoolchain" ]]; then
        INTENTS_TOOLCHAIN="$INTENTS_TOOLCHAIN/Toolchains/XcodeDefault.xctoolchain"
    fi
    INTENTS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
    INTENTS_ARCH="$(lipo -archs "$INTENTS_BUILD_DIR/Wink")"
    INTENTS_TRIPLE="$INTENTS_ARCH-apple-macos$DEPLOYMENT_TARGET"
    INTENTS_SOURCES=()
    while IFS= read -r -d '' SOURCE_FILE; do
        INTENTS_SOURCES+=("$SOURCE_FILE")
    done < <(find "$PROJECT_ROOT/Sources/Wink" -type f -name '*.swift' -print0 | LC_ALL=C sort -z)
    INTENTS_CONSTANTS="$APP_WORK_DIR/Wink.swiftconstvalues"
    if [[ -f "$INTENTS_TOOLCHAIN/usr/share/swift/SwiftConstantValues/AppIntents.json" ]]; then
        plutil -extract constValueProtocols json -o "$APP_WORK_DIR/intents-protocols.json" \
            "$INTENTS_TOOLCHAIN/usr/share/swift/SwiftConstantValues/AppIntents.json"
    else
        printf '%s\n' '["AppIntent","AppShortcutsProvider","AppEnum","AppEntity","EntityQuery"]' \
            > "$APP_WORK_DIR/intents-protocols.json"
    fi
    printf '%s\n' "${INTENTS_SOURCES[@]}" > "$APP_WORK_DIR/intents-sources"
    printf '%s\n' "$INTENTS_CONSTANTS" > "$APP_WORK_DIR/intents-constants"
    xcrun swiftc -c -whole-module-optimization -parse-as-library -module-name Wink \
        -D SWIFT_PACKAGE -sdk "$INTENTS_SDK" -target "$INTENTS_TRIPLE" \
        -I "$INTENTS_BUILD_DIR" -I "$INTENTS_BUILD_DIR/Modules" \
        -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
        "${INTENTS_GATHER_FLAGS[@]}" \
        -emit-const-values-path "$INTENTS_CONSTANTS" -o "$APP_WORK_DIR/intents.o" "${INTENTS_SOURCES[@]}"
    "$INTENTS_PROCESSOR" --output "$APP_DIR/Contents/Resources" --toolchain-dir "$INTENTS_TOOLCHAIN" \
        --module-name Wink --sdk-root "$INTENTS_SDK" --xcode-version "$INTENTS_VERSION" \
        --platform-family macOS --deployment-target "$DEPLOYMENT_TARGET" --target-triple "$INTENTS_TRIPLE" \
        --source-file-list "$APP_WORK_DIR/intents-sources" --swift-const-vals-list "$APP_WORK_DIR/intents-constants" \
        --no-app-shortcuts-localization
    test -s "$APP_DIR/Contents/Resources/Metadata.appintents/extract.actionsdata"
fi
swift "$PROJECT_ROOT/scripts/make-icon.swift" "$APP_WORK_DIR/AppIcon.iconset"
cp -X "$APP_WORK_DIR/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
chmod +x "$APP_DIR/Contents/MacOS/Wink"
bash "$PROJECT_ROOT/scripts/build-widget.sh" "$APP_DIR"
codesign --force --sign - "$APP_DIR"
WIDGET_BUNDLE="$APP_DIR/Contents/PlugIns/WinkWidget.appex"
test -d "$WIDGET_BUNDLE"
test -s "$APP_DIR/Contents/Resources/AppIcon.icns"
test -f "$APP_DIR/Contents/Resources/Wink.sdef"
APP_SHORT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")"
APP_BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_DIR/Contents/Info.plist")"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$WIDGET_BUNDLE/Contents/Info.plist")" == "$APP_SHORT_VERSION" ]]
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$WIDGET_BUNDLE/Contents/Info.plist")" == "$APP_BUNDLE_VERSION" ]]
read -r -a APP_ARCHS <<< "$(lipo -archs "$APP_DIR/Contents/MacOS/Wink")"
for ARCH in "${APP_ARCHS[@]}"; do
    lipo "$WIDGET_BUNDLE/Contents/MacOS/WinkWidget" -verify_arch "$ARCH"
    APP_LINKED_SDK="$(otool -arch "$ARCH" -l "$APP_DIR/Contents/MacOS/Wink" | awk '/cmd LC_BUILD_VERSION/{f=1} f && $1=="sdk"{print $2; exit}')"
    WIDGET_LINKED_SDK="$(otool -arch "$ARCH" -l "$WIDGET_BUNDLE/Contents/MacOS/WinkWidget" | awk '/cmd LC_BUILD_VERSION/{f=1} f && $1=="sdk"{print $2; exit}')"
    [[ "$APP_LINKED_SDK" == "$EXPECTED_SDK" ]]
    [[ "$WIDGET_LINKED_SDK" == "$EXPECTED_SDK" ]]
done
codesign --verify --strict "$WIDGET_BUNDLE"
codesign --verify --deep --strict "$APP_DIR"
# Avoid carrying Finder or cloud-provider metadata into the downloadable bundle.
mkdir -p "$PROJECT_ROOT/dist"
ditto --norsrc --noextattr --noqtn -c -k --keepParent "$APP_DIR" "$PROJECT_ROOT/dist/$ARCHIVE_NAME"
rm -rf "$PROJECT_ROOT/dist/Wink.app"
ditto --norsrc --noextattr --noqtn "$APP_DIR" "$PROJECT_ROOT/dist/Wink.app"
echo "Built $PROJECT_ROOT/dist/Wink.app"
echo "Packaged $PROJECT_ROOT/dist/$ARCHIVE_NAME"
echo "Open it with: open \"$PROJECT_ROOT/dist/Wink.app\""
