# Reusable prompts

Copy-paste these into Claude Code. They work with the files in this repo, so the agent gets its context from the docs, not from chat history.

**The cycle:** Kickoff (1) → Plan stories (2) → Check the stories (3) → Run loops (4) → Review the pull request (5) → Unblock (6) → Merge wrap-up (7) → back to 2 for the next features. Once features exist, run the improvement loop (13) between feature cycles.

---

## 1. Kickoff — rough idea → spec
Once per project, in plan mode.

> Here's my rough idea: [paste your few lines].
>
> Before writing anything, interview me: ask the questions you need to remove ambiguity (one numbered batch, plain language). Then fill in `docs/SPEC.md` — features with IDs, acceptance criteria that an automated test can check, an F0 walking skeleton, and an "Out of scope" list. Fill in `docs/ARCHITECTURE.md`, including work zones and shared files. Recommend a simple tech stack, explain why in plain language, and log it in `docs/DECISIONS.md`. Fill in the stack and commands in `CLAUDE.md`, and add the install, test and lint commands to the `allow` list in `.claude/settings.json` so loops can run them. Set `TEST_CMD` in `ralph/harness.conf` to the same "run all tests" command and make sure `TEST_FILE_PATTERNS` there matches where tests will live. Don't write application code yet.

---

## 2. Plan stories — spec → task files
In a fresh session, after kickoff or whenever new features are added to the spec.

> Follow `ralph/PROMPT_plan.md`. [Optional: Only plan features F1 and F2.]

---

## 3. Check the stories — before any loop runs
In a **fresh** session, so the checker didn't write the stories.

> You are reviewing, not building. Read `docs/SPEC.md`, `docs/ARCHITECTURE.md` and every file in `ralph/tasks/` (except `EXAMPLE.json`). Report: spec criteria no story covers, stories too big for one session, acceptance criteria that can't be tested automatically, wrong ordering or missing dependencies, stories that touch shared files or other zones without saying so, and anything invented that isn't in the spec. Don't change any files — list the fixes and I'll approve them.

---

## 4. Run a loop
One loop per feature, each on its own branch. Only run loops in parallel if their zones don't overlap (see `PLAN.md` → "Can run in parallel").

**Option A — the official plugin (easiest; works in the desktop app and cloud sessions).** Install the `ralph-loop` plugin once (type `/plugin` in Claude Code to browse and install; older listings call it `ralph-wiggum`), then start a session and type:

