const std = @import("std");
const Translator = @import("translate_c").Translator;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const translate_c = b.dependency("translate_c", .{});
    const c_libs: Translator = .init(translate_c, .{
        .c_source_file = b.path("src/renderer/c_includes.h"),
        .target = target,
        .optimize = optimize,
        .link_system_libs = &.{
            .{ .name = "SDL3" },
        },
    });

    const mod = b.addModule("kade", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "kade", .module = mod },
        },
    });
    const exe = b.addExecutable(.{
        .name = "kade",
        .root_module = exe_mod,
    });

    const child_exe = b.addExecutable(.{
        .name = "kade-renderer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/renderer/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "kade", .module = mod },
                .{ .name = "C", .module = c_libs.mod },
            },
        }),
    });

    b.installArtifact(exe);
    b.installArtifact(child_exe);

    const mod_tests = b.addTest(.{ .root_module = mod });
    const run_mod_tests = b.addRunArtifact(mod_tests);
    const exe_mod_tests = b.addTest(.{ .root_module = exe_mod });
    const run_exe_mod_tests = b.addRunArtifact(exe_mod_tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_mod_tests.step);
}
