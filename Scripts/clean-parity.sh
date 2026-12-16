#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

CONFIG="${MOLE_PARITY_CONFIG:-Release}"
DERIVED_DATA="$ROOT_DIR/build/DerivedData"
PRODUCTS_DIR="$DERIVED_DATA/Build/Products/$CONFIG"
HARNESS_BIN="$ROOT_DIR/build/clean-parity-harness"

echo "==> Building MoleCore ($CONFIG)..."
if [[ ! -d "$ROOT_DIR/MoleGUI.xcodeproj" ]]; then
  xcodegen generate --spec "$ROOT_DIR/project.yml"
fi

xcodebuild \
  -project "$ROOT_DIR/MoleGUI.xcodeproj" \
  -scheme MoleGUI \
  -configuration "$CONFIG" \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  build >/dev/null

echo "==> Compiling clean-parity-harness ($CONFIG)..."
mkdir -p "$ROOT_DIR/build"
swiftc \
  -O \
  -parse-as-library \
  -swift-version 6 \
  -target arm64-apple-macos14.0 \
  -F "$PRODUCTS_DIR" \
  -framework MoleCore \
  -Xlinker -rpath -Xlinker "$PRODUCTS_DIR" \
  "$ROOT_DIR/Scripts/clean-parity-harness.swift" \
  -o "$HARNESS_BIN"

echo "==> Running parity harness..."
exec "$HARNESS_BIN" "$@"
