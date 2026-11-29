#!/usr/bin/env bash
# Self-test for the loop harness. Builds throwaway projects in a temp folder,
# replaces Claude with a fake that acts out a scenario (good round, weakened
# test, protected file, hang, usage limit, ...) and checks that ralph.sh and
# away.sh react correctly. Also checks the edit guard hook directly.
# Touches nothing in your project.
#
# Run from the repo's top folder:   bash ralph/tests/test-harness.sh

set -uo pipefail

HERE="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
[[ -n "$WORK" && -d "$WORK" ]] || { echo "Could not make a temp folder."; exit 1; }
trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { echo "  ok   — $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL — $1"; FAIL=$((FAIL + 1)); }
command -v jq >/dev/null 2>&1 || { echo "These tests need 'jq'."; exit 1; }

# --- A fake 'claude' that acts out a scenario --------------------------------
# Scenario: $FAKE_SCENARIO, or per task via FAKE_PLAN="F1-demo=stall F2-next=finish".
# When asked to review, it answers with $FAKE_VERDICT.
mkdir -p "$WORK/bin"
export FAKE_STATE="$WORK"
cat > "$WORK/bin/claude" <<'FAKE'
#!/usr/bin/env bash
PROMPT="$2"
TASK="$(echo "$PROMPT" | grep -oE 'ralph/tasks/[A-Za-z0-9._-]+\.json' | head -1)"
NAME="$(basename "$TASK" .json)"
if [[ "$PROMPT" == *PROMPT_review.md* ]]; then
  echo "${FAKE_VERDICT:-VERDICT: merge}"; echo "Summary: looks fine."; exit 0
fi
SCEN="${FAKE_SCENARIO:-}"
for pair in ${FAKE_PLAN:-}; do [[ "${pair%%=*}" == "$NAME" ]] && SCEN="${pair#*=}"; done
commit() { git add -A && git commit -qm "$1"; }
set_stories() { # set_stories <status> [notes] — "builds" the feature
  jq --arg s "$1" --arg n "${2:-}" '.stories |= map(.status = $s | .notes = $n)' "$TASK" > "$TASK.new" && mv "$TASK.new" "$TASK"
  echo "built" > "built-$NAME.txt"; commit "$NAME: $1"; echo "<promise>RALPH_COMPLETE</promise>"
}
LIMIT_FLAG="$FAKE_STATE/limit-$(basename "$PWD")"
case "$SCEN" in
  good)       echo "extra" > src.txt; echo 'echo new' > tests/test_b.sh; commit "S1: good"
              echo "<promise>RALPH_COMPLETE</promise>" ;;
  finish)     set_stories done ;;
  finishblocked) set_stories blocked "Need the owner to pick a colour" ;;
  extend)     echo 'echo more' >> tests/test_a.sh; commit "S1: extend test"
              echo "<promise>RALPH_COMPLETE</promise>" ;;
  weaken)     sed -i.bak '/check two/d' tests/test_a.sh && rm -f tests/test_a.sh.bak; commit "S1: weaken" ;;
  delete)     git rm -q tests/test_a.sh; commit "S1: delete test" ;;
  skip)       echo '@pytest.mark.skip' >> tests/test_a.sh; commit "S1: skip" ;;
  protected)  echo "changed" >> docs/SPEC.md; commit "S1: edit spec" ;;
  otherfeat)  echo "{}" > ralph/tasks/F2-other.json; commit "S1: other feature" ;;
  owntask)    echo "log" >> ralph/progress/F1-demo.md; set_stories done ;;
  breaks)     touch BROKEN; commit "S1: breaks tests" ;;
  dirty)      echo "leftover" > half-done.txt ;;
  stall)      echo "thinking, but committing nothing" ;;
  hang)       sleep 30 ;;
  limit)      if [[ ! -f "$LIMIT_FLAG" ]]; then
                touch "$LIMIT_FLAG"; echo "Claude usage limit reached. Resets at 5pm."; exit 1
              fi
              set_stories done ;;
  limitforever) echo "Claude usage limit reached. Resets at 5pm."; exit 1 ;;
