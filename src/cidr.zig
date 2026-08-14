const std = @import("std");

pub const Family = enum { ipv4, ipv6 };

pub const Cidr = struct {
    text: []const u8,
    family: Family,

    pub fn parse(text: []const u8) !Cidr {
        if (text.len == 0 or std.mem.indexOfScalar(u8, text, '/') == null) return error.InvalidCidr;
        const slash = std.mem.lastIndexOfScalar(u8, text, '/').?;
        if (slash == 0 or slash + 1 >= text.len) return error.InvalidCidr;
        const address = text[0..slash];
        const prefix_text = text[slash + 1 ..];
        if (std.mem.indexOfScalar(u8, prefix_text, '/') != null) return error.InvalidCidr;
        const prefix = std.fmt.parseInt(u8, prefix_text, 10) catch return error.InvalidCidr;

        if (std.Io.net.IpAddress.parseIp4(address, 0)) |_| {
            if (prefix > 32) return error.InvalidCidr;
            return .{ .text = text, .family = .ipv4 };
        } else |_| {}
        if (std.Io.net.IpAddress.parseIp6(address, 0)) |_| {
            if (prefix > 128) return error.InvalidCidr;
            return .{ .text = text, .family = .ipv6 };
        } else |_| return error.InvalidCidr;
    }
};

test "IPv4 and IPv6 CIDRs" {
    try std.testing.expectEqual(Family.ipv4, (try Cidr.parse("203.0.113.10/32")).family);
    try std.testing.expectEqual(Family.ipv6, (try Cidr.parse("2001:db8::10/128")).family);
    try std.testing.expectEqual(Family.ipv4, (try Cidr.parse("0.0.0.0/0")).family);
}

test "invalid CIDRs" {
    const invalid = [_][]const u8{ "", "127.0.0.1", "300.1.1.1/24", "10.0.0.0/33", "::1/129", "hello/8", "1.2.3.4/x" };
    for (invalid) |value| try std.testing.expectError(error.InvalidCidr, Cidr.parse(value));
}
