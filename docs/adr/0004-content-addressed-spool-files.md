# Spool files are named by their content hash

Timestamped filenames produced a duplicate file for every re-assertion: Snipping
Tool, clipboard history and cloud clipboard sync each put the original image
back after conversion, wiping the sentinel, and a single screenshot spooled
three byte-identical copies. Naming each file from a SHA-256 of its own bytes
makes conversion idempotent, so re-assertion costs nothing.

## Consequences

Dedupe works without in-memory state, which is what makes `once` mode viable at
all: a fresh process per keypress has no memory of previous conversions but
still resolves an identical image to the identical path. Filenames carry no
chronology; the retention sweep uses last-write time instead, and a reused file
is touched so that active images are not swept away.
