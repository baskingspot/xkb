//! Owned, compiled keymap. Keycodes are XKB keycodes, with no host offset.

const std = @import("std");
const mem = std.mem;
const unicode = std.unicode;

const Parser = @import("Parser.zig");
const xkb = @import("root.zig");

const State = @This();

keys: std.AutoHashMapUnmanaged(u32, Key) = .empty,
types: std.ArrayList(Type) = .empty,
virtual: [modifier_names.len - 8]u8 = @splat(0),
masks: [4]u32 = @splat(0),
group_count: u32 = 1,

pub const Key = struct {
    groups: [4]Group = @splat(.{}),
    count: usize = 0,
    repeat: ?bool = null,
    virtual_mods: u16 = 0,
};

pub const Group = struct {
    symbols: [8]u32 = @splat(0),
    type_index: ?usize = null,
};

/// The parser stores the named modifiers. init leaves only real ones.
pub const Type = struct {
    modifiers: u16 = 0,
    entries: [32]struct { mask: u16, level: u3, preserve: u16 = 0 } = undefined,
    count: usize = 0,

    /// Several keys can bind one virtual modifier to different real ones. A
    /// level then needs all of them, and none selects a level that names only
    /// unbound modifiers.
    fn resolve(self: *Type, bindings: *const [modifier_names.len - 8]u8) void {
        self.modifiers = real(bindings, self.modifiers);
        var count: usize = 0;
        for (self.entries[0..self.count]) |entry| {
            const mask = real(bindings, entry.mask);
            if (mask == 0 and entry.mask != 0) continue;
            self.entries[count] = .{
                .mask = mask,
                .level = entry.level,
                .preserve = real(bindings, entry.preserve),
            };
            count += 1;
        }
        self.count = count;
    }
};

fn real(bindings: *const [modifier_names.len - 8]u8, mods: u16) u8 {
    var result: u8 = @truncate(mods);
    for (bindings, 8..) |binding, i| {
        if (mods & (@as(u16, 1) << @intCast(i)) != 0) result |= binding;
    }
    return result;
}

pub const modifier_names = [_][]const u8{
    "Shift",   "Lock", "Control",    "Mod1",      "Mod2",  "Mod3", "Mod4",  "Mod5",
    "NumLock", "Alt",  "LevelThree", "LevelFive", "Super", "Meta", "Hyper", "ScrollLock",
};

pub fn modifier(name: []const u8) ?u16 {
    for (modifier_names, 0..) |candidate, i| {
        if (mem.eql(u8, name, candidate)) return @as(u16, 1) << @intCast(i);
    }
    return null;
}

/// Source excludes the terminating NUL and may be freed on return.
pub fn init(allocator: mem.Allocator, source: []const u8) !State {
    var state: State = .{};
    errdefer state.deinit(allocator);
    try Parser.parse(allocator, &state, source);
    for (state.types.items) |*key_type| key_type.resolve(&state.virtual);
    return state;
}

/// Pass the allocator that init got.
pub fn deinit(self: *State, allocator: mem.Allocator) void {
    self.keys.deinit(allocator);
    self.types.deinit(allocator);
    self.* = undefined;
}

pub fn updateMask(self: *State, depressed: u32, latched: u32, locked: u32, group: u32) bool {
    // XKB wraps the signed layout index across the map before wrapping it
    // again for keys that define fewer groups.
    const layout = @mod(@as(i32, @bitCast(group)), @as(i32, @intCast(self.group_count)));
    const masks = [4]u32{ depressed, latched, locked, @intCast(layout) };
    if (mem.eql(u32, &self.masks, &masks)) return false;
    self.masks = masks;
    return true;
}

fn effective(self: *const State) u8 {
    return @truncate(self.masks[0] | self.masks[1] | self.masks[2]);
}

/// Whether every real modifier behind a name is active.
pub fn active(self: *const State, name: []const u8) bool {
    const mask = real(&self.virtual, modifier(name) orelse return false);
    return mask != 0 and self.effective() & mask == mask;
}

pub fn repeats(self: *const State, code: u32) bool {
    const key = self.keys.getPtr(code) orelse return false;
    return key.repeat orelse true;
}

pub fn sym(self: *const State, code: u32) u32 {
    return self.lookup(code, .keysym).symbol;
}

