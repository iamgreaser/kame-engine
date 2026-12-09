//! Renderer buffer object tracking.

const std = @import("std");
const Io = std.Io;

const GL = @import("GL.zig");

const buffer_t = @This();
const app_t = @import("main.zig");

pub const init: buffer_t = .{};

// Shared
data_shape_lock: Io.RwLock = .init,
data: ?[]align(64) u8 = null,
data_realloc_ctr: u64 = 0, // Advance by 1 if the data block has been reallocated

// Protocol side
p_size: usize = 0,
p_gl_obj_will_be_valid: bool = false,

// Renderer side
gl_size: usize = 0, // copy of p_size
gl_obj: GL.buffer_ref_t = .none,

pub fn allocate(buffer: *buffer_t, app: *app_t, io: Io, allocator: std.mem.Allocator, size: usize) !void {
    const new_data = try allocator.alignedAlloc(u8, .@"64", size);
    errdefer allocator.free(new_data);
    const new_realloc_ctr = buffer.data_realloc_ctr + 1;
    try app.gl_queue.putOne(io, .{ .buffer_allocate = .{
        .buffer = buffer,
        .size = size,
    } });
    errdefer @compileError("no errors allowed past this point");
    {
        buffer.data_shape_lock.lockUncancelable(io);
        defer buffer.data_shape_lock.unlock(io);
        if (buffer.data) |old_data| {
            defer buffer.data = null;
            allocator.free(old_data);
        }
        buffer.data = new_data;
        buffer.data_realloc_ctr = new_realloc_ctr;
        buffer.p_size = size;
    }
    buffer.p_gl_obj_will_be_valid = true;
}
pub const gl_msg_buffer_allocate_t = struct {
    buffer: *buffer_t,
    size: usize,

    pub fn handle(d: *const @This(), io: Io) anyerror!void {
        _ = io;
        if (d.buffer.gl_obj == GL.buffer_ref_t.none) {
            GL.GenBuffers(1, @ptrCast(&d.buffer.gl_obj));
        }
        // Use something unlikely to be in use
        GL.BindBuffer(.copy_write, d.buffer.gl_obj);
        defer GL.BindBuffer(.copy_write, .none);
        // For now, everything is .dynamic_draw
        GL.BufferData(.copy_write, @intCast(d.size), null, .dynamic_draw);
        d.buffer.gl_size = d.size;
    }
};

pub fn delete(buffer: *buffer_t, app: *app_t, io: Io, allocator: std.mem.Allocator) void {
    if (buffer.p_gl_obj_will_be_valid) {
        defer buffer.p_gl_obj_will_be_valid = false;
        app.gl_queue.putOne(io, .{ .buffer_delete = .{ .buffer = buffer } }) catch {};
    }

    {
        buffer.data_shape_lock.lockUncancelable(io);
        defer buffer.data_shape_lock.unlock(io);
        if (buffer.data) |data| {
            defer buffer.data = null;
            allocator.free(data);
        }
    }
}
pub const gl_msg_buffer_delete_t = struct {
    buffer: *buffer_t,

    pub fn handle(d: *const @This(), io: Io) anyerror!void {
        _ = io;
        if (d.buffer.gl_obj != GL.buffer_ref_t.none) {
            defer d.buffer.gl_obj = .none;
            GL.DeleteBuffers(1, @ptrCast(&d.buffer.gl_obj));
        }
        d.buffer.gl_size = 0;
    }
};

pub fn load(buffer: *buffer_t, app: *app_t, io: Io, offset: usize, src: []const u8) !void {
    try buffer.data_shape_lock.lockShared(io);
    defer buffer.data_shape_lock.unlockShared(io);
    if (buffer.data) |dst| {
        // Ensure 0 <= offset <= offset + src.len <= buffer.size
        if (offset > dst.len) return error.DataOutOfRange;
        if (src.len > dst.len - offset) return error.DataOutOfRange;

        // Copy data
        @memcpy(dst[offset..][0..src.len], src);

        // Upload data
        try app.gl_queue.putOne(io, .{ .buffer_load = .{
            .buffer = buffer,
            .offset = offset,
            .size = src.len,
            .realloc_ctr = buffer.data_realloc_ctr,
        } });
    } else {
        return error.Unallocated;
    }
}
pub const gl_msg_buffer_load_t = struct {
    buffer: *buffer_t,
    offset: usize,
    size: usize,
    realloc_ctr: u64,

    pub fn handle(d: *const @This(), io: Io) anyerror!void {
        {
            try d.buffer.data_shape_lock.lockShared(io);
            defer d.buffer.data_shape_lock.unlockShared(io);
            // If the expected data buffer has changed, ignore this command.
            if (d.realloc_ctr != d.buffer.data_realloc_ctr) {
                return;
            }
            if (d.buffer.data) |src| {
                // Use something unlikely to be in use
                GL.BindBuffer(.copy_write, d.buffer.gl_obj);
                defer GL.BindBuffer(.copy_write, .none);
                const slice: []const u8 = src[d.offset..][0..d.size];
                GL.BufferSubData(.copy_write, @intCast(d.offset), @intCast(slice.len), slice.ptr);
            } else {
                return error.Unallocated;
            }
        }
    }
};
