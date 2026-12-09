//! OpenGL ES 3.0 wrapper.

const std = @import("std");
const log = std.log.scoped(.GL);
const Io = std.Io;

const C = @import("C");

pub fn init_wrapper() !void {
    inline for (
        @typeInfo(@This()).@"struct".decl_names,
    ) |di_name| {
        const di_type = @TypeOf(@field(@This(), di_name));
        switch (@typeInfo(di_type)) {
            .pointer => |p| {
                if (p.size == .one and @typeInfo(p.child) == .@"fn") {
                    const used_name = "gl" ++ if (di_name[0] == '_') di_name[1..] else di_name;
                    //log.debug("loading GL function {s}", .{used_name});
                    @field(@This(), di_name) = @ptrCast(C.SDL_GL_GetProcAddress(used_name) orelse {
                        log.err("Could not get GL procedure address for {s}", .{used_name});
                        return error.Failed;
                    });
                }
            },
            else => {},
        }
    }
    //
}

pub const GLbitfield = C.GLbitfield;
pub const GLboolean = enum(C.GLboolean) {
    TRUE = C.GL_TRUE,
    FALSE = C.GL_FALSE,
};
pub const GLboolean_int = enum(C.GLint) {
    TRUE = C.GL_TRUE,
    FALSE = C.GL_FALSE,
};
//pub const GLchar = C.GLchar;
pub const GLchar = u8;
pub const GLenum = C.GLenum;
pub const GLfloat = C.GLfloat;
pub const GLint = C.GLint;
pub const GLintptr = C.GLintptr;
pub const GLsizei = C.GLsizei;
pub const GLsizeiptr = C.GLsizeiptr;
pub const GLuint = C.GLuint;

// Signature actually defined in GLES3.0 2.9.1 Transferring Array Elements, but this is fundamental to the general operation of things.
// The only one that defaults to true is GL_DITHER.
pub const enable_t = enum(GLenum) {
    blend = C.GL_BLEND, // false 4.1.7
    cull_face = C.GL_CULL_FACE, // false 3.6.1
    depth_test = C.GL_DEPTH_TEST, // false 4.1.5
    dither = C.GL_DITHER, // TRUE 4.1.9
    polygon_offset_fill = C.GL_POLYGON_OFFSET_FILL, // false 3.6.2
    primitive_restart_fixed_index = C.GL_PRIMITIVE_RESTART_FIXED_INDEX, // false 2.9.1
    rasterizer_discard = C.GL_RASTERIZER_DISCARD, // false 3.1
    sample_alpha_to_coverage = C.GL_SAMPLE_ALPHA_TO_COVERAGE, // false 4.1.3
    sample_coverage = C.GL_SAMPLE_COVERAGE, // false 4.1.3
    scissor_test = C.GL_SCISSOR_TEST, // false 4.1.2
    stencil_test = C.GL_STENCIL_TEST, // false 4.1.4
};
pub var Enable: *const fn (enable_t) callconv(.c) void = undefined;
pub var Disable: *const fn (enable_t) callconv(.c) void = undefined;

// GLES3.0 2.5 GL Errors
pub const gl_error_t = enum(GLenum) {
    none = 0,
    invalid_enum = C.GL_INVALID_ENUM,
    invalid_value = C.GL_INVALID_VALUE,
    invalid_operation = C.GL_INVALID_OPERATION,
    invalid_framebuffer_operation = C.GL_INVALID_FRAMEBUFFER_OPERATION,
    out_of_memory = C.GL_OUT_OF_MEMORY,
    _, // Exhaustive, to allow for extensions
};
pub var GetError: *const fn () callconv(.c) gl_error_t = undefined;

// GLES3.0 2.7.1 Primitive Types
pub const primitive_type_t = enum(GLenum) {
    points = C.GL_POINTS,
    line_strip = C.GL_LINE_STRIP,
    line_loop = C.GL_LINE_LOOP,
    lines = C.GL_LINES,
    triangle_strip = C.GL_TRIANGLE_STRIP,
    triangle_fan = C.GL_TRIANGLE_FAN,
    triangles = C.GL_TRIANGLES,
};
pub const primitive_type_single_t = enum(GLenum) {
    points = C.GL_POINTS,
    lines = C.GL_LINES,
    triangles = C.GL_TRIANGLES,
};

