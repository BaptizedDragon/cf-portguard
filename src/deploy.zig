const std = @import("std");
const config = @import("config.zig");

const max_output = std.Io.Limit.limited(1024 * 1024);

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(allocator);
    defer allocator.free(args);
    if (args.len != 4) return error.InvalidBuildInvocation;

    const host = init.environ_map.get("CF_PORTGUARD_DEPLOY_HOST") orelse return missing("CF_PORTGUARD_DEPLOY_HOST");
    const ports = init.environ_map.get("CF_PORTGUARD_PORTS") orelse return missing("CF_PORTGUARD_PORTS");
    const ssh_port = init.environ_map.get("CF_PORTGUARD_SSH_PORT") orelse "22";
    try validateHost(host);
    const parsed_ssh_port = std.fmt.parseInt(u16, ssh_port, 10) catch return error.InvalidSshPort;
    if (parsed_ssh_port == 0) return error.InvalidSshPort;
    try validatePortsSetting(ports);

    const config_text = try std.fmt.allocPrint(allocator, "# Installed by cf-portguard deploy\nports = {s}\n", .{ports});
    defer allocator.free(config_text);
    var parsed = config.parse(allocator, config_text) catch |err| {
        std.log.err("event=deploy_validation status=failed field=ports error={s}", .{@errorName(err)});
        return err;
    };
    defer parsed.deinit(allocator);

    var nonce_bytes: [8]u8 = undefined;
    try io.randomSecure(&nonce_bytes);
    const nonce = std.mem.readInt(u64, &nonce_bytes, .little);
    const local_config = try std.fmt.allocPrint(allocator, "/tmp/cf-portguard-{x}.conf", .{nonce});
    defer allocator.free(local_config);
    defer std.Io.Dir.deleteFileAbsolute(io, local_config) catch {};
    {
        const config_file = try std.Io.Dir.createFileAbsolute(io, local_config, .{ .exclusive = true });
        defer config_file.close(io);
        try std.Io.File.writeStreamingAll(config_file, io, config_text);
    }

    const remote_base = try std.fmt.allocPrint(allocator, "/tmp/cf-portguard-deploy-{x}", .{nonce});
    defer allocator.free(remote_base);
    const remote_binary = try std.fmt.allocPrint(allocator, "{s}.bin", .{remote_base});
    defer allocator.free(remote_binary);
    const remote_service = try std.fmt.allocPrint(allocator, "{s}.service", .{remote_base});
    defer allocator.free(remote_service);
    const remote_timer = try std.fmt.allocPrint(allocator, "{s}.timer", .{remote_base});
    defer allocator.free(remote_timer);
    const remote_config = try std.fmt.allocPrint(allocator, "{s}.conf", .{remote_base});
    defer allocator.free(remote_config);

    const remote_binary_spec = try remoteSpec(allocator, host, remote_binary);
    defer allocator.free(remote_binary_spec);
    const remote_service_spec = try remoteSpec(allocator, host, remote_service);
    defer allocator.free(remote_service_spec);
    const remote_timer_spec = try remoteSpec(allocator, host, remote_timer);
    defer allocator.free(remote_timer_spec);
    const remote_config_spec = try remoteSpec(allocator, host, remote_config);
    defer allocator.free(remote_config_spec);

    var cleanup = Cleanup{ .allocator = allocator, .io = io, .host = host, .ssh_port = ssh_port, .paths = &.{ remote_binary, remote_service, remote_timer, remote_config } };
    defer cleanup.run();

    std.log.info("event=deploy status=uploading host={s}", .{host});
    try scp(allocator, io, ssh_port, args[1], remote_binary_spec);
    try scp(allocator, io, ssh_port, args[2], remote_service_spec);
    try scp(allocator, io, ssh_port, args[3], remote_timer_spec);
    try scp(allocator, io, ssh_port, local_config, remote_config_spec);

    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "install", "-m", "0755", remote_binary, "/usr/local/bin/cf-portguard" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "install", "-m", "0644", remote_service, "/etc/systemd/system/cf-portguard.service" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "install", "-m", "0644", remote_timer, "/etc/systemd/system/cf-portguard.timer" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "install", "-m", "0644", remote_config, "/etc/cf-portguard.conf" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "/usr/local/bin/cf-portguard", "--config", "/etc/cf-portguard.conf", "check" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "systemctl", "daemon-reload" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "systemctl", "enable", "--now", "cf-portguard.timer" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "systemctl", "start", "cf-portguard.service" });
    try ssh(allocator, io, ssh_port, host, &.{ "sudo", "systemctl", "show", "cf-portguard.service", "--property=Result", "--value", "--no-pager" });
    std.log.info("event=deploy status=ok host={s}", .{host});
}

