//! Linear algebra types and routines.

// f32 (GLSL: vecN)
pub const vec2f32 = vec_t(f32, 2);
pub const vec3f32 = vec_t(f32, 3);
pub const vec4f32 = vec_t(f32, 4);

// f64 (GLSL: dvecN, but that's not supported in unextended OpenGL ES 3.0, so this is for CPU-side calculations only)
pub const vec2f64 = vec_t(f64, 2);
pub const vec3f64 = vec_t(f64, 3);
pub const vec4f64 = vec_t(f64, 4);

// f32 (GLSL: mat_t(f32, C, R) becomes matCxR, or matN if we can let N = C = R)
pub const mat2x2f32 = mat_t(f32, 2, 2);
pub const mat2x3f32 = mat_t(f32, 2, 3);
pub const mat2x4f32 = mat_t(f32, 2, 4);
pub const mat3x2f32 = mat_t(f32, 3, 2);
pub const mat3x3f32 = mat_t(f32, 3, 3);
pub const mat3x4f32 = mat_t(f32, 3, 4);
pub const mat4x2f32 = mat_t(f32, 4, 2);
pub const mat4x3f32 = mat_t(f32, 4, 3);
pub const mat4x4f32 = mat_t(f32, 4, 4);
pub const mat2f32 = mat2x2f32;
pub const mat3f32 = mat3x3f32;
pub const mat4f32 = mat4x4f32;

/// Generic vector type. Not all functions are available for all types and sizes.
pub fn vec_t(comptime T: type, comptime N: u8) type {
    if (@typeInfo(T) != .float and @typeInfo(T) != .int) @compileError("vectors must be ints or floats");
    if (N < 1) @compileError("vector size must be positive");
    return extern struct {
        const Self = @This();
        a: [N]T,
        //
    };
}

/// Generic vector type. Not all functions are available for all types and sizes.
pub fn mat_t(comptime T: type, comptime C: u8, comptime R: u8) type {
    if (@typeInfo(T) != .float) @compileError("matrices must be real (that is, the type must be a float)");
    if (C < 1) @compileError("column count must be positive");
    if (R < 1) @compileError("row count must be positive");
    return extern struct {
        const Self = @This();
        a: [C][R]T,
        /// Identity matrix. Only available for square matrices.
        pub const identity = if (C != R)
            @compileError("non-square matrices do not have an identity")
        else result: {
            var m: Self = .{ .a = @splat(@splat(0)) };
            for (0..C) |i| m.a[i][i] = 1;
            break :result m;
        };
    };
}
