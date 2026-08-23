<#
.SYNOPSIS
    ClipDual - paste images into anything that only understands text.

.DESCRIPTION
    When an image lands on the Windows clipboard, ClipDual writes it to disk as
    a PNG and republishes the clipboard carrying BOTH the original image formats
    AND the file path as plain text.

    A terminal's paste-text handler then receives the path, while a browser or
    any image-aware app still receives the image. One copy, both workflows.

    This is additive. The image is never removed from the clipboard, which is
    what separates ClipDual from tools that replace the clipboard outright.

.PARAMETER Verb
    watch   Run resident, converting each clipboard image as it appears.
    once    Convert the current clipboard image and exit.
    purge   Delete every spooled file immediately.
    pause   Suspend conversion without stopping a running watcher.
    resume  Resume conversion.
    status  Report spool location, file count, size and pause state.

.PARAMETER SpoolDir
    Where converted PNGs are written. Its parent directory holds the pause
    marker, exclude.txt and config.json.

.PARAMETER PollMs
    How often `watch` checks the clipboard sequence number.

.PARAMETER RetentionHours
    How long a spooled file survives after it was last used.

.PARAMETER ReassertGuardMs
    How long `watch` keeps watching after publishing, so that an application
    re-asserting the original image does not leave the Consumer without a path.
    Zero disables the guard. Ignored by `once`.

.PARAMETER Exclude
    Process names never to convert from, added to whatever exclude.txt lists.
    Applies to `watch` only -- see the note below.

.NOTES
    Defaults for SpoolDir, PollMs and RetentionHours live in
    ClipDual.Common.ps1, and are overridden by config.json, which is in turn
    overridden by an explicit parameter. See ADR-0006.

    Exclusions apply to `watch` only. In `once` the conversion runs on your
    paste keypress, so the foreground window is the terminal rather than the
    application you copied from, and there is nothing meaningful to exclude.
    See ADR-0002.

    Requires STA. powershell.exe is STA by default; pwsh is not. Launch with:
        powershell.exe -STA -NoProfile -File ClipDual.ps1 watch
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('watch', 'once', 'purge', 'pause', 'resume', 'status')]
    [string] $Verb = 'status',

    [string]   $SpoolDir,
    [int]      $PollMs,
    [int]      $RetentionHours,
    [int]      $ReassertGuardMs,
    [string[]] $Exclude = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'ClipDual.Common.ps1')

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

Add-Type -Namespace ClipDual -Name Native -MemberDefinition @'
    [DllImport("user32.dll")]
    public static extern uint GetClipboardSequenceNumber();

    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
'@

# config.json lives beside the spool. Resolving SpoolDir needs the config and
# locating the config needs a spool, so the file is looked for under whichever
# root the user named explicitly, falling back to the default root. A config
# that relocates the spool therefore still lives at the default root itself.
$configRoot = if ($PSBoundParameters.ContainsKey('SpoolDir')) {
    Split-Path -Parent $SpoolDir
} else {
    Split-Path -Parent $CD_Defaults.SpoolDir
}
$config = Get-CDConfig -Path (Join-Path $configRoot 'config.json')

$SpoolDir       = Resolve-CDSetting -Name 'SpoolDir'       -Bound $PSBoundParameters -Config $config -Value $SpoolDir
$PollMs         = Resolve-CDSetting -Name 'PollMs'         -Bound $PSBoundParameters -Config $config -Value $PollMs
$RetentionHours = Resolve-CDSetting -Name 'RetentionHours' -Bound $PSBoundParameters -Config $config -Value $RetentionHours
$ReassertGuardMs = Resolve-CDSetting -Name 'ReassertGuardMs' -Bound $PSBoundParameters -Config $config -Value $ReassertGuardMs

$Paths = Get-CDPaths -SpoolDir $SpoolDir

function Assert-Sta {
    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
        throw "Clipboard access requires STA. Relaunch with: powershell.exe -STA -NoProfile -File ClipDual.ps1 $Verb"
    }
}

