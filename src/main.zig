const std = @import("std");
const command = @import("command.zig");

pub fn main(init: std.process.Init) !void {
    command.run(init) catch |err| {
        std.log.err("event=command status=failed error={s}", .{@errorName(err)});
        return err;
    };
}
