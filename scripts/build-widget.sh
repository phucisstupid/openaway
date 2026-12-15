#!/bin/bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="${1:?App bundle path required}"
WIDGET_BUNDLE="$APP_DIR/Contents/PlugIns/OpenAwayWidget.appex"
WIDGET_DIR="$WIDGET_BUNDLE/Contents"
WIDGET_BINARY="$WIDGET_DIR/MacOS/OpenAwayWidget"
WIDGET_DEPLOYMENT_TARGET="$(plutil -extract LSMinimumSystemVersion raw "$APP_DIR/Contents/Info.plist")"
WIDGET_SDK="$(xcrun --sdk macosx --show-sdk-path)"
read -r -a WIDGET_ARCHITECTURES <<< "$(lipo -archs "$APP_DIR/Contents/MacOS/OpenAway")"

WIDGET_WORK="$(mktemp -d "${TMPDIR:-/tmp}/openaway-widget.XXXXXX")"
trap 'rm -rf "$WIDGET_WORK"' EXIT
mkdir -p "$WIDGET_DIR/MacOS"
MODULE_CACHE="${CLANG_MODULE_CACHE_PATH:-$PROJECT_ROOT/.build/ModuleCache}"
mkdir -p "$MODULE_CACHE"
WIDGET_SLICES=()
for WIDGET_ARCH in "${WIDGET_ARCHITECTURES[@]}"; do
    WIDGET_SLICE="$WIDGET_WORK/OpenAwayWidget-$WIDGET_ARCH"
    xcrun swiftc -parse-as-library -application-extension -O -module-name OpenAwayWidget \
        -sdk "$WIDGET_SDK" -target "$WIDGET_ARCH-apple-macos$WIDGET_DEPLOYMENT_TARGET" \
        -module-cache-path "$MODULE_CACHE" \
        "$PROJECT_ROOT/Sources/OpenAwayCore/BreakWidgetSnapshot.swift" \
        "$PROJECT_ROOT/Sources/OpenAwayWidget/BreakWidget.swift" -o "$WIDGET_SLICE"
    WIDGET_SLICES+=("$WIDGET_SLICE")
done
if [[ ${#WIDGET_SLICES[@]} -eq 1 ]]; then
    cp -X "${WIDGET_SLICES[0]}" "$WIDGET_BINARY"
else
    lipo -create "${WIDGET_SLICES[@]}" -output "$WIDGET_BINARY"
fi
for WIDGET_ARCH in "${WIDGET_ARCHITECTURES[@]}"; do
    lipo "$WIDGET_BINARY" -verify_arch "$WIDGET_ARCH"
done
cp -X "$PROJECT_ROOT/Resources/OpenAwayWidget-Info.plist" "$WIDGET_DIR/Info.plist"
for WIDGET_KEY in CFBundleShortVersionString CFBundleVersion; do
    WIDGET_VALUE="$(plutil -extract "$WIDGET_KEY" raw "$APP_DIR/Contents/Info.plist")"
    plutil -replace "$WIDGET_KEY" -string "$WIDGET_VALUE" "$WIDGET_DIR/Info.plist"
done
plutil -replace LSMinimumSystemVersion -string "$WIDGET_DEPLOYMENT_TARGET" "$WIDGET_DIR/Info.plist"
codesign --force --sign - --entitlements "$PROJECT_ROOT/Resources/OpenAwayWidget.entitlements" \
    "$WIDGET_BUNDLE"
