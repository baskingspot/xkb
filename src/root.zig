//! XKB keymaps in Zig: a parser for compositor keymaps, keyboard state, and keysyms, with no C.
//! Reads a client-side subset of serialized XKB text v1. No rules, includes, compose
//! or action interpreter: the compositor supplies the complete modifier state.
//! Accepts expanded sections in canonical order, up to four contiguous groups
//! with wrap and eight levels with one symbol each. Assumes standard compat
//! repeat and virtual modifier conventions, not custom interpretations.
//! Unknown symbol names resolve to NoSymbol, so names from a newer XKB release
//! cost only those levels. Malformed numeric symbols fail parsing.

const std = @import("std");
const testing = std.testing;

const names = @import("names.zig");
const tables = @import("tables.zig");

pub const fromName = names.fromName;
pub const State = @import("State.zig");

/// Zero for non-text keysyms and invalid Unicode scalars.
pub fn toUtf32(sym: u32) u32 {
    return switch (sym) {
        0x20...0x7e, 0xa0...0xff => sym,
        0x1000000...0x100d7ff, 0x100e000...0x110ffff => sym - 0x1000000,
        0xff80 => ' ',
        // Phone keypads have their own keysyms, outside the legacy table.
        0x10081200...0x10081209 => sym - 0x10081200 + '0',
        0x1008120a => '*',
        0x1008120b => '#',
        0xff08...0xff0b, 0xff0d, 0xff1b, 0xff89, 0xff8d, 0xffaa...0xffb9 => sym & 0x7f,
        0xffbd, 0xffff => sym & 0x7f,
        else => mapped(&tables.legacy, sym) orelse 0,
    };
}

/// X11 case conversion preserves the distinction between legacy and direct Unicode keysyms.
pub fn toLower(sym: u32) u32 {
    if (sym < 0x80) return std.ascii.toLower(@intCast(sym));
    return mapped(&tables.lower, sym) orelse sym;
}

pub fn toUpper(sym: u32) u32 {
    if (sym < 0x80) return std.ascii.toUpper(@intCast(sym));
    return mapped(&tables.upper, sym) orelse sym;
}

fn mapped(table: []const tables.Pair, sym: u32) ?u32 {
    const i = std.sort.binarySearch(tables.Pair, table, sym, order) orelse return null;
    return table[i][1];
}

fn order(sym: u32, entry: tables.Pair) std.math.Order {
    return std.math.order(sym, entry[0]);
}

test "keysym names distinguish aliases, numeric spellings and missing symbols" {
    try testing.expectEqual(0xff60, fromName("Select").?);
    try testing.expectEqual(0, fromName("NoSymbol").?);
    try testing.expectEqual(0xff55, fromName("Prior").?);
    try testing.expectEqual(0xff55, fromName("Page_Up").?);
    try testing.expectEqual(0x1008ff12, fromName("XF86_AudioMute").?);
    try testing.expectEqual('U', fromName("U").?);
    try testing.expectEqual('é', fromName("U00e9").?);
    try testing.expectEqual(0x110ffff, fromName("U10FFFF").?);
    try testing.expectEqual(0x1fffffff, fromName("0x1fffffff").?);
    for ([_][]const u8{
        "",
        "select",
        "U1F",
        "U007F",
        "U009F",
        "UD800",
        "UDFFF",
        "U110000",
        "U+1234",
        "0x",
        "0x1_2",
        "0x20000000",
        "0x000000001",
    }) |name| {
        try testing.expectEqual(null, fromName(name));
    }
}

