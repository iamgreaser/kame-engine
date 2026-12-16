//! OpenGL ES 3.0-based renderer.

const std = @import("std");
const log = std.log.scoped(.renderer);
const Io = std.Io;

const kame = @import("kame");

const vec2f32 = kame.linalg.vec2f32;
const vec3f32 = kame.linalg.vec3f32;
const vec4f32 = kame.linalg.vec4f32;
const mat4f32 = kame.linalg.mat4f32;

const C = @import("C");
const GL = @import("GL.zig");

const buffer_t = @import("buffer_t.zig");
const sdl_state_t = @import("sdl_state_t.zig");

//const znear = 3.96; // 2cm - TODO: Use this once I've found out how to get the depth range to behave
const znear = 0.02; // 2cm
const zfar = 200.0; // 200m
// 10^4 difference

const app_t = @This();

const buffer_key_t = struct { namespace_id: u16, buffer_id: u16 };
//
// Variables
//
allocator: std.mem.Allocator,
io: Io,
sdl: sdl_state_t,
sa: *app_interface_t,

gl_queue_buf: [2048]gl_msg_t = undefined,
gl_queue: Io.Queue(gl_msg_t) = undefined,

sprog_test: GL.program_ref_t = .none,
vao_main: GL.vao_ref_t = .none,
aq_timer: GL.query_ref_t = .none,

// Current mapping:
// 1: Main vertex data: []va_main_t
// 2: Element index list: []u32/i32 (basically, all bits set is primitive restart and the rest is a real index)
// 3: Mesh data: []va_meshes_t
buffer_map: std.AutoHashMapUnmanaged(buffer_key_t, *buffer_t) = .empty,

mat_proj: mat4f32 = .{ .a = .{
    .{ @as(f32, sdl_state_t.screen_ylen) / @as(f32, sdl_state_t.screen_xlen), 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, zfar / (znear - zfar), -1.0 },
    .{ 0.0, 0.0, (znear * zfar) / (znear - zfar), 0.0 },
} },
mat_view: mat4f32 = mat4f32.identity.translate(vec3f32.v3(0.0, 1.55, 0.0).neg()),
mat_model: mat4f32 = .identity,

cam_pressed_xn: bool = false,
cam_pressed_xp: bool = false,
cam_pressed_yn: bool = false,
cam_pressed_yp: bool = false,
cam_pressed_zn: bool = false,
cam_pressed_zp: bool = false,

//
// Renderer control queue
//
const gl_msg_t = union(enum) {
    buffer_allocate: buffer_t.gl_msg_buffer_allocate_t,
    buffer_delete: buffer_t.gl_msg_buffer_delete_t,
    buffer_load: buffer_t.gl_msg_buffer_load_t,
};

//
// Interface
//
var app_data: app_t = undefined;
const app_interface_t = kame.supervised_app_t(.{
    .type_id = .renderer,
    .app_t = app_t,
    .msg_from_client_t = kame.msg_to_renderer_t,
    .msg_to_client_t = kame.msg_from_renderer_t,
});
var app_interface: app_interface_t = .{
    .app = &app_data,
    .vtable = &.{
        .app_init = app_init,
        .app_post_init = app_post_init,
        .app_deinit = app_deinit,
        .app_tick = app_tick,
        .app_on_msg_from_client = app_on_msg_from_client,
    },
};

pub fn main(init: std.process.Init) !u8 {
    return try app_interface.run(init);
}

// std140 layout required so it can be repurposed as a UBO
const va_meshes_t = extern struct {
    mat_model: mat4f32,
    offset: u32,
    offset_pad: [3]f32 = @splat(0.0),
    len: u32,
    len_pad: [3]f32 = @splat(0.0),
};
// std140 layout required so it can be repurposed as a UBO
const va_main_t = extern struct {
    v: vec3f32,
    vpad: [1]f32 = @splat(0.0),
    c: vec3f32,
    cpad: [1]f32 = @splat(0.0),
};

fn on_gl_debug(source: GL.GLenum, typ: GL.GLenum, id: GL.GLuint, severity: GL.GLenum, length: GL.GLsizei, message: [*:0]const u8, ud: ?*const anyopaque) callconv(.c) void {
    _ = source;
    _ = typ;
    _ = id;
    _ = severity;
    _ = ud;
    log.debug("GL: {s}", .{@as([]const u8, message[0..@intCast(length)])});
}

