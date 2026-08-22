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

.EXAMPLE
    .\ClipDual.ps1 watch
    Run the watcher in the foreground. Install.ps1 runs this hidden at logon.

.EXAMPLE
    .\ClipDual.ps1 once
    One-shot conversion, for hosts that can run a process on a keypress
    (WezTerm, AutoHotkey). See docs/hosts/.

.NOTES
    Requires STA. powershell.exe is STA by default; pwsh is not. Launch with:
        powershell.exe -STA -NoProfile -File ClipDual.ps1 watch
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('watch', 'once', 'purge', 'pause', 'resume', 'status')]
    [string] $Verb = 'status',

    [string]   $SpoolDir       = (Join-Path $env:LOCALAPPDATA 'clipdual\spool'),
    [int]      $PollMs         = 300,
    [int]      $RetentionHours = 24,
    [string[]] $Exclude        = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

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

$RootDir      = Split-Path -Parent $SpoolDir
$PausedMarker = Join-Path $RootDir 'paused'
$ExcludeFile  = Join-Path $RootDir 'exclude.txt'

# Custom clipboard format used as a sentinel. Its presence means we already
# converted this payload, so we must not convert it again -- otherwise our own
# SetDataObject call retriggers the watcher forever.
#
# The sentinel only defends against our own writes. Snipping Tool, clipboard
# history and cloud-clipboard sync all re-assert the original image afterwards,
# which wipes it. Content-addressed filenames are what stop those re-assertions
# from each producing a redundant spool file.
$SENTINEL = 'ClipDual.Processed'

function Assert-Sta {
    if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
        throw "Clipboard access requires STA. Relaunch with: powershell.exe -STA -NoProfile -File ClipDual.ps1 $Verb"
    }
}

function Invoke-WithRetry {
    # The clipboard is a single global resource. Any app may hold it open at the
    # moment we ask, which surfaces as ExternalException. Retry briefly.
    param([scriptblock] $Action, [int] $Attempts = 5, [int] $DelayMs = 60)

    for ($i = 1; $i -le $Attempts; $i++) {
        try { return & $Action }
        catch [System.Runtime.InteropServices.ExternalException] {
            if ($i -eq $Attempts) { throw }
            Start-Sleep -Milliseconds $DelayMs
        }
    }
}

function Get-ExcludedProcess {
    # Read on every conversion so edits to exclude.txt take effect live, with no
    # watcher restart.
    $names = @($Exclude)
    if (Test-Path $ExcludeFile) {
        $names += Get-Content $ExcludeFile -Encoding UTF8 |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and -not $_.StartsWith('#') }
    }
    return @($names | ForEach-Object { $_ -replace '\.exe$', '' })
}

function Test-Excluded {
    # Gating OUT on the foreground window works even though gating IN does not.
    # When you copy an image from Photoshop, Photoshop IS the foreground window.
    # When you snip with Win+Shift+S, the snip overlay is foreground and your
    # terminal is not -- which is why inclusion-by-foreground is unworkable.
    # See docs/adr/0002-no-foreground-gating.md.
    $excluded = Get-ExcludedProcess
    if (-not $excluded) { return $false }

    try {
        $handle = [ClipDual.Native]::GetForegroundWindow()
        $procId = 0
        [void][ClipDual.Native]::GetWindowThreadProcessId($handle, [ref] $procId)
        if ($procId -eq 0) { return $false }
        $name = (Get-Process -Id $procId -ErrorAction Stop).ProcessName
        return ($excluded -contains $name)
    }
    catch { return $false }
}

function Get-PngBytes {
    # Prefer the source's own PNG stream: it round-trips alpha, which
    # System.Drawing.Bitmap flattens. Fall back to re-encoding the bitmap.
    param($DataObject, [System.Drawing.Image] $Image)

    if ($DataObject.GetFormats() -contains 'PNG') {
        try {
            $stream = $DataObject.GetData('PNG')
            if ($stream -is [System.IO.Stream]) {
                $buffer = New-Object byte[] $stream.Length
                $stream.Position = 0
                [void]$stream.Read($buffer, 0, $buffer.Length)
                return $buffer
            }
        }
        catch { }
    }

    $ms = New-Object System.IO.MemoryStream
    $Image.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    return $ms.ToArray()
}

function Get-Sha256 {
    param([byte[]] $Bytes)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '') }
    finally { $sha.Dispose() }
}

