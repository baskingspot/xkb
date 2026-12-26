# xkb

XKB keymaps in Zig: a parser for compositor keymaps, keyboard state, and keysyms, with no C.

A Wayland compositor sends its keymap as expanded XKB text. This package reads that text and turns key codes and modifier masks into keysyms and UTF-8, so a client does not need libxkbcommon. [Framezero](https://tangled.org/rockorager.dev/framezero) uses it for all its keyboard input.

```zig
const xkb = @import("xkb");

var state: xkb.State = try .init(allocator, keymap);
defer state.deinit(allocator);
_ = state.updateMask(depressed, latched, locked, group);
var buffer: [4]u8 = undefined;
const text = state.utf8(evdev_code + 8, &buffer);
```

This project is incubating. It is unstable and its API will change, so pin a commit.

## What is in it

- `State.init` parses a keymap and keeps nothing of the source. `State.updateMask` takes the masks of `wl_keyboard.modifiers`.
- `State.sym`, `State.utf8` and `State.consumed` answer for one key. `State.repeats` says whether it repeats.
- `State.shortcutSym` finds the Latin letter of a key under a Cyrillic, Greek or Hebrew layout, so Ctrl+C still works.
- `fromName`, `toUtf32`, `toLower` and `toUpper` convert keysyms. The tables come from libxkbcommon 1.13.3.
- A symbol name it does not know becomes `NoSymbol` instead of an error, because one silent key costs less than a dead keyboard.

Not implemented:

- Rules, includes and layout names such as `us`: pass the expanded keymap that the compositor sends.
- Compose files and dead keys.
- Key actions. The compositor reports the modifiers.
- More than four groups or eight levels, and more than one symbol per level.

## Install

```sh
zig fetch --save git+https://github.com/baskingspot/xkb
```

```zig
const xkb = b.dependency("xkb", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("xkb", xkb.module("xkb"));
```

xkb builds with Zig 0.17.

## Work on it

Direnv loads the dev shell, and `just ci` runs what CI runs.

`just diff` compares every layout in a list with libxkbcommon, for each key and all 256 modifier masks. `tools/generate.py` rebuilds the keysym tables.

## License

MIT. See `LICENSE`. The keysym tables come from X.Org and libxkbcommon under the terms in `KEYSYM-LICENSE`.
