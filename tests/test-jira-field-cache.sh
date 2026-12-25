#!/bin/bash
# The Acceptance Criteria field is looked up once per run, not once per Jira
# key: the cache variable has to be set in the calling shell, not in a command
# substitution's subshell. curl is stubbed and counts the field lookups.
#
# Run: tests/test-jira-field-cache.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "${SCRIPT_DIR}/isolate.sh"
trap 'rm -rf "$TMP"' EXIT

# shellcheck disable=SC1091
source "${REPO_ROOT}/scripts/lib.sh"

mkdir -p "${TMP}/bin"
cat > "${TMP}/bin/curl" <<'CURL'
#!/bin/bash
for arg in "$@"; do :; done
case "$arg" in
    */rest/api/3/field) echo x >> "${FIELD_CALLS}"; echo '[]' ;;
    *) echo '{"fields":{"summary":"S","status":{"name":"New"},"issuetype":{"name":"Story"}}}' ;;
esac
CURL
chmod +x "${TMP}/bin/curl"
export PATH="${TMP}/bin:${PATH}"

export FIELD_CALLS="${TMP}/field-calls"
: > "$FIELD_CALLS"
{ fetch_jira_context AAA-1 token; fetch_jira_context AAA-2 token; } >/dev/null 2>&1
calls="$(wc -l < "$FIELD_CALLS")"
[[ "$calls" -eq 1 ]] || { echo "FAIL: field lookup ran ${calls} times for two keys" >&2; exit 1; }
echo "ok: Acceptance Criteria field looked up once"
