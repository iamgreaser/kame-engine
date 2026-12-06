//! OpenGL ES 3.0-based renderer.

const std = @import("std");
const log = std.log.scoped(.renderer);
const Io = std.Io;

const kade = @import("kade");

const C = @import("C");
const GL = @import("GL.zig");

const sdl_state_t = @import("sdl_state_t.zig");

var use_raytracing: bool = false;

//
// Variables
//
io: Io,
sdl: sdl_state_t,

//
// Interface
//
var app_data: @This() = undefined;
var app_interface: kade.supervised_app_t(.{
    .app_t = @This(),
}) = .{
    .app = &app_data,
    .vtable = &.{
        .app_init = app_init,
        .app_deinit = app_deinit,
        .app_tick = app_tick,
    },
};

pub fn main(init: std.process.Init) !u8 {
    return try app_interface.run(init);
}

var sprog_test: GL.program_ref_t = .none;
var sprog_test_rt: GL.program_ref_t = .none;
var vbo_main: GL.buffer_ref_t = .none;
// std140 layout required so it can be repurposed as a UBO
const va_main = [_](extern struct {
    v: [3]f32,
    vpad: [1]f32 = @splat(0.0),
    c: [3]f32,
    cpad: [1]f32 = @splat(0.0),
}){
    .{ .v = .{ -0.7, -0.5, 0.0 }, .c = .{ 0.0, 1.0, 0.0 } },
    .{ .v = .{ 0.7, -0.5, 0.0 }, .c = .{ 1.0, 0.0, 0.0 } },
    .{ .v = .{ 0.0, 0.8, 0.0 }, .c = .{ 0.0, 0.0, 1.0 } },
};
var vao_main: GL.vao_ref_t = .none;
var vao_empty: GL.vao_ref_t = .none;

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
    .{ 1.0, 0.0, -2.0, 1.0 },
};
var mat_model = [4][4]f32{
    .{ 1.0, 0.0, 0.0, 0.0 },
    .{ 0.0, 1.0, 0.0, 0.0 },
    .{ 0.0, 0.0, 1.0, 0.0 },
    .{ 0.0, 0.0, 0.0, 1.0 },
};

var ang_rot_z: f32 = 0.0;

