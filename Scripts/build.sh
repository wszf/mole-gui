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

# Bundled Mole runtime (pinned, sha256-verified, gitignored). Set SKIP_MOLE_RUNTIME=1 to build without it.
if [[ "${SKIP_MOLE_RUNTIME:-0}" != "1" ]]; then
  "$ROOT_DIR/Scripts/fetch-mole.sh"
fi

echo "==> Generating MoleGUI.xcodeproj with XcodeGen..."
xcodegen generate --spec "$ROOT_DIR/project.yml"

# CFBundleVersion must increase monotonically for Sparkle: default to the git commit count
# (needs full history; CI checks out with fetch-depth: 0). Override with BUILD_NUMBER.
BUILD_NUMBER="${BUILD_NUMBER:-$(git -C "$ROOT_DIR" rev-list --count HEAD 2>/dev/null || echo 1)}"
echo "==> Build number (CFBundleVersion): $BUILD_NUMBER"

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
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  build

APP_SRC="$DERIVED_DATA/Build/Products/$CONFIG/MoleGUI.app"
APP_DST="$ROOT_DIR/build/$CONFIG/MoleGUI.app"

mkdir -p "$ROOT_DIR/build/$CONFIG"
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"

# Signing: ad-hoc by default. Release CI passes SIGN_IDENTITY (+ SIGN_KEYCHAIN) for a stable self-signed
# certificate, so the designated requirement ("identifier + certificate hash") stays the same across
# builds and macOS keeps TCC grants such as Full Disk Access after an update.
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
cs() {
  if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then
    codesign --force --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_IDENTITY" "$@"
  else
    codesign --force --sign "$SIGN_IDENTITY" "$@"
  fi
}

RES_DIR="$APP_DST/Contents/Resources"
if [[ "${SKIP_MOLE_RUNTIME:-0}" != "1" ]]; then
  echo "==> Bundling Mole runtime into $RES_DIR/mole..."
  rm -rf "$RES_DIR/mole"
  ditto --noqtn "$ROOT_DIR/vendor/mole-runtime" "$RES_DIR/mole"
  rm -f "$RES_DIR/mole"/.fetched-*
  # Nested Mach-O helpers must carry their own valid signature before the app is sealed.
  for helper in "$RES_DIR/mole/bin/analyze-go" "$RES_DIR/mole/bin/status-go"; do
    cs "$helper"
  done
fi
# GPL/MIT notices travel with the app.
cp "$ROOT_DIR/LICENSE" "$RES_DIR/LICENSE-MoleGUI.txt"
cp "$ROOT_DIR/THIRD_PARTY_NOTICES.md" "$RES_DIR/THIRD_PARTY_NOTICES.md"

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  echo "==> Ad-hoc signing $APP_DST..."
else
  echo "==> Signing $APP_DST with identity $SIGN_IDENTITY..."
fi
cs --deep "$APP_DST"
codesign --verify --deep --strict "$APP_DST"

# Convenience symlink/copy at build/MoleGUI.app pointing to latest build
rm -rf "$ROOT_DIR/build/MoleGUI.app"
cp -R "$APP_DST" "$ROOT_DIR/build/MoleGUI.app"

echo "==> Build succeeded: $APP_DST"
