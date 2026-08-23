<#
.SYNOPSIS
    Static checks over every .ps1 in the repo. No clipboard, no subprocess.

.DESCRIPTION
    These catch the class of bug that has cost this project the most time, and
    none of them need a desktop session, so CI can run them.

    1. UTF-8 BOM. Windows PowerShell 5.1 reads a BOM-less file as Windows-1252,
       which turns a UTF-8 em-dash into a curly quote and cascades into parse
       errors. Most editors, and every Claude Code write, save without one.
    2. No non-ASCII beyond the BOM, so the problem above cannot arise at all.
    3. The file parses.
    4. No constructs PowerShell 5.1 does not support.

.EXAMPLE
    powershell.exe -NoProfile -File tests\Test-Standards.ps1
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$RepoRoot = Split-Path -Parent $PSScriptRoot
$failures = @()

function Add-Failure {
    param([string] $File, [string] $Problem)
    $script:failures += [pscustomobject]@{ File = $File; Problem = $Problem }
    Write-Host "  FAIL  $File" -ForegroundColor Red
    Write-Host "        $Problem" -ForegroundColor DarkGray
}

$scripts = Get-ChildItem -Path $RepoRoot -Filter '*.ps1' -File -Recurse |
    Where-Object { $_.FullName -notlike '*\.git\*' }

Write-Host ''
Write-Host "Standards checks over $($scripts.Count) script(s)"
Write-Host ''

foreach ($script in $scripts) {
    $relative = $script.FullName.Substring($RepoRoot.Length + 1)
    $bytes    = [System.IO.File]::ReadAllBytes($script.FullName)
    $ok       = $true

    # 1. UTF-8 BOM
    if ($bytes.Length -lt 3 -or $bytes[0] -ne 0xEF -or $bytes[1] -ne 0xBB -or $bytes[2] -ne 0xBF) {
        $seen = if ($bytes.Length -ge 3) { '{0:X2} {1:X2} {2:X2}' -f $bytes[0], $bytes[1], $bytes[2] } else { 'file too short' }
        Add-Failure $relative "Missing UTF-8 BOM. First bytes: $seen. Re-save as UTF-8 with BOM; see CONTRIBUTING.md."
        $ok = $false
    }

    # 2. Non-ASCII beyond the BOM
    $highBytes = @($bytes | Select-Object -Skip 3 | Where-Object { $_ -gt 127 })
    if ($highBytes.Count -gt 0) {
        Add-Failure $relative "$($highBytes.Count) non-ASCII byte(s) past the BOM. Use plain ASCII in .ps1 files."
        $ok = $false
    }

    $text   = [System.IO.File]::ReadAllText($script.FullName, [System.Text.Encoding]::UTF8)
    $errors = $null
    [void][System.Management.Automation.PSParser]::Tokenize($text, [ref] $errors)

    # 3. Parses
    if ($errors.Count -gt 0) {
        Add-Failure $relative "$($errors.Count) parse error(s), first at line $($errors[0].Token.StartLine): $($errors[0].Message)"
        $ok = $false
    }

    # 4. Constructs PowerShell 5.1 does not support. Checked against code
    #    tokens only -- the harness comment explaining why 2>&1 is dangerous
    #    must not itself trip the check that exists because of it.
    $codeErrors = $null
    $tokens = [System.Management.Automation.PSParser]::Tokenize($text, [ref] $codeErrors) |
        Where-Object { $_.Type -ne 'Comment' -and $_.Type -ne 'String' }

    foreach ($token in $tokens) {
        if ($token.Content -eq '&&' -or $token.Content -eq '||') {
            Add-Failure $relative "Line $($token.StartLine): '$($token.Content)' is not supported in PowerShell 5.1."
            $ok = $false
        }
    }

    if ($ok) { Write-Host "  PASS  $relative" -ForegroundColor Green }
}

Write-Host ''
if ($failures.Count -gt 0) {
    Write-Host ("{0} script(s) failed standards checks" -f ($failures.File | Select-Object -Unique).Count) -ForegroundColor Red
    Write-Host ''
    exit 1
}

Write-Host 'All standards checks passed' -ForegroundColor Green
Write-Host ''
