#!/usr/bin/env bash
# Self-test for the loop harness. Builds a throwaway project in a temp folder,
# replaces Claude with a fake that acts out a scenario (good round, weakened
# test, protected file, hang, ...) and checks that ralph.sh reacts correctly.
# Also checks the edit guard hook directly. Touches nothing in your project.
#
# Run from the repo's top folder:   bash ralph/tests/test-harness.sh

set -uo pipefail

HERE="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PASS=0; FAIL=0
ok()  { echo "  ok   — $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL — $1"; FAIL=$((FAIL + 1)); }

# --- A fake 'claude' that acts out $FAKE_SCENARIO -----------------------------
mkdir -p "$WORK/bin"
cat > "$WORK/bin/claude" <<'EOF'
#!/usr/bin/env bash
commit() { git add -A && git commit -qm "$1"; }
case "$FAKE_SCENARIO" in
  good)       echo "extra" > src.txt; echo 'echo new' > tests/test_b.sh; commit "S1: good"
              echo "<promise>RALPH_COMPLETE</promise>" ;;
  extend)     echo 'echo more' >> tests/test_a.sh; commit "S1: extend test"
              echo "<promise>RALPH_COMPLETE</promise>" ;;
  weaken)     sed -i.bak '/check two/d' tests/test_a.sh && rm -f tests/test_a.sh.bak; commit "S1: weaken" ;;
  delete)     git rm -q tests/test_a.sh; commit "S1: delete test" ;;
  skip)       echo '@pytest.mark.skip' >> tests/test_a.sh; commit "S1: skip" ;;
  protected)  echo "changed" >> docs/SPEC.md; commit "S1: edit spec" ;;
  otherfeat)  echo "{}" > ralph/tasks/F2-other.json; commit "S1: other feature" ;;
  owntask)    echo "{}" > ralph/tasks/F1-demo.json; echo "log" >> ralph/progress/F1-demo.md; commit "S1: own files"
              echo "<promise>RALPH_COMPLETE</promise>" ;;
  breaks)     touch BROKEN; commit "S1: breaks tests" ;;
  dirty)      echo "leftover" > half-done.txt ;;
  stall)      echo "thinking, but committing nothing" ;;
  hang)       sleep 30 ;;
esac
EOF
chmod +x "$WORK/bin/claude"

# --- A small project for each scenario ----------------------------------------
new_project() {
  local p="$WORK/proj-$1"
  mkdir -p "$p/ralph/tasks" "$p/ralph/progress" "$p/ralph/hooks" "$p/tests" "$p/docs"
  cp "$HERE/ralph/ralph.sh" "$HERE/ralph/harness.conf" "$HERE/ralph/PROMPT_build.md" "$p/ralph/"
  cp "$HERE/ralph/hooks/"*.sh "$p/ralph/hooks/"
  echo '{"feature":"F1","branch":"ralph/F1-demo","stories":[]}' > "$p/ralph/tasks/F1-demo.json"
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
guard block "$P/.env"                      "loop may not write the secrets file"         "${LOOP[@]}"
guard block "/etc/passwd"                  "loop may not edit files outside the project" "${LOOP[@]}"
guard block "$P/src/../docs/SPEC.md"       "'..' tricks are refused"                     "${LOOP[@]}"
guard allow "$P/docs/SPEC.md"              "interactive sessions are not restricted"
mkdir -p "$P/.claude"
printf -- '---\nactive: true\n---\nFollow ralph/PROMPT_build.md exactly. Task file: ralph/tasks/F1-demo.json\n' > "$P/.claude/ralph-loop.local.md"
guard block "$P/docs/SPEC.md"              "plugin loop is detected and restricted too"
guard allow "$P/ralph/progress/F1-demo.md" "plugin loop may edit its own progress log"
guard block "$P/ralph/progress/F2-x.md"    "plugin loop may not edit other progress logs"

echo ""
echo "Result: ${PASS} passed, ${FAIL} failed."
((FAIL == 0))
