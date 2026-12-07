//! OpenGL ES 3.0-based renderer.

const std = @import("std");
const log = std.log.scoped(.renderer);
const Io = std.Io;

const kame = @import("kame");

const C = @import("C");
const GL = @import("GL.zig");

const sdl_state_t = @import("sdl_state_t.zig");

//
// Variables
//
io: Io,
sdl: sdl_state_t,

//
// Interface
//
var app_data: @This() = undefined;
const app_interface_t = kame.supervised_app_t(.{
    .type_id = .renderer,
    .app_t = @This(),
    .msg_from_client_t = kame.msg_to_renderer_t,
    .msg_to_client_t = kame.msg_from_renderer_t,
});
var app_interface: app_interface_t = .{
    .app = &app_data,
    .vtable = &.{
        .app_init = app_init,
        .app_deinit = app_deinit,
        .app_tick = app_tick,
        .app_on_msg_from_client = app_on_msg_from_client,
    },
};

pub fn main(init: std.process.Init) !u8 {
    return try app_interface.run(init);
}

var sprog_test: GL.program_ref_t = .none;
var vbo_main: GL.buffer_ref_t = .none;
var vbo_index: GL.buffer_ref_t = .none;
// std140 layout required so it can be repurposed as a UBO
const va_main = [_](extern struct {
    v: [3]f32,
    vpad: [1]f32 = @splat(0.0),
    c: [3]f32,
    cpad: [1]f32 = @splat(0.0),
}){
    .{ .v = .{ -1.0, -1.0, -1.0 }, .c = .{ 1.0, 0.0, 0.0 } },
    .{ .v = .{ -1.0, 1.0, -1.0 }, .c = .{ 0.0, 0.0, 1.0 } },
    .{ .v = .{ 1.0, -1.0, -1.0 }, .c = .{ 0.0, 1.0, 0.0 } },
    .{ .v = .{ 1.0, 1.0, -1.0 }, .c = .{ 1.0, 0.0, 1.0 } },
    .{ .v = .{ -1.0, -1.0, 1.0 }, .c = .{ 0.7, 0.3, 0.3 } },
    .{ .v = .{ -1.0, 1.0, 1.0 }, .c = .{ 0.3, 0.3, 0.7 } },
    .{ .v = .{ 1.0, -1.0, 1.0 }, .c = .{ 0.3, 0.7, 0.3 } },
    .{ .v = .{ 1.0, 1.0, 1.0 }, .c = .{ 0.7, 0.3, 0.7 } },
};
const va_index = [_]i32{
    0, 1, 2, 3, 2, 1, // -Z
    2, 3, 6, 7, 6, 3, // +X
    4, 6, 5, 7, 5, 6, // +Z
    4, 5, 0, 1, 0, 5, // -X
    0, 2, 4, 6, 4, 2, // +Y
    1, 5, 3, 7, 3, 5, // +Y
};
var vao_main: GL.vao_ref_t = .none;
var vao_empty: GL.vao_ref_t = .none;

var aq_timer: GL.query_ref_t = .none;

//const znear = 3.96; // 2cm - TODO: Use this once I've found out how to get the depth range to behave
const znear = 0.02; // 2cm
const zfar = 200.0; // 200m
// 10^4 difference
var mat_proj = [4][4]f32{
    .{ @as(f32, sdl_state_t.screen_ylen) / @as(f32, sdl_state_t.screen_xlen), 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, zfar / (znear - zfar), -1.0 },
    .{ 0.0, 0.0, (znear * zfar) / (znear - zfar), 0.0 },
};
var mat_view = [4][4]f32{
    .{ 1.0, 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, 1.0, 0.0 },
    .{ 1.0, -1.7, -5.0, 1.0 },
};
var mat_model = [4][4]f32{
    .{ 1.0, 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, 1.0, 0.0 },
    .{ 0.0, 0.0, 0.0, 1.0 },
};

var ang_rot_z: f32 = 0.0;

fn on_gl_debug(source: GL.GLenum, typ: GL.GLenum, id: GL.GLuint, severity: GL.GLenum, length: GL.GLsizei, message: [*:0]const u8, ud: ?*const anyopaque) callconv(.c) void {
    _ = source;
    _ = typ;
    _ = id;
    _ = severity;
    _ = ud;
    log.debug("GL: {s}", .{@as([]const u8, message[0..@intCast(length)])});
}

fn app_on_msg_from_client(app: *@This(), client: *app_interface_t.client_t, msg: *const kame.msg_to_renderer_t) anyerror!void {
    _ = app;
    log.debug("msg from handler: {any}", .{msg});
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
        else => {}, // TODO!
    }
}

