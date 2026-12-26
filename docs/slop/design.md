# Design notes

Moved from Framezero, whose keyboard input runs on this package.

Limit the parser to what a compositor serializes instead of maintaining a second
full XKB engine. Reject a map outside the subset with a diagnostic instead of
guessing. This costs some custom layouts but makes failures reproducible.

An unknown symbol name becomes NoSymbol instead of rejecting the map. The
compositor can use newer XKB data than the keysym tables, and one silent key
costs less than a dead keyboard. Unknown modifiers and malformed maps still fail.

A shortcut goes by the letter of the active layout, so it moves with the keys on
Dvorak or AZERTY. A layout of another script has no such letters. For those,
`State.shortcutSym` uses the first layout in which the key is ASCII, as GTK and
Qt do. A shortcut on a Cyrillic letter then only works without a Latin layout
beside it.

## The comparison with libxkbcommon

`just diff` expands evdev/pc105 layouts and feeds the same text to both engines.
Comparing against the original rules object would count serialization losses, such
as truncated XF86 names, as lookup errors. Link the release that
`tools/generate.py` pins, since older ones differ in case conversions such as ß
to ẞ.