// TODO not hardcode this!
const find_buffer_style_t = enum(u8) {
    /// Does this have a GL object?
    gl_allocated,
    /// Does this have a local data buffer? WARNING: Keeps a shared lock enabled if it returns non-null!
    data_allocated_keep_shared_lock,
    /// Is this at least in the buffer map?
    map_allocated,
};
fn find_buffer(app: *app_t, namespace_id: u16, buffer_id: u16, style: find_buffer_style_t) ?*buffer_t {
    const key: buffer_key_t = .{
        .namespace_id = namespace_id,
        .buffer_id = buffer_id,
    };
    const opt_buffer: ?*buffer_t = app.buffer_map.get(key);

    switch (style) {
        .gl_allocated => if (opt_buffer) |buffer| {
            if (buffer.gl_obj == GL.buffer_ref_t.none) return null;
        },
        .data_allocated_keep_shared_lock => if (opt_buffer) |buffer| {
            buffer.data_shape_lock.lockShared(app.io) catch return null;
            if (buffer.data == null) {
                buffer.data_shape_lock.unlockShared(app.io);
                return null;
            } else {
                //
                return buffer;
            }
        },
        .map_allocated => {},
    }
    return opt_buffer;
}

fn ensure_buffer(app: *app_t, namespace_id: u16, buffer_id: u16) !*buffer_t {
    const key: buffer_key_t = .{
        .namespace_id = namespace_id,
        .buffer_id = buffer_id,
    };
    return app.buffer_map.get(key) orelse buffer: {
        try app.buffer_map.ensureUnusedCapacity(app.allocator, 1);
        app.buffer_map.lockPointers();
        defer app.buffer_map.unlockPointers();
        const buffer = try app.allocator.create(buffer_t);
        errdefer app.allocator.destroy(buffer);
        buffer.* = .{};
        app.buffer_map.putAssumeCapacity(key, buffer);
        break :buffer buffer;
    };
}

fn app_on_msg_from_client(app: *app_t, client: *app_interface_t.client_t, msg: *const kame.msg_to_renderer_t) anyerror!void {
    switch (msg.*) {
        .namespace_request => |nreq| {
            log.info("namespace request, aiming for old namespace ID {d}", .{nreq.old_namespace_id});
            // TODO: Handle namespaces! Currently using namespace 1 for everything.
            try kame.write_msg_and_flush(client.writer, kame.msg_from_renderer_t, &.{
                .namespace_request_result = .{
                    .query_cookie = nreq.query_cookie,
                    .namespace_id = 1,
                },
            });
        },

        .buffer_allocate => |balloc| {
            const buffer = try app.ensure_buffer(balloc.namespace_id, balloc.buffer_id);
            try buffer.allocate(app, app.io, app.allocator, balloc.size_bytes);
        },
        .buffer_delete => |bdel| {
            if (app.find_buffer(bdel.namespace_id, bdel.buffer_id, .map_allocated)) |buffer| {
                buffer.delete(app, app.io, app.allocator);
            }
        },
        .buffer_load => |bload| {
            if (app.find_buffer(bload.namespace_id, bload.buffer_id, .map_allocated)) |buffer| {
                try buffer.load(app, app.io, bload.offset_bytes, bload.data);
            }
        },

        .namespace_delete => {
            log.warn("TODO: msg from handler: {any}", .{msg});
        },
    }
}

pub fn yield_gl_queue(app: *app_t) !void {
    try app.gl_queue.putOne(app.io, .yield);
}

fn pump_gl_queue(app: *app_t) !void {
    // Process a few at a time
    var msg_buf: [16]gl_msg_t = undefined;
    while (true) {
        const msg_count = try app.gl_queue.get(app.io, &msg_buf, 0);
        if (msg_count == 0) return;
        for (msg_buf[0..msg_count]) |*msg| {
            switch (msg.*) {
                inline else => |*d| try d.handle(app.io),
            }
        }
    }
}