test "legacy and direct keysyms retain their encoding through case changes" {
    try testing.expectEqual('א', toUtf32(fromName("hebrew_aleph").?));
    try testing.expectEqual('ア', toUtf32(fromName("kana_A").?));
    try testing.expectEqual(0x7eb, toLower(fromName("Greek_LAMBDA").?));
    try testing.expectEqual(0x10003bb, toLower(fromName("U039B").?));
    try testing.expectEqual(0x1010428, toLower(0x1010400));
    try testing.expectEqual(0x1010400, toUpper(0x1010428));
    try testing.expectEqual(0, toUtf32(0x100d800));
    try testing.expectEqual(0, toUtf32(0x1110000));
    try testing.expectEqual(0, toUtf32(0xff60));
    try testing.expectEqual('9', toUtf32(fromName("XF86Numeric9").?));
    try testing.expectEqual('#', toUtf32(fromName("XF86NumericPound").?));
    try testing.expectEqual(0, toUtf32(0x1008120c));
    try testing.expectEqual(0xffffffff, toLower(0xffffffff));
}

const fixture =
    \\xkb_keymap {
    \\ xkb_keycodes "test" {
    \\  minimum = 8; maximum = 998;
    \\  <A>=998; <B>=9; <C>=25; <D>=52; <E>=64; <F>=65;
    \\ };
    \\ xkb_types {
    \\  virtual_modifiers NumLock;
    \\  type "ALPHABETIC" { modifiers=Shift+Lock; map[Shift]=2; map[Lock]=2; };
    \\  type "KEYPAD" { modifiers=Shift+NumLock; map[NumLock]=Level2; };
    \\  type "SPECIAL" { modifiers=Control; map[Control]=2; };
    \\ };
    \\ xkb_compatibility { interpret Num_Lock { virtualModifier=NumLock; }; };
    \\ xkb_symbols {
    \\  name[Group1]="Test }";
    \\  key <A> { [ z, Z ], [ eacute, Eacute ], repeat=no };
    \\  key <B> { [ KP_Home, KP_7 ] };
    \\  key <C> { [ Num_Lock ] };
    \\  key <D> { type="SPECIAL", symbols[Group1]=[ F1, KP_Divide ] };
    \\  key <E> { [ U1F340 ] };
    \\  key <F> { [ space ], repeat=yes };
    \\  modifier_map Mod3 { <C> };
    \\ };
    \\};
;

test "serialized bindings, masks, groups and text survive freeing the source" {
    const bytes = try testing.allocator.dupe(u8, fixture);
    var state = block: {
        defer testing.allocator.free(bytes);
        break :block try State.init(testing.allocator, bytes);
    };
    defer state.deinit(testing.allocator);
    var buf: [4]u8 = undefined;
    try testing.expectEqual('z', state.sym(998));
    try testing.expect(!state.repeats(998));
    try testing.expect(!state.repeats(25));
    try testing.expect(state.repeats(65));
    try testing.expectEqual(0, state.sym(0xffffffff));
    try testing.expect(!state.repeats(0xffffffff));
    try testing.expectEqualStrings("🍀", state.utf8(64, &buf));
    try testing.expect(state.updateMask(0, 1, 0, 0));
    try testing.expectEqual('Z', state.sym(998));
    try testing.expect(state.active("Shift"));
    try testing.expect(state.updateMask(1, 0, 2, 1));
    try testing.expect(!state.updateMask(1, 0, 2, 1));
    try testing.expectEqualStrings("é", state.utf8(998, &buf));
    try testing.expect(state.updateMask(0, 0, 2, 3));
    try testing.expectEqualStrings("É", state.utf8(998, &buf));
    try testing.expectEqual('é', toLower(state.sym(998)));
    try testing.expectEqual(0xffbe, state.sym(52));
    try testing.expect(state.updateMask(4, 0, 0, 0));
    try testing.expectEqualStrings("/", state.utf8(52, &buf));
    try testing.expectEqualStrings("\x00", state.utf8(65, &buf));
    try testing.expectEqualStrings("\x1a", state.utf8(998, &buf));
}

