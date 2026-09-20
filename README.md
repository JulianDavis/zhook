# zhook

Typed x86-64 function hooking for Zig, wrapping [MinHook](https://github.com/TsudaKageyu/minhook).

The point of the wrapper is that **`original()` comes back typed**. MinHook hands you a `void*`;
every call site then casts it by hand, and one wrong cast is a silent ABI mismatch that corrupts
the stack in a way that surfaces somewhere else entirely. Here the trampoline carries the same
function type as the detour, so a mismatch is a compile error.

```zig
const zhook = @import("zhook");

const AddFn = fn (c_int) callconv(.c) c_int;
var hook: zhook.Hook(AddFn) = .empty;

fn detour(x: c_int) callconv(.c) c_int {
    return hook.original()(x) * 2;   // typed — no casts
}

pub fn main() !void {
    _ = try hook.install(&target, &detour);
    defer hook.remove() catch {};
    // ...
}
```

Requires **Zig 0.16.0**. Windows x86-64 (and x86) only — that is MinHook's scope, and ours.

## Status

Working. `zig build test` runs 10 tests including a real end-to-end hook (patch a function, call
it, call through the trampoline, disable, re-enable, remove).

```
zig build test          # tests
zig build example       # build the MessageBoxW example
zig build run-example   # build and run it
```

## Using it from another project

`build.zig.zon`:

```zig
.dependencies = .{
    .zhook = .{ .path = "../zhook" },   // or .url/.hash for a fetched copy
},
```

`build.zig`:

```zig
const zhook = b.dependency("zhook", .{ .target = target, .optimize = optimize });
my_module.addImport("zhook", zhook.module("zhook"));
```

The vendored MinHook C sources are compiled as part of the module — nothing else to wire up, and
no system dependency. The module sets `link_libc`.

## API

### Lifecycle

`init()` and `deinit()` are idempotent and thread-safe. You rarely need `init()` — `create`/
`install` call it for you.

```zig
try zhook.init();
defer zhook.deinit() catch {};

try zhook.enableAll();        // MH_ALL_HOOKS
try zhook.disableAll();
try zhook.queueEnableAll();   // batch: queue many, then...
try zhook.applyQueued();      // ...apply in one thread suspend/resume
```

Prefer the queue when installing many hooks at once: it is faster, and other threads never observe
a half-installed set.

### `Hook(Fn)`

A plain value, no allocation. `Fn` is a *function type*, not a pointer.

```zig
var h: zhook.Hook(fn (c_int) callconv(.c) c_int) = .empty;

try h.create(target, detour);            // create, don't enable
try h.createAt(base + rva, detour);      // by address
try h.createApi("user32.dll", "MessageBoxW", detour);

try h.install(target, detour);           // create + enable  ← the common case
try h.installAt(base + rva, detour);
try h.installApi("user32.dll", "MessageBoxW", detour);

try h.enable();
try h.disable();
try h.remove();                          // back to .empty

try h.queueEnable();                     // batch with zhook.applyQueued()
try h.queueDisable();

h.original()                             // *const Fn — panics if never created
h.originalOrNull()                       // ?*const Fn
h.isCreated() / h.isEnabled()
h.targetAddress()                        // usize, for logging / disassembler correlation
```

Because `.empty` is the zero value, a container-level `var h: Hook(Sig) = .empty;` works fine as
static storage.

### `StaticHook(key, Fn)`

Same thing with the storage as a global, so callers don't hold the value:

```zig
const MB = zhook.StaticHook("user32!MessageBoxW", MessageBoxWFn);

_ = try MB.installApi("user32.dll", "MessageBoxW", &myMessageBoxW);
MB.original()(null, text, caption, 0);
```

> ⚠️ **`key` must be genuinely distinct per hook.** Zig identifies a generic struct by the comptime
> values it *captures*. Two `StaticHook`s sharing a key *and* a signature are literally the same
> type and share one trampoline. Use an RVA, or a `"module!function"` string.
>
> The corollary, which cost a bug during development: a comptime parameter the body **ignores**
> does not contribute to type identity at all. `StaticHook` therefore captures `key` in a
> `pub const hook_key`. That line looks removable and is not — there's a test pinning it.

### Errors

`zhook.Error` maps MinHook's `MH_STATUS` one-to-one:

| MinHook | zhook |
|---|---|
| `MH_ERROR_ENABLED` | `error.AlreadyEnabled` |
| `MH_ERROR_DISABLED` | `error.NotEnabled` |
| `MH_ERROR_NOT_EXECUTABLE` | `error.NotExecutable` |
| `MH_ERROR_UNSUPPORTED_FUNCTION` | `error.UnsupportedFunction` — target too short to patch |
| `MH_ERROR_MEMORY_ALLOC` | `error.OutOfMemory` |
| … | … |

`zhook.minhook` exposes the raw externs and `Status` if you need them.

## Layout

```
src/zhook.zig      the public API
src/minhook.zig    hand-written externs + MH_STATUS → error mapping
vendor/minhook/    MinHook C sources, vendored
examples/          MessageBoxW hooking example
```

MinHook is vendored rather than submoduled — it's ~4,000 lines that change once a year, and a
submodule is one more thing to initialise. Upstream commit is recorded in `vendor/VENDOR.md`.

## Notes

- **The detour and the target must have identical signatures**, including `callconv`. The type
  system enforces this.
- **Always give the signature an explicit `callconv`.** Zig's default convention is unspecified
  and must never be used for a function you did not compile yourself.
- **A hooked function calls the detour**, including when *you* call it. To reach the real one, go
  through `original()`.
- MinHook needs the target in an executable page and long enough to patch; a very short function
  yields `error.UnsupportedFunction` rather than corrupting anything.
