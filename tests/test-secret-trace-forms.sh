#!/bin/bash
# Two rules under test, both about not leaking credentials or aborting on a
# flaky Jira:
#   - the --debug filter masks a secret's shell-quoted and %q-encoded forms
#     (spaces, quotes, $, newlines), not only its raw value;
#   - discover_ac_field caches only a lookup that answered, and a failed or
#     non-array answer warns and does not abort a set -e caller.
#
# curl is stubbed on PATH.
#
# Run: tests/test-secret-trace-forms.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
LIB="${REPO_ROOT}/scripts/lib.sh"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fail=0

# --- trace masking of encoded forms ---
# Each value has a piece (the word after the first special character) that
# only survives in an encoded form: a raw-only mask would leave it behind.
run_trace() {
    DB_PASSWORD="$1" bash -c '
        source "$1"
        export DB_PASSWORD
        start_redacted_xtrace
        set -x
        ENV_CONTENT+="$(printf "%s=%q" DB_PASSWORD "$DB_PASSWORD")"$'"'\n'"'
        set +x
    ' _ "$LIB" 2>&1 | cat
}
check_masked() {
    local label="$1" value="$2" marker="$3" out
    out="$(run_trace "$value")"
    if grep -qF -- "$marker" <<<"$out"; then
        echo "FAIL: trace leaked ${label} secret (${marker})" >&2
        fail=1
    fi
    grep -q REDACTED <<<"$out" || { echo "FAIL: ${label}: nothing masked (vacuous)" >&2; fail=1; }
}
check_masked "spaced" 'leak sentinel$HOME "q" x' 'sentinel'
check_masked "single-quoted" "it's-a-leak-sentinel-9" 'sentinel'
check_masked "multi-line" $'-----BEGIN KEY-----\nleak-sentinel-body\n-----END KEY-----' 'sentinel'

# --- the filter's sed never gets a secret in its argv (visible in ps) ---
mkdir -p "${TMP}/sedbin"
REAL_SED="$(command -v sed)"
cat > "${TMP}/sedbin/sed" <<SED
#!/bin/bash
printf '%s\n' "\$@" >> "${TMP}/sed-argv"
exec "${REAL_SED}" "\$@"
SED
chmod +x "${TMP}/sedbin/sed"
PATH="${TMP}/sedbin:${PATH}" run_trace 'argv-leak-sentinel-9' > /dev/null
[[ -s "${TMP}/sed-argv" ]] || { echo "FAIL: sed stub not exercised (vacuous)" >&2; fail=1; }
if grep -qF -- 'sentinel' "${TMP}/sed-argv"; then
    echo "FAIL: secret reached sed argv" >&2
    fail=1
fi

# --- discover_ac_field ---
mkdir -p "${TMP}/bin"
cat > "${TMP}/bin/curl" <<'CURL'
#!/bin/bash
cat "${STUB_REPLY}"
CURL
chmod +x "${TMP}/bin/curl"
export PATH="${TMP}/bin:${PATH}"
export STUB_REPLY="${TMP}/reply"

# Runs under set -e like the real callers; prints the field, or ABORT.
probe() {
    bash -c '
        set -euo pipefail
        source "$1"
        discover_ac_field dummy-auth || echo ABORT
        echo "field=${_JIRA_AC_FIELD}"
        echo "cached=${_JIRA_AC_FIELD_LOOKED_UP}"
    ' _ "$LIB" 2>&1
}
printf '%s' '{"errorMessages":["Unauthorized"]}' > "$STUB_REPLY"
res="$(probe)"
grep -q 'ABORT' <<<"$res" && { echo "FAIL: error object aborted the caller" >&2; fail=1; }
grep -q 'cached=false' <<<"$res" || { echo "FAIL: failed lookup was cached" >&2; fail=1; }
grep -qi 'warning' <<<"$res" || { echo "FAIL: failed lookup did not warn" >&2; fail=1; }
printf '%s' 'not json' > "$STUB_REPLY"
res="$(probe)"
grep -q 'cached=false' <<<"$res" || { echo "FAIL: unparseable lookup was cached" >&2; fail=1; }
printf '%s' '[{"name":"Other","id":"c1"},{"name":"Acceptance Criteria","id":"customfield_1"}]' > "$STUB_REPLY"
res="$(probe)"
grep -qx 'field=customfield_1' <<<"$res" || { echo "FAIL: field not found" >&2; fail=1; }
printf '%s' '[]' > "$STUB_REPLY"
res="$(probe)"
grep -q 'cached=true' <<<"$res" || { echo "FAIL: a real 'no such field' answer was not cached" >&2; fail=1; }

[[ $fail -eq 0 ]] || exit 1
echo "ok: encoded secret forms masked in --debug traces; Jira field lookup tolerant"