test "group changes preserve Shift, Lock and control text across legacy alphabets" {
    const source =
        \\xkb_keymap {
        \\ xkb_keycodes { <A>=38; <B>=66; <C>=67; <D>=68; <E>=69; <F>=70; };
        \\ xkb_types {
        \\  type "ALPHABETIC" { modifiers=Shift+Lock; map[Shift]=2; map[Lock]=2; };
        \\  type "TWO_LEVEL" { modifiers=Shift; map[Shift]=2; };
        \\ };
        \\ xkb_compatibility {};
        \\ xkb_symbols {
        \\  key <A> { [a,A], [Cyrillic_ef,Cyrillic_EF], [aogonek,Aogonek], [Greek_phi,Greek_PHI] };
        \\  key <B> { [BackSpace], [Eisu_toggle,Caps_Lock] };
        \\  key <C> { [Eisu_toggle], repeat=yes };
        \\  key <D> { [dstroke,Dstroke] };
        \\  key <E> { [U0444,Cyrillic_EF] };
        \\  key <F> { [U03C2,Greek_SIGMA] };
        \\  modifier_map Lock { <B>, <C> };
        \\ };
        \\};
    ;
    var state: State = try .init(testing.allocator, source);
    defer state.deinit(testing.allocator);
    var buf: [4]u8 = undefined;
    try testing.expect(state.repeats(66));
    try testing.expect(state.repeats(67));
    try testing.expect(state.repeats(68));
    try testing.expect(state.updateMask(1, 0, 0, 0));
    try testing.expectEqualStrings("A", state.utf8(38, &buf));
    try testing.expect(state.updateMask(1, 0, 0, 1));
    try testing.expectEqualStrings("Ф", state.utf8(38, &buf));
    try testing.expectEqual(0xffe5, state.sym(66));
    try testing.expect(state.updateMask(0, 1, 2, 1));
    try testing.expectEqualStrings("ф", state.utf8(38, &buf));
    try testing.expectEqual(0x1000444, state.sym(69));
    try testing.expectEqual(0x10003c2, state.sym(70));
    try testing.expect(state.updateMask(0, 0, 2, 2));
    try testing.expectEqual(0x6e6, state.sym(69));
    try testing.expectEqual(0x7d2, state.sym(70));
    try testing.expectEqual(3, state.consumed(69));
    try testing.expectEqual(3, state.consumed(70));
    try testing.expectEqualStrings("Ą", state.utf8(38, &buf));
    try testing.expectEqualStrings("Đ", state.utf8(68, &buf));
    try testing.expect(state.updateMask(0, 0, 2, 3));
    try testing.expectEqualStrings("Φ", state.utf8(38, &buf));
    try testing.expectEqual(3, state.consumed(38));
    try testing.expectEqual(0xff30, state.sym(66));
    try testing.expect(state.updateMask(4, 0, 0, 1));
    try testing.expectEqualStrings("\x01", state.utf8(38, &buf));
    try testing.expectEqual(fromName("Cyrillic_ef").?, state.sym(38));
    try testing.expectEqualStrings("đ", state.utf8(68, &buf));
    try testing.expect(state.updateMask(0, 0, 0, 1));
    try testing.expectEqualStrings("ф", state.utf8(38, &buf));
}

