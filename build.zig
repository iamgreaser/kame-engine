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
        .link_system_libs = switch (target.result.os.tag) {
            .windows => &.{
                // The SDL3 official packages give you "libSDL3.dll.a".
                .{ .name = "SDL3.dll", .options = .{} },
            },
            else => &.{
                .{ .name = "SDL3", .options = .{} },
            },
        },
    });
    switch (target.result.os.tag) {
        .windows => {
            // Cross-compiling from Linux to Windows:
            // WINEDEBUG=-all zig build -Dtarget=x86-windows-gnu --search-prefix local/SDL3-3.4.22/i686-w64-mingw32/
            // Why yes, that is a 32-bit build.
            // TODO: Make this easy to provide!
            // TODO: Copy SDL3.dll to the target!
            c_libs.addIncludePath(b.path("local/SDL3-3.4.22/i686-w64-mingw32/include"));
        },
        else => {},
    }

    const mod = b.addModule("kame", .{
        .root_source_file = b.path("src/lib/kame/root.zig"),
        .target = target,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "kame", .module = mod },
        },
    });
    const exe = b.addExecutable(.{
        .name = "kame",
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
                    .{ .name = "kame", .module = mod },
                    .{ .name = "C", .module = c_libs.mod },
                }
            else
                &.{
                    .{ .name = "kame", .module = mod },
                },
        });
        const child_exe = b.addExecutable(.{
            .name = "kame-" ++ mod_name,
            .root_module = child_mod,
        });
        b.installArtifact(child_exe);
        const child_mod_tests = b.addTest(.{ .root_module = child_mod });
        const run_child_mod_tests = b.addRunArtifact(child_mod_tests);
        test_step.dependOn(&run_child_mod_tests.step);
    }

    // Build documentation
    const doc_build_step = b.step("docs", "Build documentation");
    inline for (&.{
        .{ "docs/protocol.md", "protocol.pdf" },
    }) |t| {
        const src_fname, const dst_fname = t;
        const doc_build = b.addSystemCommand(
            &.{ "pandoc", "-f", "markdown", "-t", "pdf", "--pdf-engine", "xelatex" },
        );

        // Output filename
        doc_build.addArgs(&.{"-o"});
        const out_doc = doc_build.addOutputFileArg2(dst_fname, .{});
        const out_inst = b.addInstallFile(out_doc, "share/doc/kame-metaverse/" ++ dst_fname);
        // Input filename
        doc_build.addFileArg2(b.path(src_fname), .{});

        // Depend on it!
        doc_build_step.dependOn(&out_inst.step);
    }

    const doc_wake_step = b.step("livedocs", "Build documentation and reload mupdf instances");
    const doc_wake_run = b.addSystemCommand(&.{ "killall", "-HUP", "mupdf" });
    doc_wake_run.step.dependOn(doc_build_step);
    doc_wake_step.dependOn(&doc_wake_run.step);

    // Run tests by default
    b.default_step.dependOn(test_step);

    // Full set: Build documentation and reload mupdf instances
    const all_step = b.step("all", "test + build + livedocs");
    all_step.dependOn(test_step);
    all_step.dependOn(b.default_step);
    all_step.dependOn(doc_wake_step);
}
