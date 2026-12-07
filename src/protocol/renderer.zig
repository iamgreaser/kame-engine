//! Renderer protocol

const std = @import("std");
const log = std.log.scoped(.protocol_renderer);
const Io = std.Io;

pub const msg_to_renderer_type_t = enum(u16) {
    namespace_request = 0x0300,
    namespace_delete = 0x0302,
    buffer_allocate = 0x0500,
    buffer_delete = 0x0502,
    buffer_load = 0x0504,
    _,
};
pub const msg_to_renderer_t = union(msg_to_renderer_type_t) {
    namespace_request: struct {
        old_namespace_id: u16,
    },
    namespace_delete: struct {
        // TODO!
    },
    buffer_allocate: struct {
        // TODO!
    },
    buffer_delete: struct {
        // TODO!
    },
    buffer_load: struct {
        // TODO!
    },
};

pub const msg_from_renderer_type_t = enum(u16) {
    namespace_request_result = 0x0380,
    namespace_added = 0x0382,
    namespace_deleted = 0x0384,
    _,
};
pub const msg_from_renderer_t = union(msg_from_renderer_type_t) {
    namespace_request_result: struct {
        namespace_id: u16,
    },
    namespace_added: struct {
        namespace_id: u16,
    },
    namespace_deleted: struct {
        namespace_id: u16,
    },
};
