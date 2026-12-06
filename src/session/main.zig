//! Storage and logic for a single session.

const std = @import("std");
const log = std.log.scoped(.session);
const Io = std.Io;

const kame = @import("kame");

//
// Variables
//
io: Io,

//
// Interface
//
var app_data: @This() = undefined;
var app_interface: kame.supervised_app_t(.{
    .type_id = .session,
    .app_t = @This(),
    // TODO: Protocols!
    .msg_from_client_t = struct {},
    .msg_to_client_t = struct {},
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

pub fn app_init(app: *@This(), init: std.process.Init) !void {
    app.* = .{
        .io = init.io,
    };
}

pub fn app_deinit(app: *@This()) void {
    _ = app;
}

pub fn app_tick(app: *@This()) !?u8 {
    // TODO!
    try app.io.sleep(.fromMicroseconds(1_000_000 / 60), .awake);
    return null;
}
