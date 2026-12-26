//! Parse canonical, expanded XKB_V1 sections in serialization order. Only
//! temporary indexes borrow names from the input.

const std = @import("std");
const ascii = std.ascii;
const mem = std.mem;

const names = @import("names.zig");
const xkb = @import("root.zig");
const State = @import("State.zig");
const tables = @import("tables.zig");

const Parser = @This();

allocator: mem.Allocator,
state: *State,
rest: []const u8,
codes: std.StringHashMapUnmanaged(u32) = .empty,
types: std.StringHashMapUnmanaged(usize) = .empty,
symbol_repeat: std.AutoHashMapUnmanaged(u32, bool) = .empty,
// Rules that also need the key to be in a modifier map.
mapped_repeat: std.AutoHashMapUnmanaged(u32, bool) = .empty,
modifier_repeat: bool = true,

pub fn parse(allocator: mem.Allocator, state: *State, source: []const u8) !void {
    if (source.len > 4 * 1024 * 1024) return error.UnsupportedKeymap;
    if (mem.findScalar(u8, source, 0) != null) return error.InvalidKeymap;
    var p: Parser = .{ .allocator = allocator, .state = state, .rest = source };
    defer p.codes.deinit(allocator);
    defer p.types.deinit(allocator);
    defer p.symbol_repeat.deinit(allocator);
    defer p.mapped_repeat.deinit(allocator);
    try p.open("xkb_keymap");
    try p.open("xkb_keycodes");
    while (!try p.close()) try p.keycode();
    try p.open("xkb_types");
    while (!try p.close()) try p.keyType();
    try p.open("xkb_compatibility");
    try p.compatibility();
    try p.open("xkb_symbols");
    while (!try p.close()) {
        if (try p.take("key")) {
            try p.key();
        } else if (try p.take("modifier_map")) {
            try p.modifierMap();
        } else if (try p.take("name")) {
            _ = try p.groupIndex();
            try p.expect("=");
            _ = try p.quoted();
            try p.expect(";");
        } else return error.UnsupportedKeymap;
    }
    if (!try p.close() or p.trim().len != 0) return error.InvalidKeymap;
}

fn trim(p: *Parser) []const u8 {
    while (true) {
        p.rest = mem.trimStart(u8, p.rest, " \t\n\r");
        if (!mem.startsWith(u8, p.rest, "//") and !mem.startsWith(u8, p.rest, "#")) return p.rest;
        p.rest = p.rest[mem.findScalar(u8, p.rest, '\n') orelse p.rest.len ..];
    }
}

fn next(p: *Parser) ![]const u8 {
    const s = p.trim();
    if (s.len == 0) return error.InvalidKeymap;
    var end: usize = 1;
    if (s[0] == '"' or s[0] == '<') {
        const stop: u8 = if (s[0] == '<') '>' else '"';
        while (end < s.len and s[end] != stop) : (end += 1) {
            if (s[end] == '\\') end += 1;
        }
        if (end >= s.len) return error.InvalidKeymap;
        end += 1;
    } else if (ascii.isAlphanumeric(s[0]) or s[0] == '_') {
        while (end < s.len and (ascii.isAlphanumeric(s[end]) or s[end] == '_')) end += 1;
    }
    p.rest = s[end..];
    return s[0..end];
}

fn eq(a: []const u8, b: []const u8) bool {
    return mem.eql(u8, a, b);
}

fn take(p: *Parser, token: []const u8) !bool {
    const saved = p.rest;
    if (eq(try p.next(), token)) return true;
    p.rest = saved;
    return false;
}

fn expect(p: *Parser, token: []const u8) !void {
    if (!eq(try p.next(), token)) return error.InvalidKeymap;
}

fn quoted(p: *Parser) ![]const u8 {
    const t = try p.next();
    if (t[0] != '"') return error.InvalidKeymap;
    return t[1 .. t.len - 1];
}

fn open(p: *Parser, section: []const u8) !void {
    try p.expect(section);
    if (!try p.take("{")) {
        _ = try p.quoted();
        try p.expect("{");
    }
}

fn close(p: *Parser) !bool {
    if (!try p.take("}")) return false;
    try p.expect(";");
    return true;
}

fn number(t: []const u8, base: u8) !u32 {
    if (mem.findScalar(u8, t, '_') != null) return error.InvalidKeymap;
    return std.fmt.parseInt(u32, t, base) catch error.InvalidKeymap;
}

