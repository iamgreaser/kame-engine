//! KADE: Kick-Arse Dev(elopment) Environment
//! a supervision and messaging setup for fast code reloading

const std = @import("std");
const log = std.log.scoped(.kade);
const Io = std.Io;

//
// Protocols supported
//
pub const msg_to_supervisor_t = @import("protocol/supervisor.zig").msg_to_supervisor_t;
pub const msg_from_supervisor_t = @import("protocol/supervisor.zig").msg_from_supervisor_t;

//
// Message packing and unpacking
//
pub fn write_any(writer: *Io.Writer, comptime T: type, comptime is_final: bool, v: *const T) !void {
    switch (@typeInfo(T)) {
        .void => {},
        .int => try writer.writeInt(T, v.*, .little),
        .@"enum" => try write_any(writer, @TypeOf(@backingInt(v.*)), is_final, &@backingInt(v.*)),
        .@"union" => switch (v.*) {
            inline else => |*d, ct_tag| {
                try write_any(writer, @TypeOf(ct_tag), is_final, &ct_tag);
                try write_any(writer, @TypeOf(d.*), is_final, d);
            },
        },
        .@"struct" => |ti| inline for (ti.field_names, ti.field_types, 0..) |fi_name, fi_type, i| {
            const field_final = is_final and (i == ti.field_names.len - 1);
            if (field_final and fi_type == []const u8) {
                // Only the last field can be a variable type
                try writer.writeAll(@field(v.*, fi_name));
            } else {
                try write_any(writer, fi_type, field_final, &@field(v.*, fi_name));
            }
        },
        else => |ti_tag| @compileError("unsupported typeinfo " ++ @tagName(ti_tag) ++ " for type " ++ @typeName(T)),
    }
}

pub fn read_any(reader: *Io.Reader, comptime T: type, comptime is_final: bool, v: *T) !void {
    switch (@typeInfo(T)) {
        .void => {},
        .int => v.* = try reader.takeInt(T, .little),
        .@"enum" => |ti| {
            var tagint: ti.tag_type = undefined;
            try read_any(reader, @TypeOf(tagint), is_final, &tagint);
            v.* = @fromBackingInt(tagint);
        },
        .@"union" => |ti| {
            var tag: ti.tag_type.? = undefined;
            try read_any(reader, @TypeOf(tag), is_final, &tag);
            switch (tag) {
                _ => return error.InvalidTag,
                inline else => |ct_tag| {
                    v.* = @unionInit(T, @tagName(ct_tag), undefined);
                    const inner = &@field(v.*, @tagName(ct_tag));
                    try read_any(reader, @TypeOf(inner.*), is_final, inner);
                },
            }
        },
        .@"struct" => |ti| inline for (ti.field_names, ti.field_types, 0..) |fi_name, fi_type, i| {
            const field_final = is_final and (i == ti.field_names.len - 1);
            if (field_final and fi_type == []const u8) {
                // Only the last field can be a variable type
                @field(v.*, fi_name) = try reader.peekGreedy(0);
            } else {
                try read_any(reader, fi_type, field_final, &@field(v.*, fi_name));
            }
        },
        else => |ti_tag| @compileError("unsupported typeinfo " ++ @tagName(ti_tag) ++ " for type " ++ @typeName(T)),
    }
}

pub fn write_msg_and_flush(writer: *Io.Writer, comptime T: type, v: *const T) !void {
    // Grab remaining buffer space
    const ws = try writer.writableSliceGreedy(2);
    // Allocate space for length
    var ws_writer = Io.Writer.fixed(ws[2..]);

    // Write the message
    try write_any(&ws_writer, T, true, v);

    // Fill in length
    const msg_len: u16 = @intCast(ws_writer.buffered().len);
    std.mem.writeInt(u16, ws[0..2], msg_len, .little);
    // Ship it!
    writer.advance(2 + msg_len);
    // No, really, ship it!
    try writer.flush();
    //log.debug("sent {d} bytes", .{2 + msg_len});
}

//
// Path handling
//

/// Path separator, for making paths at comptime.
pub const PSEP = [1]u8{std.fs.path.sep};

/// Make a path at comptime.
pub fn path(comptime parts: []const []const u8) []const u8 {
    if (parts.len >= 2) {
        return parts[0] ++ PSEP ++ comptime path(parts[1..]);
    } else {
        return parts[0];
    }
}
test path {
    try std.testing.expectEqualSlices(u8, "yes", path(&.{"yes"}));
    try std.testing.expectEqualSlices(u8, "." ++ PSEP ++ "run", path(&.{ ".", "run" }));
}

//
// Application
//
pub const supervised_app_options_t = struct {
    app_t: type,
};
pub fn supervised_app_t(comptime options: supervised_app_options_t) type {
    return struct {
        pub const vtable_t = struct {
            app_init: *const fn (app: *options.app_t, init: std.process.Init) anyerror!void,
            app_deinit: *const fn (app: *options.app_t) void,
            app_tick: *const fn (app: *options.app_t) anyerror!?u8,
        };
        const Self = @This();
        app: *options.app_t,
        vtable: *const vtable_t,
        stdin_dead: std.atomic.Value(bool) = .init(false),

        pub fn run(sa: *Self, init_data: std.process.Init) !u8 {
            const io = init_data.io;

            log.info("KADE child process starting", .{});
            defer log.info("KADE child process stopped.", .{});

            try sa.vtable.app_init(sa.app, init_data);
            defer sa.vtable.app_deinit(sa.app);

            log.info("KADE child process announcing ready", .{});

            const stdout_file = Io.File.stdout();
            var stdout_writer_buf: [2 + 0xFFFF]u8 = undefined;
            var stdout_writer_obj = stdout_file.writerStreaming(io, &stdout_writer_buf);
            const stdout_writer = &stdout_writer_obj.interface;

            // Announce ready!
            try write_msg_and_flush(stdout_writer, msg_to_supervisor_t, &.{
                .ready = .{ .tcp_server_port = 0, .type_id = "renderer" },
            });

            log.info("KADE child process ready", .{});

            var stdin_fut = try io.concurrent(task_stdin, .{ sa, io });
            defer _ = stdin_fut.cancel(io) catch {};
            while (!sa.stdin_dead.load(.acquire)) {
                if (try sa.vtable.app_tick(sa.app)) |return_code| {
                    return return_code;
                }
                try io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);
            }

            return 0;
        }

        fn task_stdin(sa: *Self, io: Io) !void {
            defer log.info("stdin task stopped", .{});
            defer sa.stdin_dead.store(true, .release);
            defer log.info("stdin task signalling stop", .{});
            const stdin_file = Io.File.stdin();
            var stdin_reader_buf: [2 + 0xFFFF]u8 = undefined;
            var stdin_reader_obj = stdin_file.readerStreaming(io, &stdin_reader_buf);
            const stdin_reader = &stdin_reader_obj.interface;
            while (true) {
                const sz = try stdin_reader.takeInt(u16, .little);
                const rawmsg = try stdin_reader.peek(sz);
                defer stdin_reader.discardAll(rawmsg.len) catch unreachable;
                var msg_reader = Io.Reader.fixed(rawmsg);
                var msg: msg_from_supervisor_t = undefined;
                try read_any(&msg_reader, @TypeOf(msg), true, &msg);
                log.debug("msg: {any}", .{msg});
            }
        }
    };
}