pub fn app_init(app: *@This(), init: std.process.Init) !void {
    app.* = .{
        .io = init.io,
        .sdl = undefined, // FILLED IN BELOW
    };
    app.sdl = try sdl_state_t.init();
    errdefer app.sdl.deinit();

    // Set up our OpenGL wrapper
    try GL.init_wrapper();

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

    sprog_test_rt = try compile_shader_program(.{
        .common =
        \\#version 300 es
        \\#define vertex_max_count 256
        \\struct vertex_t {
        \\  highp vec3 i_std_position;
        \\  highp vec3 i_color;
        \\};
        \\uniform vertex_data {
        \\  vertex_t V[vertex_max_count];
        \\};
        ,
        .vertex =
        \\uniform highp mat4 u_mat_proj;
        \\uniform highp mat4 u_mat_view;
        \\uniform highp mat4 u_mat_model;
        \\uniform highp uint u_tri_count;
        \\out highp vec2 v_spos;
        \\out highp vec3 v_origin;
        \\out highp vec3 v_dir;
        \\void main() {
        \\  vec2 full_vmin = vec2(1.0);
        \\  vec2 full_vmax = vec2(-1.0);
        \\  for (uint ti = 0U; ti < u_tri_count; ti++) {
        \\    vec2 vmin = vec2(1.0);
        \\    vec2 vmax = vec2(-1.0);
        \\    for (uint vi_offs = 0U; vi_offs < 3U; vi_offs++) {
        \\      uint vi = (3U*ti) + vi_offs;
        \\      vec4 v = vec4(V[vi].i_std_position, 1.0);
        \\      v = u_mat_model * v;
        \\      v = u_mat_view * v;
        \\      v = u_mat_proj * v;
        \\      if (abs(v.w) >= 0.00001) {
        \\        v.xyz /= v.w;
        \\      } else {
        \\        v.xyz /= 0.00001;
        \\      }
        \\      vmin = min(vmin, v.xy);
        \\      vmax = max(vmax, v.xy);
        \\    }
        \\    // Only handle non-degenerate triangles
        \\    if (vmin.x < vmax.x && vmin.y < vmax.y) {
        \\      full_vmin = min(full_vmin, vmin);
        \\      full_vmax = max(full_vmax, vmax);
        \\    }
        \\  }
        \\  // If there's nothing to draw, don't draw it.
        \\  if (!(full_vmin.x < full_vmax.x && full_vmin.y < full_vmax.y)) {
        \\    full_vmin = vec2(2.0, 2.0);
        \\    full_vmax = full_vmin;
        \\  }
        \\  //full_vmin=vec2(-0.1);full_vmax=vec2(0.1);
        \\  if(false)full_vmin=vec2(-1.0);full_vmax=vec2(1.0);
        \\  vec2 spos = mix(full_vmin, full_vmax, bvec2((gl_VertexID&1)!=0,(gl_VertexID&2)!=0));
        \\  v_spos = spos;
        \\  v_origin = (inverse(u_mat_view) * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
        \\  v_dir = (inverse(u_mat_view) * vec4(spos*vec2(1.0/u_mat_proj[0][0], 1.0/u_mat_proj[1][1]), -1.0, 0.0)).xyz;
        \\  gl_Position = vec4(spos, 0.0, 1.0);
        \\  //gl_Position=vec4(1.0);
        \\}
        ,
        .fragment =
        \\precision highp float;
        \\uniform highp mat4 u_mat_proj;
        \\uniform highp mat4 u_mat_view;
        \\uniform highp mat4 u_mat_model;
        \\uniform highp uint u_tri_count;
        \\in highp vec2 v_spos;
        \\in highp vec3 v_origin;
        \\in highp vec3 v_dir;
        \\out lowp vec4 f_color;
        \\void main() {
        \\  mediump vec4 used_color = vec4(0.0, 0.0, 0.0, 0.0);
        \\  highp float used_time = 100.0;
        \\  for (uint ti = 0U; ti < u_tri_count; ti++) {
        \\    // Compute values in unison (not guaranteed, maybe I should use transform feedback instead)
        \\    highp vec3 cv[3];
        \\    for (uint vi_offs = 0U; vi_offs < 3U; vi_offs++) {
        \\      uint vi = (3U*ti) + vi_offs;
        \\      cv[vi_offs] = (u_mat_model * vec4(V[vi].i_std_position, 1.0)).xyz;
        \\    }
        \\    // Now compute different values per fragment
        \\    // Compute plane normal s.t. for all valid i, dot(plane, vec4(cv[i], 1.0)) == 0
        \\    vec3 plane_base = normalize(cross(cv[1] - cv[0], cv[2] - cv[0]));
        \\    vec4 plane = vec4(plane_base, -dot(plane_base, cv[0]));
        \\    // Project onto plane and ensure it's a forward hit
        \\    // Here we also prevent a divide by zero when it goes parallel (it doesn't crash, it just produces garbage)
        \\    float hit_dist = dot(plane, vec4(v_origin, 1.0));
        \\    float hit_cosang = -dot(plane, vec4(v_dir, 1.0));
        \\    if (abs(hit_cosang) < 0.001) continue; // if we aren't backface culling, this gets a bit complicated...
        \\    float hit_time = hit_dist / hit_cosang;
        \\    if (hit_time < 0.001) continue;
        \\    if (hit_time >= used_time) continue;
        \\    used_time = hit_time;
        \\    vec3 hit_pos = v_origin + (v_dir * hit_time);
        \\    // Compute barycentric coordinates
        \\    // u = un-normalised
        \\    // sorry, this is kinda disgusting
        \\    vec3 ud1 = cv[1] - cv[0];
        \\    vec3 ud2 = cv[2] - cv[0];
        \\    vec3 dh = hit_pos - cv[0];
        \\    vec3 d1 = ud1 / dot(ud1,ud1);
        \\    vec3 d2 = ud2 / dot(ud2,ud2);
        \\    mat2 ibm = inverse(mat2(
        \\      vec2(dot(d1,ud1),dot(d2,ud1)),
        \\      vec2(dot(d1,ud2),dot(d2,ud2))));
        \\    vec2 b2 = ibm * vec2(dot(d1,dh), dot(d2,dh));
        \\    vec3 b = vec3(1.0-dot(b2,vec2(1.0)), b2);
        \\    // Clip if out of range
        \\    if (any(lessThan(b, vec3(0.0)))) continue;
        \\    // Building a grid for now so I can see if this is actually hitting stuff correctly...
        \\    //b.yz=mod(b.yz*8.0,1.0);b.x=1.0-b.y-b.z;
        \\    b.yz=mod(b.yz,1.0);b.x=1.0-b.y-b.z;
        \\    mat3 cm = mat3(
        \\      V[(3U*ti)+0U].i_color,
        \\      V[(3U*ti)+1U].i_color,
        \\      V[(3U*ti)+2U].i_color);
        \\    used_color = vec4(cm * b, 1.0);
        \\    // if (min(b.x, min(b.y, b.z)) <= 0.05) used_color = vec4(vec3(0.0), 1.0); // outline
        \\    //used_color=vec4(vec3(dot(b,vec3(0.5))),1.0);
        \\    //used_color=vec4(vec3(1.0),1.0);
        \\    //used_color=vec4(mod(hit_pos, vec3(1.0)),1.0);
        \\  }
        \\  if (used_color.a < 1.0/256.0) discard;
        \\  f_color = used_color;
        \\  vec2 depth_fraction = (u_mat_proj * vec4(0.0, 0.0, -used_time/length(v_dir), 1.0)).zw;
        \\  gl_FragDepth = depth_fraction[0] / depth_fraction[1];
        \\}
        ,
    });
    errdefer GL.DeleteProgram(sprog_test_rt);

    // Set up VBOs (actually used as a UBO)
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
    var vaos: [2]GL.vao_ref_t = @splat(.none);
    GL.GenVertexArrays(@intCast(vaos.len), &vaos);
    errdefer GL.DeleteVertexArrays(@intCast(vaos.len), &vaos);
    vao_main = vaos[0];
    vao_empty = vaos[0];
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

pub fn app_deinit(app: *@This()) void {
    GL.DeleteProgram(sprog_test);

    app.sdl.deinit();
}

pub fn app_tick(app: *@This()) !?u8 {
    // Put something onto the screen
    GL.Enable(.depth_test);
    defer GL.Disable(.depth_test);
    GL.ClearColor(0.5, 0.0, 0.3, 0.0);
    GL.Clear(.mask(&.{ .color, .depth, .stencil }));
    {
        if (!use_raytracing) {
            // Standard version
            GL.UseProgram(sprog_test);
            defer GL.UseProgram(.none);
            GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_proj")), 1, .FALSE, @ptrCast(&mat_proj));
            GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_view")), 1, .FALSE, @ptrCast(&mat_view));
            GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_model")), 1, .FALSE, @ptrCast(&mat_model));
            GL.Uniform1f(@intCast(GL.GetUniformLocation(sprog_test, "u_ang_rot_z")), ang_rot_z);

            GL.BindVertexArray(vao_main);
            defer GL.BindVertexArray(.none);
            GL.DrawArrays(.triangles, 0, @intCast(va_main.len));
            {
                const old_offs = mat_view[3][0];
                defer mat_view[3][0] = old_offs;
                mat_view[3][0] += 0.3;
                GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test, "u_mat_view")), 1, .FALSE, @ptrCast(&mat_view));
                GL.DrawArrays(.triangles, 0, @intCast(va_main.len));
            }
        } else {
            // UBO version
            GL.UseProgram(sprog_test_rt);
            defer GL.UseProgram(.none);
            GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test_rt, "u_mat_proj")), 1, .FALSE, @ptrCast(&mat_proj));
            GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test_rt, "u_mat_view")), 1, .FALSE, @ptrCast(&mat_view));
            GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test_rt, "u_mat_model")), 1, .FALSE, @ptrCast(&mat_model));
            GL.Uniform1f(@intCast(GL.GetUniformLocation(sprog_test_rt, "u_ang_rot_z")), ang_rot_z);
            GL.Uniform1ui(@intCast(GL.GetUniformLocation(sprog_test_rt, "u_tri_count")), @intCast(@divExact(va_main.len, 3)));

            GL.BindVertexArray(vao_empty);
            defer GL.BindVertexArray(.none);
            GL.BindBufferBase(.uniform, 0, vbo_main);
            defer GL.BindBufferBase(.uniform, 0, .none);
            GL.UniformBlockBinding(sprog_test_rt, GL.GetUniformBlockIndex(sprog_test_rt, "vertex_data"), 0);
            GL.DrawArrays(.triangle_strip, 0, 4);
            {
                const old_offs = mat_view[3][0];
                defer mat_view[3][0] = old_offs;
                mat_view[3][0] += 0.3;
                GL.UniformMatrix4fv(@intCast(GL.GetUniformLocation(sprog_test_rt, "u_mat_view")), 1, .FALSE, @ptrCast(&mat_view));
                GL.DrawArrays(.triangle_strip, 0, 4);
            }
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
                    // ZIG 0.17.1 BUG: These segfault under -fincremental unless I have the log line. TODO: Diagnose and report!
                    C.SDLK_1 => {
                        log.info("Selected renderer: Rasteriser", .{});
                        use_raytracing = false;
                    },
                    C.SDLK_2 => {
                        log.info("Selected renderer: Raytracer", .{});
                        use_raytracing = true;
                    },
                    else => {},
                },
                else => {},
            }
        }
    }

    // Keep going!
    try app.io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);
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
