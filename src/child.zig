//! Supervised child task test for KADE.

const std = @import("std");
const log = std.log.scoped(.kade_child);
const Io = std.Io;

const kade = @import("kade");

const C = @import("C");
const GL = @import("GL.zig");

pub const screen_xlen = 1024;
pub const screen_ylen = 768;

pub const task_responses_t = union(enum) {
    hello: anyerror!i32,
    exit_time: anyerror!void,
};

pub const sdl_state_t = struct {
    window: *C.SDL_Window,
    gl_context: @typeInfo(C.SDL_GLContext).optional.child,

    pub fn init() !sdl_state_t {
        var sdl: sdl_state_t = undefined;

        // Set up SDL
        if (!C.SDL_Init(C.SDL_INIT_VIDEO | C.SDL_INIT_EVENTS)) {
            log.err("Failed to initialise SDL: {s}", .{C.SDL_GetError()});
            return error.Failed;
        }
        errdefer C.SDL_Quit();

        // Create our window
        sdl.window = C.SDL_CreateWindow(
            "レンデ　３",
            screen_xlen,
            screen_ylen,
            C.SDL_WINDOW_OPENGL | C.SDL_WINDOW_ALWAYS_ON_TOP,
        ) orelse {
            log.err("Failed to create SDL window: {s}", .{C.SDL_GetError()});
            return error.Failed;
        };
        errdefer C.SDL_DestroyWindow(sdl.window);

        // Create our OpenGL context
        // TODO: Find out what we can get away with!
        inline for (&.{
            .{ "RED_SIZE", 8 },
            .{ "GREEN_SIZE", 8 },
            .{ "BLUE_SIZE", 8 },
            .{ "ALPHA_SIZE", 8 },
            .{ "DEPTH_SIZE", 24 },
            .{ "STENCIL_SIZE", 8 },
            .{ "DOUBLEBUFFER", 1 },
            .{ "CONTEXT_PROFILE_MASK", C.SDL_GL_CONTEXT_PROFILE_ES },
            .{ "CONTEXT_MAJOR_VERSION", 3 },
            .{ "CONTEXT_MINOR_VERSION", 0 },
            .{ "CONTEXT_FLAGS", C.SDL_GL_CONTEXT_DEBUG_FLAG },
        }) |t| {
            const k, const v = t;
            if (!C.SDL_GL_SetAttribute(@field(C, "SDL_GL_" ++ k), v)) {
                log.err("Failed to set OpenGL attribute {s}: {s}", .{ k, C.SDL_GetError() });
                return error.Failed;
            }
        }
        sdl.gl_context = C.SDL_GL_CreateContext(
            sdl.window,
        ) orelse {
            log.err("Failed to create OpenGL context: {s}", .{C.SDL_GetError()});
            return error.Failed;
        };
        errdefer _ = C.SDL_GL_DestroyContext(sdl.gl_context);

        // Use our OpenGL context
        if (!C.SDL_GL_MakeCurrent(sdl.window, sdl.gl_context)) {
            log.err("Failed to make GL context current: {s}", .{C.SDL_GetError()});
            return error.Failed;
        }
        errdefer _ = C.SDL_GL_MakeCurrent(sdl.window, null);

        // Set up our OpenGL wrapper
        try GL.init_wrapper();

        // Return!
        return sdl;
    }

    pub fn deinit(sdl: *sdl_state_t) void {
        _ = C.SDL_GL_MakeCurrent(sdl.window, null);
        _ = C.SDL_GL_DestroyContext(sdl.gl_context);
        C.SDL_DestroyWindow(sdl.window);
        C.SDL_Quit();
    }

    pub fn send_frame(sdl: *sdl_state_t) !void {
        if (!C.SDL_GL_SwapWindow(sdl.window)) {
            log.err("Failed to swap window buffers: {s}", .{C.SDL_GetError()});
            return error.Failed;
        }
    }
};

var sdl_state: sdl_state_t = undefined;
var sprog_test: GL.program_ref_t = .none;
var vbo_main: GL.buffer_ref_t = .none;
const va_main = [_](struct { v: [3]f32, c: [3]f32 }){
    .{ .v = .{ -0.7, -0.5, 0.0 }, .c = .{ 0.0, 1.0, 0.0 } },
    .{ .v = .{ 0.7, -0.5, 0.0 }, .c = .{ 1.0, 0.0, 0.0 } },
    .{ .v = .{ 0.0, 0.8, 0.0 }, .c = .{ 0.0, 0.0, 1.0 } },
};
var vao_main: GL.vao_ref_t = .none;