/// The symbol for a shortcut. A key that types a letter of another script counts
/// as the first layout in which it is ASCII, so Ctrl+C works while typing Russian.
pub fn shortcutSym(self: *const State, code: u32) u32 {
    const symbol = self.sym(code);
    return switch (xkb.toUtf32(symbol)) {
        // Leave out Latin letters with accents and symbols such as the euro.
        0x370...0x1dff, 0x2c00...0x10ffff => self.ascii(
            self.keys.getPtr(code).?,
            self.effective(),
        ) orelse symbol,
        else => symbol,
    };
}

/// Real modifier bits consumed in XKB mode, including inactive modifiers.
pub fn consumed(self: *const State, code: u32) u8 {
    return self.lookup(code, .keysym).consumed;
}

const Lookup = struct { symbol: u32, consumed: u8 };

fn lookup(self: *const State, code: u32, mode: enum { keysym, text }) Lookup {
    const key = self.keys.getPtr(code) orelse return .{ .symbol = 0, .consumed = 0 };
    const group = &key.groups[self.masks[3] % key.count];
    const mods = self.effective();
    var result = self.lookupGroup(group, mods);
    const remaining = mods & ~result.consumed;
    // Ctrl text uses the first ASCII alternative at that group's own level.
    // The active group still determines which modifiers were consumed.
    if (mode == .text and result.symbol > 127 and remaining & modifier("Control").? != 0) {
        result.symbol = self.ascii(key, mods) orelse result.symbol;
    }
    if (remaining & modifier("Lock").? != 0) result.symbol = xkb.toUpper(result.symbol);
    return result;
}

fn ascii(self: *const State, key: *const Key, mods: u8) ?u32 {
    for (key.groups[0..key.count]) |*group| {
        const symbol = self.lookupGroup(group, mods).symbol;
        if (symbol != 0 and symbol <= 127) return symbol;
    }
    return null;
}

fn lookupGroup(self: *const State, group: *const Group, mods: u8) Lookup {
    var used: u16 = 0;
    var level: u3 = 0;
    if (group.type_index) |index| {
        const t = &self.types.items[index];
        const mask = mods & t.modifiers;
        used = t.modifiers;
        for (t.entries[0..t.count]) |entry| {
            if (entry.mask == mask) {
                level = entry.level;
                used &= ~entry.preserve;
                break;
            }
        }
    }
    return .{ .symbol = group.symbols[level], .consumed = @truncate(used) };
}

/// Like xkb_state_key_get_utf8, including ASCII control translations. A
/// control chord can produce a single zero byte; no text is an empty slice.
pub fn utf8(self: *const State, code: u32, buffer: *[4]u8) []const u8 {
    const result = self.lookup(code, .text);
    var cp = xkb.toUtf32(result.symbol);
    if (cp == 0) return "";
    if (self.effective() & ~result.consumed & modifier("Control").? != 0) {
        cp = switch (cp) {
            ' ', '@'...'~' => cp & 31,
            '2' => 0,
            '3'...'7' => cp - '3' + 27,
            '8' => 127,
            '/' => 31,
            else => cp,
        };
    }
    const len = unicode.utf8Encode(@intCast(cp), buffer) catch unreachable;
    return buffer[0..len];
}

const testing = std.testing;

test "wrap the compositor group before selecting a shorter key's group" {
    const source =
        \\xkb_keymap {
        \\ xkb_keycodes { <A>=30; <B>=31; };
        \\ xkb_types {};
        \\ xkb_compatibility {};
        \\ xkb_symbols { key <A> { [a], [b] }; key <B> { [c], [d], [e] }; };
        \\};
    ;
    var state: State = try .init(testing.allocator, source);
    defer state.deinit(testing.allocator);
    try testing.expect(!state.updateMask(0, 0, 0, 3));
    try testing.expectEqual('a', state.sym(30));
    try testing.expect(state.updateMask(0, 0, 0, 4));
    try testing.expectEqual('b', state.sym(30));
    try testing.expect(state.updateMask(0, 0, 0, 0xffffffff));
    try testing.expectEqual('e', state.sym(31));
    try testing.expectEqual('a', state.sym(30));
}

