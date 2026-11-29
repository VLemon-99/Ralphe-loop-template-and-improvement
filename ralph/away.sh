#!/usr/bin/env bash
# Away mode: works through a queue of features while you're away, then leaves
# you one short report of what got done and what needs you.
#
# Usage (from the repo's top folder):
#   ./ralph/away.sh                     # uses ralph/queue.txt
#   ./ralph/away.sh my-queue.txt        # another queue file
#
# For each line of the queue, in order:
#   1. Checks the feature's dependencies (dependsOnFeatures) are finished;
#      skips it, with the reason, if not.
#   2. Runs its Ralph loop (ralph/ralph.sh, with all its checks).
#   3. Has a fresh, read-only reviewer session check the result
#      (ralph/PROMPT_review.md).
# Then writes the report to ralph/reports/ (newest copy: ralph/reports/LATEST.md).
#
# Branches: started from main, each feature gets its own branch from main, or
# from an unfinished-but-complete feature it depends on (the report says so).
# Started on any other branch (e.g. a cloud session's own branch), all features
# are built one after another on that branch.
#
# Needs 'jq'. Settings in ralph/harness.conf.

set -uo pipefail

QUEUE="${1:-ralph/queue.txt}"

die() { echo "Can't start: $1"; exit 6; }
[[ -f "$QUEUE" ]] || die "queue file not found: '$QUEUE'."
[[ -f ralph/harness.conf && -f ralph/lib.sh ]] || die "run this from the project's top folder."
command -v jq >/dev/null 2>&1 || die "'jq' is needed (Mac: 'brew install jq'; Linux: 'apt install jq')."
command -v claude >/dev/null 2>&1 || die "Claude Code ('claude') is not installed or not on your PATH."
# shellcheck source=harness.conf
source ralph/harness.conf
# shellcheck source=lib.sh
source ralph/lib.sh
[[ -z "$(uncommitted)" ]] || die "there are uncommitted changes. Commit or discard them first."

START_BRANCH="$(git branch --show-current)"
case "$START_BRANCH" in
  main | master) MODE="branches"; MAIN="$START_BRANCH" ;;
  *) MODE="stacked"; MAIN="" ;;
esac

STAMP="$(date +%Y%m%d-%H%M)"
mkdir -p ralph/reports ralph/logs
REPORT="ralph/reports/${STAMP}-away-report.md"
BODY="$(mktemp)"; NEEDS="$(mktemp)"; RESULT="$(mktemp)"
STARTED="$(date '+%Y-%m-%d %H:%M')"

write_report() {
  {
    echo "# Away report — ${STARTED} to $(date '+%Y-%m-%d %H:%M')"
    echo ""
    if [[ "$MODE" == "branches" ]]; then
      echo "Each feature was built on its own branch, starting from \`${MAIN}\`."
    else
      echo "All features were built one after another on branch \`${START_BRANCH}\`."
    fi
    echo ""
    echo "## Needs you"
    if [[ -s "$NEEDS" ]]; then cat "$NEEDS"; else echo "- Nothing — just review and merge the pull requests."; fi
    echo ""
    cat "$BODY"
  } > "$REPORT"
  cp "$REPORT" ralph/reports/LATEST.md
  rm -f "$BODY" "$NEEDS" "$RESULT"
  [[ "$MODE" == "branches" && -z "$(uncommitted)" ]] && git switch -q "$START_BRANCH" 2>/dev/null
  echo ""
  echo "Report: ${REPORT} (also ralph/reports/LATEST.md)"
}
trap write_report EXIT

section() { echo "$*" >> "$BODY"; }
needs() { echo "- $*" >> "$NEEDS"; }
result_field() { sed -n "s/^$1=//p" "$RESULT" | head -1; }

# feature_file <feature id>: the task file whose "feature" is that id.
feature_file() {
  local f
  for f in ralph/tasks/*.json; do
    [[ "$f" == */EXAMPLE.json ]] && continue
    [[ "$(jq -r '.feature // empty' "$f" 2>/dev/null)" == "$1" ]] && { echo "$f"; return; }
  done
}
# todo_count <json text on stdin>
todo_count() { jq '[.stories[]? | select(.status == "todo")] | length' 2>/dev/null || echo "?"; }

