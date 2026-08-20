# loop-capstone configuration loader
# Loads loop/config.json, applies LOOP_* environment overrides, and resolves
# every path relative to the repository root.

$global:LoopConfig = $null
$global:LoopRepoRoot = $null

function Get-RepoRoot {
    # The repository root is the parent of the "loop" directory that contains
    # this script, unless LOOP_REPO_ROOT is set explicitly.
    if ($env:LOOP_REPO_ROOT) {
        $root = [System.IO.Path]::GetFullPath($env:LOOP_REPO_ROOT)
        return $root
    }
    $here = $PSScriptRoot
    return (Split-Path -Parent (Split-Path -Parent $here))
}

function Join-RepoPath {
    param([string]$Rel)
    if ([string]::IsNullOrWhiteSpace($Rel)) { return $global:LoopRepoRoot }
    $p = Join-Path $global:LoopRepoRoot $Rel
    return [System.IO.Path]::GetFullPath($p)
}

function Resolve-EnvOverride {
    param([string]$Name, [object]$Current)
    $envName = 'LOOP_' + $Name
    $val = [Environment]::GetEnvironmentVariable($envName)
    if (-not $val) { return $Current }
    if ($Current -is [int]) { return [int]$val }
    if ($Current -is [bool]) { return $val -in @('1','true','yes') }
    return $val
}

function Initialize-Config {
    $global:LoopRepoRoot = Get-RepoRoot
    $cfgPath = Join-RepoPath 'loop\config.json'
    $cfg = Read-Json $cfgPath

    $cfg.budget.max_candidates_per_heartbeat   = Resolve-EnvOverride 'MAX_CANDIDATES'             $cfg.budget.max_candidates_per_heartbeat
    $cfg.budget.max_maker_attempts_per_candidate = Resolve-EnvOverride 'MAX_MAKER_ATTEMPTS'         $cfg.budget.max_maker_attempts_per_candidate
    $cfg.budget.max_reviewer_attempts_per_candidate = Resolve-EnvOverride 'MAX_REVIEWER_ATTEMPTS'  $cfg.budget.max_reviewer_attempts_per_candidate
    $cfg.budget.max_total_work_per_run          = Resolve-EnvOverride 'MAX_TOTAL_WORK'             $cfg.budget.max_total_work_per_run
    $cfg.budget.max_consecutive_failures         = Resolve-EnvOverride 'MAX_CONSECUTIVE_FAILURES'  $cfg.budget.max_consecutive_failures
    $cfg.budget.max_worktree_age_hours           = Resolve-EnvOverride 'MAX_WORKTREE_AGE_HOURS'    $cfg.budget.max_worktree_age_hours
    $cfg.loop.cadence_minutes                    = Resolve-EnvOverride 'CADENCE_MINUTES'           $cfg.loop.cadence_minutes
    $cfg.loop.max_run_minutes                    = Resolve-EnvOverride 'MAX_RUN_MINUTES'           $cfg.loop.max_run_minutes

    # A "force bad fix" injection is strictly test/demo only. It is detected
    # from the environment so a scheduled production run can never enable it.
    $cfg.loop | Add-Member -NotePropertyName test_force_bad_fix -NotePropertyValue ($env:LOOP_TEST_FORCE_BAD_FIX -eq '1') -Force
    $mode = $env:LOOP_CONNECTOR_MODE
    if (-not $mode) { $mode = 'auto' }
    $cfg.loop | Add-Member -NotePropertyName connector_mode -NotePropertyValue $mode -Force

    $global:LoopConfig = $cfg
    return $cfg
}