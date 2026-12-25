#!/bin/bash
# validate-profile.sh accepts either Jira token name on a credentialed profile,
# the same two names lib.sh jira_auth accepts, and still fails with neither.
#
# Run: tests/test-validate-jira.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "${SCRIPT_DIR}/isolate.sh"
trap 'rm -rf "$TMP"' EXIT

# Network and git probes are not under test: stub them like test-claude-provider.
mkdir -p "${TMP}/bin"
printf '#!/bin/bash\necho 200\n' > "${TMP}/bin/curl"
printf '#!/bin/bash\nexit 1\n' > "${TMP}/bin/ssh"
printf '#!/bin/bash\nexit 1\n' > "${TMP}/bin/git"
chmod +x "${TMP}/bin/curl" "${TMP}/bin/ssh" "${TMP}/bin/git"
export PATH="${TMP}/bin:${PATH}"

fail=0
validate() {
    env -u JIRA_TOKEN -u JIRA_API_TOKEN -u JIRA_URL SANDBOX_PROFILE=work "$@" \
        bash "${REPO_ROOT}/bin/validate-profile.sh" 2>&1 || true
}

for name in JIRA_TOKEN JIRA_API_TOKEN; do
    out="$(validate "${name}=x" JIRA_URL=https://jira.example.invalid)"
    grep -q 'JIRA_TOKEN or JIRA_API_TOKEN.*PASS' <<<"$out" \
        || { echo "FAIL: ${name} alone was not accepted" >&2; fail=1; }
done
out="$(validate JIRA_URL=https://jira.example.invalid)"
grep -q 'JIRA_TOKEN or JIRA_API_TOKEN.*FAIL' <<<"$out" \
    || { echo "FAIL: no Jira token did not fail" >&2; fail=1; }

[[ $fail -eq 0 ]] || exit 1
echo "ok: validate-profile accepts JIRA_TOKEN or JIRA_API_TOKEN"
