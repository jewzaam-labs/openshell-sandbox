#!/bin/bash
# apply_advisor stays non-fatal, but a failed settings write is reported on
# stderr: otherwise the session silently keeps a weaker advisor than the
# profile intends. tests/test-advisor-model.sh covers the mapping itself.
#
# Run: tests/test-advisor-warning.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
W="${REPO_ROOT}/bin/harness-wrapper.sh"

TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "${SCRIPT_DIR}/isolate.sh"
trap 'rm -rf "$TMP"' EXIT

HELPERS="${TMP}/helpers.sh"
sed -n '/^advisor_for()/,/^}/p;/^apply_advisor()/,/^}/p' "$W" > "$HELPERS"
# shellcheck disable=SC1090
source "$HELPERS"

export ADVISOR_SETTINGS="${TMP}/settings.json"
printf 'not json\n' > "$ADVISOR_SETTINGS"
rc=0
err="$(apply_advisor 'claude --model opus' 2>&1 >/dev/null)" || rc=$?
[[ $rc -eq 0 ]] || { echo "FAIL: a failed advisor write became fatal (rc=${rc})" >&2; exit 1; }
grep -q 'Warning: could not set advisorModel=fable' <<<"$err" \
    || { echo "FAIL: a failed advisor write was silent: ${err}" >&2; exit 1; }
[[ "$(cat "$ADVISOR_SETTINGS")" == "not json" ]] \
    || { echo "FAIL: a failed write changed settings.json" >&2; exit 1; }

echo "ok: a failed advisor write warns and stays non-fatal"
