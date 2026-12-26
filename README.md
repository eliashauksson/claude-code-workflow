# Development workflow for new projects

**`development-workflow.md`** has the reasons, the setup and templates for the files a project needs: `CLAUDE.md`, the
status and history files, the settings and the stop hook.

**`project-claude/`** has the skills, which say how the work is done, and a hook. They are the same in every project:

- `skills/step/`: how a step runs, from plan to merge (`SKILL.md`), and the checks before you review (`checks.md`).
- `skills/buffer-step/`: what the review at the end of a milestone adds.
- `skills/write-docs/`: how Codex writes the README, guides and interface text.
- `hooks/branch-guard.sh`: refuses edits and commits on `main`, on the app's `claude/...` branches and on a detached
  checkout, so that every piece of work gets a branch of its own first.

**`.githooks/`** has two git hooks. `pre-commit` runs the branch guard before a commit. `post-commit` is optional: it
pushes the branch after each commit, as a backup of work that is not merged yet. Setup asks whether you want it.

To use it in a new project:

1. Copy `development-workflow.md` and the folders `tools/`, `project-claude/` and `.githooks/` to the root of the new
   repository. If it already has a `.githooks/`, don't copy over a file that is there.
2. Start Claude Code there and say: "Set up the workflow in `development-workflow.md`." Claude then copies the content
   of `project-claude/` to the project's `.claude/`, deletes `project-claude/` there and fills in "This project" in
   `CLAUDE.md`.

To update the skills and the branch guard of a project later, copy the content of `project-claude/` over its `.claude/` again.

A project that was set up before 2026-12-27 needs the following, on a branch of its own:

1. Copy `development-workflow.md`, the folder `.githooks/`, but not over a file that is there, and the content of
   `project-claude/` over the project's `.claude/`. From `tools/` copy the new files (`branch-guard-test.sh`, `post-commit-test.sh`, `stop-hook-test.sh`, and
   in `python/` the window scripts with their test) and the changed ones: `codex-review-test.sh`, and `codex-fence.sh`
   and `codex-review.sh`, which keep the project's own values in their parts marked ADAPT. Copy `post-commit` and its test
   only if the user wants the branches pushed, and the window scripts only if the program opens windows. Section 1 of
   `development-workflow.md` has both questions, and what to do about the name of the remote.
2. Replace the stop hook with the one from section 13, with the project's own values in its part marked ADAPT.
3. Add the `PreToolUse` entry of section 13 to `.claude/settings.json`.
4. Take over the changed lines of the `CLAUDE.md` template: everything outside "This project", and there "Windows",
   "Remote" and "Heavy jobs".
5. Make the new hooks and scripts executable and run `git config core.hooksPath .githooks`, once per clone. A project
   with git hooks of its own, also in `.githooks/`, does as section 1 says instead. Then run the tests of the hooks.
6. Once this is merged, merge `main` into the open branches, as they have none of the hooks before that.

**`tools/`** has a check of the documents, the scripts that open a program's windows out of the way, the tests of the
hooks, and the scripts for OpenAI's Codex, which reviews every step beside Claude's own reviews and writes the texts for
readers:

- `codex-review.sh`: the review of a step's plan and changed code.
- `codex-write.sh`, with its instructions `codex-writer.md`: the README, guides and interface text. It stops when much of
  Codex's limit is used, so that the rest is left for reviews.
- `codex-fence.sh` and `codex-review-relay.js`: the fence both run in. Codex sees only a copy of the project's files
  that git doesn't ignore, and reaches only OpenAI. The models, efforts and limits are set at the top of
  `codex-fence.sh`.
- `codex-review-test.sh`, `codex-write-test.sh` and `codex-test-setup.sh`: their tests, which need no login.
- `python/check_docs.py`, with its test `python/test_check_docs.py`: finds names of files in the documents that don't
  exist. It doesn't need Codex.
- `python/run_hidden.py`, with its test `python/test_run_hidden.py`: runs a program without showing its windows, for
  smoke tests and screenshots. It needs KDE Plasma 6, `dbus-run-session` and `bwrap`.
- `python/run_beside.py`: opens a program's windows on the terminal's workspace, behind the others, for frame timings.
  It is made for KDE Plasma 6, too, but runs the program on any desktop.
- `branch-guard-test.sh`, `post-commit-test.sh` and `stop-hook-test.sh`: the tests of the branch guard, of the hook that
  pushes, and of which checkout the stop hook tests.

The scripts belong in the project's `tools/`, and its main branch must be called `main`. The computer needs Codex
(`npm install -g --prefix ~/.local @openai/codex`, then `codex login`), Node.js and `bwrap` (Ubuntu package `bubblewrap`).
Section 1 of the workflow says what else Ubuntu 24.04 needs. Codex is optional: if it isn't installed or
logged in, Claude skips its steps by itself and writes everything.

**`dot-claude/`** is for a computer that doesn't have these files yet. They belong in `~/.claude/`, where they
hold for all projects:

- `CLAUDE.md`: the short rules for the three sizes of work. If there already is one, add the text to it
  instead of replacing it.
- `agents/executor.md`: the subagent that builds an approved plan.
- `agents/reviewer.md`: the subagent that reviews the change against the plan.
- `heavy.sh`, in `tools/`: runs heavy jobs (a full build, tests, a long study) side by side, in and outside projects, but
  gives a timing the whole computer to itself. Whoever waits is told for what and about how long. It needs `flock` and
  `pgrep`. The stop hook of every project calls it, so this file is not optional. A timing also waits for builds and tests
  that were started without it, which it knows by name: add your own programs, and the commands that are timings, in
  `~/.claude/tools/heavy-names.sh`, as its comments say.
- `heavy-test.sh`, beside it: its test, which stays in this repository and needs `bwrap`.

Made on 2026-12-23, Codex and the skills added on 2026-12-24. These files don't update themselves.
