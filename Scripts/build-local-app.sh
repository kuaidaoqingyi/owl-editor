#!/bin/zsh

set -euo pipefail

SCRIPT_DIR="${0:A:h}"
PROJECT_DIR="${SCRIPT_DIR:h}"
BUILD_NUMBER="$(plutil -extract CFBundleVersion raw "$PROJECT_DIR/Resources/Info.plist")"
DIST_DIR="$PROJECT_DIR/dist/Build$BUILD_NUMBER"
APP_DIR="$DIST_DIR/猫头鹰编辑器.app"
mkdir -p "$DIST_DIR"
STAGING_ROOT="$(mktemp -d "$DIST_DIR/.kuaidao-editor-build.XXXXXX")"
STAGING_APP="$STAGING_ROOT/猫头鹰编辑器.app"
CONTENTS_DIR="$STAGING_APP/Contents"
BACKUP_ROOT="$(mktemp -d "$DIST_DIR/.kuaidao-editor-previous.XXXXXX")"
BACKUP_APP="$BACKUP_ROOT/猫头鹰编辑器.app"

cleanup() {
    if [[ -e "$BACKUP_APP" && ! -e "$APP_DIR" ]]; then
        mv "$BACKUP_APP" "$APP_DIR"
    fi
    rm -rf "$STAGING_ROOT"
    if [[ ! -e "$BACKUP_APP" ]]; then
        rm -rf "$BACKUP_ROOT"
    fi
}
trap cleanup EXIT

cd "$PROJECT_DIR"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

mkdir -p \
    "$PROJECT_DIR/.build/cache" \
    "$PROJECT_DIR/.build/config" \
    "$PROJECT_DIR/.build/security" \
    "$PROJECT_DIR/.build/clang-module-cache" \
    "$PROJECT_DIR/.build/swiftpm-module-cache"

export CLANG_MODULE_CACHE_PATH="$PROJECT_DIR/.build/clang-module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PROJECT_DIR/.build/swiftpm-module-cache"

SWIFT_FLAGS=(
    --disable-sandbox
    --cache-path "$PROJECT_DIR/.build/cache"
    --config-path "$PROJECT_DIR/.build/config"
    --security-path "$PROJECT_DIR/.build/security"
)

swift build -c release "${SWIFT_FLAGS[@]}"
BIN_DIR="$(swift build -c release --show-bin-path "${SWIFT_FLAGS[@]}")"

mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
ditto "$PROJECT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
ditto "$BIN_DIR/KuaidaoEditor" "$CONTENTS_DIR/MacOS/KuaidaoEditor"
ditto "$PROJECT_DIR/Resources/AppIcon.icns" "$CONTENTS_DIR/Resources/AppIcon.icns"

SERVICE="$CONTENTS_DIR/XPCServices/com.luojilab.KuaidaoEditor.Polish.xpc"
mkdir -p "$SERVICE/Contents/MacOS"
ditto "$PROJECT_DIR/Resources/OwlPolishHelper.plist" "$SERVICE/Contents/Info.plist"
ditto "$BIN_DIR/OwlPolishHelper" "$SERVICE/Contents/MacOS/OwlPolishHelper"
codesign --force --sign - "$SERVICE"

codesign \
    --force \
    --sign - \
    --entitlements "$PROJECT_DIR/Resources/KuaidaoEditor.entitlements" \
    "$STAGING_APP"

codesign --verify --deep --strict "$STAGING_APP"
if [[ -e "$APP_DIR" ]]; then
    mv "$APP_DIR" "$BACKUP_APP"
fi
if ! mv "$STAGING_APP" "$APP_DIR"; then
    if [[ -e "$BACKUP_APP" && ! -e "$APP_DIR" ]]; then
        mv "$BACKUP_APP" "$APP_DIR"
    fi
    echo "无法替换构建产物；旧版本已恢复。" >&2
    exit 1
fi
rm -rf "$BACKUP_ROOT"
echo "$APP_DIR"