function Get-ForegroundProcessName {
    # The one part of exclusion that cannot be tested: it reads live machine
    # state. Kept deliberately thin, with the decision it feeds -- Test-CDExcluded
    # -- pure and covered by the suite.
    #
    # Returns $null when the window has no resolvable process, which
    # Test-CDExcluded treats as excluded rather than allowed.
    try {
        $handle = [ClipDual.Native]::GetForegroundWindow()
        $procId = 0
        [void][ClipDual.Native]::GetWindowThreadProcessId($handle, [ref] $procId)
        if ($procId -eq 0) { return $null }
        return (Get-Process -Id $procId -ErrorAction Stop).ProcessName
    }
    catch { return $null }
}

function Test-ExcludedSource {
    # Gating OUT on the foreground window works even though gating IN does not.
    # When you copy an image from Photoshop, Photoshop IS the foreground window.
    # When you snip with Win+Shift+S, the snip overlay is foreground and your
    # terminal is not -- which is why inclusion-by-foreground is unworkable.
    #
    # Called before the clipboard is opened, so the sample is as close to the
    # copy as polling allows. See docs/adr/0002-no-foreground-gating.md.
    $excluded = Get-CDExcludedProcess -Extra $Exclude -ExcludeFile $Paths.ExcludeFile
    if (-not $excluded) { return $false }

    $name = Get-ForegroundProcessName
    if (-not $name) {
        Write-Warning 'Foreground process could not be resolved; skipping conversion because exclusions are configured.'
        return $true
    }

    return (Test-CDExcluded -Name $name -Excluded $excluded)
}

function Get-PngBytes {
    # Prefer the source's own PNG stream: it round-trips alpha, which
    # System.Drawing.Bitmap flattens. Fall back to re-encoding the bitmap.
    #
    # That stream comes from another application, so it is checked before its
    # bytes are hashed or written: read in full (Stream.Read may short-read and
    # would leave a zero-padded tail hashed under a corrupt content address),
    # capped, and required to actually begin with a PNG signature.
    param($DataObject, [System.Drawing.Image] $Image)

    if ($DataObject.GetFormats() -contains 'PNG') {
        try {
            $stream = $DataObject.GetData('PNG')
            if ($stream -is [System.IO.Stream]) {
                if ($stream.CanSeek) {
                    if ($stream.Length -gt $CD_MaxImageBytes) {
                        Write-Warning "Clipboard PNG exceeds $($CD_MaxImageBytes / 1MB) MB; re-encoding from the bitmap instead."
                        throw 'oversize'
                    }
                    $stream.Position = 0
                }

                $ms = New-Object System.IO.MemoryStream
                try {
                    $stream.CopyTo($ms)
                    $bytes = $ms.ToArray()
                }
                finally { $ms.Dispose() }

                if ($bytes.Length -gt $CD_MaxImageBytes) {
                    Write-Warning "Clipboard PNG exceeds $($CD_MaxImageBytes / 1MB) MB; re-encoding from the bitmap instead."
                }
                elseif (-not (Test-CDPngSignature -Bytes $bytes)) {
                    Write-Warning 'Clipboard PNG format did not contain a PNG; re-encoding from the bitmap instead.'
                }
                else {
                    return $bytes
                }
            }
        }
        catch { }
    }

    $ms = New-Object System.IO.MemoryStream
    try {
        $Image.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
        return $ms.ToArray()
    }
    finally { $ms.Dispose() }
}

