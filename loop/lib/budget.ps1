# loop-capstone budget guards
# Tracks per-run operation count and wall-clock time against configured limits.
# When the budget is exceeded the loop must stop safely, log, and update the
# spine. Nobody retries forever.

$script:BudgetState = $null

function Initialize-Budget {
    param($MaxOps, [int]$MaxMinutes)
    $script:BudgetState = @{
        ops        = 0
        started    = (Get-Date)
        max_ops    = $MaxOps
        max_minutes = $MaxMinutes
    }
}

function Use-BudgetOp {
    param([int]$Count = 1)
    if ($null -eq $script:BudgetState) { Initialize-Budget 12 15 }
    $script:BudgetState.ops += $Count
}

function Get-BudgetOps {
    if ($null -eq $script:BudgetState) { return 0 }
    return [int]$script:BudgetState.ops
}

function Test-BudgetOverrun {
    # Returns $true when the run must stop.
    if ($null -eq $script:BudgetState) { return $false }
    if ([int]$script:BudgetState.ops -ge [int]$script:BudgetState.max_ops) {
        return 'ops'
    }
    $elapsed = (Get-Date) - $script:BudgetState.started
    if ($elapsed.TotalMinutes -ge $script:BudgetState.max_minutes) {
        return 'time'
    }
    return $false
}