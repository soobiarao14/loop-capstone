# loop-capstone logging
# Every run writes an aggregate loop.log plus a per-run log file
# (loop/logs/<run-id>.log). Secrets are redacted on the way in.

$script:LogRunLabel = $null
$script:LogRunFile = $null
$script:LogAggregate = $null

function Set-LogContext {
    param([string]$RunId, [string]$RunLogPath, [string]$AggregatePath)
    $script:LogRunLabel = $RunId
    $script:LogRunFile = $RunLogPath
    $script:LogAggregate = $AggregatePath
}

function Get-IsoNow {
    return (Get-Date).ToString("yyyy-MM-ddTHH:mm:ss")
}

function Redact-Text {
    param([string]$Text)
    $secrets = @()
    foreach ($name in @('GH_TOKEN','GITHUB_TOKEN','LOOP_GH_TOKEN')) {
        $v = [Environment]::GetEnvironmentVariable($name)
        if ($v) { $secrets += $v }
    }
    foreach ($s in ($secrets | Select-Object -Unique)) {
        if ($s) { $Text = $Text.Replace($s, '[REDACTED]') }
    }
    $Text = $Text -replace 'ghp_[A-Za-z0-9]{20,}', '[REDACTED_TOKEN]'
    $Text = $Text -replace 'github_pat_[A-Za-z0-9_]{30,}', '[REDACTED_TOKEN]'
    $Text = $Text -replace '(github_pat_|ghp_|gho_|ghu_)([A-Za-z0-9_\-]+)', '$1[REDACTED]'
    return $Text
}

function Append-LogLine {
    param([string]$Level, [string]$Message)
    $safe = Redact-Text $Message
    $ts = Get-IsoNow
    $label = 'loop'
    if ($script:LogRunLabel) { $label = $script:LogRunLabel } else { $label = Get-IsoNow }
    $line = "[$ts] [$Level] [$label] $safe"
    if ($script:LogRunFile) {
        Write-TextFile $script:LogRunFile ((Read-TextFile $script:LogRunFile) + "`r`n" + $line)
    }
    if ($script:LogAggregate) {
        Write-TextFile $script:LogAggregate ((Read-TextFile $script:LogAggregate) + "`r`n" + $line)
    } else {
        Write-Output $line
    }
}

function Write-LoopLog {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('INFO','WARN','ERROR','OK','HEARTBEAT','BUDGET')][string]$Level = 'INFO'
    )
    Append-LogLine $Level $Message
}