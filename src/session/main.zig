//! Storage and logic for a single session.

const std = @import("std");
const log = std.log.scoped(.session);
const Io = std.Io;

const kame = @import("kame");

const app_t = @This();

//
// Variables
//
io: Io,
sa: *app_interface_t,

renderer_api: ?renderer_api_t = null,
va_meshes: @TypeOf(base_va_meshes) = base_va_meshes,

ang_rot_z: f32 = 0.0,

//
// Test buffer data
//
// currently MUST be synced with the renderer!
// std140 layout required so it can be repurposed as a UBO
const va_meshes_t = extern struct {
    mat_model: [4][4]f32,
    offset: u32,
    offset_pad: [3]f32 = @splat(0.0),
    len: u32,
    len_pad: [3]f32 = @splat(0.0),
};
// std140 layout required so it can be repurposed as a UBO
const va_main_t = extern struct {
    v: [3]f32,
    vpad: [1]f32 = @splat(0.0),
    c: [3]f32,
    cpad: [1]f32 = @splat(0.0),
};
const base_va_buffers = result: {
    const src = [_](struct { main: []const va_main_t, index: []const i32, meshes: []const va_meshes_t }){
        // [0] Cube, single strip
        .{
            .main = &.{
                .{ .v = .{ -1.0, -1.0, -1.0 }, .c = .{ 1.0, 0.0, 0.0 } },
                .{ .v = .{ -1.0, 1.0, -1.0 }, .c = .{ 0.0, 0.0, 1.0 } },
                .{ .v = .{ 1.0, -1.0, -1.0 }, .c = .{ 0.0, 1.0, 0.0 } },
                .{ .v = .{ 1.0, 1.0, -1.0 }, .c = .{ 1.0, 0.0, 1.0 } },
                .{ .v = .{ -1.0, -1.0, 1.0 }, .c = .{ 0.7, 0.3, 0.3 } },
                .{ .v = .{ -1.0, 1.0, 1.0 }, .c = .{ 0.3, 0.3, 0.7 } },
                .{ .v = .{ 1.0, -1.0, 1.0 }, .c = .{ 0.3, 0.7, 0.3 } },
                .{ .v = .{ 1.0, 1.0, 1.0 }, .c = .{ 0.7, 0.3, 0.7 } },
            },
            .index = &.{
                //0, 2, 4, 6, 7, 2, 3, 0, 1, 4, 5, 7, 1, 3, -1, // first attempt, kinda ugly
                4, 6, 7, 2, 3, 1, 7, 5, 4, 1, 0, 2, 4, 6, -1, // this one's cyclic! and looks somewhat pretty?
            },
            .meshes = &.{
                // [0] Spinning cube
                .{
                    .mat_model = .{
                        .{ 1.0, 0.0, 0.0, 0.0 },
                        .{ 0.0, 1.0, 0.0, 0.0 },
                        .{ 0.0, 0.0, 1.0, 0.0 },
                        .{ 0.0, 0.0, 0.0, 1.0 },
                    },
                    .offset = 0 * @sizeOf(i32),
                    .len = (15) - 1,
                },
            },
        },
        // [15] Downward triangle
        .{
            .main = &.{
                .{ .v = .{ 1.0, 3.0, 0.0 }, .c = .{ 0.7, 0.7, 0.7 } },
                .{ .v = .{ -1.0, 3.0, 0.0 }, .c = .{ 0.7, 0.7, 0.7 } },
                .{ .v = .{ 0.0, 1.3, 0.0 }, .c = .{ 0.7, 0.7, 0.7 } },
                .{ .v = .{ 0.0, 3.0, -1.0 }, .c = .{ 0.6, 0.6, 0.6 } },
                .{ .v = .{ 0.0, 3.0, 1.0 }, .c = .{ 0.6, 0.6, 0.6 } },
                .{ .v = .{ 0.0, 1.3, 0.0 }, .c = .{ 0.6, 0.6, 0.6 } },
            },
            .index = &.{
                0, 1, 2, 0, -1, //
                3, 4, 5, 3, -1, //
            },
            .meshes = &.{
                // [1] Pointing arrow
                .{
                    .mat_model = .{
                        .{ 1.0, 0.0, 0.0, 0.0 },
                        .{ 0.0, 1.0, 0.0, 0.0 },
                        .{ 0.0, 0.0, 1.0, 0.0 },
                        .{ 0.0, 0.0, 0.0, 1.0 },
                    },
                    .offset = 0 * @sizeOf(i32),
                    .len = (2 * 5) - 1,
                },
            },
        },
        // [25]
    };

    // Compute buffer lengths
    var len_main: usize = 0;
    var len_index: usize = 0;
    var len_meshes: usize = 0;
    for (&src) |*s| {
        len_main += s.main.len;
        len_index += s.index.len;
        len_meshes += s.meshes.len;
    }
    // Build
    var out_main: [len_main]va_main_t = undefined;
    var out_index: [len_index]i32 = undefined;
    var out_meshes: [len_meshes]va_meshes_t = undefined;
    var out_mesh_group_ends: [src.len]u32 = undefined;
    var i_main: usize = 0;
    var i_index: usize = 0;
    var i_meshes: usize = 0;
    for (&out_mesh_group_ends, &src) |*end, *s| {
        // Vertex data is copied as-is
        @memcpy(out_main[i_main..][0..s.main.len], s.main);
        // Index data needs to be offset
        for (out_index[i_index..][0..s.index.len], s.index) |*vd, *vs| {
            vd.* = if (vs.* == -1) vs.* else (i_main + vs.*);
        }
        // Mesh data needs to be offset
        for (out_meshes[i_meshes..][0..s.meshes.len], s.meshes) |*vd, *vs| {
            vd.* = .{
                .mat_model = vs.mat_model,
                .offset = vs.offset + (i_index * @sizeOf(i32)),
                .len = vs.len,
            };
        }
        // Advance!
        i_main += s.main.len;
        i_index += s.index.len;
        i_meshes += s.meshes.len;
        // Store the end here
        end.* = i_meshes;
    }
    break :result .{ out_main, out_index, out_meshes, out_mesh_group_ends };
};
const va_main = base_va_buffers[0];
const va_index = base_va_buffers[1];
const base_va_meshes = base_va_buffers[2];
const mesh_group_ends = base_va_buffers[3];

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
        .io = init.io,
        .sa = sa,
    };
}

