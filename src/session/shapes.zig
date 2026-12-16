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

pub const material_type_t = enum(u16) {
    unlit,
};
pub const material_t = union(material_type_t) {
    unlit: extern struct {
        color: vec3f32,

        pub fn f_unlit_color(self: *const @This()) vec3f32 {
            return self.color;
        }
    },

    pub fn unlit_color(self: *const @This()) vec3f32 {
        switch (self.*) {
            inline else => |d| return d.f_unlit_color(),
        }
    }
};

pub const box_mesh_t = struct {
    size: vec3f32,
};
pub fn add_box(app: *app_t, box: box_mesh_t, material: material_t, mat_model: mat4f32) !void {
    const b = box.size.mul(1.0 / 2.0);
    const a = b.neg();
    const c0 = material.unlit_color().mul(1.0);
    const c1 = material.unlit_color().mul(0.8);
    const c2 = material.unlit_color().mul(0.6);
    const c3 = material.unlit_color().mul(0.5);
    const c4 = material.unlit_color().mul(0.4);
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
    try app.add_box(
        .{ .size = .v3(2.0, 2.0, 2.0) },
        .{ .unlit = .{ .color = .v3(0.9, 0.9, 0.9) } },
        mat4f32.identity.translate(.v3(0.0, 0.0, 0.0)).rotate(3.141593 / 4.0, .x),
    );
    try app.add_box(
        .{ .size = .v3(2.0, 2.0, 2.0) },
        .{ .unlit = .{ .color = .v3(0.9, 0.9, 0.9) } },
        mat4f32.identity.translate(.v3(0.0, 3.0, -3.0)).rotate(3.141593 / 4.0, .y),
    );
    try std.testing.expectEqual(2, app.va_meshes.al.items.len);
    // Check the faces
    try test_faces_are_outwards(&app);
}

