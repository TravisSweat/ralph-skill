#requires -Version 7.0
<#
.SYNOPSIS
    Ralph Loop — autonomous, checkpointed Copilot CLI iteration over a queue.

.DESCRIPTION
    Implements the "Ralph Wiggum agentic coding" pattern: a dumb-simple loop
    that runs `copilot -p` once per queued item, with safety rails (iteration
    cap, per-iteration timeout, fail-closed exit-code verification) and
    visibility (per-iteration banner, agent output, live-tailable log).

    State lives in two files you provide:
      - Queue:  JSON with shape { "pending": [...] }. Items are processed in
                order. The per-iteration prompt is responsible for removing
                processed items from `pending`.
      - Log:    live.log in the state dir. Tail it with
                  Get-Content <state-dir>/live.log -Wait
                from another terminal to watch progress in real time.

    The wrapper invokes copilot CLI with --add-dir for both the state dir AND
    any extra dirs you supply (e.g. the source repo the queue points into).
    Each iteration is a FRESH copilot session (no shared context drift) —
    this is "true Ralph". For shared-context iteration, use Copilot CLI's
    native --autopilot mode directly.

.PARAMETER PromptFile
    Path to a text file containing the per-iteration prompt template.
    Supported substitutions (replaced literally in the prompt text):
      {TARGET}      the current queue item (whatever it is — file path, ID, etc.)
      {ITER}        1-based iteration number
      {STATE_DIR}   absolute path to the state directory
      {QUEUE_FILE}  absolute path to the queue JSON

.PARAMETER QueueFile
    Path to a JSON file with shape { "pending": [...] }. The prompt is
    responsible for removing the processed item from pending[].

.PARAMETER MaxIterations
    Safety cap — loop terminates after this many iterations even if the queue
    still has items. Default 10.

.PARAMETER TimeoutSeconds
    Per-iteration soft timeout hint (passed to the prompt; not enforced by
    the wrapper because copilot CLI does not support hard timeouts).
    Default 180.

.PARAMETER AddDir
    Additional directories to whitelist for copilot CLI file access.
    The state dir is added automatically.

.PARAMETER Model
    Override copilot CLI model selection. Empty = let copilot pick.

.EXAMPLE
    .\ralph.ps1 -PromptFile prompts\extract-alias.txt -QueueFile state\queue.json `
                -AddDir C:\Source\Repos\MyRepo -MaxIterations 50

    Process up to 50 items from state\queue.json, running the prompt template
    in extract-alias.txt once per item. Tail state\live.log in another
    terminal to watch.

.NOTES
    Acknowledgements:
      - Pattern: Geoffrey Huntley "Ralph Wiggum as a SWE"
      - Visibility: https://github.com/BenjaminAbt/github-copilot-ralph-loop
      - Safety patterns (archived): https://github.com/rpothin/ghc-ralph-cli
#>

[CmdletBinding()]
param(
  [Parameter(Mandatory)] [string]$PromptFile,
  [Parameter(Mandatory)] [string]$QueueFile,
  [int]   $MaxIterations  = 10,
  [int]   $TimeoutSeconds = 180,
  [string[]]$AddDir       = @(),
  [string]$Model          = ""
)

$ErrorActionPreference = 'Stop'

# UTF-8 everywhere — copilot CLI emits UTF-8 box-drawing / arrows / bullets.
# Without this, Windows PowerShell decodes its stdout as cp437/cp1252 and we
# log gibberish like `Γåæ` (↑), `ΓÇó` (•), `Γåô` (↓).
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding  = [System.Text.Encoding]::UTF8
$OutputEncoding           = [System.Text.Encoding]::UTF8

# ─── Validation ─────────────────────────────────────────────────────────────
if (-not (Test-Path $PromptFile)) { throw "PromptFile not found: $PromptFile" }
if (-not (Test-Path $QueueFile))  { throw "QueueFile not found: $QueueFile" }
if (-not (Get-Command copilot -ErrorAction SilentlyContinue)) {
  throw "copilot CLI not on PATH. Install: https://docs.github.com/en/copilot/copilot-in-the-cli"
}

$PromptFile   = (Resolve-Path $PromptFile).Path
$QueueFile    = (Resolve-Path $QueueFile).Path
$stateDir     = Split-Path $QueueFile -Parent
$liveLog      = Join-Path $stateDir "live.log"
$promptTpl    = Get-Content $PromptFile -Raw -Encoding UTF8

"" | Set-Content $liveLog -Encoding UTF8

# ─── Logging helpers ────────────────────────────────────────────────────────
function Write-Live {
  param([string]$Line, [string]$Color = 'Gray')
  $stamp = (Get-Date -Format "HH:mm:ss")
  $msg   = "[$stamp] $Line"
  Write-Host $msg -ForegroundColor $Color
  Add-Content -Path $liveLog -Value $msg -Encoding UTF8
}

function Show-Banner {
  $queue = Get-Content $QueueFile -Raw | ConvertFrom-Json
  Write-Live "╔═══════════════════════════════════════════════════════════════╗" 'Cyan'
  Write-Live "║                       Ralph Loop                              ║" 'Cyan'
  Write-Live "╚═══════════════════════════════════════════════════════════════╝" 'Cyan'
  Write-Live "  Queue file:       $QueueFile"
  Write-Live "  Pending items:    $($queue.pending.Count)"
  Write-Live "  Prompt template:  $PromptFile"
  Write-Live "  State dir:        $stateDir"
  Write-Live "  Max iterations:   $MaxIterations"
  Write-Live "  Per-iter timeout: ${TimeoutSeconds}s (prompt hint only)"
  Write-Live "  Model:            $(if ($Model) { $Model } else { 'auto' })"
  if ($AddDir.Count -gt 0) {
    Write-Live "  --add-dir whitelist:" 'DarkGray'
    $AddDir | ForEach-Object { Write-Live "    $_" 'DarkGray' }
  }
  Write-Live "  Live log:         $liveLog" 'DarkCyan'
  Write-Live "  Tail it:          Get-Content '$liveLog' -Wait" 'DarkCyan'
}

function Show-IterationHeader {
  param([int]$Iter, [string]$Target)
  Write-Live ""
  Write-Live "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" 'Yellow'
  Write-Live "  Iteration $Iter of $MaxIterations" 'Yellow'
  Write-Live "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━" 'Yellow'
  Write-Live "  Target: $Target"
}

function Show-IterationResult {
  param([int]$Iter, [double]$DurationSec, [int]$ExitCode, [string]$Output)
  Write-Live "  Duration:   $([math]::Round($DurationSec, 1))s"
  $okColor = if ($ExitCode -eq 0) { 'Green' } else { 'Red' }
  $okSym   = if ($ExitCode -eq 0) { '✓' } else { '✗' }
  Write-Live "  Exit code:  $ExitCode $okSym" $okColor
  Write-Live "  Agent output:" 'DarkGray'
  Write-Live "  ┌─────────────────────────────────────────────────────────────────" 'DarkGray'
  $Output -split "`n" | ForEach-Object { Write-Live "  │ $_" }
  Write-Live "  └─────────────────────────────────────────────────────────────────" 'DarkGray'
}

