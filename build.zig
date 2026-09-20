const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{ .default_target = .{
        .cpu_arch = .x86_64,
        .os_tag = .windows,
    } });
    const optimize = b.standardOptimizeOption(.{});

    // ------------------------------------------------------------------ the module
    // Consumers do: zhook_dep.module("zhook") — the vendored MinHook comes along with it.
    const mod = b.addModule("zhook", .{
        .root_source_file = b.path("src/zhook.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    addMinHook(b, mod);

    // ------------------------------------------------------------------ tests
    const tests = b.addTest(.{ .root_module = mod });
    const run_tests = b.addRunArtifact(tests);
    b.step("test", "Run zhook's tests").dependOn(&run_tests.step);

    // ------------------------------------------------------------------ example
    const example_mod = b.createModule(.{
        .root_source_file = b.path("examples/messagebox.zig"),
        .target = target,
        .optimize = optimize,
    });
    example_mod.addImport("zhook", mod);
    const example = b.addExecutable(.{ .name = "messagebox", .root_module = example_mod });
    b.step("example", "Build the MessageBoxW hooking example")
        .dependOn(&b.addInstallArtifact(example, .{}).step);

    const run_example = b.addRunArtifact(example);
    b.step("run-example", "Build and run the example").dependOn(&run_example.step);
}

/// Compile the vendored MinHook C sources into `mod`.
///
/// Exposed so a consumer that builds zhook's source directly (rather than through the package
/// manager) can reuse it. Normal consumers don't need to call this.
pub fn addMinHook(b: *std.Build, mod: *std.Build.Module) void {
    mod.addIncludePath(b.path("vendor/minhook/include"));
    mod.addCSourceFiles(.{
        .root = b.path("vendor/minhook/src"),
        .files = &.{
            "buffer.c",
            "hook.c",
            "trampoline.c",
            "hde/hde32.c",
            "hde/hde64.c",
        },
        .flags = &.{
            "-std=c99",
            // MinHook's own headers live next to the .c files.
            "-Wno-unused-parameter",
        },
    });
}
