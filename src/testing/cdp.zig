//! A small Chrome DevTools Protocol client for the browser tests, in place of Playwright:
//! it launches the installed Chrome (headless, its own profile in a temporary directory),
//! connects to it over a WebSocket and drives one page: navigate, evaluate JavaScript,
//! press keys, click, resize. Uncaught exceptions and console errors on the page are
//! collected in `errors`.
//!
//! Chrome is $CHROME, or Google Chrome / Chromium where they usually are.
const std = @import("std");
const Io = std.Io;
const json = std.json;
const testing = std.testing;

pub const Browser = struct {
    gpa: std.mem.Allocator,
    io: Io,
    child: std.process.Child,
    profile: testing.TmpDir,
    stream: Io.net.Stream,
    reader: Io.net.Stream.Reader,
    writer: Io.net.Stream.Writer,
    read_buf: [64 * 1024]u8,
    write_buf: [16 * 1024]u8,
    message: std.ArrayList(u8) = .empty,
    next_id: u32 = 1,
    session: [64]u8 = undefined,
    session_len: usize = 0,
    serve: ?*const fn (path: []const u8) ?Response = null,
    /// Uncaught exceptions and console.error()s of the page, in order.
    errors: std.ArrayList([]u8) = .empty,

    pub const Options = struct {
        width: u32 = 1280,
        height: u32 = 720,
        /// Answers the page's requests to `origin` from memory (no server): a path, with
        /// its query, to its bytes and content type, or null for a 404.
        serve: ?*const fn (path: []const u8) ?Response = null,
    };
    pub const Response = struct { data: []const u8, content_type: []const u8 };
    /// Where pages served by `Options.serve` live.
    pub const origin = "http://game.test";

    /// Starts Chrome with one blank page of `options`' size, ready to drive.
    pub fn launch(gpa: std.mem.Allocator, io: Io, options: Options) !*Browser {
        const b = try gpa.create(Browser);
        errdefer gpa.destroy(b);
        b.* = .{
            .gpa = gpa,
            .io = io,
            .child = undefined,
            .profile = testing.tmpDir(.{}),
            .stream = undefined,
            .reader = undefined,
            .writer = undefined,
            .read_buf = undefined,
            .write_buf = undefined,
        };
        errdefer b.profile.cleanup();
        errdefer b.message.deinit(gpa);

        const profile_path = try b.profile.dir.realPathFileAlloc(io, ".", gpa);
        defer gpa.free(profile_path);
        const profile_arg = try std.fmt.allocPrint(gpa, "--user-data-dir={s}", .{profile_path});
        defer gpa.free(profile_arg);
        b.child = try std.process.spawn(io, .{
            .argv = &.{
                try chromePath(io),
                "--headless=new",
                "--remote-debugging-port=0",
                profile_arg,
                "--no-first-run",
                "--no-default-browser-check",
                "--disable-extensions",
                "--use-mock-keychain",
                "--password-store=basic",
                // Software WebGL where there is no GPU (CI).
                "--enable-unsafe-swiftshader",
                "--autoplay-policy=no-user-gesture-required",
                // Keep requestAnimationFrame running in the background.
                "--disable-background-timer-throttling",
                "--disable-renderer-backgrounding",
                "--disable-backgrounding-occluded-windows",
                "about:blank",
            },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .ignore,
        });
        errdefer b.child.kill(io);

        // Chrome writes its DevTools port and the browser's WebSocket path to the profile.
        var port_file: [256]u8 = undefined;
        const active = for (0..300) |_| {
            if (b.profile.dir.readFile(io, "DevToolsActivePort", &port_file)) |text| {
                // "<port>\n/devtools/browser/<36-character id>", maybe still being written.
                // An empty or half-written file has no newline yet: wait for more.
                const path_at = if (std.mem.indexOfScalar(u8, text, '\n')) |nl| nl + 1 else text.len + 1;
                const path_len = if (path_at > text.len) 0 else std.mem.trimEnd(u8, text[path_at..], "\r\n ").len;
                if (path_len == "/devtools/browser/".len + 36) break text;
            } else |_| {}
            try io.sleep(.fromMilliseconds(50), .awake);
        } else return error.ChromeDidNotStart;
        var lines = std.mem.tokenizeScalar(u8, active, '\n');
        const port = try std.fmt.parseInt(u16, std.mem.trim(u8, lines.next().?, "\r "), 10);
        const path = std.mem.trim(u8, lines.next() orelse return error.ChromeDidNotStart, "\r ");

        const address = Io.net.IpAddress.parse("127.0.0.1", port) catch unreachable;
        b.stream = try address.connect(io, .{ .mode = .stream });
        b.reader = b.stream.reader(io, &b.read_buf);
        b.writer = b.stream.writer(io, &b.write_buf);
        try b.handshake(port, path);

        // One page, attached in "flat" mode: its commands carry a sessionId.
        const target = try b.callIn(null, "Target.createTarget", .{ .url = "about:blank" });
        defer target.deinit();
        const attached = try b.callIn(null, "Target.attachToTarget", .{
            .targetId = field(target.value, "result.targetId").string,
            .flatten = true,
        });
        defer attached.deinit();
        const session = field(attached.value, "result.sessionId").string;
        @memcpy(b.session[0..session.len], session);
        b.session_len = session.len;

        b.serve = options.serve;
        if (options.serve != null)
            try b.run("Fetch.enable", .{ .patterns = .{.{ .urlPattern = origin ++ "/*" }} });
        try b.run("Page.enable", .{});
        try b.run("Runtime.enable", .{});
        try b.resize(options.width, options.height);
        return b;
    }

    pub fn close(b: *Browser) void {
        if (b.callIn(null, "Browser.close", .{})) |p| p.deinit() else |_| {}
        b.stream.close(b.io);
        b.child.kill(b.io);
        b.profile.cleanup();
        for (b.errors.items) |e| b.gpa.free(e);
        b.errors.deinit(b.gpa);
        b.message.deinit(b.gpa);
        b.gpa.destroy(b);
    }

    // --- driving the page ---

    pub fn goto(b: *Browser, url: []const u8) !void {
        try b.run("Page.navigate", .{ .url = url });
    }

    /// Sets the page's viewport, as resizing the window would.
    pub fn resize(b: *Browser, width: u32, height: u32) !void {
        try b.run("Emulation.setDeviceMetricsOverride", .{
            .width = width,
            .height = height,
            .deviceScaleFactor = 1,
            .mobile = false,
        });
    }

    /// Evaluates `expression` on the page, awaiting a promise, and returns its value.
    pub fn eval(b: *Browser, expression: []const u8) !json.Parsed(json.Value) {
        var p = try b.run_("Runtime.evaluate", .{
            .expression = expression,
            .returnByValue = true,
            .awaitPromise = true,
        });
        errdefer p.deinit();
        if (field(p.value, "result").object.get("exceptionDetails")) |details| {
            std.log.err("{s} threw: {s}", .{ expression, describe(details) });
            return error.JavaScriptError;
        }
        const remote = field(p.value, "result.result").object;
        // -0, NaN and the infinities come as text in `unserializableValue`.
        const value: json.Value = remote.get("value") orelse if (remote.get("unserializableValue")) |u|
            .{ .float = std.fmt.parseFloat(f64, u.string) catch std.math.nan(f64) }
        else
            .null;
        p.value = value;
        return p;
    }

    pub fn evalNumber(b: *Browser, expression: []const u8) !f64 {
        const p = try b.eval(expression);
        defer p.deinit();
        return number(p.value);
    }

    pub fn evalBool(b: *Browser, expression: []const u8) !bool {
        const p = try b.eval(expression);
        defer p.deinit();
        return p.value == .bool and p.value.bool;
    }

    /// The numbers of an array `expression` evaluates to, into `out`.
    pub fn evalNumbers(b: *Browser, expression: []const u8, out: []f64) !void {
        const p = try b.eval(expression);
        defer p.deinit();
        if (p.value != .array or p.value.array.items.len < out.len) return error.NotAnArray;
        for (out, p.value.array.items[0..out.len]) |*o, v| o.* = number(v);
    }

    /// The string `expression` evaluates to; free it with the browser's allocator.
    pub fn evalString(b: *Browser, expression: []const u8) ![]u8 {
        const p = try b.eval(expression);
        defer p.deinit();
        if (p.value != .string) return error.NotAString;
        return b.gpa.dupe(u8, p.value.string);
    }

    /// Waits up to `timeout_ms` for `expression` to be true (errors count as not yet).
    pub fn waitFor(b: *Browser, expression: []const u8, timeout_ms: u32) !void {
        var waited: u32 = 0;
        while (waited < timeout_ms) : (waited += 25) {
            if (b.evalBool(expression) catch false) return;
            try b.sleep(25);
        }
        std.log.err("timed out after {d} ms waiting for {s}", .{ timeout_ms, expression });
        return error.Timeout;
    }

    pub fn sleep(b: *Browser, ms: u32) !void {
        try b.io.sleep(.fromMilliseconds(ms), .awake);
    }

    pub fn keyDown(b: *Browser, code: []const u8) !void {
        try b.key("keyDown", code);
    }

    pub fn keyUp(b: *Browser, code: []const u8) !void {
        try b.key("keyUp", code);
    }

    pub fn press(b: *Browser, code: []const u8) !void {
        try b.keyDown(code);
        try b.keyUp(code);
    }

    /// A left click at (x, y) in CSS pixels of the page.
    pub fn click(b: *Browser, x: f64, y: f64) !void {
        try b.run("Input.dispatchMouseEvent", .{ .type = "mouseMoved", .x = x, .y = y });
        inline for (.{ "mousePressed", "mouseReleased" }) |t|
            try b.run("Input.dispatchMouseEvent", .{ .type = t, .x = x, .y = y, .button = "left", .clickCount = 1 });
    }

    pub const MouseButton = enum {
        left,
        middle,
        right,

        /// The bit of `MouseEvent.buttons`.
        fn mask(self: MouseButton) u32 {
            return switch (self) {
                .left => 1,
                .right => 2,
                .middle => 4,
            };
        }
    };

    /// Moves the mouse to (x, y) in CSS pixels of the page.
    pub fn mouseMove(b: *Browser, x: f64, y: f64) !void {
        try b.run("Input.dispatchMouseEvent", .{ .type = "mouseMoved", .x = x, .y = y });
    }

    /// Presses `button` at (x, y) and holds it.
    pub fn mouseDown(b: *Browser, x: f64, y: f64, button: MouseButton) !void {
        try b.mouseMove(x, y);
        try b.run("Input.dispatchMouseEvent", .{ .type = "mousePressed", .x = x, .y = y, .button = @tagName(button), .buttons = button.mask(), .clickCount = 1 });
    }

    /// Lets go of `button` at (x, y).
    pub fn mouseUp(b: *Browser, x: f64, y: f64, button: MouseButton) !void {
        try b.run("Input.dispatchMouseEvent", .{ .type = "mouseReleased", .x = x, .y = y, .button = @tagName(button), .buttons = @as(u32, 0), .clickCount = 1 });
    }

    /// A right click at (x, y).
    pub fn rightClick(b: *Browser, x: f64, y: f64) !void {
        try b.mouseDown(x, y, .right);
        try b.mouseUp(x, y, .right);
    }

    /// Turns the wheel at (x, y) by `delta_y` CSS pixels (a notch is 100; negative is away from the user).
    pub fn wheel(b: *Browser, x: f64, y: f64, delta_y: f64) !void {
        try b.run("Input.dispatchMouseEvent", .{ .type = "mouseWheel", .x = x, .y = y, .deltaX = @as(f64, 0), .deltaY = delta_y });
    }

    /// A key by its KeyboardEvent.code (what the host reads), e.g. "ArrowUp", "KeyZ", "Space".
    fn key(b: *Browser, kind: []const u8, code: []const u8) !void {
        const Key = struct { key: []const u8, vk: u32 };
        var letter: [1]u8 = undefined;
        const k: Key = if (std.mem.eql(u8, code, "Space"))
            .{ .key = " ", .vk = 32 }
        else if (std.mem.startsWith(u8, code, "Key") and code.len == 4) blk: {
            letter[0] = std.ascii.toLower(code[3]);
            break :blk .{ .key = &letter, .vk = code[3] };
        } else if (std.mem.startsWith(u8, code, "Arrow")) blk: {
            const arrows = [_][]const u8{ "ArrowLeft", "ArrowUp", "ArrowRight", "ArrowDown" };
            for (arrows, 37..) |a, vk| if (std.mem.eql(u8, a, code)) break :blk .{ .key = code, .vk = @intCast(vk) };
            return error.UnknownKey;
        } else if (std.mem.eql(u8, code, "Enter"))
            .{ .key = "Enter", .vk = 13 }
        else
            return error.UnknownKey;
        const text: ?[]const u8 = if (k.key.len == 1 and std.mem.eql(u8, kind, "keyDown")) k.key else null;
        try b.run("Input.dispatchKeyEvent", .{
            .type = kind,
            .key = k.key,
            .code = code,
            .windowsVirtualKeyCode = k.vk,
            .text = text,
        });
    }

    // --- the protocol ---

    /// A command to the page, its result dropped.
    fn run(b: *Browser, method: []const u8, params: anytype) !void {
        (try b.run_(method, params)).deinit();
    }

    fn run_(b: *Browser, method: []const u8, params: anytype) !json.Parsed(json.Value) {
        return b.callIn(b.session[0..b.session_len], method, params);
    }

    /// Sends a command (to the browser, or a page's session) and waits for its reply;
    /// events that arrive meanwhile are handled on the way.
    fn callIn(b: *Browser, session: ?[]const u8, method: []const u8, params: anytype) !json.Parsed(json.Value) {
        const id = try b.sendCommand(session, method, params);
        while (true) {
            const parsed = try json.parseFromSlice(json.Value, b.gpa, try b.receive(), .{});
            const reply = parsed.value.object;
            if (reply.get("id")) |got| if (got == .integer and got.integer == id) {
                if (reply.get("error")) |e| {
                    std.log.err("{s}: {s}", .{ method, describe(e) });
                    parsed.deinit();
                    return error.ProtocolError;
                }
                return parsed;
            };
            defer parsed.deinit();
            if (reply.get("method")) |m| try b.onEvent(m.string, reply.get("params") orelse .null);
        }
    }

    /// A command to the page whose reply is not awaited (it is skipped when it comes).
    fn post(b: *Browser, method: []const u8, params: anytype) !void {
        _ = try b.sendCommand(b.session[0..b.session_len], method, params);
    }

    fn sendCommand(b: *Browser, session: ?[]const u8, method: []const u8, params: anytype) !u32 {
        const id = b.next_id;
        b.next_id += 1;
        var out: Io.Writer.Allocating = .init(b.gpa);
        defer out.deinit();
        const w = &out.writer;
        try w.print("{{\"id\":{d},\"method\":\"{s}\",\"params\":", .{ id, method });
        // `.{}` would be the empty array; a command's params are an object.
        if (@typeInfo(@TypeOf(params)).@"struct".field_names.len == 0)
            try w.writeAll("{}")
        else
            try w.print("{f}", .{json.fmt(params, .{ .emit_null_optional_fields = false })});
        if (session) |s| try w.print(",\"sessionId\":\"{s}\"", .{s});
        try w.writeByte('}');
        try b.send(0x1, out.written());
        return id;
    }

    fn onEvent(b: *Browser, method: []const u8, params: json.Value) !void {
        if (std.mem.eql(u8, method, "Fetch.requestPaused")) return b.fulfill(params);
        const text = if (std.mem.eql(u8, method, "Runtime.exceptionThrown"))
            describe(params.object.get("exceptionDetails") orelse .null)
        else if (std.mem.eql(u8, method, "Runtime.consoleAPICalled") and
            std.mem.eql(u8, params.object.get("type").?.string, "error"))
            describe(params.object.get("args").?.array.items[0])
        else
            return;
        try b.errors.append(b.gpa, try b.gpa.dupe(u8, text));
    }

    /// Answers a request held by Fetch from `serve`; the reply to this is not awaited.
    fn fulfill(b: *Browser, params: json.Value) !void {
        const request_id = params.object.get("requestId").?.string;
        const url = params.object.get("request").?.object.get("url").?.string;
        const path = if (std.mem.startsWith(u8, url, origin)) url[origin.len..] else url;
        const found = b.serve.?(path);
        const body = if (found) |f| f.data else "not found";
        const encoder = std.base64.standard.Encoder;
        const encoded = try b.gpa.alloc(u8, encoder.calcSize(body.len));
        defer b.gpa.free(encoded);
        _ = encoder.encode(encoded, body);
        try b.post("Fetch.fulfillRequest", .{
            .requestId = request_id,
            .responseCode = @as(u32, if (found != null) 200 else 404),
            .responseHeaders = .{.{ .name = "Content-Type", .value = if (found) |f| f.content_type else "text/plain" }},
            .body = encoded,
        });
    }

    fn handshake(b: *Browser, port: u16, path: []const u8) !void {
        const w = &b.writer.interface;
        try w.print("GET {s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" ++
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n", .{ path, port });
        try w.flush();
        const status = try b.reader.interface.takeDelimiterInclusive('\n');
        if (std.mem.indexOf(u8, status, " 101 ") == null) return error.WebSocketRefused;
        while (true) {
            const line = try b.reader.interface.takeDelimiterInclusive('\n');
            if (std.mem.eql(u8, line, "\r\n")) break;
        }
    }

    /// One WebSocket frame. Client frames must be masked; a zero mask leaves the bytes as they are.
    fn send(b: *Browser, opcode: u8, payload: []const u8) !void {
        const w = &b.writer.interface;
        try w.writeByte(0x80 | opcode);
        if (payload.len < 126) {
            try w.writeByte(0x80 | @as(u8, @intCast(payload.len)));
        } else if (payload.len <= 0xffff) {
            try w.writeByte(0x80 | 126);
            try w.writeInt(u16, @intCast(payload.len), .big);
        } else {
            try w.writeByte(0x80 | 127);
            try w.writeInt(u64, payload.len, .big);
        }
        try w.writeAll(&.{ 0, 0, 0, 0 });
        try w.writeAll(payload);
        try w.flush();
    }

    /// The next whole text message (fragments joined; pings answered).
    fn receive(b: *Browser) ![]const u8 {
        const r = &b.reader.interface;
        b.message.clearRetainingCapacity();
        while (true) {
            const h0 = try r.takeByte();
            const h1 = try r.takeByte();
            var len: u64 = h1 & 0x7f;
            if (len == 126) len = try r.takeInt(u16, .big) else if (len == 127) len = try r.takeInt(u64, .big);
            if (h1 & 0x80 != 0) _ = try r.takeArray(4); // servers do not mask
            const start = b.message.items.len;
            try b.message.resize(b.gpa, start + len);
            try r.readSliceAll(b.message.items[start..]);
            switch (h0 & 0x0f) {
                0x8 => return error.ConnectionClosed,
                0x9, 0xa => {
                    if (h0 & 0x0f == 0x9) try b.send(0xa, b.message.items[start..]);
                    b.message.shrinkRetainingCapacity(start);
                    continue;
                },
                else => {},
            }
            if (h0 & 0x80 != 0) return b.message.items;
        }
    }
};

/// `value.a.b.c` for a path "a.b.c" of object keys.
fn field(value: json.Value, path: []const u8) json.Value {
    var v = value;
    var keys = std.mem.splitScalar(u8, path, '.');
    while (keys.next()) |k| v = v.object.get(k) orelse std.debug.panic("no {s} in a DevTools reply", .{path});
    return v;
}

fn number(v: json.Value) f64 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => std.math.nan(f64),
    };
}

/// The text of an error, exception or console argument.
fn describe(v: json.Value) []const u8 {
    if (v != .object) return "?";
    if (v.object.get("exception")) |e| if (e.object.get("description")) |d| if (d == .string) return d.string;
    inline for (.{ "message", "description", "text", "value" }) |k|
        if (v.object.get(k)) |s| if (s == .string) return s.string;
    return "?";
}

fn chromePath(io: Io) ![]const u8 {
    if (testing.environ.getPosix("CHROME")) |p| return p;
    const candidates = [_][]const u8{
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
        "/Applications/Chromium.app/Contents/MacOS/Chromium",
        "/usr/bin/google-chrome",
        "/usr/bin/google-chrome-stable",
        "/usr/bin/chromium",
        "/usr/bin/chromium-browser",
    };
    for (candidates) |c| {
        Io.Dir.accessAbsolute(io, c, .{}) catch continue;
        return c;
    }
    std.log.err("no Chrome found: set CHROME to its executable", .{});
    return error.NoChrome;
}
