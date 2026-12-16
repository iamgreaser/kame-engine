//! Storage and logic for a single session.

const std = @import("std");
const log = std.log.scoped(.session);
const Io = std.Io;

const kame = @import("kame");

const vec2f32 = kame.linalg.vec2f32;
const vec3f32 = kame.linalg.vec3f32;
const vec4f32 = kame.linalg.vec4f32;
const mat4f32 = kame.linalg.mat4f32;

const app_t = @This();

//
// Variables
//
allocator: std.mem.Allocator,
io: Io,
sa: *app_interface_t,

renderer_api: ?renderer_api_t = null,
va_vertex: va_ref_t(va_main_t) = .init(1),
va_index: va_ref_t(va_index_t) = .init(2),
va_meshes: va_ref_t(va_meshes_t) = .init(3),

//
// Vertex array (VA) reference type
//
const dirty_range_t = struct {
    pub const init: dirty_range_t = .{};
    first: usize = 0,
    len: usize = 0,

    pub fn clear(dirty: *dirty_range_t) void {
        dirty.* = .{};
    }

    pub fn add(dirty: *dirty_range_t, first: usize, len: usize) void {
        // Empty spans should not affect us
        if (len < 1) return;

        if (dirty.len == 0) {
            // If this is empty, adopt this span as the full range
            dirty.first = first;
            dirty.len = len;
        } else {
            // Otherwise, we need to merge
            // Left-side merge
            if (first < dirty.first) {
                dirty.len += dirty.first - first;
                dirty.first = first;
            }
            // Right-side merge
            if (first + len > dirty.first + dirty.len) {
                dirty.len = (first + len) - dirty.first;
            }
        }
    }
};

fn va_ref_t(comptime T: type) type {
    return struct {
        const Self = @This();
        //
        buffer_id: u16,
        //
        al: std.ArrayList(T) = .empty,
        dirty_range: dirty_range_t = .init,
        old_length: usize = 0,
        //
        pub fn init(buffer_id: u16) Self {
            return .{
                .buffer_id = buffer_id,
            };
        }

        pub fn flush(va: *Self, app: *app_t) !void {
            // Update length
            if (va.old_length != va.al.items.len) {
                if (va.al.items.len != 0) {
                    // TODO: Allow for a buffer larger than our data
                    if (!try app.allocate_my_buffer(va.buffer_id, @sizeOf(T) * va.al.items.len)) {
                        return; // Try again once we can update this.
                    }
                    try app.upload_my_buffer(va.buffer_id, 0, std.mem.sliceAsBytes(va.al.items));
                } else {
                    try app.delete_my_buffer(va.buffer_id);
                }
                va.old_length = va.al.items.len;
                va.dirty_range.clear();
                return;
            } else {
                // Update data
                if (va.dirty_range.len >= 1) {
                    try app.upload_my_buffer(
                        1,
                        va.dirty_range.first,
                        std.mem.sliceAsBytes(va.al.items[va.dirty_range.first..][0..va.dirty_range.len]),
                    );
                    va.dirty_range.clear();
                }
            }
        }

        pub fn mark_fully_dirty(va: *Self) void {
            // Set length to 0
            va.old_length = 0;
        }
    };
}

//
// Vertex array (VA) types
//
// std140 layout required so it can be repurposed as a UBO
const va_meshes_t = extern struct {
    mat_model: mat4f32,
    offset: u32,
    offset_pad: [3]f32 = @splat(0.0),
    len: u32,
    len_pad: [3]f32 = @splat(0.0),
};
// std140 layout required so it can be repurposed as a UBO (what I'm saying is, this needs to be a 32-bit integer)
const va_index_t = i32;
// std140 layout required so it can be repurposed as a UBO
const va_main_t = extern struct {
    v: vec3f32,
    vpad: [1]f32 = @splat(0.0),
    c: vec3f32,
    cpad: [1]f32 = @splat(0.0),
};

//
// Interface
//
var app_data: app_t = undefined;
const app_interface_t = kame.supervised_app_t(.{
    .type_id = .session,
    .app_t = app_t,
    // TODO: Protocols!
    .msg_from_client_t = struct {},
    .msg_to_client_t = struct {},
});
var app_interface: app_interface_t = .{
    .app = &app_data,
    .vtable = &.{
        .app_init = app_init,
        .app_post_init = app_post_init,
        .app_deinit = app_deinit,
        .app_tick = app_tick,
        .app_on_client_upsert = app_on_client_upsert,
    },
};

