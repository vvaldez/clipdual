<#
.SYNOPSIS
    Facts shared between ClipDual.ps1, Install.ps1 and the test harness.

.DESCRIPTION
    One home per fact. Every constant, path derivation and predicate that more
    than one script needs lives here, so a change to any of them is a change to
    exactly one line.

    Dot-source it:
        . (Join-Path $PSScriptRoot 'ClipDual.Common.ps1')

    Nothing here touches the clipboard or the foreground window. The pure
    predicates -- exclusion, PNG validation, setting precedence -- are here
    precisely so the tests can exercise them without a real clipboard.
#>

Set-StrictMode -Version Latest

# Private clipboard format marking a payload as one ClipDual published. Its
# presence means "already converted"; see ADR-0001.
$CD_Sentinel = 'ClipDual.Processed'

# Spool file naming. A conversion writes clip-<hash>.png.<pid>.tmp first and
# moves it into place, so a kill mid-write can never leave a truncated file
# under a content address that would then be reused forever. The temp pattern
# deliberately does not match the png pattern.
$CD_SpoolGlob = 'clip-*.png'
$CD_TempGlob  = 'clip-*.tmp'

# Characters of SHA-256 hex used as the content address. 32 hex = 128 bits,
# which puts collision out of reach while keeping the path short enough to
# paste into a prompt without wrapping. See ADR-0004.
$CD_HashChars = 32

# A PNG stream on the clipboard comes from another application and is not
# trusted: it is checked against this signature and this ceiling before its
# bytes are hashed or written.
$CD_PngSignature  = [byte[]] @(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
$CD_MaxImageBytes = 256MB

# Exit codes for `once`, so a host keybinding can tell the cases apart.
$CD_ExitNoImage = 1
$CD_ExitPaused  = 2

# After publishing, `watch` briefly watches for a re-assertion wiping the
# sentinel and publishes again. Bounded hard in both directions -- a wall clock
# and a republish count -- so a clipboard manager that always re-asserts costs a
# fixed amount of work rather than an unbounded fight. See ADR-0004.
$CD_ReassertAttempts = 3
$CD_ReassertPollMs   = 100

# The one home for every default. ClipDual.ps1 declares its parameters without
# defaults and resolves them through Resolve-CDSetting, so these values are
# never written twice. See ADR-0006.
$CD_Defaults = @{
    SpoolDir         = (Join-Path $env:LOCALAPPDATA 'clipdual\spool')
    PollMs           = 300
    RetentionHours   = 24
    ReassertGuardMs  = 1000
}

function Invoke-CDWithRetry {
    <#
    .SYNOPSIS
        Run a clipboard operation, retrying while another process holds it open.
    .DESCRIPTION
        The clipboard is a single global resource. Any application may have it
        open at the moment we ask, which surfaces as ExternalException. Every
        clipboard touch goes through here, the test harness included -- a bare
        SetImage in a test fails for exactly the same reason a bare read does.
    #>
    param(
        [Parameter(Mandatory)][scriptblock] $Action,
        [int] $Attempts = 5,
        [int] $DelayMs  = 60
    )

    for ($i = 1; $i -le $Attempts; $i++) {
        try { return & $Action }
        catch [System.Runtime.InteropServices.ExternalException] {
            if ($i -eq $Attempts) { throw }
            Start-Sleep -Milliseconds $DelayMs
        }
    }
}

function Get-CDPaths {
    <#
    .SYNOPSIS
        Every path ClipDual uses, derived from the spool directory.
    .DESCRIPTION
        The root is the spool's parent rather than a fixed location, which is
        what lets the tests point -SpoolDir at a temp directory and get an
        isolated marker, exclusion list and config file along with it.
    #>
    param([Parameter(Mandatory)][string] $SpoolDir)

    $root = Split-Path -Parent $SpoolDir

    return [pscustomobject]@{
        Spool        = $SpoolDir
        Root         = $root
        PausedMarker = Join-Path $root 'paused'
        ExcludeFile  = Join-Path $root 'exclude.txt'
        ConfigFile   = Join-Path $root 'config.json'
    }
}

function Get-CDConfig {
    <#
    .SYNOPSIS
        Read config.json into a hashtable. Absent or malformed yields empty.
    .DESCRIPTION
        A broken config must not take the watcher down: it warns and falls back
        to defaults, which is the same posture exclude.txt takes toward a line
        it cannot use.
    #>
    param([Parameter(Mandatory)][string] $Path)

    $config = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $config }

    try {
        $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
        if (-not $raw.Trim()) { return $config }

        $parsed = $raw | ConvertFrom-Json
        foreach ($property in $parsed.PSObject.Properties) {
            $config[$property.Name] = $property.Value
        }
    }
    catch {
        Write-Warning "Ignoring unreadable config at ${Path}: $($_.Exception.Message)"
        return @{}
    }

    return $config
}

