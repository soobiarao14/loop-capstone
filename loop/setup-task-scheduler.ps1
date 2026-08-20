<#
loop-capstone Windows Task Scheduler setup

Creates (or removes) the daily heartbeat task that invokes
loop\run-heartbeat.cmd, and controls the loop/.disabled flag.

Usage:
  powershell -NoProfile -ExecutionPolicy Bypass -File loop\setup-task-scheduler.ps1 -Enable
  powershell -NoProfile -ExecutionPolicy Bypass -File loop\setup-task-scheduler.ps1 -Disable
  powershell -NoProfile -ExecutionPolicy Bypass -File loop\setup-task-scheduler.ps1 -Enable -Time 04:30
#>
param(
    [switch]$Enable,
    [switch]$Disable,
    [string]$Time = '04:00',
    [switch]$Force
)

Set-StrictMode -Version 2.0
$TaskName = 'LoopDocsFreshnessHeartbeat'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = Split-Path -Parent $here
$cmd = Join-Path $here 'run-heartbeat.cmd'
$disabledFlag = Join-Path $here '.disabled'

function Invoke-Schtasks {
    param([string[]]$Arguments)
    $p = Start-Process -FilePath schtasks.exe -ArgumentList $Arguments -NoNewWindow -Wait -PassThru -RedirectStandardOutput "$env:TEMP\schtasks.out" -RedirectStandardError "$env:TEMP\schtasks.err"
    $out = Get-Content "$env:TEMP\schtasks.out" -Raw -ErrorAction SilentlyContinue
    $err = Get-Content "$env:TEMP\schtasks.err" -Raw -ErrorAction SilentlyContinue
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $out; Err = $err }
}

if ($Disable) {
    $r = Invoke-Schtasks @('/Change', '/TN', $TaskName, '/DISABLE')
    if ($r.ExitCode -ne 0 -and -not ($r.Out -match 'no task' -or $r.Err -match 'no task')) {
        Write-Host ("WARN: schtasks disable: $($r.Out)$($r.Err)")
    }
    if (-not (Test-Path -LiteralPath $disabledFlag)) { New-Item -ItemType File -Path $disabledFlag | Out-Null }
    Write-Host ("[loop] heartbeat disabled. flag=$disabledFlag")
    exit 0
}

# Enable path
if (Test-Path -LiteralPath $disabledFlag) { Remove-Item -LiteralPath $disabledFlag -Force }
$stateSched = Invoke-Schtasks @('/Query', '/TN', $TaskName)
$exists = ($stateSched.ExitCode -eq 0)
if ($exists -and -not $Force) {
    Write-Host ("[loop] task '$TaskName' already exists (use -Force to recreate).")
    exit 0
}
$tr = '"' + $cmd + '"'
$r = Invoke-Schtasks @('/Create', '/TN', $TaskName, '/TR', $tr, '/SC', 'DAILY', '/ST', $Time, '/RL', 'LIMITED', '/F')
if ($r.ExitCode -ne 0) {
    Write-Host ("[loop] FAILED to create scheduled task: $($r.Out)$($r.Err)")
    exit 1
}
$q = Invoke-Schtasks @('/Query', '/TN', $TaskName, '/V', '/FO', 'LIST')
Write-Host "[loop] scheduled task '$TaskName' created"
Write-Host "[loop] runs daily at $Time via $cmd"
Write-Host "[loop] repo root: $RepoRoot"
Write-Host ("[loop] disable anytime with: loop\setup-task-scheduler.ps1 -Disable  (or delete $disabledFlag + schtasks /Change /TN $TaskName /DISABLE)")
Write-Host $q.Out
exit 0