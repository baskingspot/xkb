const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const module = b.addModule("xkb", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    if (b.pkg_hash.len != 0) return;

    const tests = b.addTest(.{ .root_module = module });
    b.step("test", "Run the unit tests").dependOn(&b.addRunArtifact(tests).step);

    const diff = b.addExecutable(.{
        .name = "diff",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/diff.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{.{ .name = "xkb", .module = module }},
        }),
    });
    diff.root_module.linkSystemLibrary("xkbcommon", .{});
    b.step("diff", "Compare real layouts with libxkbcommon")
        .dependOn(&b.addRunArtifact(diff).step);
}
