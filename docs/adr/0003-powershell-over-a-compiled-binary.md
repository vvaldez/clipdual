# PowerShell, not a compiled binary

A C# build would start in ~30ms rather than ~300-500ms and could offer a proper
tray application, but an unsigned executable downloaded from GitHub triggers
SmartScreen for every user, and a signing certificate costs money. For a tool
whose function is writing every screenshot you take to disk, a script the user
can read end to end is a better ask than an opaque binary, and Windows
PowerShell 5.1 ships on every supported Windows, so there is nothing to install,
build, or release.

## Consequences

`once` mode carries a user-visible ~300-500ms hitch, almost entirely interpreter
startup. Revisit only if that latency, or a tray UI requirement, becomes the
dominant complaint.