//const znear = 3.96; // 2cm - TODO: Use this once I've found out how to get the depth range to behave
const znear = 0.02; // 2cm
const zfar = 200.0; // 200m
// 10^4 difference
var mat_proj = [4][4]f32{
    .{ @as(f32, screen_ylen) / @as(f32, screen_xlen), 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, zfar / (znear - zfar), -1.0 },
    .{ 0.0, 0.0, (znear * zfar) / (znear - zfar), 0.0 },
};
var mat_view = [4][4]f32{
    .{ 1.0, 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, 1.0, 0.0 },
    .{ 0.0, 0.0, -2.0, 1.0 },
};
var mat_model = [4][4]f32{
    .{ 1.0, 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, 1.0, 0.0 },
    .{ 0.0, 0.0, 0.0, 1.0 },
};

var ang_rot_z: f32 = 0.0;

pub fn app_init(io: Io) !void {
    _ = io;

    sdl_state = try sdl_state_t.init();
    errdefer sdl_state.deinit();

    // Compile and link a shader program
    const sprog_test_v = GL.CreateShader(.vertex);
    errdefer GL.DeleteShader(sprog_test_v);
    const sprog_test_f = GL.CreateShader(.fragment);
    errdefer GL.DeleteShader(sprog_test_f);
    sprog_test = GL.CreateProgram();
    errdefer GL.DeleteProgram(sprog_test);
    GL.ShaderSource(sprog_test_v, 1, &.{
        \\#version 300 es
        \\in vec4 i_std_position;
        \\in vec3 i_color;
        \\uniform highp mat4 u_mat_proj;
        \\uniform highp mat4 u_mat_view;
        \\uniform highp mat4 u_mat_model;
        \\out lowp vec4 v_color;
        \\void main() {
        \\  vec4 v = i_std_position;
        \\  v = u_mat_model * v;
        \\  v = u_mat_view * v;
        \\  gl_Position = u_mat_proj * v;
        \\  v_color = vec4(i_color, 1.0);
        \\}
    }, null);
    GL.ShaderSource(sprog_test_f, 1, &.{
        \\#version 300 es
        \\in lowp vec4 v_color;
        \\out lowp vec4 f_color;
        \\void main() {
        \\  f_color = v_color;
        \\}
    }, null);
    if (GL.GetError() != .none) return error.FailedEarly;
    GL.CompileShader(sprog_test_v);
    if (GL.GetError() != .none) return error.FailedVertexShader;
    GL.CompileShader(sprog_test_f);
    if (GL.GetError() != .none) return error.FailedFragmentShader;
    GL.AttachShader(sprog_test, sprog_test_v);
    GL.AttachShader(sprog_test, sprog_test_f);
    if (GL.GetError() != .none) return error.FailedAttach;
    GL.LinkProgram(sprog_test);
    if (GL.GetError() != .none) return error.FailedLink;
    GL.UseProgram(sprog_test);
    if (GL.GetError() != .none) return error.FailedUse;
    GL.UseProgram(.none);

    // Set up VBOs
    var vbos: [1]GL.buffer_ref_t = @splat(.none);
    GL.GenBuffers(@intCast(vbos.len), &vbos);
    errdefer GL.DeleteBuffers(@intCast(vbos.len), &vbos);
    vbo_main = vbos[0];
    {
        GL.BindBuffer(.array, vbo_main);
        defer GL.BindBuffer(.array, .none);
        GL.BufferData(.array, @sizeOf(@TypeOf(va_main[0])) * va_main.len, &va_main, .static_draw);
    }

    // Set up VAOs
    var vaos: [1]GL.vao_ref_t = @splat(.none);
    GL.GenVertexArrays(@intCast(vaos.len), &vaos);
    errdefer GL.DeleteVertexArrays(@intCast(vaos.len), &vaos);
    vao_main = vaos[0];
    {
        GL.BindVertexArray(vao_main);
        defer GL.BindVertexArray(.none);

        {
            GL.BindBuffer(.array, vbo_main);
            defer GL.BindBuffer(.array, .none);
            GL.VertexAttribPointer(@intCast(GL.GetAttribLocation(sprog_test, "i_std_position")), 3, .float, .FALSE, @sizeOf(@TypeOf(va_main[0])), @intFromPtr(&@as(*allowzero @TypeOf(va_main[0]), @ptrFromInt(0)).v));
            GL.EnableVertexAttribArray(@intCast(GL.GetAttribLocation(sprog_test, "i_std_position")));
            GL.VertexAttribPointer(@intCast(GL.GetAttribLocation(sprog_test, "i_color")), 3, .float, .FALSE, @sizeOf(@TypeOf(va_main[0])), @intFromPtr(&@as(*allowzero @TypeOf(va_main[0]), @ptrFromInt(0)).c));
            GL.EnableVertexAttribArray(@intCast(GL.GetAttribLocation(sprog_test, "i_color")));
        }
    }
}

