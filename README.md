# Development workflow for new projects

**`development-workflow.md`** has the reasons, the setup and templates for the files a project needs: `CLAUDE.md`, the
status and history files, the settings, the stop hook and the script that opens windows beside the terminal.

**`project-claude/`** has the skills, which say how the work is done. They are the same in every project:

- `skills/step/`: how a step runs, from plan to merge (`SKILL.md`), and the checks before you review (`checks.md`).
- `skills/buffer-step/`: what the review at the end of a milestone adds.
- `skills/write-docs/`: how Codex writes the README, guides and interface text.

To use it in a new project:

1. Copy `development-workflow.md` and the folders `tools/` and `project-claude/` to the root of the new repository.
2. Start Claude Code there and say: "Set up the workflow in `development-workflow.md`." Claude then copies the content
   of `project-claude/` to the project's `.claude/`, deletes `project-claude/` there and fills in "This project" in
   `CLAUDE.md`.

To update the skills of a project later, copy the content of `project-claude/` over its `.claude/` again.

A project that was set up before 2026-12-27 also needs the new stop hook from section 13 of
`development-workflow.md`, with the project's own values in its part marked ADAPT, and the lines "Slow commands" and
"Heavy jobs" of the `CLAUDE.md` template.

**`tools/`** has a check of the documents and the scripts for OpenAI's Codex, which reviews every step beside Claude's
own reviews and writes the texts for readers:

- `codex-review.sh`: the review of a step's plan and changed code.
- `codex-write.sh`, with its instructions `codex-writer.md`: the README, guides and interface text. It stops when much of
  Codex's limit is used, so that the rest is left for reviews.
- `codex-fence.sh` and `codex-review-relay.js`: the fence both run in. Codex sees only a copy of the project's files
  that git doesn't ignore, and reaches only OpenAI. The models, efforts and limits are set at the top of
  `codex-fence.sh`.
- `codex-review-test.sh`, `codex-write-test.sh` and `codex-test-setup.sh`: their tests, which need no login.
- `python/check_docs.py`, with its test `python/test_check_docs.py`: finds names of files in the documents that don't
  exist. It doesn't need Codex.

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