fn app_init(app: *app_t, sa: *app_interface_t, init: std.process.Init) !void {
    app.* = .{
        .io = init.io,
        .allocator = init.gpa,
        .sdl = undefined, // FILLED IN BELOW
        .sa = sa,
    };
    app.sdl = try sdl_state_t.init();
    errdefer app.sdl.deinit();

    // Set up our renderer thread command queue
    app.gl_queue = .init(&app.gl_queue_buf);
    errdefer app.gl_queue.close(app.io);

    // Set up our OpenGL wrapper
    try GL.init_wrapper();

    // Set up a debug hook
    GL.DebugMessageCallback(on_gl_debug, null);

    // Compile and link a shader program
    app.sprog_test = try compile_shader_program(.{
        .common =
        \\#version 300 es
        \\#define vertex_max_count 256
        ,
        .vertex =
        \\in vec3 i_std_position;
        \\in vec3 i_color;
        \\uniform highp mat4 u_mat_proj;
        \\uniform highp mat4 u_mat_view;
        \\uniform highp mat4 u_mat_model;
        \\out lowp vec4 v_color;
        \\void main() {
        \\  vec4 v = vec4(i_std_position, 1.0);
        \\  v = u_mat_model * v;
        \\  v = u_mat_view * v;
        \\  gl_Position = u_mat_proj * v;
        \\  v_color = vec4(i_color, 1.0);
        \\}
        ,
        .fragment =
        \\in lowp vec4 v_color;
        \\out lowp vec4 f_color;
        \\void main() {
        \\  f_color = v_color;
        \\}
        ,
    });
    errdefer GL.DeleteProgram(app.sprog_test);

    // Set up VAOs
    var vaos: [1]GL.vao_ref_t = @splat(.none);
    GL.GenVertexArrays(@intCast(vaos.len), &vaos);
    errdefer GL.DeleteVertexArrays(@intCast(vaos.len), &vaos);
    app.vao_main = vaos[0];

    // Set up query objects
    var aqs: [1]GL.query_ref_t = @splat(.none);
    GL.GenQueries(@intCast(aqs.len), &aqs);
    errdefer GL.DeleteQueries(@intCast(aqs.len), &aqs);
    app.aq_timer = aqs[0];

    if (GL.GetError() != .none) return error.FailedSetup;
}

fn app_post_init(app: *app_t) !void {
    try app.sa.announce_ready();
}

fn app_deinit(app: *app_t) void {
    GL.DeleteProgram(app.sprog_test);

    // Empty the buffers first, while keeping the buffer_t objects around
    // WARNING: valueIterator() returns *pointers* to the values, which themselves are also pointers!
    // Here it'll spit out an error...
    {
        var iter = app.buffer_map.valueIterator();
        while (iter.next()) |buffer| {
            buffer.*.delete(app, app.io, app.allocator);
            pump_gl_queue(app) catch {};
        }
    }
    // Now free the buffers and the buffer map
    // WARNING: Remember what I said about valueIterator() returning pointers to pointers?
    // If you don't dereference a pointer, it crashes!
    {
        defer app.buffer_map.clearAndFree(app.allocator);
        var iter = app.buffer_map.valueIterator();
        while (iter.next()) |buffer| {
            app.allocator.destroy(buffer.*);
        }
    }

    app.sdl.deinit();
}

