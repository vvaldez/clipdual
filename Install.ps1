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

.EXAMPLE
    .\Install.ps1

.EXAMPLE
    .\Install.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch] $Uninstall,
    [string] $TaskName = 'ClipDual'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path $PSScriptRoot 'ClipDual.ps1'
$rootDir    = Join-Path $env:LOCALAPPDATA 'clipdual'

if ($Uninstall) {
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if ($existing) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        Write-Host "Removed scheduled task '$TaskName'."
    }
    else {
        Write-Host "No scheduled task named '$TaskName' found."
    }

    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
        Where-Object { $_.CommandLine -like '*ClipDual.ps1*watch*' } |
        ForEach-Object {
            Write-Host "Stopping running watcher (PID $($_.ProcessId))."
            Stop-Process -Id $_.ProcessId -Force
        }

    Write-Host ''
    Write-Host "Spooled images were NOT deleted. To remove them:"
    Write-Host "    .\ClipDual.ps1 purge"
    return
}

if (-not (Test-Path $scriptPath)) {
    throw "ClipDual.ps1 not found next to Install.ps1 (looked in $PSScriptRoot)."
}

New-Item -ItemType Directory -Path (Join-Path $rootDir 'spool') -Force | Out-Null

# -STA because clipboard access requires it. -WindowStyle Hidden and the task's
# own hidden setting together keep a console from flashing at every logon.
$action = New-ScheduledTaskAction `
    -Execute 'powershell.exe' `
    -Argument "-STA -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`" watch"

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
Write-Host "  Spool     $rootDir\spool"
Write-Host "  Status    .\ClipDual.ps1 status"
Write-Host "  Pause     .\ClipDual.ps1 pause"
Write-Host "  Purge     .\ClipDual.ps1 purge"
Write-Host "  Remove    .\Install.ps1 -Uninstall"
Write-Host ""
Write-Host "Every image you copy is now written to disk in plain form."
Write-Host "See the Security section of README.md."
