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
        query_cookie: u64,
        old_namespace_id: u16,
    },
    namespace_delete: struct {
        namespace_id: u16,
    },
    buffer_allocate: struct {
        buffer_id: u16,
        namespace_id: u16,
        size_bytes: u32,
    },
    buffer_delete: struct {
        buffer_id: u16,
        namespace_id: u16,
    },
    buffer_load: struct {
        buffer_id: u16,
        namespace_id: u16,
        offset_bytes: u32,
        data: []const u8,
    },
};

pub const msg_from_renderer_type_t = enum(u16) {
    namespace_request_result = 0x0380,
    _,
};
pub const msg_from_renderer_t = union(msg_from_renderer_type_t) {
    namespace_request_result: struct {
        query_cookie: u64,
        namespace_id: u16,
    },
};