pub fn app_init(app: *@This(), init: std.process.Init) !void {
    app.* = .{
        .io = init.io,
        .sdl = undefined, // FILLED IN BELOW
    };
    app.sdl = try sdl_state_t.init();
    errdefer app.sdl.deinit();

    // Set up our OpenGL wrapper
    try GL.init_wrapper();

    // Set up a debug hook
    GL.DebugMessageCallback(on_gl_debug, null);

    // Compile and link a shader program
    sprog_test = try compile_shader_program(.{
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
    errdefer GL.DeleteProgram(sprog_test);

    // Set up VBOs (actually used as UBOs in the raytracer)
    var vbos: [2]GL.buffer_ref_t = @splat(.none);
    GL.GenBuffers(@intCast(vbos.len), &vbos);
    errdefer GL.DeleteBuffers(@intCast(vbos.len), &vbos);
    vbo_main = vbos[0];
    vbo_index = vbos[1];
    {
        GL.BindBuffer(.array, vbo_main);
        defer GL.BindBuffer(.array, .none);
        GL.BufferData(.array, @sizeOf(@TypeOf(va_main[0])) * va_main.len, &va_main, .static_draw);
    }
    {
        GL.BindBuffer(.element_array, vbo_index);
        defer GL.BindBuffer(.element_array, .none);
        GL.BufferData(.element_array, @sizeOf(@TypeOf(va_index[0])) * va_index.len, &va_index, .static_draw);
    }

    // Set up VAOs
    var vaos: [2]GL.vao_ref_t = @splat(.none);
    GL.GenVertexArrays(@intCast(vaos.len), &vaos);
    errdefer GL.DeleteVertexArrays(@intCast(vaos.len), &vaos);
    vao_main = vaos[0];
    vao_empty = vaos[1];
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

    // Set up query objects
    var aqs: [1]GL.query_ref_t = @splat(.none);
    GL.GenQueries(@intCast(aqs.len), &aqs);
    errdefer GL.DeleteQueries(@intCast(aqs.len), &aqs);
    aq_timer = aqs[0];

    if (GL.GetError() != .none) return error.FailedSetup;
}

pub fn app_deinit(app: *@This()) void {
    GL.DeleteProgram(sprog_test);

    app.sdl.deinit();
}

pub fn app_tick(app: *@This()) !?u8 {
    // Put something onto the screen
    GL.Enable(.depth_test);
    defer GL.Disable(.depth_test);
    GL.Enable(.cull_face);
    defer GL.Disable(.cull_face);
    GL.ClearColor(0.5, 0.0, 0.3, 0.0);
    GL.Clear(.mask(&.{ .color, .depth, .stencil }));
    {
        GL.BeginQuery(.time_elapsed, aq_timer);
        defer GL.EndQuery(.time_elapsed);
        GL.UseProgram(sprog_test);
        defer GL.UseProgram(.none);
        GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_proj")), 1, .FALSE, @ptrCast(&mat_proj));
        GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_view")), 1, .FALSE, @ptrCast(&mat_view));
        GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_model")), 1, .FALSE, @ptrCast(&mat_model));
        GL.Uniform1f(@intCast(GL.GetUniformLocation(sprog_test, "u_ang_rot_z")), ang_rot_z);

        GL.BindVertexArray(vao_main);
        defer GL.BindVertexArray(.none);
        GL.BindBuffer(.element_array, vbo_index);
        defer GL.BindBuffer(.element_array, .none);
        if (GL.GetError() != .none) return error.Shit;
        GL.DrawElements(.triangles, @intCast(va_index.len), .unsigned_int, 0);
        {
            const old_offs_x = mat_model[3][0];
            const old_offs_y = mat_model[3][1];
            defer mat_model[3][0] = old_offs_x;
            defer mat_model[3][1] = old_offs_y;
            mat_model[3][0] += 0.3;
            mat_model[3][1] += 0.3;
            GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_model")), 1, .FALSE, @ptrCast(&mat_model));
            GL.DrawElements(.triangles, @intCast(va_index.len), .unsigned_int, 0);
        }
    }
    try app.sdl.send_frame();
    if (GL.GetError() != .none) return error.FailedAtEnd;

    // Update
    ang_rot_z = @mod(ang_rot_z + (3.141593 * 2.0 / 60.0 / 3.0), 3.141593 * 2.0);
    {
        // currently doing a Y axis rotation for testing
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
                    C.SDLK_F5 => return 2, // Requested restart
                    else => {},
                },
                else => {},
            }
        }
    }

    // Keep going!
    try app.io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);

    // Sync previous value
    {
        var avail: GL.GLuint = C.GL_FALSE;
        GL.GetQueryObjectuiv(aq_timer, .query_result_available, &avail);
        if (avail == C.GL_TRUE) {
            var elapsed: GL.GLuint = 0;
            GL.GetQueryObjectuiv(aq_timer, .query_result, &elapsed);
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
