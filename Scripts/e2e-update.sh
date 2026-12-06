#!/usr/bin/env bash
# Local Sparkle end-to-end test WITHOUT publishing anything.
# Builds a Debug "new" app (1.1.0, build 9001) and an "old" copy (1.0.9, build 9000) under ~/Scratch/p19-e2e,
# signs a local appcast with the EdDSA key from the login keychain (account molegui-wszf-mole-gui),
# serves it on 127.0.0.1:8765 and prints the commands/paths for the manual-or-scripted UI run.
# Never touches /Applications or any running MoleGUI instance.
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
W="${E2E_DIR:-$HOME/Scratch/p19-e2e}"
ACCOUNT="${SPARKLE_ACCOUNT:-molegui-wszf-mole-gui}"
TOOLS="$ROOT_DIR/build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin"

rm -rf "$W"; mkdir -p "$W/old" "$W/new" "$W/serve"
BUILD_NUMBER=9001 "$ROOT_DIR/Scripts/build.sh" Debug
ditto "$ROOT_DIR/build/Debug/MoleGUI.app" "$W/new/MoleGUI.app"
ditto "$ROOT_DIR/build/Debug/MoleGUI.app" "$W/old/MoleGUI.app"
PL="$W/old/MoleGUI.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 1.0.9" "$PL"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion 9000" "$PL"
if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then
  codesign --force --deep --keychain "$SIGN_KEYCHAIN" --sign "${SIGN_IDENTITY:--}" "$W/old/MoleGUI.app"
else
  codesign --force --deep --sign "${SIGN_IDENTITY:--}" "$W/old/MoleGUI.app"
fi

ZIP="MoleGUI-1.1.0-macos-arm64.zip"
ditto -c -k --keepParent "$W/new/MoleGUI.app" "$W/serve/$ZIP"
printf '## MoleGUI 1.1.0\n\n- 本地端到端更新测试\n' > "$W/serve/${ZIP%.zip}.md"
"$TOOLS/generate_appcast" --account "$ACCOUNT" \
  --download-url-prefix "http://127.0.0.1:8765/" --embed-release-notes "$W/serve"
grep -c "sparkle:edSignature" "$W/serve/appcast.xml"
echo "E2E_READY old=$W/old/MoleGUI.app serve=$W/serve"