// GLES3.0 2.9 Vertex Arrays
// last entry is actually a pointer, but because we're only using buffer objects, it's actually actually a pointer-width unsigned integer
pub const float_attrib_elem_type_t = enum(GLenum) {
    byte = C.GL_BYTE,
    ubyte = C.GL_UNSIGNED_BYTE,
    short = C.GL_SHORT,
    ushort = C.GL_UNSIGNED_SHORT,
    int = C.GL_INT,
    uint = C.GL_UNSIGNED_INT,
    // Not supporting `fixed` / GL_FIXED.
    float = C.GL_FLOAT,
    half = C.GL_HALF_FLOAT,
    packed_int_2_10_10_10_rev = C.GL_INT_2_10_10_10_REV,
    packed_uint_2_10_10_10_rev = C.GL_UNSIGNED_INT_2_10_10_10_REV,
};
pub const int_attrib_elem_type_t = enum(GLenum) {
    byte = C.GL_BYTE,
    ubyte = C.GL_UNSIGNED_BYTE,
    short = C.GL_SHORT,
    ushort = C.GL_UNSIGNED_SHORT,
    int = C.GL_INT,
    uint = C.GL_UNSIGNED_INT,
};
pub var VertexAttribPointer: *const fn (GLuint, GLint, float_attrib_elem_type_t, GLboolean, GLsizei, usize) callconv(.c) void = undefined;
pub var VertexAttribIPointer: *const fn (GLuint, GLint, int_attrib_elem_type_t, GLsizei, usize) callconv(.c) void = undefined;
pub var EnableVertexAttribArray: *const fn (GLuint) callconv(.c) void = undefined;
pub var DisableVertexAttribArray: *const fn (GLuint) callconv(.c) void = undefined;

// GLES3.0 2.9.3 Drawing Commands
pub var DrawArrays: *const fn (primitive_type_t, GLint, GLsizei) callconv(.c) void = undefined;
// last entry is actually a pointer, but because we're only using buffer objects, it's actually actually a pointer-width unsigned integer
pub const element_type_t = enum(GLenum) {
    unsigned_byte = C.GL_UNSIGNED_BYTE,
    unsigned_short = C.GL_UNSIGNED_SHORT,
    unsigned_int = C.GL_UNSIGNED_INT,
};
pub var DrawElements: *const fn (primitive_type_t, GLsizei, element_type_t, usize) callconv(.c) void = undefined;

// GLES3.0 2.10 Buffer Objects
pub const buffer_ref_t = packed struct(GLuint) {
    v: GLuint,
    pub const none = @This(){ .v = 0 };
};
pub var GenBuffers: *const fn (GLsizei, [*]buffer_ref_t) callconv(.c) void = undefined;
pub var DeleteBuffers: *const fn (GLsizei, [*]const buffer_ref_t) callconv(.c) void = undefined;

// GLES3.0 2.10.1 Creating and Binding Buffer Objects
pub const buffer_target_t = enum(GLenum) {
    array = C.GL_ARRAY_BUFFER, // 2.10.6.?
    copy_read = C.GL_COPY_READ_BUFFER, // 2.10.5.?
    copy_write = C.GL_COPY_WRITE_BUFFER, // 2.10.5.?
    element_array = C.GL_ELEMENT_ARRAY_BUFFER, // 2.10.7.?
    pixel_pack = C.GL_PIXEL_PACK_BUFFER, // 4.3.2.?, 6.1.?
    pixel_unpack = C.GL_PIXEL_UNPACK_BUFFER, // 3.7.?
    transform_feedback = C.GL_TRANSFORM_FEEDBACK_BUFFER, // 2.15.?
    uniform = C.GL_UNIFORM_BUFFER, // 2.12.6.2.?
};
pub const based_buffer_target_t = enum(GLenum) {
    transform_feedback = C.GL_TRANSFORM_FEEDBACK_BUFFER, // 2.15.?
    uniform = C.GL_UNIFORM_BUFFER, // 2.12.6.2.?
};
pub var BindBuffer: *const fn (buffer_target_t, buffer_ref_t) callconv(.c) void = undefined;

// GLES3.0 2.10.1.1 Binding Buffer Objects to Indexed Targets
pub var BindBufferRange: *const fn (based_buffer_target_t, GLuint, buffer_ref_t, GLintptr, GLsizeiptr) callconv(.c) void = undefined;
pub var BindBufferBase: *const fn (based_buffer_target_t, GLuint, buffer_ref_t) callconv(.c) void = undefined;

