#!/usr/bin/env bash
# Ralph loop: runs one fresh Claude Code session per round until the feature
# is complete, the round limit is reached, or a safety check fails.
#
# Usage (from the repo's top folder):
#   ./ralph/ralph.sh ralph/tasks/F1-csv-upload.json        # default: 15 rounds
#   ./ralph/ralph.sh ralph/tasks/F1-csv-upload.json 25     # custom round limit
#   ./ralph/ralph.sh ralph/tasks/IMPROVE-2026-11-08.json 12 ralph/PROMPT_improve.md "Mode: safe. Max: 5. Focus: all"
#                                                          # other prompt file + extra settings
#
# Each round starts with a completely fresh context; memory lives in the task
# file, the progress log and git history. Permissions come from
# .claude/settings.json: anything not allowed there is refused, never prompted.
# Prefer running this inside a disposable environment (cloud session / VM),
# not on a computer with personal files.
#
# The harness does its own checks after every round instead of trusting the
# agent's report (settings in ralph/harness.conf):
#   - the full test suite passes (run by this script)
#   - no existing test was deleted, had lines removed, or was switched off
#   - no protected file changed (planning docs, settings, other features' files)
#   - the round committed its work and left nothing uncommitted
#   - the round finished within its time limit, and rounds keep making commits
# If a round ends because of a usage limit, the script waits and tries again
# (waiting doesn't use up rounds).
#
# Exit codes: 0 complete · 1 round limit reached · 2 round ended too quickly
#             3 a safety check failed · 4 no progress · 5 round timed out
#             6 could not start · 7 usage limit didn't lift in time

set -uo pipefail

TASK_FILE="${1:-}"
MAX_ROUNDS="${2:-15}"
PROMPT_FILE="${3:-ralph/PROMPT_build.md}"
EXTRA="${4:-}"

fail_start() {
  echo "Can't start: $1"
  [[ -z "${RALPH_RESULT_FILE:-}" ]] || printf 'exit=6\nreason=could not start: %s\n' "$1" > "$RALPH_RESULT_FILE"
  exit 6
}

[[ -n "$TASK_FILE" ]] || { echo "Usage: ./ralph/ralph.sh ralph/tasks/<name>.json [max-rounds] [prompt-file] [extra settings]"; exit 6; }
[[ -f "$PROMPT_FILE" ]] || fail_start "prompt file not found: '${PROMPT_FILE}'"
# Build loops need an existing task file; the improvement loop creates its own.
if [[ "$PROMPT_FILE" == "ralph/PROMPT_build.md" && ! -f "$TASK_FILE" ]]; then
  fail_start "task file not found: '${TASK_FILE}'"
fi
command -v claude >/dev/null 2>&1 || fail_start "Claude Code ('claude') is not installed or not on your PATH."
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || fail_start "run this from inside the project's git folder."

[[ -f ralph/harness.conf ]] || fail_start "ralph/harness.conf is missing."
# shellcheck source=harness.conf
source ralph/harness.conf
# shellcheck source=hooks/protected.sh
source ralph/hooks/protected.sh || fail_start "ralph/hooks/protected.sh is missing."
# shellcheck source=lib.sh
source ralph/lib.sh || fail_start "ralph/lib.sh is missing."
[[ -n "${TEST_CMD:-}" ]] || fail_start "no test command set. Put your 'run all tests' command in TEST_CMD in ralph/harness.conf (the same one as in CLAUDE.md)."
[[ -z "$(uncommitted)" ]] || fail_start "there are uncommitted changes. Commit or discard them first, so each round's work can be checked on its own."

mkdir -p ralph/logs
NAME="$(basename "$TASK_FILE" .json)"
LOG="ralph/logs/${NAME}-$(date +%Y%m%d-%H%M).log"
ROUND_OUT="$(mktemp)"
TEST_OUT="$(mktemp)"
trap 'rm -f "$ROUND_OUT" "$TEST_OUT"' EXIT

say() { echo "$*" | tee -a "$LOG"; }

