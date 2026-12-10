//! Common code for clients connecting to servers.

const std = @import("std");
const Io = std.Io;

const kame = @import("root.zig");

pub const client_options_t = struct {
    type_id: @EnumLiteral(),
    app_t: type,
    data_t: type,
    msg_from_client_t: type,
    msg_to_client_t: type,
};
pub fn client_t(comptime options: client_options_t) type {
    return struct {
        const Self = @This();
        pub const cl_log = std.log.scoped(options.type_id);
        pub const vtable_t = struct {
            on_recv_msg: *const fn (app: *options.app_t, cl: *Self, msg: *const options.msg_to_client_t) anyerror!void,
        };
        app: *options.app_t,
        vtable: vtable_t,
        d: options.data_t,
        tcp_port: u16,
        stream: ?Io.net.Stream = null,
        thread_recv: ?Io.Future(anyerror!void) = null,

        writer_buf: [2 + 0xFFFF]u8 = undefined,
        writer_obj: ?Io.net.Stream.Writer = null,
        writer: ?*Io.Writer = null,
        writer_lock: Io.Mutex = .init,

        pub fn init(cl: *Self, io: Io) !void {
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

            cl.thread_recv = try io.concurrent(
                task_recv,
                .{ cl, io },
            );
            errdefer cl.thread_recv.cancel(io);
        }

        pub fn deinit(cl: *Self, io: Io) void {
            // Close this so the thread knows to clean up
            if (cl.stream) |*s| {
                s.close(io);
            }
            // Wait on the thread
            if (cl.thread_recv) |*fut| {
                defer cl.thread_recv = null;
                fut.cancel(io) catch |e| {
                    if (e != error.EndOfStream and e != error.ReadFailed) {
                        cl_log.err("error on client recv thread close: {}", .{e});
                    }
                };
            }
            {
                cl.writer_lock.lockUncancelable(io);
                defer cl.writer_lock.unlock(io);
                // Now that the thread is dead, we can delete the stream
                if (cl.stream != null) {
                    cl.stream = null;
                }
                cl.writer = null;
                cl.writer_obj = null;
            }
        }

        pub fn write_msg_and_flush(cl: *Self, io: Io, msg: *const options.msg_from_client_t) !void {
            try cl.writer_lock.lock(io);
            defer cl.writer_lock.unlock(io);
            try kame.write_msg_and_flush(cl.writer.?, options.msg_from_client_t, msg);
        }

        fn task_recv(cl: *Self, io: Io) anyerror!void {
            cl_log.info("client recv thread started", .{});
            defer cl_log.info("client recv thread stopped", .{});
            var proto_recv_buf: [2 + 0xFFFF]u8 = undefined;
            var proto_reader_obj = cl.stream.?.reader(io, &proto_recv_buf);
            const proto_reader = &proto_reader_obj.interface;
            while (true) {
                const sz = try proto_reader.takeInt(u16, .little);
                const rawmsg = try proto_reader.peek(sz);
                defer proto_reader.discardAll(rawmsg.len) catch unreachable;
                var msg_reader = Io.Reader.fixed(rawmsg);
                var msg: kame.msg_from_renderer_t = undefined;
                try kame.read_any(&msg_reader, @TypeOf(msg), true, &msg);
                cl_log.debug("client msg: {any}", .{msg});
                try cl.vtable.on_recv_msg(cl.app, cl, &msg);
            }
        }
    };
}
