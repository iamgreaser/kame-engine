//! Task supervisor.

const std = @import("std");
const log = std.log.scoped(.supervisor);
const Io = std.Io;

const kame = @import("kame");

pub const exit_status_t = enum(u8) {
    ok,
    startup_failed,
    failed_while_running,
    requested_respawn,
    crashed,
    glitched_out,
    unknown_shutdown_failure,
};
pub const task_response_t = union(enum) {
    task_dead: struct {
        svt: *supervised_task_t,
        status: exit_status_t,
    },
    stdout_dead: struct {
        svt: *supervised_task_t,
    },
};

const EXE_SUFFIX = switch (@import("builtin").target.os.tag) {
    .windows => ".exe",
    else => "",
};
// Currently using a constant list for this!
const task_specs = [_]task_spec_t{
    .{
        .id = "renderer",
        .node_id = 1,
        .argv = &.{kame.path(&.{ ".", "zig-out", "bin", "kame-renderer" ++ EXE_SUFFIX })},
    },
    .{
        .id = "session",
        .node_id = 2,
        .argv = &.{kame.path(&.{ ".", "zig-out", "bin", "kame-session" ++ EXE_SUFFIX })},
    },
};

// Just in case a child thread somehow escapes, we define this globally.
var response_queue_backing: [4]task_response_t = undefined;
var response_queue: Io.Queue(task_response_t) = undefined;

var svt_list: [task_specs.len]supervised_task_t = undefined;

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    log.info("Supervisor starting", .{});
    defer log.info("Supervisor stopped.", .{});

    // The main thread waits for messages being sent to this queue.
    response_queue = .init(&response_queue_backing);
    defer response_queue.close(io);

    // Set up our tasks.
    for (&svt_list, &task_specs) |*svt, *spec| {
        svt.* = .{
            .spec = spec,
            .node_id = spec.node_id,
            .response_queue = &response_queue,
        };
    }
    defer for (&svt_list) |*svt| {
        svt.stop(io);
    };

    // Spawn our tasks.
    for (&svt_list) |*svt| {
        try svt.start(io);
    }

    // This is our main thread's event loop!
    main_loop: while (true) {
        switch (try response_queue.getOne(io)) {
            .task_dead => |d| {
                log.info("[{s}] thread exit status {}", .{ d.svt.spec.id, d.status });
                d.svt.stop(io);

                // Handle based on exit status!
                switch (d.status) {
                    .ok => {
                        // If something shuts down safely, we can shut everything else down.
                        break :main_loop;
                    },
                    .startup_failed => {
                        // We have to wait until it's been updated.
                        // TODO! For now we're sleeping for 3 seconds.
                        try io.sleep(.fromMilliseconds(3000), .awake);
                    },
                    .failed_while_running => {
                        // Sleep for half a second and then reload.
                        try io.sleep(.fromMilliseconds(500), .awake);
                    },
                    .requested_respawn => {
                        // Respawn immediately.
                    },
                    .crashed => {
                        // This could have crashed before or after being ready.
                        // TODO: Work out what to do here. For now, sleep for 3 seconds.
                        try io.sleep(.fromMilliseconds(3000), .awake);
                    },
                    .glitched_out, .unknown_shutdown_failure => {
                        // Don't even attempt to recover from these.
                        break :main_loop;
                    },
                }

                // If we got here, restart the task.
                try d.svt.start(io);
            },
            .stdout_dead => |d| {
                log.info("[{s}] stdout dead", .{d.svt.spec.id});
            },
        }
    }
}

/// A specification for a task that needs supervising.
pub const task_spec_t = struct {
    /// A name to identify this task by.
    id: []const u8,

    /// Current hardcoded node ID to use.
    node_id: u16,

    /// Program filename and arguments.
    /// The program filename MUST be a path to a file! It can be relative or absolute.
    /// - `./some_executable` is OK.
    /// - `/path/to/some_executable` is OK.
    /// - `some_executable` is not, as it might get mistaken for an executable on your search path, or a shell builtin tool.
    argv: []const []const u8,

    /// Gets the directory of this executable.
    /// This points into the argv[0] string.
    pub fn exe_dir(spec: *const task_spec_t) []const u8 {
        return std.fs.path.dirname(spec.argv[0]) orelse "";
    }

    /// Gets the base file name for this executable.
    /// This points into the argv[0] string.
    pub fn exe_basename(spec: *const task_spec_t) []const u8 {
        return std.fs.path.basename(spec.argv[0]);
    }
};
test task_spec_t {
    const PSEP = kame.PSEP;
    const spec: task_spec_t = .{
        .id = "example",
        .node_id = 12345,
        .argv = &.{
            kame.path(&.{ ".", "zig-out", "bin", "example-program" }),
            "--example",
            "12345",
        },
    };
    try std.testing.expectEqualSlices(u8, "." ++ PSEP ++ "zig-out" ++ PSEP ++ "bin", spec.exe_dir());
    try std.testing.expectEqualSlices(u8, "example-program", spec.exe_basename());
}

