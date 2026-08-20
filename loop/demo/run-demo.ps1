<#
loop-capstone controlled local demonstration (run-demo.ps1)

Runs the REAL pipeline twice, end-to-end, against a throwaway local
bare-remote test double. Never touches GitHub and never submits a fake PR:
   RUN 1  good fix  -> PASS -> PR created in the test double -> spine updated
   RUN 2  bad fix   -> reviewer FAIL -> NO PR -> spine records the failure

The connector is explicitly in 'testdouble' mode here and every artifact says
so. This is a demonstration of the pipeline, not a GitHub event.
#>

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '..\lib\load.ps1')
. (Join-Path $PSScriptRoot '..\lib\testsupport.ps1')
Set-ProcessPath
$null = Initialize-Config
$RealRoot = $global:LoopRepoRoot
$git = Get-GitPath
$demoLines = New-Object System.Collections.ArrayList

function Demo-Note {
    param([string]$Text)
    Write-Host $Text
    [void]$script:demoLines.Add($Text)
}

function Get-GrepLog {
    param([string]$CloneRoot, [string]$Pattern)
    $log = (Get-ChildItem -LiteralPath (Join-Path $CloneRoot 'loop\logs') -Filter '*.log' | Sort-Object Name -Descending | Select-Object -First 1).FullName
    if (-not $log) { return '' }
    $m = Get-Content -LiteralPath $log -Raw | Select-String -Pattern $Pattern -AllMatches
    if ($m.Matches.Count -gt 0) { return $m.Matches[0].Value } 
    return ''
}

$ts = (Get-Date).ToString('yyyyMMdd-HHmmss')
$demoLogPath = Join-Path (Join-Path $RealRoot 'loop\logs') ("demo-$ts.log")
if (-not (Test-Path -LiteralPath (Split-Path -Parent $demoLogPath))) { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $demoLogPath) | Out-Null }

Demo-Note '======================================================'
Demo-Note ' loop-capstone controlled local demonstration'
Demo-Note (' started ' + (Get-IsoNow) + ' (test-double connector only)')
Demo-Note '======================================================'

# ------------------------------------------------------------- RUN 1 (good)
$bare = Reset-TestDoubleOrigin $RealRoot
$clone = New-TestClone $bare 'demo-repo'
$env:LOOP_CONNECTOR_MODE = 'testdouble'
$env:LOOP_TEST_DOUBLE_REMOTE = $bare

Demo-Note ''
Demo-Note '--- RUN 1: good documentation fix (expected PASS -> PR) ---'
Demo-Note '[RUN]         invoking the heartbeat pipeline (run-loop.ps1) in an isolated clone'
$run1 = Invoke-LoopInClone $clone @('-ConnectorMode', 'testdouble', '-Label', 'demo-good', '-MaxCandidates', '1')
$s1 = Get-TestSummary $run1.StdOut
if ($run1.ExitCode -ne 0 -or $null -eq $s1 -or $s1.exit -ne 0) {
    Demo-Note 'DEMO FAILED during RUN 1'
    Demo-Note $run1.StdOut
    Demo-Note $run1.StdErr
    Write-TextFile $demoLogPath ($demoLines -join "`r`n")
    exit 1
}

