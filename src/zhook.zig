//! zhook — typed x86-64 function hooking for Zig, on top of MinHook.
//!
//! The point of this wrapper is that `original()` comes back **typed**. MinHook hands you a
//! `void*`; every call site then casts it by hand, and one wrong cast is a silent ABI mismatch.
//! Here the trampoline carries the same `Fn` type as the detour, so a mismatch is a compile error.
//!
//!     const Sig = fn (c_int) callconv(.c) c_int;
//!     var hook: zhook.Hook(Sig) = .empty;
//!
//!     const original = try hook.install(&target, &detour);
//!     _ = original(41);           // typed, no casts
//!     try hook.disable();
//!
//! Windows x86-64 only (that is MinHook's scope, and ours).

const std = @import("std");
const builtin = @import("builtin");

pub const minhook = @import("minhook.zig");
pub const Error = minhook.Error;
pub const Status = minhook.Status;

comptime {
    if (builtin.os.tag != .windows) @compileError("zhook is Windows-only");
    if (builtin.cpu.arch != .x86_64 and builtin.cpu.arch != .x86)
        @compileError("zhook supports x86-64 and x86 only (MinHook's scope)");
}

// ---------------------------------------------------------------------------- lifecycle

/// Initialise MinHook. Idempotent and thread-safe — calling it twice is not an error, and
/// `Hook.create` calls it for you, so most users never need this.
pub fn init() Error!void {
    minhook.check(minhook.MH_Initialize()) catch |e| switch (e) {
        Error.AlreadyInitialized => {},
        else => return e,
    };
}

/// Remove every hook and tear MinHook down. Idempotent.
pub fn deinit() Error!void {
    minhook.check(minhook.MH_Uninitialize()) catch |e| switch (e) {
        Error.NotInitialized => {},
        else => return e,
    };
}

/// Enable every created hook at once.
pub fn enableAll() Error!void {
    return minhook.check(minhook.MH_EnableHook(minhook.all_hooks));
}

/// Disable every created hook at once.
pub fn disableAll() Error!void {
    return minhook.check(minhook.MH_DisableHook(minhook.all_hooks));
}

/// Queue every created hook for enabling; apply with `applyQueued`.
pub fn queueEnableAll() Error!void {
    return minhook.check(minhook.MH_QueueEnableHook(minhook.all_hooks));
}

/// Queue every created hook for disabling; apply with `applyQueued`.
pub fn queueDisableAll() Error!void {
    return minhook.check(minhook.MH_QueueDisableHook(minhook.all_hooks));
}

/// Apply all queued enable/disable operations in a single suspend-resume of other threads.
/// Prefer this over enabling hooks one at a time when installing many at once: it is both faster
/// and avoids other threads observing a half-installed set of hooks.
pub fn applyQueued() Error!void {
    return minhook.check(minhook.MH_ApplyQueued());
}

// ---------------------------------------------------------------------------- Hook

