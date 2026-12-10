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
va_meshes: [2]va_meshes_t = .{
    // Spinning cube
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

    // Pointing arrow
    .{
        .mat_model = .{
            .{ 1.0, 0.0, 0.0, 0.0 },
            .{ 0.0, 1.0, 0.0, 0.0 },
            .{ 0.0, 0.0, 1.0, 0.0 },
            .{ 0.0, 0.0, 0.0, 1.0 },
        },
        .offset = 15 * @sizeOf(i32),
        .len = (2 * 5) - 1,
    },
},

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
const va_main = [_]va_main_t{
    .{ .v = .{ -1.0, -1.0, -1.0 }, .c = .{ 1.0, 0.0, 0.0 } },
    .{ .v = .{ -1.0, 1.0, -1.0 }, .c = .{ 0.0, 0.0, 1.0 } },
    .{ .v = .{ 1.0, -1.0, -1.0 }, .c = .{ 0.0, 1.0, 0.0 } },
    .{ .v = .{ 1.0, 1.0, -1.0 }, .c = .{ 1.0, 0.0, 1.0 } },
    .{ .v = .{ -1.0, -1.0, 1.0 }, .c = .{ 0.7, 0.3, 0.3 } },
    .{ .v = .{ -1.0, 1.0, 1.0 }, .c = .{ 0.3, 0.3, 0.7 } },
    .{ .v = .{ 1.0, -1.0, 1.0 }, .c = .{ 0.3, 0.7, 0.3 } },
    .{ .v = .{ 1.0, 1.0, 1.0 }, .c = .{ 0.7, 0.3, 0.7 } },

    .{ .v = .{ 1.0, 3.0, 0.0 }, .c = .{ 0.7, 0.7, 0.7 } },
    .{ .v = .{ -1.0, 3.0, 0.0 }, .c = .{ 0.7, 0.7, 0.7 } },
    .{ .v = .{ 0.0, 1.3, 0.0 }, .c = .{ 0.7, 0.7, 0.7 } },
    .{ .v = .{ 0.0, 3.0, -1.0 }, .c = .{ 0.6, 0.6, 0.6 } },
    .{ .v = .{ 0.0, 3.0, 1.0 }, .c = .{ 0.6, 0.6, 0.6 } },
    .{ .v = .{ 0.0, 1.3, 0.0 }, .c = .{ 0.6, 0.6, 0.6 } },
};
const va_index = [_]i32{
    // [0] Cube, single strip
    //0, 2, 4, 6, 7, 2, 3, 0, 1, 4, 5, 7, 1, 3, -1, // first attempt, kinda ugly
    4, 6, 7, 2, 3, 1, 7, 5, 4, 1, 0, 2, 4, 6, -1, // this one's cyclic! and looks somewhat pretty?

    // [15] Downward triangle
    8, 9, 10, 8, -1, //
    11, 12, 13, 11, -1, //
    // [25]
};
comptime {
    if (va_index.len != 25) {
        @compileLog(va_index.len);
        @compileError("unexpected va_index size!");
    }
}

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