fn missing(name: []const u8) error{MissingDeploySetting} {
    std.log.err("event=deploy_validation status=failed missing={s}", .{name});
    return error.MissingDeploySetting;
}

fn validateHost(host: []const u8) !void {
    if (host.len == 0 or host.len > 253 or host[0] == '-') return error.InvalidDeployHost;
    var at_count: usize = 0;
    for (host) |byte| switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9', '.', '-', '_', '@' => if (byte == '@') {
            at_count += 1;
            if (at_count > 1) return error.InvalidDeployHost;
        },
        else => return error.InvalidDeployHost,
    };
    if (host[host.len - 1] == '@') return error.InvalidDeployHost;
}

fn validatePortsSetting(ports: []const u8) !void {
    if (ports.len == 0 or ports.len > 64 * 1024) return error.InvalidDeployPorts;
    for (ports) |byte| switch (byte) {
        '0'...'9', ',', '-', ' ', '\t' => {},
        else => return error.InvalidDeployPorts,
    };
}

fn remoteSpec(allocator: std.mem.Allocator, host: []const u8, path: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}:{s}", .{ host, path });
}

fn scp(allocator: std.mem.Allocator, io: std.Io, port: []const u8, source: []const u8, destination: []const u8) !void {
    try runChecked(allocator, io, &.{ "scp", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-P", port, "--", source, destination });
}

fn ssh(allocator: std.mem.Allocator, io: std.Io, port: []const u8, host: []const u8, remote_args: []const []const u8) !void {
    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &.{ "ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=15", "-p", port, "--", host });
    try argv.appendSlice(allocator, remote_args);
    try runChecked(allocator, io, argv.items);
}

fn runChecked(allocator: std.mem.Allocator, io: std.Io, argv: []const []const u8) !void {
    const result = try std.process.run(allocator, io, .{ .argv = argv, .stdout_limit = max_output, .stderr_limit = max_output });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);
    switch (result.term) {
        .exited => |code| if (code != 0) {
            std.log.err("event=deploy_command status=failed program={s} exit_code={d} stderr={s}", .{ argv[0], code, std.mem.trim(u8, result.stderr, " \t\r\n") });
            return error.DeployCommandFailed;
        },
        else => return error.DeployCommandFailed,
    }
    if (result.stdout.len != 0) try std.Io.File.writeStreamingAll(.stdout(), io, result.stdout);
    if (result.stderr.len != 0) try std.Io.File.writeStreamingAll(.stderr(), io, result.stderr);
}

const Cleanup = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    host: []const u8,
    ssh_port: []const u8,
    paths: []const []const u8,

    fn run(self: *Cleanup) void {
        var args: std.ArrayList([]const u8) = .empty;
        defer args.deinit(self.allocator);
        args.appendSlice(self.allocator, &.{ "rm", "-f", "--" }) catch return;
        args.appendSlice(self.allocator, self.paths) catch return;
        ssh(self.allocator, self.io, self.ssh_port, self.host, args.items) catch {};
    }
};

test "deploy host validation rejects argument injection" {
    try validateHost("ubuntu@origin.example.com");
    try validateHost("192.0.2.10");
    for ([_][]const u8{ "", "-oProxyCommand=evil", "host;evil", "user@@host", "user@" }) |host|
        try std.testing.expectError(error.InvalidDeployHost, validateHost(host));
}

test "deploy ports cannot inject configuration" {
    try validatePortsSetting("443, 16000-16980");
    for ([_][]const u8{ "", "443\ntrusted_cidr=203.0.113.1/32", "443 # comment", "443;evil" }) |ports|
        try std.testing.expectError(error.InvalidDeployPorts, validatePortsSetting(ports));
}
