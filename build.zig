const std = @import("std");
const zlinter = @import("zlinter");

const zon = @import("build.zig.zon");

const TarOp = struct {
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
};

pub fn build(b: *std.Build) void {
    const lib = b.addOptions();
    lib.addOption([]const u8, "name", @tagName(zon.name));
    lib.addOption([]const u8, "version", zon.version);

    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("neo4j", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .single_threaded = false,
        .imports = &.{
            .{ .name = "lib", .module = lib.createModule() },
        },
    });

    const mod_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/root.zig"),
            .target = target,
            .link_libc = true,
            .imports = &.{
                .{ .name = "lib", .module = lib.createModule() },
            },
        }),
    });

    const run_mod_tests = b.addRunArtifact(mod_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);

    const check_step = b.step("check", "ZLS check");
    check_step.dependOn(&mod_tests.step);

    const lint_step = b.step("lint", "Lint source code.");
    lint_step.dependOn(step: {
        var builder = zlinter.builder(b, .{});
        builder.addRule(.{ .builtin = .field_naming }, .{
            .struct_field_max_len = .{ .len = 100, .severity = .off },
            .struct_field_exclude_len = .{
                "w", "x", "y", "z",
                "id",
                "db",
            },
        });
        builder.addRule(.{ .builtin = .declaration_naming }, .{
            .decl_name_exclude_len = .{ "T", "id" },
        });
        builder.addRule(.{ .builtin = .function_naming }, .{});
        builder.addRule(.{ .builtin = .file_naming }, .{});
        builder.addRule(.{ .builtin = .switch_case_ordering }, .{});
        builder.addRule(.{ .builtin = .no_unused }, .{});
        builder.addRule(.{ .builtin = .no_deprecated }, .{});
        builder.addRule(.{ .builtin = .no_orelse_unreachable }, .{});
        break :step builder.build();
    });

    const tar_op = TarOp{ .target = target, .optimize = optimize };
    addBranch(
        b, tar_op, mod,
        test_step, check_step,
        "example", false,
    );
}

fn addBranch(
    b: *std.Build, tar_op: TarOp,
    mod: *std.Build.Module,
    test_step: *std.Build.Step,
    check_step: *std.Build.Step,
    comptime name: []const u8,
    link_libc: ?bool,
) void {
    const branch = b.addExecutable(.{
        .name = name ++ "-neo4j",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/" ++ name ++ "/main.zig"),
            .target = tar_op.target,
            .optimize = tar_op.optimize,
            .imports = &.{
                .{ .name = "neo4j", .module = mod },
            },
            .link_libc = link_libc,
        }),
    });
    b.installArtifact(branch);

    const branch_tests = b.addTest(.{ .root_module = branch.root_module });
    const run_branch_tests = b.addRunArtifact(branch_tests);
    test_step.dependOn(&run_branch_tests.step);

    const run = b.addRunArtifact(branch);
    run.step.dependOn(b.getInstallStep());
    if (b.args) |args| run.addArgs(args);

    const step = b.step(name, "");
    step.dependOn(&run.step);

    const check_branch = b.addExecutable(.{
        .name = name ++ "-neo4j",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/" ++ name ++ "/main.zig"),
            .target = tar_op.target,
            .optimize = tar_op.optimize,
            .imports = &.{
                .{ .name = "neo4j", .module = mod },
            },
            .link_libc = link_libc,
        }),
    });
    check_step.dependOn(&check_branch.step);
    check_step.dependOn(&branch_tests.step);
}