test "modifier repeat follows compatibility unless the key overrides it" {
    const prefix = "xkb_keymap { xkb_keycodes { <B>=66; <C>=67; <D>=68; }; xkb_types {" ++
        "type \"TWO_LEVEL\" { modifiers=Shift; map[Shift]=2; }; }; xkb_compatibility {";
    const suffix =
        \\ }; xkb_symbols {
        \\  key <B> { [BackSpace], [Eisu_toggle,Caps_Lock] };
        \\  key <C> { [Eisu_toggle], repeat=yes };
        \\  key <D> { [a], repeat=no };
        \\  modifier_map Lock { <B>, <C>, <D> };
        \\ }; };
    ;
    const rule = "interpret Any+AnyOf(all) { action=SetMods(modifiers=modMapMods); };";
    const sources = [_][]const u8{
        prefix ++ suffix,
        prefix ++ rule ++ suffix,
        prefix ++ "interpret.repeat=True;" ++ rule ++ suffix,
        prefix ++ "interpret Any+AnyOf(all) { repeat=True; };" ++ suffix,
        // Newer serializers write keysyms as numbers. This is BackSpace.
        prefix ++ "interpret 0xff08+AnyOfOrNone(all) { action=NoAction(); };" ++ suffix,
        prefix ++ "interpret 0xff09+AnyOfOrNone(all) { action=NoAction(); };" ++ suffix,
        prefix ++ "interpret 0xff08+AnyOf(all) { action=NoAction(); };" ++ suffix,
    };
    for (sources, [_]bool{ true, false, true, true, false, true, false }) |source, repeats| {
        var state: State = try .init(testing.allocator, source);
        defer state.deinit(testing.allocator);
        try testing.expectEqual(repeats, state.repeats(66));
        try testing.expect(state.repeats(67));
        try testing.expect(!state.repeats(68));
    }
}

test "keypad uses the serialized NumLock binding" {
    var state: State = try .init(testing.allocator, fixture);
    defer state.deinit(testing.allocator);
    var buf: [4]u8 = undefined;
    _ = state.updateMask(0, 0, 16, 0);
    try testing.expectEqual(0xff95, state.sym(9));
    try testing.expectEqualStrings("", state.utf8(9, &buf));
    _ = state.updateMask(0, 0, 32, 0);
    try testing.expectEqualStrings("7", state.utf8(9, &buf));
    _ = state.updateMask(1, 0, 32, 0);
    try testing.expectEqual(0xff95, state.sym(9));
}

test "AltGr pairs consume Lock only on alphabetic levels, per group" {
    const source =
        \\xkb_keymap {
        \\ xkb_keycodes { <S>=39; <M>=58; <V>=92; };
        \\ xkb_types {
        \\  virtual_modifiers LevelThree;
        \\  type "FOUR_LEVEL_ALPHABETIC" {
        \\   modifiers=Shift+Lock+LevelThree;
        \\   map[LevelThree]=3; map[Lock+LevelThree]=4; map[Shift+Lock+LevelThree]=3;
        \\  };
        \\  type "FOUR_LEVEL_SEMIALPHABETIC" {
        \\   modifiers=Shift+Lock+LevelThree;
        \\   map[LevelThree]=3; map[Lock+LevelThree]=3; preserve[Lock+LevelThree]=Lock;
        \\  };
        \\  type "CONTROL" { modifiers=Control; map[Control]=2; };
        \\ };
        \\ xkb_compatibility {};
        \\ xkb_symbols {
        \\  key <S> { type[Group2]="CONTROL", symbols[Group1]=[s,S,U017F,U1E9E],
        \\   symbols[Group2]=[s,dead_caron] };
        \\  key <M> { [m,M,mu,NoSymbol] };
        \\  key <V> { [ISO_Level3_Shift] };
        \\  modifier_map Mod5 { <V> };
        \\ };
        \\};
    ;
    var state: State = try .init(testing.allocator, source);
    defer state.deinit(testing.allocator);
    try testing.expectEqual(0x83, state.consumed(39));
    try testing.expectEqual(0, state.consumed(99));
    _ = state.updateMask(128, 0, 0, 0);
    try testing.expectEqual(0x100017f, state.sym(39));
    try testing.expectEqual(0xb5, state.sym(58));
    _ = state.updateMask(128, 0, 2, 0);
    try testing.expectEqual(0x1001e9e, state.sym(39));
    try testing.expectEqual(0x83, state.consumed(39));
    try testing.expectEqual(0x7cc, state.sym(58));
    try testing.expectEqual(0x81, state.consumed(58));
    _ = state.updateMask(128, 1, 2, 0);
    try testing.expectEqual(0x100017f, state.sym(39));
    _ = state.updateMask(4, 0, 0, 1);
    try testing.expectEqual(0xfe5a, state.sym(39));
    try testing.expectEqual(4, state.consumed(39));
    var buf: [4]u8 = undefined;
    try testing.expectEqualStrings("", state.utf8(39, &buf));
    try testing.expectEqual('m', state.sym(58));
}

