#!/bin/bash
# The VS Code task command is run by a shell when the folder opens, so every
# value interpolated into it must survive as ONE word. Hostile values: a repo
# URL and profile in a manifest (manifest_ensure_cmd), and, through scode, a
# remote URL with a shell separator and a GitHub URL with one.
#
# Run: tests/test-scode-quoting.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "$(dirname "${BASH_SOURCE[0]}")/isolate.sh"
fake_openshell_list
trap 'rm -rf "$TMP"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

fail() { echo "FAIL: $1" >&2; exit 1; }

WORK="${TMP}/work"
mkdir -p "$WORK"
cp -r "${REPO_ROOT}/scripts" "${REPO_ROOT}/config" "${REPO_ROOT}/policies" "$WORK/"
printf 'OTEL_URL=http://x:4318\nPROMETHEUS_URL=http://x:9090\nLOKI_URL=http://x:3100\n' \
    > "${WORK}/config/site.env"
FAKE_HOME="${TMP}/home"
mkdir -p "${FAKE_HOME}/sandboxes"
EVIL='git@h:o/r.git;touch PWNED'

# --- manifest_ensure_cmd: repo url and profile ---
source "${WORK}/scripts/lib.sh"
D="${TMP}/m"
mkdir -p "$D"
printf '{"name":"n","repos":{"r":{"url":"%s","ref":"main"}}}' "$EVIL" > "${D}/manifest.json"
cmd="$(manifest_ensure_cmd sandbox.sh "$D" 'work;touch PWNED2')"
cd "$TMP"
words=()
eval "words=($cmd)"
[[ ! -e PWNED && ! -e PWNED2 ]] || fail "manifest_ensure_cmd ran injected text"
printf '%s\n' "${words[@]}" | grep -qxF "$EVIL" || fail "repo url is not one word: ${cmd}"
printf '%s\n' "${words[@]}" | grep -qxF 'work;touch PWNED2' || fail "profile is not one word: ${cmd}"

# --- scode repo mode: remote url ---
REPO="${TMP}/proj"
mkdir -p "$REPO"
git -C "$REPO" init -q -b main
git -C "$REPO" config user.email t@example.com
git -C "$REPO" config user.name t
echo x > "${REPO}/f"
git -C "$REPO" add f
git -C "$REPO" commit -qm init
git -C "$REPO" remote add origin "$EVIL"
git -C "$REPO" update-ref refs/remotes/origin/main HEAD
git -C "$REPO" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
STUB="${TMP}/stub"
mkdir -p "$STUB"
printf '#!/bin/bash\nexit 0\n' > "${STUB}/code"
chmod +x "${STUB}/code"
HOME="$FAKE_HOME" PATH="${STUB}:${PATH}" SANDBOX_SH=sandbox.sh \
    bash "${WORK}/scripts/scode" --profile work "$REPO" >/dev/null 2>&1 \
    || fail "scode repo mode failed"
TASK="${FAKE_HOME}/sandboxes/proj-main/.vscode/tasks.json"
cmd="$(jq -r '.tasks[] | select(.label == "sandbox") | .command' "$TASK")"
eval "words=($cmd)"
[[ ! -e PWNED ]] || fail "scode task ran injected text"
printf '%s\n' "${words[@]}" | grep -qxF "$EVIL" || fail "scode remote url is not one word: ${cmd}"

# --- scode GitHub mode: a separator in owner/repo is not a GitHub URL ---
rm -rf "${FAKE_HOME}/sandboxes"/*
HOME="$FAKE_HOME" PATH="${STUB}:${PATH}" SANDBOX_SH=sandbox.sh \
    bash "${WORK}/scripts/scode" --profile work 'https://github.com/o;touch$IFSPWNED/r/pull/1' \
    >/dev/null 2>&1 && fail "scode accepted a GitHub URL with a shell separator"
[[ -z "$(ls "${FAKE_HOME}/sandboxes")" ]] || fail "scode wrote a sandbox for a hostile GitHub URL"

echo "ok: scode task commands quote every interpolated value"
