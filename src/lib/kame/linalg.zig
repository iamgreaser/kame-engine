//! Linear algebra types and routines.
//!
//! WARNING: Matrices are stored as columns of rows! This means that the following code:
//!
//! ```
//! .{
//!     .{ 1, 0, 0, 0 },
//!     .{ 0, 1, 0, 0 },
//!     .{ 0, 0, 1, 0 },
//!     .{ x, y, z, 1 },
//! }
//! ```
//!
//! is actually the following matrix:
//!
//! ```
//! 1 0 0 x
//! 0 1 0 y
//! 0 0 1 z
//! 0 0 0 1
//! ```
//!
//! In other words, it's transposed.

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

/// Looks up a suitable matrix type, or throws a compile-time error if we can't do that.
fn find_mat_type(comptime T: type, comptime C: u8, comptime R: u8) type {
    return switch (T) {
        f32 => switch (C) {
            2 => switch (R) {
                2 => mat2x2f32,
                3 => mat2x3f32,
                4 => mat2x4f32,
                else => @compileError("no matrix type for this number of rows"),
            },
            3 => switch (R) {
                2 => mat3x2f32,
                3 => mat3x3f32,
                4 => mat3x4f32,
                else => @compileError("no matrix type for this number of rows"),
            },
            4 => switch (R) {
                2 => mat4x2f32,
                3 => mat4x3f32,
                4 => mat4x4f32,
                else => @compileError("no matrix type for this number of rows"),
            },
            else => @compileError("no matrix type for this number of columns"),
        },
        else => @compileError("no matrix type for element type " ++ @typeName(T)),
    };
}

/// Looks up a suitable vector type, or throws a compile-time error if we can't do that.
fn find_vec_type(comptime T: type, comptime N: u8) type {
    return switch (T) {
        f32 => switch (N) {
            2 => vec2f32,
            3 => vec3f32,
            4 => vec4f32,
            else => @compileError("no vector type for this number of elements"),
        },
        else => @compileError("no vector type for element type " ++ @typeName(T)),
    };
}

/// Given two matrices, vectors, or scalars (many are a TODO!), either return the type that happens when the two are multiplied together, or throw a compile-time error if it doesn't make sense.
fn mul_type(comptime given_MA: type, comptime given_MB: type) type {
    var MA = given_MA;
    var MB = given_MB;
    var MA_elem = if (@typeInfo(MA) == .@"struct") MA.T else MA;
    var MB_elem = if (@typeInfo(MB) == .@"struct") MB.T else MB;
    if (MA == comptime_float and @typeInfo(MB_elem) == .float) {
        MA_elem = MB_elem;
        MA = MB_elem;
    } else if (MA == comptime_int and @typeInfo(MB_elem) == .int) {
        MA_elem = MB_elem;
        MA = MB_elem;
    }
    if (MB == comptime_float and @typeInfo(MA_elem) == .float) {
        MB_elem = MA_elem;
        MB = MA_elem;
    } else if (MB == comptime_int and @typeInfo(MA_elem) == .int) {
        MB_elem = MA_elem;
        MB = MA_elem;
    }
    if (MA_elem != MB_elem) @compileError("mismatched types in multiplication between " ++ @typeName(MA) ++ " and " ++ @typeName(MB) ++ " (elems " ++ @typeName(MA_elem) ++ " and " ++ @typeName(MB_elem) ++ ")");
    if (@typeInfo(MA) == .@"struct") {
        if (@typeInfo(MB) == .@"struct") {
            if (@hasDecl(MA, "N")) {
                if (@hasDecl(MB, "N")) {
                    @compileError("TODO: vector on both sides");
                } else {
                    @compileError("TODO: vector on left");
                }
            } else if (@hasDecl(MB, "N")) {
                @compileError("TODO: vector on right");
            } else {
                // ACxAR * BCxBR = ACxBR, AR must be BC
                if (MA.R != MB.C) @compileError("mismatched dimensions in multiplication between " ++ @typeName(MA) ++ " and " ++ @typeName(MB));
                return find_mat_type(MA.T, MA.C, MB.R);
            }
        } else {
            // scalar on right
            if (@hasDecl(MA, "N")) {
                // vector x scalar
                return MA;
            } else {
                // matrix x scalar
                @compileError("TODO: matrix x scalar");
            }
        }
    } else {
        @compileError("TODO: scalar on left");
    }
}

