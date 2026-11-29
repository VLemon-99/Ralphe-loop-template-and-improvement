# Shared rule: which files a loop round may not change.
# Used by the edit guard (ralph/hooks/guard-edits.sh, blocks edits as they
# happen) and by ralph/ralph.sh (double-checks every round's commits).

# ralph_protected_reason <path relative to the project> <own task name>
# Prints why a loop round may not change this path; prints nothing if allowed.
# <own task name> is the task file's name without ".json" (e.g. F1-csv-upload);
# if empty, any task file and progress log is allowed.
ralph_protected_reason() {
  local p="${1#./}" own="${2:-}" base
  case "$p" in
    /* | .. | ../* | */.. | */../*)
      echo "it is outside the project folder"; return ;;
  esac
  case "$p" in
    .env.example | */.env.example) ;;
    .env | .env.* | */.env | */.env.*)
      echo "it is a secrets file" ;;
    CLAUDE.md | PLAN.md | docs/*)
      echo "planning documents are only changed in interactive sessions" ;;
    .claude/* | .git/*)
      echo "it holds the agent's own settings and safety rules" ;;
    ralph/ralph.sh | ralph/away.sh | ralph/lib.sh | ralph/harness.conf | ralph/queue.txt | ralph/PROMPT_* | ralph/hooks/* | ralph/tests/* | ralph/reports/*)
      echo "it is part of the loop harness" ;;
    ralph/tasks/* | ralph/progress/*)
      base="${p##*/}"; base="${base%.*}"
      if [[ -n "$own" && "$base" != "$own" ]]; then
        echo "it belongs to another feature (this loop's task is '$own')"
      fi ;;
  esac
}