pub const renderer_data_t = struct {
    node_id: u16,
    namespace_id: ?u16 = null,
    namespace_request_cookie: ?u64 = null,
};
pub const renderer_api_t = kame.client_t(.{
    .type_id = .session_to_renderer,
    .app_t = app_t,
    .data_t = renderer_data_t,
    .msg_from_client_t = kame.msg_to_renderer_t,
    .msg_to_client_t = kame.msg_from_renderer_t,
});

pub fn main(init: std.process.Init) !u8 {
    return try app_interface.run(init);
}

fn app_init(app: *app_t, sa: *app_interface_t, init: std.process.Init) !void {
    app.* = .{
        .allocator = init.gpa,
        .io = init.io,
        .sa = sa,
    };
}

pub fn add_cube(app: *app_t, size: vec3f32, color: vec3f32, mat_model: mat4f32) !void {
    const b = size.mul(0.5);
    const a = b.neg();
    const c0 = color.mul(1.0);
    const c1 = color.mul(0.8);
    const c2 = color.mul(0.6);
    const c3 = color.mul(0.5);
    const c4 = color.mul(0.4);
    const xa: f32 = a.a[0];
    const ya: f32 = a.a[1];
    const za: f32 = a.a[2];
    const xb: f32 = b.a[0];
    const yb: f32 = b.a[1];
    const zb: f32 = b.a[2];
    // Arrange these based on texcoords: BL, BR, TL, TR
    // +Y,-Y are tilted 90 degrees from +Z (frontmost face)
    // +Z,-X,-Z,+X rotates around Y axis
    const vertices = [_]va_main_t{
        // +Y
        .{ .v = .v3(xa, yb, zb), .c = c0 },
        .{ .v = .v3(xb, yb, zb), .c = c0 },
        .{ .v = .v3(xa, yb, za), .c = c0 },
        .{ .v = .v3(xb, yb, za), .c = c0 },
        // -Y
        .{ .v = .v3(xa, ya, za), .c = c4 },
        .{ .v = .v3(xb, ya, za), .c = c4 },
        .{ .v = .v3(xa, ya, zb), .c = c4 },
        .{ .v = .v3(xb, ya, zb), .c = c4 },
        // +Z
        .{ .v = .v3(xa, ya, zb), .c = c1 },
        .{ .v = .v3(xb, ya, zb), .c = c1 },
        .{ .v = .v3(xa, yb, zb), .c = c1 },
        .{ .v = .v3(xb, yb, zb), .c = c1 },
        // -X
        .{ .v = .v3(xa, ya, za), .c = c2 },
        .{ .v = .v3(xa, ya, zb), .c = c2 },
        .{ .v = .v3(xa, yb, za), .c = c2 },
        .{ .v = .v3(xa, yb, zb), .c = c2 },
        // -Z
        .{ .v = .v3(xb, ya, za), .c = c3 },
        .{ .v = .v3(xa, ya, za), .c = c3 },
        .{ .v = .v3(xb, yb, za), .c = c3 },
        .{ .v = .v3(xa, yb, za), .c = c3 },
        // +X
        .{ .v = .v3(xb, ya, zb), .c = c2 },
        .{ .v = .v3(xb, ya, za), .c = c2 },
        .{ .v = .v3(xb, yb, zb), .c = c2 },
        .{ .v = .v3(xb, yb, za), .c = c2 },
    };
    // Allocate stuff
    const vertex_offs: i32 = @intCast(app.va_vertex.al.items.len);
    const index_offs: u32 = @intCast(app.va_index.al.items.len * @sizeOf(@TypeOf(app.va_index.al.items[0])));
    try app.va_vertex.al.appendSlice(app.allocator, &vertices);
    var indices: [((4 + 1) * @divExact(vertices.len, 4)) - 1]i32 = undefined;
    for (&indices, 0..) |*d, i| {
        const quad_idx: i32 = @intCast(@divFloor(i, 5));
        const vi: i32 = @intCast(@mod(i, 5));
        d.* = if (vi < 4) vertex_offs + (quad_idx * 4) + vi else -1;
    }
    try app.va_index.al.appendSlice(app.allocator, &indices);
    try app.va_meshes.al.append(app.allocator, .{
        .mat_model = mat_model,
        .offset = index_offs,
        .len = indices.len,
    });
}
test add_cube {
    var app: app_t = .{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .sa = undefined,
    };
    defer app.app_deinit();
    // Add 2 basic cubes
    try std.testing.expectEqual(0, app.va_meshes.al.items.len);
    try app.add_cube(.v3(2.0, 2.0, 2.0), .v3(0.9, 0.9, 0.9), mat4f32.identity.translate(.v3(0.0, 0.0, 0.0)).rotate(3.141593 / 4.0, .x));
    try app.add_cube(.v3(2.0, 2.0, 2.0), .v3(0.9, 0.9, 0.9), mat4f32.identity.translate(.v3(0.0, 3.0, -3.0)).rotate(3.141593 / 4.0, .y));
    try std.testing.expectEqual(2, app.va_meshes.al.items.len);
    // Check the faces
    for (app.va_meshes.al.items) |*mesh| {
        const L = app.va_index.al.items[@divExact(mesh.offset, @sizeOf(@TypeOf(app.va_index.al.items[0])))..][0..mesh.len];
        var flip: bool = false;
        for (L[0 .. L.len - 2], L[1 .. L.len - 1], L[2..]) |ai, bci, cbi| {
            // Ensure this isn't a primitive restart
            if (ai == -1 or bci == -1 or cbi == -1) {
                // If it is, we need to reset the flip flag.
                flip = false;
                continue;
            }
            // Swap b,c for every second triangle
            const bi = if (flip) bci else cbi;
            const ci = if (flip) cbi else bci;
            flip = !flip;
            // Fetch vertices
            const a = app.va_vertex.al.items[@intCast(ai)].v;
            const b = app.va_vertex.al.items[@intCast(bi)].v;
            const c = app.va_vertex.al.items[@intCast(ci)].v;
            // Compute cross product
            const v0 = b.sub(a);
            const v1 = c.sub(a);
            const cp = v1.cross(v0);
            // Ensure this is facing away from the cube centre
            const dp = cp.dot(a);
            errdefer std.testing.failPrint("cross {any} {any} {any} must be > 0\n", .{ a, cp, dp });
            try std.testing.expect(dp > 0);
        }
    }
}

