#!/bin/zsh
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="资源哨兵"
APP_BUNDLE="$PROJECT_ROOT/dist/$APP_NAME.app"
INSTALL_DIR="${MEMORY_SENTRY_INSTALL_DIR:-$HOME/Applications}"
INSTALLED_APP="$INSTALL_DIR/$APP_NAME.app"
TEMP_DIR="$(mktemp -d)"

cleanup() {
    rm -rf "$TEMP_DIR"
}
trap cleanup EXIT

if ! command -v cargo >/dev/null; then
    print -u2 "未找到 Cargo，请先安装 Rust 工具链并将 Cargo 加入 PATH。"
    exit 1
fi

cargo build --manifest-path "$PROJECT_ROOT/Cargo.toml" --release

rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$PROJECT_ROOT/target/release/memory-sentry" "$APP_BUNDLE/Contents/MacOS/memory-sentry"
cp "$PROJECT_ROOT/packaging/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

ICON_RENDERER="$TEMP_DIR/render-icon"
MASTER_ICON="$TEMP_DIR/AppIcon.png"
/usr/bin/clang -fobjc-arc -framework AppKit \
    "$PROJECT_ROOT/scripts/render-icon.m" -o "$ICON_RENDERER"
"$ICON_RENDERER" "$PROJECT_ROOT/assets/AppIcon.svg" "$MASTER_ICON"
ICONSET="$TEMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"

typeset -a ICON_SPECS
ICON_SPECS=(
    "16 icon_16x16.png"
    "32 icon_16x16@2x.png"
    "32 icon_32x32.png"
    "64 icon_32x32@2x.png"
    "128 icon_128x128.png"
    "256 icon_128x128@2x.png"
    "256 icon_256x256.png"
    "512 icon_256x256@2x.png"
    "512 icon_512x512.png"
    "1024 icon_512x512@2x.png"
)

for spec in "${ICON_SPECS[@]}"; do
    pixels="${spec%% *}"
    filename="${spec#* }"
    /usr/bin/sips -z "$pixels" "$pixels" "$MASTER_ICON" --out "$ICONSET/$filename" >/dev/null
done

/usr/bin/iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
/usr/bin/codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null

mkdir -p "$INSTALL_DIR"
rm -rf "$INSTALLED_APP"
/usr/bin/ditto "$APP_BUNDLE" "$INSTALLED_APP"

print "应用包：$APP_BUNDLE"
print "已安装：$INSTALLED_APP"
