# loop-capstone budget guards
# Tracks per-run operation count and wall-clock time against configured limits.
# When the budget is exceeded the loop must stop safely, log, and update the
# spine. Nobody retries forever.

$script:LoopBudgetState = $null

function Initialize-Budget {
    param($MaxOps, [int]$MaxMinutes)
    $script:LoopBudgetState = @{
        ops        = 0
        started    = (Get-Date)
        max_ops    = $MaxOps
        max_minutes = $MaxMinutes
    }
}

function Use-BudgetOp {
    param([int]$Count = 1)
    if ($null -eq $script:LoopBudgetState) { Initialize-Budget 12 15 }
    $script:LoopBudgetState.ops += $Count
}

function Get-BudgetOps {
    if ($null -eq $script:LoopBudgetState) { return 0 }
    return [int]$script:LoopBudgetState.ops
}

function Test-BudgetOverrun {
    # Returns 'ops', 'time' or $false.
    if ($null -eq $script:LoopBudgetState) { return $false }
    if ([int]$script:LoopBudgetState.ops -ge [int]$script:LoopBudgetState.max_ops) {
        return 'ops'
    }
    $elapsed = (Get-Date) - $script:LoopBudgetState.started
    if ($elapsed.TotalMinutes -ge $script:LoopBudgetState.max_minutes) {
        return 'time'
    }
    return $false
}