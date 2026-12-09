//! Storage and logic for a single session.

const std = @import("std");
const log = std.log.scoped(.session);
const Io = std.Io;

const kame = @import("kame");

//
// Variables
//
io: Io,
renderer_api: ?renderer_api_t = null,

//
// Interface
//
var app_data: @This() = undefined;
var app_interface: kame.supervised_app_t(.{
    .type_id = .session,
    .app_t = @This(),
    // TODO: Protocols!
    .msg_from_client_t = struct {},
    .msg_to_client_t = struct {},
}) = .{
    .app = &app_data,
    .vtable = &.{
        .app_init = app_init,
        .app_deinit = app_deinit,
        .app_tick = app_tick,
        .app_on_client_upsert = app_on_client_upsert,
    },
};

pub const renderer_api_t = struct {
    node_id: u16,
    tcp_port: u16,
    namespace_id: ?u16 = null,
    stream: ?Io.net.Stream = null,
    thread_recv: ?Io.Future(anyerror!void) = null,

    writer_buf: [2 + 0xFFFF]u8 = undefined,
    writer_obj: ?Io.net.Stream.Writer = null,
    writer: ?*Io.Writer = null,
};

pub fn main(init: std.process.Init) !u8 {
    return try app_interface.run(init);
}

fn app_init(app: *@This(), init: std.process.Init) !void {
    app.* = .{
        .io = init.io,
    };
}

fn app_deinit(app: *@This()) void {
    app.renderer_api_deinit();
}

fn renderer_api_deinit(app: *@This()) void {
    if (app.renderer_api) |*r| {
        defer app.renderer_api = null;
        // Close this so the thread knows to clean up
        if (r.stream) |*s| {
            s.close(app.io);
        }
        // Wait on the thread
        if (r.thread_recv) |*fut| {
            defer r.thread_recv = null;
            fut.cancel(app.io) catch |e| {
                if (e != error.EndOfStream and e != error.ReadFailed) {
                    log.err("error on renderer recv thread close: {}", .{e});
                }
            };
        }
        // Now that the thread is dead, we can delete the stream
        if (r.stream != null) {
            r.stream = null;
        }
        r.writer = null;
        r.writer_obj = null;
    }
}

fn app_on_client_upsert(app: *@This(), node_id: u16, tcp_server_port: u16, type_id: []const u8) anyerror!void {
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
                app.renderer_api_deinit();
            }
        }

        if (app.renderer_api == null) {
            app.renderer_api = .{
                .node_id = node_id,
                .tcp_port = tcp_server_port,
            };
            // Connect!
            app.renderer_api.?.stream = try (try Io.net.IpAddress.parse(
                "127.0.0.1",
                app.renderer_api.?.tcp_port,
            )).connect(app.io, .{
                .mode = .stream,
            });
            errdefer ({
                app.renderer_api.?.stream.?.close(app.io);
                app.renderer_api.?.stream = null;
            });
            app.renderer_api.?.writer_obj = app.renderer_api.?.stream.?.writer(
                app.io,
                &app.renderer_api.?.writer_buf,
            );
            errdefer app.renderer_api.?.writer_obj = null;
            app.renderer_api.?.writer = &app.renderer_api.?.writer_obj.?.interface;
            errdefer app.renderer_api.?.writer = null;
            app.renderer_api.?.thread_recv = try app.io.concurrent(
                task_renderer_recv,
                .{app},
            );

            // Request namespace ID
            try kame.write_msg_and_flush(app.renderer_api.?.writer.?, kame.msg_to_renderer_t, &.{
                .namespace_request = .{
                    .query_cookie = kame.random_cookie(app.io, u64),
                    .old_namespace_id = old_namespace_id,
                },
            });
        }
    }
}

fn task_renderer_recv(app: *@This()) anyerror!void {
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
    }
}

fn app_tick(app: *@This()) !?u8 {
    // TODO!
    try app.io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);
    return null;
}