fn keycode(p: *Parser) !void {
    const name = try p.next();
    if (eq(name, "alias")) {
        // Expanded maps use canonical names in the symbols section.
        if ((try p.next())[0] != '<') return error.InvalidKeymap;
        try p.expect("=");
        if ((try p.next())[0] != '<') return error.InvalidKeymap;
    } else if (eq(name, "indicator")) {
        _ = try number(try p.next(), 10);
        try p.expect("=");
        _ = try p.quoted();
    } else {
        if (eq(name, "include")) return error.UnsupportedKeymap;
        try p.expect("=");
        const code = try number(try p.next(), 10);
        if (name[0] == '<' and name.len > 2) {
            if (p.codes.count() >= 4096) return error.UnsupportedKeymap;
            if (try p.codes.fetchPut(
                p.allocator,
                name,
                code,
            ) != null) return error.InvalidKeymap;
        } else if (!eq(name, "minimum") and !eq(name, "maximum")) return error.InvalidKeymap;
    }
    try p.expect(";");
}

fn mask(p: *Parser) !u16 {
    var result: u16 = 0;
    while (true) {
        const name = try p.next();
        if (ascii.eqlIgnoreCase(name, "none")) return 0;
        result |= State.modifier(name) orelse return error.UnsupportedModifier;
        if (!try p.take("+")) return result;
    }
}

fn keyType(p: *Parser) !void {
    if (try p.take("virtual_modifiers")) {
        while (!try p.take(";")) _ = try p.next();
        return;
    }
    if (!try p.take("type")) return error.UnsupportedKeymap;
    const name = try p.quoted();
    if (p.types.count() >= 128) return error.UnsupportedKeymap;
    const index = p.state.types.items.len;
    if (try p.types.fetchPut(p.allocator, name, index) != null) return error.InvalidKeymap;
    try p.expect("{");
    var t: State.Type = .{};
    try p.expect("modifiers");
    try p.expect("=");
    t.modifiers = try p.mask();
    try p.expect(";");
    while (!try p.close()) {
        if (try p.take("map")) {
            if (t.count == t.entries.len) return error.UnsupportedKeymap;
            try p.expect("[");
            const mods = try p.mask();
            try p.expect("]");
            try p.expect("=");
            const level = try indexed(try p.next(), "Level", 8);
            t.entries[t.count] = .{ .mask = mods, .level = @intCast(level) };
            t.count += 1;
        } else if (try p.take("preserve")) {
            try p.expect("[");
            const mods = try p.mask();
            try p.expect("]");
            try p.expect("=");
            if (t.count == 0 or t.entries[t.count - 1].mask != mods) return error.UnsupportedKeymap;
            const preserve = try p.mask();
            if (preserve & ~mods != 0) return error.InvalidKeymap;
            t.entries[t.count - 1].preserve = preserve;
        } else if (try p.take("level_name")) {
            try p.expect("[");
            _ = try indexed(try p.next(), "Level", 8);
            try p.expect("]");
            try p.expect("=");
            _ = try p.quoted();
        } else return error.UnsupportedKeymap;
        try p.expect(";");
    }
    try p.state.types.append(p.allocator, t);
}

fn indexed(t: []const u8, prefix: []const u8, limit: usize) !usize {
    const n = try number(if (mem.startsWith(u8, t, prefix)) t[prefix.len..] else t, 10);
    if (n == 0 or n > limit) return error.UnsupportedKeymap;
    return n - 1;
}

fn groupIndex(p: *Parser) !usize {
    try p.expect("[");
    const index = try indexed(try p.next(), "Group", 4);
    try p.expect("]");
    return index;
}

fn repeatValue(p: *Parser) !bool {
    try p.expect("=");
    const value = try p.next();
    if (ascii.eqlIgnoreCase(value, "yes") or ascii.eqlIgnoreCase(value, "true")) return true;
    if (ascii.eqlIgnoreCase(value, "no") or ascii.eqlIgnoreCase(value, "false")) return false;
    return error.InvalidKeymap;
}