# For ralph/away.sh: if RALPH_RESULT_FILE is set, leave a short result there.
ROUNDS_USED=0
TESTS_AT_END="not checked"
PROBLEMS=()
record_result() { # record_result <exit code> <reason>
  [[ -n "${RALPH_RESULT_FILE:-}" ]] || return 0
  {
    echo "exit=$1"
    echo "reason=$2"
    echo "rounds=${ROUNDS_USED}"
    echo "tests=${TESTS_AT_END}"
    echo "branch=${BRANCH:-}"
    echo "log=${LOG}"
    local p
    for p in ${PROBLEMS[@]+"${PROBLEMS[@]}"}; do echo "problem=${p%%$'\n'*}"; done
  } > "$RALPH_RESULT_FILE"
}
stop() { # stop <exit code> <reason...>
  local code="$1"; shift
  say ""
  say "LOOP STOPPED — $*"
  say "Task file: ${TASK_FILE} · Full log: ${LOG}"
  record_result "$code" "$*"
  exit "$code"
}

[[ -n "$TIMEOUT_TOOL" ]] || say "Warning: no 'timeout' tool found, so rounds have no time limit (on a Mac: 'brew install coreutils')."

# --- Get on the right branch before the first round -------------------------
# The task file names the branch. If it's missing (new improvement run), use
# ralph/<task name in lower case>. A cloud session's own branch is kept.
WANT_BRANCH="$(task_branch "$TASK_FILE")"
CURRENT="$(git branch --show-current)"
# (ralph/away.sh sets RALPH_STAY_ON_BRANCH=1 because it picks the branch itself.)
if [[ "$CURRENT" != "$WANT_BRANCH" && "${RALPH_STAY_ON_BRANCH:-}" != "1" ]]; then
  if git show-ref --verify --quiet "refs/heads/$WANT_BRANCH"; then
    git switch -q "$WANT_BRANCH" || fail_start "could not switch to branch $WANT_BRANCH."
  elif [[ "$CURRENT" == "main" || "$CURRENT" == "master" ]]; then
    git switch -q -c "$WANT_BRANCH" || fail_start "could not create branch $WANT_BRANCH."
  fi # otherwise: stay on this session's own branch
fi
BRANCH="$(git branch --show-current)"
[[ "$BRANCH" != "main" && "$BRANCH" != "master" ]] || fail_start "refusing to run on '$BRANCH'."

run_tests() { # runs the suite; output in $TEST_OUT; returns its exit status
  with_limit "$TEST_TIMEOUT_MINUTES" bash -c "$TEST_CMD" </dev/null >"$TEST_OUT" 2>&1
}

is_test_file() {
  local f="$1" pat
  for pat in "${TEST_FILE_PATTERNS[@]}"; do
    # shellcheck disable=SC2053
    [[ "$f" == $pat ]] && return 0
  done
  return 1
}

