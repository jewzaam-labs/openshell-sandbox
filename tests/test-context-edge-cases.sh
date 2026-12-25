#!/bin/bash
# Edge cases of context generation and the private-repo guard:
#   - a failed inline-comments fetch must not blank the reviews that loaded;
#   - jira-context.md / jira-comments.md from an earlier PR are removed when
#     the current one has no Jira keys;
#   - a failed visibility check is not read as "public".
#
# gh is stubbed. Run: tests/test-context-edge-cases.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "${SCRIPT_DIR}/isolate.sh"
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

# shellcheck disable=SC1091
source "${REPO_ROOT}/scripts/lib.sh"
fail=0
bad() { echo "FAIL: $1" >&2; fail=1; }

STUB="${TMP}/stub"
mkdir -p "$STUB"
cat > "${STUB}/gh" << 'STUBEOF'
#!/bin/bash
case "$1 $2" in
    "pr view") echo '{"number":12,"title":"t","body":"desc","headRefName":"feat","baseRefName":"main","labels":[],"assignees":[]}' ;;
    "pr list") echo '[]' ;;
    "repo view") exit 1 ;;
    *)
        if [[ "$1" == "api" ]]; then
            path=""
            for a in "$@"; do path="$a"; done
            case "$path" in
                */pulls/*/reviews*) echo '[{"id":101,"user":{"login":"bob"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-02T10:15:00Z","body":"please fix this"}]' ;;
                */pulls/*/comments*) echo "HTTP 502" >&2; exit 1 ;;
                *) echo '[]' ;;
            esac
            exit 0
        fi
        exit 1 ;;
esac
STUBEOF
chmod +x "${STUB}/gh"
export PATH="${STUB}:${PATH}"

# --- inline fetch fails, reviews load; stale Jira files are cleared ---
SBX="${TMP}/sandbox"
REPO="${SBX}/myrepo"
mkdir -p "$REPO"
git -C "$REPO" init -q -b feat
echo x > "${REPO}/f"
git -C "$REPO" add f
git -C "$REPO" commit -qm init
jq -n '{name:"probe",repos:{myrepo:{url:"git@github.com:org/myrepo.git"}}}' > "${SBX}/manifest.json"
echo "stale PR requirements" > "${REPO}/jira-context.md"
echo "stale PR discussion" > "${REPO}/jira-comments.md"

generate_repo_context "$SBX" myrepo work >/dev/null 2>&1 || true
grep -qF '### @bob — CHANGES_REQUESTED' "${REPO}/pr-comments.md" \
    || bad "reviews were blanked when only the inline fetch failed"
grep -qF 'please fix this' "${REPO}/pr-comments.md" || bad "review body lost"
grep -qF 'Unavailable' "${REPO}/pr-comments.md" || bad "failed inline fetch not recorded"
[[ ! -e "${REPO}/jira-context.md" && ! -e "${REPO}/jira-comments.md" ]] \
    || bad "stale jira files survived a PR with no Jira keys"

# --- a failed visibility check prompts instead of passing ---
export SANDBOX_PROFILE=personal
rc=0
out="$(echo n | guard_private_repo "https://example.invalid/o/r.git" 2>&1)" || rc=$?
[[ $rc -ne 0 ]] || bad "guard_private_repo passed when gh could not check visibility"
grep -q 'could not check' <<<"$out" || bad "guard did not say the check failed"

[[ $fail -eq 0 ]] || exit 1
echo "ok: context edge cases and private-repo guard"
