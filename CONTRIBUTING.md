# Contributing to ClipDual

Small project, few rules. Most of what follows exists because it has already
broken something here.

## The one rule that will bite you

**Every `.ps1` file must be saved as UTF-8 _with_ a BOM.**

Windows PowerShell 5.1 reads a BOM-less file as Windows-1252. A UTF-8 em-dash
(`E2 80 94`) contains the byte `0x94`, which Windows-1252 renders as a closing
curly quote, and that breaks string parsing with cascading errors far from the
real cause. Most editors, and every AI coding assistant, save without a BOM.

After editing any script:

```powershell
$utf8Bom = New-Object System.Text.UTF8Encoding($true)
$path = 'ClipDual.ps1'
$text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
[System.IO.File]::WriteAllText($path, $text, $utf8Bom)
```

Better still, avoid non-ASCII in scripts entirely — plain `-` instead of an
em-dash sidesteps the whole class of problem. `tests\Test-Standards.ps1`
enforces both, and CI runs it.

## PowerShell 5.1, not 7

ClipDual targets Windows PowerShell 5.1 because it ships with Windows and needs
no install ([ADR-0003](docs/adr/0003-powershell-over-a-compiled-binary.md)).
Test with `powershell.exe`, never `pwsh`. Consequences worth knowing:

| Don't | Why | Instead |
|---|---|---|
| `&&`, `\|\|` | Not supported; parse error | `;` with `if ($?)` |
| `Out-File`, `>`, `>>` | Defaults to UTF-16LE, which breaks every non-PowerShell reader | `Out-File -Encoding utf8` |
| `Set-Content`, `Add-Content` | Defaults to the system ANSI codepage | add `-Encoding utf8` |
| `Get-Content` on a data file | Decodes as ANSI, silently mangling non-ASCII | add `-Encoding UTF8` |
| `2>&1` on a native command | Wraps stderr in `NativeCommandError`, which kills the caller under `$ErrorActionPreference = 'Stop'` | swap the preference to `Continue` around the call, as `tests\Run-Tests.ps1` does |
| `$x = if (...) { @() }` | An empty array unrolls to `$null`, and StrictMode then throws on `.Count` | assign in two steps |

`pwsh` is also not STA, and clipboard access requires STA.

## One home per fact

`ClipDual.Common.ps1` owns every constant, path derivation and predicate that
more than one script needs — the sentinel format name, spool globs, defaults,
watcher discovery, exclusion parsing. If you find yourself writing a literal
that already exists somewhere else, import it instead.

Defaults live in `$CD_Defaults` and nowhere else. Scripts declare parameters
*without* defaults and resolve them through `Resolve-CDSetting`, so that
"the user passed 24" stays distinguishable from "the default is 24".

Documentation cites rather than restates. The `~300-500ms` startup figure lives
in ADR-0003; other files link to it.

## Tests

```powershell
# full suite -- drives the real clipboard, so pause any running watcher first
.\ClipDual.ps1 pause
powershell.exe -STA -NoProfile -File tests\Run-Tests.ps1
.\ClipDual.ps1 resume

# the half that needs no desktop session, which is what CI runs
powershell.exe -NoProfile -File tests\Run-Tests.ps1 -PureOnly

# static checks: BOM, non-ASCII, parse errors, unsupported constructs
powershell.exe -NoProfile -File tests\Test-Standards.ps1
```

The suite refuses to run while an unpaused watcher is live, because a watcher
converts the clipboard before the tests can and every conversion assertion then
fails for the wrong reason.

Put logic that can be tested without a clipboard into `ClipDual.Common.ps1` as a
pure function, and test it there. That is why `Test-CDExcluded` takes a resolved
process name while `Get-ForegroundProcessName` — the part that cannot be tested
— is kept as thin as possible around it.

**CI cannot cover the clipboard.** A headless runner has no reliable clipboard
or STA desktop session, so anything touching it is skipped there. Run the full
suite locally before opening a pull request, and say in the PR that you did.

## Changing a decision

Design decisions live in [`docs/adr/`](docs/adr/), and the vocabulary the code
and docs use lives in [`CONTEXT.md`](CONTEXT.md). If a change contradicts an
existing ADR, amend that ADR in the same commit and say plainly that it reverses
the earlier position — `ADR-0004` does exactly this for the re-assertion guard.
Add a new ADR only when a decision is hard to reverse, surprising without the
context, and the result of a real trade-off.

Introducing a new domain term? Add it to `CONTEXT.md` with the `_Avoid_` list,
and use it consistently in code, comments and docs.

## Security-sensitive areas

ClipDual writes every copied image to disk unencrypted and hands the path to
other programs. Take particular care with:

- **`Install.ps1`** — registers a logon task running
  `-ExecutionPolicy Bypass -File <path>`. The ACL check in front of it is not
  optional ([ADR-0005](docs/adr/0005-refuse-to-install-from-a-writable-clone.md)).
- **`Get-PngBytes`** — reads a stream supplied by *another application*. It is
  validated and capped before its bytes are hashed or written. Keep it that way.
- **Spool filenames** — derived only from a SHA-256 hex digest, so path
  traversal is impossible by construction. Do not introduce a user-controlled
  component.
- **`Test-CDExcluded`** — fails closed. An unresolvable foreground process is
  treated as excluded, because this is the only user-facing privacy control.

## Pull requests

Say what you ran and what happened. If you ran only `-PureOnly`, say so — that
is useful and honest, and someone with a desktop session can run the rest.
