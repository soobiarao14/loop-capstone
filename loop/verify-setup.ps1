<#
loop-capstone day-0 baseline verification (verify-setup.ps1)

Checks the environment required for a real unattended run and writes
loop/setup-status.json (gitignored). Hard failures (git, worktree, main,
config, spine, logs) should be resolved before enabling the heartbeat.
GitHub readiness is reported but can be a soft failure at build time; it must
be resolved before enabling the real connector.
#>
param([switch]$Quiet)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'SilentlyContinue'

. (Join-Path $PSScriptRoot 'lib\load.ps1')
Set-ProcessPath
$null = Initialize-Config
$RealRoot = $global:LoopRepoRoot
$git = Get-GitPath

$results = New-Object System.Collections.ArrayList
function Add-Check {
    param([string]$Name, [string]$Status, [string]$Detail, [bool]$Hard = $true)
    [void]$results.Add([pscustomobject]@{ name = $Name; status = $Status; detail = $Detail; hard = $Hard })
    $color = if ($Status -eq 'PASS') { 'Green' } elseif ($Status -eq 'WARN') { 'Yellow' } else { 'Red' }
    if (-not $Quiet) { Write-Host ("{0,-34} {1,-6} {2}" -f $Name, $Status, $Detail) -ForegroundColor $color }
}

if (-not $git) { Add-Check 'git' 'FAIL' 'git executable not found'; exit 1 }
$repoCheck = Invoke-Captured $git @('-C', $RealRoot, 'rev-parse', '--git-dir')
if ($repoCheck.ExitCode -eq 0) { Add-Check 'repository' 'PASS' $RealRoot } else { Add-Check 'repository' 'FAIL' 'not a git repository' }
$mainCheck = Invoke-Captured $git @('-C', $RealRoot, 'rev-parse', '--verify', '--quiet', 'refs/heads/main')
if ($mainCheck.ExitCode -eq 0) {
    Add-Check 'main branch' 'PASS' ((Invoke-Captured $git @('-C', $RealRoot, 'rev-parse', '--short=7', 'main')).StdOut.Trim())
} else { Add-Check 'main branch' 'FAIL' 'main missing' }
$wtOk = (Invoke-Captured $git @('-C', $RealRoot, 'worktree', 'list')).ExitCode -eq 0
if ($wtOk) { Add-Check 'git worktree' 'PASS' 'worktree command functional' } else { Add-Check 'git worktree' 'FAIL' 'worktree unsupported' }
$python = Get-PythonPath
if ($python) { Add-Check 'python' 'PASS' $python } else { Add-Check 'python' 'WARN' 'python not found (doc checks may be skipped)' $false }

$gh = Get-GhPath
if ($gh) {
    Add-Check 'gh CLI' 'PASS' $gh
    $auth = Invoke-Captured $gh @('auth', 'status', '--hostname', 'github.com')
    $authText = ($auth.StdOut + $auth.StdErr)
    if ($auth.ExitCode -eq 0 -and $authText -match 'logged in' -and $authText -notmatch 'not logged') {
        Add-Check 'gh auth' 'PASS' 'authenticated to github.com'
    } else {
        Add-Check 'gh auth' 'FAIL' 'run: gh auth login (required before enabling the heartbeat)'
    }
} else {
    Add-Check 'gh CLI' 'FAIL' 'gh not found - install GitHub CLI'
}
$originUrl = ((Invoke-Captured $git @('-C', $RealRoot, 'config', '--get', 'remote.origin.url')).StdOut).Trim()
if ($originUrl) { Add-Check 'origin remote' 'PASS' $originUrl } else { Add-Check 'origin remote' 'FAIL' 'no remote set (git remote add origin <url> && git push -u origin main)' }

if ($global:LoopConfig) {
    Add-Check 'loop config' 'PASS' 'loop/config.json parsed'
} else {
    try { Initialize-Config; Add-Check 'loop config' 'PASS' 'loop/config.json parsed' } catch { Add-Check 'loop config' 'FAIL' ($_.Exception.Message) }
}

$spinePath = Join-Path $RealRoot 'progress.md'
$spineOk = Read-Spine $spinePath
if (-not (Test-Path -LiteralPath $spinePath)) {
    Initialize-Spine $spinePath
    Add-Check 'spine progress.md' 'PASS' 'initialised baseline'
} elseif ($spineOk) {
    $mem = Get-SpineMemory
    Add-Check 'spine progress.md' 'PASS' ("state=$($mem.state) needs_human=$($mem.needs_human)") 
} else {
    Add-Check 'spine progress.md' 'FAIL' 'memory block unreadable'
}

$logDir = Join-Path $RealRoot 'loop\logs'
try {
    $probe = Join-Path $logDir 'setup-probe.log'
    Write-TextFile $probe 'probe'
    Remove-Item -LiteralPath $probe -Force
    Add-Check 'loop/logs' 'PASS' 'writable'
} catch { Add-Check 'loop/logs' 'FAIL' 'not writable' }

$mode = Resolve-ConnectorMode 'auto' $RealRoot
Add-Check 'connector mode' 'INFO' "resolved mode=$mode (production must be 'gh')" $false

$json = $results | ForEach-Object {
    [ordered]@{ name = $_.name; status = $_.status; detail = $_.detail; hard = $_.hard }
}
Write-TextFile (Join-Path $RealRoot 'loop\setup-status.json') ($json | ConvertTo-Json -Depth 4)

$fails = @($results | Where-Object { $_.status -eq 'FAIL' -and $_.hard })
if ($fails.Count -gt 0) {
    Write-Host ''
    Write-Host ("[loop] setup has $($fails.Count) hard failure(s). Fix before enabling the heartbeat.") -ForegroundColor Red
    Write-Host '[loop] GitHub credentials must be configured before enabling the REAL connector (see RUNBOOK DAY 0).' -ForegroundColor Yellow
    exit 1
}
Write-Host '[loop] setup baseline OK' -ForegroundColor Green
exit 0