fn app_tick(app: *app_t) !?u8 {
    // See if we have any requests for stuff that should happen on the OpenGL thread
    try pump_gl_queue(app);

    // Put something onto the screen
    GL.Enable(.depth_test);
    defer GL.Disable(.depth_test);
    GL.Enable(.cull_face);
    defer GL.Disable(.cull_face);
    GL.Enable(.primitive_restart_fixed_index);
    defer GL.Disable(.primitive_restart_fixed_index);
    GL.ClearColor(0.5, 0.0, 0.3, 0.0);
    GL.Clear(.mask(&.{ .color, .depth, .stencil }));
    {
        GL.BeginQuery(.time_elapsed, app.aq_timer);
        defer GL.EndQuery(.time_elapsed);

        skip_draw: {
            // Get buffers
            const namespace_id: u16 = 1;
            const buffer_main = app.find_buffer(namespace_id, 1, .gl_allocated) orelse break :skip_draw;
            const buffer_index = app.find_buffer(namespace_id, 2, .gl_allocated) orelse break :skip_draw;
            const buffer_meshes = app.find_buffer(namespace_id, 3, .data_allocated_keep_shared_lock) orelse break :skip_draw;
            defer buffer_meshes.data_shape_lock.unlockShared(app.io);
            // TODO: FIXME: This will screw up and become non-atomic once we start updating more data over the network!
            const va_meshes_buf = buffer_meshes.data.?; // This should exist as we have a lock on it!
            const va_meshes = std.mem.bytesAsSlice(va_meshes_t, va_meshes_buf[0 .. @sizeOf(va_meshes_t) * @divFloor(va_meshes_buf.len, @sizeOf(va_meshes_t))]);

            // Prepare VAOs
            {
                GL.BindVertexArray(app.vao_main);
                defer GL.BindVertexArray(.none);

                {
                    GL.BindBuffer(.array, buffer_main.gl_obj);
                    defer GL.BindBuffer(.array, .none);
                    GL.VertexAttribPointer(@intCast(GL.GetAttribLocation(app.sprog_test, "i_std_position")), 3, .float, .FALSE, @sizeOf(va_main_t), @intFromPtr(&@as(*allowzero va_main_t, @ptrFromInt(0)).v));
                    GL.EnableVertexAttribArray(@intCast(GL.GetAttribLocation(app.sprog_test, "i_std_position")));
                    GL.VertexAttribPointer(@intCast(GL.GetAttribLocation(app.sprog_test, "i_color")), 3, .float, .FALSE, @sizeOf(va_main_t), @intFromPtr(&@as(*allowzero va_main_t, @ptrFromInt(0)).c));
                    GL.EnableVertexAttribArray(@intCast(GL.GetAttribLocation(app.sprog_test, "i_color")));
                }
            }

            // Draw our thing
            {
                GL.UseProgram(app.sprog_test);
                defer GL.UseProgram(.none);
                GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(app.sprog_test, "u_mat_proj")), 1, .FALSE, @ptrCast(&app.mat_proj.a));
                GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(app.sprog_test, "u_mat_view")), 1, .FALSE, @ptrCast(&app.mat_view.a));

                GL.BindVertexArray(app.vao_main);
                defer GL.BindVertexArray(.none);
                GL.BindBuffer(.element_array, buffer_index.gl_obj);
                defer GL.BindBuffer(.element_array, .none);
                for (va_meshes) |*mesh| {
                    if (mesh.len < 1) continue;
                    GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(app.sprog_test, "u_mat_model")), 1, .FALSE, @ptrCast(&mesh.mat_model.a));
                    GL.DrawElements(.triangle_strip, @intCast(mesh.len), .unsigned_int, @intCast(mesh.offset));
                }
            }
        }
    }
    try app.sdl.send_frame();
    if (GL.GetError() != .none) return error.FailedAtEnd;

    // Handle SDL events
    {
        var ev: C.SDL_Event = undefined;
        while (C.SDL_PollEvent(&ev)) {
            switch (ev.type) {
                C.SDL_EVENT_QUIT => return 0, // Standard exit
                C.SDL_EVENT_KEY_DOWN => switch (ev.key.key) {
                    C.SDLK_F10 => return 0, // Standard exit
                    C.SDLK_F5 => return 2, // Requested restart
                    C.SDLK_ESCAPE => {
                        // Ungrab mouse
                        if (C.SDL_GetWindowRelativeMouseMode(app.sdl.window)) {
                            _ = C.SDL_WarpMouseInWindow(app.sdl.window, sdl_state_t.screen_xlen / 2, sdl_state_t.screen_ylen / 2);
                            _ = C.SDL_SetWindowRelativeMouseMode(app.sdl.window, false) or unreachable;
                        }
                    },
                    C.SDLK_W => app.cam_pressed_zn = true,
                    C.SDLK_S => app.cam_pressed_zp = true,
                    C.SDLK_A => app.cam_pressed_xn = true,
                    C.SDLK_D => app.cam_pressed_xp = true,
                    C.SDLK_Q => app.cam_pressed_yn = true,
                    C.SDLK_SPACE => app.cam_pressed_yp = true,
                    else => {},
                },
                C.SDL_EVENT_KEY_UP => switch (ev.key.key) {
                    C.SDLK_W => app.cam_pressed_zn = false,
                    C.SDLK_S => app.cam_pressed_zp = false,
                    C.SDLK_A => app.cam_pressed_xn = false,
                    C.SDLK_D => app.cam_pressed_xp = false,
                    C.SDLK_Q => app.cam_pressed_yn = false,
                    C.SDLK_SPACE => app.cam_pressed_yp = false,
                    else => {},
                },
                C.SDL_EVENT_MOUSE_BUTTON_DOWN => switch (ev.button.button) {
                    C.SDL_BUTTON_LEFT => {
                        // Grab mouse
                        if (!C.SDL_GetWindowRelativeMouseMode(app.sdl.window)) {
                            _ = C.SDL_SetWindowRelativeMouseMode(app.sdl.window, true) or unreachable;
                        }
                    },
                    else => {},
                },
                C.SDL_EVENT_MOUSE_MOTION => {
                    if (C.SDL_GetWindowRelativeMouseMode(app.sdl.window)) {
                        const dots_per_360_deg: f32 = 1000 * 4;
                        const dx: f32 = ev.motion.xrel / dots_per_360_deg * (2.0 * 3.141593);
                        const dy: f32 = ev.motion.yrel / dots_per_360_deg * (2.0 * 3.141593);
                        app.mat_view = mat4f32.identity
                            .rotate(dx, .y)
                            .rotate(dy, .x)
                            .mul(app.mat_view);
                    }
                },
                else => {},
            }
        }
    }

    // Move camera
    const metres_per_second: f32 = 20.0;
    const dt: f32 = 1.0 / @as(f32, 60);
    const pspeed: f32 = metres_per_second * dt;
    const move_dir = vec3f32.v3(
        @as(f32, @intFromBool(app.cam_pressed_xp)) - @as(f32, @intFromBool(app.cam_pressed_xn)),
        @as(f32, @intFromBool(app.cam_pressed_yp)) - @as(f32, @intFromBool(app.cam_pressed_yn)),
        @as(f32, @intFromBool(app.cam_pressed_zp)) - @as(f32, @intFromBool(app.cam_pressed_zn)),
    );
    app.mat_view = mat4f32.identity.translate(move_dir.mul(pspeed).neg()).mul(app.mat_view);

    // Keep going!
    try app.io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);

    // Sync previous value
    {
        var avail: GL.GLuint = C.GL_FALSE;
        GL.GetQueryObjectuiv(app.aq_timer, .query_result_available, &avail);
        if (avail == C.GL_TRUE) {
            var elapsed: GL.GLuint = 0;
            GL.GetQueryObjectuiv(app.aq_timer, .query_result, &elapsed);
            //log.debug("time: {d:>10}", .{elapsed});
        }
    }

    return null;
}

