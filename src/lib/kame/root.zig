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

//
// Application
//
pub const supervised_app_options_t = struct {
    type_id: @EnumLiteral(),
    app_t: type,
    msg_from_client_t: type,
    msg_to_client_t: type,
};
pub fn supervised_app_t(comptime options: supervised_app_options_t) type {
    return struct {
        pub const app_log = std.log.scoped(options.type_id);
        pub const vtable_t = struct {
            app_init: *const fn (app: *options.app_t, init: std.process.Init) anyerror!void,
            app_deinit: *const fn (app: *options.app_t) void,
            app_tick: *const fn (app: *options.app_t) anyerror!?u8,
            app_on_client_upsert: ?*const fn (app: *options.app_t, node_id: u16, tcp_server_port: u16, type_id: []const u8) anyerror!void = null,
            app_on_client_delete: ?*const fn (app: *options.app_t, node_id: u16) anyerror!void = null,
            app_on_msg_from_client: ?*const fn (app: *options.app_t, client: *client_t, msg: *const options.msg_from_client_t) anyerror!void = null,
        };
        const Self = @This();
        app: *options.app_t,
        vtable: *const vtable_t,
        stdin_dead: std.atomic.Value(bool) = .init(false),
        allocator: std.mem.Allocator = undefined, // will be filled in in .run()

        event_bus_queue_backing: [32]event_t = undefined,
        event_bus_queue: Io.Queue(event_t) = undefined, // will be filled in in run()

        server: ?Io.net.Server = null,
        client_next_id: u64 = 1,
        clients_array_mutex: Io.Mutex = .init,
        clients: std.ArrayList(*client_t) = .empty,
        node_id: ?u16 = null,

        const event_t = union(enum) {
            server_thread_dead: void,
            client_stopped: *client_t,
        };

        pub const client_t = struct {
            id: u64,
            stream: Io.net.Stream,
            thread: ?Io.Future(anyerror!void),
            writer_obj: Io.net.Stream.Writer,
            writer: *Io.Writer,
            writer_buf: [2 + 0xFFFF]u8 = undefined,
        };

        pub fn run(sa: *Self, init_data: std.process.Init) !u8 {
            const io = init_data.io;

            app_log.info("Child process starting", .{});
            defer app_log.info("Child process stopped.", .{});

            // Set some fields before we start
            sa.allocator = init_data.gpa;

            try sa.vtable.app_init(sa.app, init_data);
            defer sa.vtable.app_deinit(sa.app);

            // Set up event bus
            sa.event_bus_queue = .init(&sa.event_bus_queue_backing);
            defer sa.event_bus_queue.close(io);
            var event_bus_thread = try io.concurrent(
                task_event_bus,
                .{ sa, io },
            );
            defer event_bus_thread.cancel(io);

            // Set up server port and allocator
            sa.server = try (try Io.net.IpAddress.parse("127.0.0.1", 0)).listen(io, .{});
            defer if (sa.server) |*server| {
                defer sa.server = null;
                server.deinit(io);
            };
            var server_accept_thread = try io.concurrent(
                task_server_accept,
                .{ sa, &sa.server.?, io },
            );
            defer server_accept_thread.cancel(io) catch |e| {
                app_log.err("error reported from server thread: {}", .{e});
            };

            app_log.info("Child process announcing ready", .{});

            const stdout_file = Io.File.stdout();
            var stdout_writer_buf: [2 + 0xFFFF]u8 = undefined;
            var stdout_writer_obj = stdout_file.writerStreaming(io, &stdout_writer_buf);
            const stdout_writer = &stdout_writer_obj.interface;

            // Announce ready!
            try write_msg_and_flush(stdout_writer, msg_to_supervisor_t, &.{
                .ready = .{
                    .tcp_server_port = sa.server.?.socket.address.getPort(),
                    .type_id = @tagName(options.type_id),
                },
            });

            app_log.info("Child process ready", .{});

            var stdin_fut = try io.concurrent(task_stdin, .{ sa, io });
            defer _ = stdin_fut.cancel(io) catch |e| {
                if (e != error.ReadFailed and e != error.EndOfStream) {
                    app_log.err("error reported from stdin thread: {}", .{e});
                }
            };
            while (!sa.stdin_dead.load(.acquire)) {
                if (try sa.vtable.app_tick(sa.app)) |return_code| {
                    return return_code;
                }
            }

            return 0;
        }

        fn task_event_bus(sa: *Self, io: Io) void {
            while (true) {
                const ev = sa.event_bus_queue.getOne(io) catch return;
                switch (ev) {
                    inline else => |_, ct_tag| app_log.debug("ev bus msg {}", .{ct_tag}),
                }

                switch (ev) {
                    // If there's no server thread... stop the event bus here.
                    .server_thread_dead => return,

                    // Clients need cleaning up.
                    .client_stopped => |client| {
                        // Remove it from the clients list.
                        lock_scope: {
                            sa.clients_array_mutex.lock(io) catch break :lock_scope;
                            defer sa.clients_array_mutex.unlock(io);

                            var di: usize = 0;
                            for (sa.clients.items) |cl| {
                                if (cl.id != client.id) {
                                    sa.clients.items[di] = cl;
                                    di += 1;
                                }
                            }
                            app_log.debug("reap list {d} -> {d}", .{ sa.clients.items.len, di });
                            sa.clients.shrinkRetainingCapacity(di);
                        }

                        // Reap it.
                        if (client.thread) |*fut| {
                            defer client.thread = null;
                            app_log.debug("reap A {*}", .{fut});
                            fut.cancel(io) catch |e| {
                                if (e != error.ReadFailed and e != error.EndOfStream) {
                                    app_log.err("error reported from child thread: {}", .{e});
                                }
                            };
                        }

                        // Deallocate it!
                        sa.allocator.destroy(client);
                    },
                }
            }
        }

        fn task_server_accept(sa: *Self, server: *Io.net.Server, io: Io) !void {
            defer sa.event_bus_queue.putOne(io, .server_thread_dead) catch |e| {
                app_log.err("error when announcing server_thread_dead: {}", .{e});
            };
            defer ({
                sa.clients_array_mutex.lockUncancelable(io);
                defer sa.clients_array_mutex.unlock(io);
                for (sa.clients.items) |d| {
                    // WARNING: The event bus will deallocate the client memory
                    // If we deallocate it here, we end up crashing on an undetected double-free!
                    // So let the event bus handle this one.
                    //defer sa.allocator.destroy(d);
                    if (d.thread) |*fut| {
                        defer d.thread = null;
                        app_log.debug("reap B {*}", .{fut});
                        fut.cancel(io) catch |e| {
                            if (e != error.ReadFailed and e != error.EndOfStream) {
                                app_log.err("error reported from child thread: {}", .{e});
                            }
                        };
                    }
                }
                // WARNING: You MUST NOT use deinit() here! It invalidates everything! This will cause a segfault if you close the port and you have clients still connected!
                // If you use clearAndFree(), you get an empty list, and everything is freed up so there's no memory leaks.
                sa.clients.clearAndFree(sa.allocator);
            });
            while (true) {
                const stream = server.accept(io) catch |e| {
                    if (e != error.Canceled) {
                        app_log.err("failed to accept connection: {}", .{e});
                    }
                    return;
                };
                app_log.info("client connecting: {}", .{stream.socket.address});
                const id = sa.client_next_id;
                sa.client_next_id += 1;
                {
                    const client = try sa.allocator.create(client_t);
                    errdefer sa.allocator.destroy(client);
                    client.* = .{
                        .id = id,
                        .stream = stream,
                        .thread = null,
                        .writer_obj = undefined, // To be defined below
                        .writer = undefined, // To be defined below
                    };
                    client.writer_obj = stream.writer(io, &client.writer_buf);
                    client.writer = &client.writer_obj.interface;

                    try sa.clients_array_mutex.lock(io);
                    defer sa.clients_array_mutex.unlock(io);

                    // Allocate space
                    try sa.clients.ensureUnusedCapacity(sa.allocator, 1);

                    // Now spawn the thread
                    client.thread = try io.concurrent(
                        task_client_recv,
                        .{ sa, client, io },
                    );
                    errdefer client.thread.cancel(io) catch |e| {
                        app_log.err("error reported from child thread: {}", .{e});
                    };

                    // OK, now we can safely add it...
                    sa.clients.appendAssumeCapacity(client);
                }
                app_log.info("client connected: {}", .{stream.socket.address});
            }
        }

        fn task_client_recv(sa: *Self, client: *client_t, io: Io) anyerror!void {
            app_log.info("client starting", .{});
            defer app_log.info("client stopping", .{});
            defer sa.event_bus_queue.putOne(io, .{ .client_stopped = client }) catch |e| {
                app_log.err("error when announcing client_stopped for {*}: {}", .{ client, e });
            };
            defer client.stream.close(io);

            // Receive messages somehow!
            var proto_reader_buf: [2 + 0xFFFF]u8 = undefined;
            var proto_reader_obj = client.stream.reader(io, &proto_reader_buf);
            const proto_reader = &proto_reader_obj.interface;
            while (true) {
                const sz = try proto_reader.takeInt(u16, .little);
                const rawmsg = try proto_reader.peek(sz);
                defer proto_reader.discardAll(rawmsg.len) catch unreachable;
                var msg_reader = Io.Reader.fixed(rawmsg);
                var msg: options.msg_from_client_t = undefined;
                try read_any(&msg_reader, @TypeOf(msg), true, &msg);
                //app_log.debug("msg: {any}", .{msg});
                if (sa.vtable.app_on_msg_from_client) |f| try f(sa.app, client, &msg);
            }
        }

        fn task_stdin(sa: *Self, io: Io) !void {
            defer app_log.info("stdin task stopped", .{});
            defer sa.stdin_dead.store(true, .release);
            defer app_log.info("stdin task signalling stop", .{});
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
                app_log.debug("msg: {any}", .{msg});
                switch (msg) {
                    //
                    .welcome => |*welcome| {
                        if (welcome.node_id < 1) {
                            app_log.err("assigned invalid node ID {d}", .{welcome.node_id});
                            return error.ProtocolViolation;
                        }
                        if (sa.node_id) |ref| {
                            if (welcome.node_id != ref) {
                                app_log.err("attempted to change node ID from {d} to {d}", .{ ref, welcome.node_id });
                                return error.ProtocolViolation;
                            }
                        } else {
                            sa.node_id = welcome.node_id;
                        }
                        app_log.info("assigned node ID {d}", .{welcome.node_id});
                    },

                    .client_upsert => |*cu| {
                        // TODO: Handle what happens when it's our node ID
                        if (cu.node_id < 1) {
                            app_log.err("invalid node ID {d}", .{cu.node_id});
                            return error.ProtocolViolation;
                        }
                        if (sa.vtable.app_on_client_upsert) |f| try f(sa.app, cu.node_id, cu.tcp_server_port, cu.type_id);
                    },

                    .client_delete => |*cd| {
                        // TODO: Handle what happens when it's our node ID
                        if (cd.node_id < 1) {
                            app_log.err("invalid node ID {d}", .{cd.node_id});
                            return error.ProtocolViolation;
                        }
                        if (sa.vtable.app_on_client_delete) |f| try f(sa.app, cd.node_id);
                    },
                }
            }
        }
    };
}
