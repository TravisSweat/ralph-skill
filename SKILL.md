# Ralph — Autonomous Copilot CLI Iteration Loop (skill)

A safe, checkpointed loop that drives **GitHub Copilot CLI** through a queue
of items, one fresh session per item, with per-iteration visibility and a
live-tailable log.

This skill is **decision guidance + a wrapper script**. The wrapper is
generic — bring your own queue and per-iteration prompt template.

## When to use Ralph

Ralph is the right tool when:

- Each queue item requires **per-step LLM judgement** that varies between
  items (e.g., a YAML file whose declared parameters / templates / extends
  might be structured unusually — regex would miss the edge cases).
- Each step needs **multi-tool orchestration** (read file, query an API,
  compare, write back) that's awkward to script cleanly.
- Iterations may need **self-correction** — the agent tries approach A,
  falls back to approach B if A fails.
- You want **context isolation** between items — a fresh agent context per
  iteration to prevent drift on long batches.

## When NOT to use Ralph

Skip Ralph when:

- The per-step work is **deterministic** (a `Select-String` + write would
  do it). One `for` loop in PowerShell or Python beats Ralph on speed,
  cost, and reliability. Ralph is an expensive way to run regex.
- The whole task fits in **one Copilot session** without context bloat.
  Just use `copilot -p "..."` directly.
- You need **parallel execution**. True Ralph is serial. For parallelism
  consider a multi-agent harness (e.g. `@bradygaster/squad`).
- The work touches **production state** without good rollback. Ralph's
  safety guarantees are about iteration discipline, not blast-radius
  containment.

## Quick start

```pwsh
# 1. Stage a queue
$queue = @{ pending = @('/path/to/item1', '/path/to/item2') } |
         ConvertTo-Json -Depth 5
$queue | Set-Content state/queue.json -Encoding UTF8

# 2. Write a per-iteration prompt template (placeholders: {TARGET}, {ITER},
#    {STATE_DIR}, {QUEUE_FILE})
@'
Iteration {ITER}. Target: {TARGET}.
Read {TARGET}, extract <thing>, append to {STATE_DIR}/manifest.json,
remove {TARGET} from {QUEUE_FILE}.pending[]. Output one line.
'@ | Set-Content prompts/extract.txt -Encoding UTF8

# 3. Launch (detached if you want; tail the log from another terminal)
./ralph.ps1 -PromptFile prompts/extract.txt -QueueFile state/queue.json `
            -AddDir /path/to/source-repo -MaxIterations 50

# 4. Watch live (from a separate terminal)
Get-Content state/live.log -Wait
```

## Autopilot vs True Ralph

| | Native `--autopilot` | This script (true Ralph) |
|---|---|---|
| Sessions | 1 (auto-continues) | N (one per iteration) |
| Context | Shared across iterations | Fresh each iteration |
| Setup | Single command | Wrapper + queue file |
| Best for | Small batches (≤10), related steps | Large batches, isolated steps |
| Drift risk | High at iteration 20+ | None |
| Cost | Lower (shared cache) | Higher (cold cache each iter) |

Rule of thumb: **autopilot for ≤10 related iterations, true Ralph for 10+
independent iterations**.

## Safety model

- **No background magic.** The loop runs in foreground (or detached if you
  start it that way). You see every iteration.
- **Iteration cap.** `-MaxIterations` is a hard kill switch.
- **Fail-closed progress check.** After each iteration, the wrapper
  verifies the target was actually removed from the queue. Exit-zero
  without queue progress is logged as a warning.
- **Path whitelisting.** Copilot CLI is invoked with `--add-dir` for the
  state dir + any extra dirs you pass. The agent cannot touch files
  outside the whitelist.
- **No git, no commits, no web fetches** unless your prompt explicitly
  asks for them. The wrapper does not assume git.
- **UTF-8 fix baked in.** Windows PowerShell's default cp437 decoding is
  forced to UTF-8 so the log doesn't show `Γåæ ΓÇó Γåô` garbage in place
  of `↑ • ↓`.

## Acknowledgements

- **Pattern:** Geoffrey Huntley — *"Ralph Wiggum as a SWE"*
- **Visibility wrapper:** [BenjaminAbt/github-copilot-ralph-loop](https://github.com/BenjaminAbt/github-copilot-ralph-loop)
- **Safety patterns (archived):** [rpothin/ghc-ralph-cli](https://github.com/rpothin/ghc-ralph-cli)
- **Alternative (multi-agent):** [bradygaster/squad](https://github.com/bradygaster/squad)