/// A single hook on a function of type `Fn`.
///
/// `Fn` is a *function type*, not a pointer: `fn (c_int) callconv(.c) c_int`.
/// Almost always you want an explicit `callconv` — the default Zig convention is unspecified
/// and must never be used for a function you did not compile yourself.
///
/// Store one of these per hook. It is a plain value with no allocation; `.empty` is the
/// zero state, so a container-level `var h: Hook(Sig) = .empty;` works as static storage.
pub fn Hook(comptime Fn: type) type {
    const info = @typeInfo(Fn);
    if (info != .@"fn") @compileError(
        "zhook.Hook expects a function type such as `fn (i32) callconv(.c) i32`, got " ++
            @typeName(Fn),
    );
    if (info.@"fn".is_generic or info.@"fn".is_var_args) @compileError(
        "zhook.Hook cannot hook generic or variadic functions: " ++ @typeName(Fn),
    );

    return struct {
        const Self = @This();

        /// The hooked function's type.
        pub const Signature = Fn;
        /// A callable pointer to it.
        pub const Ptr = *const Fn;

        pub const State = enum { none, created, enabled };

        target: ?*anyopaque = null,
        trampoline: ?Ptr = null,
        state: State = .none,

        /// The zero value. Use for static storage: `var h: Hook(Sig) = .empty;`
        pub const empty: Self = .{};

        // ------------------------------------------------------------------ create

        /// Create (but do not enable) a hook on `target`. Returns the typed trampoline.
        pub fn create(self: *Self, target: Ptr, detour: Ptr) Error!Ptr {
            return self.createAt(@intFromPtr(target), detour);
        }

        /// Same as `create`, but the target is a raw address — e.g. `module_base + rva`.
        pub fn createAt(self: *Self, address: usize, detour: Ptr) Error!Ptr {
            if (self.state != .none) return Error.AlreadyCreated;
            if (address == 0) return Error.NotExecutable;

            try init();

            const target: *anyopaque = @ptrFromInt(address);
            var trampoline: ?*anyopaque = null;
            try minhook.check(minhook.MH_CreateHook(target, @constCast(detour), &trampoline));

            self.target = target;
            self.trampoline = @ptrCast(@alignCast(trampoline orelse return Error.Unknown));
            self.state = .created;
            return self.trampoline.?;
        }

        /// Create a hook on an exported function, resolving `module`/`proc_name` the way
        /// `GetProcAddress` would. `module` is a comptime literal so it can be widened to UTF-16
        /// at compile time.
        pub fn createApi(
            self: *Self,
            comptime module: []const u8,
            proc_name: [:0]const u8,
            detour: Ptr,
        ) Error!Ptr {
            if (self.state != .none) return Error.AlreadyCreated;

            try init();

            const module_w = std.unicode.utf8ToUtf16LeStringLiteral(module);
            var trampoline: ?*anyopaque = null;
            var target: ?*anyopaque = null;
            try minhook.check(minhook.MH_CreateHookApiEx(
                module_w,
                proc_name.ptr,
                @constCast(detour),
                &trampoline,
                &target,
            ));

            self.target = target;
            self.trampoline = @ptrCast(@alignCast(trampoline orelse return Error.Unknown));
            self.state = .created;
            return self.trampoline.?;
        }

        // ------------------------------------------------------------------ install (create + enable)

        /// `create` followed by `enable`. The common case.
        pub fn install(self: *Self, target: Ptr, detour: Ptr) Error!Ptr {
            const trampoline = try self.create(target, detour);
            errdefer self.remove() catch {};
            try self.enable();
            return trampoline;
        }

        /// `createAt` followed by `enable`.
        pub fn installAt(self: *Self, address: usize, detour: Ptr) Error!Ptr {
            const trampoline = try self.createAt(address, detour);
            errdefer self.remove() catch {};
            try self.enable();
            return trampoline;
        }

        /// `createApi` followed by `enable`.
        pub fn installApi(
            self: *Self,
            comptime module: []const u8,
            proc_name: [:0]const u8,
            detour: Ptr,
        ) Error!Ptr {
            const trampoline = try self.createApi(module, proc_name, detour);
            errdefer self.remove() catch {};
            try self.enable();
            return trampoline;
        }

        // ------------------------------------------------------------------ enable / disable / remove

        pub fn enable(self: *Self) Error!void {
            if (self.state == .none) return Error.NotCreated;
            try minhook.check(minhook.MH_EnableHook(self.target));
            self.state = .enabled;
        }

        pub fn disable(self: *Self) Error!void {
            if (self.state == .none) return Error.NotCreated;
            try minhook.check(minhook.MH_DisableHook(self.target));
            self.state = .created;
        }

        /// Disable (if needed) and destroy the hook, returning to the `.empty` state.
        pub fn remove(self: *Self) Error!void {
            if (self.state == .none) return;
            try minhook.check(minhook.MH_RemoveHook(self.target));
            self.* = .empty;
        }

        /// Queue this hook for enabling; apply with `applyQueued`.
        pub fn queueEnable(self: *Self) Error!void {
            if (self.state == .none) return Error.NotCreated;
            return minhook.check(minhook.MH_QueueEnableHook(self.target));
        }

        /// Queue this hook for disabling; apply with `applyQueued`.
        pub fn queueDisable(self: *Self) Error!void {
            if (self.state == .none) return Error.NotCreated;
            return minhook.check(minhook.MH_QueueDisableHook(self.target));
        }

        // ------------------------------------------------------------------ accessors

        /// The typed trampoline — call this from your detour to reach the original function.
        /// Panics if the hook was never created; use `originalOrNull` if that is reachable.
        pub fn original(self: Self) Ptr {
            return self.trampoline orelse @panic(
                "zhook: original() called before the hook was created",
            );
        }

        pub fn originalOrNull(self: Self) ?Ptr {
            return self.trampoline;
        }

        pub fn isCreated(self: Self) bool {
            return self.state != .none;
        }

        pub fn isEnabled(self: Self) bool {
            return self.state == .enabled;
        }

        /// The address that was hooked. Useful for logging and for correlating with a disassembler.
        pub fn targetAddress(self: Self) usize {
            return @intFromPtr(self.target);
        }
    };
}

