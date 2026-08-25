# Format preference: manual test checklist

When both an image and a text path sit on the clipboard, each application picks
which one it wants, and ClipDual cannot override that choice
([ADR-0001](adr/0001-add-a-format-never-replace-the-image.md)). Two layers have
been measured; the applications themselves have not.

**Already established, do not re-test:**

| Layer | Order seen | Consequence |
|---|---|---|
| Win32 (`EnumClipboardFormats`) | `CF_BITMAP`, `CF_UNICODETEXT`, `CF_TEXT`, `CF_DIB`, `CF_DIBV5` | A native app taking the first format it understands gets the **image** |
| Chromium (`clipboardData.types`) | `text/plain`, `Files` (PNG present, ~3 KB, `image/png`) | A Chromium app iterating `types` reaches the **path** first; one checking `files` first gets the **image** |
| `GetPriorityClipboardFormat` | Returns whatever the caller lists first | The preference is the app's, not the clipboard's |

What is unknown is which branch each real application takes. That is what this
checklist establishes.

## Prepare

1. Make sure the watcher is running and not paused:

   ```powershell
   .\ClipDual.ps1 status
   ```

   `WatcherRunning` must be `True` and `Paused` must be `False`.

2. Copy a distinctive image — one where you can tell instantly whether you got a
   picture or a string. A screenshot with large text in it works well:
   `Win+Shift+S`, grab a region containing a heading.

3. Confirm ClipDual converted it. The path is now on the clipboard as text:

   ```powershell
   .\ClipDual.ps1 status    # Files should have gone up by one
   ```

**Re-copy the image before every single test below.** Pasting does not consume
the clipboard, but other applications re-assert it, clipboard managers rewrite
it, and a stale clipboard is the most common way this kind of test produces a
wrong answer.

## Record for each application

For every row: click into the app's normal text input, press `Ctrl+V`, and write
down which of these happened.

- **IMAGE** — a picture appears, or an image attachment is staged
- **PATH** — a `C:\Users\...\clip-....png` string appears as text
- **BOTH** — an attachment *and* the path text
- **NOTHING** — no visible effect

### The three that matter

These are the ones the README currently lists as unverified.

| # | Application | Where to paste | Result |
|---|---|---|---|
| 1 | **Word** (desktop) | A blank document | |
| 2 | **Slack** (desktop) | The message composer — a DM to yourself | |
| 3 | **Discord** (desktop) | The message box — a DM to yourself, or your own private server | |

Do not press Enter. Clear the composer afterwards with `Ctrl+A`, `Delete`.

Desktop clients are the ones to test. Slack and Discord desktop are Electron, so
their web versions behave the same and testing both adds nothing. Word desktop
is native and behaves differently from Word online — only the desktop result
counts.

### Worth adding while you are there

| # | Application | Where to paste | Result |
|---|---|---|---|
| 4 | **Claude Code** (Windows Terminal) | The prompt | should be PATH — this is the motivating case |
| 5 | **Chrome** | Gmail compose, or any rich editor | |
| 6 | **Notepad** | Anywhere | should be PATH — text-only app |
| 7 | **Paint** | A blank canvas | should be IMAGE — image-only app |
| 8 | **Explorer** address bar | Click it, paste | should be PATH |
| 9 | **Teams** | Message composer | |
| 10 | **Outlook** | A new email body | |

Rows 6, 7 and 8 are controls. If any of them gives an unexpected answer, the
clipboard is stale or the watcher is not running — fix that before trusting rows
1 to 5.

## Interpreting the result

- **IMAGE** — working as designed. Nothing to do.
- **BOTH** — acceptable. The app took the picture and the path came along as a
  caption; delete the text.
- **PATH where you wanted a picture** — this is the failure the README warns
  about. Add the app's process name to `%LOCALAPPDATA%\clipdual\exclude.txt`,
  one per line, no restart needed. Get the exact name from Task Manager's
  Details tab, or:

  ```powershell
  Get-Process | Where-Object { $_.MainWindowTitle } | Select-Object ProcessName, MainWindowTitle
  ```

- **NOTHING** — the app wants a *file drop* (`CF_HDROP`), which ClipDual does not
  publish. Note it; there is no workaround today.

## Reporting

Use the [**Format preference result**](https://github.com/vvaldez/clipdual/issues/new?template=format-preference.yml)
issue template — it asks for the version, the paste target, the result and the
control rows, which is what makes two people's answers comparable. One issue per
application; they get closed individually.

Results for rows 1, 2 and 3 are the ones that let the README's known-issues
entry be replaced with fact.
