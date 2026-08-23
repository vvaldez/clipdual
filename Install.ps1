<#
.SYNOPSIS
    Register (or remove) the ClipDual watcher as a hidden logon scheduled task.

.DESCRIPTION
    Windows Terminal, conhost and VS Code cannot run a process on a keypress,
    so `watch` mode has to be resident for those hosts. A logon-triggered
    scheduled task starts it hidden, survives reboots, and gives the user an
    off switch in a place they already know how to find.

    Hosts that CAN run a process on a keypress (WezTerm, AutoHotkey) do not
    need this at all -- see docs/hosts/.

    The task runs the script where it sits, so installation refuses to proceed
    if this directory is writable by other users on the machine. See ADR-0005.

.PARAMETER SpoolDir
    Passed through to the watcher. Omit to use the configured default.

.PARAMETER PollMs
    Passed through to the watcher. Omit to use the configured default.

.PARAMETER RetentionHours
    Passed through to the watcher. Omit to use the configured default.

.PARAMETER Exclude
    Process names to add to exclude.txt. Names already listed are left alone,
    and nothing is ever removed. Not passed to the watcher as an argument --
    -File cannot carry an array. Omit to leave exclude.txt untouched.

.NOTES
    Only parameters you actually supply are written into the task, so every
    default keeps its single home in ClipDual.Common.ps1. See ADR-0006.

.EXAMPLE
    .\Install.ps1

.EXAMPLE
    .\Install.ps1 -RetentionHours 4

.EXAMPLE
    .\Install.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch]   $Uninstall,
    [string]   $TaskName = 'ClipDual',
    [string]   $SpoolDir,
    [int]      $PollMs,
    [int]      $RetentionHours,
    [int]      $ReassertGuardMs,
    [string[]] $Exclude
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'ClipDual.Common.ps1')

$scriptPath = Join-Path $PSScriptRoot 'ClipDual.ps1'
$commonPath = Join-Path $PSScriptRoot 'ClipDual.Common.ps1'

$spool = if ($PSBoundParameters.ContainsKey('SpoolDir')) { $SpoolDir } else { $CD_Defaults.SpoolDir }
$paths = Get-CDPaths -SpoolDir $spool

function Get-UnsafeGrant {
    <#
    .SYNOPSIS
        Which broad group, if any, can modify this path?
    .DESCRIPTION
        Compares against well-known SIDs rather than account names, which are
        localised. Anything a non-owner group can rewrite is a place we must
        not point a logon-triggered task at.
    #>
    param([Parameter(Mandatory)][string] $Path)

    $broad = @(
        'S-1-1-0',       # Everyone
        'S-1-5-7',       # Anonymous Logon
        'S-1-5-11',      # Authenticated Users
        'S-1-5-32-545',  # BUILTIN\Users
        'S-1-5-32-546'   # BUILTIN\Guests
    )

    $rights = [System.Security.AccessControl.FileSystemRights]
    $mutating =
        $rights::WriteData -bor                    # replace file contents / create files
        $rights::AppendData -bor
        $rights::Delete -bor
        $rights::DeleteSubdirectoriesAndFiles -bor
        $rights::ChangePermissions -bor
        $rights::TakeOwnership

    foreach ($ace in (Get-Acl -LiteralPath $Path).Access) {
        if ($ace.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }

        try { $sid = $ace.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value }
        catch { continue }

        if ($broad -notcontains $sid) { continue }
        if (([int] $ace.FileSystemRights -band [int] $mutating) -ne 0) {
            return $ace.IdentityReference.Value
        }
    }

    return $null
}

function Assert-SafeScriptLocation {
    # A logon task running -ExecutionPolicy Bypass against a path other users
    # can rewrite is code execution as this user at every logon. Directories
    # created directly under C:\ inherit exactly that: C:\ grants Authenticated
    # Users an inheritable Modify. See ADR-0005.
    foreach ($path in @($PSScriptRoot, $scriptPath, $commonPath)) {
        $grantee = Get-UnsafeGrant -Path $path
        if ($grantee) {
            throw @"
Refusing to install: '$path' can be modified by '$grantee'.

The scheduled task runs this script at every logon, so anyone who can rewrite
it can run code as you. Clone somewhere only you can write -- under
$env:USERPROFILE, for example -- and run Install.ps1 again from there.
"@
        }
    }
}

if ($Uninstall) {
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "Removed scheduled task '$TaskName'."
    }
    else {
        Write-Host "No scheduled task named '$TaskName' found."
    }

    # Scoped to this clone. Unscoped, uninstalling one installation stops a
    # watcher belonging to another copy of ClipDual entirely.
    Get-CDWatcher -ScriptPath $scriptPath | ForEach-Object {
        Write-Host "Stopping running watcher (PID $($_.ProcessId))."
        Stop-Process -Id $_.ProcessId -Force
    }

    # A pause marker left behind outlives the thing it was pausing: reinstall
    # later and the watcher runs but converts nothing.
    if (Test-CDPaused -Marker $paths.PausedMarker) {
        Set-CDPaused -Marker $paths.PausedMarker -Paused $false
        Write-Host 'Cleared the pause marker.'
    }

    Write-Host ''
    Write-Host "Spooled images were NOT deleted. To remove them:"
    Write-Host "    .\ClipDual.ps1 purge"
    return
}

if (-not (Test-Path -LiteralPath $scriptPath)) {
    throw "ClipDual.ps1 not found next to Install.ps1 (looked in $PSScriptRoot)."
}
if (-not (Test-Path -LiteralPath $commonPath)) {
    throw "ClipDual.Common.ps1 not found next to Install.ps1 (looked in $PSScriptRoot)."
}

Assert-SafeScriptLocation

New-Item -ItemType Directory -Path $paths.Spool -Force | Out-Null

# Exclusions go to exclude.txt, never into the task arguments. powershell.exe
# -File cannot carry an array: every spelling of -Exclude a,b arrives as the
# single name "a,b", which matches no process. The file is the better home
# anyway, being re-read on every conversion and editable without a reinstall.
if ($PSBoundParameters.ContainsKey('Exclude')) {
    $added = @(Add-CDExcludedProcess -ExcludeFile $paths.ExcludeFile -Names $Exclude)
    if ($added.Count -gt 0) {
        Write-Host "Added to $($paths.ExcludeFile): $($added -join ', ')"
    }
    else {
        Write-Host "Already excluded, nothing to add: $($Exclude -join ', ')"
    }
}

# Only forward what the user actually typed, so ClipDual.Common.ps1 stays the
# one home for every default value.
$arguments = "-STA -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`" watch"
foreach ($name in @('SpoolDir', 'PollMs', 'RetentionHours', 'ReassertGuardMs')) {
    if (-not $PSBoundParameters.ContainsKey($name)) { continue }
    $arguments += " -$name `"$($PSBoundParameters[$name])`""
}

# -STA because clipboard access requires it. -WindowStyle Hidden and the task's
# own hidden setting together keep a console from flashing at every logon.
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arguments

$trigger  = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -DontStopOnIdleEnd `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -Hidden

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $action `
    -Trigger $trigger `
    -Principal $principal `
    -Settings $settings `
    -Description 'ClipDual - republishes clipboard images with a file path alongside them.' `
    -Force | Out-Null

Start-ScheduledTask -TaskName $TaskName

Write-Host "Installed. ClipDual will start hidden at every logon."
Write-Host ""
Write-Host "  Spool     $($paths.Spool)"
Write-Host "  Status    .\ClipDual.ps1 status"
Write-Host "  Pause     .\ClipDual.ps1 pause"
Write-Host "  Purge     .\ClipDual.ps1 purge"
Write-Host "  Remove    .\Install.ps1 -Uninstall"
Write-Host ""
Write-Host "Every image you copy is now written to disk in plain form."
Write-Host "See the Security section of README.md."
