#!/bin/bash
# The viewer's --dump strips control characters from every sandbox-derived
# field, not only ASCII ones in last_error: 8-bit C1 controls (U+009B is a CSI
# introducer on some terminals) and the names of files in out/.
#
# Run: tests/test-pr-autoreview-tui-dump.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "$(dirname "${BASH_SOURCE[0]}")/isolate.sh"
trap 'rm -rf "$TMP"' EXIT

PY=python3
command -v "$PY" >/dev/null 2>&1 || PY=python
# Native (non-MSYS) path form where cygpath exists; identity elsewhere.
native() { cygpath -m "$1" 2>/dev/null || printf '%s\n' "$1"; }

S="${TMP}/state"
SHA=abcdef0123456789abcdef0123456789abcdef01
KDIR="${S}/org_repo_7_${SHA}"
mkdir -p "${KDIR}/out"
: > "${KDIR}/lock"
ERR="$(printf 'boom \302\233[31mred end')"
jq -n --arg sha "$SHA" --arg err "$ERR" \
    '{repo: "org/repo", pr: 7, sha: $sha, last_error: $err}' > "${KDIR}/state.json"
# Only Linux keeps a raw ESC in a file name (Cygwin remaps it).
named_esc=false
if [[ $OSTYPE == linux* ]]; then
    : > "${KDIR}/out/$(printf 'f\033[2Jname.json')"
    named_esc=true
fi
: > "${KDIR}/out/plain-name.json"

dump="$(VIEWER="$(native "${REPO_ROOT}/scripts/pr-autoreview-tui.py")" STATE="$(native "$S")" "$PY" - <<'PYEOF'
import os, runpy, sys, types
for name in ("fcntl", "curses"):
    try:
        __import__(name)
    except ImportError:
        sys.modules[name] = types.ModuleType(name)
sys.argv = ["tui", "--state-dir", os.environ["STATE"], "--dump"]
try:
    runpy.run_path(os.environ["VIEWER"], run_name="__main__")
except SystemExit:
    pass
PYEOF
)"
grep -q 'plain-name.json' <<<"$dump" || { echo "FAIL: --dump did not list out/ (test is vacuous)" >&2; exit 1; }
grep -q 'boom' <<<"$dump" || { echo "FAIL: --dump did not show last_error" >&2; exit 1; }
if printf '%s' "$dump" | LC_ALL=C grep -q -e "$(printf '\033')" -e "$(printf '\233')"; then
    echo "FAIL: --dump passed an ESC or C1 control character through" >&2
    exit 1
fi
if [[ $named_esc == true ]] && ! grep -q 'f?\[2Jname.json' <<<"$dump"; then
    echo "FAIL: --dump did not sanitize a control character in an out/ file name" >&2
    exit 1
fi
echo "ok: pr-autoreview-tui --dump strips C1 controls and control characters in out/ names"