function Resolve-CDSetting {
    <#
    .SYNOPSIS
        Apply the precedence rule: explicit parameter, then config.json, then
        the default. See ADR-0006.
    .DESCRIPTION
        Bound is $PSBoundParameters from the caller. A parameter the user did
        not type is absent from it, which is the only reliable way to tell
        "-RetentionHours 24" apart from the default happening to be 24.
    #>
    param(
        [Parameter(Mandatory)][string]    $Name,
        [Parameter(Mandatory)][hashtable] $Bound,
        [hashtable] $Config = @{},
        $Value
    )

    if ($Bound.ContainsKey($Name))  { return $Value }
    if ($Config.ContainsKey($Name)) { return $Config[$Name] }
    return $CD_Defaults[$Name]
}

function Get-CDSpoolFile {
    <#
    .SYNOPSIS
        Every file the spool owns. IncludeTemp adds the sidecars a killed write
        can leave behind, which the retention sweep and purge must also clear.
    #>
    param(
        [Parameter(Mandatory)][string] $SpoolDir,
        [switch] $IncludeTemp
    )

    $patterns = @($CD_SpoolGlob)
    if ($IncludeTemp) { $patterns += $CD_TempGlob }

    foreach ($pattern in $patterns) {
        Get-ChildItem -Path $SpoolDir -Filter $pattern -File -ErrorAction SilentlyContinue
    }
}

function Get-CDWatcher {
    <#
    .SYNOPSIS
        The running watcher processes, if any.
    .PARAMETER ScriptPath
        Restrict to watchers running this particular copy of ClipDual.ps1.
        Uninstall needs that: without it, removing one installation stops every
        watcher on the machine, including one belonging to a different clone.
        Callers asking "is anything converting right now" want the unfiltered
        answer, because the clipboard is global and any watcher affects it.
    #>
    param([string] $ScriptPath)

    $watchers = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
        Where-Object { $_.CommandLine -like '*ClipDual.ps1*watch*' })

    if ($ScriptPath) {
        $watchers = @($watchers | Where-Object { $_.CommandLine -like "*$ScriptPath*" })
    }

    return $watchers
}

function Add-CDExcludedProcess {
    <#
    .SYNOPSIS
        Add process names to exclude.txt, skipping any already listed.
    .DESCRIPTION
        exclude.txt is the one home for exclusions, so an installer taking
        -Exclude writes here rather than baking the names into a scheduled task
        argument. It also has to: powershell.exe -File cannot carry an array,
        so a list reaches the script as one comma-joined string and matches
        nothing. See ADR-0006.

        Returns the names actually added.
    #>
    param(
        [Parameter(Mandatory)][string] $ExcludeFile,
        [string[]] $Names = @()
    )

    $existing = Get-CDExcludedProcess -ExcludeFile $ExcludeFile
    $added    = @()

    foreach ($clean in (ConvertTo-CDProcessName -Raw $Names)) {
        if ($existing -contains $clean) { continue }
        if ($added    -contains $clean) { continue }
        $added += $clean
    }

    if ($added.Count -gt 0) {
        if (-not (Test-Path -LiteralPath $ExcludeFile)) {
            Set-Content -LiteralPath $ExcludeFile -Encoding UTF8 -Value @(
                '# ClipDual exclusions: one process name per line.',
                '# Re-read on every conversion, so edits take effect immediately.'
            )
        }
        Add-Content -LiteralPath $ExcludeFile -Encoding UTF8 -Value $added
    }

    return $added
}

