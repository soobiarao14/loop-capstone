# loop-capstone test support (tests + demo only, never used by the heartbeat)
# Builds a throwaway local bare repository ("test double" origin) and clones it,
# so the REAL pipeline logic runs end-to-end without touching GitHub.

function Reset-TestDoubleOrigin {
    param([string]$RealRepoRoot)
    $git = Get-GitPath
    $bare = (Join-Path (Join-Path (Join-Path $RealRepoRoot 'loop') 'tests') 'tmp\origin-test-double.git')
    if (Test-Path -LiteralPath $bare) { Remove-Item -LiteralPath $bare -Recurse -Force }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $bare) | Out-Null
    $init = Invoke-Captured $git @('init', '--bare', '--initial-branch=main', $bare)
    if ($init.ExitCode -ne 0) { throw "test double init failed: $($init.StdErr)$($init.StdOut)" }
    # Push the real repository's current main into the test double.
    $push = Invoke-Captured $git @('-C', $RealRepoRoot, 'push', $bare, 'main')
    if ($push.ExitCode -ne 0) { throw "test double seed failed: $($push.StdErr)$($push.StdOut)" }
    return $bare
}

function New-TestClone {
    param([string]$Bare, [string]$Name)
    $git = Get-GitPath
    $realRoot = $global:LoopRepoRoot
    $tmp = Join-Path (Join-Path (Join-Path $realRoot 'loop') 'tests') 'tmp'
    if (-not (Test-Path -LiteralPath $tmp)) { New-Item -ItemType Directory -Force -Path $tmp | Out-Null }
    $clone = Join-Path $tmp $Name
    if (Test-Path -LiteralPath $clone) { Remove-Item -LiteralPath $clone -Recurse -Force }
    $cl = Invoke-Captured $git @('clone', $bare, $clone)
    if ($cl.ExitCode -ne 0) { throw "test clone failed: $($cl.StdErr)$($cl.StdOut)" }
    # Environment for the run in the clone
    $env:LOOP_CONNECTOR_MODE = 'testdouble'
    $env:LOOP_TEST_DOUBLE_REMOTE = $bare
    Remove-Item Env:LOOP_TEST_FORCE_BAD_FIX -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath (Join-Path $clone 'loop\.disabled')) { Remove-Item (Join-Path $clone 'loop\.disabled') -Force }
    return $clone
}

function Set-TestForceBadFix {
    param([bool]$Enabled = $true)
    if ($Enabled) { $env:LOOP_TEST_FORCE_BAD_FIX = '1' } else { Remove-Item Env:LOOP_TEST_FORCE_BAD_FIX -ErrorAction SilentlyContinue }
}

function Invoke-LoopInClone {
    param([string]$CloneRoot, [string[]]$ExtraArgs = @())
    $git = Get-GitPath
    $ps = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $loopScript = Join-Path $CloneRoot 'loop\run-loop.ps1'
    $args = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $loopScript)
    $args += $ExtraArgs
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ps
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.WorkingDirectory = $CloneRoot
    foreach ($parent in @('PATH', 'SystemRoot', 'LOCALAPPDATA', 'ProgramFiles', 'ProgramFiles(x86)', 'APPDATA', 'USERPROFILE')) {
        $pv = $env:$parent
        if ($pv) { $psi.EnvironmentVariables[$parent] = $pv }
    }
    foreach ($k in @('LOOP_CONNECTOR_MODE', 'LOOP_TEST_DOUBLE_REMOTE', 'LOOP_TEST_FORCE_BAD_FIX', 'LOOP_MAX_TOTAL_WORK', 'LOOP_MAX_CANDIDATES', 'LOOP_MAX_CONSECUTIVE_FAILURES')) {
        $v = $env:$k
        if ($v) { $psi.EnvironmentVariables[$k] = $v }
    }
    # ensure PATH for git inside the child
    $psi.EnvironmentVariables['PATH'] = $env:PATH
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    return [pscustomobject]@{ ExitCode = $proc.ExitCode; StdOut = $stdout; StdErr = $stderr }
}

function Get-TestSummary {
    param([string]$StdOut)
    foreach ($line in ($StdOut.Split("`n") | Where-Object { $_ -like '^\[loop\] RUN_SUMMARY' })) {
        $line -match 'RUN_SUMMARY\s+(.+)$' | Out-Null
        if ($Matches[1]) { return ($Matches[1] | ConvertFrom-Json) }
    }
    foreach ($line in ($StdOut.Split("`n"))) {
        if ($line -match 'RUN_SUMMARY\s+(\{[^{\n]+\})') { return ($Matches[1] | ConvertFrom-Json) }
    }
    return $null
}