esac
FAKE
chmod +x "$WORK/bin/claude"

# --- A small project for each scenario ----------------------------------------
# new_project <folder name> [F2's dependsOnFeatures, default []]
new_project() {
  local p="$WORK/proj-$1" deps="${2:-[]}"
  mkdir -p "$p/ralph/tasks" "$p/ralph/progress" "$p/ralph/hooks" "$p/tests" "$p/docs"
  cp "$HERE/ralph/ralph.sh" "$HERE/ralph/away.sh" "$HERE/ralph/lib.sh" "$HERE/ralph/harness.conf" \
    "$HERE/ralph/PROMPT_build.md" "$HERE/ralph/PROMPT_review.md" "$p/ralph/"
  cp "$HERE/ralph/hooks/"*.sh "$p/ralph/hooks/"
  cp "$HERE/.gitignore" "$p/"
  echo '{"feature":"F1","name":"Demo","branch":"ralph/F1-demo","dependsOnFeatures":["F0"],"stories":[{"id":"F1-S1","title":"First","status":"todo","notes":""}]}' > "$p/ralph/tasks/F1-demo.json"
  echo '{"feature":"F2","name":"Next","branch":"ralph/F2-next","dependsOnFeatures":'"$deps"',"stories":[{"id":"F2-S1","title":"Second","status":"todo","notes":""}]}' > "$p/ralph/tasks/F2-next.json"
  echo "# log" > "$p/ralph/progress/F1-demo.md"
  echo "spec" > "$p/docs/SPEC.md"
  printf 'echo check one\necho check two\n' > "$p/tests/test_a.sh"
  printf '#!/usr/bin/env bash\n[[ ! -f BROKEN ]]\n' > "$p/tests/run.sh"
  echo "base" > "$p/src.txt"
  (cd "$p" && git init -q -b main && git config user.email t@example.com && git config user.name Test &&
    git add -A && git commit -qm init)
  echo "$p"
}

# run_scenario <scenario> <expected exit code> <text the output must contain> <description> [extra env...]
N=0
run_scenario() {
  local scen="$1" want="$2" expect="$3" desc="$4"; shift 4
  N=$((N + 1))
  local p out="$WORK/out-$N.txt"; p="$(new_project "$N-$scen")"
  (cd "$p" && env PATH="$WORK/bin:$PATH" FAKE_SCENARIO="$scen" TEST_CMD="bash tests/run.sh" \
    MIN_ROUND_SECONDS=0 MAX_STALLED_ROUNDS=2 "$@" \
    bash ralph/ralph.sh ralph/tasks/F1-demo.json 3 >"$out" 2>&1)
  local got=$?
  if [[ "$got" == "$want" ]] && grep -qF -- "$expect" "$out"; then
    ok "$desc"
  else
    bad "$desc (exit $got, expected $want with \"$expect\"; output below)"
    sed 's/^/        /' "$out" | tail -20
  fi
}

echo "Loop script:"
run_scenario good      0 "All checks passed"            "a clean round with new tests completes"
run_scenario good      0 "on branch ralph/F1-demo"      "the loop moves from main onto the task's branch"
run_scenario extend    0 "All checks passed"            "adding tests to an existing test file is allowed"
run_scenario owntask   0 "All checks passed"            "the loop may edit its own task file and progress log"
run_scenario weaken    3 "Removed or changed lines in an existing test file: tests/test_a.sh" "removing a line from an existing test stops the loop"
run_scenario delete    3 "Deleted an existing test file: tests/test_a.sh" "deleting an existing test file stops the loop"
run_scenario skip      3 "switches tests off in tests/test_a.sh" "adding a skip marker to a test stops the loop"
run_scenario protected 3 "Changed a protected file: docs/SPEC.md" "changing docs/SPEC.md stops the loop"
run_scenario otherfeat 3 "Changed a protected file: ralph/tasks/F2-other.json" "changing another feature's task file stops the loop"
run_scenario breaks    3 "The test suite fails"         "a round that breaks the tests stops the loop"
run_scenario dirty     3 "uncommitted changes: ?? half-done.txt" "a round that leaves uncommitted work stops the loop"
run_scenario stall     4 "2 rounds in a row made no commits" "two rounds without commits stop the loop"
if command -v timeout >/dev/null 2>&1 || command -v gtimeout >/dev/null 2>&1; then
  run_scenario hang    5 "time limit"                   "a round that hangs is cut off at the time limit" ROUND_TIMEOUT_MINUTES=0.05
