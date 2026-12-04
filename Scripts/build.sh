#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG="${1:-Debug}"
case "$CONFIG" in
  Debug|Release) ;;
  debug) CONFIG="Debug" ;;
  release) CONFIG="Release" ;;
  *)
    echo "Usage: $0 [Debug|Release]" >&2
    exit 1
    ;;
esac

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Error: xcodegen not found. Install via: brew install xcodegen" >&2
  exit 1
fi

echo "==> Generating MoleGUI.xcodeproj with XcodeGen..."
xcodegen generate --spec "$ROOT_DIR/project.yml"

DERIVED_DATA="$ROOT_DIR/build/DerivedData"
echo "==> Building MoleGUI ($CONFIG)..."
xcodebuild \
  -project "$ROOT_DIR/MoleGUI.xcodeproj" \
  -scheme MoleGUI \
  -configuration "$CONFIG" \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  build

APP_SRC="$DERIVED_DATA/Build/Products/$CONFIG/MoleGUI.app"
APP_DST="$ROOT_DIR/build/$CONFIG/MoleGUI.app"

mkdir -p "$ROOT_DIR/build/$CONFIG"
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"

echo "==> Ad-hoc signing $APP_DST..."
codesign --force --deep --sign - "$APP_DST"

# Convenience symlink/copy at build/MoleGUI.app pointing to latest build
rm -rf "$ROOT_DIR/build/MoleGUI.app"
cp -R "$APP_DST" "$ROOT_DIR/build/MoleGUI.app"

echo "==> Build succeeded: $APP_DST"