// ---------------------------------------------------------------------------- StaticHook

/// A `Hook` whose storage is a global, so callers don't have to hold the value themselves.
///
/// `key` makes the instantiation unique. **This matters**: Zig memoises generic types by their
/// comptime arguments, so two `StaticHook`s that share a key *and* a signature are the same type
/// and share one trampoline. Use something genuinely distinct — an RVA, or the function's name:
///
///     const MessageBoxHook = zhook.StaticHook("user32!MessageBoxW", MessageBoxWFn);
///     _ = try MessageBoxHook.installApi("user32.dll", "MessageBoxW", &myMessageBoxW);
///     ...
///     MessageBoxHook.original()(null, "hi", "title", 0);
pub fn StaticHook(comptime key: anytype, comptime Fn: type) type {
    return struct {
        /// `key` MUST be referenced here. A comptime parameter that the returned struct does not
        /// capture does not contribute to the type's identity, so dropping this line would make
        /// every `StaticHook` with the same `Fn` the *same type* — silently sharing one
        /// trampoline across unrelated hooks. There is a test pinning this; do not "clean it up".
        pub const hook_key = key;

        pub const H = Hook(Fn);
        pub const Signature = Fn;
        pub const Ptr = H.Ptr;

        pub var state: H = .empty;

        pub fn create(target: Ptr, detour: Ptr) Error!Ptr {
            return state.create(target, detour);
        }
        pub fn createAt(address: usize, detour: Ptr) Error!Ptr {
            return state.createAt(address, detour);
        }
        pub fn install(target: Ptr, detour: Ptr) Error!Ptr {
            return state.install(target, detour);
        }
        pub fn installAt(address: usize, detour: Ptr) Error!Ptr {
            return state.installAt(address, detour);
        }
        pub fn installApi(comptime module: []const u8, proc_name: [:0]const u8, detour: Ptr) Error!Ptr {
            return state.installApi(module, proc_name, detour);
        }
        pub fn enable() Error!void {
            return state.enable();
        }
        pub fn disable() Error!void {
            return state.disable();
        }
        pub fn remove() Error!void {
            return state.remove();
        }
        pub fn original() Ptr {
            return state.original();
        }
        pub fn originalOrNull() ?Ptr {
            return state.originalOrNull();
        }
        pub fn isEnabled() bool {
            return state.isEnabled();
        }
    };
}

// ---------------------------------------------------------------------------- tests

const testing = std.testing;

const AddFn = fn (c_int) callconv(.c) c_int;

noinline fn addOne(x: c_int) callconv(.c) c_int {
    return x + 1;
}

noinline fn addOneHundred(x: c_int) callconv(.c) c_int {
    return x + 100;
}

/// Held in a `var` so the compiler must emit a real indirect call rather than folding the
/// hooked function's body into the test.
var add_fn: *const AddFn = &addOne;

test "hook, call, original, disable, re-enable, remove" {
    try init();
    defer deinit() catch {};

    var hook: Hook(AddFn) = .empty;
    try testing.expect(!hook.isCreated());

    const original = try hook.install(&addOne, &addOneHundred);
    try testing.expect(hook.isEnabled());
    try testing.expect(hook.targetAddress() != 0);

    // The patched function now runs the detour...
    try testing.expectEqual(@as(c_int, 101), add_fn(1));
    // ...while the trampoline still reaches the real one.
    try testing.expectEqual(@as(c_int, 2), original(1));

    try hook.disable();
    try testing.expect(!hook.isEnabled());
    try testing.expectEqual(@as(c_int, 2), add_fn(1));

    try hook.enable();
    try testing.expectEqual(@as(c_int, 101), add_fn(1));

    try hook.remove();
    try testing.expect(!hook.isCreated());
    try testing.expectEqual(@as(c_int, 2), add_fn(1));
}

test "double create is rejected" {
    try init();
    defer deinit() catch {};

    var hook: Hook(AddFn) = .empty;
    _ = try hook.create(&addOne, &addOneHundred);
    defer hook.remove() catch {};

    try testing.expectError(Error.AlreadyCreated, hook.create(&addOne, &addOneHundred));
}

test "operations before create are rejected" {
    var hook: Hook(AddFn) = .empty;
    try testing.expectError(Error.NotCreated, hook.enable());
    try testing.expectError(Error.NotCreated, hook.disable());
    try testing.expectEqual(@as(?Hook(AddFn).Ptr, null), hook.originalOrNull());
    // remove() on an untouched hook is a no-op, not an error.
    try hook.remove();
}

