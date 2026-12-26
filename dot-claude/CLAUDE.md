# Workflow

- Small fixes: do them directly, without this process.
- Bounded changes (the behaviour changes in a known way, under about 200 lines of program code, and no file format,
  public interface or pinned result changes): show me a plan of half a page and wait for my approval. Build it yourself, then
  give the `reviewer` subagent only the plan and the full diff, new files included. Show me its findings.
- Everything larger: write a plan first and wait for my approval. Then hand the approved plan to the `executor`
  subagent. When it is done, give the `reviewer` subagent only the plan and the full diff, new files included. Show me
  its findings.
- A project's own `CLAUDE.md` can set stricter limits and name other reviews for these sizes.
- Don't pass a model or effort when starting them; their files set both.
- Everything runs on Opus 5.6. Suggest Fable only for vague, open-ended planning or a second opinion on a major
  architecture decision.
- Start heavy jobs (full builds and test runs, long studies, timings), in and outside projects, in the background with
  `~/.claude/tools/heavy.sh <command>`. They run side by side, except a timing: start it with `heavy.sh --timing
  <command>`, and it has the computer to itself. Read the output: if a job waits, tell me for which one and about how
  long. A project's stop hook does this by itself. Never build twice at once in the same build folder.
