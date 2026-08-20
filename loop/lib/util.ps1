# loop-capstone shared utilities
# Loaded first by every executor. PowerShell 5.1 compatible.

function Read-TextFile {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { throw "File not found: $Path" }
    return [System.IO.File]::ReadAllText($Path)
}

function Write-TextFile {
    param([string]$Path, [string]$Content)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8)
}

function Read-Json {
    param([string]$Path)
    return (Read-TextFile $Path | ConvertFrom-Json)
}

function Get-HashOfString {
    param([string]$Text)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $hash = $sha.ComputeHash($bytes)
    return -join ($hash | ForEach-Object { $_.ToString("x2") })
}

function Normalize-RelPath {
    param([string]$Path)
    $p = $Path -replace '\\', '/'
    $p = $p -replace '^\./', ''
    $p = $p.TrimStart('/')
    return $p
}

function Is-Under {
    param([string]$Path, [string]$Ancestor)
    $norm = Normalize-RelPath $Path
    $anc = Normalize-RelPath $Ancestor
    if ($norm -eq $anc) { return $false }
    return $norm.StartsWith($anc + '/', [System.StringComparison]::OrdinalIgnoreCase)
}

function Set-ProcessPath {
    # Prepend the directories that contain git/gh/python into this process PATH
    # so short command names resolve inside scheduled-task shells.
    $add = @()
    $cmd = Get-Command git -ErrorAction SilentlyContinue
    if ($cmd) { $add += Split-Path -Parent $cmd.Source }
    foreach ($candidate in @(
        'C:\Program Files\Git\cmd',
        'C:\Program Files\Python312',
        "$env:LOCALAPPDATA\Programs\GitHubCLI\bin",
        "$env:APPDATA\Python"
    )) {
        if (Test-Path -LiteralPath $candidate) { $add += $candidate }
    }
    if ($add.Count -gt 0) {
        $env:PATH = (($add -join ';') + ';' + $env:PATH)
    }
}

function Get-ResolvedExe {
    # Returns the full path of an executable if found on PATH or in known locations.
    param([string]$Name, [string[]]$KnownLocations)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source)) { return $cmd.Source }
    foreach ($loc in $KnownLocations) {
        if (Test-Path -LiteralPath $loc) { return $loc }
    }
    return $null
}

function Get-GitPath {
    $candidates = @(
        "$env:ProgramFiles\Git\cmd\git.exe",
        "${env:ProgramFiles(x86)}\Git\cmd\git.exe",
        "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe"
    )
    return Get-ResolvedExe 'git' $candidates
}

function Get-GhPath {
    $candidates = @(
        "$env:LOCALAPPDATA\Programs\GitHubCLI\bin\gh.exe",
        "$env:ProgramFiles\GitHub CLI\gh.exe",
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links\gh.exe"
    )
    return Get-ResolvedExe 'gh' $candidates
}

function Get-PythonPath {
    $candidates = @(
        "$env:ProgramFiles\Python312\python.exe",
        "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe"
    )
    return Get-ResolvedExe 'python' $candidates
}

function ConvertTo-ArgLine {
    # Build a command-line string with each argument double-quoted (Windows
    # ProcessStartInfo.Arguments semantics; ArgumentList is .NET Core only).
    param([string[]]$Arguments)
    $parts = New-Object System.Collections.ArrayList
    foreach ($a in $Arguments) {
        if ($null -eq $a) { continue }
        $escaped = $a -replace '"', '\"'
        [void]$parts.Add('"' + $escaped + '"')
    }
    return ($parts -join ' ')
}

function Invoke-Captured {
    # Runs a command line and returns @{ ExitCode; StdOut; StdErr }
    param([string]$FilePath, [string[]]$Arguments, [string]$WorkingDir)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.Arguments = ConvertTo-ArgLine $Arguments
    if ($WorkingDir) { $psi.WorkingDirectory = $WorkingDir }
    $proc = [System.Diagnostics.Process]::Start($psi)
    $stdout = $proc.StandardOutput.ReadToEnd()
    $stderr = $proc.StandardError.ReadToEnd()
    $proc.WaitForExit()
    return [pscustomobject]@{ ExitCode = $proc.ExitCode; StdOut = $stdout; StdErr = $stderr }
}

function Assert-ZeroExit {
    param([object]$Result, [string]$What)
    if ($Result.ExitCode -ne 0) {
        throw "'$What' failed (exit $($Result.ExitCode)): $($Result.StdErr)$($Result.StdOut)"
    }
    return $Result.StdOut
}