# loop-capstone freshness chore
# Reads ground truth from the repository, scans documentation under docs/,
# extracts verifiable claims, and identifies stale claims as candidates.
# Only claims whose correct value can be derived from ground truth are made
# auto-fixable candidates. Everything else is REPORTED but never auto-fixed
# (no speculative documentation work).

function Get-GroundTruth {
    param([string]$RepoRoot)
    $app = Join-Path $RepoRoot 'app'

    $version = $null
    $versionFile = Join-Path $app 'version.json'
    if (Test-Path -LiteralPath $versionFile) {
        $version = (Read-Json $versionFile).version
    }

    $port = $null
    $configFile = Join-Path $app 'config.example.yml'
    if (Test-Path -LiteralPath $configFile) {
        foreach ($raw in ((Read-TextFile $configFile) -split "\r?\n")) {
            if ($raw -match '^\s*port\s*:\s*(\d+)\s*$') { $port = $Matches[1] }
        }
    }

    $routes = New-Object System.Collections.ArrayList
    $routesFile = Join-Path $app 'routes.json'
    if (Test-Path -LiteralPath $routesFile) {
        $data = Read-Json $routesFile
        foreach ($r in $data.routes) {
            [void]$routes.Add([pscustomobject]@{ path = $r.path; method = $r.method })
        }
    }

    $envVars = @{}
    $codeRoot = Join-Path $RepoRoot 'app\src'
    if (Test-Path -LiteralPath $codeRoot) {
        foreach ($py in (Get-ChildItem -LiteralPath $codeRoot -Recurse -Filter *.py)) {
            $text = Read-TextFile $py.FullName
            foreach ($match in [regex]::Matches($text, "os\.(?:environ\.get|getenv)\(['""]([A-Za-z0-9_]+)['""]")) {
                $envVars[$match.Groups[1].Value] = $true
            }
        }
    }

    $pyEntrypoints = New-Object System.Collections.ArrayList
    if (Test-Path -LiteralPath $codeRoot) {
        foreach ($py in (Get-ChildItem -LiteralPath $codeRoot -Recurse -Filter *.py)) {
            $rel = Normalize-RelPath ((Resolve-Path $py.FullName).Path.Substring((Resolve-Path $RepoRoot).Path.Length))
            $rel = $rel.TrimStart('/').TrimStart('\')
            [void]$pyEntrypoints.Add($rel)
        }
    }

    return [pscustomobject]@{
        version        = $version
        port           = $port
        routes         = $routes
        routeKeys      = ($routes | ForEach-Object { ($_.path + ' ' + $_.method).ToLowerInvariant() })
        envVars        = $envVars
        pyEntrypoints  = $pyEntrypoints
        versionFile    = $versionFile
        configFile     = $configFile
        routesFile     = $routesFile
    }
}

function New-Claim {
    param([string]$File, [int]$Line, [string]$Type, [string]$Found, [string]$Expected, [string]$LineText, [bool]$Fixable, [string]$Note)
    $idSource = "$File|$Line|$Type|$Expected"
    return [pscustomobject]@{
        id        = Get-HashOfString $idSource
        file      = $File
        line      = $Line
        claim_type = $Type
        found     = $Found
        expected  = $Expected
        line_text = $LineText
        fixable   = $Fixable
        note      = $Note
    }
}

function Get-DocFiles {
    param([string]$RepoRoot)
    $files = New-Object System.Collections.ArrayList
    $docsRoot = Join-Path $RepoRoot 'docs'
    if (-not (Test-Path -LiteralPath $docsRoot)) { return $files }
    foreach ($f in (Get-ChildItem -LiteralPath $docsRoot -Recurse -Filter *.md)) {
        $rel = $f.FullName.Substring((Resolve-Path $RepoRoot).Path.Length).TrimStart('\', '/')
        [void]$files.Add($rel)
    }
    return $files
}

function Get-FileTextLine {
    param([string]$RepoRoot, [string]$RelFile, [int]$LineNumber)
    $full = Join-Path $RepoRoot ($RelFile -replace '/', '\')
    if (-not (Test-Path -LiteralPath $full)) { return $null }
    $lines = (Read-TextFile $full) -split "\r?\n"
    if ($LineNumber -le 0 -or $LineNumber -gt $lines.Count) { return $null }
    return $lines[$LineNumber - 1]
}

function Resolve-MissingPythonReference {
    # When a doc references a python file that does not exist, the correct
    # value is the ground-truth entrypoint in the same directory - but only if
    # it is unambiguous.
    param([string]$MissingPath, [object]$GroundTruth)
    $norm = Normalize-RelPath $MissingPath
    if (-not $norm.StartsWith('app/', [System.StringComparison]::OrdinalIgnoreCase)) { return $null }
    if (-not $norm.EndsWith('.py', [System.StringComparison]::OrdinalIgnoreCase)) { return $null }
    $dir = Normalize-RelPath (Split-Path $norm -Parent)
    $candidates = @($GroundTruth.pyEntrypoints | Where-Object {
        $other = (Normalize-RelPath $_)
        $other.StartsWith($dir + '/', [System.StringComparison]::OrdinalIgnoreCase)
    })
    if ($candidates.Count -eq 1) { return $candidates[0] }
    # Prefer the canonical service entrypoint (documented in the skill) when it
    # lives in the same directory as the stale reference.
    $server = @($candidates | Where-Object { $_.EndsWith('server.py', [System.StringComparison]::OrdinalIgnoreCase) })
    if ($server.Count -eq 1) { return $server[0] }
    return $null
}

function Extract-ClaimsFromDoc {
    param([string]$RepoRoot, [string]$RelDoc, [object]$GroundTruth)
    $claims = New-Object System.Collections.ArrayList
    $full = Join-Path $RepoRoot ($RelDoc -replace '/', '\')
    if (-not (Test-Path -LiteralPath $full)) { return $claims }
    Get-Content -LiteralPath $full -Encoding UTF8 | ForEach-Object -Begin { $n = 0 } -Process {
        $n++
        $line = $_
        $relDocN = $RelDoc

        # --- version claims ---
        if ($line -match '(?i)\b(?:version|v)\s*[:=]\s*(\d+\.\d+\.\d+)\b') {
            $found = $Matches[1]
            if ($found -ne $GroundTruth.version) {
                [void]$claims.Add((New-Claim $relDocN $n 'version' $found $GroundTruth.version $line $true 'version drift'))
            }
        } elseif ($line -match '(loop-docs-cleaner)\s+(\d+\.\d+\.\d+)\b') {
            $found = $Matches[2]
            if ($found -ne $GroundTruth.version) {
                [void]$claims.Add((New-Claim $relDocN $n 'version' $found $GroundTruth.version $line $true 'version drift'))
            }
        }

        # --- port claims ---
        if ($line -match '(?i)\bport\s*[:=]\s*(\d{2,5})\b') {
            $found = $Matches[1]
            if ($found -ne $GroundTruth.port) {
                [void]$claims.Add((New-Claim $relDocN $n 'port' $found $GroundTruth.port $line $true 'port drift'))
            }
        } elseif ($line -match '(?i)\bon port\s+(\d{2,5})\b') {
            $found = $Matches[1]
            if ($found -ne $GroundTruth.port) {
                [void]$claims.Add((New-Claim $relDocN $n 'port' $found $GroundTruth.port $line $true 'port drift'))
            }
        } elseif ($line -match '(?i)\bport\s+(\d{2,5})\b') {
            $found = $Matches[1]
            if ($found -ne $GroundTruth.port) {
                [void]$claims.Add((New-Claim $relDocN $n 'port' $found $GroundTruth.port $line $true 'port drift'))
            }
        }

        # --- command / pip references ---
        if ($line -match '(?i)(?:python|python3|pip)\s+(?:install\s+-r\s+)?((?:app|docs)/[A-Za-z0-9_./\-]+\.(?:py|txt|json|yml))') {
            $ref = $Matches[1]
            $exists = Test-Path -LiteralPath (Join-Path $RepoRoot ($ref -replace '/', '\'))
            if (-not $exists) {
                $expected = Resolve-MissingPythonReference $ref $GroundTruth
                if ($expected) {
                    [void]$claims.Add((New-Claim $relDocN $n 'command' $ref $expected $line $true 'missing python reference'))
                } else {
                    [void]$claims.Add((New-Claim $relDocN $n 'command' $ref $ref $line $false 'missing file reference, no deterministic target'))
                }
            }
        }

        # --- file references ---
        foreach ($m in [regex]::Matches($line, '((?:app|docs)/[A-Za-z0-9_./\-]+\.(?:py|json|yml|yaml|md|txt))')) {
            $ref = $m.Groups[1].Value
            if ($ref -ieq $relDocN) { continue }
            $exists = Test-Path -LiteralPath (Join-Path $RepoRoot ($ref -replace '/', '\'))
            if (-not $exists) {
                $expected = Resolve-MissingPythonReference $ref $GroundTruth
                if ($expected) {
                    [void]$claims.Add((New-Claim $relDocN $n 'file_ref' $ref $expected $line $true 'missing python reference'))
                } else {
                    [void]$claims.Add((New-Claim $relDocN $n 'file_ref' $ref $ref $line $false 'missing file reference, no deterministic target'))
                }
            }
        }

        # --- env var claims ---
        if ($line -match '(?i)(?:Set|export)\s+([A-Z][A-Z0-9_]{2,})\b') {
            $name = $Matches[1]
            if (-not $GroundTruth.envVars.ContainsKey($name)) {
                [void]$claims.Add((New-Claim $relDocN $n 'env_var' $name $name $line $false 'env var not used by app/src'))
            }
        }

        # --- endpoint claims ---
        foreach ($m in [regex]::Matches($line, '(/api/[A-Za-z0-9_/\-]+)')) {
            $path = $m.Groups[1].Value
            $method = 'get'
            if ($line -match '\bPOST\b') { $method = 'post' }
            elseif ($line -match '\bPUT\b') { $method = 'put' }
            elseif ($line -match '\bDELETE\b') { $method = 'delete' }
            elseif ($line -match '\bPATCH\b') { $method = 'patch' }
            $key = ($path + ' ' + $method).ToLowerInvariant()
            $present = @($GroundTruth.routeKeys | Where-Object { $_ -like $key }).Count -gt 0
            $isDefine = $line -match 'source of truth'
            if (-not $present -and -not $isDefine) {
                [void]$claims.Add((New-Claim $relDocN $n 'endpoint' $path $path $line $false 'endpoint no longer in app/routes.json'))
            }
        }
    }
    return $claims
}

function Dedupe-Claims {
    param($Claims)
    # One location (file+line, same found/expected) yields at most one claim,
    # even when several claim types matched (e.g. a command and a file_ref
    # for the same token). Preferred type order keeps the most precise claim.
    $typeOrder = @('file_ref', 'command', 'version', 'port', 'env_var', 'endpoint')
    $groups = @{}
    foreach ($c in $Claims) {
        $locKey = "$($c.file)|$($c.line)|$($c.found)|$($c.expected)"
        if (-not $groups.ContainsKey($locKey)) { $groups[$locKey] = New-Object System.Collections.ArrayList }
        [void]$groups[$locKey].Add($c)
    }
    $out = New-Object System.Collections.ArrayList
    foreach ($k in $groups.Keys) {
        $group = @($groups[$k])
        $best = $null
        foreach ($t in $typeOrder) {
            $match = @($group | Where-Object { $_.claim_type -eq $t })
            if ($match.Count -gt 0) { $best = $match[0]; break }
        }
        if ($null -eq $best) { $best = $group[0] }
        [void]$out.Add($best)
    }
    return $out
}

function Get-StaleClaimsForFile {
    param([string]$RepoRoot, [string]$RelDoc, [object]$GroundTruth)
    $claims = Extract-ClaimsFromDoc $RepoRoot $RelDoc $GroundTruth
    return $claims
}

function Invoke-FreshnessSweep {
    param([string]$RepoRoot, [hashtable]$Memory)
    $gt = Get-GroundTruth $RepoRoot
    $all = New-Object System.Collections.ArrayList
    foreach ($doc in (Get-DocFiles $RepoRoot)) {
        foreach ($c in (Get-StaleClaimsForFile $RepoRoot $doc $gt)) {
            [void]$all.Add($c)
        }
    }
    $all = Dedupe-Claims $all

    $candidates = New-Object System.Collections.ArrayList
    $notFixable = New-Object System.Collections.ArrayList
    $alreadyKnown = New-Object System.Collections.ArrayList
    foreach ($c in $all) {
        if ($c.fixable) {
            if ($null -ne $Memory -and (Test-SpineClaimKnown $Memory $c.id)) {
                [void]$alreadyKnown.Add($c)
            } elseif ($null -ne $Memory -and (Test-SpineClaimBlocked $Memory $c.id)) {
                [void]$alreadyKnown.Add($c)
            } else {
                [void]$candidates.Add($c)
            }
        } else {
            [void]$notFixable.Add($c)
        }
    }
    return [pscustomobject]@{
        GroundTruth  = $gt
        candidates   = $candidates
        not_fixable  = $notFixable
        already_known = $alreadyKnown
        total_claims = $all.Count
    }
}