/// Generic vector type. Not all functions are available for all types and sizes.
pub fn vec_t(comptime Tin: type, comptime Nin: u8) type {
    if (@typeInfo(Tin) != .float and @typeInfo(Tin) != .int) @compileError("vectors must be ints or floats");
    if (Nin < 1) @compileError("vector size must be positive");
    return extern struct {
        const Self = @This();
        pub const T = Tin;
        pub const N = Nin;
        pub const zero: Self = .{ .a = @splat(0) };
        pub const x: Self = .v2(1.0, 0.0);
        pub const y: Self = .v2(0.0, 1.0);
        pub const z: Self = .v3(0.0, 0.0, 1.0);
        a: [N]T,

        pub fn splat(v: T) Self {
            return .{ .a = @splat(v) };
        }

        pub fn v2(n0: T, n1: T) Self {
            return .{ .a = switch (N) {
                2 => .{ n0, n1 },
                3 => .{ n0, n1, 0 },
                4 => .{ n0, n1, 0, 1 },
                else => @compileError("cannot store 2 elements in vector type " ++ @typeName(Self)),
            } };
        }

        pub fn v3(n0: T, n1: T, n2: T) Self {
            return .{ .a = switch (N) {
                3 => .{ n0, n1, n2 },
                4 => .{ n0, n1, n2, 1 },
                else => @compileError("cannot store 2 elements in vector type " ++ @typeName(Self)),
            } };
        }

        pub fn v4(n0: T, n1: T, n2: T, n3: T) Self {
            return .{ .a = switch (N) {
                4 => .{ n0, n1, n2, n3 },
                else => @compileError("cannot store 2 elements in vector type " ++ @typeName(Self)),
            } };
        }

        pub fn mul(l: Self, r: anytype) mul_type(@TypeOf(l), @TypeOf(r)) {
            if (@typeInfo(@TypeOf(r)) == .@"struct") {
                if (@hasDecl(@TypeOf(r), "N")) {
                    // vector x vector
                    @compileError("vector x vector ambiguous; use (TODO!): mul_each, dot, or... how would I do the v.vT and vT.v constructions?");
                } else {
                    // vector x matrix
                    @compileError("TODO vector x matrix");
                }
            } else {
                // vector x scalar
                var v: Self = .{ .a = @splat(0) };
                for (&v.a, &l.a) |*d, s| {
                    d.* = s * r;
                }
                return v;
            }
        }

        pub fn cross(l: Self, r: Self) Self {
            if (!(N == 3)) @compileError("cross product needs a 3-element vector (no, I'm not about to implement the 7D cross product here)");
            var v: Self = .{ .a = @splat(0) };
            for (&v.a, 0..) |*d, n0| {
                const n1 = (n0 + 1) % 3;
                const n2 = (n0 + 2) % 3;
                d.* = (l.a[n1] * r.a[n2]) - (l.a[n2] * r.a[n1]);
            }
            return v;
        }

        pub fn add(l: Self, r: Self) Self {
            var v: Self = .{ .a = @splat(0) };
            for (&v.a, &l.a, &r.a) |*d, sa, sb| {
                d.* = sa + sb;
            }
            return v;
        }

        pub fn sub(l: Self, r: Self) Self {
            var v: Self = .{ .a = @splat(0) };
            for (&v.a, &l.a, &r.a) |*d, sa, sb| {
                d.* = sa - sb;
            }
            return v;
        }

        pub fn dot(l: Self, r: Self) T {
            var v: T = 0;
            for (&l.a, &r.a) |sa, sb| {
                v += sa * sb;
            }
            return v;
        }

        pub fn length(v: Self) T {
            if (@typeInfo(Tin) != .float) @compileError("length needs a real vector (that is, the type must be a float)");
            return @sqrt(v.dot(v));
        }

        pub fn neg(v: Self) Self {
            return Self.zero.sub(v);
        }

        pub fn normalize(v: Self) Self {
            return v.mul(1.0 / @max(0.0000001, v.length()));
        }
    };
}

