//! Supervisor protocol

const std = @import("std");
const log = std.log.scoped(.protocol_supervisor);
const Io = std.Io;

pub const msg_to_supervisor_type_t = enum(u16) {
    ready = 0x0300,
    _,
};
pub const msg_to_supervisor_t = union(msg_to_supervisor_type_t) {
    ready: struct {
        tcp_server_port: u16,
        type_id: []const u8,
    },
};

pub const msg_from_supervisor_type_t = enum(u16) {
    welcome = 0x0380,
    client_upsert = 0x0382,
    client_delete = 0x0384,
    _,
};
pub const msg_from_supervisor_t = union(msg_from_supervisor_type_t) {
    welcome: struct {
        node_id: u16,
    },
    client_upsert: struct {
        node_id: u16,
        tcp_server_port: u16,
        type_id: []const u8,
    },
    client_delete: struct {
        node_id: u16,
    },
};
