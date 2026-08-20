# loop-capstone persistent spine (progress.md)
# The loop MUST read progress.md FIRST, before any work. It is the loop's only
# persistent memory (runtime state, not tracked in git). The file has a
# human-readable header plus a machine-readable JSON memory block delimited by
# HTML comments. Writing is atomic (temp file + Move-Item).

$script:SpineMemory = $null
$script:SpinePath = $null
$script:SpineBegin = '<!-- LOOP_MEMORY_START -->'
$script:SpineEnd = '<!-- LOOP_MEMORY_END -->'

function ConvertFrom-ObjToHashtable {
    param($Obj)
    if ($null -eq $Obj) { return $null }
    if ($Obj -is [System.Management.Automation.PSCustomObject]) {
        $h = @{}
        foreach ($prop in $Obj.PSObject.Properties) {
            $raw = $Obj.($prop.Name)
            $isListKey = ($prop.Name -in @('processed_claims', 'blocked_candidates', 'runs', 'prs', 'pending'))
            if ($isListKey) {
                if ($null -eq $raw) {
                    $h[$prop.Name] = New-Object System.Collections.ArrayList
                } elseif ($raw -is [object[]]) {
                    $elems = @($raw | ForEach-Object { ConvertFrom-ObjToHashtable $_ })
                    $h[$prop.Name] = New-Object System.Collections.ArrayList (,($elems))
                } else {
                    $single = @(ConvertFrom-ObjToHashtable $raw)
                    $h[$prop.Name] = New-Object System.Collections.ArrayList (,($single))
                }
                continue
            }
            if ($raw -is [object[]] -and $raw.Count -eq 0) {
                $h[$prop.Name] = New-Object System.Collections.ArrayList
                continue
            }
            $v = ConvertFrom-ObjToHashtable $raw
            if ($v -is [object[]]) {
                $h[$prop.Name] = New-Object System.Collections.ArrayList (,($v))
            } else {
                $h[$prop.Name] = $v
            }
        }
        return $h
    }
    if ($Obj -is [object[]]) {
        $result = @($Obj | ForEach-Object { ConvertFrom-ObjToHashtable $_ })
        if ($null -eq $result) { $result = @() }
        return $result
    }
    return $Obj
}

function New-SpineMemory {
    return @{
        schema               = 1
        loop                 = 'loop-capstone'
        state                = 'OK'
        needs_human          = $false
        needs_human_reason   = $null
        created              = Get-IsoNow
        last_heartbeat       = $null
        last_successful_run  = $null
        run_counter          = 0
        total_runs           = 0
        total_candidates     = 0
        total_passes         = 0
        total_failures       = 0
        total_prs            = 0
        total_human_handoffs = 0
        consecutive_failures = 0
        connector_unavailable = 0
        processed_claims     = New-Object System.Collections.ArrayList
        blocked_candidates   = New-Object System.Collections.ArrayList
        runs                 = New-Object System.Collections.ArrayList
        prs                  = New-Object System.Collections.ArrayList
        budget_usage         = @{ ops = 0; est_cost_usd = 0.0 }
        pending              = New-Object System.Collections.ArrayList
    }
}

function Read-Spine {
    param([string]$SpinePath)
    $script:SpinePath = $SpinePath
    $script:SpineMemory = $null
    if (-not (Test-Path -LiteralPath $SpinePath)) { return $false }
    $text = Read-TextFile $SpinePath
    $pattern = "(?s)$([regex]::Escape($script:SpineBegin))\s*(.*?)\s*$([regex]::Escape($script:SpineEnd))"
    $m = [regex]::Match($text, $pattern)
    if (-not $m.Success) { return $false }
    try {
        $script:SpineMemory = ConvertFrom-ObjToHashtable ($m.Groups[1].Value | ConvertFrom-Json)
    } catch {
        $script:SpineMemory = $null
        return $false
    }
    if ($null -eq $script:SpineMemory) { return $false }
    if (-not $script:SpineMemory.ContainsKey('schema')) { return $false }
    return $true
}

