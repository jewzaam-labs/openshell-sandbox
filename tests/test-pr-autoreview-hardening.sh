#!/bin/bash
# Untrusted or malformed input must not take the pr-autoreview runner or its
# viewer down or mislead the operator:
#   - findings_by_severity: a findings file of any wrong shape (invalid UTF-8,
#     non-object root, non-dict findings) yields None, not an exception after
#     a review has already posted;
#   - load_config: a wrongly typed config is a ValueError, which the reload
#     loop turns into "keep the previous config";
#   - the children lock is reentrant, so the signal handler cannot deadlock on
#     a lock its own thread holds;
#   - the viewer's --dump prints no control characters from sandbox output.
#
# Run: tests/test-pr-autoreview-hardening.sh

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "$(dirname "${BASH_SOURCE[0]}")/isolate.sh"
trap 'rm -rf "$TMP"' EXIT

PY=python3
command -v "$PY" >/dev/null 2>&1 || PY=python
# Native (non-MSYS) path form where cygpath exists; identity elsewhere.
native() { cygpath -m "$1" 2>/dev/null || printf '%s
' "$1"; }

SCRIPTS="$(native "${REPO_ROOT}/scripts")" TMPDIR_T="$(native "$TMP")" "$PY" - <<'PYEOF'
import importlib.util, json, os, sys, threading, types
from pathlib import Path

# Linux-only modules the scripts import at top level; the code under test does
# not use them, so a stub lets this run anywhere.
for name in ("fcntl", "curses"):
    try:
        __import__(name)
    except ImportError:
        sys.modules[name] = types.ModuleType(name)

def load(file):
    spec = importlib.util.spec_from_file_location(file.replace("-", "_"), os.path.join(os.environ["SCRIPTS"], file + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod

par = load("pr-autoreview")
tmp = Path(os.environ["TMPDIR_T"])
fails = []

# findings_by_severity
out = tmp / "out"
out.mkdir()
f = out / "Findings-review.json"
for label, payload in [("bad utf-8", b"\xff\xfe{"), ("list root", b"[1, 2]"),
                       ("non-dict findings", b'{"findings": [1]}'),
                       ("findings not a list", b'{"findings": 5}')]:
    f.write_bytes(payload)
    try:
        got = par.findings_by_severity(out)
    except Exception as exc:  # noqa: BLE001
        fails.append(f"findings_by_severity raised on {label}: {exc!r}")
        continue
    if got is not None:
        fails.append(f"findings_by_severity({label}) = {got!r}, want None")
f.write_bytes(b'{"findings": [{"severity": "critical"}, {"severity": "critical"}]}')
if par.findings_by_severity(out) != {"critical": 2}:
    fails.append("findings_by_severity lost the normal case")
f.write_bytes(b"{}")
if par.findings_by_severity(out) != {}:
    fails.append("findings_by_severity: no findings key should be {}")

# load_config: wrong types are ValueError
for label, doc in [("entry not an object", {"entries": [5]}),
                   ("entries a string", {"entries": "abc"}),
                   ("root a list", [1]),
                   ("repos not a list", {"entries": [{"repos": 3, "profile": "p", "recipe": "r", "post": ["x"]}]}),
                   ("max_parallel null", {"max_parallel": None, "entries": [1]})]:
    p = tmp / "cfg.json"
    p.write_text(json.dumps(doc))
    try:
        par.load_config(p)
    except ValueError:
        pass
    except Exception as exc:  # noqa: BLE001
        fails.append(f"load_config({label}) raised {type(exc).__name__}, want ValueError")
    else:
        fails.append(f"load_config({label}) accepted a malformed config")

# reentrant children lock
with par._children_lock:
    if not par._children_lock.acquire(timeout=1):
        fails.append("children lock is not reentrant")
    else:
        par._children_lock.release()

if fails:
    print("\n".join("FAIL: " + m for m in fails), file=sys.stderr)
    sys.exit(1)
print("ok: pr-autoreview input handling")
PYEOF

# The viewer's --dump strips control characters from sandbox-derived text.
S="${TMP}/state"
SHA=abcdef0123456789abcdef0123456789abcdef01
mkdir -p "${S}/org_repo_7_${SHA}"
: > "${S}/org_repo_7_${SHA}/lock"
ERR="$(printf 'boom \033[31mred\033]0;title\007 end')"
jq -n --arg sha "$SHA" --arg err "$ERR" \
    '{repo: "org/repo", pr: 7, sha: $sha, last_error: $err}' \
    > "${S}/org_repo_7_${SHA}/state.json"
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
grep -q 'boom' <<<"$dump" || { echo "FAIL: --dump did not show last_error" >&2; exit 1; }
if printf '%s' "$dump" | LC_ALL=C grep -q "$(printf '[\033\007]')"; then
    echo "FAIL: --dump passed a control character through" >&2
    exit 1
fi
echo "ok: pr-autoreview-tui --dump strips control characters"