// GLES3.0 2.10.2 Creating Buffer Object Data Stores
pub const buffer_usage_t = enum(GLenum) {
    stream_draw = C.GL_STREAM_DRAW,
    stream_read = C.GL_STREAM_READ,
    stream_copy = C.GL_STREAM_COPY,
    static_draw = C.GL_STATIC_DRAW,
    static_read = C.GL_STATIC_READ,
    static_copy = C.GL_STATIC_COPY,
    dynamic_draw = C.GL_DYNAMIC_DRAW,
    dynamic_read = C.GL_DYNAMIC_READ,
    dynamic_copy = C.GL_DYNAMIC_COPY,
};
pub var BufferData: *const fn (buffer_target_t, GLsizeiptr, ?*const anyopaque, buffer_usage_t) callconv(.c) void = undefined;
pub var BufferSubData: *const fn (buffer_target_t, GLintptr, GLsizeiptr, *const anyopaque) callconv(.c) void = undefined;

// GLES3.0 2.11 Vertex Array Objects
pub const vao_ref_t = packed struct(GLuint) {
    v: GLuint,
    pub const none = @This(){ .v = 0 };
};
pub var GenVertexArrays: *const fn (GLsizei, [*]vao_ref_t) callconv(.c) void = undefined;
pub var DeleteVertexArrays: *const fn (GLsizei, [*]const vao_ref_t) callconv(.c) void = undefined;
pub var BindVertexArray: *const fn (vao_ref_t) callconv(.c) void = undefined;

// GLES3.0 2.12.1 Shader Objects
pub const shader_type_t = enum(GLenum) {
    vertex = C.GL_VERTEX_SHADER,
    fragment = C.GL_FRAGMENT_SHADER,
    _,
};
pub const shader_ref_t = packed struct(GLuint) { v: GLuint };
pub var CreateShader: *const fn (shader_type_t) callconv(.c) shader_ref_t = undefined;
pub var ShaderSource: *const fn (shader_ref_t, GLsizei, [*]const [*:0]const GLchar, ?*GLint) callconv(.c) void = undefined;
pub var CompileShader: *const fn (shader_ref_t) callconv(.c) void = undefined;
pub var ReleaseShaderCompiler: *const fn () callconv(.c) void = undefined;
pub var DeleteShader: *const fn (shader_ref_t) callconv(.c) void = undefined;

// GLES3.0 2.12.3 Program Objects
pub const program_ref_t = packed struct(GLuint) {
    v: GLuint,
    pub const none = @This(){ .v = 0 };
};
pub var CreateProgram: *const fn () callconv(.c) program_ref_t = undefined;
pub var AttachShader: *const fn (program_ref_t, shader_ref_t) callconv(.c) void = undefined;
pub var LinkProgram: *const fn (program_ref_t) callconv(.c) void = undefined;
pub var UseProgram: *const fn (program_ref_t) callconv(.c) void = undefined;
pub var DeleteProgram: *const fn (program_ref_t) callconv(.c) void = undefined;

// GLES3.0 2.12.5 Vertex Attributes
pub var GetAttribLocation: *const fn (program_ref_t, [*:0]const GLchar) callconv(.c) GLint = undefined;
pub var BindAttribLocation: *const fn (program_ref_t, GLuint, [*:0]const GLchar) callconv(.c) void = undefined;

// GLES3.0 2.12.6 Uniform Variables
pub var GetUniformLocation: *const fn (program_ref_t, [*:0]const GLchar) callconv(.c) GLint = undefined;
pub var GetUniformBlockIndex: *const fn (program_ref_t, [*:0]const GLchar) callconv(.c) GLuint = undefined;