pub const cylinder_mesh_t = struct {
    span: vec3f32,
    radius: f32,
    faces: u8,
};
pub fn add_cylinder(app: *app_t, cylinder: cylinder_mesh_t, material: material_t, mat_model: mat4f32) !void {
    // Half-extents
    const he = cylinder.span.mul(1.0 / 2.0);
    // Direction to form reference from
    // Aim for Y unless Y is most prominent in which case we aim for X instead
    const abs_each = vec3f32.v3(@abs(he.a[0]), @abs(he.a[1]), @abs(he.a[2]));
    const ref = if (abs_each.a[1] > abs_each.a[2] and abs_each.a[1] > abs_each.a[0])
        vec3f32.x
    else
        vec3f32.y;
    // Perpendicular vectors
    const vs = he.cross(ref).normalize().mul(cylinder.radius);
    const vc = vs.cross(he).normalize().mul(cylinder.radius);

    const c0 = material.unlit_color().mul(1.0);
    const c1 = material.unlit_color().mul(0.8);
    const c2 = material.unlit_color().mul(0.6);

    // Allocate stuff
    const vertex_offs: i32 = @intCast(app.va_vertex.al.items.len);
    errdefer app.va_vertex.al.shrinkRetainingCapacity(@intCast(vertex_offs));
    const index_offs: u32 = @intCast(app.va_index.al.items.len * @sizeOf(@TypeOf(app.va_index.al.items[0])));
    errdefer app.va_index.al.shrinkRetainingCapacity(@intCast(index_offs));

    // Assign vertices
    var vertices = try app.va_vertex.al.addManyAsSlice(app.allocator, 4 * cylinder.faces);
    var indices = try app.va_index.al.addManyAsSlice(
        app.allocator,
        // curved part, "top" cap, "bottom" cap
        (2 * (cylinder.faces + 1)) + 1 + cylinder.faces + 1 + cylinder.faces,
    );
    // Move from positive to negative
    for (0..cylinder.faces) |i| {
        const ang = (@as(f32, @floatFromInt(i)) * 3.141593 * 2.0) / @as(f32, @floatFromInt(cylinder.faces));
        const v0 = &vertices[(i * 2) + 0];
        const v1 = &vertices[(i * 2) + 1];
        const vtop = &vertices[((i + cylinder.faces) * 2) + 0];
        const vbot = &vertices[((i + cylinder.faces) * 2) + 1];
        const base = vs.mul(@sin(ang)).add(vc.mul(@cos(ang)));
        v0.* = .{ .v = base.add(he), .c = c1 };
        v1.* = .{ .v = base.sub(he), .c = c1 };
        vtop.* = .{ .v = base.add(he), .c = c0 };
        vbot.* = .{ .v = base.sub(he), .c = c2 };
        indices[(i * 2) + 0] = vertex_offs + @as(i32, @intCast((i * 2) + 0));
        indices[(i * 2) + 1] = vertex_offs + @as(i32, @intCast((i * 2) + 1));
    }
    indices[(cylinder.faces * 2) + 0] = vertex_offs + 0;
    indices[(cylinder.faces * 2) + 1] = vertex_offs + 1;
    indices[(cylinder.faces * 2) + 2] = -1;
    // Do caps
    const itop = indices[(2 * (cylinder.faces + 1)) + 1 ..];
    itop[cylinder.faces] = -1;
    const ibot = itop[cylinder.faces + 1 ..];
    for (0..cylinder.faces) |i| {
        const ii: i32 = @intCast(i >> 1);
        const id0 = if ((i & 1) != 0) ii else @as(i32, @intCast(cylinder.faces)) - 1 - ii;
        const id1 = if ((i & 1) == 0) ii else @as(i32, @intCast(cylinder.faces)) - 1 - ii;
        itop[i] = vertex_offs + ((id0 + @as(i32, @intCast(cylinder.faces))) * 2) + 0;
        ibot[i] = vertex_offs + ((id1 + @as(i32, @intCast(cylinder.faces))) * 2) + 1;
    }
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
    for (&[_]cylinder_mesh_t{
        .{ .span = vec3f32.y.mul(1.6), .radius = 0.5, .faces = 20 },
        .{ .span = vec3f32.x.mul(1.6), .radius = 0.5, .faces = 20 },
        .{ .span = vec3f32.z.mul(1.6), .radius = 0.5, .faces = 20 },
        .{ .span = vec3f32.y.mul(-1.6), .radius = 0.5, .faces = 20 },
        .{ .span = vec3f32.x.mul(-1.6), .radius = 0.5, .faces = 20 },
        .{ .span = vec3f32.z.mul(-1.6), .radius = 0.5, .faces = 20 },
        .{ .span = vec3f32.v3(0.3, 0.3, 0.3).normalize().mul(-3.0), .radius = 0.5, .faces = 20 },
    }) |cylinder| {
        try app.add_cylinder(
            cylinder,
            .{ .unlit = .{ .color = .v3(0.3, 0.6, 0.4) } },
            mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)),
        );
    }
    try std.testing.expectEqual(7, app.va_meshes.al.items.len);
    // Check the faces
    try test_faces_are_outwards(&app);
}

