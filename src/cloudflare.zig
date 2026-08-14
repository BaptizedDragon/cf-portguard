const std = @import("std");
const cidr = @import("cidr.zig");

pub const endpoint = "https://api.cloudflare.com/client/v4/ips";

pub const Networks = struct {
    ipv4: std.ArrayList([]const u8) = .empty,
    ipv6: std.ArrayList([]const u8) = .empty,
    etag: []const u8,

    pub fn deinit(self: *Networks, allocator: std.mem.Allocator) void {
        for (self.ipv4.items) |item| allocator.free(item);
        for (self.ipv6.items) |item| allocator.free(item);
        self.ipv4.deinit(allocator);
        self.ipv6.deinit(allocator);
        allocator.free(self.etag);
    }
};

const ApiResponse = struct {
    success: bool,
    result: struct {
        ipv4_cidrs: []const []const u8,
        ipv6_cidrs: []const []const u8,
        etag: []const u8,
    },
};

pub fn parseResponse(allocator: std.mem.Allocator, json: []const u8) !Networks {
    const parsed = std.json.parseFromSlice(ApiResponse, allocator, json, .{ .ignore_unknown_fields = true }) catch return error.InvalidCloudflareJson;
    defer parsed.deinit();
    if (!parsed.value.success) return error.CloudflareApiUnsuccessful;
    if (parsed.value.result.ipv4_cidrs.len == 0 or parsed.value.result.ipv6_cidrs.len == 0) return error.EmptyCloudflareNetworks;
    if (parsed.value.result.etag.len == 0 or parsed.value.result.etag.len > 1024) return error.InvalidCloudflareEtag;
    for (parsed.value.result.etag) |byte| if (byte < 0x21 or byte > 0x7e) return error.InvalidCloudflareEtag;

    var result = Networks{ .etag = try allocator.dupe(u8, parsed.value.result.etag) };
    errdefer result.deinit(allocator);
    try copyValidated(allocator, &result.ipv4, parsed.value.result.ipv4_cidrs, .ipv4);
    try copyValidated(allocator, &result.ipv6, parsed.value.result.ipv6_cidrs, .ipv6);
    return result;
}

fn copyValidated(allocator: std.mem.Allocator, output: *std.ArrayList([]const u8), input: []const []const u8, expected: cidr.Family) !void {
    if (input.len > 4096) return error.TooManyCloudflareNetworks;
    for (input) |text| {
        if (text.len > 128) return error.InvalidCloudflareCidr;
        const parsed = cidr.Cidr.parse(text) catch return error.InvalidCloudflareCidr;
        if (parsed.family != expected) return error.InvalidCloudflareCidr;
        for (output.items) |existing| if (std.mem.eql(u8, existing, text)) return error.DuplicateCloudflareCidr;
        const copy = try allocator.dupe(u8, text);
        errdefer allocator.free(copy);
        try output.append(allocator, copy);
    }
}

pub fn fetch(allocator: std.mem.Allocator, io: std.Io) !Networks {
    var client: std.http.Client = .{ .allocator = allocator, .io = io };
    defer client.deinit();
    const response_buffer = try allocator.alloc(u8, 1024 * 1024);
    defer allocator.free(response_buffer);
    var response_writer: std.Io.Writer = .fixed(response_buffer);
    const response = client.fetch(.{
        .location = .{ .url = endpoint },
        .response_writer = &response_writer,
        .headers = .{ .user_agent = .{ .override = "cf-portguard/0.1.0" } },
    }) catch |err| switch (err) {
        error.WriteFailed => return error.CloudflareResponseTooLarge,
        else => |other| return other,
    };
    if (response.status.class() != .success) return error.CloudflareHttpFailure;
    const body = response_writer.buffered();
    if (body.len == 0) return error.InvalidCloudflareJson;
    return parseResponse(allocator, body);
}

test "Cloudflare JSON parsing" {
    var networks = try parseResponse(std.testing.allocator,
        \\{"success":true,"errors":[],"messages":[],"result":{"ipv4_cidrs":["173.245.48.0/20"],"ipv6_cidrs":["2400:cb00::/32"],"etag":"abc123"}}
    );
    defer networks.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("abc123", networks.etag);
    try std.testing.expectEqual(@as(usize, 1), networks.ipv4.items.len);
}

test "empty and malformed API results" {
    try std.testing.expectError(error.EmptyCloudflareNetworks, parseResponse(std.testing.allocator,
        \\{"success":true,"result":{"ipv4_cidrs":[],"ipv6_cidrs":[],"etag":"x"}}
    ));
    try std.testing.expectError(error.CloudflareApiUnsuccessful, parseResponse(std.testing.allocator,
        \\{"success":false,"result":{"ipv4_cidrs":["1.1.1.0/24"],"ipv6_cidrs":["::/0"],"etag":"x"}}
    ));
    try std.testing.expectError(error.InvalidCloudflareJson, parseResponse(std.testing.allocator, "not json"));
    try std.testing.expectError(error.InvalidCloudflareCidr, parseResponse(std.testing.allocator,
        \\{"success":true,"result":{"ipv4_cidrs":["wat"],"ipv6_cidrs":["::/0"],"etag":"x"}}
    ));
    try std.testing.expectError(error.InvalidCloudflareEtag, parseResponse(std.testing.allocator,
        \\{"success":true,"result":{"ipv4_cidrs":["1.1.1.0/24"],"ipv6_cidrs":["::/0"],"etag":"bad\netag"}}
    ));
}
