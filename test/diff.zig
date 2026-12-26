//! Compare the same serialized text on both sides, as received over Wayland.

const std = @import("std");
const print = std.debug.print;

const xkb = @import("xkb");
const State = xkb.State;

const Context = opaque {};
const Map = opaque {};
const Reference = opaque {};
const Names = extern struct {
    rules: [*:0]const u8 = "evdev",
    model: [*:0]const u8 = "pc105",
    layout: [*:0]const u8,
    variant: [*:0]const u8 = "",
    options: [*:0]const u8 = "",
};
extern fn xkb_context_new(c_int) ?*Context;
extern fn xkb_context_unref(*Context) void;
extern fn xkb_keymap_new_from_names(*Context, *const Names, c_int) ?*Map;
extern fn xkb_keymap_get_as_string(*Map, c_int) ?[*:0]u8;
extern fn xkb_keymap_new_from_string(*Context, [*:0]const u8, c_int, c_int) ?*Map;
extern fn xkb_keymap_unref(*Map) void;
extern fn xkb_keymap_min_keycode(*Map) u32;
extern fn xkb_keymap_max_keycode(*Map) u32;
extern fn xkb_keymap_num_layouts(*Map) u32;
extern fn xkb_keymap_key_repeats(*Map, u32) c_int;
extern fn xkb_state_new(*Map) ?*Reference;
extern fn xkb_state_unref(*Reference) void;
extern fn xkb_state_update_mask(*Reference, u32, u32, u32, u32, u32, u32) c_int;
extern fn xkb_state_key_get_one_sym(*Reference, u32) u32;
extern fn xkb_state_key_get_utf8(*Reference, u32, [*]u8, usize) c_int;
extern fn xkb_state_key_get_consumed_mods(*Reference, u32) u32;
extern fn xkb_state_mod_index_is_active(*Reference, u32, c_int) c_int;
extern fn xkb_keysym_to_utf32(u32) u32;
extern fn xkb_keysym_to_lower(u32) u32;
extern fn xkb_keysym_to_upper(u32) u32;

const maps = [_]Names{
    .{ .layout = "us" },
    .{ .layout = "us", .variant = "intl" },
    .{ .layout = "de" },
    .{ .layout = "fr" },
    .{ .layout = "gb" },
    .{ .layout = "es" },
    .{ .layout = "ru" },
    .{ .layout = "us,ru" },
    .{ .layout = "us,de" },
    .{ .layout = "us,us", .variant = ",dvorak" },
    .{ .layout = "us", .variant = "dvorak" },
    .{ .layout = "us", .variant = "colemak" },
    .{ .layout = "us", .options = "lv3:ralt_switch" },
    .{ .layout = "ca" },
    .{ .layout = "it" },
    .{ .layout = "se" },
    .{ .layout = "br" },
    .{ .layout = "pl" },
    .{ .layout = "jp" },
    .{ .layout = "gr" },
    .{ .layout = "in" },
    .{ .layout = "us,in" },
    .{ .layout = "us,de,fr,gb", .options = "grp:alt_shift_toggle" },
    .{ .layout = "us", .options = "compose:ralt" },
    .{ .layout = "us", .options = "caps:swapescape" },
    .{ .layout = "us", .options = "ctrl:nocaps" },
    .{ .layout = "us,ru", .options = "grp:alt_shift_toggle" },
    .{ .layout = "ru,us" },
    .{ .layout = "us,de", .options = "lv3:alt_switch" },
    .{ .layout = "us,jp", .variant = "colemak," },
    .{ .layout = "us,de", .options = "caps:ctrl_modifier" },
    .{ .layout = "us,ru,pl,gr" },
    .{ .layout = "us", .options = "caps:escape_shifted_capslock" },
    .{ .layout = "us,de,ru" },
    // Explicit actions, a modifier on several real ones and capitals of unpaired letters.
    .{ .layout = "us", .options = "shift:breaks_caps" },
    .{ .layout = "pl,de", .variant = ",neo" },
    .{ .layout = "de", .variant = "mac" },
    .{ .layout = "us", .variant = "hbs" },
    .{ .layout = "us,cz", .options = "ctrl:swap_ralt_rctl,grp:alts_toggle" },
};

pub fn main() !void {
    const context = xkb_context_new(2) orelse return error.Context;
    defer xkb_context_unref(context);
    var accepted: usize = 0;
    var mismatches: usize = 0;
    for (&maps) |*names| {
        print("{s} {s} {s}: ", .{ names.layout, names.variant, names.options });
        if (try check(context, names)) |count| {
            accepted += 1;
            mismatches += count;
        }
    }
    print("accepted {d}/{d}, mismatches {d}\n", .{ accepted, maps.len, mismatches });
    if (accepted != maps.len or mismatches != 0) return error.DifferentialFailed;
}