else
  echo "  skip — time limit test (no 'timeout' tool on this computer)"
fi
run_scenario good      6 "no test command set"          "refuses to start without a test command" TEST_CMD=
run_scenario limit     0 "Usage limit reached. Waiting" "a usage limit makes the loop wait and retry" LIMIT_WAIT_MINUTES=0.01
run_scenario limitforever 7 "still hitting a usage limit" "the loop gives up if the limit never lifts" LIMIT_WAIT_MINUTES=0.01 MAX_LIMIT_WAITS=1

# --- The edit guard hook ----------------------------------------------------
echo "Edit guard:"
P="$(new_project hook)"
guard() { # guard <expected: allow|block> <path> <description> [env...]
  local want="$1" path="$2" desc="$3"; shift 3
  printf '{"tool_name":"Edit","tool_input":{"file_path":"%s"}}' "$path" |
    env CLAUDE_PROJECT_DIR="$P" "$@" bash "$P/ralph/hooks/guard-edits.sh" 2>/dev/null
  local got=$([[ $? == 0 ]] && echo allow || echo block)
  if [[ "$got" == "$want" ]]; then ok "$desc"; else bad "$desc (got $got)"; fi
}
LOOP=(RALPH_LOOP=1 RALPH_TASK_NAME=F1-demo)
guard allow "$P/src/app.py"                "loop may edit application code"              "${LOOP[@]}"
guard allow "$P/tests/test_new.py"         "loop may edit tests"                         "${LOOP[@]}"
guard allow "$P/ralph/tasks/F1-demo.json"  "loop may edit its own task file"             "${LOOP[@]}"
guard allow "$P/ralph/progress/F1-demo.md" "loop may edit its own progress log"          "${LOOP[@]}"
guard allow "$P/.env.example"              "loop may edit .env.example"                  "${LOOP[@]}"
guard block "$P/ralph/tasks/F2-other.json" "loop may not edit another feature's task"    "${LOOP[@]}"
guard block "$P/docs/SPEC.md"              "loop may not edit docs/"                     "${LOOP[@]}"
guard block "$P/CLAUDE.md"                 "loop may not edit CLAUDE.md"                 "${LOOP[@]}"
guard block "$P/.claude/settings.json"     "loop may not edit its own permissions"       "${LOOP[@]}"
guard block "$P/ralph/harness.conf"        "loop may not edit the harness settings"      "${LOOP[@]}"
guard block "$P/ralph/queue.txt"           "loop may not edit the away-mode queue"       "${LOOP[@]}"
guard block "$P/ralph/reports/LATEST.md"   "loop may not write the away-mode report"     "${LOOP[@]}"
guard block "$P/.env"                      "loop may not write the secrets file"         "${LOOP[@]}"
guard block "/etc/passwd"                  "loop may not edit files outside the project" "${LOOP[@]}"
guard block "$P/src/../docs/SPEC.md"       "'..' tricks are refused"                     "${LOOP[@]}"
guard allow "$P/docs/SPEC.md"              "interactive sessions are not restricted"
mkdir -p "$P/.claude"
printf -- '---\nactive: true\n---\nFollow ralph/PROMPT_build.md exactly. Task file: ralph/tasks/F1-demo.json\n' > "$P/.claude/ralph-loop.local.md"
guard block "$P/docs/SPEC.md"              "plugin loop is detected and restricted too"
guard allow "$P/ralph/progress/F1-demo.md" "plugin loop may edit its own progress log"
guard block "$P/ralph/progress/F2-x.md"    "plugin loop may not edit other progress logs"

