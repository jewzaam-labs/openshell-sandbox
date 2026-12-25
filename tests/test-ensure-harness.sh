#!/bin/bash
# --ensure on an existing sandbox must hand connect_sandbox the harness: the
# explicit --harness as argv, otherwise the manifest's remembered one as
# $HARNESS_DEFAULT. Drives --ensure --dryrun and reads the connect command.
#
# Run: tests/test-ensure-harness.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TMP="$(mktemp -d)"
# shellcheck disable=SC1091 # tests/isolate.sh: fail-closed fakes, scratch HOME
source "${SCRIPT_DIR}/isolate.sh"
trap 'rm -rf "$TMP"' EXIT
fake_openshell_list sb-0123456789ab

WORK="${TMP}/work"
mkdir -p "$WORK"
cp -r "${REPO_ROOT}/scripts" "${REPO_ROOT}/config" "${REPO_ROOT}/policies" "${REPO_ROOT}/bin" "$WORK/"
printf 'OTEL_URL=http://x:4318\nPROMETHEUS_URL=http://x:9090\nLOKI_URL=http://x:3100\n' \
    > "${WORK}/config/site.env"

D="${HOME}/sandboxes/probe"
mkdir -p "$D"
printf '{"name":"probe","openshell_name":"sb-0123456789ab","profile":"work","harness":"opencode","repos":{}}' \
    > "${D}/manifest.json"

seed_provider_bindings "$D" work
fail=0
run_ensure() {
    bash "${WORK}/scripts/sandbox.sh" --ensure probe --dryrun "$@" 2>&1 || true
}

out="$(run_ensure --harness codex)"
grep -q 'harness-wrapper.sh codex' <<<"$out" \
    || { echo "FAIL: --ensure dropped an explicit --harness: ${out}" >&2; fail=1; }

out="$(run_ensure)"
grep -q 'HARNESS_DEFAULT=opencode' <<<"$out" \
    || { echo "FAIL: --ensure ignored the manifest's remembered harness: ${out}" >&2; fail=1; }

[[ $fail -eq 0 ]] || exit 1
echo "ok: --ensure passes the harness to connect"
