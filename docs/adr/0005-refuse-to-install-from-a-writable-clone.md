# Refuse to install from a directory other users can write

`Install.ps1` registers a logon-triggered scheduled task that runs
`powershell.exe -ExecutionPolicy Bypass -File <clone>\ClipDual.ps1`. The clone
location is the user's choice, and a clone in the wrong place turns that task
into logon code execution: a directory created directly under `C:\` inherits
`Authenticated Users:(OI)(CI)(IO)(M)` from the root, so any account on the
machine can rewrite the script that then runs as you at every logon. The README
tells users to `git clone` and says nothing about where.

Two fixes were available. Copying `ClipDual.ps1` into `%LOCALAPPDATA%\clipdual\bin`
at install time and pointing the task there removes the question entirely, since
that directory is user-only. It was rejected: it creates a second copy of the
code, so the file the user reads and the file the machine executes drift apart
after any `git pull` until `Install.ps1` is re-run. ADR-0003 chose an
interpreted script over a compiled binary specifically so that the artifact the
user can audit is the artifact that runs, and a copied bin directory quietly
gives that up.

Instead, `Install.ps1` inspects the ACL of its own directory and of both scripts
before doing anything, and throws if a broad group holds any mutating right.
Well-known SIDs are compared rather than account names, which are localised.

## Consequences

There is exactly one copy of the code, and `git pull` updates the running
watcher with no reinstall. The check runs before the spool is created or the
task registered, so a refusal leaves the machine untouched.

The refusal is absolute — there is deliberately no `-Force`. A bypass would be
taken by exactly the users the check exists to protect, and the remedy is cheap:
move the clone under the user profile and run it again. A legitimately unusual
setup, such as a shared development machine where a group is meant to have write
access, cannot install without changing the ACL first. That is judged the right
side to err on for a tool that writes every screenshot to disk.

The check answers "who can write this today". It is not a guarantee about
tomorrow: an ACL changed after installation is not re-examined, because the task
runs the script directly rather than through any ClipDual code that could
re-check.
