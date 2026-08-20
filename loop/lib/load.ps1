# loop-capstone library loader
# Dot-source this FIRST in any executor script.
$script:LibDir = Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $script:LibDir 'util.ps1')
Set-ProcessPath | Out-Null
. (Join-Path $script:LibDir 'config.ps1')
. (Join-Path $script:LibDir 'log.ps1')
. (Join-Path $script:LibDir 'lock.ps1')
. (Join-Path $script:LibDir 'spine.ps1')
. (Join-Path $script:LibDir 'budget.ps1')
. (Join-Path $script:LibDir 'freshness.ps1')
. (Join-Path $script:LibDir 'worktree.ps1')
. (Join-Path $script:LibDir 'maker.ps1')
. (Join-Path $script:LibDir 'checker.ps1')
. (Join-Path $script:LibDir 'connector.ps1')