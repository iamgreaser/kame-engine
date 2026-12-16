//! Shapes that can be created.

const std = @import("std");
const log = std.log.scoped(.shapes);

const kame = @import("kame");

const vec2f32 = kame.linalg.vec2f32;
const vec3f32 = kame.linalg.vec3f32;
const vec4f32 = kame.linalg.vec4f32;
const mat4f32 = kame.linalg.mat4f32;

const app_t = @import("main.zig");
const va_main_t = app_t.va_main_t;
const va_index_t = app_t.va_index_t;
const va_meshes_t = app_t.va_meshes_t;

pub fn add_box(app: *app_t, size: vec3f32, color: vec3f32, mat_model: mat4f32) !void {
    const b = size.mul(1.0 / 2.0);
    const a = b.neg();
    const c0 = color.mul(1.0);
    const c1 = color.mul(0.8);
    const c2 = color.mul(0.6);
    const c3 = color.mul(0.5);
    const c4 = color.mul(0.4);
    const xa: f32 = a.a[0];
    const ya: f32 = a.a[1];
    const za: f32 = a.a[2];
    const xb: f32 = b.a[0];
    const yb: f32 = b.a[1];
    const zb: f32 = b.a[2];
    // Arrange these based on texcoords: BL, BR, TL, TR
    // +Y,-Y are tilted 90 degrees from +Z (frontmost face)
    // +Z,-X,-Z,+X rotates around Y axis
    const vertices = [_]va_main_t{
        // +Y
        .{ .v = .v3(xa, yb, zb), .c = c0 },
        .{ .v = .v3(xb, yb, zb), .c = c0 },
        .{ .v = .v3(xa, yb, za), .c = c0 },
        .{ .v = .v3(xb, yb, za), .c = c0 },
        // -Y
        .{ .v = .v3(xa, ya, za), .c = c4 },
        .{ .v = .v3(xb, ya, za), .c = c4 },
        .{ .v = .v3(xa, ya, zb), .c = c4 },
        .{ .v = .v3(xb, ya, zb), .c = c4 },
        // +Z
        .{ .v = .v3(xa, ya, zb), .c = c1 },
        .{ .v = .v3(xb, ya, zb), .c = c1 },
        .{ .v = .v3(xa, yb, zb), .c = c1 },
        .{ .v = .v3(xb, yb, zb), .c = c1 },
        // -X
        .{ .v = .v3(xa, ya, za), .c = c2 },
        .{ .v = .v3(xa, ya, zb), .c = c2 },
        .{ .v = .v3(xa, yb, za), .c = c2 },
        .{ .v = .v3(xa, yb, zb), .c = c2 },
        // -Z
        .{ .v = .v3(xb, ya, za), .c = c3 },
        .{ .v = .v3(xa, ya, za), .c = c3 },
        .{ .v = .v3(xb, yb, za), .c = c3 },
        .{ .v = .v3(xa, yb, za), .c = c3 },
        // +X
        .{ .v = .v3(xb, ya, zb), .c = c2 },
        .{ .v = .v3(xb, ya, za), .c = c2 },
        .{ .v = .v3(xb, yb, zb), .c = c2 },
        .{ .v = .v3(xb, yb, za), .c = c2 },
    };
    // Allocate stuff
    const vertex_offs: i32 = @intCast(app.va_vertex.al.items.len);
    const index_offs: u32 = @intCast(app.va_index.al.items.len * @sizeOf(@TypeOf(app.va_index.al.items[0])));
    try app.va_vertex.al.appendSlice(app.allocator, &vertices);
    var indices: [((4 + 1) * @divExact(vertices.len, 4)) - 1]i32 = undefined;
    for (&indices, 0..) |*d, i| {
        const quad_idx: i32 = @intCast(@divFloor(i, 5));
        const vi: i32 = @intCast(@mod(i, 5));
        d.* = if (vi < 4) vertex_offs + (quad_idx * 4) + vi else -1;
    }
    try app.va_index.al.appendSlice(app.allocator, &indices);
    try app.va_meshes.al.append(app.allocator, .{
        .mat_model = mat_model,
        .offset = index_offs,
        .len = indices.len,
    });
}
test add_box {
    var app: app_t = .{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .sa = undefined,
    };
    defer app.app_deinit();
    // Add 2 basic cubes
    try std.testing.expectEqual(0, app.va_meshes.al.items.len);
    try app.add_box(.v3(2.0, 2.0, 2.0), .v3(0.9, 0.9, 0.9), mat4f32.identity.translate(.v3(0.0, 0.0, 0.0)).rotate(3.141593 / 4.0, .x));
    try app.add_box(.v3(2.0, 2.0, 2.0), .v3(0.9, 0.9, 0.9), mat4f32.identity.translate(.v3(0.0, 3.0, -3.0)).rotate(3.141593 / 4.0, .y));
    try std.testing.expectEqual(2, app.va_meshes.al.items.len);
    // Check the faces
    try test_faces_are_outwards(&app);
}

