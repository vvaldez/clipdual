# Settings resolve parameter, then config.json, then default

The watcher runs from a scheduled task, so its parameters are fixed at install
time. Reconfiguring retention meant editing the task's XML by hand, and any
later `Install.ps1` run overwrote the edit. A tool that promises configurable
retention has to be configurable somewhere a person can reach.

Settings now resolve in one order everywhere: an explicit parameter wins, then
`config.json` under the ClipDual root, then the built-in default. `Install.ps1`
accepts the same settings and forwards only those the user actually typed, so a
default is never written into the task, and `ClipDual.Common.ps1` holds every
default exactly once.

Distinguishing "the user passed 24" from "the default happens to be 24" is what
makes this work, so parameters are declared without defaults and resolved
against `$PSBoundParameters`.

## Consequences

`config.json` is located under the root implied by whichever spool directory the
invocation names, falling back to the default root. A config that relocates the
spool therefore still lives at the default root, which is the only place that
can be found before the setting it holds has been read.

`Install.ps1 -Exclude` writes the names into `exclude.txt` instead of forwarding
them to the watcher. It has no choice: `powershell.exe -File` cannot carry an
array, so every spelling of `-Exclude a,b` reaches the script as the single name
`a,b`, which matches no process. Measured, not assumed. Scalar settings are
unaffected, since they survive the round trip through the task as strings.

The exclusion list stays in `exclude.txt` rather than moving into `config.json`.
The two files look alike and change for different reasons: settings are read
once at startup and are meaningless to change mid-run, while the exclusion list
is re-read on every conversion so an edit takes effect without restarting the
watcher. Merging them would force one cadence on both — either exclusions stop
being live, or every conversion parses JSON and a half-written edit throws
instead of being skipped a line at a time.

A malformed `config.json` warns and is ignored rather than being fatal. A
watcher that refuses to start because of a stray comma would fail exactly when
nobody is watching the console.
