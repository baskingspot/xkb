const std = @import("std");
const mem = std.mem;

const tables = @import("tables.zig");

pub const symbols = struct {
    pub fn get(name: []const u8) ?u32 {
        if (mem.startsWith(u8, name, "XF86_")) {
            // XKeysymDB used a separator absent from the X11 headers.
            const suffix = mem.trimStart(u8, name[4..], "_");
            var buffer: [64]u8 = undefined;
            const normalized = mem.print(&buffer, "XF86{s}", .{suffix}) catch return null;
            return lookup(normalized);
        }
        return lookup(name);
    }

    fn lookup(name: []const u8) ?u32 {
        const i = std.sort.binarySearch(tables.Name, &tables.names, name, order) orelse return null;
        return tables.names[i][1];
    }

    fn order(name: []const u8, entry: tables.Name) std.math.Order {
        return mem.order(u8, name, entry[0]);
    }
};

/// Case-sensitive XKB name or numeric spelling. NoSymbol is zero, unknown is null.
pub fn fromName(name: []const u8) ?u32 {
    if (name.len == 1 and std.ascii.isAlphanumeric(name[0])) return name[0];
    if (mem.startsWith(u8, name, "0x")) {
        const sym = hex(name[2..]) orelse return null;
        return if (sym <= 0x1fffffff) sym else null;
    }
    if (symbols.get(name)) |sym| return sym;
    if (!mem.startsWith(u8, name, "U")) return null;
    const cp = hex(name[1..]) orelse return null;
    return switch (cp) {
        0x20...0x7e, 0xa0...0xff => cp,
        0x100...0xd7ff, 0xe000...0x10ffff => cp + 0x1000000,
        else => null,
    };
}

fn hex(digits: []const u8) ?u32 {
    if (digits.len == 0 or digits.len > 8) return null;
    for (digits) |digit| if (!std.ascii.isHex(digit)) return null;
    return std.fmt.parseInt(u32, digits, 16) catch unreachable;
}
