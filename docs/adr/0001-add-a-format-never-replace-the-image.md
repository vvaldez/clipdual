# Add a text format, never replace the image

Consumers like Claude Code read text from the clipboard but never look for an
image, so the path has to arrive as text. Every existing tool solves this by
overwriting the clipboard with the path, which destroys the image and breaks
pasting the same screenshot into a browser moments later. ClipDual instead
publishes a payload carrying the original image formats *and* the path, so no
application loses a capability it had before.

## Consequences

Two formats on one clipboard means each receiving application chooses which it
wants, and we do not control that choice. Image formats are registered first so
applications preferring the richest format still get the picture, but an
application that prefers text will paste a file path where a picture was
intended. The escape hatch is the exclusion list, not a change to this decision.
