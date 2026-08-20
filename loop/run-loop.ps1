<#
loop-capstone heartbeat orchestrator (run-loop.ps1)

The unattended entry point for every heartbeat. Safe to run on any cadence;
production registration runs it once per day. It refuses to overlap a running
instance, refuses to do work while a NEEDS HUMAN flag is set, enforces budgets,
and never lets the maker touch main.

Exit codes:
  0  handled (possibly nothing to do)
  2  NEEDS HUMAN (halted / completed with a human handoff requested)
  3  lock busy (another heartbeat is already running)
  4  fatal environment error
#>
param(
    [string]$ConnectorMode = 'auto',
    [int]$MaxCandidates = -1,
    [string]$Label = 'heartbeat',
    [switch]$SkipHeartbeat,
    [switch]$ForceContinue,
    [switch]$VerifyOnly
)

Set-StrictMode -Version 2.0

# ---------------------------------------------------------------- declarables
$RunId = $null
$cfg = $null
$RepoRoot = $null
$exitCode = 0

try {
    # ------------------------------------------------------------------ boot
    . (Join-Path $PSScriptRoot 'lib\load.ps1')
    Set-ProcessPath
    $cfg = Initialize-Config
    $RepoRoot = $global:LoopRepoRoot

    # Disabled flag: the loop must be easy to switch off completely.
    $disabledFlag = Join-RepoPath $cfg.paths.disabled_flag
    if (Test-Path -LiteralPath $disabledFlag) {
        Write-Output '[loop] disabled flag present (loop/.disabled) - no run'
        exit 0
    }

    $RunId = ("{0}-{1:x4}" -f (Get-Date).ToString('yyyyMMdd-HHmm'), (Get-Random -Maximum 0x10000))
    $logDir = Join-RepoPath $cfg.paths.logs
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
    $runLog = Join-Path $logDir ($RunId + '.log')
    $aggregate = Join-Path $logDir 'loop.log'
    if (-not (Test-Path -LiteralPath $runLog)) { Write-TextFile $runLog '' }
    if (-not (Test-Path -LiteralPath $aggregate)) { Write-TextFile $aggregate '' }
    Set-LogContext $RunId $runLog $aggregate

    # ----------------------------------------------------------------- lock
    $lockFile = Join-RepoPath $cfg.paths.lock_file
    if (-not (Acquire-RunLock $lockFile 30)) {
        Write-LoopLog 'another heartbeat holds the lock; skipping this invocation' 'HEARTBEAT'
        Write-Output ('[loop] RUN_SUMMARY ' + (@{ run_id = $RunId; exit = 3; reason = 'lock busy' } | ConvertTo-Json -Compress))
        exit 3
    }
    Write-LoopLog ('run started label=' + $Label + ' connector_mode=' + $ConnectorMode + ' cadence_min=' + $cfg.loop.cadence_minutes) 'HEARTBEAT'

    # --------------------------------------- 1. spine is read FIRST, always
    $spinePath = Join-RepoPath $cfg.paths.spine
    $spineExists = Test-Path -LiteralPath $spinePath
    $spineOk = Read-Spine $spinePath
    if (-not $spineExists) {
        Initialize-Spine $spinePath
        Write-LoopLog ('spine had no prior state; baseline created at ' + (Get-IsoNow) + ' (recorded, never silently empty)') 'INFO'
    } elseif (-not $spineOk) {
        throw 'progress.md exists but its memory block is unreadable - stopping for a human'
    }
    $mem = Get-SpineMemory
    Write-LoopLog ('spine read: state=' + $mem.state + ' consecutive_failures=' + $mem.consecutive_failures + ' runs=' + $mem.total_runs + ' prs=' + $mem.total_prs) 'INFO'

    if ($mem.needs_human -and -not $ForceContinue) {
        Write-LoopLog ('NEEDS HUMAN flag is set; halting. reason=' + $mem.needs_human_reason) 'WARN'
        Write-Output ('[loop] RUN_SUMMARY ' + (@{ run_id = $RunId; exit = 2; reason = 'needs human' } | ConvertTo-Json -Compress))
        exit 2
    }

    # --------------------------------------------- budgets + heartbeat checks
    Initialize-Budget ([int]$cfg.budget.max_total_work_per_run) ([int]$cfg.loop.max_run_minutes)
    Use-BudgetOp 1

    $heartbeatNotes = New-Object System.Collections.ArrayList
    $git = Get-GitPath
    if (-not $git) { throw 'git is not available in this environment' }
    $repoCheck = Invoke-Captured $git @('-C', $RepoRoot, 'rev-parse', '--git-dir')
    if ($repoCheck.ExitCode -ne 0) { throw "repository root is not a git repo: $($repoCheck.StdErr)" }
    $mainCheck = Invoke-Captured $git @('-C', $RepoRoot, 'rev-parse', '--verify', '--quiet', 'refs/heads/main')
    if ($mainCheck.ExitCode -ne 0) { throw 'main branch is missing' }
    $worktreeOk = ((Invoke-Captured $git @('-C', $RepoRoot, 'worktree', 'list')).ExitCode -eq 0)
    if (-not $worktreeOk) { throw 'git worktree command is not functional' }
    [void]$heartbeatNotes.Add('git=ok')
    [void]$heartbeatNotes.Add('worktree=ok')

    $python = Get-PythonPath
    if ($python) { [void]$heartbeatNotes.Add('python=ok') } else { [void]$heartbeatNotes.Add('python=missing') }

    $modeArg = $ConnectorMode
    if (-not $modeArg) { $modeArg = $cfg.loop.connector_mode }
    $mode = Resolve-ConnectorMode $modeArg $RepoRoot
    $connReady = Test-ConnectorReady $mode $RepoRoot
    if ($connReady.ready) {
        [void]$heartbeatNotes.Add(("connector({0})=ready" -f $mode))
    } else {
        [void]$heartbeatNotes.Add(("connector({0})=NOT_READY" -f $mode))
        Write-LoopLog ('connector not ready: ' + $connReady.detail) 'WARN'
    }

    Write-LoopLog ('heartbeat checks: ' + ($heartbeatNotes -join ', ')) 'HEARTBEAT'
    Use-BudgetOp 1

    if ($VerifyOnly) {
        Write-LoopLog 'verify-only mode: environment OK, no work performed' 'HEARTBEAT'
        Write-Output ('[loop] RUN_SUMMARY ' + (@{ run_id = $RunId; exit = 0; verify = $true } | ConvertTo-Json -Compress))
        exit 0
    }

    # ------------------------------------------------- worktree housekeeping
    Cleanup-AbandonedWorktrees $RepoRoot ([int]$cfg.budget.max_worktree_age_hours)

    # ---------------------------------------------------- 2. find fresh work
    $sweep = Invoke-FreshnessSweep $RepoRoot $mem
    Use-BudgetOp 1
    Write-LoopLog ('freshness sweep: total_claims=' + $sweep.total_claims + ' stale_candidates=' + $sweep.candidates.Count + ' already_known=' + $sweep.already_known.Count + ' reported_not_autofixable=' + $sweep.not_fixable.Count) 'INFO'
    foreach ($nf in $sweep.not_fixable) {
        Write-LoopLog ('reported (not auto-fixable): ' + $nf.file + ':' + $nf.line + ' type=' + $nf.claim_type + ' note=' + $nf.note) 'INFO'
    }

    $claimsReportPath = Join-RepoPath $cfg.paths.claims_report
    $reportObjects = @($sweep.candidates | ForEach-Object {
        [ordered]@{ id = $_.id; file = $_.file; line = $_.line; claim_type = $_.claim_type; found = $_.found; expected = $_.expected }
    })
    Write-TextFile $claimsReportPath ($reportObjects | ConvertTo-Json -Depth 5)

    $maxCand = [int]$cfg.budget.max_candidates_per_heartbeat
    if ($MaxCandidates -ge 0) { $maxCand = $MaxCandidates }
    $workList = @($sweep.candidates | Select-Object -First $maxCand)
    Write-LoopLog ("budget: working on up to $maxCand candidate(s) this heartbeat") 'BUDGET'

    $runResult = [ordered]@{
        run_id               = $RunId
        heartbeat            = 'ok'
        candidates_found     = $sweep.candidates.Count
        candidates_processed = 0
        maker                = 'none'
        reviewer             = 'none'
        pr                   = $null
        notes                = (New-Object System.Collections.ArrayList)
    }

    # -------------------------------------------------------- 3. the loop
    foreach ($candidate in $workList) {
        $budgetState = Test-BudgetOverrun
        if ($budgetState) {
            Write-LoopLog ("budget exceeded ($budgetState); stopping safely") 'BUDGET'
            [void]$runResult.notes.Add('budget exceeded - stopped')
            $halted = $true
            break
        }

        $runResult.candidates_processed = [int]$runResult.candidates_processed + 1
        $slug = New-SafeSlug (($candidate.file -replace '[/\\:]', '-') + '-id' + $candidate.id.Substring(0, 8))
        Write-LoopLog ('candidate: ' + $candidate.file + ':' + $candidate.line + ' [' + $candidate.claim_type + '] ' + $candidate.found + ' -> ' + $candidate.expected) 'INFO'

        # --- maker in isolated worktree ---
        $worktree = $null
        try {
            $worktree = New-IsolatedWorktree $RepoRoot $RunId $slug
            Write-LoopLog ('worktree created: ' + $worktree.Worktree + ' branch=' + $worktree.Branch + ' base=' + $worktree.BaseSha) 'INFO'
        } catch {
            Write-LoopLog ('worktree creation failed: ' + $_.Exception.Message) 'ERROR'
            [void]$runResult.notes.Add('worktree creation failed')
            $runResult.reviewer = 'FAIL'
            $halted = $true
            break
        }
        Use-BudgetOp 1

        $makerResult = $null
        for ($attempt = 1; $attempt -le [int]$cfg.budget.max_maker_attempts_per_candidate; $attempt++) {
            Use-BudgetOp 1
            $makerResult = Invoke-Maker -Candidate $candidate -Worktree $worktree.Worktree -RepoRoot $RepoRoot -RunId $RunId -SkillPath (Join-RepoPath $cfg.paths.skill) -MakerRulesPath (Join-RepoPath $cfg.paths.maker_rules) -BaseSha $worktree.BaseSha -ForceBadFix:$cfg.loop.test_force_bad_fix
            if ($makerResult.status -eq 'ok') { break }
            Write-LoopLog ('maker attempt ' + $attempt + ' failed: ' + $makerResult.error) 'WARN'
        }
        if ($makerResult.status -ne 'ok') {
            Write-LoopLog ('maker FAIL after all attempts: ' + $makerResult.error) 'ERROR'
            $runResult.maker = 'FAIL'
            $runResult.reviewer = 'FAIL'
            $mem.total_failures = [int]$mem.total_failures + 1
            $mem.consecutive_failures = [int]$mem.consecutive_failures + 1
            Add-SpineClaimRecord $mem ([ordered]@{ id = $candidate.id; file = $candidate.file; line = $candidate.line; claim_type = $candidate.claim_type; state = 'failed'; run_id = $RunId; pr = $null; when = Get-IsoNow })
            Write-Spine $spinePath
            Remove-IsolatedWorktree $RepoRoot $worktree.Worktree $worktree.Branch
            if ([int]$mem.consecutive_failures -ge [int]$cfg.budget.max_consecutive_failures) {
                Mark-SpineNeedsHuman ('consecutive failures reached limit (' + $cfg.budget.max_consecutive_failures + ')')
                Write-LoopLog 'NEEDS HUMAN: consecutive failure limit reached' 'WARN'
                $exitCode = 2
                break
            }
            continue
        }
        Write-LoopLog ('maker ok: ' + $makerResult.sha + ' after=' + $makerResult.after) 'OK'
        $runResult.maker = $makerResult.sha

        # --- independent reviewer ---
        $checkerResult = $null
        for ($attempt = 1; $attempt -le [int]$cfg.budget.max_reviewer_attempts_per_candidate; $attempt++) {
            Use-BudgetOp 1
            $checkerResult = Invoke-Checker -Candidate $candidate -Worktree $worktree.Worktree -RepoRoot $RepoRoot -BaseSha $worktree.BaseSha -RunId $RunId -SkillPath (Join-RepoPath $cfg.paths.skill) -CheckerRulesPath (Join-RepoPath $cfg.paths.checker_rules) -MakerSkillHash $makerResult.skill_hash
            if ($checkerResult.verdict -eq 'PASS') { break }
            Write-LoopLog ('checker attempt ' + $attempt + ' FAIL: ' + ($checkerResult.reasons -join '; ')) 'WARN'
        }
        $runResult.reviewer = $checkerResult.verdict

        if ($checkerResult.verdict -eq 'PASS') {
            Write-LoopLog ('reviewer PASS for ' + $candidate.id + ' (' + ($checkerResult.reasons -join '; ') + ')') 'OK'
            $mem.total_passes = [int]$mem.total_passes + 1
            $mem.consecutive_failures = 0

            # --- connector: PR only after reviewer PASS ---
            Use-BudgetOp 1
            $connResult = Invoke-Connector -Candidate $candidate -Verdict 'PASS' -Branch $worktree.Branch -Sha $makerResult.sha -RepoRoot $RepoRoot -RunId $RunId -Mode $modeArg -MakerEvidence ($makerResult.evidence -join "`n")
            if ($connResult.status -eq 'pr_created') {
                Write-LoopLog ('PR created #' + $connResult.number + ' -> ' + $connResult.url + ' (mode ' + $connResult.mode + ')') 'OK'
                [void]$mem.prs.Add([ordered]@{ number = $connResult.number; url = $connResult.url; branch = $worktree.Branch; sha = $makerResult.sha; when = Get-IsoNow; mode = $connResult.mode })
                $mem.total_prs = [int]$mem.total_prs + 1
                Add-SpineClaimRecord $mem ([ordered]@{ id = $candidate.id; file = $candidate.file; line = $candidate.line; claim_type = $candidate.claim_type; state = 'pr'; run_id = $RunId; pr = $connResult.number; when = Get-IsoNow })
                $runResult.pr = $connResult.url
                Remove-IsolatedWorktree $RepoRoot $worktree.Worktree $worktree.Branch -KeepBranch
            } else {
                Write-LoopLog ('PR creation deferred: ' + $connResult.status + ' - ' + $connResult.reason) 'WARN'
                $mem.connector_unavailable = [int]$mem.connector_unavailable + 1
                Add-SpineClaimRecord $mem ([ordered]@{ id = $candidate.id; file = $candidate.file; line = $candidate.line; claim_type = $candidate.claim_type; state = 'pr_deferred'; run_id = $RunId; pr = $null; when = Get-IsoNow })
                $runResult.pr = 'deferred:' + $connResult.status
                Remove-IsolatedWorktree $RepoRoot $worktree.Worktree $worktree.Branch -KeepBranch
                if ([int]$mem.connector_unavailable -ge 1) {
                    Mark-SpineNeedsHuman ('connector unavailable (' + $connResult.status + '): ' + $connResult.reason)
                    Write-LoopLog 'NEEDS HUMAN: connector unavailable - publish path blocked' 'WARN'
                    $exitCode = 2
                }
            }
        } else {
            Write-LoopLog ('reviewer FAIL for ' + $candidate.id + ': ' + ($checkerResult.reasons -join '; ')) 'ERROR'
            $mem.total_failures = [int]$mem.total_failures + 1
            $mem.consecutive_failures = [int]$mem.consecutive_failures + 1
            Add-SpineClaimRecord $mem ([ordered]@{ id = $candidate.id; file = $candidate.file; line = $candidate.line; claim_type = $candidate.claim_type; state = 'failed'; run_id = $RunId; pr = $null; when = Get-IsoNow })
            [void]$mem.blocked_candidates.Add($candidate.id)
            [void]$runResult.notes.Add('reviewer FAIL: ' + ($checkerResult.reasons -join '; '))
            Remove-IsolatedWorktree $RepoRoot $worktree.Worktree $worktree.Branch
            If ([int]$mem.blocked_candidates.Count -ge [int]$cfg.budget.max_blocked_candidates) {
                Mark-SpineNeedsHuman ('too many blocked candidates (' + $mem.blocked_candidates.Count + ')')
                Write-LoopLog 'NEEDS HUMAN: blocked candidate limit reached' 'WARN'
                $exitCode = 2
            } elseif ([int]$mem.consecutive_failures -ge [int]$cfg.budget.max_consecutive_failures) {
                Mark-SpineNeedsHuman ('reviewer rejected ' + $mem.consecutive_failures + ' consecutive candidates')
                Write-LoopLog 'NEEDS HUMAN: repeated reviewer rejections reached limit' 'WARN'
                $exitCode = 2
            }
        }

        Write-Spine $spinePath
        if ($exitCode -eq 2) { break }
        if (Test-BudgetOverrun) {
            Write-LoopLog 'budget exceeded; remaining candidates deferred' 'BUDGET'
            [void]$runResult.notes.Add('budget exceeded - remaining deferred')
            break
        }
    }

    # ------------------------------------------------------ finally, spine
    $mem.run_counter = [int]$mem.run_counter + 1
    $mem.total_runs = [int]$mem.total_runs + 1
    $mem.total_candidates = [int]$mem.total_candidates + $runResult.candidates_processed
    $mem.last_heartbeat = Get-IsoNow
    if ($exitCode -ne 2) { $mem.last_successful_run = Get-IsoNow }
    $opsUsed = [double](Get-BudgetOps)
    $mem.budget_usage.ops = $opsUsed
    $mem.budget_usage.est_cost_usd = [math]::Round(($opsUsed * [double]$cfg.budget.est_cost_usd_per_op), 6)
    $finishedAt = Get-IsoNow
    [void]$mem.runs.Add([ordered]@{
        run_id               = $RunId
        started              = $finishedAt
        finished             = $finishedAt
        heartbeat            = 'ok'
        candidates_found     = $runResult.candidates_found
        candidates_processed = $runResult.candidates_processed
        maker                = $runResult.maker
        reviewer             = $runResult.reviewer
        pr                   = $runResult.pr
        budget_ops           = [int]$opsUsed
        notes                = $runResult.notes
    })
    $mem.pending = New-Object System.Collections.ArrayList
    [void]$mem.pending.Add('fresh documentation sweep')
    if ($mem.needs_human) { [void]$mem.pending.Add('human review of NEEDS HUMAN state') }
    Write-Spine $spinePath

    Write-LoopLog ("run complete: candidates_processed=$($runResult.candidates_processed) maker=$($runResult.maker) reviewer=$($runResult.reviewer) pr=$($runResult.pr) budget_ops=$opsUsed") 'HEARTBEAT'
    if ($exitCode -ne 2) { $exitCode = 0 }
    Write-Output ('[loop] RUN_SUMMARY ' + (@{ run_id = $RunId; exit = $exitCode; candidates_processed = $runResult.candidates_processed; maker = $runResult.maker; reviewer = $runResult.reviewer; pr = $runResult.pr; needs_human = $mem.needs_human; budget_ops = [int]$opsUsed } | ConvertTo-Json -Compress))
    exit $exitCode
}
catch {
    $errText = $_.Exception.Message
    $stackText = $_.ScriptStackTrace
    if ($RunId) {
        Write-LoopLog ('fatal: ' + $errText + ' | ' + $stackText) 'ERROR'
        Write-Output ('[loop] RUN_SUMMARY ' + (@{ run_id = $RunId; exit = 4; reason = $errText } | ConvertTo-Json -Compress))
    } else {
        Write-Host ('[loop] fatal before run context: ' + $errText)
        Write-Output ('[loop] RUN_SUMMARY ' + (@{ run_id = 'unknown'; exit = 4; reason = $errText } | ConvertTo-Json -Compress))
    }
    [Environment]::Exit(4)
}
finally {
    if ($script:SpineMemory -and $script:SpinePath) {
        try { Write-Spine $script:SpinePath } catch { }
    }
    Release-RunLock
}