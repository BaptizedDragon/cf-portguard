const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const core = b.addModule("cf_portguard", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });
    const exe = b.addExecutable(.{
        .name = "cf-portguard",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "cf_portguard", .module = core }},
        }),
    });
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = core });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run unit tests (never invokes nft)");
    test_step.dependOn(&run_tests.step);

    const run_step = b.step("run", "Run cf-portguard");
    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    run_step.dependOn(&run.step);

    const deploy_arch_name = b.graph.environ_map.get("CF_PORTGUARD_DEPLOY_ARCH") orelse "x86_64";
    const deploy_arch: std.Target.Cpu.Arch = if (std.mem.eql(u8, deploy_arch_name, "x86_64"))
        .x86_64
    else if (std.mem.eql(u8, deploy_arch_name, "aarch64"))
        .aarch64
    else
        @panic("CF_PORTGUARD_DEPLOY_ARCH must be x86_64 or aarch64");
    const linux_target = b.resolveTargetQuery(.{ .cpu_arch = deploy_arch, .os_tag = .linux, .abi = .musl });
    const linux_core = b.createModule(.{ .root_source_file = b.path("src/root.zig"), .target = linux_target });
    const linux_exe = b.addExecutable(.{
        .name = "cf-portguard",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = linux_target,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "cf_portguard", .module = linux_core }},
        }),
    });
    const deploy_tool = b.addExecutable(.{
        .name = "cf-portguard-deploy",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/deploy.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }),
    });
    const deploy_run = b.addRunArtifact(deploy_tool);
    deploy_run.addFileArg(linux_exe.getEmittedBin());
    deploy_run.addFileArg(b.path("packaging/systemd/cf-portguard.service"));
    deploy_run.addFileArg(b.path("packaging/systemd/cf-portguard.timer"));
    const deploy_step = b.step("deploy", "Deploy to Ubuntu using CF_PORTGUARD_DEPLOY_HOST and CF_PORTGUARD_PORTS");
    deploy_step.dependOn(&deploy_run.step);
    const deploy_artifacts_step = b.step("deploy-artifacts", "Compile the deploy helper and selected Linux artifact without connecting");
    deploy_artifacts_step.dependOn(&deploy_tool.step);
    deploy_artifacts_step.dependOn(&linux_exe.step);
}