function Get-Sha256 {
    param([byte[]] $Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Save-SpoolFile {
    # Write to a per-process temp sidecar and move it into place. A kill
    # mid-write then leaves a .tmp the sweep collects, rather than a truncated
    # PNG sitting under a valid content address, which Test-Path would treat as
    # a cache hit forever.
    param([Parameter(Mandatory)][string] $Path, [Parameter(Mandatory)][byte[]] $Bytes)

    $temp = "$Path.$PID.tmp"
    [System.IO.File]::WriteAllBytes($temp, $Bytes)

    try {
        [System.IO.File]::Move($temp, $Path)
    }
    catch [System.IO.IOException] {
        # Another ClipDual wrote the identical content first. Same bytes by
        # construction, so its file is as good as ours.
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
}

function Convert-ClipboardImage {
    # Pure conversion. Pause and exclusion are decided by the caller, so that
    # `once` can report them distinctly and `watch` can sample the foreground
    # before the clipboard is opened.
    $ido = Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::GetDataObject() }
    if ($null -eq $ido) { return $null }

    $formats = $ido.GetFormats()
    if ($formats -contains $CD_Sentinel)  { return $null }  # already ours
    if ($formats -notcontains 'Bitmap')   { return $null }  # not an image

    $image = Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::GetImage() }
    if ($null -eq $image) { return $null }

    $bytes = Get-PngBytes -DataObject $ido -Image $image
    $hash  = Get-Sha256 -Bytes $bytes

    # Content-addressed: the hash IS the filename. Dedupe therefore survives a
    # process restart and works in `once` mode, where no in-memory state exists.
    # Another app re-asserting the same image then costs nothing.
    $path   = Join-Path $Paths.Spool ('clip-' + $hash.Substring(0, $CD_HashChars) + '.png')
    $reused = Test-Path -LiteralPath $path

    if ($reused) {
        # Keep it clear of the retention sweep while it is still in use.
        (Get-Item -LiteralPath $path).LastWriteTime = Get-Date
    }
    else {
        Save-SpoolFile -Path $path -Bytes $bytes
    }

    # Registration order matters: image formats first, so apps that prefer the
    # richest available format still choose the image over the path.
    $payload = New-Object System.Windows.Forms.DataObject
    $payload.SetImage($image)
    if ($formats -contains 'PNG') {
        try { $payload.SetData('PNG', $ido.GetData('PNG')) } catch { }
    }
    $payload.SetText($path)
    $payload.SetData($CD_Sentinel, $true)

    # copy=$true so the payload outlives this process.
    Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::SetDataObject($payload, $true) }

    return [pscustomobject]@{
        Path   = $path
        Width  = $image.Width
        Height = $image.Height
        Bytes  = $bytes.Length
        Hash   = $hash.Substring(0, 12)
        Reused = $reused
    }
}

function Invoke-ReassertGuard {
    # Snipping Tool, clipboard history and cloud clipboard sync all put the
    # original image back shortly after we publish, wiping the sentinel and
    # leaving the Consumer with no path to paste. Watch for that for a moment
    # and publish again.
    #
    # Bounded by both a wall clock and a republish count, so an application that
    # re-asserts unconditionally costs a fixed amount of work instead of an
    # endless exchange. Republishing is cheap because content addressing
    # resolves the same bytes to the file already on disk.
    #
    # `watch` only. In `once` the process exits into a paste, and a second of
    # guarding would be a second of visible hitch.
    if ($ReassertGuardMs -le 0) { return 0 }

    $deadline    = (Get-Date).AddMilliseconds($ReassertGuardMs)
    $republished = 0

    while ((Get-Date) -lt $deadline -and $republished -lt $CD_ReassertAttempts) {
        Start-Sleep -Milliseconds $CD_ReassertPollMs

        $ido = Invoke-CDWithRetry { [System.Windows.Forms.Clipboard]::GetDataObject() }
        if ($null -eq $ido) { continue }
        if (-not (Test-CDReasserted -Formats $ido.GetFormats())) { continue }

        if (Convert-ClipboardImage) { $republished++ }
    }

    return $republished
}