pub fn add_cylinder(app: *app_t, extent: vec3f32, radius: f32, faces: u32, color: vec3f32, mat_model: mat4f32) !void {
    // Half-extents
    const he = extent.mul(1.0 / 2.0);
    // Direction to form reference from
    // Aim for Y unless Y is most prominent in which case we aim for X instead
    const abs_each = vec3f32.v3(@abs(he.a[0]), @abs(he.a[1]), @abs(he.a[2]));
    const ref = if (abs_each.a[1] > abs_each.a[2] and abs_each.a[1] > abs_each.a[0])
        vec3f32.x
    else
        vec3f32.y;
    // Perpendicular vectors
    const vs = he.cross(ref).normalize().mul(radius);
    const vc = vs.cross(he).normalize().mul(radius);

    const c0 = color.mul(1.0);
    const c1 = color.mul(0.8);
    const c2 = color.mul(0.6);

    // Allocate stuff
    const vertex_offs: i32 = @intCast(app.va_vertex.al.items.len);
    errdefer app.va_vertex.al.shrinkRetainingCapacity(@intCast(vertex_offs));
    const index_offs: u32 = @intCast(app.va_index.al.items.len * @sizeOf(@TypeOf(app.va_index.al.items[0])));
    errdefer app.va_index.al.shrinkRetainingCapacity(@intCast(index_offs));

    // Assign vertices
    var vertices = try app.va_vertex.al.addManyAsSlice(app.allocator, 4 * faces);
    // TODO: Handle cylinder caps
    var indices = try app.va_index.al.addManyAsSlice(
        app.allocator,
        // curved part, "top" cap, "bottom" cap
        (2 * (faces + 1)) + 1 + faces + 1 + faces,
    );
    // Move from positive to negative
    for (0..faces) |i| {
        const ang = (@as(f32, @floatFromInt(i)) * 3.141593 * 2.0) / @as(f32, @floatFromInt(faces));
        const v0 = &vertices[(i * 2) + 0];
        const v1 = &vertices[(i * 2) + 1];
        const vtop = &vertices[((i + faces) * 2) + 0];
        const vbot = &vertices[((i + faces) * 2) + 1];
        const base = vs.mul(@sin(ang)).add(vc.mul(@cos(ang)));
        v0.* = .{ .v = base.add(he), .c = c1 };
        v1.* = .{ .v = base.sub(he), .c = c1 };
        vtop.* = .{ .v = base.add(he), .c = c0 };
        vbot.* = .{ .v = base.sub(he), .c = c2 };
        indices[(i * 2) + 0] = vertex_offs + @as(i32, @intCast((i * 2) + 0));
        indices[(i * 2) + 1] = vertex_offs + @as(i32, @intCast((i * 2) + 1));
        log.debug("cyl {d} {d} {any} {any}", .{ i, ang, v0.v.a, v1.v.a });
    }
    indices[(faces * 2) + 0] = vertex_offs + 0;
    indices[(faces * 2) + 1] = vertex_offs + 1;
    indices[(faces * 2) + 2] = -1;
    // Do caps
    const itop = indices[(2 * (faces + 1)) + 1 ..];
    itop[faces] = -1;
    const ibot = itop[faces + 1 ..];
    for (0..faces) |i| {
        const ii: i32 = @intCast(i >> 1);
        const id0 = if ((i & 1) != 0) ii else @as(i32, @intCast(faces)) - 1 - ii;
        const id1 = if ((i & 1) == 0) ii else @as(i32, @intCast(faces)) - 1 - ii;
        itop[i] = vertex_offs + ((id0 + @as(i32, @intCast(faces))) * 2) + 0;
        ibot[i] = vertex_offs + ((id1 + @as(i32, @intCast(faces))) * 2) + 1;
    }
    log.debug("*** cyl E {any}", .{he.a});
    log.debug("*** cyl S {any}", .{vs.a});
    log.debug("*** cyl C {any}", .{vc.a});
    log.debug("*** cyl I {any}", .{indices});
    try app.va_meshes.al.append(app.allocator, .{
        .mat_model = mat_model,
        .offset = index_offs,
        .len = @intCast(indices.len),
    });
}
test add_cylinder {
    var app: app_t = .{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .sa = undefined,
    };
    defer app.app_deinit();
    // Add some basic cylinders
    try std.testing.expectEqual(0, app.va_meshes.al.items.len);
    try app.add_cylinder(vec3f32.y.mul(1.6), 0.5, 20, .v3(0.3, 0.6, 0.4), mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)));
    try app.add_cylinder(vec3f32.x.mul(1.6), 0.5, 20, .v3(0.3, 0.6, 0.4), mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)));
    try app.add_cylinder(vec3f32.z.mul(1.6), 0.5, 20, .v3(0.3, 0.6, 0.4), mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)));
    try app.add_cylinder(vec3f32.y.mul(-1.6), 0.5, 20, .v3(0.3, 0.6, 0.4), mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)));
    try app.add_cylinder(vec3f32.x.mul(-1.6), 0.5, 20, .v3(0.3, 0.6, 0.4), mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)));
    try app.add_cylinder(vec3f32.z.mul(-1.6), 0.5, 20, .v3(0.3, 0.6, 0.4), mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)));
    try app.add_cylinder(vec3f32.v3(0.3, 0.3, 0.3).normalize().mul(-3.0), 0.5, 20, .v3(0.3, 0.6, 0.4), mat4f32.identity);
    try std.testing.expectEqual(7, app.va_meshes.al.items.len);
    // Check the faces
    try test_faces_are_outwards(&app);
}