// GLES3.0 2.12.6.1 Loading Uniform Variables In The Default Uniform Block
pub var Uniform1f: *const fn (GLint, GLfloat) callconv(.c) void = undefined;
pub var Uniform2f: *const fn (GLint, GLfloat, GLfloat) callconv(.c) void = undefined;
pub var Uniform3f: *const fn (GLint, GLfloat, GLfloat, GLfloat) callconv(.c) void = undefined;
pub var Uniform4f: *const fn (GLint, GLfloat, GLfloat, GLfloat, GLfloat) callconv(.c) void = undefined;
pub var Uniform1fv: *const fn (GLint, GLsizei, [*]const GLfloat) callconv(.c) void = undefined;
pub var Uniform2fv: *const fn (GLint, GLsizei, [*]const GLfloat) callconv(.c) void = undefined;
pub var Uniform3fv: *const fn (GLint, GLsizei, [*]const GLfloat) callconv(.c) void = undefined;
pub var Uniform4fv: *const fn (GLint, GLsizei, [*]const GLfloat) callconv(.c) void = undefined;
pub var Uniform1i: *const fn (GLint, GLint) callconv(.c) void = undefined;
pub var Uniform2i: *const fn (GLint, GLint, GLint) callconv(.c) void = undefined;
pub var Uniform3i: *const fn (GLint, GLint, GLint, GLint) callconv(.c) void = undefined;
pub var Uniform4i: *const fn (GLint, GLint, GLint, GLint, GLint) callconv(.c) void = undefined;
pub var Uniform1iv: *const fn (GLint, GLsizei, [*]const GLint) callconv(.c) void = undefined;
pub var Uniform2iv: *const fn (GLint, GLsizei, [*]const GLint) callconv(.c) void = undefined;
pub var Uniform3iv: *const fn (GLint, GLsizei, [*]const GLint) callconv(.c) void = undefined;
pub var Uniform4iv: *const fn (GLint, GLsizei, [*]const GLint) callconv(.c) void = undefined;
pub var Uniform1ui: *const fn (GLint, GLuint) callconv(.c) void = undefined;
pub var Uniform2ui: *const fn (GLint, GLuint, GLuint) callconv(.c) void = undefined;
pub var Uniform3ui: *const fn (GLint, GLuint, GLuint, GLuint) callconv(.c) void = undefined;
pub var Uniform4ui: *const fn (GLint, GLuint, GLuint, GLuint, GLuint) callconv(.c) void = undefined;
pub var Uniform1uiv: *const fn (GLint, GLsizei, [*]const GLuint) callconv(.c) void = undefined;
pub var Uniform2uiv: *const fn (GLint, GLsizei, [*]const GLuint) callconv(.c) void = undefined;
pub var Uniform3uiv: *const fn (GLint, GLsizei, [*]const GLuint) callconv(.c) void = undefined;
pub var Uniform4uiv: *const fn (GLint, GLsizei, [*]const GLuint) callconv(.c) void = undefined;
pub var UniformMatrix2fv: *const fn (GLint, GLsizei, GLboolean, [*]const GLfloat) callconv(.c) void = undefined;
pub var UniformMatrix3fv: *const fn (GLint, GLsizei, GLboolean, [*]const GLfloat) callconv(.c) void = undefined;
pub var UniformMatrix4fv: *const fn (GLint, GLsizei, GLboolean, [*]const GLfloat) callconv(.c) void = undefined;

// GLES3.0 2.12.6.5 Uniform Buffer Object Bindings
pub var UniformBlockBinding: *const fn (program_ref_t, GLuint, GLuint) callconv(.c) void = undefined;

// GLES3.0 2.12.8 Output Variables
pub var TransformFeedbackVaryings: *const fn (program_ref_t, GLsizei, [*]const [*:0]const u8, transform_feedback_buffer_mode_t) callconv(.c) void = undefined;

// GLES3.0 2.14 Asynchronous Queries
pub const query_ref_t = packed struct(GLuint) {
    v: GLuint,
    pub const none = @This(){ .v = 0 };
};
pub var GenQueries: *const fn (GLsizei, [*]query_ref_t) callconv(.c) void = undefined;
pub var DeleteQueries: *const fn (GLsizei, [*]const query_ref_t) callconv(.c) void = undefined;

pub const query_target_t = enum(GLenum) {
    // REQUIRES ARB_timer_query
    // Fun fact, ARB_timer_query used to give me some grief when I was using FreeBSD, as it was literally the only thing preventing me from using OpenGL 3.3, I was stuck on OpenGL 3.2.
    // Something about it not being supported on the version of the kernel-side driver at the time.
    // So what I did was I disabled the requirement for the function to exist, and that gave me OpenGL 3.3 (as long as you didn't try to use any timer queries).
    // Thankfully, it seems nothing really uses it...?
    time_elapsed = C.GL_TIME_ELAPSED,
};
pub var BeginQuery: *const fn (query_target_t, query_ref_t) callconv(.c) void = undefined;
pub var EndQuery: *const fn (query_target_t) callconv(.c) void = undefined;

