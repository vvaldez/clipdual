# ClipDual

**Paste images into Windows apps that only understand text.**

Copy an image. ClipDual writes it to disk and puts the file path on the clipboard *alongside* the image, not instead of it. Your terminal's `Ctrl+V` receives the path. Your browser's `Ctrl+V` still receives the picture. One copy, both work.

```
             ┌─ Bitmap / PNG ──────► browser, Slack, Word    (unchanged)
clipboard ───┤
             └─ text: C:\...\clip-3f2a9c1e….png ──► terminal, CLI tools
```

---

## ⚠ Security: read this first

**Every image you copy is written to disk as an unencrypted PNG.**

People screenshot password managers, `.env` files, cloud consoles, private messages. While ClipDual is running, all of it lands in `%LOCALAPPDATA%\clipdual\spool\`.

- Files inherit your user profile's permissions. They are not encrypted, and they cannot be — the entire point is handing a *readable file path* to another program.
- Files are deleted after 24 hours by default (`-RetentionHours`, or `RetentionHours` in `config.json`).
- `.\ClipDual.ps1 purge` deletes them all immediately.
- `.\ClipDual.ps1 pause` stops conversion without stopping the watcher, and stays paused across reboots until you `resume`.
- Add apps you never want converted to `%LOCALAPPDATA%\clipdual\exclude.txt`, one process name per line. **Exclusions apply to `watch` mode only** — see [ADR-0002](docs/adr/0002-no-foreground-gating.md).

If that trade is not acceptable to you, do not install this.

---

## The problem

Some apps read text from the clipboard but never look for an image. Paste a screenshot into one and nothing happens — no error, no hint, just silence.

The case that motivated this: Claude Code on Windows, where `Ctrl+V` and `Alt+V` both fail with

```
No image found in clipboard. Use alt+v to paste images
```

even though the image is demonstrably present in `Bitmap` and `PNG` formats. Open upstream since early 2026 — [#68021](https://github.com/anthropics/claude-code/issues/68021), [#57316](https://github.com/anthropics/claude-code/issues/57316), [#26679](https://github.com/anthropics/claude-code/issues/26679), [#22068](https://github.com/anthropics/claude-code/issues/22068), [#9124](https://github.com/anthropics/claude-code/issues/9124), [#32791](https://github.com/anthropics/claude-code/issues/32791).

ClipDual is not specific to it. Anything that accepts a file path but not a clipboard bitmap works the same way: Codex CLI, Aider, Gemini CLI, any REPL, any SSH session.

## Why not just replace the clipboard?

Because then you lose the image. Existing tools save the PNG and *overwrite* the clipboard with the path — so pasting into a browser afterwards gives you a string of text where you wanted a picture.

ClipDual **adds** a text format and keeps every image format intact. Nothing that could use the image before loses it.

## Install

```powershell
git clone https://github.com/vvaldez/clipdual
cd clipdual
.\Install.ps1
```

That registers a hidden scheduled task so `watch` starts at every logon. Remove it with `.\Install.ps1 -Uninstall`.

**Clone it somewhere only you can write** — under your user profile, not `C:\` or `C:\ProgramData`. The scheduled task runs the script from wherever you cloned it, so a directory other accounts can modify becomes code execution as you at every logon. `Install.ps1` checks and refuses rather than warning; see [ADR-0005](docs/adr/0005-refuse-to-install-from-a-writable-clone.md).

Requires Windows PowerShell 5.1, which ships with Windows. Nothing to compile, nothing to download, no dependencies.

> Cloning with `git` avoids the `RemoteSigned` execution-policy block. If you download a ZIP instead, run `Get-ChildItem -Recurse *.ps1 | Unblock-File` first.

## Usage

| Command | Effect |
|---|---|
| `.\ClipDual.ps1 watch` | Run resident, converting each clipboard image as it appears |
| `.\ClipDual.ps1 once` | Convert the current clipboard image, print the path, exit |
| `.\ClipDual.ps1 status` | Spool location, file count, size, pause state, watcher state |
| `.\ClipDual.ps1 pause` | Suspend conversion; watcher keeps running |
| `.\ClipDual.ps1 resume` | Resume conversion |
| `.\ClipDual.ps1 purge` | Delete every spooled file now |

`once` exits `0` on a conversion, `1` when the clipboard holds nothing convertible, and `2` when ClipDual is paused.

### Configuration

`SpoolDir`, `PollMs`, `RetentionHours` and `ReassertGuardMs` resolve in this order: an explicit parameter, then `%LOCALAPPDATA%\clipdual\config.json`, then the built-in default ([ADR-0006](docs/adr/0006-configuration-precedence.md)).

```json
{ "RetentionHours": 4, "PollMs": 250, "ReassertGuardMs": 1000 }
```

`Install.ps1` accepts the same settings and bakes only what you pass into the scheduled task:

```powershell
.\Install.ps1 -RetentionHours 4
```

Exclusions live separately, in `exclude.txt`, because that file is re-read on every conversion — edit it and the running watcher picks it up with no restart. `Install.ps1 -Exclude photoshop,gimp` adds names to it rather than baking them into the task, which also sidesteps the fact that `powershell.exe -File` cannot carry a list.

### Which mode do I want?

Depends entirely on your terminal, because most of them cannot run a program when you press a key.

| Host | Mode | Why |
|---|---|---|
| Windows Terminal | `watch` | No action type can run a process — [setup](docs/hosts/windows-terminal.md) |
| conhost, VS Code, Cursor | `watch` | Same |
| WezTerm | `once` | Lua can call it on `Ctrl+V` — no background process at all — [setup](docs/hosts/wezterm.md) |
| Any, with AutoHotkey | `once` | Global hotkey — [setup](docs/hosts/autohotkey.md) |

## How it works

1. Poll `GetClipboardSequenceNumber` (cheap; no clipboard open until something changes).
2. On change, if the clipboard holds an image and is not already ours, read it.
3. Hash the PNG bytes. **The hash is the filename** — so the same image copied twice never spools twice, even across process restarts.
4. Publish a new `DataObject` carrying the image formats *first*, then the path as text, then a private sentinel format marking it as ours.

The sentinel stops ClipDual retriggering on its own write. Content addressing handles the other direction: Snipping Tool, clipboard history and cloud-clipboard sync all re-assert the original image afterwards and wipe the sentinel, which would otherwise produce a duplicate file per re-assertion.

Design decisions and their trade-offs are recorded in [`docs/adr/`](docs/adr/). Vocabulary is in [`CONTEXT.md`](CONTEXT.md).

## Known issues

- **Format preference is measured at both layers; the app still decides.** Native Windows applications enumerate a ClipDual payload as `CF_BITMAP`, `CF_UNICODETEXT`, `CF_TEXT`, `CF_DIB`, `CF_DIBV5` — image first, so one that takes the first format it understands gets the picture. Chromium applications, which includes every Electron app, see the same payload **normalised the other way round**: `clipboardData.types` reads `text/plain` then `Files`, with the PNG present as a 3 KB `image/png` file. So a Chromium app iterating `types` reaches the path first, while one that checks `files` first — which is how image paste is normally implemented — gets the image. Either way the choice belongs to the receiving application; `GetPriorityClipboardFormat` answers purely in the caller's stated order, and nothing ClipDual publishes can override it ([ADR-0001](docs/adr/0001-add-a-format-never-replace-the-image.md)). Which branch Word, Slack and Discord take is still unmeasured — see [the test checklist](docs/format-preference-checklist.md) and please open an issue with results. If an app pastes a path where you wanted a picture, add it to `exclude.txt`.
- **No `CF_HDROP` is published.** Applications that accept images only as dropped *files*, rather than as clipboard bitmaps or as text, will not see anything to attach.
- **ClipDual does not get the last word by right.** Any application can overwrite the clipboard after us, and Windows offers no way to prevent it. In `watch`, a bounded guard answers the common case: after publishing, ClipDual keeps watching for a second and republishes if it finds a plain image where its payload was, which covers Snipping Tool, clipboard history and cloud clipboard sync. It is capped at three republishes so it can never become a fight, and `once` skips it entirely rather than adding a second of hitch to a keypress. Set `ReassertGuardMs` to `0` to turn it off.
- **`once` mode pays PowerShell's interpreter startup** on every keypress, which is noticeable as a hitch. The measurement and the trade are in [ADR-0003](docs/adr/0003-powershell-over-a-compiled-binary.md).
- **Exclusion is best-effort in `watch`.** The foreground window is sampled as soon as a clipboard change is seen, but that is up to one poll interval after the copy. An unresolvable process is treated as excluded rather than allowed.

## Development

```powershell
powershell.exe -STA -NoProfile -File tests\Run-Tests.ps1
```

```powershell
powershell.exe -NoProfile -File tests\Run-Tests.ps1 -PureOnly   # no clipboard needed
powershell.exe -NoProfile -File tests\Test-Standards.ps1        # BOM, parse, 5.1 constructs
```

The suite drives a real clipboard, so it overwrites whatever you had copied. It runs against an isolated spool under `%TEMP%`, and every other path derives from the spool, so your real pause marker, exclusions and config are untouched. It refuses to run while an unpaused watcher is live, since two processes racing for the same clipboard will fight.

CI runs the standards checks and the clipboard-free half on every push; the clipboard half needs a desktop session and is yours to run. Conventions, and the PowerShell 5.1 traps behind them, are in [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT
