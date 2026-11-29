# Shared helpers for ralph/ralph.sh and ralph/away.sh (not run on its own).

# Uncommitted changes, ignoring the harness's own log and report folders.
uncommitted() { git status --porcelain -- . ':(exclude)ralph/logs' ':(exclude)ralph/reports'; }

# Time limits: uses 'timeout' (Linux) or 'gtimeout' (Mac with coreutils).
TIMEOUT_TOOL=""
for _t in timeout gtimeout; do command -v "$_t" >/dev/null 2>&1 && { TIMEOUT_TOOL="$_t"; break; }; done
with_limit() { # with_limit <minutes> <command...>
  local minutes="$1"; shift
  if [[ -n "$TIMEOUT_TOOL" ]]; then "$TIMEOUT_TOOL" --kill-after=60 "${minutes}m" "$@"; else "$@"; fi
}

sleep_minutes() { sleep "$(awk -v m="$1" 'BEGIN { print m * 60 }')"; }

# task_branch <task file>: the "branch" named in a task file, or
# ralph/<task name in lower case> if the file doesn't exist or names none.
task_branch() {
  local file="$1" name branch=""
  name="$(basename "$file" .json)"
  if [[ -f "$file" ]]; then
    if command -v jq >/dev/null 2>&1; then
      branch="$(jq -r '.branch // empty' "$file" 2>/dev/null)"
    else
      branch="$(sed -n 's/^[[:space:]]*"branch"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$file" | head -1)"
    fi
  fi
  [[ -n "$branch" ]] || branch="ralph/$(echo "$name" | tr '[:upper:]' '[:lower:]')"
  echo "$branch"
}
