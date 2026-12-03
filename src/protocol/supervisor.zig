//! KADE supervisor protocol

const std = @import("std");
const log = std.log.scoped(.protocol_supervisor);
const Io = std.Io;

pub const msg_to_supervisor_type_t = enum(u16) {
    ready = 0x0100,
    _,
};
pub const msg_to_supervisor_t = union(msg_to_supervisor_type_t) {
    ready: void,
};

// TODO: Messages for the other direction!
pub const msg_from_supervisor_type_t = enum(u16) {
    todo = 0x7D7C,
    _,
};
pub const msg_from_supervisor_t = union(msg_from_supervisor_type_t) {
    todo: void,
};
