//! KAME: Kick-Arse Metaverse Engine

const std = @import("std");
const Io = std.Io;

//
// Protocols supported
//
pub const msg_to_supervisor_t = @import("protocol/supervisor.zig").msg_to_supervisor_t;
pub const msg_from_supervisor_t = @import("protocol/supervisor.zig").msg_from_supervisor_t;
pub const msg_to_renderer_t = @import("protocol/renderer.zig").msg_to_renderer_t;
pub const msg_from_renderer_t = @import("protocol/renderer.zig").msg_from_renderer_t;

//
// Application
//
pub const supervised_app_options_t = @import("supervised_app_t.zig").supervised_app_options_t;
pub const supervised_app_t = @import("supervised_app_t.zig").supervised_app_t;
pub const client_options_t = @import("client_t.zig").client_options_t;
pub const client_t = @import("client_t.zig").client_t;

//
// Linear algebra
//
pub const linalg = @import("linalg.zig");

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
}

pub fn random_cookie(io: Io, comptime T: type) T {
    var buf: [@sizeOf(T)]u8 = undefined;
    io.random(&buf);
    return std.mem.readInt(T, &buf, .native);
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