```
/ralph-loop "Follow ralph/PROMPT_build.md exactly. Task file: ralph/tasks/F1-csv-upload.json" --completion-promise "RALPH_COMPLETE" --max-iterations 15
```
Stop it any time with `/cancel-ralph`. Note: the plugin repeats the prompt inside one session, so context builds up over rounds — keep the round limit modest and run one feature per session. The edit guard (which blocks edits to planning docs, settings and other features' files) works here too, but the after-round checks below don't — so supervise plugin loops, or use Option B when you're away.

**Option B — the loop script (true fresh start every round; needs a terminal).**

```
./ralph/ralph.sh ralph/tasks/F1-csv-upload.json 15
```
Run it in a disposable environment, not on a computer with personal files. Logs go to `ralph/logs/`.

This is the option to use **when you're away**. After every round the script checks the work itself instead of trusting the agent's report, and stops the loop if anything is off:
- runs the full test suite (`TEST_CMD` in `ralph/harness.conf`)
- no existing test was deleted, had lines removed, or was switched off (skip/only markers)
- no protected file changed (planning docs, settings, harness files, other features' files)
- the round committed its work and left nothing uncommitted, on the right branch
- the round finished within its time limit (default 45 minutes), and rounds keep producing commits (stops after 2 empty rounds)

When it stops, the last lines of the output say why ("LOOP STOPPED — …"). It never undoes anything — you or a review session decide. Settings (time limits, which files count as tests) are in `ralph/harness.conf`. To check the harness itself works, ask Claude Code to run `bash ralph/tests/test-harness.sh`.

**Round limit rule of thumb:** number of stories × 1.5, rounded up. Always set one.

**Option C — away mode (several features in a row, while you're away).** List the loops in `ralph/queue.txt`, one per line, in dependency order:

```
ralph/tasks/F1-csv-upload.json 15
ralph/tasks/F2-dashboard.json 20
```
Then run:

```
./ralph/away.sh
```
For each feature it checks the features it depends on are finished (and skips it, saying why, if not), runs the loop script with all its checks, then has a fresh **read-only reviewer** check the result (`ralph/PROMPT_review.md`). If a round hits a usage limit, the loop waits (30 minutes by default) and carries on instead of quitting. At the end you get one report: `ralph/reports/LATEST.md` — what got done, the reviewer's verdict on each feature, and a **Needs you** list at the top. Read it with prompt 14.

Branches: started from `main`, each feature gets its own branch and pull request (a feature that depends on an unmerged one is built on top of it, and the report tells you to merge that one first). Started on any other branch — e.g. a cloud session's own branch — all features are built one after another on that branch, in one pull request. Needs `jq` (Mac: `brew install jq`). The reviewer runs the tests itself, so the test command must be in the `allow` list in `.claude/settings.json`.

---

## 5. Review a loop's pull request
In a **fresh** session. (Away mode does this automatically — see its report.)

> You are reviewing, not building. Read `CLAUDE.md`, `docs/SPEC.md`, `docs/ARCHITECTURE.md`, `docs/DECISIONS.md`, the task file `[ralph/tasks/F1-...json]` and its progress log. Then review this branch's changes compared with `main`. Check specifically:
> 1. Every story marked `done` really meets its acceptance criteria — run the tests yourself.
> 2. No existing test was modified, skipped, weakened or deleted (look at every change under the tests folder).
> 3. Nothing outside the feature's zone or in shared files changed without the story saying so.
> 4. Bugs, security problems (secrets, input validation), and nothing built that's out of scope.
> 5. Unnecessary complexity or new dependencies.
>
> Report in plain language, ranked by severity, and end with a clear recommendation: merge, merge after small fixes, or send back. Don't change any files.

---

## 6. Unblock stories
When a loop finishes with blocked stories.

> Read `[ralph/tasks/F1-...json]` and its progress log. For each `blocked` story, explain in plain language what went wrong and what decision you need from me, with your recommended option. After I answer, update the story (description, acceptance criteria or notes), reset `attempts` to 0 and `status` to `todo`, and log my decision in `docs/DECISIONS.md` if it's a meaningful choice. Then I'll restart the loop.

---

## 7. Merge wrap-up
After merging a feature's pull request.

> Feature [F1] is merged. Update `PLAN.md` (status, what can now run in parallel, waiting-on-me list). Read the Lessons in `ralph/progress/[F1-...].md` and propose which ones belong in `CLAUDE.md` — add the ones I approve. Add any decisions the loop proposed to `docs/DECISIONS.md` if I approve them. Update `docs/ARCHITECTURE.md` if the structure changed.

---

## 8. Report a bug
> Bug: [what I did] → expected [X] → got [Y].
> Error message (exact): [paste it]
>
> Find the root cause before changing anything and explain it in plain language. If it's a small fix, fix it on a branch with a test that would have caught it, and run all tests. If it's bigger, add it as a new story (priority 1) to the relevant task file instead, so a loop can handle it.

---

## 9. Interactive work session
For work that needs back-and-forth with you rather than a loop.

> Read `PLAN.md`. I want to work on: [task]. Tell me in two or three sentences what you're going to do, then propose a short plan and wait for my OK.

---

## 10. Handoff — end an interactive session
Then start fresh with `/clear`.

> We're wrapping up. Commit any working changes on a branch. Update `PLAN.md` (including the handoff note: where we stopped, anything half-finished, what to check first). Add decisions we made to `docs/DECISIONS.md` and lessons learned to `CLAUDE.md`.

---

## 11. Architecture check-in
Every few features, or when things feel tangled.

> Step back and look at the whole project. Compare the actual code with `docs/ARCHITECTURE.md` and `docs/SPEC.md`. Where have they drifted apart? Are the work zones still accurate — are parallel loops stepping on each other? What's getting fragile? Update `ARCHITECTURE.md` to match reality and list recommendations — don't refactor anything yet.

---

## 12. Security review
Before anything goes live, in a fresh session.

> Do a security review of this repo. Check: secrets in code or git history, input validation, authentication and permissions, how data is stored, risky or outdated dependencies, anything exposed to the internet, and whether `.claude/settings.json` is still tight enough. Rank findings by severity and explain each in plain language with how to fix it. Don't change anything until I approve.

---

## 13. Improvement loop — suggest → independent review → test → implement
Goes through the existing code on its own: proposes improvements (features, architecture, UI, bugs, security, performance, tests), has a fresh reviewer agent approve or reject each one, writes tests first, implements the approved ones one per round, and ends with a pull request. The full round instructions are in `ralph/PROMPT_improve.md`.

**Settings you choose:**
- **Mode:** `safe` (default) builds only changes users wouldn't notice as new behavior — fixes, security, tests, structure, performance, accessibility, small UI polish — and writes feature or redesign ideas up as proposals for you. `bold` also builds features and UI changes that fit the spec.
- **Max:** how many improvements to implement this run (default 5).
- **Focus:** `all`, a category (`bugs`, `security`, `tests`, `architecture`, `performance`, `ui`, `features`), or one work zone.

**With the plugin:**
```
/ralph-loop "Follow ralph/PROMPT_improve.md exactly. Task file: ralph/tasks/IMPROVE-2026-11-08.json. Mode: safe. Max: 5. Focus: all" --completion-promise "RALPH_COMPLETE" --max-iterations 12
```

**With the script:**
```
./ralph/ralph.sh ralph/tasks/IMPROVE-2026-11-08.json 12 ralph/PROMPT_improve.md "Mode: safe. Max: 5. Focus: all"
```

**Single supervised run (no loop)** — paste into a normal session and stay to watch:
> Follow `ralph/PROMPT_improve.md`, using task file `ralph/tasks/IMPROVE-[today's date].json`, Mode: safe, Max: 1, Focus: all. Keep going round after round until you reach step 8, pausing after each round to give me a two-line summary.

**Round limit rule of thumb:** Max × 2 + 2. Use a new task file name (today's date) for each run.

**Afterwards:** review the pull request with prompt 5, decide on the proposals it lists (approved ones go into `docs/SPEC.md` and get planned with prompt 2), then run prompt 7.

Don't run this in parallel with feature loops unless Focus is a single zone no other loop is touching.

---

## 14. Read the away report
When you're back after running away mode.

> Read `ralph/reports/LATEST.md` and the review files it links. In plain language: what got built, what didn't and why. Then go through each item under "Needs you" one at a time — explain what happened, give your recommended answer, and wait for my decision. For blocked stories, follow prompt 6 once I've answered. Don't merge anything.