// GLES3.0 2.15.1 Transform Feedback Objects
pub const transform_feedback_ref_t = packed struct(GLuint) {
    v: GLuint,
    pub const none = @This(){ .v = 0 };
};
pub var GenTransformFeedbacks: *const fn (GLsizei, [*]transform_feedback_ref_t) callconv(.c) void = undefined;
pub var DeleteTransformFeedbacks: *const fn (GLsizei, [*]const transform_feedback_ref_t) callconv(.c) void = undefined;
pub const transform_feedback_target_t = enum(GLenum) {
    transform_feedback = C.GL_TRANSFORM_FEEDBACK,
};
pub var BindTransformFeedback: *const fn (transform_feedback_target_t, transform_feedback_ref_t) callconv(.c) void = undefined;

// GLES3.0 2.15.2 Transform Feedback Primitive Capture
pub var BeginTransformFeedback: *const fn (primitive_type_single_t) callconv(.c) void = undefined;
pub var EndTransformFeedback: *const fn () callconv(.c) void = undefined;
pub var PauseTransformFeedback: *const fn () callconv(.c) void = undefined;
pub var ResumeTransformFeedback: *const fn () callconv(.c) void = undefined;

// GLES3.0 3.6.1 Basic Polygon Rasterization
pub const front_face_t = enum(GLenum) {
    ccw = C.GL_CCW,
    cw = C.GL_CW,
};
pub const cull_face_t = enum(GLenum) {
    front = C.GL_FRONT,
    back = C.GL_BACK,
    front_and_back = C.GL_FRONT_AND_BACK,
};
pub var FrontFace: *const fn (front_face_t) callconv(.c) void = undefined;
pub var CullFace: *const fn (cull_face_t) callconv(.c) void = undefined;

// GLES3.0 4.2.3 Clearing the Buffers
pub const clear_mask_t = packed struct(GLbitfield) {
    v: GLbitfield,
    pub const elem_t = enum(GLbitfield) {
        color = C.GL_COLOR_BUFFER_BIT,
        depth = C.GL_DEPTH_BUFFER_BIT,
        stencil = C.GL_STENCIL_BUFFER_BIT,
    };
    pub inline fn mask(comptime elems: []const elem_t) @This() {
        var v = @This(){ .v = 0 };
        inline for (elems) |e| {
            switch (e) {
                inline else => |ct_e| v.v |= @backingInt(ct_e),
            }
        }
        return v;
    }
};
pub var Clear: *const fn (clear_mask_t) callconv(.c) void = undefined;
pub var ClearColor: *const fn (GLfloat, GLfloat, GLfloat, GLfloat) callconv(.c) void = undefined;
pub var ClearDepthf: *const fn (GLfloat) callconv(.c) void = undefined;
pub var ClearStencil: *const fn (GLint) callconv(.c) void = undefined;

// GLES3.0 6.1.7 Asynchronous Queries
pub const query_iv_target_t = enum(GLenum) {
    any_samples_passed = C.GL_ANY_SAMPLES_PASSED,
    any_samples_passed_conservative = C.GL_ANY_SAMPLES_PASSED_CONSERVATIVE,
    transform_feedback_primitives_written = C.GL_TRANSFORM_FEEDBACK_PRIMITIVES_WRITTEN,
    // REQUIRES ARB_timer_query
    time_elapsed = C.GL_TIME_ELAPSED,
    timestamp = C.GL_TIMESTAMP,
};
pub const query_pname_t = enum(GLenum) {
    current_query = C.GL_CURRENT_QUERY,
};
pub var GetQueryiv: *const fn (query_iv_target_t, query_pname_t, *GLint) callconv(.c) void = undefined;
pub const query_object_pname_t = enum(GLenum) {
    query_result = C.GL_QUERY_RESULT,
    query_result_available = C.GL_QUERY_RESULT_AVAILABLE,
};
pub var GetQueryObjectuiv: *const fn (query_ref_t, query_object_pname_t, *GLuint) callconv(.c) void = undefined;

