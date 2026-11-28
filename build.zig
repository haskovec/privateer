const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // SDL3 dependency
    const sdl_dep = b.dependency("sdl", .{
        .optimize = optimize,
        .target = target,
    });
    const sdl_lib = sdl_dep.artifact("SDL3");

    // Translate SDL3 C headers to a Zig module (Zig 0.17+ replaces @cImport)
    const sdl_include_tree = sdl_lib.getEmittedIncludeTree();
    const sdl_c_translate = b.addTranslateC(.{
        .root_source_file = sdl_include_tree.path(b, "SDL3/SDL.h"),
        .target = target,
        .optimize = optimize,
    });
    sdl_c_translate.addIncludePath(sdl_include_tree);
    const sdl_c_mod = sdl_c_translate.createModule();

    // Core engine module (library)
    const engine_mod = b.addModule("privateer", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .imports = &.{
            .{ .name = "sdl_c", .module = sdl_c_mod },
        },
    });
    engine_mod.linkLibrary(sdl_lib);

    // Main game executable
    const exe = b.addExecutable(.{
        .name = "privateer",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "privateer", .module = engine_mod },
            },
        }),
    });
    exe.root_module.linkLibrary(sdl_dep.artifact("SDL3"));
    b.installArtifact(exe);

    // Asset extraction CLI tool
    const extract_exe = b.addExecutable(.{
        .name = "privateer-extract",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/extract_cli.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "privateer", .module = engine_mod },
            },
        }),
    });
    b.installArtifact(extract_exe);

    // Asset repacking CLI tool
    const repack_exe = b.addExecutable(.{
        .name = "privateer-repack",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/repack_cli.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "privateer", .module = engine_mod },
            },
        }),
    });
    b.installArtifact(repack_exe);

    // Run step
    const run_step = b.step("run", "Run the game");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();

    // Extract step
    const extract_step = b.step("extract", "Run the asset extraction tool");
    const extract_cmd = b.addRunArtifact(extract_exe);
    extract_step.dependOn(&extract_cmd.step);
    extract_cmd.step.dependOn(b.getInstallStep());
    extract_cmd.addPassthruArgs();

    // Repack step
    const repack_step = b.step("repack", "Run the asset repacking tool");
    const repack_cmd = b.addRunArtifact(repack_exe);
    repack_step.dependOn(&repack_cmd.step);
    repack_cmd.step.dependOn(b.getInstallStep());
    repack_cmd.addPassthruArgs();

    // Sprite viewer CLI tool
    const sprite_exe = b.addExecutable(.{
        .name = "privateer-sprite",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/cli/sprite_cli.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "privateer", .module = engine_mod },
            },
        }),
    });
    b.installArtifact(sprite_exe);

    // Sprite step
    const sprite_step = b.step("sprite", "Run the sprite viewer tool");
    const sprite_cmd = b.addRunArtifact(sprite_exe);
    sprite_step.dependOn(&sprite_cmd.step);
    sprite_cmd.step.dependOn(b.getInstallStep());
    sprite_cmd.addPassthruArgs();

    // Engine module tests
    const mod_tests = b.addTest(.{
        .root_module = engine_mod,
    });
    const run_mod_tests = b.addRunArtifact(mod_tests);

    // Executable tests
    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });
    const run_exe_tests = b.addRunArtifact(exe_tests);

    // Extract CLI tests
    const extract_tests = b.addTest(.{
        .root_module = extract_exe.root_module,
    });
    const run_extract_tests = b.addRunArtifact(extract_tests);

    // Repack CLI tests
    const repack_tests = b.addTest(.{
        .root_module = repack_exe.root_module,
    });
    const run_repack_tests = b.addRunArtifact(repack_tests);

    // Sprite CLI tests
    const sprite_tests = b.addTest(.{
        .root_module = sprite_exe.root_module,
    });
    const run_sprite_tests = b.addRunArtifact(sprite_tests);

    // Test step runs all test suites
    const test_step = b.step("test", "Run all unit tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_exe_tests.step);
    test_step.dependOn(&run_extract_tests.step);
    test_step.dependOn(&run_repack_tests.step);
    test_step.dependOn(&run_sprite_tests.step);
}