// An unmatched symbol repeats. A matching interpretation defaults to no repeat.
// Read the standard catch-all and unconditional named rules, skipping actions.
fn compatibility(p: *Parser) !void {
    var default_repeat = false;
    var depth: usize = 1;
    while (depth != 0) {
        const t = try p.next();
        if (eq(t, "include")) return error.UnsupportedKeymap;
        if (eq(t, "{")) depth += 1;
        if (eq(t, "}")) depth -= 1;
        if (depth != 1 or !eq(t, "interpret")) continue;
        if (try p.take(".")) {
            if (try p.take("repeat")) default_repeat = try p.repeatValue();
            continue;
        }
        const name = try p.next();
        const wildcard = eq(name, "Any");
        var mapped = false;
        if (try p.take("+")) {
            mapped = try p.take("AnyOf");
            if (!mapped and (wildcard or !try p.take("AnyOfOrNone"))) continue;
            if (!try p.take("(") or !try p.take("all") or !try p.take(")")) continue;
        } else if (wildcard) continue;
        try p.expect("{");
        var repeat = default_repeat;
        while (!try p.close()) {
            const field = try p.next();
            if (eq(field, "include") or eq(field, "{")) return error.UnsupportedKeymap;
            if (eq(field, "repeat")) repeat = try p.repeatValue();
        }
        if (wildcard) {
            p.modifier_repeat = repeat;
        } else if (names.fromName(name)) |sym| {
            const table = if (mapped) &p.mapped_repeat else &p.symbol_repeat;
            try table.put(p.allocator, sym, repeat);
        }
    }
    try p.expect(";");
}

fn modifierMap(p: *Parser) !void {
    const bit = State.modifier(try p.next()) orelse return error.UnsupportedModifier;
    if (bit > 128) return error.UnsupportedModifier;
    try p.expect("{");
    while (true) {
        const code = p.codes.get(try p.next()) orelse return error.InvalidKeymap;
        const k = p.state.keys.getPtr(code) orelse return error.UnsupportedKeymap;
        // A modifier binding applies across groups, even when the first
        // group has an ordinary symbol (Colemak BackSpace and Japanese Eisu).
        if (k.repeat == null)
            k.repeat = p.mapped_repeat.get(k.groups[0].symbols[0]) orelse p.modifier_repeat;
        for (&p.state.virtual, 8..) |*binding, i| {
            if (k.virtual_mods & (@as(u16, 1) << @intCast(i)) != 0) binding.* |= @intCast(bit);
        }
        if (!try p.take(",")) break;
    }
    if (!try p.close()) return error.InvalidKeymap;
}

// The compositor executes actions, so skip their arguments. Explicit actions
// suppress compat defaults for repeat and virtual modifiers, even NoAction().
fn actions(p: *Parser) !void {
    try p.expect("=");
    try p.expect("[");
    var count: usize = 0;
    while (true) {
        if (count == 8) return error.UnsupportedKeymap;
        count += 1;
        if (!ascii.isAlphabetic((try p.next())[0])) return error.InvalidKeymap;
        try p.expect("(");
        while (!try p.take(")")) if (eq(try p.next(), ";")) return error.InvalidKeymap;
        if (!try p.take(",")) break;
    }
    try p.expect("]");
}

fn virtualMods(k: *const State.Key) u16 {
    // Standard LevelThree/Five interpretations use only the base symbol.
    // The synthetic <ALT> key binds Alt on level two when both Alts switch levels.
    var mods: u16 = switch (k.groups[0].symbols[0]) {
        0xfe03...0xfe05 => State.modifier("LevelThree").?,
        0xfe11...0xfe13 => State.modifier("LevelFive").?,
        else => 0,
    };
    for (k.groups[0..k.count]) |*group| {
        for (group.symbols) |sym| switch (sym) {
            0xff7f => mods |= State.modifier("NumLock").?,
            0xff14 => mods |= State.modifier("ScrollLock").?,
            0xffe7, 0xffe8 => mods |= State.modifier("Meta").?,
            0xffe9, 0xffea => mods |= State.modifier("Alt").?,
            0xffeb, 0xffec => mods |= State.modifier("Super").?,
            0xffed, 0xffee => mods |= State.modifier("Hyper").?,
            else => {},
        };
    }
    return mods;
}

