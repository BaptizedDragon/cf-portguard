const std = @import("std");
const builtin = @import("builtin");
const core = @import("cf_portguard");

pub const version = "0.1.0";

pub fn run(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(allocator);
    defer allocator.free(args);
    var config_path: []const u8 = "/etc/cf-portguard.conf";
    var command: ?[]const u8 = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--config")) {
            i += 1;
            if (i >= args.len) return usageError("--config requires a path");
            config_path = args[i];
        } else if (command == null) command = args[i] else return usageError("unexpected argument");
    }
    const selected = command orelse "help";
    if (std.mem.eql(u8, selected, "help")) return printHelp(init.io);
    if (std.mem.eql(u8, selected, "version")) {
        try std.Io.File.writeStreamingAll(.stdout(), init.io, "cf-portguard " ++ version ++ "\n");
        return;
    }
    if (!std.mem.eql(u8, selected, "sync") and !std.mem.eql(u8, selected, "check") and !std.mem.eql(u8, selected, "print")) return usageError("unknown command");

    const bytes = std.Io.Dir.cwd().readFileAlloc(init.io, config_path, allocator, .limited(1024 * 1024)) catch |err| {
        std.log.err("event=config_read status=failed path={s} error={s}", .{ config_path, @errorName(err) });
        return err;
    };
    defer allocator.free(bytes);
    var cfg = core.config.parse(allocator, bytes) catch |err| {
        std.log.err("event=config_validation status=failed path={s} error={s}", .{ config_path, @errorName(err) });
        return err;
    };
    defer cfg.deinit(allocator);
    std.log.info("event=config_validation status=ok port_intervals={d} trusted_ipv4={d} trusted_ipv6={d}", .{ cfg.ports.items.len, cfg.trusted_ipv4.items.len, cfg.trusted_ipv6.items.len });

    var networks = core.cloudflare.fetch(allocator, init.io) catch |err| {
        std.log.err("event=cloudflare_fetch status=failed error={s}", .{@errorName(err)});
        return err;
    };
    defer networks.deinit(allocator);
    std.log.info("event=cloudflare_fetch status=ok etag={s} ipv4_ranges={d} ipv6_ranges={d}", .{ networks.etag, networks.ipv4.items.len, networks.ipv6.items.len });

    if (std.mem.eql(u8, selected, "check")) return checkSystem(allocator, init.io);
    if (std.mem.eql(u8, selected, "print")) {
        const rules = try core.nftables.render(allocator, &cfg, &networks, true);
        defer allocator.free(rules);
        try std.Io.File.writeStreamingAll(.stdout(), init.io, rules);
        return;
    }
    try sync(allocator, init.io, &cfg, &networks);
}

fn sync(allocator: std.mem.Allocator, io: std.Io, cfg: *const core.config.Config, networks: *const core.cloudflare.Networks) !void {
    if (builtin.os.tag != .linux) return error.NftablesRequiresLinux;
    if (std.os.linux.geteuid() != 0) {
        std.log.err("event=privilege_check status=failed required=CAP_NET_ADMIN hint=run-via-systemd-or-sudo", .{});
        return error.InsufficientPrivileges;
    }
    const exists = tableExists(allocator, io) catch |err| {
        std.log.err("event=nft_probe status=failed error={s}", .{@errorName(err)});
        return err;
    };
    const rules = try core.nftables.render(allocator, cfg, networks, exists);
    defer allocator.free(rules);
    var child = try std.process.spawn(io, .{ .argv = &.{ "nft", "-f", "-" }, .stdin = .pipe, .stdout = .inherit, .stderr = .inherit });
    defer child.kill(io);
    try std.Io.File.writeStreamingAll(child.stdin.?, io, rules);
    child.stdin.?.close(io);
    child.stdin = null;
    const term = try child.wait(io);
    switch (term) {
        .exited => |code| if (code != 0) return error.NftTransactionFailed,
        else => return error.NftTransactionFailed,
    }
    std.log.info("event=firewall_sync status=ok changed=true table=inet/cf_portguard", .{});
}

fn tableExists(allocator: std.mem.Allocator, io: std.Io) !bool {
    const result = try std.process.run(allocator, io, .{ .argv = &.{ "nft", "list", "table", "inet", "cf_portguard" }, .stdout_limit = .limited(1024 * 1024), .stderr_limit = .limited(1024 * 1024) });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    return switch (result.term) {
        .exited => |code| code == 0,
        else => false,
    };
}

fn checkSystem(allocator: std.mem.Allocator, io: std.Io) !void {
    if (builtin.os.tag != .linux) return error.NftablesRequiresLinux;
    const result = try std.process.run(allocator, io, .{ .argv = &.{ "nft", "--version" }, .stdout_limit = .limited(64 * 1024), .stderr_limit = .limited(64 * 1024) });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    switch (result.term) {
        .exited => |code| if (code != 0) return error.NftUnavailable,
        else => return error.NftUnavailable,
    }
    std.log.info("event=system_check status=ok nft={s}", .{std.mem.trim(u8, result.stdout, " \r\n\t")});
}

fn printHelp(io: std.Io) !void {
    try std.Io.File.writeStreamingAll(.stdout(), io,
        \\Usage: cf-portguard [--config PATH] COMMAND
        \\
        \\Commands:
        \\  sync     fetch, validate, and atomically reconcile nftables
        \\  check    validate config, connectivity, and nft availability
        \\  print    print the nftables transaction without applying it
        \\  version  print version
        \\  help     show this help
        \\
    );
}

fn usageError(message: []const u8) error{InvalidArguments} {
    std.log.err("event=arguments status=failed message={s}", .{message});
    return error.InvalidArguments;
}
