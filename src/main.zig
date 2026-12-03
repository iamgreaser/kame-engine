//! KADE task supervisor.

const std = @import("std");
const log = std.log.scoped(.kade_main);
const Io = std.Io;

const kade = @import("kade");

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

// Currently using a constant list for this!
const task_specs = [_]task_spec_t{
    .{
        .id = "child",
        .argv = &.{
            kade.path(&.{ ".", "zig-out", "bin", "kade-child" }),
        },
    },
    .{
        .id = "child2",
        .argv = &.{
            kade.path(&.{ ".", "zig-out", "bin", "kade-child" }),
        },
    },
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    log.info("KADE starting", .{});
    defer log.info("KADE stopped.", .{});

    // The main thread waits for messages being sent to this queue.
    var response_queue_backing: [4]task_response_t = undefined;
    var response_queue = Io.Queue(task_response_t).init(&response_queue_backing);
    defer response_queue.close(io);

    // We have a pool for cleaning up all of our tasks at once.
    // WARNING: Do not use .async on this pool, only use .concurrent!
    // It will probably be fine in the sense that the program will break before it can cause problems,
    // but it is technically wrong!
    // "asynchronous tasks are not guaranteed to run until Group.await or Group.cancel is called, so adding async tasks to a group without ever awaiting it may leak resources"
    //
    // Tasks which use this thread pool MUST NOT throw any errors.
    var thread_cleanup_pool: Io.Group = .init;
    defer thread_cleanup_pool.cancel(io);

    // Set up our tasks.
    var svt_list: [task_specs.len]supervised_task_t = undefined;
    for (&svt_list, &task_specs) |*svt, *spec| {
        svt.* = .{
            .spec = spec,
            .response_queue = &response_queue,
            .thread_cleanup_pool = &thread_cleanup_pool,
        };
    }
    errdefer for (&svt_list) |*svt| {
        svt.shutdown(io);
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
    const PSEP = kade.PSEP;
    const spec: task_spec_t = .{
        .id = "example",
        .argv = &.{
            kade.path(&.{ ".", "zig-out", "bin", "example-program" }),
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
    response_queue: *Io.Queue(task_response_t),
    thread_cleanup_pool: *Io.Group,

    // Runtime stuff
    state: state_t = .init,
    child_process_lock: Io.Mutex = .init,
    child_process: ?std.process.Child = null,
    got_ready: bool = false,

    pub fn start(svt: *supervised_task_t, io: Io) !void {
        try svt.thread_cleanup_pool.concurrent(
            io,
            supervised_task_t.task_spawn_wait,
            .{ svt, io },
        );
    }

    pub fn stop(svt: *supervised_task_t, io: Io) void {
        lock_cancelled: {
            svt.child_process_lock.lock(io) catch break :lock_cancelled;
            defer svt.child_process_lock.unlock(io);
            if (svt.child_process) |*child_process| {
                if (child_process.stdin) |*stdin| {
                    defer child_process.stdin = null;
                    stdin.close(io);
                }
                if (child_process.stdout) |*stdout| {
                    defer child_process.stdout = null;
                    stdout.close(io);
                }
            }
        }
    }

    pub fn shutdown(svt: *supervised_task_t, io: Io) void {
        lock_cancelled: {
            svt.child_process_lock.lock(io) catch break :lock_cancelled;
            if (svt.child_process) |*child_process| {
                if (child_process.stdin) |*stdin| {
                    defer child_process.stdin = null;
                    stdin.close(io);
                }
                if (child_process.stdout) |*stdout| {
                    defer child_process.stdout = null;
                    stdout.close(io);
                }
                _ = child_process.wait(io) catch |e| {
                    log.err("error during task wait: {}", .{e});
                };
            }
        }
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
            var msg: kade.msg_to_supervisor_t = undefined;
            try kade.read_any(&reader, @TypeOf(msg), &msg);

            // Process message
            log.debug("msg {any}", .{msg});
            switch (msg) {
                .ready => {
                    if (!svt.got_ready) {
                        svt.got_ready = true;
                        log.info("task ready", .{});
                    }
                },
            }
        }
    }

    fn task_spawn_wait(svt: *supervised_task_t, io: Io) void {
        var exit_status: exit_status_t = .startup_failed;
        defer svt.response_queue.putOne(io, .{
            .task_dead = .{ .svt = svt, .status = exit_status },
        }) catch |e| {
            log.err("error when announcing task stop: {}", .{e});
        };

        exit_status = .startup_failed;

        {
            svt.got_ready = false;
            svt.child_process_lock.lock(io) catch return;
            defer svt.child_process_lock.unlock(io);
            svt.child_process = std.process.spawn(io, .{
                .argv = svt.spec.argv,
                .stdin = .pipe,
                .stdout = .pipe,
            }) catch |e| {
                log.err("error when spawning task: {}", .{e});
                return;
            };
            svt.thread_cleanup_pool.concurrent(
                io,
                supervised_task_t.task_stdout_read,
                .{ svt, io, svt.child_process.?.stdout.? },
            ) catch |e| {
                log.err("error when spawning stdout read thread: {}", .{e});
                return;
            };
        }
        defer (lock_cancelled: {
            svt.child_process_lock.lock(io) catch break :lock_cancelled;
            defer svt.child_process_lock.unlock(io);
            if (svt.child_process) |*child_process| {
                defer svt.child_process = null;
                if (child_process.stdin) |*stdin| {
                    defer child_process.stdin = null;
                    stdin.close(io);
                }
                if (child_process.stdout) |*stdout| {
                    defer child_process.stdout = null;
                    stdout.close(io);
                }
                exit_status = status: {
                    break :status decode_term(child_process.wait(io) catch |e| {
                        log.err("error during task wait: {}", .{e});
                        break :status .unknown_shutdown_failure;
                    });
                };
            }
        });

        // Wait on child process
        exit_status = .unknown_shutdown_failure;
        exit_status = status: {
            break :status decode_term(svt.child_process.?.wait(io) catch {
                // Might have been snagged earlier
                //log.err("error during task wait: {}", .{e});
                break :status .unknown_shutdown_failure;
            });
        };
        svt.child_process = null;
    }

    fn decode_term(term: std.process.Child.Term) exit_status_t {
        return switch (term) {
            .exited => |exit_code| switch (exit_code) {
                0 => .ok,
                1 => .startup_failed,
                2 => .failed_while_running,
                3 => .requested_respawn,
                else => .glitched_out,
            },
            .signal => .crashed,
            else => .glitched_out,
        };
    }
};
