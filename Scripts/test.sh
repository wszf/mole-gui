#!/usr/bin/env bash
set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Error: xcodegen not found. Install via: brew install xcodegen" >&2
  exit 1
fi

echo "==> Generating MoleGUI.xcodeproj with XcodeGen..."
xcodegen generate --spec "$ROOT_DIR/project.yml"

DERIVED_DATA="$ROOT_DIR/build/DerivedData"
echo "==> Running unit tests (MoleCoreTests)..."
xcodebuild \
  -project "$ROOT_DIR/MoleGUI.xcodeproj" \
  -scheme MoleGUI \
  -configuration Debug \
  -destination "platform=macOS,arch=arm64" \
  -derivedDataPath "$DERIVED_DATA" \
  -only-testing:MoleCoreTests \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  test

echo "==> All unit tests passed!"