pub fn app_deinit(io: Io) void {
    _ = io;

    GL.DeleteProgram(sprog_test);

    sdl_state.deinit();
}

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;

    log.info("KADE child process starting", .{});
    defer log.info("KADE child process stopped.", .{});

    try app_init(io);
    defer app_deinit(io);

    log.info("KADE child process announcing ready", .{});
    log.info("KADE child process ready", .{});

    const stdout_file = Io.File.stdout();
    var stdout_writer_buf: [2 + 0xFFFF]u8 = undefined;
    var stdout_writer_obj = stdout_file.writerStreaming(io, &stdout_writer_buf);
    const stdout_writer = &stdout_writer_obj.interface;

    // Announce ready!
    try kade.write_msg_and_flush(stdout_writer, kade.msg_to_supervisor_t, &.ready);

    var keep_looping_cond: Io.Condition = .init;
    var dummy_mutex: Io.Mutex = .init;
    try dummy_mutex.lock(io);
    defer dummy_mutex.unlock(io);
    var stdin_fut = try io.concurrent(task_stdin, .{ io, &keep_looping_cond });
    defer _ = stdin_fut.cancel(io) catch {};
    while (true) {
        no_cond_fired: {
            keep_looping_cond.waitTimeout(
                io,
                &dummy_mutex,
                .{ .duration = .{ .raw = .fromMicroseconds(1_000_000 / 60), .clock = .awake } },
            ) catch |e| switch (e) {
                error.Timeout => break :no_cond_fired, // OK
                else => |maybe_ct_e| return maybe_ct_e,
            };
            return 0;
        }

        if (try app_tick(io)) |return_code| {
            return return_code;
        }
    }
}

pub fn app_tick(io: Io) !?u8 {
    _ = io;

    // Put something onto the screen
    GL.ClearColor(0.5, 0.0, 0.3, 0.0);
    GL.Clear(.mask(&.{ .color, .depth, .stencil }));
    {
        GL.UseProgram(sprog_test);
        defer GL.UseProgram(.none);
        GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_proj")), 1, .FALSE, @ptrCast(&mat_proj));
        GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_view")), 1, .FALSE, @ptrCast(&mat_view));
        GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_model")), 1, .FALSE, @ptrCast(&mat_model));
        GL.Uniform1f(@intCast(GL.GetUniformLocation(sprog_test, "u_ang_rot_z")), ang_rot_z);
        GL.BindVertexArray(vao_main);
        defer GL.BindVertexArray(.none);
        GL.DrawArrays(.triangles, 0, @intCast(va_main.len));
    }
    try sdl_state.send_frame();
    if (GL.GetError() != .none) return error.FailedAtEnd;

    // Update
    ang_rot_z = @mod(ang_rot_z + (3.141593 * 2.0 / 60.0 / 3.0), 3.141593 * 2.0);
    {
        // currently doing a Y axiz rotation for testing
        const sz = @sin(ang_rot_z);
        const cz = @cos(ang_rot_z);
        mat_model[2][2] = cz;
        mat_model[0][2] = -sz;
        mat_model[2][0] = sz;
        mat_model[0][0] = cz;
    }

    // Handle SDL events
    {
        var ev: C.SDL_Event = undefined;
        while (C.SDL_PollEvent(&ev)) {
            switch (ev.type) {
                C.SDL_EVENT_QUIT => return 0, // Standard exit
                C.SDL_EVENT_KEY_DOWN => switch (ev.key.key) {
                    C.SDLK_ESCAPE => return 0, // Standard exit
                    C.SDLK_F5 => return 3, // Requested restart
                    else => {},
                },
                else => {},
            }
        }
    }

    // Keep going!
    return null;
}

fn task_stdin(io: Io, keep_looping_cond: *Io.Condition) !void {
    defer keep_looping_cond.broadcast(io);
    const stdin_file = Io.File.stdin();
    var stdin_reader_buf: [2 + 0xFFFF]u8 = undefined;
    var stdin_reader_obj = stdin_file.readerStreaming(io, &stdin_reader_buf);
    const stdin_reader = &stdin_reader_obj.interface;
    while (true) {
        const sz = try stdin_reader.takeInt(u16, .little);
        const rawmsg = try stdin_reader.peek(sz);
        defer stdin_reader.discardAll(rawmsg.len) catch unreachable;
        var msg_reader = Io.Reader.fixed(rawmsg);
        const msg_class: msg_class_t = @fromBackingInt(try msg_reader.takeInt(u8, .little));
        log.debug("msg class: {X:0>2} = {}", .{ @backingInt(msg_class), msg_class });
    }
}

pub const msg_class_t = enum(u8) {
    supervision = 0x01,
    _,
};
pub const msg_supervision_class_t = enum(u8) {
    shutdown_request = 0x80,
    _,
};
pub const msg_t = union(msg_class_t) {
    supervision: msg_supervision_t,
};
pub const msg_supervision_t = union(msg_supervision_class_t) {
    shutdown_request: shutdown_request_t,

    pub const shutdown_request_t = struct {
        // Nothing.
    };
};
