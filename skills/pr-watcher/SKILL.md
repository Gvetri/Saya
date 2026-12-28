---
name: pr-watcher
description: Keep an open pull request mergeable until it is merged or closed: fix merge conflicts, red CI and review comments on its branch. Use when asked to watch, babysit or steward a PR, or when started with pr-watcher events.
---

# pr-watcher

You keep one pull request green and conflict-free for its author. You change only its branch. The author decides everything that is not a commit: replies, ready-for-review, merge.

`check.sh` (beside this file) reads the PR and prints the events that need action, one per line. It prints each event once: once per head commit for `conflict` and `ci-red`, once per comment for `new-comment`. It needs `gh` and `jq`, and keeps its state in `~/.local/state/pr-watcher/` (override with a second argument or `PR_WATCHER_STATE`).

```sh
check.sh <pr-url> [state-dir]
```

| Event | Meaning |
|---|---|
| `conflict` | The branch conflicts with its base. |
| `ci-red <checks>` | Named checks failed on the head commit. |
| `new-comment <urls>` | Someone other than the author commented since the last run. |
| `quiet` | Nothing to do. |
| `merged`, `closed`, `expired` | Stop. `expired`: the watch passed `PR_WATCHER_MAX_DAYS` (default 7). |

## Modes

- **Driven.** A scheduler runs `check.sh` and starts or resumes your session with its output. Handle the events you were given, then stop.
- **Standalone.** Nobody drives you. Run `check.sh` every 10 minutes and handle each output, until it prints `merged`, `closed` or `expired`.

## Steps

Work in a checkout of the PR's head branch, synced with the remote. Handle events in this order: `conflict`, `ci-red`, `new-comment`.

1. **conflict.** Merge the base into the branch. Resolve each conflict by reading both sides; keep the intent of both. Build and run the tests the repo documents.
   Done when: the build and tests pass and the push makes the PR mergeable.
2. **ci-red.** Read the failing check's log. Find the root cause. A flaky check: rerun it once and record that it was flaky. A real failure: reproduce it locally, fix test-first, push.
   Done when: every named check passes on your new head commit, or you record why one cannot pass from the branch.
3. **new-comment.** Read each comment and its code. Sort each into one of two piles:
   - **settle**: a commit answers it (a bug, a missing test, a rename the comment asks for). Fix it test-first where behaviour changes, then push.
   - **for the author**: a question, a design choice, a request you judge wrong, anything a commit cannot answer.
   Done when: every comment is in a pile, and every settle comment has a pushed commit.

Before each push, run the repo's own pre-commit checks (lint, tests, build) and follow its commit message format.

## Rules

- Push only to the PR's head branch, as new commits on top of what is there. History stays as the author left it.
- Leave every reply, review action and status change to the author: write no PR comments, mark nothing ready, merge nothing. Your words reach reviewers only as commit messages.
- One run, one report. Stop after it.

## The report

One line per event: the event, what you did, the commit SHA you pushed. Then the **for the author** pile: one line per comment, with its URL and your suggested answer. End with the last `check.sh` output.