/// A task under supervision.
pub const supervised_task_t = struct {
    // TODO: Use this thing!
    pub const state_t = enum(u8) {
        /// Initial state.
        init,
        /// Process has been spawned, but has not declared "ready" yet.
        starting,
        /// Process is running and ready.
        ready,
        /// Waiting a set amount of time before retrying.
        waiting_for_timeout,
        /// Waiting for the executable to be updated before retrying.
        waiting_for_update,
        /// State is being transferred to a new executable.
        transferring,
    };

    // Arguments
    spec: *const task_spec_t,
    node_id: u16,
    response_queue: *Io.Queue(task_response_t),

    // Runtime stuff
    state: state_t = .init,
    child_stdin: ?Io.File = null,
    child_stdout: ?Io.File = null,
    got_ready: bool = false,
    tcp_server_port: ?u16 = null,
    type_id_buf: [63]u8 = undefined,
    type_id: ?[]const u8 = null,
    needs_reload: std.atomic.Value(bool) = .init(false),
    thread_spawn_wait: ?Io.Future(void) = null,
    stdin_writer_buf: [2 + 0xFFFF]u8 = undefined,
    stdin_writer_obj: ?Io.File.Writer = null,
    stdin_writer: ?*Io.Writer = null,

    pub fn start(svt: *supervised_task_t, io: Io) !void {
        // Clean up before starting
        svt.stop(io);
        errdefer svt.stop(io);
        svt.thread_spawn_wait = try io.concurrent(
            supervised_task_t.task_spawn_wait,
            .{ svt, io },
        );
    }

    pub fn stop(svt: *supervised_task_t, io: Io) void {
        log.info("Stopping {s}", .{svt.spec.id});
        defer log.info("{s} stopped", .{svt.spec.id});
        // Cut stdin, so the process knows to clean up
        if (svt.child_stdin) |*f| {
            defer svt.child_stdin = null;
            log.info("Closing stdin {s}", .{svt.spec.id});
            f.close(io);
            log.info("Closed stdin {s}", .{svt.spec.id});
        }
        // Cut stdout, so the process can't attempt a state dump
        if (svt.child_stdout) |*f| {
            defer svt.child_stdout = null;
            log.info("Closing stdout {s}", .{svt.spec.id});
            f.close(io);
            log.info("Closed stdout {s}", .{svt.spec.id});
        }
        // Wait for the thread to exit
        if (svt.thread_spawn_wait) |*thread| {
            defer svt.thread_spawn_wait = null;
            log.info("Waiting for {s}", .{svt.spec.id});
            thread.await(io);
            log.info("Waited for {s}", .{svt.spec.id});
        }

        // Clean this up to the bare minimum
        svt.* = .{
            .spec = svt.spec,
            .node_id = svt.node_id,
            .response_queue = svt.response_queue,
        };
    }

    fn task_stdout_read(svt: *supervised_task_t, io: Io, stdout: Io.File) void {
        defer svt.response_queue.putOne(io, .{
            .stdout_dead = .{ .svt = svt },
        }) catch |e| {
            log.err("error when announcing task stdout close: {}", .{e});
        };

        var proto_reader_buf: [2 + 0xFFFF]u8 = undefined;
        var proto_reader_obj = stdout.readerStreaming(io, &proto_reader_buf);
        const proto_reader = &proto_reader_obj.interface;
        svt.task_stdout_inner(io, proto_reader) catch |e| {
            log.err("error in stdout reader: {}", .{e});
            return;
        };
    }

    fn task_stdout_inner(svt: *supervised_task_t, io: Io, proto_reader: *Io.Reader) !void {
        _ = io;
        //log.debug("stdout start", .{});
        //defer log.debug("stdout stop", .{});
        while (true) {
            // Get length
            const sz = proto_reader.takeInt(u16, .little) catch |e| switch (e) {
                error.EndOfStream => return,
                else => |maybe_ct_e| return maybe_ct_e,
            };
            //log.debug("msg len {d}", .{sz});
            const view = try proto_reader.peek(sz);
            defer proto_reader.discardAll(sz) catch unreachable;
            var reader = Io.Reader.fixed(view);
            var msg: kame.msg_to_supervisor_t = undefined;
            try kame.read_any(&reader, @TypeOf(msg), true, &msg);

            // Process message
            log.debug("msg {any}", .{msg});
            switch (msg) {
                .ready => |ready| {
                    if (!svt.got_ready) {
                        svt.got_ready = true;
                        log.info("task ready - node ID {X:4>0}, type ID \"{s}\", TCP port {d}", .{ svt.node_id, ready.type_id, ready.tcp_server_port });
                        svt.tcp_server_port = ready.tcp_server_port;
                        svt.type_id = try std.fmt.bufPrint(&svt.type_id_buf, "{s}", .{ready.type_id});
                        // Send a response
                        try svt.send_msg(&.{
                            .welcome = .{
                                .node_id = svt.node_id,
                            },
                        });
                        try svt.broadcast_msg_to_others(&.{
                            .client_upsert = .{
                                .node_id = svt.node_id,
                                .tcp_server_port = svt.tcp_server_port.?,
                                .type_id = svt.type_id.?,
                            },
                        });
                    }
                },
            }
        }
    }

    pub fn send_msg(svt: *supervised_task_t, msg: *const kame.msg_from_supervisor_t) !void {
        try kame.write_msg_and_flush(svt.stdin_writer.?, kame.msg_from_supervisor_t, msg);
    }

    pub fn broadcast_msg_to_others(svt: *supervised_task_t, msg: *const kame.msg_from_supervisor_t) !void {
        for (&svt_list) |*other| {
            if (other != svt and other.stdin_writer != null) {
                other.send_msg(msg) catch |e| {
                    log.err("failed to broadcast message to node ID {d}: {}", .{ other.node_id, e });
                };
            }
        }
    }

    fn task_spawn_wait(svt: *supervised_task_t, io: Io) void {
        var exit_status: exit_status_t = .startup_failed;
        defer svt.response_queue.putOne(io, .{
            .task_dead = .{
                .svt = svt,
                .status = if (svt.needs_reload.load(.acquire) and exit_status == .ok)
                    .requested_respawn
                else
                    exit_status,
            },
        }) catch |e| {
            log.err("error when announcing task stop: {}", .{e});
        };

        exit_status = .startup_failed;

        svt.got_ready = false;

        var child = std.process.spawn(io, .{
            .argv = svt.spec.argv,
            .stdin = .pipe,
            .stdout = .pipe,
        }) catch |e| {
            log.err("error when spawning task: {}", .{e});
            return;
        };
        // Disown the handles so we can control them directly
        const stdin = child.stdin.?;
        const stdout = child.stdout.?;
        svt.child_stdin = stdin;
        svt.child_stdout = stdout;
        child.stdin = null;
        child.stdout = null;

        svt.stdin_writer_obj = stdin.writerStreaming(io, &svt.stdin_writer_buf);
        defer svt.stdin_writer_obj = null;
        svt.stdin_writer = &svt.stdin_writer_obj.?.interface;
        defer svt.stdin_writer = null;

        // Reap inotify thread when done
        var thread_watch_files = io.concurrent(
            supervised_task_t.task_watch_files,
            .{ svt, io },
        ) catch |e| {
            log.err("error when spawning inotify thread: {}", .{e});
            return;
        };
        defer thread_watch_files.cancel(io);

        // Reap output thread when done
        var thread_stdout_read: ?Io.Future(void) = null;
        defer if (thread_stdout_read) |*thread| {
            defer thread_stdout_read = null;
            thread.cancel(io);
        };

        // Reap when done
        defer exit_status = status: {
            break :status svt.decode_term(child.wait(io) catch |e| {
                // Might have been snagged earlier
                log.err("error during task wait: {}", .{e});
                break :status .unknown_shutdown_failure;
            });
        };

        thread_stdout_read = io.concurrent(
            supervised_task_t.task_stdout_read,
            .{ svt, io, stdout },
        ) catch |e| {
            log.err("error when spawning stdout read thread: {}", .{e});
            return;
        };

        // Let this node know of all other nodes
        for (&svt_list) |*other| {
            if (other != svt and other.tcp_server_port != null and other.type_id != null) {
                svt.send_msg(&.{
                    .client_upsert = .{
                        .node_id = other.node_id,
                        .tcp_server_port = other.tcp_server_port.?,
                        .type_id = other.type_id.?,
                    },
                }) catch |e| {
                    log.err("error when sending node info: {}", .{e});
                    return;
                };
            }
        }
    }

    fn decode_term(svt: *supervised_task_t, term: std.process.Child.Term) exit_status_t {
        return switch (term) {
            .exited => |exit_code| switch (exit_code) {
                0 => .ok,
                1 => if (svt.got_ready)
                    .failed_while_running
                else
                    .startup_failed,
                2 => .requested_respawn,
                else => .glitched_out,
            },
            .signal => .crashed,
            else => .glitched_out,
        };
    }

    fn task_watch_files(svt: *supervised_task_t, io: Io) void {
        switch (@import("builtin").target.os.tag) {
            .linux => {
                defer log.info("inotify thread stopped", .{});
                log.info("inotify thread started", .{});
                // inotify is weird and behaves terribly with Io.Reader.

                const dir_name = svt.spec.exe_dir();
                const exe_name = svt.spec.exe_basename();
                log.info("inotify monitoring \"{s}\" for changes to \"{s}\"", .{ dir_name, exe_name });

                // Temporary buffer for NUL-terminated names
                var buf_dir0: [1024:0]u8 = undefined;

                // Open inotify file descriptor
                const inotify_fd = inotify_fd: {
                    const result: isize = @bitCast(std.os.linux.inotify_init1(0));
                    if (result < 0) {
                        log.err("error opening inotify descriptor: {d}", .{-result});
                        return;
                    }
                    break :inotify_fd Io.File{
                        .handle = @intCast(result),
                        .flags = .{
                            .nonblocking = false,
                        },
                    };
                };
                defer inotify_fd.close(io);

                // Add watch for directory
                const watch_handle = watch_handle: {
                    const result: isize = @bitCast(std.os.linux.inotify_add_watch(
                        inotify_fd.handle,
                        std.mem.printSentinel(&buf_dir0, "{s}", .{dir_name}, 0) catch @panic("directory name probably too long to fit in buffer!"),
                        std.os.linux.IN.MOVED_TO,
                    ));
                    if (result < 0) {
                        log.err("error adding watch to inotify: {d}", .{-result});
                        return;
                    }
                    break :watch_handle result;
                };

                while (true) {
                    var ev_buf: [@sizeOf(std.os.linux.inotify_event) + std.os.linux.NAME_MAX + 1]u8 = undefined;
                    const sz = inotify_fd.readStreaming(io, &.{&ev_buf}) catch |e| {
                        if (e != error.Canceled) {
                            log.err("error trying to read inotify descriptor: {}", .{e});
                        }
                        return;
                    };
                    if (sz == 0) {
                        log.err("unexpected EOF on inotify descriptor", .{});
                        return;
                    }
                    var ev_base = ev_buf[0..sz];
                    while (ev_base.len > 0) {
                        // getName insists that the buffer is aligned.
                        // So we're going to not use that function.
                        const ev: *align(1) const std.os.linux.inotify_event = @ptrCast(ev_base.ptr);
                        defer ev_base = ev_base[@sizeOf(@TypeOf(ev.*)) + ev.len ..];
                        //log.debug("inotify {any}", .{ev.*});
                        // The name tends to be padded for some kind of alignment.
                        // So we need to find the NUL terminator.
                        const ev_name_padded: []const u8 = ev_base[@sizeOf(@TypeOf(ev.*))..][0..ev.len];
                        const ev_name = ev_name_padded[0 .. std.mem.findScalarPos(u8, ev_name_padded, 0, 0) orelse {
                            log.err("NUL terminator in inotify event name not found", .{});
                            return;
                        }];
                        //log.debug("inotify \"{s}\" {any}", .{ ev_name, ev.* });
                        if (ev.wd == watch_handle and std.mem.eql(u8, ev_name, exe_name)) {
                            log.info("File \"{s}\" in dir \"{s}\" updated, reloading", .{ ev_name, dir_name });
                            svt.needs_reload.store(true, .release);
                            // TODO: Properly signal for a cleanup and all that jazz
                            // Close stdin!
                            if (svt.child_stdin) |*f| {
                                defer svt.child_stdin = null;
                                log.info("Closing stdin {s} for updating", .{svt.spec.id});
                                f.close(io);
                                log.info("Closed stdin {s} for updating", .{svt.spec.id});
                            }
                        }
                    }
                }
            },
            else => {
                log.warn("No support for file update watching on this OS right now!", .{});
            },
        }
    }
};
