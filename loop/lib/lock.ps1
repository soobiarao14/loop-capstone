# loop-capstone heartbeat lock
# Prevents two heartbeat instances from running at the same time.
# Uses an exclusive file handle: if another live process holds the handle,
# acquisition fails; an abandoned lock file (from a crashed process) is
# automatically re-taken because the OS releases the handle on process death.

$script:LockStream = $null
$script:LockFilePath = $null

function Acquire-RunLock {
    param([string]$LockFile, [int]$TimeoutSec = 30)
    if ($script:LockStream) { return $true }
    $dir = Split-Path -Parent $LockFile
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $stream = $null
    while ($null -eq $stream -and (Get-Date) -lt $deadline) {
        try {
            $stream = [System.IO.File]::Open($LockFile, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        } catch {
            Start-Sleep -Milliseconds 750
        }
    }
    if ($null -eq $stream) { return $false }
    $info = @{ pid = $PID; host = $env:COMPUTERNAME; runid = $script:LogRunLabel; started = (Get-Date).ToString('o') } | ConvertTo-Json -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($info)
    try {
        $stream.SetLength(0)
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush()
    } catch { }
    $script:LockStream = $stream
    $script:LockFilePath = $LockFile
    return $true
}

function Release-RunLock {
    if ($script:LockStream) {
        try { $script:LockStream.Dispose() } catch { }
        $script:LockStream = $null
    }
    if ($script:LockFilePath -and (Test-Path -LiteralPath $script:LockFilePath)) {
        try { Remove-Item -LiteralPath $script:LockFilePath -Force -ErrorAction SilentlyContinue } catch { }
    }
    $script:LockFilePath = $null
}