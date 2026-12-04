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
    b.installArtifact(exe);

    const mod_tests = b.addTest(.{ .root_module = mod });
    const run_mod_tests = b.addRunArtifact(mod_tests);
    const exe_mod_tests = b.addTest(.{ .root_module = exe_mod });
    const run_exe_mod_tests = b.addRunArtifact(exe_mod_tests);
    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_mod_tests.step);

    // Modules
    const module_names: []const []const u8 = &.{
        "renderer",
        "session",
    };
    inline for (module_names) |mod_name| {
        const child_mod = b.createModule(.{
            .root_source_file = b.path("src/" ++ mod_name ++ "/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = if (comptime std.mem.eql(u8, mod_name, "renderer"))
                &.{
                    .{ .name = "kade", .module = mod },
                    .{ .name = "C", .module = c_libs.mod },
                }
            else
                &.{
                    .{ .name = "kade", .module = mod },
                },
        });
        const child_exe = b.addExecutable(.{
            .name = "kade-" ++ mod_name,
            .root_module = child_mod,
        });
        b.installArtifact(child_exe);
        const child_mod_tests = b.addTest(.{ .root_module = child_mod });
        const run_child_mod_tests = b.addRunArtifact(child_mod_tests);
        test_step.dependOn(&run_child_mod_tests.step);
    }
}