fn check(context: *Context, names: *const Names) !?usize {
    const original = xkb_keymap_new_from_names(context, names, 0) orelse return error.Expand;
    defer xkb_keymap_unref(original);
    const text = xkb_keymap_get_as_string(original, 1) orelse return error.Serialize;
    defer std.c.free(text);
    var state = State.init(std.heap.c_allocator, std.mem.span(text)) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => {
            print("{s}\n", .{@errorName(err)});
            return null;
        },
    };
    defer state.deinit(std.heap.c_allocator);
    const map = xkb_keymap_new_from_string(context, text, 1, 0) orelse return error.Reparse;
    defer xkb_keymap_unref(map);
    const ref = xkb_state_new(map) orelse return error.State;
    defer xkb_state_unref(ref);
    const first = xkb_keymap_min_keycode(map);
    const end = xkb_keymap_max_keycode(map) + 1;
    const groups = xkb_keymap_num_layouts(map);
    var repeats: usize = 0;
    var mismatches: usize = 0;
    for (first..end) |i| {
        const code: u32 = @intCast(i);
        if (state.repeats(code) != (xkb_keymap_key_repeats(map, code) != 0)) {
            if (repeats < 8) print("repeat {d} zig={} ", .{ code, state.repeats(code) });
            repeats += 1;
        }
    }
    for (0..groups) |g| {
        const group: u32 = @intCast(g);
        for (0..256) |m| {
            const mask: u32 = @intCast(m);
            const lock = mask & 0x12;
            compare(&state, ref, first, end, .{ mask ^ lock, 0, lock, group }, &mismatches);
        }
        const next = (group + 1) % groups;
        // Move Shift from depressed to latched, switch while held, repeat
        // an identical state, then release AltGr before clearing the locks.
        for ([_][4]u32{
            .{ 0, 0, 0, group },    .{ 1, 0, 0, group },  .{ 1, 0, 0, next },
            .{ 0, 1, 0, next },     .{ 0, 1, 0, next },   .{ 128, 1, 2, next },
            .{ 128, 0, 18, group }, .{ 0, 0, 18, group }, .{ 4, 128, 0, next },
            .{ 0, 0, 0, group },
        }) |step| compare(&state, ref, first, end, step, &mismatches);
    }
    print("{d} keys × {d} groups × 266: mismatches={d} repeat={d}\n", .{
        end - first, groups, mismatches, repeats,
    });
    return repeats + mismatches;
}

fn compare(
    state: *State,
    ref: *Reference,
    first: u32,
    end: u32,
    step: [4]u32,
    errors: *usize,
) void {
    const depressed, const latched, const locked, const group = step;
    const changed = state.updateMask(depressed, latched, locked, group);
    const expected = xkb_state_update_mask(ref, depressed, latched, locked, 0, 0, group) != 0;
    if (changed != expected) {
        if (errors.* < 8) print("changed {any} zig={} ", .{ step, changed });
        errors.* += 1;
    }
    for (State.modifier_names[0..8], 0..) |name, i| {
        const active = xkb_state_mod_index_is_active(ref, @intCast(i), 1 << 3) == 1;
        if (state.active(name) != active) {
            if (errors.* < 8) print("active {s} {any} zig={} ", .{ name, step, !active });
            errors.* += 1;
        }
    }
    for (first..end) |i| {
        const code: u32 = @intCast(i);
        const sym = xkb_state_key_get_one_sym(ref, code);
        const mods = xkb_state_key_get_consumed_mods(ref, code) & 0xff;
        const actual = state.sym(code);
        const used = state.consumed(code);
        if (actual != sym or used != mods) {
            if (errors.* < 8) print(
                "key {d} {any}: {x}/{x}!={x}/{x} ",
                .{ code, step, actual, used, sym, mods },
            );
            errors.* += 1;
        }
        // Ctrl+Space produces one zero byte. Compare lengths, not C strings.
        var buf: [4]u8 = undefined;
        var reference: [5]u8 = undefined;
        const text = state.utf8(code, &buf);
        const len: usize = @intCast(xkb_state_key_get_utf8(ref, code, &reference, reference.len));
        if (len != text.len or !std.mem.eql(u8, text, reference[0..len])) {
            if (errors.* < 8) print(
                "text {d} {any}: {x}!={x} ",
                .{ code, step, text, reference[0..@min(len, 4)] },
            );
            errors.* += 1;
        }
        if (xkb.toUtf32(sym) != xkb_keysym_to_utf32(sym) or
            xkb.toLower(sym) != xkb_keysym_to_lower(sym) or
            xkb.toUpper(sym) != xkb_keysym_to_upper(sym))
        {
            if (errors.* < 8) print("conversion {x} ", .{sym});
            errors.* += 1;
        }
    }
}