pub const cone_mesh_t = struct {
    span: vec3f32,
    neg_radius: f32,
    pos_radius: f32,
    faces: u8,
};
pub fn add_cone(app: *app_t, cone: cone_mesh_t, material: material_t, mat_model: mat4f32) !void {
    // Half-extents
    const he = cone.span.mul(1.0 / 2.0);
    // Direction to form reference from
    // Aim for Y unless Y is most prominent in which case we aim for X instead
    const abs_each = vec3f32.v3(@abs(he.a[0]), @abs(he.a[1]), @abs(he.a[2]));
    const ref = if (abs_each.a[1] > abs_each.a[2] and abs_each.a[1] > abs_each.a[0])
        vec3f32.x
    else
        vec3f32.y;
    // Perpendicular vectors
    const vs = he.cross(ref).normalize();
    const vc = vs.cross(he).normalize();

    const c0 = material.unlit_color().mul(1.0);
    const c1 = material.unlit_color().mul(0.8);
    const c2 = material.unlit_color().mul(0.6);

    // Allocate stuff
    const vertex_offs: i32 = @intCast(app.va_vertex.al.items.len);
    errdefer app.va_vertex.al.shrinkRetainingCapacity(@intCast(vertex_offs));
    const index_offs: u32 = @intCast(app.va_index.al.items.len * @sizeOf(@TypeOf(app.va_index.al.items[0])));
    errdefer app.va_index.al.shrinkRetainingCapacity(@intCast(index_offs));

    // Assign vertices
    // "top" is positive, assuming a vertical cone likely has an extent of +Y which is up
    const has_top = (cone.pos_radius != 0.0);
    const has_bot = (cone.neg_radius != 0.0);
    var next_vertex_offs: usize = 0;
    var next_index_offs: usize = 0;
    var vertices = try app.va_vertex.al.addManyAsSlice(
        app.allocator,
        (2 + @as(u32, if (has_top) 1 else 0) + @as(u32, if (has_bot) 1 else 0)) * cone.faces,
    );
    var indices = try app.va_index.al.addManyAsSlice(
        app.allocator,
        // curved part, "top" cap, "bottom" cap
        (2 * (cone.faces + 1)) + (if (has_top) 1 + cone.faces else 0) + (if (has_bot) 1 + cone.faces else 0),
    );
    next_vertex_offs += cone.faces * 2;
    next_index_offs += ((cone.faces + 1) * 2) + 1;
    var itop: []va_index_t = &.{};
    const top_vertex_offs: i32 = @intCast(next_vertex_offs);
    if (has_top) {
        indices[next_index_offs - 1] = -1;
        itop = indices[next_index_offs..][0..cone.faces];
        next_vertex_offs += cone.faces * 1;
        next_index_offs += cone.faces + 1;
    }
    var ibot: []va_index_t = &.{};
    const bot_vertex_offs: i32 = @intCast(next_vertex_offs);
    if (has_bot) {
        indices[next_index_offs - 1] = -1;
        ibot = indices[next_index_offs..][0..cone.faces];
        next_vertex_offs += cone.faces * 1;
        next_index_offs += cone.faces + 1;
    }
    // Move from positive to negative
    for (0..cone.faces) |i| {
        const ang = (@as(f32, @floatFromInt(i)) * 3.141593 * 2.0) / @as(f32, @floatFromInt(cone.faces));
        const v0 = &vertices[(i * 2) + 0];
        const v1 = &vertices[(i * 2) + 1];
        const base = vs.mul(@sin(ang)).add(vc.mul(@cos(ang)));
        v0.* = .{ .v = base.mul(cone.pos_radius).add(he), .c = c1 };
        v1.* = .{ .v = base.mul(cone.neg_radius).sub(he), .c = c1 };
        if (has_top) {
            const vtop = &vertices[@as(usize, @intCast(top_vertex_offs)) + i];
            vtop.* = .{ .v = base.mul(cone.pos_radius).add(he), .c = c0 };
        }
        if (has_bot) {
            const vbot = &vertices[@as(usize, @intCast(bot_vertex_offs)) + i];
            vbot.* = .{ .v = base.mul(cone.neg_radius).sub(he), .c = c2 };
        }
        indices[(i * 2) + 0] = vertex_offs + @as(i32, @intCast((i * 2) + 0));
        indices[(i * 2) + 1] = vertex_offs + @as(i32, @intCast((i * 2) + 1));
    }
    indices[(cone.faces * 2) + 0] = vertex_offs + 0;
    indices[(cone.faces * 2) + 1] = vertex_offs + 1;
    // Do caps
    for (0..cone.faces) |i| {
        const ii: i32 = @intCast(i >> 1);
        if (has_top) {
            const id0 = if ((i & 1) != 0) ii else @as(i32, @intCast(cone.faces)) - 1 - ii;
            itop[i] = vertex_offs + top_vertex_offs + id0;
        }
        if (has_bot) {
            const id1 = if ((i & 1) == 0) ii else @as(i32, @intCast(cone.faces)) - 1 - ii;
            ibot[i] = vertex_offs + bot_vertex_offs + id1;
        }
    }
    try app.va_meshes.al.append(app.allocator, .{
        .mat_model = mat_model,
        .offset = index_offs,
        .len = @intCast(indices.len),
    });
}
test add_cone {
    var app: app_t = .{
        .allocator = std.testing.allocator,
        .io = std.testing.io,
        .sa = undefined,
    };
    defer app.app_deinit();
    // Add some basic cones
    try std.testing.expectEqual(0, app.va_meshes.al.items.len);
    for (&[_]cone_mesh_t{
        .{ .span = vec3f32.y.mul(1.6), .neg_radius = 0.0, .pos_radius = 1.0, .faces = 20 },
        .{ .span = vec3f32.x.mul(1.6), .neg_radius = 0.1, .pos_radius = 1.0, .faces = 20 },
        .{ .span = vec3f32.z.mul(1.6), .neg_radius = 0.1, .pos_radius = 0.0, .faces = 20 },
        .{ .span = vec3f32.y.mul(-1.6), .neg_radius = 0.1, .pos_radius = 1.0, .faces = 20 },
        .{ .span = vec3f32.x.mul(-1.6), .neg_radius = 0.1, .pos_radius = 1.0, .faces = 20 },
        .{ .span = vec3f32.z.mul(-1.6), .neg_radius = 0.1, .pos_radius = 1.0, .faces = 20 },
        .{ .span = vec3f32.v3(0.3, 0.3, 0.3).normalize().mul(-3.0), .neg_radius = 0.8, .pos_radius = 0.2, .faces = 20 },
    }) |cone| {
        try app.add_cone(
            cone,
            .{ .unlit = .{ .color = .v3(0.3, 0.6, 0.4) } },
            mat4f32.identity.translate(.v3(6.5, 1.6 / 2.0, -12.0)),
        );
    }
    try std.testing.expectEqual(7, app.va_meshes.al.items.len);
    // Check the faces
    try test_faces_are_outwards(&app);
}