/// Generic vector type. Not all functions are available for all types and sizes.
pub fn mat_t(comptime Tin: type, comptime Cin: u8, comptime Rin: u8) type {
    if (@typeInfo(Tin) != .float) @compileError("matrices must be real (that is, the type must be a float)");
    if (Cin < 1) @compileError("column count must be positive");
    if (Rin < 1) @compileError("row count must be positive");
    return extern struct {
        const Self = @This();
        pub const T = Tin;
        pub const C = Cin;
        pub const R = Rin;
        a: [C][R]T,
        /// Identity matrix. Only available for square matrices.
        pub const identity = if (C != R)
            @compileError("non-square matrices do not have an identity")
        else result: {
            var m: Self = .{ .a = @splat(@splat(0)) };
            for (0..C) |i| m.a[i][i] = 1;
            break :result m;
        };

        pub fn mul(l: Self, r: anytype) mul_type(@TypeOf(l), @TypeOf(r)) {
            const MA = @TypeOf(l);
            if (@hasDecl(@TypeOf(r), "N")) {
                //const VB = @TypeOf(r);
                @compileError("TODO: vector on right");
            } else {
                const MB = @TypeOf(r);
                var result = mul_type(@TypeOf(l), @TypeOf(r)){ .a = @splat(@splat(0)) };
                // ACxAR * BCxBR: Dot products of ARxBC, output ACxBR into [C][R]T
                if (MA.R != MB.C) @compileError("mismatched dimensions in multiplication between " ++ @typeName(MA) ++ " and " ++ @typeName(MB));
                for (&result.a, 0..) |*oc, i| {
                    for (oc, 0..) |*o, j| {
                        var accum: T = 0;
                        for (0..MA.R) |k| {
                            accum += l.a[k][j] * r.a[i][k];
                        }
                        o.* = accum;
                    }
                }
                return result;
            }
        }

        pub fn transpose(m: Self) find_mat_type(T, R, C) {
            var result: find_mat_type(T, R, C) = undefined;
            // sci = source column index, sri = source row index
            for (&result.a, 0..) |*dc, sri| {
                for (dc, 0..) |*d, sci| {
                    d.* = m.a[sci][sri];
                }
            }
            return result;
        }

        pub fn translate(m: Self, d: find_vec_type(T, 3)) Self {
            if (!(C == 4 and R == 4)) @compileError("3D affine function needs a 4x4 matrix");
            return m.mul(Self{
                .a = .{
                    .{ 1, 0, 0, 0 },
                    .{ 0, 1, 0, 0 },
                    .{ 0, 0, 1, 0 },
                    .{ d.a[0], d.a[1], d.a[2], 1 },
                },
            });
        }

        /// Rotates the matrix a number of radians around the given axis.
        pub fn rotate(m: Self, ang: T, around: find_vec_type(T, 3)) Self {
            if (!(C == 4 and R == 4)) @compileError("3D affine function needs a 4x4 matrix");
            const c = @cos(ang);
            const s = @sin(ang);
            // As per the OpenGL 1.0 specification of glRotate().
            // Firstly, we normalise the axis vector.
            // If the length is too close to 0, then the results are undefined.
            const ndiv = @max(0.00000001, around.length());
            const x = around.a[0] / ndiv;
            const y = around.a[1] / ndiv;
            const z = around.a[2] / ndiv;
            // We'll call that `u`.
            // Then we have the upper-left 3x3 to deal with, which we will call `R`.
            // We have another 3x3 matrix `S`:
            //    0 -z +y
            //    z  0 -x
            //   -y  x  0
            // which we will need to transpose when we define it.
            // Now we can define our `R`:
            //   R = u.u^T + c.(I - u.u^T) + s.S
            // But this is kinda horrible so let's simplify it:
            //   R = (1-c).(u.u^T) + c.I + s.S
            // Let's also define some constants:
            const ic = 1 - c; // inverse c (actually not the inverse, but nevertheless...)
            const r = Self{
                .a = .{
                    .{ (ic * x * x) + (1 * c), (ic * y * x) + (z * s), (ic * z * x) - (y * s), 0 },
                    .{ (ic * x * y) - (z * s), (ic * y * y) + (1 * c), (ic * z * y) + (x * s), 0 },
                    .{ (ic * x * z) + (y * s), (ic * y * z) - (x * s), (ic * z * z) + (1 * c), 0 },
                    .{ 0, 0, 0, 1 },
                },
            };
            return m.mul(r);
        }
    };
}
