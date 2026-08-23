<#
.SYNOPSIS
    ClipDual test harness. No dependencies - plain PowerShell, no Pester.

.DESCRIPTION
    Exercises conversion against a real clipboard, which means this test touches
    global machine state: it overwrites whatever you had copied. It runs against
    an isolated spool directory so it never disturbs your real one, and because
    every path derives from the spool, the pause marker, exclude.txt and
    config.json are isolated with it.

    The pure predicates -- exclusion, PNG validation -- are exercised directly
    from ClipDual.Common.ps1 rather than through a subprocess. The one part of
    exclusion that reads live machine state, Get-ForegroundProcessName, is not
    tested: a harness cannot own the foreground window.

.EXAMPLE
    powershell.exe -STA -NoProfile -File tests\Run-Tests.ps1
#>
[CmdletBinding()]
param(
    [string] $SpoolDir = (Join-Path $env:TEMP 'clipdual-tests\spool'),

    # Skip everything that touches the real clipboard, leaving the checks that
    # need no desktop session. This is what CI runs.
    [switch] $PureOnly
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not $PureOnly -and [System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    throw 'Run with: powershell.exe -STA -NoProfile -File tests\Run-Tests.ps1'
}

$RepoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $RepoRoot 'ClipDual.Common.ps1')

$script:Pass = 0
$script:Fail = 0
$script:LastExit = 0
$ClipDual = Join-Path $RepoRoot 'ClipDual.ps1'
$Paths    = Get-CDPaths -SpoolDir $SpoolDir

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
    # Through the same retry the product uses. A bare SetImage fails whenever
    # another process happens to hold the clipboard open, which turns an
    # unrelated background application into a flaky test run.
    param([System.Drawing.Bitmap] $Bitmap)
    Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::SetImage($Bitmap) }
    Start-Sleep -Milliseconds 120
}

function Set-TestClipboardText {
    param([string] $Text)
    Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::SetText($Text) }
    Start-Sleep -Milliseconds 120
}