fn app_post_init(app: *app_t) !void {
    // Set up our vertex arrays
    // Floor
    try app.add_cube(
        .v3(100.0, 0.5, 100.0),
        .v3(0.5, 0.5, 0.5),
        mat4f32.identity.translate(.v3(0.0, -0.5 / 2.0, 0.0)),
    );
    // Test cubes
    try app.add_cube(
        .v3(2.0, 2.0, 2.0),
        .v3(0.9, 0.9, 0.9),
        mat4f32.identity.translate(.v3(1.0, 1.0, -5.0)).rotate(3.141593 / 4.0, .y),
    );
    try app.add_cube(
        .v3(2.0, 2.0, 2.0),
        .v3(0.6, 0.3, 0.9),
        mat4f32.identity.translate(.v3(3.0, 4.0, -8.0)).rotate(3.141593 / 4.0, .y),
    );

    // Hey look, stairs!
    for (0..(20 - 1)) |i| {
        const fi: f32 = @floatFromInt(i);
        const pitch: f32 = 0.5;
        const height: f32 = 0.25 * (fi + 1);
        try app.add_cube(
            .v3(pitch, height, 4.0),
            .v3(0.6, 0.4, 0.2),
            mat4f32.identity.translate(.v3(6.0 - (fi * pitch), height / 2.0, -12.0)),
        );
    }
}

fn app_deinit(app: *app_t) void {
    if (app.renderer_api) |*cl| {
        defer app.renderer_api = null;
        cl.deinit(app.io);
    }
    app.va_meshes.al.clearAndFree(app.allocator);
    app.va_index.al.clearAndFree(app.allocator);
    app.va_vertex.al.clearAndFree(app.allocator);
}

fn app_on_client_upsert(app: *app_t, node_id: u16, tcp_server_port: u16, type_id: []const u8) anyerror!void {
    log.debug("upsert {d} {d} \"{s}\"", .{ node_id, tcp_server_port, type_id });
    if (std.mem.eql(u8, type_id, "renderer")) {
        log.info("found renderer at node ID {d}, TCP port {d}", .{ node_id, tcp_server_port });
        // TODO: Move this to the main library
        var old_namespace_id: u16 = 0;
        if (app.renderer_api) |*cl| {
            if (node_id == cl.d.node_id and cl.tcp_port != tcp_server_port) {
                defer app.renderer_api = null;
                log.info("connecting to new node", .{});
                old_namespace_id = cl.d.namespace_id orelse 0;
                // TODO: Do an elegant reroute for this
                // TODO: Wait on the receiver thread we eventually end up with
                cl.deinit(app.io);
            }
        }

        if (app.renderer_api == null) {
            app.renderer_api = .{
                .app = app,
                .vtable = .{
                    .on_recv_msg = renderer_client_on_recv_msg,
                },
                .d = .{
                    .node_id = node_id,
                },
                .tcp_port = tcp_server_port,
            };
            app.renderer_api.?.init(app.io) catch |e| switch (e) {
                error.ConnectionRefused => {
                    log.warn("failed to connect to renderer, waiting for update from supervisor", .{});
                    defer app.renderer_api = null;
                    app.renderer_api.?.deinit(app.io);
                    return;
                },
                else => |maybe_ct_e| {
                    log.err("error in renderer server connect: {}", .{maybe_ct_e});
                    return maybe_ct_e;
                },
            };
            errdefer ({
                if (app.renderer_api) |*cl| {
                    defer app.renderer_api = null;
                    cl.deinit(app.io);
                }
            });

            // Request namespace ID
            app.renderer_api.?.d.namespace_request_cookie = kame.random_cookie(app.io, u64);
            try app.renderer_api.?.write_msg_and_flush(app.io, &.{
                .namespace_request = .{
                    .query_cookie = app.renderer_api.?.d.namespace_request_cookie.?,
                    .old_namespace_id = old_namespace_id,
                },
            });
        }
    }
}