function Show-Summary {
  param([int]$IterCount, [double]$TotalSec, [int]$Successes)
  Write-Live ""
  Write-Live "╔═══════════════════════════════════════════════════════════════╗" 'Cyan'
  Write-Live "║                     Ralph Loop Complete                       ║" 'Cyan'
  Write-Live "╚═══════════════════════════════════════════════════════════════╝" 'Cyan'
  Write-Live "  Iterations run:    $IterCount"
  Write-Live "  Successful:        $Successes" $(if ($Successes -eq $IterCount) { 'Green' } else { 'Yellow' })
  Write-Live "  Failed:            $($IterCount - $Successes)" $(if ($IterCount -eq $Successes) { 'Gray' } else { 'Red' })
  Write-Live "  Total wall time:   $([math]::Round($TotalSec, 1))s"
}

# ─── Queue helpers ──────────────────────────────────────────────────────────
function Get-NextItem {
  $q = Get-Content $QueueFile -Raw | ConvertFrom-Json
  if ($q.pending.Count -eq 0) { return $null }
  return $q.pending[0]
}

# ─── Main loop ──────────────────────────────────────────────────────────────
Show-Banner
$loopStart = Get-Date
$iter      = 0
$successes = 0

while ($iter -lt $MaxIterations) {
  $next = Get-NextItem
  if (-not $next) {
    Write-Live "Queue empty — loop terminating." 'Green'
    break
  }

  $iter++
  Show-IterationHeader -Iter $iter -Target $next

  # Substitute template placeholders
  $prompt = $promptTpl `
    -replace '\{TARGET\}',     $next `
    -replace '\{ITER\}',       $iter `
    -replace '\{STATE_DIR\}',  $stateDir `
    -replace '\{QUEUE_FILE\}', $QueueFile

  # Build copilot args
  $copilotArgs = @(
    '-p', $prompt,
    '--add-dir', $stateDir,
    '--allow-all-tools',
    '--no-ask-user',
    '--no-color'
  )
  foreach ($d in $AddDir) { $copilotArgs += @('--add-dir', $d) }
  if ($Model) { $copilotArgs += @('--model', $Model) }

  $iterStart = Get-Date
  $output    = & copilot @copilotArgs 2>&1 | Out-String
  $exitCode  = $LASTEXITCODE
  $iterDur   = ((Get-Date) - $iterStart).TotalSeconds

  Show-IterationResult -Iter $iter -DurationSec $iterDur -ExitCode $exitCode -Output $output.Trim()

  # Verify real progress: queue must have shrunk OR the item removed
  if ($exitCode -eq 0) {
    $queueAfter = Get-Content $QueueFile -Raw | ConvertFrom-Json
    if ($queueAfter.pending -notcontains $next) {
      $successes++
    } else {
      Write-Live "  WARNING: exit 0 but target still in queue — possible stuck iteration" 'Yellow'
    }
  }
}

$totalDur = ((Get-Date) - $loopStart).TotalSeconds
Show-Summary -IterCount $iter -TotalSec $totalDur -Successes $successes
