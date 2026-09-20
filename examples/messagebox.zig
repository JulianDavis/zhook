//! Hooks `user32!MessageBoxW` and rewrites the text, then calls through to the real one.
//!
//!     zig build run-example

const std = @import("std");
const zhook = @import("zhook");

const HWND = ?*anyopaque;
const MessageBoxWFn = fn (HWND, ?[*:0]const u16, ?[*:0]const u16, u32) callconv(.winapi) c_int;

extern "user32" fn MessageBoxW(HWND, ?[*:0]const u16, ?[*:0]const u16, u32) callconv(.winapi) c_int;

const Hooked = zhook.StaticHook("user32!MessageBoxW", MessageBoxWFn);

fn myMessageBoxW(hwnd: HWND, text: ?[*:0]const u16, caption: ?[*:0]const u16, flags: u32) callconv(.winapi) c_int {
    _ = text;
    _ = caption;
    // `original` is typed — no casting, and a signature mismatch would not compile.
    return Hooked.original()(
        hwnd,
        std.unicode.utf8ToUtf16LeStringLiteral("…intercepted by zhook"),
        std.unicode.utf8ToUtf16LeStringLiteral("zhook"),
        flags,
    );
}

pub fn main() !void {
    _ = try Hooked.installApi("user32.dll", "MessageBoxW", &myMessageBoxW);
    defer Hooked.remove() catch {};

    _ = MessageBoxW(
        null,
        std.unicode.utf8ToUtf16LeStringLiteral("you should never see this text"),
        std.unicode.utf8ToUtf16LeStringLiteral("original caption"),
        0,
    );
}
