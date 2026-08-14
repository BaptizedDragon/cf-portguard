const std = @import("std");
const cidr = @import("cidr.zig");

pub const PortRange = struct {
    first: u16,
    last: u16,
};

pub const Config = struct {
    ports: std.ArrayList(PortRange) = .empty,
    trusted_ipv4: std.ArrayList([]const u8) = .empty,
    trusted_ipv6: std.ArrayList([]const u8) = .empty,

    pub fn deinit(self: *Config, allocator: std.mem.Allocator) void {
        for (self.trusted_ipv4.items) |item| allocator.free(item);
        for (self.trusted_ipv6.items) |item| allocator.free(item);
        self.ports.deinit(allocator);
        self.trusted_ipv4.deinit(allocator);
        self.trusted_ipv6.deinit(allocator);
    }
};

pub fn parse(allocator: std.mem.Allocator, input: []const u8) !Config {
    var result: Config = .{};
    errdefer result.deinit(allocator);
    var lines = std.mem.splitScalar(u8, input, '\n');
    while (lines.next()) |raw_line| {
        const no_comment = if (std.mem.indexOfScalar(u8, raw_line, '#')) |i| raw_line[0..i] else raw_line;
        const line = std.mem.trim(u8, no_comment, " \t\r");
        if (line.len == 0) continue;
        const equals = std.mem.indexOfScalar(u8, line, '=') orelse return error.InvalidConfig;
        const key = std.mem.trim(u8, line[0..equals], " \t");
        const value = std.mem.trim(u8, line[equals + 1 ..], " \t");
        if (value.len == 0) return error.InvalidConfig;
        if (std.mem.eql(u8, key, "ports")) {
            var values = std.mem.splitScalar(u8, value, ',');
            while (values.next()) |raw| try result.ports.append(allocator, try parsePortRange(std.mem.trim(u8, raw, " \t")));
        } else if (std.mem.eql(u8, key, "trusted_cidr")) {
            const parsed = cidr.Cidr.parse(value) catch return error.InvalidTrustedCidr;
            const copy = try allocator.dupe(u8, value);
            errdefer allocator.free(copy);
            switch (parsed.family) {
                .ipv4 => try appendUnique(allocator, &result.trusted_ipv4, copy),
                .ipv6 => try appendUnique(allocator, &result.trusted_ipv6, copy),
            }
        } else return error.UnknownConfigKey;
    }
    if (result.ports.items.len == 0) return error.NoProtectedPorts;
    const normalized_len = normalizePorts(result.ports.items);
    result.ports.shrinkRetainingCapacity(normalized_len);
    return result;
}

fn appendUnique(allocator: std.mem.Allocator, list: *std.ArrayList([]const u8), owned: []const u8) !void {
    for (list.items) |existing| if (std.mem.eql(u8, existing, owned)) {
        allocator.free(owned);
        return;
    };
    try list.append(allocator, owned);
}

pub fn parsePortRange(value: []const u8) !PortRange {
    if (value.len == 0) return error.InvalidPort;
    if (std.mem.indexOfScalar(u8, value, '-')) |dash| {
        if (dash == 0 or dash + 1 == value.len or std.mem.indexOfScalar(u8, value[dash + 1 ..], '-') != null) return error.InvalidPort;
        const first = parsePort(value[0..dash]) catch return error.InvalidPort;
        const last = parsePort(value[dash + 1 ..]) catch return error.InvalidPort;
        if (first > last) return error.InvalidPort;
        return .{ .first = first, .last = last };
    }
    const port = parsePort(value) catch return error.InvalidPort;
    return .{ .first = port, .last = port };
}

fn parsePort(value: []const u8) !u16 {
    const port = std.fmt.parseInt(u16, value, 10) catch return error.InvalidPort;
    if (port == 0) return error.InvalidPort;
    return port;
}

fn lessThan(_: void, a: PortRange, b: PortRange) bool {
    return a.first < b.first or (a.first == b.first and a.last < b.last);
}

fn normalizePorts(items: []PortRange) usize {
    std.mem.sort(PortRange, items, {}, lessThan);
    if (items.len == 0) return 0;
    var out: usize = 0;
    for (items[1..]) |item| {
        const current = &items[out];
        if (@as(u32, item.first) <= @as(u32, current.last) + 1) current.last = @max(current.last, item.last) else {
            out += 1;
            items[out] = item;
        }
    }
    return out + 1;
}

test "configuration parsing, comments, whitespace, trusted CIDRs" {
    var cfg = try parse(std.testing.allocator,
        \\ # example
        \\ ports = 443, 16000-16980
        \\ trusted_cidr = 203.0.113.10/32
        \\ trusted_cidr = 2001:db8::10/128 # host
    );
    defer cfg.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), cfg.ports.items.len);
    try std.testing.expectEqual(@as(usize, 1), cfg.trusted_ipv4.items.len);
    try std.testing.expectEqual(@as(usize, 1), cfg.trusted_ipv6.items.len);
}

test "duplicate and overlapping ports are normalized" {
    var cfg = try parse(std.testing.allocator, "ports=443,443,100-110,105-120,121\n");
    defer cfg.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), cfg.ports.items.len);
    try std.testing.expectEqual(PortRange{ .first = 100, .last = 121 }, cfg.ports.items[0]);
}

test "valid and invalid ports" {
    _ = try parsePortRange("1");
    _ = try parsePortRange("65535");
    _ = try parsePortRange("16000-16980");
    for ([_][]const u8{ "0", "65536", "2-1", "-2", "1-", "abc", "1-2-3" }) |value|
        try std.testing.expectError(error.InvalidPort, parsePortRange(value));
    try std.testing.expectError(error.NoProtectedPorts, parse(std.testing.allocator, "# empty\n"));
}

test "invalid trusted CIDR" {
    try std.testing.expectError(error.InvalidTrustedCidr, parse(std.testing.allocator, "ports=443\ntrusted_cidr=wat\n"));
}