# choose_base <task file>: prints the branch to start from, or "SKIP:<reason>".
# Run while on MAIN (branches mode) or the working branch (stacked mode).
choose_base() {
  local task="$1" dep depfile depbranch stack="" deps
  [[ -f "$task" ]] || { echo "${MAIN:-$START_BRANCH}"; return; }
  deps="$(jq -r '.dependsOnFeatures[]? // empty' "$task" 2>/dev/null)"
  for dep in $deps; do
    depfile="$(feature_file "$dep")"
    [[ -n "$depfile" ]] || continue                         # never planned (e.g. F0): assume done
    [[ "$(todo_count < "$depfile")" == "0" ]] && continue   # finished on this branch
    if [[ "$MODE" == "stacked" ]]; then
      echo "SKIP:it depends on ${dep}, which isn't finished yet"; return
    fi
    depbranch="$(task_branch "$depfile")"
    if git show-ref --verify --quiet "refs/heads/$depbranch" &&
      [[ "$(git show "$depbranch:$depfile" 2>/dev/null | todo_count)" == "0" ]]; then
      [[ -z "$stack" ]] || { echo "SKIP:it depends on several unmerged features (${stack}, ${depbranch}) — merge them first"; return; }
      stack="$depbranch"
    else
      echo "SKIP:it depends on ${dep}, which isn't finished yet"; return
    fi
  done
  echo "${stack:-${MAIN:-$START_BRANCH}}"
}

# story_summary <task file>: one line of story counts, plus blocked stories to NEEDS.
story_summary() {
  local task="$1" label="$2"
  [[ -f "$task" ]] || { section "- Stories: (task file not found)"; return; }
  section "- Stories: $(jq -r '[.stories[]?.status] | group_by(.) | map("\(length) \(.[0])") | join(", ") | if . == "" then "none" else . end' "$task")"
  local blocked
  blocked="$(jq -r '.stories[]? | select(.status == "blocked") | "\(.id) — \(.title): \(.notes)"' "$task")"
  if [[ -n "$blocked" ]]; then
    section "- Blocked stories (need a decision from you):"
    while IFS= read -r b; do section "  - $b"; needs "${label}: blocked story ${b}"; done <<< "$blocked"
  fi
  local proposals
  proposals="$(jq -r '.stories[]? | select(.status == "proposed") | .id' "$task" | wc -l | tr -d ' ')"
  [[ "$proposals" == "0" ]] || section "- Improvement ideas still waiting for review: ${proposals}"
}

review() { # review <task file> <branch> <base> <label>
  local task="$1" branch="$2" base="$3" label="$4" out verdict status
  out="ralph/reports/${STAMP}-$(basename "$task" .json)-review.md"
  echo "--- Reviewing ${label} (fresh, read-only session) ---"
  RALPH_LOOP=1 RALPH_TASK_NAME="$(basename "$task" .json)" with_limit "$REVIEW_TIMEOUT_MINUTES" \
    claude -p "Follow ralph/PROMPT_review.md exactly. Task file: ${task}. Review branch ${branch} compared with ${base}." \
    --disallowedTools "Edit,Write,MultiEdit,NotebookEdit,Bash(git commit:*),Bash(git push:*),Bash(git checkout:*),Bash(git switch:*),Bash(git restore:*),Bash(git add:*)" \
    </dev/null > "$out" 2>&1
  status=$?
  verdict="$(grep -m1 -E '^\**VERDICT:' "$out" | sed -E 's/^\**VERDICT:\**[[:space:]]*//')"
  if [[ "$status" != "0" || -z "$verdict" ]]; then
    if grep -Eiq "$LIMIT_PATTERN" "$out"; then verdict="not done — usage limit reached"
    else verdict="not done — the review session failed"; fi
    needs "${label}: the automatic review didn't finish — review the pull request yourself (prompt 5 in docs/PROMPTS.md)."
  elif ! echo "$verdict" | grep -Eiq '^merge[[:space:]]*$|^merge[^a-z]*$'; then
    needs "${label}: reviewer says **${verdict}** — read ${out}."
  fi
  section "- Review: **${verdict}** — full review: \`${out}\`"
  # The reviewer must not change anything; if it did, stop here.
  [[ -z "$(uncommitted)" ]] || { section "- WARNING: the review session left uncommitted changes."; return 1; }
  return 0
}