test "Caps Lock selects the capital beside a letter that has no capital of its own" {
    const source =
        \\xkb_keymap {
        \\ xkb_keycodes { <G>=43; <N>=57; <L>=46; <K>=133; <R>=92; };
        \\ xkb_types {
        \\  virtual_modifiers LevelThree;
        \\  type "ALPHABETIC" { modifiers=Shift+Lock; map[Shift]=2; map[Lock]=2; };
        \\  type "FOUR_LEVEL_ALPHABETIC" {
        \\   modifiers=Shift+Lock+LevelThree;
        \\   map[Lock]=2; map[LevelThree]=3; map[Lock+LevelThree]=4;
        \\  };
        \\  type "FOUR_LEVEL_SEMIALPHABETIC" { modifiers=LevelThree; map[LevelThree]=3; };
        \\ };
        \\ xkb_compatibility {};
        \\ xkb_symbols {
        \\  key <G> { [h, H, ordfeminine, Oacute] };
        \\  key <N> { [Georgian_nar, N, U10FC, Ntilde] };
        \\  key <L> { [l, L, U01C9, U01C8] };
        \\  key <K> { [U1D568, U1D54E] };
        \\  key <R> { [ISO_Level3_Shift] };
        \\  modifier_map Mod5 { <R> };
        \\ };
        \\};
    ;
    var state: State = try .init(testing.allocator, source);
    defer state.deinit(testing.allocator);
    var buf: [4]u8 = undefined;
    const cases = [_][4][]const u8{ .{ "ª", "ჼ", "ǉ", "𝕨" }, .{ "Ó", "Ñ", "ǈ", "𝕎" } };
    for ([_]u32{ 0, 2 }, cases) |lock, texts| {
        for ([_]u32{ 43, 57, 46, 133 }, texts) |code, text| {
            _ = state.updateMask(if (code == 133) 0 else 128, 0, lock, 0);
            try testing.expectEqualStrings(text, state.utf8(code, &buf));
        }
    }
}

fn lifecycle(allocator: std.mem.Allocator) !void {
    var state: State = try .init(allocator, fixture);
    defer state.deinit(allocator);
    try testing.expectEqual('z', state.sym(998));
}

test "every allocation failure releases partial indexes and compiled keys" {
    try testing.checkAllAllocationFailures(testing.allocator, lifecycle, .{});
}

test "truncated media names in xkbcommon 1.7 serialization do not disable Tab" {
    const map =
        \\xkb_keymap {
        \\ xkb_keycodes { <T>=155; <V>=88; };
        \\ xkb_types { type "TWO_LEVEL" { modifiers=Shift; map[Shift]=Level2; }; };
        \\ xkb_compatibility {};
        \\ xkb_symbols {
        \\  key <V> { [ XF86KbdInputAssistPrevgrou ] };
        \\  key <T> { [ Tab, ISO_Left_Tab ] };
        \\ };
        \\};
    ;
    var state: State = try .init(testing.allocator, map);
    defer state.deinit(testing.allocator);
    try testing.expectEqual(0, state.sym(88));
    try testing.expect(!state.repeats(88));
    try testing.expectEqual(0xff09, state.sym(155));
    _ = state.updateMask(1, 0, 0, 0);
    try testing.expectEqual(0xfe20, state.sym(155));
}