pub const renderer_api_t = struct {
    pub const options = struct {
        pub const msg_from_client_t = kame.msg_to_renderer_t;
        pub const msg_to_client_t = kame.msg_from_renderer_t;
    };
    node_id: u16,
    tcp_port: u16,
    namespace_id: ?u16 = null,
    namespace_request_cookie: ?u64 = null,
    stream: ?Io.net.Stream = null,
    thread_recv: ?Io.Future(anyerror!void) = null,

    writer_buf: [2 + 0xFFFF]u8 = undefined,
    writer_obj: ?Io.net.Stream.Writer = null,
    writer: ?*Io.Writer = null,

    pub fn init(cl: *renderer_api_t, io: Io) !void {
        // Connect!
        cl.stream = try (try Io.net.IpAddress.parse(
            "127.0.0.1",
            cl.tcp_port,
        )).connect(io, .{
            .mode = .stream,
        });
        errdefer ({
            cl.stream.?.close(io);
            cl.stream = null;
        });
        cl.writer_obj = cl.stream.?.writer(io, &cl.writer_buf);
        errdefer cl.writer_obj = null;
        cl.writer = &cl.writer_obj.?.interface;
        errdefer cl.writer = null;
    }

    pub fn deinit(cl: *renderer_api_t, io: Io) void {
        // Close this so the thread knows to clean up
        if (cl.stream) |*s| {
            s.close(io);
        }
        // Wait on the thread
        if (cl.thread_recv) |*fut| {
            defer cl.thread_recv = null;
            fut.cancel(io) catch |e| {
                if (e != error.EndOfStream and e != error.ReadFailed) {
                    log.err("error on client recv thread close: {}", .{e});
                }
            };
        }
        // Now that the thread is dead, we can delete the stream
        if (cl.stream != null) {
            cl.stream = null;
        }
        cl.writer = null;
        cl.writer_obj = null;
    }

    pub fn write_msg_and_flush(cl: *renderer_api_t, msg: *const options.msg_from_client_t) !void {
        try kame.write_msg_and_flush(cl.writer.?, options.msg_from_client_t, msg);
    }
};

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
    // TODO FIXME THERE IS A RACE CONDITION WHERE THE WRITER OR SOMETHING CAN GET CLOBBERED ON CHANGEOVER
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
        if (app.renderer_api) |*r| {
            if (node_id == r.node_id and r.tcp_port != tcp_server_port) {
                defer app.renderer_api = null;
                log.info("connecting to new node", .{});
                old_namespace_id = r.namespace_id orelse 0;
                // TODO: Do an elegant reroute for this
                // TODO: Wait on the receiver thread we eventually end up with
                r.deinit(app.io);
            }
        }

        if (app.renderer_api == null) {
            app.renderer_api = .{
                .node_id = node_id,
                .tcp_port = tcp_server_port,
            };
            try app.renderer_api.?.init(app.io);
            app.renderer_api.?.thread_recv = try app.io.concurrent(
                task_renderer_recv,
                .{app},
            );

            // Request namespace ID
            app.renderer_api.?.namespace_request_cookie = kame.random_cookie(app.io, u64);
            try app.renderer_api.?.write_msg_and_flush(&.{
                .namespace_request = .{
                    .query_cookie = app.renderer_api.?.namespace_request_cookie.?,
                    .old_namespace_id = old_namespace_id,
                },
            });
        }
    }
}

fn renderer_client_on_msg(app: *app_t, msg: *const kame.msg_from_renderer_t) anyerror!void {
    switch (msg.*) {
        .namespace_request_result => |nres| {
            if (app.renderer_api.?.namespace_request_cookie) |expected_cookie| {
                if (nres.query_cookie != expected_cookie) {
                    log.err("got namespace_request_result with incorrect cookie", .{});
                    return error.ProtocolViolation;
                }
                if (app.renderer_api.?.namespace_id) |expected_namespace| {
                    // Handle any duplicates
                    if (nres.namespace_id != expected_namespace) {
                        log.err("got duplicate namespace_request_result with different namespace", .{});
                        return error.ProtocolViolation;
                    }
                } else {
                    // Initialise everything!
                    app.renderer_api.?.namespace_id = nres.namespace_id;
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

fn task_renderer_recv(app: *app_t) anyerror!void {
    log.info("renderer recv thread started", .{});
    defer log.info("renderer recv thread stopped", .{});
    var proto_recv_buf: [2 + 0xFFFF]u8 = undefined;
    var proto_reader_obj = app.renderer_api.?.stream.?.reader(app.io, &proto_recv_buf);
    const proto_reader = &proto_reader_obj.interface;
    while (true) {
        const sz = try proto_reader.takeInt(u16, .little);
        const rawmsg = try proto_reader.peek(sz);
        defer proto_reader.discardAll(rawmsg.len) catch unreachable;
        var msg_reader = Io.Reader.fixed(rawmsg);
        var msg: kame.msg_from_renderer_t = undefined;
        try kame.read_any(&msg_reader, @TypeOf(msg), true, &msg);
        log.debug("renderer msg: {any}", .{msg});
        try app.renderer_client_on_msg(&msg);
    }
}

fn allocate_my_buffer(app: *app_t, buffer_id: u16, size: usize) !void {
    // Don't attempt to upload until we've initialised properly.
    const r = app.renderer_api orelse return;
    const namespace_id = r.namespace_id orelse return;

    // If this fails, just return and we'll handle the complaint later.
    // Otherwise we end up reporting an outright crash.
    app.renderer_api.?.write_msg_and_flush(&.{
        .buffer_allocate = .{
            .buffer_id = buffer_id,
            .namespace_id = namespace_id,
            .size_bytes = @intCast(size),
        },
    }) catch return;
}

fn upload_my_buffer(app: *app_t, buffer_id: u16, offset: usize, src: []const u8) !void {
    // Don't attempt to upload until we've initialised properly.
    const r = app.renderer_api orelse return;
    const namespace_id = r.namespace_id orelse return;

    var i: usize = 0;
    while (i < src.len) {
        // For simplicity, assume 32 KB chunks. TODO: Actually calculate the limit properly!
        const len = @min(src.len - i, 32 * 1024);
        // If this fails, just return and we'll handle the complaint later.
        app.renderer_api.?.write_msg_and_flush(&.{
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