fn test_faces_are_outwards(app: *app_t) !void {
    for (app.va_meshes.al.items) |*mesh| {
        const L = app.va_index.al.items[@divExact(mesh.offset, @sizeOf(@TypeOf(app.va_index.al.items[0])))..][0..mesh.len];
        var flip: bool = false;
        for (L[0 .. L.len - 2], L[1 .. L.len - 1], L[2..]) |ai, bci, cbi| {
            // Ensure this isn't a primitive restart
            if (ai == -1 or bci == -1 or cbi == -1) {
                // If it is, we need to reset the flip flag.
                flip = false;
                continue;
            }
            // Swap b,c for every second triangle
            const bi = if (flip) bci else cbi;
            const ci = if (flip) cbi else bci;
            flip = !flip;
            // Fetch vertices
            const a = app.va_vertex.al.items[@intCast(ai)].v;
            const b = app.va_vertex.al.items[@intCast(bi)].v;
            const c = app.va_vertex.al.items[@intCast(ci)].v;
            // Compute cross product
            const v0 = b.sub(a);
            const v1 = c.sub(a);
            const cp = v1.cross(v0);
            // Ensure this is facing away from the cube centre
            const dp = cp.dot(a);
            errdefer std.testing.failPrint("cross {any} {any} {any} must be > 0\n", .{ a, cp, dp });
            try std.testing.expect(dp > 0);
        }
    }
}
