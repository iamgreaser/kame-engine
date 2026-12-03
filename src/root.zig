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
pub fn write_any(writer: *Io.Writer, comptime T: type, v: *const T) !void {
    switch (@typeInfo(T)) {
        .void => {},
        .int => try writer.writeInt(T, v.*, .little),
        .@"enum" => try write_any(writer, @TypeOf(@backingInt(v.*)), &@backingInt(v.*)),
        .@"union" => switch (v.*) {
            inline else => |*d, ct_tag| {
                try write_any(writer, @TypeOf(ct_tag), &ct_tag);
                try write_any(writer, @TypeOf(d.*), d);
            },
        },
        else => |ti_tag| @compileError("unsupported typeinfo " ++ @tagName(ti_tag) ++ " for type " ++ @typeName(T)),
    }
}

pub fn read_any(reader: *Io.Reader, comptime T: type, v: *T) !void {
    switch (@typeInfo(T)) {
        .void => {},
        .int => v.* = try reader.takeInt(T, .little),
        .@"enum" => |ti| {
            var tagint: ti.tag_type = undefined;
            try read_any(reader, @TypeOf(tagint), &tagint);
            v.* = @fromBackingInt(tagint);
        },
        .@"union" => |ti| {
            var tag: ti.tag_type.? = undefined;
            try read_any(reader, @TypeOf(tag), &tag);
            switch (tag) {
                _ => return error.InvalidTag,
                inline else => |ct_tag| {
                    v.* = @unionInit(T, @tagName(ct_tag), undefined);
                    const inner = &@field(v.*, @tagName(ct_tag));
                    try read_any(reader, @TypeOf(inner.*), inner);
                },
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
    try write_any(&ws_writer, T, v);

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