test "keymaps from newer XKB data select their levels and lose only unknown symbols" {
    const map =
        \\xkb_keymap {
        \\ xkb_keycodes { <Q>=24; <S>=39; <N>=52; <T>=23; <W>=133; <M>=205; <H>=207; <L>=78; };
        \\ xkb_types {
        \\  virtual_modifiers NumLock,Alt,LevelThree,Super,LevelFive,
        \\   Meta,Hyper=0x4000,ScrollLock=0x8000;
        \\  type "ONE_LEVEL" { modifiers=none; };
        \\  type "TWO_LEVEL" { modifiers=Shift; map[Shift]=2; };
        \\  type "VIRTUAL" {
        \\   modifiers=Super+Meta+Hyper+ScrollLock;
        \\   map[Super]=2; map[Meta]=3; map[Hyper]=4; map[ScrollLock]=5;
        \\  };
        \\ };
        \\ xkb_compatibility {};
        \\ xkb_symbols {
        \\  key <Q> { type="VIRTUAL", symbols[1]=[q, s, m, h, l] };
        \\  key <S> { [ssharp, SSHARP] };
        \\  key <N> { [added_after_this_release, leftsingleanglequotemark] };
        \\  key <T> { [Tab, Uncertain] };
        \\  key <W> { [Super_R] };
        \\  key <M> { [NoSymbol, Meta_L] };
        \\  key <H> { [NoSymbol, Hyper_L] };
        \\  key <L> { [Scroll_Lock] };
        \\  modifier_map Mod4 { <W> };
        \\  modifier_map Mod1 { <M> };
        \\  modifier_map Mod3 { <H> };
        \\  modifier_map Mod5 { <L> };
        \\ };
        \\};
    ;
    var state: State = try .init(testing.allocator, map);
    defer state.deinit(testing.allocator);
    for ([_]u32{ 0, 64, 8, 32, 128, 16 }, "qsmhlq") |mask, expected| {
        _ = state.updateMask(mask, 0, 0, 0);
        try testing.expectEqual(expected, state.sym(24));
        try testing.expectEqual(64 | 8 | 32 | 128, state.consumed(24));
    }
    var buf: [4]u8 = undefined;
    _ = state.updateMask(0, 0, 0, 0);
    try testing.expectEqualStrings("ß", state.utf8(39, &buf));
    try testing.expectEqual(0, state.sym(52));
    try testing.expectEqual(0xff09, state.sym(23));
    _ = state.updateMask(1, 0, 0, 0);
    try testing.expectEqualStrings("ẞ", state.utf8(39, &buf));
    try testing.expectEqualStrings("‹", state.utf8(52, &buf));
    try testing.expectEqual(0, state.sym(23));
}

test "malformed and unsupported replacements release all storage" {
    const prefix = "xkb_keymap { xkb_keycodes { <K>=10; }; xkb_types {}; xkb_compatibility " ++
        "{}; xkb_symbols { ";
    const suffix = " }; };";
    const init = State.init;
    const a = testing.allocator;
    try testing.expectError(error.InvalidKeymap, init(a, fixture[0 .. fixture.len - 1]));
    try testing.expectError(error.InvalidKeymap, init(a, fixture ++ "\x00"));
    try testing.expectError(
        error.InvalidKeymap,
        init(a, prefix ++ "key <K> { [ UD800 ] };" ++ suffix),
    );
    try testing.expectError(error.UnsupportedKeymap, init(a, prefix ++ "include \"us\"" ++ suffix));
    try testing.expectError(
        error.UnsupportedKeysym,
        init(a, prefix ++ "key <K> { [ { a, b } ] };" ++ suffix),
    );
    try testing.expectError(
        error.UnsupportedKeymap,
        init(a, prefix ++ "key <K> { [a],[b],[c],[d],[e] };" ++ suffix),
    );
    try testing.expectError(
        error.UnsupportedKeyType,
        init(a, prefix ++ "key <K> { type=\"bad\", [a] };" ++ suffix),
    );
    try testing.expectError(error.InvalidKeymap, init(a, prefix ++ "key <K> { type"));
    try testing.expectError(
        error.UnsupportedKeymap,
        init(a, prefix ++ "key <K> { type[Group5]=\"bad\" };" ++ suffix),
    );
}