fn app_post_init(app: *app_t) !void {
    _ = app; // Announce ready once we connect
}

fn app_deinit(app: *app_t) void {
    if (app.renderer_api) |*cl| {
        defer app.renderer_api = null;
        cl.deinit(app.io);
    }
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
                    try app.init_renderer_data();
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

fn allocate_my_buffer(app: *app_t, buffer_id: u16, size: usize) !void {
    // Don't attempt to upload until we've initialised properly.
    const cl = &(app.renderer_api orelse return);
    const namespace_id = cl.d.namespace_id orelse return;

    // If this fails, just return and we'll handle the complaint later.
    // Otherwise we end up reporting an outright crash.
    cl.write_msg_and_flush(app.io, &.{
        .buffer_allocate = .{
            .buffer_id = buffer_id,
            .namespace_id = namespace_id,
            .size_bytes = @intCast(size),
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

fn init_renderer_data(app: *app_t) !void {
    try app.allocate_my_buffer(1, @sizeOf(@TypeOf(va_main[0])) * va_main.len);
    try app.allocate_my_buffer(2, @sizeOf(@TypeOf(va_index[0])) * va_index.len);
    try app.allocate_my_buffer(3, @sizeOf(@TypeOf(app.va_meshes[0])) * app.va_meshes.len);
    try app.upload_my_buffer(1, 0, std.mem.sliceAsBytes(&va_main));
    try app.upload_my_buffer(2, 0, std.mem.sliceAsBytes(&va_index));
    try app.upload_my_buffer(3, 0, std.mem.sliceAsBytes(&app.va_meshes));
}

fn app_tick(app: *app_t) !?u8 {
    // Update
    app.ang_rot_z = @mod(app.ang_rot_z + (3.141593 * 2.0 / 60.0 / 3.0), 3.141593 * 2.0);
    {
        // currently doing a Y axis rotation for testing
        for (&app.va_meshes, 0..) |*mesh, idx| {
            const ang = if (idx % 2 == 0) app.ang_rot_z else -app.ang_rot_z;
            const sz = @sin(ang);
            const cz = @cos(ang);
            mesh.mat_model[2][2] = cz;
            mesh.mat_model[0][2] = -sz;
            mesh.mat_model[2][0] = sz;
            mesh.mat_model[0][0] = cz;
        }
        app.va_meshes[1].mat_model[3][1] = (0.5 + 0.5 * @sin(app.ang_rot_z * 2.0)) * 0.5;
    }
    try app.upload_my_buffer(3, 0, std.mem.sliceAsBytes(&app.va_meshes));

    // Keep going!
    try app.io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);

    return null;
}
