#!/usr/bin/env bash
# Fetch the pinned Mole runtime (GPL-3.0) and assemble it into vendor/mole-runtime.
# build.sh copies that directory into MoleGUI.app/Contents/Resources/mole.
# Nothing here is committed: vendor/ is gitignored.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT_DIR/Scripts/mole-runtime.env"

VENDOR_DIR="$ROOT_DIR/vendor"
CACHE_DIR="$VENDOR_DIR/cache"
OUT_DIR="$VENDOR_DIR/mole-runtime"
STAMP="$OUT_DIR/.fetched-$MOLE_VERSION-$MOLE_SRC_SHA256-$MOLE_BIN_ARM64_SHA256"

if [[ -f "$STAMP" && "${1:-}" != "--force" ]]; then
  echo "==> Mole $MOLE_VERSION runtime already prepared at $OUT_DIR"
  exit 0
fi

mkdir -p "$CACHE_DIR"

sha256_of() { shasum -a 256 "$1" | awk '{print $1}'; }

fetch_verified() { # url file expected_sha
  local url="$1" file="$2" want="$3"
  if [[ -f "$file" && "$(sha256_of "$file")" == "$want" ]]; then return 0; fi
  echo "==> Downloading $url"
  curl -fsSL --retry 3 --retry-delay 2 -o "$file.part" "$url"
  local got
  got="$(sha256_of "$file.part")"
  if [[ "$got" != "$want" ]]; then
    rm -f "$file.part"
    echo "Error: SHA-256 mismatch for $url" >&2
    echo "  expected $want" >&2
    echo "  got      $got" >&2
    exit 1
  fi
  mv "$file.part" "$file"
}

SRC_TGZ="$CACHE_DIR/Mole-$MOLE_VERSION-src.tar.gz"
BIN_TGZ="$CACHE_DIR/Mole-$MOLE_VERSION-binaries-darwin-arm64.tar.gz"
fetch_verified "https://github.com/$MOLE_REPO/archive/refs/tags/$MOLE_TAG.tar.gz" "$SRC_TGZ" "$MOLE_SRC_SHA256"
fetch_verified "https://github.com/$MOLE_REPO/releases/download/$MOLE_TAG/binaries-darwin-arm64.tar.gz" "$BIN_TGZ" "$MOLE_BIN_ARM64_SHA256"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/mole-runtime.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/src" "$WORK/bin"
tar -xzf "$SRC_TGZ" -C "$WORK/src" --strip-components=1
tar -xzf "$BIN_TGZ" -C "$WORK/bin"

for f in mole mo LICENSE; do
  test -f "$WORK/src/$f" || { echo "Error: $f missing in Mole source archive" >&2; exit 1; }
done
test -d "$WORK/src/lib" -a -d "$WORK/src/bin" || { echo "Error: lib/ or bin/ missing" >&2; exit 1; }
test -f "$WORK/bin/analyze-darwin-arm64" -a -f "$WORK/bin/status-darwin-arm64" || { echo "Error: Go helper binaries missing" >&2; exit 1; }

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/bin"
cp "$WORK/src/mole" "$WORK/src/mo" "$WORK/src/LICENSE" "$OUT_DIR/"
cp -R "$WORK/src/lib" "$OUT_DIR/lib"
cp "$WORK/src/bin/"*.sh "$OUT_DIR/bin/"
cp "$WORK/bin/analyze-darwin-arm64" "$OUT_DIR/bin/analyze-go"
cp "$WORK/bin/status-darwin-arm64" "$OUT_DIR/bin/status-go"
find "$OUT_DIR" -name '.DS_Store' -delete

chmod 755 "$OUT_DIR/mole" "$OUT_DIR/mo" "$OUT_DIR/bin/"*
find "$OUT_DIR/lib" -type d -exec chmod 755 {} +
find "$OUT_DIR/lib" -type f -exec chmod 644 {} +
chmod 644 "$OUT_DIR/LICENSE"

# Bundled Mole must never try to self-update; the GUI also hides update actions.
echo "$MOLE_VERSION" > "$OUT_DIR/VERSION"
cat > "$OUT_DIR/SOURCE.txt" <<TXT
Mole $MOLE_VERSION (bundled unmodified inside MoleGUI)
Project:  https://github.com/$MOLE_REPO
License:  GPL-3.0 (see LICENSE next to this file)
Source:   https://github.com/$MOLE_REPO/tree/$MOLE_TAG
Archive:  https://github.com/$MOLE_REPO/archive/refs/tags/$MOLE_TAG.tar.gz  (sha256 $MOLE_SRC_SHA256)
Binaries: analyze-go and status-go are the official release binaries
          https://github.com/$MOLE_REPO/releases/download/$MOLE_TAG/binaries-darwin-arm64.tar.gz
          (sha256 $MOLE_BIN_ARM64_SHA256); they are built from ./cmd/analyze and ./cmd/status in the source above.
Shell scripts and Go sources are unmodified. MoleGUI only runs this copy as a separate program.
Source for MoleGUI itself: https://github.com/wszf/mole-gui
TXT

touch "$STAMP"
echo "==> Mole $MOLE_VERSION runtime ready: $OUT_DIR ($(du -sh "$OUT_DIR" | awk '{print $1}'))"
