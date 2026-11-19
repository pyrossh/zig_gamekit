//! The games' web build, embedded: `find` answers a path from memory (the desktop apps'
//! game:// scheme and the browser tests use it directly), and `Server` serves it over HTTP
//! on 127.0.0.1 for `zig build serve`, to play in any browser.
//!
//! The files come from the `site_files` module that build.zig generates: the pages, the
//! host, the generated bridge, every game's wasm and the assets, each `@embedFile`d.
const std = @import("std");
const Io = std.Io;

pub const File = @import("site_files").File;
pub const files: []const File = &@import("site_files").files;

/// The file a request target names: the query dropped, `%XX` escapes decoded, "/" meaning
/// "/index.html". A malformed escape (such as "%2") or a path too long to decode names none.
pub fn find(target: []const u8) ?File {
    var buf: [1024]u8 = undefined;
    const raw = target[0 .. std.mem.indexOfAny(u8, target, "?#") orelse target.len];
    return findDecoded(percentDecode(&buf, raw) orelse return null);
}

/// The file at `path`, already decoded and without a query (such as NSURL's `path`).
pub fn findDecoded(decoded: []const u8) ?File {
    const path = if (std.mem.endsWith(u8, decoded, "/")) "/index.html" else decoded;
    for (files) |f| if (std.mem.eql(u8, f.path, path)) return f;
    return null;
}

/// `src` with each `%XX` replaced by its byte, in `buf`; null if an escape is malformed
/// or the result does not fit.
fn percentDecode(buf: []u8, src: []const u8) ?[]const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < src.len) : (n += 1) {
        if (n == buf.len) return null;
        if (src[i] != '%') {
            buf[n] = src[i];
            i += 1;
            continue;
        }
        if (i + 3 > src.len) return null;
        const hi = std.fmt.charToDigit(src[i + 1], 16) catch return null;
        const lo = std.fmt.charToDigit(src[i + 2], 16) catch return null;
        buf[n] = hi * 16 + lo;
        i += 3;
    }
    return buf[0..n];
}

pub fn contentType(path: []const u8) []const u8 {
    const types = [_][2][]const u8{
        .{ ".html", "text/html; charset=utf-8" }, .{ ".js", "text/javascript; charset=utf-8" },
        .{ ".wasm", "application/wasm" },         .{ ".png", "image/png" },
        .{ ".wav", "audio/wav" },
    };
    for (types) |t| if (std.mem.endsWith(u8, path, t[0])) return t[1];
    return "application/octet-stream";
}

pub const Server = struct {
    listener: Io.net.Server,

    /// Listens on 127.0.0.1:`port`; port 0 picks a free one (see `port`).
    pub fn listen(io: Io, port_wanted: u16) !Server {
        const address = Io.net.IpAddress.parse("127.0.0.1", port_wanted) catch unreachable;
        return .{ .listener = try address.listen(io, .{ .reuse_address = true }) };
    }

    pub fn port(s: *const Server) u16 {
        return s.listener.socket.address.getPort();
    }

    /// Serves until the process ends, each connection concurrently.
    pub fn run(s: *Server, io: Io) void {
        var group: Io.Group = .init;
        defer group.cancel(io);
        while (true) {
            const stream = s.listener.accept(io) catch |err| switch (err) {
                error.Canceled, error.SocketNotListening => return,
                else => continue,
            };
            group.concurrent(io, serveConnection, .{ io, stream }) catch serveConnection(io, stream);
        }
    }
};

fn serveConnection(io: Io, stream: Io.net.Stream) void {
    defer stream.close(io);
    var recv_buffer: [8 * 1024]u8 = undefined;
    var send_buffer: [16 * 1024]u8 = undefined;
    var conn_reader = stream.reader(io, &recv_buffer);
    var conn_writer = stream.writer(io, &send_buffer);
    var http = std.http.Server.init(&conn_reader.interface, &conn_writer.interface);
    while (http.reader.state == .ready) {
        var request = http.receiveHead() catch return;
        respond(&request) catch return;
    }
}

fn respond(request: *std.http.Server.Request) !void {
    const file = find(request.head.target) orelse return request.respond("not found\n", .{
        .status = .not_found,
        .extra_headers = &.{.{ .name = "content-type", .value = "text/plain" }},
    });
    try request.respond(file.data, .{ .extra_headers = &.{
        .{ .name = "content-type", .value = contentType(file.path) },
        .{ .name = "cache-control", .value = "no-cache" },
    } });
}

test find {
    try std.testing.expectEqualStrings("/index.html", find("/").?.path);
    try std.testing.expectEqualStrings("/index.html", find("/index.html?game=clockwork").?.path);
    try std.testing.expect(find("/nope.js") == null);
    try std.testing.expect(find("/index%2") == null);
    try std.testing.expect(find("/index%zz.html") == null);
    try std.testing.expectEqualStrings("/index.html", find("/index%2Ehtml#top").?.path);
    try std.testing.expectEqualStrings("/index.html", find("/?game=clockwork").?.path);
    try std.testing.expectEqualStrings("application/wasm", contentType("/game.wasm"));
}

test percentDecode {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("assets/Maps/A b/x.dat", percentDecode(&buf, "assets/Maps/A%20b/x.dat").?);
    try std.testing.expectEqualStrings("a%b", percentDecode(&buf, "a%25b").?);
    try std.testing.expect(percentDecode(&buf, "a%2") == null);
    try std.testing.expect(percentDecode(&buf, "a%") == null);
    try std.testing.expect(percentDecode(&buf, "a%g0") == null);
    var tiny: [3]u8 = undefined;
    try std.testing.expect(percentDecode(&tiny, "abcd") == null);
}