function Test-CDPaused {
    param([Parameter(Mandatory)][string] $Marker)
    return (Test-Path -LiteralPath $Marker)
}

function Set-CDPaused {
    <#
    .SYNOPSIS
        Create or clear the pause marker. Pause deliberately survives a reboot.
    #>
    param(
        [Parameter(Mandatory)][string] $Marker,
        [Parameter(Mandatory)][bool]   $Paused
    )

    if ($Paused) {
        New-Item -ItemType File -Path $Marker -Force | Out-Null
    }
    else {
        Remove-Item -LiteralPath $Marker -Force -ErrorAction SilentlyContinue
    }
}

function ConvertTo-CDProcessName {
    <#
    .SYNOPSIS
        Normalise raw exclusion entries into bare process names.
    .DESCRIPTION
        One normaliser for both directions, so a name read from exclude.txt and
        a name handed to -Exclude are cleaned identically.

        Drops blanks and # comment lines, trims, and strips a trailing .exe so
        both spellings work. Splits on commas as well: powershell.exe -File
        cannot carry an array, so a scripted caller's "a,b" arrives as one
        string, and without this it would be stored as a single process named
        "a,b" that can never match.
    #>
    param([string[]] $Raw = @())

    $names = @()

    foreach ($entry in $Raw) {
        if ([string]::IsNullOrWhiteSpace($entry)) { continue }
        if ($entry.Trim().StartsWith('#'))        { continue }

        foreach ($part in ($entry -split ',')) {
            $clean = $part.Trim() -replace '\.exe$', ''
            if ($clean) { $names += $clean }
        }
    }

    return @($names)
}

function Get-CDExcludedProcess {
    <#
    .SYNOPSIS
        Process names never to convert from, from -Exclude and exclude.txt.
    .DESCRIPTION
        The file is read on every call so an edit takes effect with no watcher
        restart.
    #>
    param(
        [string[]] $Extra = @(),
        [string]   $ExcludeFile
    )

    $raw = @($Extra)

    if ($ExcludeFile -and (Test-Path -LiteralPath $ExcludeFile)) {
        $raw += Get-Content -LiteralPath $ExcludeFile -Encoding UTF8
    }

    return ConvertTo-CDProcessName -Raw $raw
}

function Test-CDExcluded {
    <#
    .SYNOPSIS
        Should a copy from this process be left alone?
    .DESCRIPTION
        Fails CLOSED: an empty Name means the foreground process could not be
        resolved, and with an exclusion list configured the safe reading of
        "unknown" is "excluded". A user who configured no exclusions never
        reaches that branch, so a resolve failure cannot cost them a paste.
    #>
    param(
        [string]   $Name,
        [string[]] $Excluded
    )

    if (-not $Excluded) { return $false }
    if (-not $Name)     { return $true }
    return ($Excluded -contains $Name)
}

function Test-CDReasserted {
    <#
    .SYNOPSIS
        Does this clipboard hold an image that is no longer ours?
    .DESCRIPTION
        True means something replaced our payload with a plain image after we
        published: the sentinel is gone but an image is present. Content
        addressing makes republishing cheap, since the same bytes resolve to the
        spool file already on disk.
    #>
    param([string[]] $Formats)

    if ($null -eq $Formats)             { return $false }
    if ($Formats -contains $CD_Sentinel) { return $false }
    return ($Formats -contains 'Bitmap')
}

function Test-CDPngSignature {
    <#
    .SYNOPSIS
        Do these bytes actually begin a PNG?
    #>
    param([byte[]] $Bytes)

    if ($null -eq $Bytes -or $Bytes.Length -lt $CD_PngSignature.Length) { return $false }

    for ($i = 0; $i -lt $CD_PngSignature.Length; $i++) {
        if ($Bytes[$i] -ne $CD_PngSignature[$i]) { return $false }
    }

    return $true
}
