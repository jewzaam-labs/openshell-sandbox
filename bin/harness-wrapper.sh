#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Re-source runtime env: the wrapper may run from a shell whose .env snapshot
# predates a `sandbox.sh --refresh` (bashrc sourced it at shell start), and the
# agent process freezes its env at launch — stale values here mean every
# session and sub-agent reports against the old collector until relaunch. Also
# supplies $SANDBOX_PROFILE for the branching below.
#
# Telemetry behaviour is not sourced here. It lives in config/bashrc so every
# process in the container inherits it, not just the ones this wrapper starts.
if [[ -f /sandbox/.env ]]; then
    set -a
    source /sandbox/.env
    set +a
fi

# Always validate profile
"${SCRIPT_DIR}/validate-profile.sh"

# Seconds to answer the harness prompt before the default is taken. Short
# enough that `--connect` in a script or a muscle-memory Enter is not a stall,
# long enough to read the line. `read -t` returns non-zero and leaves the
# variable EMPTY on timeout — the `-i` prefill is not kept — so every read of
# it below falls back explicitly. Same path covers a non-tty stdin, which
# returns immediately on EOF.
HARNESS_PROMPT_TIMEOUT="${HARNESS_PROMPT_TIMEOUT:-5}"

socket_for() { echo "/sandbox/.dtach-$1"; }

# Advisor model: one class above whatever model the session runs with. Claude
# Code has no --advisor flag (checked against 2.1.269), so settings.json is the
# only non-interactive way to set it, and the host's own value is not it: the host
# pins for its own reasons and a sandbox pinned to opus inheriting an advisor
# chosen for a host running haiku gets a WEAKER reviewer than its own model.
# Same reasoning strip-settings.py gives for dropping ANTHROPIC_DEFAULT_*.
#
# Takes the whole command line rather than a model name so the caller has no
# parsing of its own to drift from this. Emits nothing when no --model is
# there, which is what gates the write below: work profile, `dtach -a`
# reattach, codex, and a hand-edited command without a model all leave the
# setting alone instead of guessing.
advisor_for() {
    [[ "$1" =~ --model[[:space:]=]+([^[:space:]]+) ]] || return 0
    case "${BASH_REMATCH[1]}" in
        *haiku*)        echo sonnet ;;
        *sonnet*)       echo opus ;;
        *opus*|*fable*) echo fable ;;   # nothing above fable
    esac
}

# Overridable so tests/test-advisor-model.sh can drive the write against a
# scratch file, the way HARNESS_DEFAULT is overridden in the connect test.
ADVISOR_SETTINGS="${ADVISOR_SETTINGS:-/sandbox/.claude/settings.json}"

# Writes through a temp file in the same directory and only moves it over on a
# clean jq exit: a settings.json truncated by a failed in-place edit is how a
# sandbox comes up with no hooks and no permissions at all.
apply_advisor() {
    local advisor tmp
    advisor="$(advisor_for "$1")"
    [[ -n "$advisor" && -f "$ADVISOR_SETTINGS" ]] || return 0
    tmp="${ADVISOR_SETTINGS}.tmp"
    # Non-fatal, but never silent: a skipped write leaves whatever advisor the
    # settings already name, which may be a smaller model than this session's.
    jq --arg a "$advisor" '.advisorModel = $a' "$ADVISOR_SETTINGS" > "$tmp" \
        && mv "$tmp" "$ADVISOR_SETTINGS" || {
        rm -f "$tmp"
        echo "Warning: could not set advisorModel=${advisor} in ${ADVISOR_SETTINGS}; the session keeps its existing advisor" >&2
    }
}

# The remembered harness, passed in by connect_sandbox() out of the host's
# manifest.json — the only store. It lives on the host, so it survives
# --recreate (which deletes the remote sandbox, never ~/sandboxes/<name>) and
# host tooling reads it without coming in here. A sandbox cannot write the
# manifest back — gotcha 6 — so a pick made at the prompt below applies to this
# launch only; `--harness` changes the memory.
HARNESS_DEFAULT="${HARNESS_DEFAULT:-}"
valid_harness() { [[ "$1" == claude || "$1" == codex || "$1" == opencode ]]; }
valid_harness "$HARNESS_DEFAULT" || HARNESS_DEFAULT=""

# Used when nothing is running and nothing is remembered, regardless of profile.
HARNESS_FALLBACK=claude

