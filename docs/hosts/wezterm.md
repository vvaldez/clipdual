# WezTerm

WezTerm can run a program from a key binding, so it needs no background process
at all. Use `once`, and do not run `Install.ps1`.

Add to `.wezterm.lua`:

```lua
local wezterm = require 'wezterm'
local act = wezterm.action

return {
  keys = {
    {
      key = 'v',
      mods = 'CTRL',
      action = wezterm.action_callback(function(window, pane)
        wezterm.run_child_process {
          'powershell.exe', '-STA', '-NoProfile', '-ExecutionPolicy', 'Bypass',
          '-File', [[C:\Users\you\Projects\clipdual\ClipDual.ps1]], 'once',
        }
        window:perform_action(act.PasteFrom 'Clipboard', pane)
      end),
    },
  },
}
```

The path is a Lua long string, `[[...]]`, not a quoted one. Lua processes escape
sequences inside single quotes, and a Windows path is full of them — in this
path alone, `\U`, `\P` and `\c` are all invalid escapes and the config fails to
load. Doubling every backslash works too.

Ctrl+V now converts the clipboard, then pastes. If the clipboard holds text
rather than an image, `once` exits without changing anything and the paste
proceeds normally.

## Exit codes

`once` exits `0` when it converted an image, `1` when the clipboard held nothing
convertible, and `2` when ClipDual is paused. The binding above ignores them and
pastes regardless, which is usually what you want.

## Exclusions do not apply here

Conversion runs on your paste keypress, so the foreground window is WezTerm, not
the application you copied the image from. There is nothing meaningful to
exclude, and `once` therefore skips the check — see
[ADR-0002](../adr/0002-no-foreground-gating.md). If you need exclusions, run
`watch`.

## Cost

`run_child_process` blocks WezTerm's GUI thread until the process exits, so
every Ctrl+V carries PowerShell's interpreter startup as a visible hitch. That
cost, and the trade behind accepting it, are recorded in
[ADR-0003](../adr/0003-powershell-over-a-compiled-binary.md).

If that bothers you more than a background process does, run `watch` instead and
leave your Ctrl+V binding alone.
