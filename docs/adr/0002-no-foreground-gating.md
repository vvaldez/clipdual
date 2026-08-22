# Convert every image; do not gate on the foreground window

Converting only while a terminal is focused sounds tighter and was rejected
because it cannot work: at the instant `Win+Shift+S` copies, the foreground
window is the snip overlay, and the user alt-tabs to the terminal afterwards.
Gating conversion on the foreground window at copy time therefore misses the
primary use case entirely, and gating at paste time is impossible without a
global keyboard hook.

## Consequences

`watch` converts every clipboard image, which is acceptable only because
conversion is additive (see ADR-0001). Note the asymmetry that makes the
exclusion list legitimate: gating *out* on the foreground window does work,
because when you copy an image from Photoshop, Photoshop *is* foreground. It is
inclusion, not exclusion, that the timing defeats.
