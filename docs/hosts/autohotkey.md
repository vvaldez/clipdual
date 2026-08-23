# AutoHotkey

For hosts that cannot run a program on a keypress but where you would rather not
leave a watcher resident, AutoHotkey can supply the trigger instead.

AutoHotkey v2:

```autohotkey
#Requires AutoHotkey v2.0

; Ctrl+V in Windows Terminal only
#HotIf WinActive("ahk_exe WindowsTerminal.exe")
^v:: {
    RunWait(
        'powershell.exe -STA -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden '
        '-File "C:\Users\you\Projects\clipdual\ClipDual.ps1" once',
        , "Hide"
    )
    Send("^v")
}
#HotIf
```

`RunWait` blocks until conversion finishes, so the paste always sees the updated
clipboard. Restrict the hotkey with `#HotIf WinActive(...)` — a global Ctrl+V
override affects every application on the machine.

`once` exits `0` when it converted an image, `1` when the clipboard held nothing
convertible, and `2` when ClipDual is paused. The binding above pastes
regardless, which is usually what you want; read `RunWait`'s return value if you
would rather branch on it.

Exclusions do not apply in this mode. Conversion runs on your paste keypress, so
the foreground window is the terminal rather than the application you copied
from — see [ADR-0002](../adr/0002-no-foreground-gating.md). If you need
exclusions, run `watch`.

This is the approach existing tools take. It is offered here as an option rather
than a requirement: the scheduled task in `Install.ps1` needs no third-party
dependency.
