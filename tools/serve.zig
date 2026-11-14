//! `zig build serve [-- -p PORT]`: the games on http://127.0.0.1:8080, from the build
//! embedded in this program.
const std = @import("std");
const site = @import("site");

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var port: u16 = 8080;
    var args = try init.minimal.args.iterateAllocator(init.arena.allocator());
    _ = args.skip();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "-p") or std.mem.eql(u8, arg, "--port")) {
            port = try std.fmt.parseInt(u16, args.next() orelse return error.MissingPort, 10);
        } else return error.UnknownArgument;
    }
    var server = try site.Server.listen(io, port);
    var buf: [64]u8 = undefined;
    const line = try std.fmt.bufPrint(&buf, "http://127.0.0.1:{d}/\n", .{server.port()});
    std.Io.File.stdout().writeStreamingAll(io, line) catch {};
    server.run(io);
}
