//! State needed for the SDL3-based user interface.

const std = @import("std");
const log = std.log.scoped(.sdl_state_t);
const Io = std.Io;

const sdl_state_t = @This();

const C = @import("C");

pub const screen_xlen = 1024;
pub const screen_ylen = 768;

window: *C.SDL_Window,
gl_context: @typeInfo(C.SDL_GLContext).optional.child,

pub fn init() !sdl_state_t {
    var sdl: sdl_state_t = undefined;

    // Set up SDL
    if (!C.SDL_Init(C.SDL_INIT_VIDEO | C.SDL_INIT_EVENTS)) {
        log.err("Failed to initialise SDL: {s}", .{C.SDL_GetError()});
        return error.Failed;
    }
    errdefer C.SDL_Quit();

    // Create our window
    sdl.window = C.SDL_CreateWindow(
        "KAME",
        screen_xlen,
        screen_ylen,
        C.SDL_WINDOW_OPENGL | C.SDL_WINDOW_ALWAYS_ON_TOP,
    ) orelse {
        log.err("Failed to create SDL window: {s}", .{C.SDL_GetError()});
        return error.Failed;
    };
    errdefer C.SDL_DestroyWindow(sdl.window);

    // Create our OpenGL context
    // TODO: Find out what we can get away with!
    inline for (&(.{
        .{ "RED_SIZE", 8 },
        .{ "GREEN_SIZE", 8 },
        .{ "BLUE_SIZE", 8 },
        .{ "ALPHA_SIZE", 8 },
        .{ "DEPTH_SIZE", 24 },
        .{ "STENCIL_SIZE", 8 },
        .{ "DOUBLEBUFFER", 1 },
    } ++ switch (@import("builtin").target.os.tag) {
        // It's hard to get a working GLES context on Windows, so we need to emulate from a core context instead.
        .windows => .{
            .{ "CONTEXT_PROFILE_MASK", C.SDL_GL_CONTEXT_PROFILE_CORE },
            .{ "CONTEXT_MAJOR_VERSION", 3 },
            .{ "CONTEXT_MINOR_VERSION", 3 },
            .{ "CONTEXT_FLAGS", 0 },
        },
        // It's hard to get a working GLES context on Windows.
        else => .{
            .{ "CONTEXT_PROFILE_MASK", C.SDL_GL_CONTEXT_PROFILE_ES },
            .{ "CONTEXT_MAJOR_VERSION", 3 },
            .{ "CONTEXT_MINOR_VERSION", 0 },
            .{ "CONTEXT_FLAGS", C.SDL_GL_CONTEXT_DEBUG_FLAG },
        },
    })) |t| {
        const k, const v = t;
        if (!C.SDL_GL_SetAttribute(@field(C, "SDL_GL_" ++ k), v)) {
            log.err("Failed to set OpenGL attribute {s}: {s}", .{ k, C.SDL_GetError() });
            return error.Failed;
        }
    }
    sdl.gl_context = C.SDL_GL_CreateContext(
        sdl.window,
    ) orelse {
        log.err("Failed to create OpenGL context: {s}", .{C.SDL_GetError()});
        return error.Failed;
    };
    errdefer _ = C.SDL_GL_DestroyContext(sdl.gl_context);

    // Use our OpenGL context
    if (!C.SDL_GL_MakeCurrent(sdl.window, sdl.gl_context)) {
        log.err("Failed to make GL context current: {s}", .{C.SDL_GetError()});
        return error.Failed;
    }
    errdefer _ = C.SDL_GL_MakeCurrent(sdl.window, null);

    // Return!
    return sdl;
}

pub fn deinit(sdl: *sdl_state_t) void {
    _ = C.SDL_GL_MakeCurrent(sdl.window, null);
    _ = C.SDL_GL_DestroyContext(sdl.gl_context);
    C.SDL_DestroyWindow(sdl.window);
    C.SDL_Quit();
}

pub fn send_frame(sdl: *sdl_state_t) !void {
    if (!C.SDL_GL_SwapWindow(sdl.window)) {
        log.err("Failed to swap window buffers: {s}", .{C.SDL_GetError()});
        return error.Failed;
    }
}