function Initialize-Spine {
    param([string]$SpinePath)
    $script:SpinePath = $SpinePath
    $script:SpineMemory = New-SpineMemory
    $script:SpineMemory.seeded_from_template = $true
    Write-Spine
    return $true
}

function Get-SpineMemory {
    return $script:SpineMemory
}

function Set-SpinePath {
    param([string]$SpinePath)
    $script:SpinePath = $SpinePath
}

function Test-SpineNeedsHuman {
    if ($null -eq $script:SpineMemory) { return $false }
    return ([bool]$script:SpineMemory.needs_human)
}

function Mark-SpineNeedsHuman {
    param([string]$Reason)
    if ($null -eq $script:SpineMemory) { return }
    $script:SpineMemory.needs_human = $true
    $script:SpineMemory.needs_human_reason = $Reason
    $script:SpineMemory.state = 'NEEDS HUMAN'
    $script:SpineMemory.total_human_handoffs = [int]$script:SpineMemory.total_human_handoffs + 1
}

function Reset-SpineNeedsHuman {
    if ($null -eq $script:SpineMemory) { return }
    $script:SpineMemory.needs_human = $false
    $script:SpineMemory.needs_human_reason = $null
    $script:SpineMemory.state = 'OK'
}

function Add-SpineClaimRecord {
    param([hashtable]$Memory, [hashtable]$Record)
    [void]$Memory.processed_claims.Add($Record)
}

function Test-SpineClaimKnown {
    param([hashtable]$Memory, [string]$ClaimId)
    foreach ($c in $Memory.processed_claims) {
        if ($c.id -eq $ClaimId) { return $true }
    }
    return $false
}

function Test-SpineClaimBlocked {
    param([hashtable]$Memory, [string]$ClaimId)
    foreach ($c in $Memory.blocked_candidates) {
        if ($c -eq $ClaimId) { return $true }
    }
    return $false
}

function Format-SpineHeader {
    param([hashtable]$Memory)
    $reason = ''
    if ($Memory.needs_human_reason) { $reason = $Memory.needs_human_reason }
    $created = if ($Memory.created) { $Memory.created } else { 'unknown' }
    return @"
# The Loop — persistent memory (spine)

This file is the loop's ONLY persistent memory. It is read FIRST on every
heartbeat and rewritten after every run. It is runtime state: local to this
machine, intentionally NOT tracked in git (see README -> SPINE).

Created-at-scaffold: $created
State: $($Memory.state)
Needs human: $($Memory.needs_human)
Reason: $reason
Last heartbeat: $($Memory.last_heartbeat)
Last successful run: $($Memory.last_successful_run)
Consecutive failures: $($Memory.consecutive_failures)
Runs so far: $($Memory.total_runs)
Candidates found: $($Memory.total_candidates)
PASS: $($Memory.total_passes)
FAIL: $($Memory.total_failures)
PRs created: $($Memory.total_prs)
Human handoffs: $($Memory.total_human_handoffs)
Budget ops used: $($Memory.budget_usage.ops)
Next planned action: fresh documentation sweep, unless NEEDS HUMAN

"@
}

function Write-Spine {
    param([string]$SpinePath)
    if (-not $SpinePath) { $SpinePath = $script:SpinePath }
    if (-not $SpinePath) { throw 'Write-Spine: no spine path' }
    if ($null -eq $script:SpineMemory) { $script:SpineMemory = New-SpineMemory }
    $json = $script:SpineMemory | ConvertTo-Json -Depth 20
    # ConvertTo-Json emits JSON arrays for ArrayList fine; ensure double-encoding none.
    $header = Format-SpineHeader $script:SpineMemory
    $text = $header + $script:SpineBegin + "`r`n" + $json + "`r`n" + $script:SpineEnd + "`r`n"
    $dir = Split-Path -Parent $SpinePath
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $tmp = $SpinePath + '.tmp'
    Write-TextFile $tmp $text
    if (Test-Path -LiteralPath $SpinePath) { Remove-Item -LiteralPath $SpinePath -Force }
    Move-Item -LiteralPath $tmp -Destination $SpinePath
}