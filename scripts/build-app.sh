#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"

ARCHITECTURES=()
ARCHIVE_NAME=OpenAway-macos.zip
if [[ "${1:-}" == "--universal" && $# -eq 1 ]]; then
    ARCHITECTURES=(arm64 x86_64)
    ARCHIVE_NAME=OpenAway-macos-universal.zip
elif [[ $# -ne 0 ]]; then
    echo "Usage: $0 [--universal]" >&2
    exit 1
fi

# Keep compiler and package caches within the checkout, including in restricted CI.
export CLANG_MODULE_CACHE_PATH="$PROJECT_ROOT/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PROJECT_ROOT/.build/ModuleCache"
SWIFT_BUILD_OPTIONS=(--build-system native --disable-sandbox --cache-path "$PROJECT_ROOT/.build/cache" --config-path "$PROJECT_ROOT/.build/config" --security-path "$PROJECT_ROOT/.build/security")
# Assemble and sign outside synced folders, where Finder metadata can invalidate signing.
APP_WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/openaway-build.XXXXXX")"
trap 'rm -rf "$APP_WORK_DIR"' EXIT
APP_DIR="$APP_WORK_DIR/OpenAway.app"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
if [[ ${#ARCHITECTURES[@]} -gt 0 ]]; then
    BINARIES=()
    for ARCHITECTURE in "${ARCHITECTURES[@]}"; do
        ARCH_OPTIONS=(--arch "$ARCHITECTURE" --scratch-path "$PROJECT_ROOT/.build/universal/$ARCHITECTURE")
        swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release "${ARCH_OPTIONS[@]}"
        BUILD_DIR="$(swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release "${ARCH_OPTIONS[@]}" --show-bin-path)"
        BINARIES+=("$BUILD_DIR/OpenAway")
    done
    lipo -create "${BINARIES[@]}" -output "$APP_DIR/Contents/MacOS/OpenAway"
    lipo "$APP_DIR/Contents/MacOS/OpenAway" -verify_arch arm64
    lipo "$APP_DIR/Contents/MacOS/OpenAway" -verify_arch x86_64
else
    swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release
    BUILD_DIR="$(swift build "${SWIFT_BUILD_OPTIONS[@]}" -c release --show-bin-path)"
    cp -X "$BUILD_DIR/OpenAway" "$APP_DIR/Contents/MacOS/OpenAway"
fi
cp -X "$PROJECT_ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp -X "$PROJECT_ROOT/Resources/OpenAway.sdef" "$APP_DIR/Contents/Resources/OpenAway.sdef"
mkdir -p "$APP_DIR/Contents/Resources/BrowserExtension"
for EXTENSION_FILE in manifest.json background.js bridge.mjs; do
    cp -X "$PROJECT_ROOT/BrowserExtension/$EXTENSION_FILE" "$APP_DIR/Contents/Resources/BrowserExtension/"
done
cp -X "$PROJECT_ROOT/LICENSE" "$APP_DIR/Contents/Resources/LICENSE.txt"
# SwiftPM does not emit the metadata macOS uses to discover Focus and Shortcuts.
if INTENTS_PROCESSOR="$(xcrun --find appintentsmetadataprocessor 2>/dev/null)" &&
    [[ "$("$INTENTS_PROCESSOR" --help 2>&1 || true)" == *"--swift-const-vals-list"* ]] &&
    [[ "$(xcrun swiftc -help-hidden 2>&1 || true)" == *"-const-gather-protocols-list"* ]]; then
    INTENTS_TOOLCHAIN="$(cd "$(dirname "$INTENTS_PROCESSOR")/../.." && pwd)"
    INTENTS_SDK="$(xcrun --sdk macosx --show-sdk-path)"
    INTENTS_VERSION="$(xcodebuild -version | awk '/^Build version/ { print $3 }')"
    INTENTS_ARCH="$(lipo -archs "$BUILD_DIR/OpenAway")"
    INTENTS_DEPLOYMENT_TARGET="$(/usr/libexec/PlistBuddy -c 'Print LSMinimumSystemVersion' "$APP_DIR/Contents/Info.plist")"
    INTENTS_TRIPLE="$INTENTS_ARCH-apple-macos$INTENTS_DEPLOYMENT_TARGET"
    INTENTS_SOURCES=("$PROJECT_ROOT"/Sources/OpenAway/*.swift)
    INTENTS_CONSTANTS="$APP_WORK_DIR/OpenAway.swiftconstvalues"
    if [[ -f "$INTENTS_TOOLCHAIN/usr/share/swift/SwiftConstantValues/AppIntents.json" ]]; then
        plutil -extract constValueProtocols json -o "$APP_WORK_DIR/intents-protocols.json" \
            "$INTENTS_TOOLCHAIN/usr/share/swift/SwiftConstantValues/AppIntents.json"
    else
        printf '%s\n' '["AppIntent","AppShortcutsProvider","AppEnum","AppEntity","EntityQuery"]' \
            > "$APP_WORK_DIR/intents-protocols.json"
    fi
    printf '%s\n' "${INTENTS_SOURCES[@]}" > "$APP_WORK_DIR/intents-sources"
    printf '%s\n' "$INTENTS_CONSTANTS" > "$APP_WORK_DIR/intents-constants"
    xcrun swiftc -c -whole-module-optimization -parse-as-library -module-name OpenAway \
        -sdk "$INTENTS_SDK" -target "$INTENTS_TRIPLE" -I "$BUILD_DIR/Modules" \
        -module-cache-path "$CLANG_MODULE_CACHE_PATH" \
        -const-gather-protocols-list "$APP_WORK_DIR/intents-protocols.json" \
        -emit-const-values-path "$INTENTS_CONSTANTS" -o "$APP_WORK_DIR/intents.o" "${INTENTS_SOURCES[@]}"
    "$INTENTS_PROCESSOR" --output "$APP_DIR/Contents/Resources" --toolchain-dir "$INTENTS_TOOLCHAIN" \
        --module-name OpenAway --sdk-root "$INTENTS_SDK" --xcode-version "$INTENTS_VERSION" \
        --platform-family macOS --deployment-target "$INTENTS_DEPLOYMENT_TARGET" --target-triple "$INTENTS_TRIPLE" \
        --source-file-list "$APP_WORK_DIR/intents-sources" --swift-const-vals-list "$APP_WORK_DIR/intents-constants" \
        --no-app-shortcuts-localization
    test -s "$APP_DIR/Contents/Resources/Metadata.appintents/extract.actionsdata"
fi
swift "$PROJECT_ROOT/scripts/make-icon.swift" "$APP_WORK_DIR/AppIcon.iconset"
cp -X "$APP_WORK_DIR/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
chmod +x "$APP_DIR/Contents/MacOS/OpenAway"
bash "$PROJECT_ROOT/scripts/build-widget.sh" "$APP_DIR"
codesign --force --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
# Avoid carrying Finder or cloud-provider metadata into the downloadable bundle.
mkdir -p "$PROJECT_ROOT/dist"
ditto --norsrc --noextattr --noqtn -c -k --keepParent "$APP_DIR" "$PROJECT_ROOT/dist/$ARCHIVE_NAME"
rm -rf "$PROJECT_ROOT/dist/OpenAway.app"
ditto --norsrc --noextattr --noqtn "$APP_DIR" "$PROJECT_ROOT/dist/OpenAway.app"
echo "Built $PROJECT_ROOT/dist/OpenAway.app"
echo "Packaged $PROJECT_ROOT/dist/$ARCHIVE_NAME"
echo "Open it with: open \"$PROJECT_ROOT/dist/OpenAway.app\""
