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

That asymmetry also bounds where exclusion can work at all. It holds only while
the copy and the conversion are close together in time, which is true in `watch`
and false in `once`: `once` runs on the paste keypress, by which point the
foreground window is the host terminal rather than the source application.
Exclusion is therefore a `watch`-mode control, and `once` does not evaluate it.
A `once` user who needs exclusions needs `watch`.

Even in `watch`, the sample is one poll interval late at worst, so alt-tabbing
out of an excluded application within that window defeats it. The foreground is
read as the first thing after a clipboard change, before the clipboard itself is
opened, to keep that window as small as polling allows.

An unresolvable foreground process — no window, or a process that exited between
the handle and the lookup — fails **closed**: conversion is skipped and a warning
is written. Failing open would make the only user-facing privacy control in the
tool silently unreliable in exactly the cases an adversarial one would create.
The cost is that a transient resolution failure can drop a legitimate conversion,
which is why the branch is reached only when the user has actually configured an
exclusion list.