test "init and deinit are idempotent" {
    try init();
    try init();
    try deinit();
    try deinit();
}

test "StaticHook keeps its own storage" {
    try init();
    defer deinit() catch {};

    const A = StaticHook("test.addOne", AddFn);
    const B = StaticHook("test.other", AddFn);
    try testing.expect(A != B); // distinct keys => distinct types => distinct storage
    try testing.expect(A == StaticHook("test.addOne", AddFn)); // same key => same storage

    _ = try A.installAt(@intFromPtr(&addOne), &addOneHundred);
    defer A.remove() catch {};

    try testing.expectEqual(@as(c_int, 101), add_fn(1));
    try testing.expectEqual(@as(c_int, 2), A.original()(1));
    try testing.expect(!B.isEnabled());
}

extern "kernel32" fn VirtualAlloc(addr: ?*anyopaque, size: usize, kind: u32, protect: u32) callconv(.winapi) ?[*]u8;
extern "kernel32" fn VirtualFree(addr: *anyopaque, size: usize, kind: u32) callconv(.winapi) std.os.windows.BOOL;

const LoadFn = fn (obj: [*]const u8) callconv(.c) usize;

fn loadDetour(_: [*]const u8) callconv(.c) usize {
    return 0xDE7002;
}

// Regression: hde64 reads disp32/imm32 as `*(uint32_t *)p` at whatever offset the instruction
// puts them. Under Zig's default UBSan for C (Debug/ReleaseSafe) that was a "misaligned load"
// panic → exit code 3, which silently killed a real game on its first hook of a function
// starting `sub rsp,38h; mov rcx,[rcx+0E8h]`. build.zig now passes -fno-sanitize=undefined.
test "hooking a prologue with an unaligned disp32 does not trip UBSan" {
    // sub rsp,38h ; mov rax,[rcx+0E8h] ; add rsp,38h ; ret   — disp32 at offset 7.
    const code = [_]u8{ 0x48, 0x83, 0xEC, 0x38, 0x48, 0x8B, 0x81, 0xE8, 0x00, 0x00, 0x00, 0x48, 0x83, 0xC4, 0x38, 0xC3 };
    // MEM_COMMIT|MEM_RESERVE, PAGE_EXECUTE_READWRITE; page-aligned, so offset 7 is misaligned.
    const mem = VirtualAlloc(null, 4096, 0x3000, 0x40) orelse return error.SkipZigTest;
    defer _ = VirtualFree(mem, 0, 0x8000);
    @memcpy(mem[0..code.len], &code);

    try init();
    defer deinit() catch {};

    var obj = [_]u8{0} ** 0x100;
    std.mem.writeInt(usize, obj[0xE8..][0..8], 0x1234, .little);
    const target: *const LoadFn = @ptrCast(mem);

    var hook: Hook(LoadFn) = .empty;
    const original = try hook.installAt(@intFromPtr(mem), &loadDetour);
    defer hook.remove() catch {};

    try testing.expectEqual(@as(usize, 0xDE7002), target(&obj));
    try testing.expectEqual(@as(usize, 0x1234), original(&obj)); // relocated mov still works
}

test "createAt rejects a null address" {
    var hook: Hook(AddFn) = .empty;
    try testing.expectError(Error.NotExecutable, hook.createAt(0, &addOneHundred));
}

// Pins the language behaviour `StaticHook` depends on.
//
// Zig identifies a generic struct by the comptime values it *captures*, not by the arguments
// passed to the function that returned it. A parameter the body ignores is not part of the
// identity — so an uncaptured key silently collapses distinct instantiations into one type
// with one set of globals. If this test ever fails, `StaticHook`'s `hook_key` is load-bearing
// and something removed it.
test "an uncaptured comptime parameter does not affect type identity" {
    const Uncaptured = struct {
        fn T(comptime key: anytype, comptime P: type) type {
            _ = key;
            return struct {
                pub var slot: ?P = null;
            };
        }
    }.T;
    const Captured = struct {
        fn T(comptime key: anytype, comptime P: type) type {
            return struct {
                pub const k = key;
                pub var slot: ?P = null;
            };
        }
    }.T;

    try testing.expect(Uncaptured("a", u32) == Uncaptured("b", u32));
    try testing.expect(Captured("a", u32) != Captured("b", u32));
    try testing.expect(Captured(@as(u32, 1), u32) != Captured(@as(u32, 2), u32));
}

test {
    testing.refAllDecls(minhook);
}