// GLES3.0 6.1.12 Shader and Program Queries
pub const shader_iv_pname_t = enum(GLenum) {
    shader_type = C.GL_SHADER_TYPE,
    compile_status = C.GL_COMPILE_STATUS,
    info_log_length = C.GL_INFO_LOG_LENGTH,
    shader_source_length = C.GL_SHADER_SOURCE_LENGTH,

    pub fn result_type(comptime self: @This()) type {
        return switch (self) {
            .shader_type => shader_type_t,
            .compile_status => GLboolean_int,
            .info_log_length, .shader_source_length => GLint,
        };
    }
};
pub var _GetShaderiv: *const fn (shader_ref_t, shader_iv_pname_t, *GLint) callconv(.c) void = undefined;
pub fn GetShaderiv(shader: shader_ref_t, comptime pname: shader_iv_pname_t, result: *pname.result_type()) void {
    _GetShaderiv(shader, pname, @ptrCast(result));
}
// helper function
pub fn GetShaderi(shader: shader_ref_t, comptime pname: shader_iv_pname_t) pname.result_type() {
    var result: GLint = undefined;
    _GetShaderiv(shader, pname, &result);
    return @as(*pname.result_type(), @ptrCast(&result)).*;
}

pub const transform_feedback_buffer_mode_t = enum(GLenum) {
    separate_attribs = C.GL_SEPARATE_ATTRIBS,
    interleaved_attribs = C.GL_INTERLEAVED_ATTRIBS,
};
pub const program_iv_pname_t = enum(GLenum) {
    delete_status = C.GL_DELETE_STATUS,
    link_status = C.GL_LINK_STATUS,
    validate_status = C.GL_VALIDATE_STATUS,
    info_log_length = C.GL_INFO_LOG_LENGTH,
    attached_shaders = C.GL_ATTACHED_SHADERS,
    active_attributes = C.GL_ACTIVE_ATTRIBUTES,
    active_attribute_max_length = C.GL_ACTIVE_ATTRIBUTE_MAX_LENGTH,
    active_uniforms = C.GL_ACTIVE_UNIFORMS,
    active_uniform_max_length = C.GL_ACTIVE_UNIFORM_MAX_LENGTH,
    transform_feedback_buffer_mode = C.GL_TRANSFORM_FEEDBACK_BUFFER_MODE,
    transform_feedback_varyings = C.GL_TRANSFORM_FEEDBACK_VARYINGS,
    transform_feedback_varying_max_length = C.GL_TRANSFORM_FEEDBACK_VARYING_MAX_LENGTH,
    active_uniform_blocks = C.GL_ACTIVE_UNIFORM_BLOCKS,
    active_uniform_block_max_name_length = C.GL_ACTIVE_UNIFORM_BLOCK_MAX_NAME_LENGTH,
    program_binary_retrievable_hint = C.GL_PROGRAM_BINARY_RETRIEVABLE_HINT,

    pub fn result_type(comptime self: @This()) type {
        return switch (self) {
            // Enums
            .transform_feedback_buffer_mode => transform_feedback_buffer_mode_t,
            // Booleans
            .delete_status,
            .link_status,
            .validate_status,
            .program_binary_retrievable_hint,
            => GLboolean_int,
            // Integers
            .info_log_length,
            .attached_shaders,
            .active_attributes,
            .active_attribute_max_length,
            .active_uniforms,
            .active_uniform_max_length,
            .transform_feedback_varyings,
            .transform_feedback_varying_max_length,
            .active_uniform_blocks,
            .active_uniform_block_max_name_length,
            => GLint,
        };
    }
};
pub var _GetProgramiv: *const fn (program_ref_t, program_iv_pname_t, *GLint) callconv(.c) void = undefined;
pub fn GetProgramiv(program: program_ref_t, comptime pname: program_iv_pname_t, result: *pname.result_type()) void {
    _GetProgramiv(program, pname, @ptrCast(result));
}
// helper function
pub fn GetProgrami(program: program_ref_t, comptime pname: program_iv_pname_t) pname.result_type() {
    var result: GLint = undefined;
    _GetProgramiv(program, pname, &result);
    return @as(*pname.result_type(), @ptrCast(&result)).*;
}

pub var GetShaderInfoLog: *const fn (shader_ref_t, GLsizei, ?*GLsizei, [*:0]u8) callconv(.c) void = undefined;
pub var GetProgramInfoLog: *const fn (program_ref_t, GLsizei, ?*GLsizei, [*:0]u8) callconv(.c) void = undefined;

// KHR_debug
pub const DEBUGPROC = *const fn (GLenum, GLenum, GLuint, GLenum, GLsizei, [*:0]const u8, ?*const anyopaque) callconv(.c) void;
pub var DebugMessageCallback: *const fn (DEBUGPROC, ?*const anyopaque) callconv(.c) void = undefined;