function Convert-ClipboardImage {
    if (Test-Path $PausedMarker) { return $null }

    $ido = Invoke-WithRetry { [System.Windows.Forms.Clipboard]::GetDataObject() }
    if ($null -eq $ido) { return $null }

    $formats = $ido.GetFormats()
    if ($formats -contains $SENTINEL)   { return $null }  # already ours
    if ($formats -notcontains 'Bitmap') { return $null }  # not an image
    if (Test-Excluded)                  { return $null }  # excluded source app

    $image = Invoke-WithRetry { [System.Windows.Forms.Clipboard]::GetImage() }
    if ($null -eq $image) { return $null }

    $bytes = Get-PngBytes -DataObject $ido -Image $image
    $hash  = Get-Sha256 -Bytes $bytes

    # Content-addressed: the hash IS the filename. Dedupe therefore survives a
    # process restart and works in `once` mode, where no in-memory state exists.
    # Another app re-asserting the same image then costs nothing.
    $path   = Join-Path $SpoolDir ('clip-' + $hash.Substring(0, 16) + '.png')
    $reused = Test-Path $path

    if ($reused) {
        # Keep it clear of the retention sweep while it is still in use.
        (Get-Item $path).LastWriteTime = Get-Date
    }
    else {
        [System.IO.File]::WriteAllBytes($path, $bytes)
    }

    # Registration order matters: image formats first, so apps that prefer the
    # richest available format still choose the image over the path.
    $payload = New-Object System.Windows.Forms.DataObject
    $payload.SetImage($image)
    if ($formats -contains 'PNG') {
        try { $payload.SetData('PNG', $ido.GetData('PNG')) } catch { }
    }
    $payload.SetText($path)
    $payload.SetData($SENTINEL, $true)

    # copy=$true so the payload outlives this process.
    Invoke-WithRetry { [System.Windows.Forms.Clipboard]::SetDataObject($payload, $true) }

    return [pscustomobject]@{
        Path   = $path
        Width  = $image.Width
        Height = $image.Height
        Bytes  = $bytes.Length
        Hash   = $hash.Substring(0, 12)
        Reused = $reused
    }
}

function Remove-StaleSpool {
    $cutoff = (Get-Date).AddHours(-$RetentionHours)
    Get-ChildItem -Path $SpoolDir -Filter 'clip-*.png' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        Remove-Item -Force -ErrorAction SilentlyContinue
}

function Start-Watch {
    Assert-Sta
    Write-Host "ClipDual watching. Spool: $SpoolDir  (Ctrl+C to stop)"
    Remove-StaleSpool

    $lastSeq = [ClipDual.Native]::GetClipboardSequenceNumber()
    $sweepAt = (Get-Date).AddHours(1)

    while ($true) {
        $seq = [ClipDual.Native]::GetClipboardSequenceNumber()
        if ($seq -ne $lastSeq) {
            try {
                $r = Convert-ClipboardImage
                if ($r) {
                    $word = if ($r.Reused) { 'reused' } else { 'saved ' }
                    Write-Host ("[{0}] {1} {2}x{3} {4} -> {5}" -f `
                        (Get-Date -Format 'HH:mm:ss'), $word, $r.Width, $r.Height, $r.Hash, $r.Path)
                }
            }
            catch { Write-Warning $_.Exception.Message }

            # Re-read: our own write bumped the sequence number. Swallow it here
            # so the next iteration does not treat it as a fresh event.
            $lastSeq = [ClipDual.Native]::GetClipboardSequenceNumber()
        }

        if ((Get-Date) -gt $sweepAt) { Remove-StaleSpool; $sweepAt = (Get-Date).AddHours(1) }
        Start-Sleep -Milliseconds $PollMs
    }
}

function Show-Status {
    $files   = @(Get-ChildItem -Path $SpoolDir -Filter 'clip-*.png' -File -ErrorAction SilentlyContinue)
    $totalKb = if ($files.Count -gt 0) { [math]::Round(($files | Measure-Object Length -Sum).Sum / 1KB, 1) } else { 0 }
    $running = @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like '*ClipDual.ps1*watch*' })

    [pscustomobject]@{
        Spool          = $SpoolDir
        Files          = $files.Count
        SizeKB         = $totalKb
        RetentionHours = $RetentionHours
        Paused         = (Test-Path $PausedMarker)
        WatcherRunning = ($running.Count -gt 0)
        Excluded       = (Get-ExcludedProcess) -join ', '
    }
}

# --- entry point ---------------------------------------------------------

New-Item -ItemType Directory -Path $SpoolDir -Force | Out-Null

switch ($Verb) {
    'watch' { Start-Watch }

    'once' {
        Assert-Sta
        $r = Convert-ClipboardImage
        if ($r) { $r.Path }
        else {
            Write-Error 'No convertible image on clipboard.' -ErrorAction Continue
            exit 1
        }
    }

    'purge' {
        $existing = @(Get-ChildItem -Path $SpoolDir -Filter 'clip-*.png' -File -ErrorAction SilentlyContinue)
        $existing | Remove-Item -Force -ErrorAction SilentlyContinue
        "Purged $($existing.Count) spooled file(s) from $SpoolDir"
    }

    'pause' {
        New-Item -ItemType File -Path $PausedMarker -Force | Out-Null
        'ClipDual paused. Run "resume" to restart conversion.'
    }

    'resume' {
        Remove-Item $PausedMarker -Force -ErrorAction SilentlyContinue
        'ClipDual resumed.'
    }

    'status' { Show-Status }
}