fn compile_shader_program(options: struct {
    common: [:0]const u8,
    vertex: [:0]const u8,
    fragment: [:0]const u8,
}) !GL.program_ref_t {
    const shader_v = GL.CreateShader(.vertex);
    errdefer GL.DeleteShader(shader_v);
    const shader_f = GL.CreateShader(.fragment);
    errdefer GL.DeleteShader(shader_f);
    const program = GL.CreateProgram();
    errdefer GL.DeleteProgram(program);
    GL.ShaderSource(shader_v, 3, &.{
        options.common,
        "\n#line 1\n",
        options.vertex,
    }, null);
    GL.ShaderSource(shader_f, 3, &.{
        options.common,
        "\n#line 1\n",
        options.fragment,
    }, null);
    if (GL.GetError() != .none) return error.FailedEarly;
    GL.CompileShader(shader_v);
    if (GL.GetShaderi(shader_v, .compile_status) == .FALSE) {
        var buf: [4096:0]u8 = undefined;
        buf[0] = 0;
        GL.GetShaderInfoLog(shader_v, @sizeOf(@TypeOf(buf)), null, &buf);
        log.err("Error compiling vertex shader:\n{s}", .{@as([*:0]const u8, &buf)});
        return error.FailedVertexShader;
    }
    GL.CompileShader(shader_f);
    if (GL.GetShaderi(shader_f, .compile_status) == .FALSE) {
        var buf: [4096:0]u8 = undefined;
        buf[0] = 0;
        GL.GetShaderInfoLog(shader_f, @sizeOf(@TypeOf(buf)), null, &buf);
        log.err("Error compiling fragment shader:\n{s}", .{@as([*:0]const u8, &buf)});
        return error.FailedFragmentShader;
    }
    GL.AttachShader(program, shader_v);
    GL.AttachShader(program, shader_f);
    if (GL.GetError() != .none) return error.FailedAttach;
    GL.LinkProgram(program);
    if (GL.GetProgrami(program, .link_status) == .FALSE) {
        var buf: [4096:0]u8 = undefined;
        buf[0] = 0;
        GL.GetProgramInfoLog(program, @sizeOf(@TypeOf(buf)), null, &buf);
        log.err("Error linking program:\n{s}", .{@as([*:0]const u8, &buf)});
        return error.FailedLink;
    }
    GL.UseProgram(program);
    if (GL.GetError() != .none) return error.FailedUse;
    GL.UseProgram(.none);
    return program;
}
