# Windows Terminal

Windows Terminal cannot run a program when you press a key. Every action it
supports either emits bytes (`sendInput`) or manipulates its own UI; the ones
that accept a `commandline` (`newTab`, `splitPane`, `newWindow`) spawn a visible
tab and steal focus. So Windows Terminal needs `watch` mode.

```powershell
.\Install.ps1
```

## Make Ctrl+V paste text

If you previously unbound `ctrl+v` to try to get image paste working, put it
back — ClipDual needs the ordinary text paste to deliver the path.

`settings.json` (Ctrl+, then "Open JSON file"):

```json
{
    "id": "Terminal.PasteFromClipboard",
    "keys": "ctrl+v"
}
```

Settings hot-reload on save. No restart.

## Two unrelated annoyances worth fixing while you are here

Neither is a ClipDual concern, but both bite the same people.

**Shift+Enter should insert a newline, not submit.** Add to `actions`:

```json
{
    "command": { "action": "sendInput", "input": "\u001b\r" },
    "id": "User.sendInput.shiftEnterNewline"
}
```

and bind it:

```json
{
    "keys": "shift+enter",
    "id": "User.sendInput.shiftEnterNewline"
}
```

**Ctrl+C not copying a selection.** Set `"copyOnSelect": true` at the top level.
Selecting then copies immediately, and `Ctrl+C` with no selection still sends
SIGINT to the running program. If a full-screen program is capturing the mouse,
hold Shift while dragging to select.
