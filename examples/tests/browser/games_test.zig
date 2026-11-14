//! The example games in a real browser: the wasm builds on the WebGL2 host, in headless
//! Chrome, driven by keyboard and mouse (gamekit_browser). `zig build test-browser`.
const std = @import("std");
const gb = @import("gamekit_browser");
const testing = std.testing;
const expect = testing.expect;
const open = gb.open;
const probe = gb.probe;
const waitProbe = gb.waitProbe;
const is = gb.is;
const stat = gb.stat;
const toScreen = gb.toScreen;
const pixel = gb.pixel;
const expectNear = gb.expectNear;
const expectNoErrors = gb.expectNoErrors;
const gpa = testing.allocator;

fn expectApprox(got: f64, want: f64) !void {
    try testing.expectApproxEqAbs(want, got, 1e-3);
}

test "the index lists the three games" {
    const b = try gb.launch();
    defer b.close();
    try b.goto(try gb.url("/"));
    try b.waitFor("document.readyState === 'complete'", 10_000);
    const names = try b.evalString(
        \\[...document.querySelectorAll("a[href^='play.html?game=']")].map((a) => a.firstChild.textContent).join("|")
    );
    defer gpa.free(names);
    try testing.expectEqualStrings("Orbit Runner|Balloon Pop|Clockwork", names);
}

test "each game starts, keeps drawing in a few draw calls, with no errors" {
    for ([_][]const u8{ "orbit_runner", "balloon_pop", "clockwork" }) |game| {
        const b = try open(game);
        defer b.close();
        const frames = try stat(b, "frames");
        try b.sleep(300);
        try expect(try stat(b, "frames") > frames + 5);
        const draws = try stat(b, "draws");
        try expect(draws > 0 and draws <= 4);
        try expectNoErrors(b);
    }
}

test "orbit_runner: the arena is fitted and centred, letterboxed in the clear colour" {
    const b = try open("orbit_runner");
    defer b.close();
    try expectApprox(try probe(b, 1000), 1.2); // 720 / 600
    try expectApprox((try toScreen(b, 0, 0))[0], 160);
    // The letterbox is the background, the arena its backdrop.
    try expectNear(try pixel(b, 40, 360), .{ 10, 13, 26 });
    const a = try toScreen(b, 790, 590);
    try expectNear(try pixel(b, a[0], a[1]), .{ 18, 20, 41 });
}

test "orbit_runner: the arrows steer the ship" {
    const b = try open("orbit_runner");
    defer b.close();
    const x0 = try probe(b, 3);
    const y0 = try probe(b, 4);
    try b.keyDown("ArrowRight");
    try b.keyDown("ArrowUp");
    try b.sleep(400);
    try b.keyUp("ArrowRight");
    try b.keyUp("ArrowUp");
    try expect(try probe(b, 3) > x0 + 20);
    try expect(try probe(b, 4) < y0 - 20);
}

test "orbit_runner: the canvas follows the window" {
    const b = try open("orbit_runner");
    defer b.close();
    try b.resize(600, 900);
    try b.waitFor("Math.abs(window.__game.probe(1000) - 0.75) < 1e-5", 5_000); // 600 / 800
    try expectApprox((try toScreen(b, 0, 0))[1], (900 - 600 * 0.75) / 2.0);
}

test "balloon_pop: clicking a balloon pops it and plays a sound; Z takes it back" {
    const b = try open("balloon_pop");
    defer b.close();
    // Wait for a balloon well inside the sky, then click it where it is drawn.
    const target = found: for (0..600) |_| {
        for (0..6) |i| {
            const y = try probe(b, @intCast(11 + 3 * i));
            if (y > 120 and y < 480) break :found i;
        }
        try b.sleep(25);
    } else return error.NoBalloonInView;
    const t: u32 = @intCast(target);
    const plays = try stat(b, "plays");
    const p = try toScreen(b, try probe(b, 10 + 3 * t), try probe(b, 11 + 3 * t));
    try b.click(p[0], p[1]);
    try waitProbe(b, 0, is(1));
    try testing.expectEqual(1, try probe(b, 12 + 3 * t));
    try expect(try stat(b, "plays") > plays);
    try testing.expectEqual(1, try probe(b, 2)); // one pop to take back
    try b.press("KeyZ");
    try waitProbe(b, 0, is(0));
    try testing.expectEqual(0, try probe(b, 2));
}

test "balloon_pop: clicking the sky pops nothing" {
    const b = try open("balloon_pop");
    defer b.close();
    const p = try toScreen(b, 690, 90); // the sun
    try b.click(p[0], p[1]);
    try b.sleep(200);
    try testing.expectEqual(0, try probe(b, 0));
}

test "clockwork: clicking a planet selects it, clicking it again lets it go; Space pauses" {
    const b = try open("clockwork");
    defer b.close();
    try b.press("Space");
    try waitProbe(b, 1, is(1));
    const clock = try probe(b, 2);
    try b.sleep(300);
    try testing.expectEqual(clock, try probe(b, 2));

    // Paused, the planets hold still, so a click lands where the probe says.
    const p = try toScreen(b, try probe(b, 10 + 2 * 6), try probe(b, 11 + 2 * 6)); // Glacier
    try b.click(p[0], p[1]);
    try waitProbe(b, 0, is(6));
    try b.click(p[0], p[1]);
    try waitProbe(b, 0, is(-1));

    try b.press("Space");
    try b.waitFor("window.__game.probe(1) === 0", 5_000);
    try b.sleep(100);
    try expect(try probe(b, 2) > clock);
}

test "clockwork: clicking a walker brings it to the front" {
    const b = try open("clockwork");
    defer b.close();
    try b.press("Space");
    try waitProbe(b, 1, is(1));
    // The topmost walker is under its own centre; bring it forward.
    const p = try toScreen(b, try probe(b, 4), try probe(b, 5));
    try b.click(p[0], p[1]);
    try b.waitFor("window.__game.probe(3) >= 0", 5_000);
}
