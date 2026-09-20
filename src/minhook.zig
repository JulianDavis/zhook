//! Hand-written externs for MinHook's C API, plus MH_STATUS → Zig error mapping.
//!
//! The whole surface is 11 functions, so this is written by hand rather than run through
//! translate-c: no build-graph dependency, no generated noise, and the signatures stay readable.

const std = @import("std");

/// MinHook's status codes, matching the `MH_STATUS` enum in `MinHook.h` exactly.
pub const Status = enum(c_int) {
    unknown = -1,
    ok = 0,
    already_initialized,
    not_initialized,
    already_created,
    not_created,
    enabled,
    disabled,
    not_executable,
    unsupported_function,
    memory_alloc,
    memory_protect,
    module_not_found,
    function_not_found,
    _,
};

pub const Error = error{
    /// MinHook is in an unknown/invalid state.
    Unknown,
    AlreadyInitialized,
    NotInitialized,
    AlreadyCreated,
    NotCreated,
    /// The hook is already enabled.
    AlreadyEnabled,
    /// The hook is not enabled yet, or already disabled.
    NotEnabled,
    /// The target address is not in an executable page.
    NotExecutable,
    /// The target function is too short or otherwise cannot be safely patched.
    UnsupportedFunction,
    OutOfMemory,
    /// VirtualProtect failed on the target page.
    MemoryProtect,
    ModuleNotFound,
    FunctionNotFound,
};

/// `MH_ALL_HOOKS` — pass to enable/disable/queue to affect every created hook.
pub const all_hooks: ?*anyopaque = null;

pub extern "c" fn MH_Initialize() callconv(.winapi) Status;
pub extern "c" fn MH_Uninitialize() callconv(.winapi) Status;
pub extern "c" fn MH_CreateHook(target: ?*anyopaque, detour: ?*anyopaque, original: ?*?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_CreateHookApi(module: [*:0]const u16, proc_name: [*:0]const u8, detour: ?*anyopaque, original: ?*?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_CreateHookApiEx(module: [*:0]const u16, proc_name: [*:0]const u8, detour: ?*anyopaque, original: ?*?*anyopaque, target: ?*?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_RemoveHook(target: ?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_EnableHook(target: ?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_DisableHook(target: ?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_QueueEnableHook(target: ?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_QueueDisableHook(target: ?*anyopaque) callconv(.winapi) Status;
pub extern "c" fn MH_ApplyQueued() callconv(.winapi) Status;
pub extern "c" fn MH_StatusToString(status: Status) callconv(.winapi) [*:0]const u8;

/// Turn a `Status` into a Zig error union. `.ok` becomes `void`.
pub fn check(status: Status) Error!void {
    return switch (status) {
        .ok => {},
        .already_initialized => Error.AlreadyInitialized,
        .not_initialized => Error.NotInitialized,
        .already_created => Error.AlreadyCreated,
        .not_created => Error.NotCreated,
        .enabled => Error.AlreadyEnabled,
        .disabled => Error.NotEnabled,
        .not_executable => Error.NotExecutable,
        .unsupported_function => Error.UnsupportedFunction,
        .memory_alloc => Error.OutOfMemory,
        .memory_protect => Error.MemoryProtect,
        .module_not_found => Error.ModuleNotFound,
        .function_not_found => Error.FunctionNotFound,
        else => Error.Unknown,
    };
}

/// MinHook's own name for a status, e.g. "MH_ERROR_UNSUPPORTED_FUNCTION". Useful in log messages.
pub fn statusName(status: Status) []const u8 {
    return std.mem.span(MH_StatusToString(status));
}

test "status codes match MinHook.h ordering" {
    try std.testing.expectEqual(@as(c_int, -1), @intFromEnum(Status.unknown));
    try std.testing.expectEqual(@as(c_int, 0), @intFromEnum(Status.ok));
    try std.testing.expectEqual(@as(c_int, 1), @intFromEnum(Status.already_initialized));
    try std.testing.expectEqual(@as(c_int, 12), @intFromEnum(Status.function_not_found));
}

test "check maps every status" {
    try check(.ok);
    try std.testing.expectError(Error.UnsupportedFunction, check(.unsupported_function));
    try std.testing.expectError(Error.OutOfMemory, check(.memory_alloc));
    try std.testing.expectError(Error.Unknown, check(.unknown));
    try std.testing.expectError(Error.Unknown, check(@enumFromInt(9999)));
}