# What to offer when nothing was named on the command line. In precedence:
#
# 1. A live dtach socket. Reattaching to the session already running is the
#    intent nearly every time, and it is the only signal here that reflects
#    what this sandbox is doing right now. More than one live socket is not a
#    signal — several agents are up and none is the better guess — so it falls
#    through.
# 2. Whatever was launched here last.
# 3. HARNESS_FALLBACK.
#
# The profile never decides. It says which credentials and which network policy
# a sandbox got; `work` carries both Anthropic and OpenAI egress and runs
# either, so it has no opinion to offer — it used to answer "codex", which
# predated Claude reaching a provider from in here. The harness is a choice,
# not a consequence of the profile (gotcha 19).
#
# Emits "<harness> <reason>" from ONE set of branches. Recomputing the reason
# separately drifts from the chooser — it reports a value the chooser rejected.
default_harness() {
    local live=() h
    for h in claude codex opencode; do
        [[ -S "$(socket_for "$h")" ]] && live+=("$h")
    done
    if [[ ${#live[@]} -eq 1 ]]; then
        echo "${live[0]} session running"
    elif [[ -n "$HARNESS_DEFAULT" ]]; then
        echo "$HARNESS_DEFAULT remembered"
    else
        echo "$HARNESS_FALLBACK default"
    fi
}

# $1 is the `--harness` value forwarded as argv by sandbox.sh. Naming one is a
# decision already made, so it skips the prompt outright.
HARNESS="${1:-}"
if [[ -z "$HARNESS" ]]; then
    read -r default default_reason < <(default_harness)
    answer=""
    read -t "$HARNESS_PROMPT_TIMEOUT" -erp \
        "Harness [${default} - ${default_reason}] ${HARNESS_PROMPT_TIMEOUT}s: " \
        -i "$default" answer || true
    HARNESS="${answer:-$default}"
    echo ""
fi
case "$HARNESS" in
    claude|codex|opencode) ;;
    *) echo "Unknown harness '${HARNESS}' (expected claude, codex, or opencode)" >&2; exit 1 ;;
esac

# One socket per harness, so several agents can be live in the same sandbox
# and each --connect reattaches to its own. Claude keeps the original path: a
# session running when this landed stays reachable.
SOCKET="$(socket_for "$HARNESS")"

# The system prompt upload_static() ships lands at /sandbox/source/CLAUDE.md,
# which neither Codex nor OpenCode reads. Each harness's global AGENTS.md is
# loaded unconditionally, whatever the cwd, so one symlink is the whole
# mechanism — nothing to add to the upload, and no second copy to drift.
# Relinked on every launch because the target is rewritten by every
# `sandbox.sh --refresh`. Keyed on the harness, not the profile: any profile
# can run any harness.
if [[ -f /sandbox/source/CLAUDE.md ]]; then
    case "$HARNESS" in
        codex)
            mkdir -p /sandbox/.codex
            ln -sfn /sandbox/source/CLAUDE.md /sandbox/.codex/AGENTS.md
            ;;
        opencode)
            mkdir -p /sandbox/.config/opencode
            ln -sfn /sandbox/source/CLAUDE.md /sandbox/.config/opencode/AGENTS.md
            ;;
    esac
fi

# Default command reflects current state
if [[ -S "$SOCKET" ]]; then
    cmd="dtach -a $SOCKET"
elif [[ "$HARNESS" == "codex" ]]; then
    # The bypass flags are not added here: bin/codex is the sandbox-owned shim
    # and forces both for every launch, bare `codex` included. No --model:
    # unlike the Anthropic profiles there is nothing to correct for.
    #
    # `resume` unconditionally, with no check for existing sessions. Its picker
    # opens a new session as easily as it resumes one and works fine when there
    # are none, so branching on `-d /sandbox/.codex/sessions` bought nothing.
    cmd="dtach -c $SOCKET codex resume"
elif [[ "$HARNESS" == "opencode" ]]; then
    # --auto is not added here: bin/opencode is the sandbox-owned shim and
    # forces it for every launch, bare `opencode` included.
    #
    # No --continue: its behavior with no resumable session in a fresh database
    # is unverified, so the default launch is left to the TUI, which can resume
    # a session without the flag.
    cmd="dtach -c $SOCKET opencode"
else
    claude_cmd="claude"
    # $SANDBOX_PROFILE comes from /sandbox/.env, written and uploaded on the
    # create path itself. manifest.json was the old source and lost this race:
    # on a first create it reached the sandbox after the wrapper had already
    # started, so a personal sandbox silently came up on the default model.
    # An alias, not a full id: the CLI resolves it to its latest opus, so the
    # pin moves with the CLI version instead of going stale on a release.
    case "${SANDBOX_PROFILE:-}" in
        personal|home) claude_cmd="$claude_cmd --model opus[1m]" ;;
    esac
    # --dangerously-skip-permissions is not added here: bin/claude is the
    # sandbox-owned shim and forces it for every launch, including a bare
    # `claude` typed in a shell. One place, no duplicate flag.
    if [[ -d /sandbox/.claude/projects ]]; then
        claude_cmd="$claude_cmd -c"
    fi
    cmd="dtach -c $SOCKET $claude_cmd"
fi

echo "Edit command below (empty = bash shell, Ctrl+C = abort):"
read -erp "> " -i "$cmd" user_cmd

if [[ -z "$user_cmd" ]]; then
    exec bash
fi

if [[ "$HARNESS" == "codex" ]]; then
    CODEX_ERROR_LOG="$(mktemp)"
    export CODEX_ERROR_LOG
    trap 'rm -f "$CODEX_ERROR_LOG"' EXIT
fi

# After the prompt, not before: the model that counts is the one in the command
# about to run, including a --model the user just typed over the default.
apply_advisor "$user_cmd"

$user_cmd
status=$?
if [[ "$HARNESS" == codex && $status -ne 0 ]] \
    && grep -Fq 'refresh token was revoked' "$CODEX_ERROR_LOG"; then
    cat "$CODEX_ERROR_LOG" >&2
    echo "Sign in again on the host, then run sandbox.sh --refresh." >&2
fi
exit "$status"