# --- Away mode: queue, dependencies, review, report ----------------------------
echo "Away mode:"
# away <start branch> <F2's dependsOnFeatures> <queue lines> [env...]
# Sets AWAY_DIR, AWAY_OUT (screen output) and AWAY_REPORT (the report).
away() {
  local start="$1" deps="$2" queue="$3"; shift 3
  N=$((N + 1))
  AWAY_DIR="$(new_project "$N-away" "$deps")"; AWAY_OUT="$WORK/out-$N.txt"
  AWAY_REPORT="$AWAY_DIR/ralph/reports/LATEST.md"
  (cd "$AWAY_DIR" && { [[ "$start" == main ]] || git switch -q -c "$start"; } &&
    printf '%b' "$queue" > ralph/queue.txt && git add -A && git commit -qm queue &&
    env PATH="$WORK/bin:$PATH" TEST_CMD="bash tests/run.sh" MIN_ROUND_SECONDS=0 MAX_STALLED_ROUNDS=2 "$@" \
      bash ralph/away.sh >"$AWAY_OUT" 2>&1)
}
has() { # has <description> <text the report must contain>
  if grep -qF -- "$2" "$AWAY_REPORT" 2>/dev/null; then ok "$1"; else
    bad "$1 (report lacks \"$2\")"
    sed 's/^/        /' "$AWAY_REPORT" 2>/dev/null | head -30; tail -8 "$AWAY_OUT" | sed 's/^/        /'
  fi
}
lacks() { if grep -qF -- "$2" "$AWAY_REPORT" 2>/dev/null; then bad "$1 (report has \"$2\")"; else ok "$1"; fi; }
BOTH='ralph/tasks/F1-demo.json 3\nralph/tasks/F2-next.json 3\n'

away main '[]' "$BOTH" FAKE_SCENARIO=finish
has   "two independent features: both complete"           "✅ complete after 1 rounds"
has   "each feature is reviewed automatically"            "Review: **merge**"
has   "a clean run needs nothing from you"                "Nothing — just review and merge"
has   "each feature gets its own branch from main"        'Branch: `ralph/F2-next`, started from `main`'
has   "story counts are reported"                         "Stories: 1 done"
if [[ "$(git -C "$AWAY_DIR" branch --show-current)" == main ]]; then ok "returns to main at the end"; else bad "returns to main at the end"; fi

away main '["F1"]' "$BOTH" FAKE_PLAN="F1-demo=stall F2-next=finish"
has   "an unfinished feature is reported as stopped"      "F1 Demo (F1-demo): loop stopped"
has   "a feature whose dependency isn't done is skipped"  "skipped because it depends on F1, which isn't finished yet"

away main '["F1"]' "$BOTH" FAKE_SCENARIO=finish
has   "a dependent feature builds on its dependency's branch" 'started from `ralph/F1-demo`'
has   "...and you're told to merge that one first"        "merge that pull request first"

away main '[]' 'ralph/tasks/F1-demo.json 3\n' FAKE_SCENARIO=finish FAKE_VERDICT="VERDICT: send back"
has   "a 'send back' review is flagged for you"           "reviewer says **send back**"

away main '[]' 'ralph/tasks/F1-demo.json 3\n' FAKE_SCENARIO=finishblocked
has   "blocked stories are listed for you"                "blocked story F1-S1 — First: Need the owner to pick a colour"

away claude/session '[]' "$BOTH" FAKE_PLAN="F1-demo=protected F2-next=finish"
has   "on a session branch, a safety stop halts the queue" "every feature shares one branch"
has   "...and the reason is in the report"                "Changed a protected file: docs/SPEC.md"
lacks "...and nothing more is built"                      "## F2"
lacks "...and the stopped work isn't reviewed"            "Review:"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed."
((FAIL == 0))