fn test_faces_are_outwards(app: *app_t) !void {
    for (app.va_meshes.al.items, 0..) |*mesh, mesh_idx| {
        const L = app.va_index.al.items[@divExact(mesh.offset, @sizeOf(@TypeOf(app.va_index.al.items[0])))..][0..mesh.len];
        var flip: bool = false;
        for (L[0 .. L.len - 2], L[1 .. L.len - 1], L[2..], 0..) |ai, bci, cbi, idx_idx| {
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
            // Ensure this is not a degenerate triangle
            // This happens with proper cones!
            // - Degenerate approach: 2 indices per actual triangle
            // - Individual triangles: 4 indices
            // - Individual triangle pairs: 2+1/2 indices, it depends on if I want to bother with the extra complexity though
            if (@abs(b.sub(a).dot(c.sub(a))) >= 1.0 - 0.00001) continue;
            if (@abs(c.sub(b).dot(a.sub(b))) >= 1.0 - 0.00001) continue;
            if (@abs(a.sub(c).dot(b.sub(c))) >= 1.0 - 0.00001) continue;
            // Now that we have a hopefully non-degenerate triangle... (yeah, the above is not guaranteed, TODO learn how to compute the area of a triangle)
            // Ensure this is facing away from the centre
            const dp = cp.dot(a);
            errdefer std.testing.failPrint("cross point [{d}:{d}] = {any}, {any}, {any} norm = {any}: {any} must be > 0\n", .{ mesh_idx, idx_idx, a, b, c, cp, dp });
            try std.testing.expect(dp > 0);
        }
    }
}
