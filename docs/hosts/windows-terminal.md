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