if (-not (Read-Spine (Join-Path $clone 'progress.md'))) { Initialize-Spine (Join-Path $clone 'progress.md') }
$mem1 = Get-SpineMemory
Demo-Note ('[SPINE READ]  state=' + $mem1.state + ' last_heartbeat=' + $mem1.last_heartbeat + ' prior_runs=' + ($mem1.total_runs - 1))
$claims = Read-Json (Join-Path $clone 'loop\logs\last-claims.json')
if ($claims -is [array] -and $claims.Count -gt 0) {
    $c = $claims[0]
    Demo-Note ('[CANDIDATE]   ' + $c.claim_type + ' stale value "' + $c.found + '" -> "' + $c.expected + '" in ' + $c.file + ':' + $c.line)
} else {
    Demo-Note '[CANDIDATE]   none found (exit 0, nothing to do)'
}
$wtLine = Get-GrepLog $clone 'worktree created'
Demo-Note ('[WORKTREE]    ' + $wtLine)
$makerLine = Get-GrepLog $clone 'maker ok'
Demo-Note ('[MAKER]       ' + $makerLine)
$reviewerLine = Get-GrepLog $clone 'reviewer PASS'
Demo-Note ('[CHECKER]     ' + $reviewerLine)
if ($s1.pr) { Demo-Note ('[PR]          created -> ' + $s1.pr + ' (test-double mode)') } else { Demo-Note '[PR]          none' }
Demo-Note ('[SPINE UPDATE] reviewer=' + $s1.reviewer + ' pr=' + $s1.pr + ' needs_human=' + $s1.needs_human + ' budget_ops=' + $s1.budget_ops)

$pullRefs1 = @(((Invoke-Captured $git @('-C', $bare, 'for-each-ref', '--format=%(refname)', 'refs/pull/*/head')).StdOut | Where-Object { $_ }))
if ($pullRefs1.Count -lt 1) { throw 'DEMO: RUN 1 PASS did not create a pull ref in the test double' }

# ------------------------------------------------------------- RUN 2 (bad)
$cloneBad = New-TestClone $bare 'demo-bad'
Set-TestForceBadFix $true

Demo-Note ''
Demo-Note '--- RUN 2: deliberately bad documentation change ---'
Demo-Note '          (maker injects a wrong value; reviewer must FAIL; NO PR)'
$run2 = Invoke-LoopInClone $cloneBad @('-ConnectorMode', 'testdouble', '-Label', 'demo-bad', '-MaxCandidates', '1')
$s2 = Get-TestSummary $run2.StdOut
if ($null -eq $s2 -or $s2.exit -gt 2) {
    Demo-Note 'DEMO FAILED during RUN 2'
    Demo-Note $run2.StdOut
    Demo-Note $run2.StdErr
    Write-TextFile $demoLogPath ($demoLines -join "`r`n")
    exit 1
}
$badMaker = Get-GrepLog $cloneBad 'maker ok'
Demo-Note ('[MAKER]       ' + $badMaker + '   <-- bad change applied')
$badReviewer = Get-GrepLog $cloneBad 'reviewer FAIL'
Demo-Note ('[CHECKER]     ' + $badReviewer + '   <-- independent reviewer rejects')
if ($s2.pr) { Demo-Note ('[PR]          UNEXPECTED: ' + $s2.pr) } else { Demo-Note '[PR]          NO PR (reviewer FAIL blocks the connector)' }
if (-not (Read-Spine (Join-Path $cloneBad 'progress.md'))) { Initialize-Spine (Join-Path $cloneBad 'progress.md') }
$mem2 = Get-SpineMemory
Demo-Note ('[SPINE UPDATE] records failure: consecutive_failures=' + $mem2.consecutive_failures + ' failed_claims=' + $mem2.total_failures + ' needs_human=' + $mem2.needs_human)
$pullRefs2 = @(((Invoke-Captured $git @('-C', $bare, 'for-each-ref', '--format=%(refname)', 'refs/pull/*/head')).StdOut | Where-Object { $_ }))
if ($pullRefs2.Count -ne $pullRefs1.Count) {
    throw 'DEMO: RUN 2 FAIL incorrectly created a pull ref'
}
Set-TestForceBadFix $false

Demo-Note ''
Demo-Note '======================================================'
Demo-Note ' DEMO COMPLETE'
Demo-Note ('  good fix  -> reviewer PASS -> ' + $pullRefs1.Count + ' pull ref(s) in test double')
Demo-Note '  bad  fix  -> reviewer FAIL -> 0 additional pull refs'
Demo-Note '  connector ran ONLY in local test-double mode; no GitHub event was fabricated.'
Demo-Note ('  full demo transcript saved to ' + $demoLogPath)
Demo-Note '======================================================'
Write-TextFile $demoLogPath ($demoLines -join "`r`n")
exit 0