fn renderer_client_on_recv_msg(app: *app_t, cl: *renderer_api_t, msg: *const kame.msg_from_renderer_t) anyerror!void {
    switch (msg.*) {
        .namespace_request_result => |nres| {
            if (cl.d.namespace_request_cookie) |expected_cookie| {
                if (nres.query_cookie != expected_cookie) {
                    log.err("got namespace_request_result with incorrect cookie", .{});
                    return error.ProtocolViolation;
                }
                if (cl.d.namespace_id) |expected_namespace| {
                    // Handle any duplicates
                    if (nres.namespace_id != expected_namespace) {
                        log.err("got duplicate namespace_request_result with different namespace", .{});
                        return error.ProtocolViolation;
                    }
                } else {
                    // Initialise everything!
                    cl.d.namespace_id = nres.namespace_id;
                    try app.send_all_renderer_data();
                    // Announce ready!
                    try app.sa.announce_ready();
                }
            } else {
                log.err("got unexpected namespace_request_result", .{});
                return error.ProtocolViolation;
            }
        },
    }
}

fn allocate_my_buffer(app: *app_t, buffer_id: u16, size: usize) !bool {
    // Don't attempt to upload until we've initialised properly.
    const cl = &(app.renderer_api orelse return false);
    const namespace_id = cl.d.namespace_id orelse return false;

    log.debug("allocate {d} = {d}", .{ buffer_id, size });

    // If this fails, just return and we'll handle the complaint later.
    // Otherwise we end up reporting an outright crash.
    cl.write_msg_and_flush(app.io, &.{
        .buffer_allocate = .{
            .buffer_id = buffer_id,
            .namespace_id = namespace_id,
            .size_bytes = @intCast(size),
        },
    }) catch return false;
    return true;
}

fn delete_my_buffer(app: *app_t, buffer_id: u16) !void {
    // Don't attempt to upload until we've initialised properly.
    const cl = &(app.renderer_api orelse return);
    const namespace_id = cl.d.namespace_id orelse return;

    // If this fails, just return and we'll handle the complaint later.
    cl.write_msg_and_flush(app.io, &.{
        .buffer_delete = .{
            .buffer_id = buffer_id,
            .namespace_id = namespace_id,
        },
    }) catch return;
}

fn upload_my_buffer(app: *app_t, buffer_id: u16, offset: usize, src: []const u8) !void {
    // Don't attempt to upload until we've initialised properly.
    const cl = &(app.renderer_api orelse return);
    const namespace_id = cl.d.namespace_id orelse return;

    var i: usize = 0;
    while (i < src.len) {
        // For simplicity, assume 32 KB chunks. TODO: Actually calculate the limit properly!
        const len = @min(src.len - i, 32 * 1024);
        // If this fails, just return and we'll handle the complaint later.
        cl.write_msg_and_flush(app.io, &.{
            .buffer_load = .{
                .buffer_id = buffer_id,
                .namespace_id = namespace_id,
                .offset_bytes = @intCast(offset + i),
                .data = src[i..][0..len],
            },
        }) catch return;
        i += len;
    }
}

fn send_all_renderer_data(app: *app_t) !void {
    app.va_vertex.mark_fully_dirty();
    app.va_index.mark_fully_dirty();
    app.va_meshes.mark_fully_dirty();
    try app.flush_renderer_data();
}

fn flush_renderer_data(app: *app_t) !void {
    try app.va_vertex.flush(app);
    try app.va_index.flush(app);
    try app.va_meshes.flush(app);
}

fn app_tick(app: *app_t) !?u8 {
    // Flush everything
    try app.flush_renderer_data();

    // Keep going!
    try app.io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);

    return null;
}
