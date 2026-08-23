# ClipDual

Windows clipboard bridge: makes a copied image simultaneously available as an
image and as a file path, so applications that only read text can still receive
pictures.

## Language

### Actors

**Host**:
The application that performs the paste, such as Windows Terminal or WezTerm.
Determines which **Mode** is available, since most hosts cannot run a program on
a keypress.
_Avoid_: terminal, client, shell

**Consumer**:
The application that receives the pasted path and acts on it, such as Claude
Code or Codex CLI. Accepts a file path but cannot read a clipboard image.
_Avoid_: target, app, tool

### Clipboard

**Payload**:
The data object ClipDual publishes to the clipboard, carrying several formats of
one piece of content.
_Avoid_: clipboard contents, data, blob

**Dual-format payload**:
A **Payload** carrying image formats and a text format holding a **Spool file**
path together. The defining artifact of ClipDual.
_Avoid_: combined clipboard, hybrid payload

**Sentinel**:
A private clipboard format present only on payloads ClipDual published, meaning
"already converted".
_Avoid_: marker, flag, tag

**Re-assertion**:
Another application putting the original image back on the clipboard after
conversion, which wipes the **Sentinel**.
_Avoid_: overwrite, clobber, race

### Behaviour

**Conversion**:
Turning a plain image **Payload** into a **Dual-format payload**. Idempotent:
the same image always yields the same **Spool file**.
_Avoid_: processing, transformation, handling

**Mode**:
Whether ClipDual runs resident (`watch`) or converts once and exits (`once`). A
property of the **Host**, not a user preference.
_Avoid_: setting, option

**Exclusion**:
An application whose copies must never become a **Conversion**, named by the
user. Meaningful only while the copy and the **Conversion** are close in time,
which is a property of the **Mode**.
_Avoid_: blocklist, ignore list, filter

**Paused**:
The state in which ClipDual observes the clipboard but performs no
**Conversion**. Outlives the process that entered it.
_Avoid_: disabled, stopped, off

### Storage

**Spool**:
The directory of PNGs written from clipboard images. Backing store that makes a
file path meaningful to a **Consumer**, not a cache.
_Avoid_: cache, temp dir, store

**Spool file**:
One PNG in the **Spool**, named from a hash of its own bytes so identical images
collapse to a single file.
_Avoid_: temp file, capture, snapshot

**Retention sweep**:
Deleting **Spool files** that have gone unused for longer than the configured
window. The only thing that bounds how long a copied image survives on disk.
_Avoid_: cleanup, eviction, garbage collection
