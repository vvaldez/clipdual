# Spool files are named by their content hash

Timestamped filenames produced a duplicate file for every re-assertion: Snipping
Tool, clipboard history and cloud clipboard sync each put the original image
back after conversion, wiping the sentinel, and a single screenshot spooled
three byte-identical copies. Naming each file from a SHA-256 of its own bytes
makes conversion idempotent, so re-assertion costs nothing.

The name carries the first 32 hex characters of the digest, not all 64. At 128
bits a collision is out of reach, and the path is short enough to paste into a
prompt without wrapping — which matters, because pasting that path into another
program is the entire point of the tool.

## Consequences

Dedupe works without in-memory state, which is what makes `once` mode viable at
all: a fresh process per keypress has no memory of previous conversions but
still resolves an identical image to the identical path. Filenames carry no
chronology; the retention sweep uses last-write time instead, and a reused file
is touched so that active images are not swept away.

A file whose name matches is trusted without re-reading its bytes, so the write
must never be able to leave a partial file under a valid content address —
otherwise a single interrupted write would poison that address permanently, and
the touch-on-reuse would keep the corpse alive through every sweep. Writes
therefore go to a `clip-<hash>.png.<pid>.tmp` sidecar and are moved into place,
which is atomic within a volume. A crash leaves a `.tmp` that no conversion will
ever claim, so the retention sweep and `purge` collect those too.

The bytes being hashed are supplied by another application through the clipboard
`PNG` format. They are read to completion, size-capped and checked against the
PNG signature before hashing; anything that fails falls back to re-encoding the
bitmap. Hashing unvalidated bytes would give corruption a stable address and
make it permanent by the same mechanism that makes dedupe work.