function Remove-StaleSpool {
    # Sweeps temp sidecars on the same cutoff: one left behind by a killed
    # write is dead weight no future conversion will ever claim.
    $cutoff = (Get-Date).AddHours(-$RetentionHours)
    Get-CDSpoolFile -SpoolDir $Paths.Spool -IncludeTemp |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

function Start-Watch {
    Assert-Sta

    # Refuse to be a second watcher. The scheduled task sets MultipleInstances
    # to IgnoreNew, but its restart-on-failure policy will still resurrect the
    # task when one watcher process dies while another is alive, leaving two.
    # Two watchers are not merely wasteful: each one's re-assertion guard sees
    # the other's publish and can answer it.
    #
    # Exit zero. A non-zero exit reads as a failure to Task Scheduler and would
    # trigger exactly the restart policy that caused the duplicate.
    $others = @(Get-CDWatcher | Where-Object { $_.ProcessId -ne $PID })
    if ($others.Count -gt 0) {
        Write-Host "A ClipDual watcher is already running (PID $($others[0].ProcessId)). Nothing to do."
        return
    }

    Write-Host "ClipDual watching. Spool: $($Paths.Spool)  (Ctrl+C to stop)"
    Remove-StaleSpool

    $lastSeq = [ClipDual.Native]::GetClipboardSequenceNumber()
    $sweepAt = (Get-Date).AddHours(1)

    while ($true) {
        $seq = [ClipDual.Native]::GetClipboardSequenceNumber()
        if ($seq -ne $lastSeq) {
            # Claim this event before doing any work. Our own SetDataObject
            # bumps the sequence number again; the next iteration picks that up,
            # opens the clipboard and finds the sentinel, which is the one
            # mechanism that decides "already ours". Adopting the post-conversion
            # number here instead would silently discard any third-party
            # clipboard write that landed while we were converting.
            $lastSeq = $seq

            try {
                if (-not (Test-CDPaused -Marker $Paths.PausedMarker) -and -not (Test-ExcludedSource)) {
                    $r = Convert-ClipboardImage
                    if ($r) {
                        $word = if ($r.Reused) { 'reused' } else { 'saved ' }
                        Write-Host ("[{0}] {1} {2}x{3} {4} -> {5}" -f `
                            (Get-Date -Format 'HH:mm:ss'), $word, $r.Width, $r.Height, $r.Hash, $r.Path)

                        $republished = Invoke-ReassertGuard
                        if ($republished -gt 0) {
                            Write-Host ("[{0}] republished after {1} re-assertion(s)" -f `
                                (Get-Date -Format 'HH:mm:ss'), $republished)
                        }
                    }
                }
            }
            catch { Write-Warning $_.Exception.Message }
        }

        if ((Get-Date) -gt $sweepAt) { Remove-StaleSpool; $sweepAt = (Get-Date).AddHours(1) }
        Start-Sleep -Milliseconds $PollMs
    }
}

function Show-Status {
    $files   = @(Get-CDSpoolFile -SpoolDir $Paths.Spool)
    $totalKb = if ($files.Count -gt 0) { [math]::Round(($files | Measure-Object Length -Sum).Sum / 1KB, 1) } else { 0 }

    [pscustomobject]@{
        Spool           = $Paths.Spool
        Files           = $files.Count
        SizeKB          = $totalKb
        RetentionHours  = $RetentionHours
        ReassertGuardMs = $ReassertGuardMs
        Paused          = (Test-CDPaused -Marker $Paths.PausedMarker)
        WatcherRunning  = (@(Get-CDWatcher).Count -gt 0)
        Excluded        = (Get-CDExcludedProcess -Extra $Exclude -ExcludeFile $Paths.ExcludeFile) -join ', '
    }
}

# --- entry point ---------------------------------------------------------

New-Item -ItemType Directory -Path $Paths.Spool -Force | Out-Null

switch ($Verb) {
    'watch' { Start-Watch }

    'once' {
        Assert-Sta

        # No exclusion check here: at paste time the foreground window is the
        # host, not the application the image was copied from. See ADR-0002.
        if (Test-CDPaused -Marker $Paths.PausedMarker) {
            Write-Error 'ClipDual is paused. Run "resume" to restart conversion.' -ErrorAction Continue
            exit $CD_ExitPaused
        }

        Remove-StaleSpool

        $r = Convert-ClipboardImage
        if ($r) { $r.Path }
        else {
            Write-Error 'No convertible image on clipboard.' -ErrorAction Continue
            exit $CD_ExitNoImage
        }
    }

    'purge' {
        $existing = @(Get-CDSpoolFile -SpoolDir $Paths.Spool -IncludeTemp)
        $existing | Remove-Item -Force -ErrorAction SilentlyContinue
        "Purged $($existing.Count) spooled file(s) from $($Paths.Spool)"
    }

    'pause' {
        Set-CDPaused -Marker $Paths.PausedMarker -Paused $true
        'ClipDual paused. Run "resume" to restart conversion.'
    }

    'resume' {
        Set-CDPaused -Marker $Paths.PausedMarker -Paused $false
        'ClipDual resumed.'
    }

    'status' { Show-Status }
}