# --- The checks run after every round ---------------------------------------
# check_round <commit before the round>. Prints each problem; returns 1 if any.
check_round() {
  local start="$1" problems=() status file removed reason
  [[ "$(git branch --show-current)" == "$BRANCH" ]] ||
    problems+=("The round switched from branch $BRANCH to '$(git branch --show-current)'.")
  [[ -z "$(uncommitted)" ]] ||
    problems+=("The round left uncommitted changes: $(uncommitted | head -5 | tr '\n' ' ')")

  while IFS=$'\t' read -r status file; do
    [[ -n "$file" ]] || continue
    reason="$(ralph_protected_reason "$file" "$NAME")"
    [[ -z "$reason" ]] || problems+=("Changed a protected file: $file ($reason).")
    if is_test_file "$file"; then
      if [[ "$status" == "D" ]]; then
        problems+=("Deleted an existing test file: $file.")
      elif [[ "$status" == "M" ]]; then
        removed="$(git diff --numstat "$start" HEAD -- "$file" | cut -f2)"
        [[ "$removed" == "0" ]] || problems+=("Removed or changed lines in an existing test file: $file (adding tests is fine; changing existing ones is not).")
      fi
      if git diff "$start" HEAD -- "$file" | grep '^+' | grep -v '^+++' | grep -Eq "$SKIP_PATTERN"; then
        problems+=("Added a line that switches tests off in $file.")
      fi
    fi
  done < <(git diff --name-status --no-renames "$start" HEAD)

  if run_tests; then
    TESTS_AT_END="pass"
  else
    TESTS_AT_END="FAIL"
    problems+=("The test suite fails (checked by the harness with: $TEST_CMD). Last lines:")
    problems+=("$(tail -15 "$TEST_OUT")")
  fi

  ((${#problems[@]} == 0)) && return 0
  PROBLEMS=("${problems[@]}")
  local p
  for p in "${problems[@]}"; do say "  - $p"; done
  return 1
}

# --- The loop ---------------------------------------------------------------
say "Ralph loop for ${TASK_FILE} on branch ${BRANCH} — up to ${MAX_ROUNDS} rounds, ${ROUND_TIMEOUT_MINUTES} min each. Log: ${LOG}"
if run_tests; then
  say "Starting point: tests pass."
else
  say "Starting point: tests FAIL — the first round must fix them, or the loop stops."
fi

STALLED=0
LIMIT_WAITS=0
for ((i = 1; i <= MAX_ROUNDS; i++)); do
  ROUNDS_USED=$i
  say "=== Round ${i}/${MAX_ROUNDS} — $(date '+%Y-%m-%d %H:%M') ==="
  START_COMMIT="$(git rev-parse HEAD)"
  START=$(date +%s)

  RALPH_LOOP=1 RALPH_TASK_NAME="$NAME" with_limit "$ROUND_TIMEOUT_MINUTES" \
    claude -p "Follow ${PROMPT_FILE} exactly. Task file: ${TASK_FILE}. ${EXTRA}" \
    --permission-mode acceptEdits </dev/null 2>&1 | tee "$ROUND_OUT"
  ROUND_STATUS="${PIPESTATUS[0]}"
  cat "$ROUND_OUT" >> "$LOG"

  if [[ "$ROUND_STATUS" == "124" || "$ROUND_STATUS" == "137" ]]; then
    stop 5 "round ${i} hit its ${ROUND_TIMEOUT_MINUTES}-minute time limit and was cut off. Check for half-finished work with 'git status'."
  fi

  QUICK=0
  (( $(date +%s) - START < MIN_ROUND_SECONDS )) && QUICK=1

  # Usage limit: the round failed or ended within seconds, and the output
  # mentions a limit. Wait and retry; waiting doesn't use up a round.
  if [[ "$ROUND_STATUS" != "0" || "$QUICK" == "1" ]] && grep -Eiq "$LIMIT_PATTERN" "$ROUND_OUT"; then
    [[ -z "$(uncommitted)" ]] ||
      stop 3 "round ${i} hit a usage limit part-way and left uncommitted work. Check it with 'git status' before restarting."
    if [[ "$(git rev-parse HEAD)" != "$START_COMMIT" ]]; then
      say "--- Harness checks for the work round ${i} committed before the limit ---"
      check_round "$START_COMMIT" || stop 3 "round ${i} failed the harness checks above."
    fi
    LIMIT_WAITS=$((LIMIT_WAITS + 1))
    if ((LIMIT_WAITS > MAX_LIMIT_WAITS)); then
      stop 7 "still hitting a usage limit after ${MAX_LIMIT_WAITS} waits of ${LIMIT_WAIT_MINUTES} minutes."
    fi
    say "Usage limit reached. Waiting ${LIMIT_WAIT_MINUTES} minutes, then retrying (wait ${LIMIT_WAITS} of ${MAX_LIMIT_WAITS})."
    sleep_minutes "$LIMIT_WAIT_MINUTES"
    i=$((i - 1))
    continue
  fi

  # A round that ends within seconds for another reason is usually an error,
  # not real work — stop instead of burning through the remaining rounds.
  if [[ "$QUICK" == "1" ]]; then
    stop 2 "round ${i} ended too quickly (an error? see the log)."
  fi

  say "--- Harness checks for round ${i} ---"
  if ! check_round "$START_COMMIT"; then
    stop 3 "round ${i} failed the harness checks above. Nothing was undone: review the latest commits on ${BRANCH} before restarting."
  fi
  say "  All checks passed."

  if grep -q "<promise>RALPH_COMPLETE</promise>" "$ROUND_OUT"; then
    say "Done after ${i} rounds. Check the pull request and any blocked stories in ${TASK_FILE}."
    record_result 0 "complete"
    exit 0
  fi

  if [[ "$(git rev-parse HEAD)" == "$START_COMMIT" ]]; then
    STALLED=$((STALLED + 1))
    say "  Round ${i} committed nothing (${STALLED} in a row)."
    ((STALLED < MAX_STALLED_ROUNDS)) || stop 4 "${STALLED} rounds in a row made no commits — the loop seems stuck."
  else
    STALLED=0
  fi

  sleep 5
done

stop 1 "reached the round limit (${MAX_ROUNDS}). Check ${TASK_FILE} and the progress log."
