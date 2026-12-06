#!/usr/bin/env bash
# Verify that a built MoleGUI.app carries a working, correctly signed Mole runtime.
# Usage: Scripts/verify-bundle.sh [path/to/MoleGUI.app]
# Read-only: only runs `--version`, `status --json` and `analyze --json <temp dir>`.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT_DIR/Scripts/mole-runtime.env"
APP="${1:-$ROOT_DIR/build/Release/MoleGUI.app}"
M="$APP/Contents/Resources/mole"

fail() { echo "verify-bundle: $*" >&2; exit 1; }

[[ -d "$APP" ]] || fail "app not found: $APP"
for f in mo mole bin/analyze-go bin/status-go bin/clean.sh lib/core/common.sh LICENSE SOURCE.txt VERSION; do
  [[ -e "$M/$f" ]] || fail "missing $M/$f"
done
for f in mo mole bin/analyze-go bin/status-go bin/clean.sh; do
  [[ -x "$M/$f" ]] || fail "not executable: $f"
done
[[ "$(cat "$M/VERSION")" == "$MOLE_VERSION" ]] || fail "VERSION mismatch"
grep -q "GNU GENERAL PUBLIC LICENSE" "$M/LICENSE" || fail "Mole LICENSE is not GPL text"
grep -q "tree/$MOLE_TAG" "$M/SOURCE.txt" || fail "SOURCE.txt does not link the exact tag"
[[ -f "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md" ]] || fail "THIRD_PARTY_NOTICES.md not bundled"

PLIST="$APP/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null || true; }
[[ -d "$APP/Contents/Frameworks/Sparkle.framework" ]] || fail "Sparkle.framework is not embedded"
[[ -n "$(pb SUPublicEDKey)" ]] || fail "SUPublicEDKey missing in Info.plist"
[[ "$(pb SUFeedURL)" == https://* ]] || fail "SUFeedURL missing or not https"
[[ "$(pb CFBundleVersion)" =~ ^[0-9]+$ ]] || fail "CFBundleVersion is not a plain integer: $(pb CFBundleVersion)"
echo "verify-bundle: version $(pb CFBundleShortVersionString) build $(pb CFBundleVersion)"

codesign --verify --deep --strict "$APP"
DR="$(codesign -d -r- "$APP" 2>&1 | grep '^designated' || true)"
echo "verify-bundle: $DR"
if [[ "${EXPECT_STABLE_SIGNATURE:-0}" == "1" ]]; then
  [[ "$DR" == *'certificate root = H"'* ]] || fail "expected a certificate-based designated requirement, got: $DR"
  [[ "$DR" != *cdhash* ]] || fail "designated requirement is cdhash-based (ad-hoc)"
fi
for h in analyze-go status-go; do
  file "$M/bin/$h" | grep -q "Mach-O 64-bit executable arm64" || fail "$h is not an arm64 executable"
  codesign --verify --strict "$M/bin/$h"
done

# Run from a sanitized environment: no Homebrew, no inherited PATH entries.
python3 - "$M" "$MOLE_VERSION" <<'PY'
import json, os, subprocess, sys, tempfile
m, version = sys.argv[1], sys.argv[2]
env = {"HOME": os.environ["HOME"], "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "NO_COLOR": "1", "TERM": "dumb"}
def run(args, timeout=120):
    p = subprocess.run([f"{m}/mo", *args], env=env, capture_output=True, text=True, timeout=timeout, stdin=subprocess.DEVNULL)
    if p.returncode != 0:
        sys.exit(f"mo {' '.join(args)} failed ({p.returncode}): {p.stderr[:300]}")
    return p.stdout
out = run(["--version"])
if f"Mole version {version}" not in out:
    sys.exit(f"unexpected --version output: {out[:200]!r}")
status = json.loads(run(["status", "--json"]))
assert "health_score" in status, "status --json has no health_score"
with tempfile.TemporaryDirectory() as d:
    open(os.path.join(d, "f.bin"), "wb").write(b"x" * 4096)
    analyze = json.loads(run(["analyze", "--json", d]))
    assert analyze.get("scan_status") == "complete", "analyze --json did not complete"
print("verify-bundle: OK (bundled Mole", version, "runs with a sanitized PATH)")
PY
du -sh "$APP" "$M" | sed 's/^/verify-bundle: size /'
