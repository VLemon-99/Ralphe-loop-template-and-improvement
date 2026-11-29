# Decision log

> One entry per meaningful choice, newest at the top. This stops future sessions and loop rounds from quietly undoing past decisions. Loop rounds don't edit this file — they record proposals in their progress log, and an interactive session adds them here after review.

## 2026-11-29 — Loop harness checks work instead of trusting the agent
- **Decision:** `ralph/ralph.sh` runs the test suite itself after every round, checks that no existing test was weakened or removed and no protected file changed, and enforces a time limit per round and a stop after 2 rounds without commits. A hook (`ralph/hooks/guard-edits.sh`) blocks loop rounds from editing planning docs, settings, harness files and other features' files. Settings live in `ralph/harness.conf`.
- **Why:** Rules written only in the prompt can be broken or forgotten. Unattended loops need checks a program enforces, so a bad round stops the loop instead of being built on.
- **Alternatives considered:** Prompt rules only (no enforcement); automatically undoing a failed round (rejected — deleting work should be a human decision).
- **Revisit if:** Checks stop loops too often for legitimate work — adjust `ralph/harness.conf` rather than removing checks.

## YYYY-MM-DD — [Short title]
- **Decision:** [What was chosen]
- **Why:** [The reason, in plain language]
- **Alternatives considered:** [What else was on the table and why it lost]
- **Revisit if:** [What would make this worth reconsidering]

## YYYY-MM-DD — Build with Ralph loops
- **Decision:** Features are split into small stories in `ralph/tasks/` and built by automated loops (one story per round, fresh context each round), each feature on its own branch, merged only through a reviewed pull request.
- **Why:** Lets work run unattended and in parallel while keeping every change small, tested and reviewable.
- **Alternatives considered:** Fully interactive sessions (slower, needs constant attention).
- **Revisit if:** Loops regularly produce work that fails review — fix the spec and tests first.