function Invoke-ClipDual {
    # The $ErrorActionPreference = 'Continue' swap below is LOAD-BEARING, and is
    # what keeps this harness alive -- not the choice of redirect. In PS 5.1 ANY
    # native-stderr redirect, 2>$null exactly as much as 2>&1, wraps each stderr
    # line in a NativeCommandError record, which under 'Stop' terminates the
    # caller. `once` writes to stderr by design for both the no-image and the
    # paused case, and the assertions below depend on those runs completing.
    param([Parameter(ValueFromRemainingArguments)][string[]] $Arguments)

    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & powershell.exe -STA -NoProfile -ExecutionPolicy Bypass `
            -File $ClipDual @Arguments -SpoolDir $SpoolDir 2>$null
        $script:LastExit = $LASTEXITCODE
        return ($out | Out-String).Trim()
    }
    finally { $ErrorActionPreference = $previous }
}

function Get-SpoolCount {
    return @(Get-CDSpoolFile -SpoolDir $SpoolDir).Count
}

function Remove-TestState {
    Get-CDSpoolFile -SpoolDir $SpoolDir -IncludeTemp | Remove-Item -Force -ErrorAction SilentlyContinue
    foreach ($path in @($Paths.PausedMarker, $Paths.ExcludeFile, $Paths.ConfigFile)) {
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
}

# --- setup ---------------------------------------------------------------

New-Item -ItemType Directory -Path $SpoolDir -Force | Out-Null
Remove-TestState

# A live watcher converts the test image into its own spool before the harness
# can, leaving the sentinel behind so `once` correctly reports nothing to do --
# which surfaces as a pile of unrelated failures. Refuse to run instead.
# Assigned in two steps: `$x = if (...) { @() }` unrolls the empty array to
# $null, and StrictMode then throws on .Count.
$live = @()
if (-not $PureOnly) {
    $live = @(Get-CDWatcher | Where-Object { $_.ProcessId -ne $PID })
}

if ($live.Count -gt 0) {
    # Pausing only helps for watchers running THIS copy, whose pause marker we
    # can find. A watcher from another clone has its own spool and its own
    # marker, so its state is unknowable from here and it must be stopped.
    $ours    = @(Get-CDWatcher -ScriptPath $ClipDual)
    $foreign = @($live | Where-Object { $ours.ProcessId -notcontains $_.ProcessId })
    $paused  = Test-CDPaused -Marker (Get-CDPaths -SpoolDir $CD_Defaults.SpoolDir).PausedMarker

    if ($foreign.Count -gt 0) {
        throw @"
A ClipDual watcher from a different copy is running (PID $($foreign[0].ProcessId)):

    $($foreign[0].CommandLine)

It converts the clipboard before these tests can, and its pause state cannot be
read from here. Stop it, then run the tests again.
"@
    }

    if (-not $paused) {
        throw @"
A ClipDual watcher is running (PID $($live[0].ProcessId)) and is not paused.

It converts the clipboard before these tests can, and every conversion
assertion below fails for the wrong reason. Pause it first:

    .\ClipDual.ps1 pause
    powershell.exe -STA -NoProfile -File tests\Run-Tests.ps1
    .\ClipDual.ps1 resume
"@
    }
}

Write-Host ''
Write-Host ("ClipDual tests{0}   spool: {1}" -f $(if ($PureOnly) { '  [pure only]' } else { '' }), $SpoolDir)
Write-Host ''

# =========================================================================
# Clipboard-dependent groups. These drive a real clipboard, so they need an
# STA thread and a desktop session, which is why CI skips them.
# =========================================================================

if (-not $PureOnly) {

# --- conversion produces a dual-format payload ---------------------------

Write-Host 'Conversion'
$img = New-TestImage -Label 'alpha'
Set-TestClipboard -Bitmap $img
$path = Invoke-ClipDual 'once'

Assert 'once returns a path'        ($path -like '*clip-*.png') $path
Assert 'spool file exists on disk'  (Test-Path $path)           $path
Assert 'filename is a 32-hex content address' `
    ((Split-Path -Leaf $path) -match '^clip-[0-9A-F]{32}\.png$') (Split-Path -Leaf $path)
Assert 'no temp sidecar left behind' `
    (@(Get-CDSpoolFile -SpoolDir $SpoolDir -IncludeTemp).Count -eq (Get-SpoolCount))

$ido     = Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::GetDataObject() }
$formats = $ido.GetFormats()

Assert 'image survives conversion'  ($formats -contains 'Bitmap')            ($formats -join ', ')
Assert 'text format added'          ($formats -contains 'UnicodeText')       ($formats -join ', ')
Assert 'sentinel present'           ($formats -contains $CD_Sentinel)        ($formats -join ', ')
Assert 'clipboard text is the path' ((Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::GetText() }) -eq $path)
Assert 'image still readable'       ($null -ne (Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::GetImage() }))

# --- idempotency: the sentinel stops a second conversion -----------------

Write-Host ''
Write-Host 'Idempotency'
$before = Get-SpoolCount
$second = Invoke-ClipDual 'once'

Assert 'second run is a no-op'   ($second -notlike '*clip-*.png') $second
Assert 'no extra file spooled'   ((Get-SpoolCount) -eq $before)   "before=$before after=$(Get-SpoolCount)"

# --- dedupe survives re-assertion and a fresh process --------------------

Write-Host ''
Write-Host 'Dedupe across processes'
$before = Get-SpoolCount
Set-TestClipboard -Bitmap $img          # simulates re-assertion: sentinel wiped
$again = Invoke-ClipDual 'once'

Assert 'same image resolves to same path' ($again -eq $path)           "first=$path again=$again"
Assert 'no duplicate file written'        ((Get-SpoolCount) -eq $before) "before=$before after=$(Get-SpoolCount)"

# --- a different image gets a different file -----------------------------

Write-Host ''
Write-Host 'Distinct images'
$before = Get-SpoolCount
$img2 = New-TestImage -Label 'beta'
Set-TestClipboard -Bitmap $img2
$otherPath = Invoke-ClipDual 'once'

Assert 'different image, different path' ($otherPath -ne $path)             "$otherPath vs $path"
Assert 'one new file spooled'            ((Get-SpoolCount) -eq $before + 1) "before=$before after=$(Get-SpoolCount)"

# --- text on the clipboard is left alone ---------------------------------

Write-Host ''
Write-Host 'Non-image clipboard'
$before = Get-SpoolCount
Set-TestClipboardText 'just some text'
$textRun = Invoke-ClipDual 'once'

Assert 'text clipboard is untouched' ((Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::GetText() }) -eq 'just some text')
Assert 'nothing spooled for text'    ((Get-SpoolCount) -eq $before) $textRun
Assert 'no-image exits with the no-image code' ($script:LastExit -eq $CD_ExitNoImage) "exit=$script:LastExit"

# --- pause and resume ----------------------------------------------------

Write-Host ''
Write-Host 'Pause and resume'
Set-TestClipboard -Bitmap (New-TestImage -Label 'gamma')
$null = Invoke-ClipDual 'pause'

Assert 'pause creates the marker' (Test-CDPaused -Marker $Paths.PausedMarker)

$pausedStatus = Invoke-ClipDual 'status'
Assert 'status reports paused' ($pausedStatus -match 'Paused\s*:\s*True') $pausedStatus

$before = Get-SpoolCount
$pausedRun = Invoke-ClipDual 'once'
Assert 'paused once converts nothing'  ((Get-SpoolCount) -eq $before) $pausedRun
Assert 'paused once exits with its own code, not the no-image code' `
    ($script:LastExit -eq $CD_ExitPaused) "exit=$script:LastExit"

$null = Invoke-ClipDual 'resume'
Assert 'resume clears the marker' (-not (Test-CDPaused -Marker $Paths.PausedMarker))

$resumedRun = Invoke-ClipDual 'once'
Assert 'conversion works again after resume' ($resumedRun -like '*clip-*.png') $resumedRun

# --- retention -----------------------------------------------------------

Write-Host ''
Write-Host 'Retention'
$stale = Join-Path $SpoolDir ('clip-' + ('A' * $CD_HashChars) + '.png')
Set-Content -LiteralPath $stale -Value 'stale' -Encoding UTF8
(Get-Item -LiteralPath $stale).LastWriteTime = (Get-Date).AddHours(-48)

$staleTemp = Join-Path $SpoolDir ('clip-' + ('B' * $CD_HashChars) + '.png.9999.tmp')
Set-Content -LiteralPath $staleTemp -Value 'abandoned' -Encoding UTF8
(Get-Item -LiteralPath $staleTemp).LastWriteTime = (Get-Date).AddHours(-48)

$fresh = Join-Path $SpoolDir ('clip-' + ('C' * $CD_HashChars) + '.png')
Set-Content -LiteralPath $fresh -Value 'fresh' -Encoding UTF8

Set-TestClipboardText 'sweep please'
$null = Invoke-ClipDual 'once'

Assert 'once sweeps a stale spool file'   (-not (Test-Path -LiteralPath $stale))
Assert 'once sweeps an abandoned temp'    (-not (Test-Path -LiteralPath $staleTemp))
Assert 'once leaves a fresh file alone'   (Test-Path -LiteralPath $fresh)

$img.Dispose()
$img2.Dispose()

}   # end of the clipboard-dependent groups

