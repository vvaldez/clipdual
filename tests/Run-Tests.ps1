<#
.SYNOPSIS
    ClipDual test harness. No dependencies - plain PowerShell, no Pester.

.DESCRIPTION
    Exercises conversion against a real clipboard, which means this test touches
    global machine state: it overwrites whatever you had copied. It runs against
    an isolated spool directory so it never disturbs your real one.

.EXAMPLE
    powershell.exe -STA -NoProfile -File tests\Run-Tests.ps1
#>
[CmdletBinding()]
param(
    [string] $SpoolDir = (Join-Path $env:TEMP 'clipdual-tests\spool')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    throw 'Run with: powershell.exe -STA -NoProfile -File tests\Run-Tests.ps1'
}

$script:Pass = 0
$script:Fail = 0
$ClipDual = Join-Path (Split-Path -Parent $PSScriptRoot) 'ClipDual.ps1'
$SENTINEL = 'ClipDual.Processed'

function Assert {
    param([string] $Name, [bool] $Condition, [string] $Detail = '')
    if ($Condition) {
        $script:Pass++
        Write-Host "  PASS  $Name" -ForegroundColor Green
    }
    else {
        $script:Fail++
        Write-Host "  FAIL  $Name" -ForegroundColor Red
        if ($Detail) { Write-Host "        $Detail" -ForegroundColor DarkGray }
    }
}

function New-TestImage {
    # Deterministic content: the same label must always hash to the same bytes,
    # which is what the dedupe assertions depend on.
    param([string] $Label, [int] $Width = 240, [int] $Height = 80)

    $bmp = New-Object System.Drawing.Bitmap $Width, $Height
    $g   = [System.Drawing.Graphics]::FromImage($bmp)
    try {
        $g.Clear([System.Drawing.Color]::CornflowerBlue)
        $font = New-Object System.Drawing.Font 'Arial', 14
        try { $g.DrawString($Label, $font, [System.Drawing.Brushes]::White, 8, 28) }
        finally { $font.Dispose() }
    }
    finally { $g.Dispose() }

    return $bmp
}

function Set-TestClipboard {
    param([System.Drawing.Bitmap] $Bitmap)
    [System.Windows.Forms.Clipboard]::SetImage($Bitmap)
    Start-Sleep -Milliseconds 120
}

function Invoke-ClipDual {
    # Deliberately no 2>&1. In PowerShell 5.1 redirecting a native command's
    # stderr wraps each line in a NativeCommandError record, which combines with
    # ErrorActionPreference = Stop to kill the harness. `once` writing to stderr
    # and exiting non-zero on an unconvertible clipboard is expected behaviour
    # that several tests below assert on.
    param([string] $Verb)

    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & powershell.exe -STA -NoProfile -ExecutionPolicy Bypass `
            -File $ClipDual $Verb -SpoolDir $SpoolDir 2>$null
        return ($out | Out-String).Trim()
    }
    finally { $ErrorActionPreference = $previous }
}

function Get-SpoolCount {
    return @(Get-ChildItem -Path $SpoolDir -Filter 'clip-*.png' -File -ErrorAction SilentlyContinue).Count
}

# --- setup ---------------------------------------------------------------

New-Item -ItemType Directory -Path $SpoolDir -Force | Out-Null
Get-ChildItem -Path $SpoolDir -Filter 'clip-*.png' -File -ErrorAction SilentlyContinue | Remove-Item -Force

Write-Host ''
Write-Host "ClipDual tests   spool: $SpoolDir"
Write-Host ''

# --- conversion produces a dual-format payload ---------------------------

Write-Host 'Conversion'
$img = New-TestImage -Label 'alpha'
Set-TestClipboard -Bitmap $img
$path = Invoke-ClipDual -Verb 'once'

Assert 'once returns a path'        ($path -like '*clip-*.png') $path
Assert 'spool file exists on disk'  (Test-Path $path)           $path

$ido     = [System.Windows.Forms.Clipboard]::GetDataObject()
$formats = $ido.GetFormats()

Assert 'image survives conversion'  ($formats -contains 'Bitmap')            ($formats -join ', ')
Assert 'text format added'          ($formats -contains 'UnicodeText')       ($formats -join ', ')
Assert 'sentinel present'           ($formats -contains $SENTINEL)           ($formats -join ', ')
Assert 'clipboard text is the path' ([System.Windows.Forms.Clipboard]::GetText() -eq $path)
Assert 'image still readable'       ($null -ne [System.Windows.Forms.Clipboard]::GetImage())

# --- idempotency: the sentinel stops a second conversion -----------------

Write-Host ''
Write-Host 'Idempotency'
$before = Get-SpoolCount
$second = Invoke-ClipDual -Verb 'once'

Assert 'second run is a no-op'   ($second -notlike '*clip-*.png') $second
Assert 'no extra file spooled'   ((Get-SpoolCount) -eq $before)   "before=$before after=$(Get-SpoolCount)"

# --- dedupe survives re-assertion and a fresh process --------------------

Write-Host ''
Write-Host 'Dedupe across processes'
$before = Get-SpoolCount
Set-TestClipboard -Bitmap $img          # simulates re-assertion: sentinel wiped
$again = Invoke-ClipDual -Verb 'once'

Assert 'same image resolves to same path' ($again -eq $path)           "first=$path again=$again"
Assert 'no duplicate file written'        ((Get-SpoolCount) -eq $before) "before=$before after=$(Get-SpoolCount)"

# --- a different image gets a different file -----------------------------

Write-Host ''
Write-Host 'Distinct images'
$before = Get-SpoolCount
$img2 = New-TestImage -Label 'beta'
Set-TestClipboard -Bitmap $img2
$otherPath = Invoke-ClipDual -Verb 'once'

Assert 'different image, different path' ($otherPath -ne $path)             "$otherPath vs $path"
Assert 'one new file spooled'            ((Get-SpoolCount) -eq $before + 1) "before=$before after=$(Get-SpoolCount)"

# --- text on the clipboard is left alone ---------------------------------

Write-Host ''
Write-Host 'Non-image clipboard'
$before = Get-SpoolCount
[System.Windows.Forms.Clipboard]::SetText('just some text')
Start-Sleep -Milliseconds 120
$textRun = Invoke-ClipDual -Verb 'once'

Assert 'text clipboard is untouched' ([System.Windows.Forms.Clipboard]::GetText() -eq 'just some text')
Assert 'nothing spooled for text'    ((Get-SpoolCount) -eq $before) $textRun

# --- purge ---------------------------------------------------------------

Write-Host ''
Write-Host 'Purge'
$null = Invoke-ClipDual -Verb 'purge'
Assert 'purge empties the spool' ((Get-SpoolCount) -eq 0) "remaining=$(Get-SpoolCount)"

# --- report --------------------------------------------------------------

$img.Dispose()
$img2.Dispose()

Write-Host ''
Write-Host ("{0} passed, {1} failed" -f $script:Pass, $script:Fail) `
    -ForegroundColor $(if ($script:Fail -eq 0) { 'Green' } else { 'Red' })
Write-Host ''

if ($script:Fail -gt 0) { exit 1 }
