# ralph

> Autonomous, checkpointed Copilot CLI iteration loop.
> "Ralph Wiggum as a SWE" — *iteration beats perfection.*

## What it is

A 200-line PowerShell wrapper that drives `copilot -p` through a queue of
items, one **fresh agent session per item**, with:

- Per-iteration banner + agent output + duration + exit code
- Live-tailable log (`Get-Content live.log -Wait` from another terminal)
- Hard iteration cap + fail-closed progress verification
- Path whitelisting (state dir + any `-AddDir` you pass)
- UTF-8 fix (no `Γåæ ΓÇó Γåô` garbage on Windows)

## Install

```pwsh
git clone https://github.com/<you>/ralph-skill.git ~/.copilot/installed-plugins/ralph
# OR put it anywhere and just run ralph.ps1 directly — it's a single script
```

## Quick start

```pwsh
mkdir state prompts
@{ pending = @('item-a','item-b','item-c') } | ConvertTo-Json | Set-Content state/queue.json
@'
Iteration {ITER}, target {TARGET}. Process it, then remove {TARGET} from
{QUEUE_FILE}.pending[].
'@ | Set-Content prompts/p.txt
./ralph.ps1 -PromptFile prompts/p.txt -QueueFile state/queue.json
```

Watch live from another terminal: `Get-Content state/live.log -Wait`

## See also

- [`SKILL.md`](SKILL.md) — when to use Ralph vs a script vs single-shot
  Copilot. Decision guidance.
- [`examples/`](examples/) — a sample queue + prompt template

## License

MIT