# =========================================================================
# Pure groups. No clipboard is opened below this line. The subprocess calls
# that remain use `status` and `purge`, neither of which touches it.
# =========================================================================

# --- configuration precedence --------------------------------------------

Write-Host ''
Write-Host 'Configuration'
Set-Content -LiteralPath $Paths.ConfigFile -Value '{ "RetentionHours": 7 }' -Encoding UTF8

$configStatus = Invoke-ClipDual 'status'
Assert 'config.json overrides the default' ($configStatus -match 'RetentionHours\s*:\s*7') $configStatus

$overrideStatus = Invoke-ClipDual 'status' '-RetentionHours' '3'
Assert 'an explicit parameter beats config.json' ($overrideStatus -match 'RetentionHours\s*:\s*3') $overrideStatus

Set-Content -LiteralPath $Paths.ConfigFile -Value 'not json at all' -Encoding UTF8
$brokenStatus = Invoke-ClipDual 'status'
Assert 'a malformed config falls back to the default, it does not throw' `
    ($brokenStatus -match ('RetentionHours\s*:\s*' + $CD_Defaults.RetentionHours)) $brokenStatus

Remove-Item -LiteralPath $Paths.ConfigFile -Force -ErrorAction SilentlyContinue

# --- exclusion (pure parts) ----------------------------------------------

Write-Host ''
Write-Host 'Exclusion'
Set-Content -LiteralPath $Paths.ExcludeFile -Encoding UTF8 -Value @(
    '# a comment',
    'photoshop.exe',
    '   mspaint   ',
    ''
)
$excluded = Get-CDExcludedProcess -Extra @('slack') -ExcludeFile $Paths.ExcludeFile

Assert 'exclude.txt entries are read'   ($excluded -contains 'photoshop') ($excluded -join ', ')
Assert '.exe is stripped'               ($excluded -notcontains 'photoshop.exe') ($excluded -join ', ')
Assert 'whitespace is trimmed'          ($excluded -contains 'mspaint')   ($excluded -join ', ')
Assert 'comments and blanks are ignored' ($excluded.Count -eq 3)          ($excluded -join ', ')
Assert '-Exclude is merged in'          ($excluded -contains 'slack')     ($excluded -join ', ')

$commaLine = Get-CDExcludedProcess -Extra @('teams.exe,outlook') -ExcludeFile $Paths.ExcludeFile
Assert 'a comma-joined -Exclude value is split on read' `
    (($commaLine -contains 'teams') -and ($commaLine -contains 'outlook')) ($commaLine -join ', ')

Assert 'an excluded process is excluded'     (Test-CDExcluded -Name 'photoshop' -Excluded $excluded)
Assert 'an unlisted process is not excluded' (-not (Test-CDExcluded -Name 'chrome' -Excluded $excluded))
Assert 'an unresolvable process fails CLOSED when exclusions exist' `
    (Test-CDExcluded -Name $null -Excluded $excluded)
Assert 'an unresolvable process fails OPEN when no exclusions exist' `
    (-not (Test-CDExcluded -Name $null -Excluded @()))

