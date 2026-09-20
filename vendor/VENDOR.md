# Vendored dependencies

## MinHook

- Upstream: https://github.com/TsudaKageyu/minhook
- Commit: `8af6b4acae5a9388fd742b56fa79ece89d96f823`
- Vendored: 2026-09-20
- Local changes: **none** — files are copied verbatim.

### Files taken

```
include/MinHook.h
src/buffer.c  src/buffer.h
src/hook.c
src/trampoline.c  src/trampoline.h
src/hde/*            (hde32/hde64 length disassembler + tables)
```

`src/hde/hde32.c` is compiled alongside `hde64.c` because `trampoline.c` includes whichever
matches the target architecture; both are cheap and it keeps the build arch-agnostic within
MinHook's x86/x86-64 scope.

### Updating

```
git clone --depth 1 https://github.com/TsudaKageyu/minhook /tmp/mh
cp /tmp/mh/include/MinHook.h        vendor/minhook/include/
cp /tmp/mh/src/*.c /tmp/mh/src/*.h  vendor/minhook/src/
cp /tmp/mh/src/hde/*               vendor/minhook/src/hde/
git -C /tmp/mh rev-parse HEAD       # record the commit above
zig build test
```

If `MinHook.h`'s `MH_STATUS` enum gains a member, `src/minhook.zig` must be updated to match —
there is a test asserting the numeric values of the first and last entries, which will fail if
the ordering shifts.
