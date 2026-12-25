#!/bin/bash
# Credentials must not reach the operator's terminal or logs:
#   - --dryrun prints the .env block with every secret-named value redacted
#     (not just TOKEN/KEY/SECRET/CREDENTIALS);
#   - --debug (set -x) masks secret values and the Jira basic-auth blob;
#   - jira_get hands curl the credential through a descriptor, never argv.
#
# Run: tests/test-secret-redaction.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "$(dirname "${BASH_SOURCE[0]}")/isolate.sh"
fake_openshell_list
trap 'rm -rf "$TMP"' EXIT

WORK="${TMP}/work"
mkdir -p "$WORK"
cp -r "${REPO_ROOT}/scripts" "${REPO_ROOT}/config" "${REPO_ROOT}/policies" "$WORK/"
printf 'OTEL_URL=http://x:4318\nPROMETHEUS_URL=http://x:9090\nLOKI_URL=http://x:3100\n' \
    > "${WORK}/config/site.env"

fail=0
SENTINEL='sentinel-secret-value-7781'

# --- redact_env_lines ---
# shellcheck disable=SC1091
source "${WORK}/scripts/lib.sh"
out="$(printf 'DB_PASSWORD=%s\nGH_PAT=%s\nAPI_KEYS=%s\nPATH=/bin\nPLAIN=ok\n' \
    "$SENTINEL" "$SENTINEL" "$SENTINEL" | redact_env_lines)"
grep -q "$SENTINEL" <<<"$out" && { echo "FAIL: redact_env_lines left a secret value" >&2; fail=1; }
grep -qx 'PLAIN=ok' <<<"$out" || { echo "FAIL: redact_env_lines changed a plain value" >&2; fail=1; }
grep -qx 'PATH=/bin' <<<"$out" || { echo "FAIL: redact_env_lines redacted PATH" >&2; fail=1; }

# --- sandbox.sh --dryrun and --dryrun --debug ---
run_create() {
    env -i PATH="$PATH" HOME="$TMP/home" \
        OPENSHELL_SANDBOX_DB_PASSWORD="$SENTINEL" \
        OPENSHELL_SANDBOX_DEMO_OVERRIDE=probe \
        JIRA_USERNAME=jira-probe JIRA_TOKEN="$SENTINEL-jira" \
        bash "${WORK}/scripts/sandbox.sh" --create probe-redact --profile work \
            --no-clone --no-connect --dryrun "$@" 2>&1
}
plain="$(run_create)" || true
grep -qx 'DEMO_OVERRIDE=probe' <<<"$plain" || { echo "FAIL: dryrun lost a plain value" >&2; fail=1; }
grep -q "$SENTINEL" <<<"$plain" && { echo "FAIL: dryrun printed a secret value" >&2; fail=1; }
dbg="$(run_create --debug)" || true
grep -q "$SENTINEL" <<<"$dbg" && { echo "FAIL: --debug trace printed a secret value" >&2; fail=1; }
jira_blob="$(printf '%s' "jira-probe:${SENTINEL}-jira" | base64 -w0)"
grep -qF "$jira_blob" <<<"$dbg" && { echo "FAIL: --debug trace printed the Jira auth blob" >&2; fail=1; }
grep -q 'set -x\|^+' <<<"$dbg" || { echo "FAIL: --debug produced no trace (test is vacuous)" >&2; fail=1; }

# --- jira_get: credential not in curl's argv ---
mkdir -p "${TMP}/bin"
cat > "${TMP}/bin/curl" <<'CURL'
#!/bin/bash
printf '%s\n' "$@" > "${ARGV_FILE}"
CURL
chmod +x "${TMP}/bin/curl"
ARGV_FILE="${TMP}/argv" PATH="${TMP}/bin:${PATH}" jira_get /rest/api/3/field "$SENTINEL" >/dev/null
grep -q "$SENTINEL" "${TMP}/argv" && { echo "FAIL: jira_get put the credential in curl's argv" >&2; fail=1; }

[[ $fail -eq 0 ]] || exit 1
echo "ok: credentials stay out of dry-run output, --debug traces and curl argv"
