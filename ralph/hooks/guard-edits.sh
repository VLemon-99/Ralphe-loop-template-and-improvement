#!/usr/bin/env bash
# Edit guard (a Claude Code "PreToolUse" hook, switched on in .claude/settings.json).
# Runs before every file edit. During a loop round it refuses edits to files the
# round may not touch (see ralph/hooks/protected.sh). In normal interactive
# sessions it does nothing.
#
# A loop round is recognised by RALPH_LOOP=1 (set by ralph/ralph.sh) or by the
# ralph-loop plugin's state file .claude/ralph-loop.local.md.

set -uo pipefail

PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
PLUGIN_STATE="$PROJECT_DIR/.claude/ralph-loop.local.md"

if [[ "${RALPH_LOOP:-}" != "1" && ! -f "$PLUGIN_STATE" ]]; then
  exit 0 # not a loop round
fi

block() {
  echo "Blocked by the Ralph loop harness: $1" >&2
  echo "Loop rounds may not change this file. If the story truly needs it, mark the story blocked and explain why in its notes." >&2
  exit 2
}

INPUT="$(cat)"
if command -v jq >/dev/null 2>&1; then
  FILE="$(printf '%s' "$INPUT" | jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' 2>/dev/null)" ||
    block "could not read the edit request"
elif command -v python3 >/dev/null 2>&1; then
  FILE="$(printf '%s' "$INPUT" | python3 -c 'import json,sys; t=json.load(sys.stdin).get("tool_input",{}); print(t.get("file_path") or t.get("notebook_path") or "")' 2>/dev/null)" ||
    block "could not read the edit request"
else
  block "neither 'jq' nor 'python3' is installed, so edits can't be checked (install one of them)"
fi
[[ -n "$FILE" ]] || exit 0

# Turn an absolute path into one relative to the project folder.
REL="$FILE"
if [[ "$FILE" == /* ]]; then
  REL=""
  for root in "$PROJECT_DIR" "$(cd "$PROJECT_DIR" 2>/dev/null && pwd -P)"; do
    if [[ -n "$root" && "$FILE" == "$root/"* ]]; then
      REL="${FILE#"$root"/}"
      break
    fi
  done
  [[ -n "$REL" ]] || block "$FILE — it is outside the project folder"
fi

# Which task this loop is working on (to allow only its own task file and log).
OWN="${RALPH_TASK_NAME:-}"
if [[ -z "$OWN" && -f "$PLUGIN_STATE" ]]; then
  OWN="$(grep -oE 'ralph/tasks/[A-Za-z0-9._-]+\.json' "$PLUGIN_STATE" | head -1)"
  OWN="${OWN##*/}"; OWN="${OWN%.json}"
fi

# shellcheck source=protected.sh
source "$PROJECT_DIR/ralph/hooks/protected.sh"
REASON="$(ralph_protected_reason "$REL" "$OWN")"
[[ -z "$REASON" ]] || block "$REL — $REASON"
exit 0