fn key(p: *Parser) !void {
    const code = p.codes.get(try p.next()) orelse return error.InvalidKeymap;
    try p.expect("{");
    var k: State.Key = .{};
    var repeat: ?bool = null;
    var virtual: ?u16 = null;
    var action_groups: [4]bool = @splat(false);
    var explicit: [4]?usize = @splat(null);
    while (true) {
        if (try p.take("type")) {
            if (k.count != 0) return error.UnsupportedKeyType;
            const index = if (mem.startsWith(u8, p.trim(), "[")) try p.groupIndex() else null;
            try p.expect("=");
            const value = p.types.get(try p.quoted()) orelse return error.UnsupportedKeyType;
            const targets = if (index) |i| explicit[i..][0..1] else explicit[0..];
            for (targets) |*target| {
                if (target.* != null) return error.UnsupportedKeyType;
                target.* = value;
            }
        } else if (try p.take("repeat")) {
            repeat = try p.repeatValue();
        } else if (try p.take("virtualMods")) {
            if (virtual != null) return error.InvalidKeymap;
            try p.expect("=");
            const mods = try p.mask();
            if (mods & 0xff != 0) return error.UnsupportedModifier;
            virtual = mods;
        } else if (try p.take("actions")) {
            const index = try p.groupIndex();
            if (index >= k.count or action_groups[index]) return error.UnsupportedKeymap;
            try p.actions();
            action_groups[index] = true;
        } else {
            if (try p.take("symbols")) {
                if (try p.groupIndex() != k.count) return error.UnsupportedKeymap;
                try p.expect("=");
            }
            if (k.count == k.groups.len or !try p.take("[")) return error.UnsupportedKeymap;
            const group = &k.groups[k.count];
            var count: usize = 0;
            while (true) {
                if (count == group.symbols.len) return error.UnsupportedKeymap;
                group.symbols[count] = try symbol(try p.next());
                count += 1;
                if (!try p.take(",")) break;
            }
            try p.expect("]");
            group.type_index = explicit[k.count] orelse try p.infer(group.symbols[0..count]);
            k.count += 1;
        }
        if (!try p.take(",")) break;
    }
    if (k.count == 0 or !try p.close()) return error.InvalidKeymap;
    p.state.group_count = @max(p.state.group_count, @as(u32, @intCast(k.count)));
    // Standard compat repeat defaults. Explicit per-key flags win.
    const first = k.groups[0].symbols[0];
    const has_actions = mem.findScalar(bool, &action_groups, true) != null;
    k.virtual_mods = virtual orelse if (has_actions) 0 else virtualMods(&k);
    k.repeat = repeat orelse if (has_actions or first == 0) false else p.symbol_repeat.get(first);
    if (try p.state.keys.fetchPut(p.allocator, code, k) != null) return error.InvalidKeymap;
}

// XKB tests each symbol's case independently. German AltGr+S uses long s
// and capital sharp S, which aren't each other's case conversions.
fn alphabetic(lower: u32, upper: u32) bool {
    // Titlecase digraphs such as ǅ change in both directions. They count as
    // capitals only. Letters such as ª and 𝕏 have a case but no counterpart.
    const is_lower = xkb.toUpper(lower) != lower and xkb.toLower(lower) == lower;
    if (!is_lower and !inRange(&tables.lower_only, lower)) return false;
    return xkb.toLower(upper) != upper or inRange(&tables.upper_only, upper);
}

fn inRange(table: []const tables.Pair, sym: u32) bool {
    for (table) |range| if (sym >= range[0] and sym <= range[1]) return true;
    return false;
}

fn infer(p: *Parser, symbols: []const u32) !?usize {
    const a = symbols[0];
    if (symbols.len == 1) return p.types.get("ONE_LEVEL");
    const alpha = alphabetic(a, symbols[1]);
    const keypad = (a >= 0xff80 and a <= 0xffbd) or (symbols[1] >= 0xff80 and symbols[1] <= 0xffbd);
    if (symbols.len == 2) {
        if (alpha) if (p.types.get("ALPHABETIC")) |i| return i;
        if (keypad) if (p.types.get("KEYPAD")) |i| return i;
        return p.types.get("TWO_LEVEL") orelse error.UnsupportedKeyType;
    }
    if (symbols.len > 4) return error.UnsupportedKeyType;
    if (keypad) return p.types.get("FOUR_LEVEL_KEYPAD") orelse error.UnsupportedKeyType;
    if (alpha) {
        const both = symbols.len == 4 and alphabetic(symbols[2], symbols[3]);
        const name = if (both) "FOUR_LEVEL_ALPHABETIC" else "FOUR_LEVEL_SEMIALPHABETIC";
        return p.types.get(name) orelse error.UnsupportedKeyType;
    }
    return p.types.get("FOUR_LEVEL") orelse error.UnsupportedKeyType;
}

fn symbol(t: []const u8) !u32 {
    if (names.fromName(t)) |value| return value;
    // Punctuation, such as a level with several symbols, is not a name.
    if (!ascii.isAlphanumeric(t[0]) and t[0] != '_') return error.UnsupportedKeysym;
    if (mem.startsWith(u8, t, "0x")) return error.InvalidKeymap;
    // Each XKB release adds names, and older serializers truncate long ones.
    // One key we can't name must not disable the rest of the layout.
    if (t[0] != 'U' or t.len < 5) return 0;
    for (t[1..]) |digit| if (!ascii.isHex(digit)) return 0;
    return error.InvalidKeymap;
}