test "explicit virtual binding selects mixed keypad levels without executing actions" {
    const source =
        \\xkb_keymap {
        \\ xkb_keycodes { <N>=40; <A>=41; <B>=42; };
        \\ xkb_types {
        \\  virtual_modifiers NumLock;
        \\  type "KEYPAD" { modifiers=Shift+NumLock; map[NumLock]=2; };
        \\  type "FOUR_LEVEL_KEYPAD" { modifiers=Shift+NumLock;
        \\   map[NumLock]=2; map[Shift+NumLock]=4; };
        \\ };
        \\ xkb_compatibility {};
        \\ xkb_symbols {
        \\  key <N> { virtualMods=NumLock, symbols[Group1]=[Alt_L],
        \\   actions[Group1]=[SetMods(modifiers=NumLock)] };
        \\  key <A> { [a,KP_1] };
        \\  key <B> { [KP_Delete,KP_Decimal,b,c], repeat=yes, actions[Group1]=[NoAction()] };
        \\  modifier_map Mod3 { <N> };
        \\ };
        \\};
    ;
    var state: State = try .init(testing.allocator, source);
    defer state.deinit(testing.allocator);
    try testing.expect(!state.repeats(40));
    try testing.expect(state.repeats(42));
    try testing.expectEqual('a', state.sym(41));
    try testing.expectEqual(0x21, state.consumed(41));
    _ = state.updateMask(0, 0, 32, 0);
    try testing.expect(!state.active("Alt"));
    try testing.expectEqual(0xffb1, state.sym(41));
    _ = state.updateMask(1, 0, 32, 0);
    try testing.expectEqual('c', state.sym(42));
}

test "explicit actions of any kind leave a key's symbols usable" {
    const prefix = "xkb_keymap { xkb_keycodes { <A>=30; }; xkb_types {}; xkb_compatibility {}; " ++
        "xkb_symbols { key <A> { [a], actions[Group1]=[";
    const suffix = "] }; }; };";
    // The first two are from shift:breaks_caps and from Neo beside another layout.
    inline for (.{
        "SetMods(modifiers=Shift+Lock,clearLocks)",
        "SetMods(modifiers=modMapMods,clearLocks), NoAction()",
        "LockGroup(group=+1)",
        "Private(type=0x86,data=\")\")",
    }) |action| {
        var state: State = try .init(testing.allocator, prefix ++ action ++ suffix);
        defer state.deinit(testing.allocator);
        try testing.expectEqual('a', state.sym(30));
        try testing.expect(!state.repeats(30));
    }
    inline for (.{
        "",
        "NoAction",
        "NoAction(",
        "(modifiers=Shift)",
        "NoAction(),",
        "NoAction() NoAction()",
    }) |action| {
        try testing.expectError(
            error.InvalidKeymap,
            State.init(testing.allocator, prefix ++ action ++ suffix),
        );
    }
}

test "a virtual modifier on several real ones selects a level only with all of them" {
    // As with ctrl:swap_ralt_rctl,grp:alts_toggle, where Control alone would
    // otherwise turn the keypad's * into XF86ClearGrab.
    const source =
        \\xkb_keymap {
        \\ xkb_keycodes { <L>=64; <R>=108; <K>=63; };
        \\ xkb_types {
        \\  virtual_modifiers Alt,Super;
        \\  type "CTRL+ALT" {
        \\   modifiers=Shift+Control+Alt; map[Super]=3; map[Shift]=2;
        \\   preserve[Shift]=Shift; map[Control+Alt]=3;
        \\  };
        \\ };
        \\ xkb_compatibility {};
        \\ xkb_symbols {
        \\  key <L> { [Alt_L] };
        \\  key <R> { [Alt_R] };
        \\  key <K> { type="CTRL+ALT", [a, b, c] };
        \\  modifier_map Mod1 { <L> };
        \\  modifier_map Control { <R> };
        \\ };
        \\};
    ;
    var state: State = try .init(testing.allocator, source);
    defer state.deinit(testing.allocator);
    for ([_]u32{ 0, 4, 8, 12, 1, 5 }, "aaacba") |mask, expected| {
        _ = state.updateMask(mask, 0, 0, 0);
        try testing.expectEqual(expected, state.sym(63));
        try testing.expectEqual(mask == 12, state.active("Alt"));
        try testing.expect(!state.active("Super"));
        try testing.expectEqual(@as(u8, if (mask == 1) 12 else 13), state.consumed(63));
    }
}