echo "Away mode: ${QUEUE} — mode: ${MODE}. Report will be in ralph/reports/."

while IFS= read -r -u 3 line || [[ -n "$line" ]]; do
  line="${line%%#*}"
  read -r task rounds prompt extra <<< "$line"
  [[ -n "${task:-}" ]] || continue
  rounds="${rounds:-15}"; prompt="${prompt:-ralph/PROMPT_build.md}"; extra="${extra:-}"
  name="$(basename "$task" .json)"
  label="$name"
  [[ -f "$task" ]] && label="$(jq -r '"\(.feature // "") \(.name // "")" | ltrimstr(" ")' "$task") (${name})"

  echo ""; echo "######## ${label} ########"
  section ""; section "## ${label}"

  [[ "$MODE" == "branches" ]] && git switch -q "$MAIN"
  base="$(choose_base "$task")"
  if [[ "$base" == SKIP:* ]]; then
    section "- Skipped: ${base#SKIP:}."
    needs "${label}: skipped because ${base#SKIP:}."
    echo "Skipped: ${base#SKIP:}."
    continue
  fi

  branch="$START_BRANCH"
  if [[ "$MODE" == "branches" ]]; then
    branch="$(task_branch "$task")"
    if git show-ref --verify --quiet "refs/heads/$branch"; then
      git switch -q "$branch" || { section "- Could not switch to branch ${branch}."; needs "${label}: could not switch to branch ${branch}."; continue; }
      section "- Branch: \`${branch}\` (already existed — continued from where it was)"
    else
      git switch -q -c "$branch" "$base" || { section "- Could not create branch ${branch}."; needs "${label}: could not create branch ${branch}."; continue; }
      section "- Branch: \`${branch}\`, started from \`${base}\`"
      [[ "$base" == "$MAIN" ]] || needs "${label}: built on top of unmerged \`${base}\` — merge that pull request first."
    fi
  fi
  head_before="$(git rev-parse HEAD)"

  : > "$RESULT"
  RALPH_RESULT_FILE="$RESULT" RALPH_STAY_ON_BRANCH=1 bash ralph/ralph.sh "$task" "$rounds" "$prompt" "$extra" </dev/null
  code=$?
  reason="$(result_field reason)"; [[ -n "$reason" ]] || reason="ended with code ${code}"
  case "$code" in
    0) section "- Result: ✅ complete after $(result_field rounds) rounds · tests at the end: $(result_field tests)" ;;
    *) section "- Result: ⚠️ stopped — ${reason}"
       needs "${label}: loop stopped — ${reason}"
       while IFS= read -r p; do [[ -n "$p" ]] && section "  - ${p}"; done < <(sed -n 's/^problem=//p' "$RESULT") ;;
  esac
  log="$(result_field log)"; [[ -n "$log" ]] && section "- Log: \`${log}\`"
  story_summary "$task" "$label"

  # Review whatever was built and passed the checks.
  if [[ "$code" =~ ^(0|1|4)$ && "$(git rev-parse HEAD)" != "$head_before" ]]; then
    review "$task" "$branch" "${base}" "$label" || { needs "Away mode stopped early: a review session changed files."; break; }
  fi

  # Decide whether it's safe to carry on with the next feature.
  if [[ -n "$(uncommitted)" ]]; then
    needs "Away mode stopped early: ${label} left uncommitted changes on \`${branch}\`."
    break
  fi
  if [[ "$MODE" == "stacked" && ! "$code" =~ ^(0|1|4)$ ]]; then
    needs "Away mode stopped early: every feature shares one branch, so nothing more was built after ${label} stopped."
    break
  fi
done 3< "$QUEUE"