Remove-Item -LiteralPath $Paths.ExcludeFile -Force -ErrorAction SilentlyContinue

# --- adding exclusions ----------------------------------------------------
#
# Install.ps1 -Exclude writes here rather than into the scheduled task, because
# powershell.exe -File cannot carry an array.

Write-Host ''
Write-Host 'Adding exclusions'

$added = @(Add-CDExcludedProcess -ExcludeFile $Paths.ExcludeFile -Names @('photoshop.exe', 'gimp'))
Assert 'creates exclude.txt when absent' (Test-Path -LiteralPath $Paths.ExcludeFile)
Assert 'reports what it added'           ($added.Count -eq 2)                          ($added -join ', ')
Assert '.exe is stripped on the way in'  ($added -contains 'photoshop')                ($added -join ', ')

$commaJoined = @(Add-CDExcludedProcess -ExcludeFile $Paths.ExcludeFile -Names @('slack.exe,discord'))
Assert 'a comma-joined string splits into separate names' `
    (($commaJoined.Count -eq 2) -and ($commaJoined -contains 'slack') -and ($commaJoined -contains 'discord')) `
    ($commaJoined -join ', ')

$again = @(Add-CDExcludedProcess -ExcludeFile $Paths.ExcludeFile -Names @('gimp', 'krita'))
Assert 'an existing name is not added twice' ($again.Count -eq 1)      ($again -join ', ')
Assert 'a new name alongside it is added'    ($again -contains 'krita') ($again -join ', ')

$all = Get-CDExcludedProcess -ExcludeFile $Paths.ExcludeFile
Assert 'every name survives a round trip' `
    (($all -contains 'photoshop') -and ($all -contains 'gimp') -and ($all -contains 'krita')) ($all -join ', ')
Assert 'no duplicate entries' (($all | Sort-Object -Unique).Count -eq $all.Count) ($all -join ', ')

Remove-Item -LiteralPath $Paths.ExcludeFile -Force -ErrorAction SilentlyContinue

# --- watcher discovery ----------------------------------------------------

Write-Host ''
Write-Host 'Watcher discovery'
Assert 'an impossible script path matches no watcher' `
    (@(Get-CDWatcher -ScriptPath 'Z:\nowhere\ClipDual.ps1').Count -eq 0)

# --- re-assertion detection ----------------------------------------------

Write-Host ''
Write-Host 'Re-assertion'

Assert 'a plain image is a re-assertion' `
    (Test-CDReasserted -Formats @('Bitmap', 'PNG'))
Assert 'our own payload is not a re-assertion' `
    (-not (Test-CDReasserted -Formats @('Bitmap', 'PNG', 'UnicodeText', $CD_Sentinel)))
Assert 'a text-only clipboard is not a re-assertion' `
    (-not (Test-CDReasserted -Formats @('UnicodeText')))
Assert 'an empty clipboard is not a re-assertion' `
    (-not (Test-CDReasserted -Formats $null))

$guardStatus = Invoke-ClipDual 'status' '-ReassertGuardMs' '0'
Assert 'the guard can be turned off' ($guardStatus -match 'ReassertGuardMs\s*:\s*0') $guardStatus

# --- foreign PNG validation ----------------------------------------------

Write-Host ''
Write-Host 'PNG validation'
$realPng = [byte[]] @(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01)

Assert 'a PNG signature is accepted'     (Test-CDPngSignature -Bytes $realPng)
Assert 'arbitrary bytes are rejected'    (-not (Test-CDPngSignature -Bytes ([byte[]] @(1, 2, 3, 4, 5, 6, 7, 8))))
Assert 'a truncated stream is rejected'  (-not (Test-CDPngSignature -Bytes ([byte[]] @(0x89, 0x50))))
Assert 'no bytes at all are rejected'    (-not (Test-CDPngSignature -Bytes ([byte[]] @())))

# --- purge ---------------------------------------------------------------

Write-Host ''
Write-Host 'Purge'
Set-Content -LiteralPath (Join-Path $SpoolDir ('clip-' + ('D' * $CD_HashChars) + '.png.1234.tmp')) -Value 'orphan' -Encoding UTF8
$null = Invoke-ClipDual 'purge'

Assert 'purge empties the spool' ((Get-SpoolCount) -eq 0) "remaining=$(Get-SpoolCount)"
Assert 'purge takes temp sidecars too' `
    (@(Get-CDSpoolFile -SpoolDir $SpoolDir -IncludeTemp).Count -eq 0)

# --- report --------------------------------------------------------------

Remove-TestState

Write-Host ''
Write-Host ("{0} passed, {1} failed" -f $script:Pass, $script:Fail) `
    -ForegroundColor $(if ($script:Fail -eq 0) { 'Green' } else { 'Red' })
Write-Host ''

if ($script:Fail -gt 0) { exit 1 }
