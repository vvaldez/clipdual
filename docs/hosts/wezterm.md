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
          '-File', 'C:\Users\you\Projects\clipdual\ClipDual.ps1', 'once',
        }
        window:perform_action(act.PasteFrom 'Clipboard', pane)
      end),
    },
  },
}
```

Ctrl+V now converts the clipboard, then pastes. If the clipboard holds text
rather than an image, `once` exits without changing anything and the paste
proceeds normally.

## Cost

`run_child_process` blocks WezTerm's GUI thread until the process exits, so
every Ctrl+V carries the ~300-500ms PowerShell startup as a visible hitch. This
is the trade recorded in [ADR-0003](../adr/0003-powershell-over-a-compiled-binary.md).

If that bothers you more than a background process does, run `watch` instead and
leave your Ctrl+V binding alone.
