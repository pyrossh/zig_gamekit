//! Browser tests for gamekit games, as the `gamekit_browser` module (see `addGames`'
//! `browser_tests`). It runs your games in headless Chrome over the DevTools protocol,
//! answering the page's requests from your embedded build, with no server:
//!
//!     const gb = @import("gamekit_browser");
//!     test "the arrows steer the ship" {
//!         const b = try gb.open("my_game");
//!         defer b.close();
//!         try b.keyDown("ArrowRight");
//!         ...
//!         try std.testing.expect(try gb.probe(b, 3) > x0);
//!     }
//!
//! `mouseMove`, `wheel` and `rightClick` (and the Browser's `mouseDown`/`mouseUp`) drive the pointer.
//! `probe(i)` reads your game's `probe`; 1000-1003 are the camera's scale and position and
//! the frame's draw calls. Chrome is $CHROME, or Google Chrome / Chromium where they usually are.
const std = @import("std");
const site = @import("site");
pub const cdp = @import("cdp.zig");
pub const Browser = cdp.Browser;

const testing = std.testing;

fn serveSite(path: []const u8) ?Browser.Response {
    const file = site.find(path) orelse return null;
    return .{ .data = file.data, .content_type = site.contentType(file.path) };
}

/// Browser options that can also answer `Browser.origin` from memory; `url` serves over HTTP.
pub const options: Browser.Options = .{ .serve = serveSite };

var url_buf: [256]u8 = undefined;

/// The build served over real HTTP on 127.0.0.1 (a free port), started by the first `url`:
/// a big file (a packed archive of hundreds of MB) streams as it would from a host, where
/// answering through DevTools (`options.serve`) would send it as one base64 message; and
/// 127.0.0.1 is a secure context, so `File.fetchCached`'s Cache Storage works as on https.
var server: ?site.Server = null;
var origin_buf: [64]u8 = undefined;
var origin: []const u8 = "";

fn serverOrigin() ![]const u8 {
    if (server == null) {
        server = try site.Server.listen(testing.io, 0);
        const t = try std.Thread.spawn(.{}, site.Server.run, .{ &server.?, testing.io });
        t.detach();
        origin = try std.fmt.bufPrint(&origin_buf, "http://127.0.0.1:{d}", .{server.?.port()});
    }
    return origin;
}

/// `path` (such as "/" or "/play.html?game=x") on your build, for `Browser.goto`.
pub fn url(path: []const u8) ![]const u8 {
    return std.fmt.bufPrint(&url_buf, "{s}{s}", .{ try serverOrigin(), path });
}

/// A fresh browser on a blank page that can load your build; `close` it.
pub fn launch() !*Browser {
    return Browser.launch(testing.allocator, testing.io, options);
}

/// A fresh browser on a game, once it is running. On a single-game site (no play.html) the
/// game's page is the site's "/".
pub fn open(game: []const u8) !*Browser {
    const b = try launch();
    errdefer b.close();
    var path: [96]u8 = undefined;
    const target = if (site.find("/play.html") == null) "/" else try std.fmt.bufPrint(&path, "/play.html?game={s}", .{game});
    try b.goto(try url(target));
    try b.waitFor("document.body?.dataset.ready === '1'", 10_000);
    try b.waitFor("window.__game.stats().frames > 3", 10_000);
    return b;
}

/// The game's `probe(i)`.
pub fn probe(b: *Browser, i: u32) !f64 {
    var buf: [48]u8 = undefined;
    return b.evalNumber(try std.fmt.bufPrint(&buf, "window.__game.probe({d})", .{i}));
}

/// Waits up to 5 s for probe `i` to satisfy `ok` (see `is`).
pub fn waitProbe(b: *Browser, i: u32, comptime ok: fn (f64) bool) !void {
    for (0..200) |_| {
        if (ok(try probe(b, i))) return;
        try b.sleep(25);
    }
    std.log.err("probe {d} stuck at {d}", .{ i, try probe(b, i) });
    return error.Timeout;
}

/// For `waitProbe`: equal to `want`.
pub fn is(comptime want: f64) fn (f64) bool {
    return struct {
        fn f(v: f64) bool {
            return v == want;
        }
    }.f;
}

/// The host's counts: "frames", "draws" (the last frame's draw calls), "plays" (sounds
/// started), "voices" (`Sound.playVoice` voices still playing) or "voicePlays" (voices started).
pub fn stat(b: *Browser, name: []const u8) !f64 {
    var buf: [64]u8 = undefined;
    return b.evalNumber(try std.fmt.bufPrint(&buf, "window.__game.stats().{s}", .{name}));
}

/// A world point of the game in the page's CSS pixels (for `Browser.click`).
pub fn toScreen(b: *Browser, x: f64, y: f64) ![2]f64 {
    const s = try probe(b, 1000);
    return .{ (x - try probe(b, 1001)) * s, (y - try probe(b, 1002)) * s };
}

/// Moves the mouse to (x, y) in CSS pixels (a pointermove on the canvas).
pub fn mouseMove(b: *Browser, x: f64, y: f64) !void {
    try b.mouseMove(x, y);
}

/// Turns the wheel `notches` at (x, y): positive is away from the user, as the game sees it.
pub fn wheel(b: *Browser, x: f64, y: f64, notches: f64) !void {
    try b.wheel(x, y, -notches * 100);
}

/// A right click at (x, y) in CSS pixels.
pub fn rightClick(b: *Browser, x: f64, y: f64) !void {
    try b.rightClick(x, y);
}

/// The colour at CSS pixel (x, y) of the next frame drawn, as r, g, b.
pub fn pixel(b: *Browser, x: f64, y: f64) ![3]f64 {
    var buf: [64]u8 = undefined;
    var rgb: [3]f64 = undefined;
    try b.evalNumbers(try std.fmt.bufPrint(&buf, "window.__game.pixel({d}, {d})", .{ x, y }), &rgb);
    return rgb;
}

/// Each channel within 6 of `want`.
pub fn expectNear(got: [3]f64, want: [3]f64) !void {
    for (got, want) |g, w| if (@abs(g - w) > 6) {
        std.log.err("pixel {any}, want {any}", .{ got, want });
        return error.TestUnexpectedPixel;
    };
}

/// No uncaught exceptions or console errors on the page so far.
pub fn expectNoErrors(b: *Browser) !void {
    _ = try b.evalBool("true"); // takes in any events still on the way
    for (b.errors.items) |e| std.log.err("page error: {s}", .{e});
    try testing.expectEqual(0, b.errors.items.len);
}

test {
    _ = cdp;
}
