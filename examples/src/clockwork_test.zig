const std = @import("std");
const testing = std.testing;
const kit = @import("gamekit");
const g = @import("clockwork.zig");

const dt = kit.tick_dt;

fn tick(s: *g.State, evs: []const kit.Event) void {
    const in: kit.Input = .{ .events = evs };
    var ev: g.Events = .{};
    g.update(s, &in, dt, &ev);
}

fn press(x: f32, y: f32) [1]kit.Event {
    return .{.{ .pointer_down = .{ x, y } }};
}

test "four planets and four moons, named after their planets" {
    var buf: [32]u8 = undefined;
    try testing.expectEqual(@as(usize, 8), g.body_count);
    try testing.expectEqualStrings("Ember", g.bodyName(0, &buf));
    try testing.expectEqualStrings("Cinder moon 1", g.bodyName(2, &buf));
    try testing.expectEqualStrings("Ashen moon 2", g.bodyName(5, &buf));
    try testing.expectEqualStrings("Glacier moon 1", g.bodyName(7, &buf));
}

test "the planets circle the sun at their distances, the inner faster; moons circle their planets" {
    const p0 = g.body(0, 0);
    try testing.expectApproxEqAbs(@as(f32, 490), p0.x, 1e-4);
    const later = g.body(0, 1);
    try testing.expectApproxEqAbs(@as(f32, 90), std.math.hypot(later.x - 400, later.y - 300), 1e-3);
    try testing.expectApproxEqAbs(@as(f32, 0.9), std.math.atan2(later.y - 300, later.x - 400), 1e-4);
    const outer = g.body(6, 1); // Glacier
    try testing.expect(std.math.atan2(outer.y - 300, outer.x - 400) < 0.9);
    for (0..20) |t| {
        const clock: f32 = @floatFromInt(t);
        const planet = g.body(1, clock);
        const moon = g.body(2, clock);
        try testing.expectApproxEqAbs(@as(f32, 36), std.math.hypot(moon.x - planet.x, moon.y - planet.y), 1e-3);
    }
}

test "a press on a body lights it and names it; again lets it go; on the sky clears it" {
    var s = g.State.init(kit.Random.seeded(0));
    const b = g.body(3, s.clock);
    tick(&s, &press(b.x, b.y));
    try testing.expectEqual(@as(i32, 3), s.selected);
    const again = g.body(3, s.clock);
    tick(&s, &press(again.x, again.y));
    try testing.expectEqual(@as(i32, -1), s.selected);
    const c = g.body(0, s.clock);
    tick(&s, &press(c.x, c.y));
    try testing.expectEqual(@as(i32, 0), s.selected);
    tick(&s, &press(20, 20));
    try testing.expectEqual(@as(i32, -1), s.selected);
}

test "a press on the sun selects nothing" {
    var s = g.State.init(kit.Random.seeded(0));
    tick(&s, &press(400, 300));
    try testing.expectEqual(@as(i32, -1), s.selected);
}

test "Space pauses the orrery and the walkers, and the picking still works" {
    var s = g.State.init(kit.Random.seeded(0));
    tick(&s, &.{.{ .key_down = kit.Key.space }});
    try testing.expect(s.paused);
    const clock = s.clock;
    const w = s.walkers[0];
    for (0..30) |_| tick(&s, &.{});
    try testing.expectEqual(clock, s.clock);
    try testing.expectEqual(w.x, s.walkers[0].x);
    const b = g.body(1, s.clock);
    tick(&s, &press(b.x, b.y));
    try testing.expectEqual(@as(i32, 1), s.selected);
    tick(&s, &.{.{ .key_down = kit.Key.space }});
    tick(&s, &.{});
    try testing.expect(s.clock > clock);
}

test "the walkers wrap round, ride a wave and are drawn far to near" {
    var s = g.State.init(kit.Random.seeded(0));
    for (0..600) |_| tick(&s, &.{});
    for (s.walkers) |w| {
        try testing.expect(w.x >= -g.Walker.min and w.x <= g.Walker.max);
        try testing.expect(w.y >= 460 and w.y <= 560);
    }
    for (1..g.walker_count) |i| try testing.expect(s.walkers[i - 1].y <= s.walkers[i].y);
}

test "a pressed walker comes to the front and stays there" {
    var s = g.State.init(kit.Random.seeded(0));
    tick(&s, &.{});
    const w = s.walkers[10];
    // The topmost walker under the point is the one picked: press where only `w` is.
    s.walkers[10].x = 5000;
    s.walkers[10].y = 5000;
    tick(&s, &press(5000 + 5, 5000 + 5));
    _ = w;
    const id = s.front.?;
    try testing.expectEqual(id, s.walkers[g.walker_count - 1].id);
    for (0..120) |_| tick(&s, &.{});
    try testing.expectEqual(id, s.walkers[g.walker_count - 1].id);
}

test "a lit body's halo catches a press near it" {
    var s = g.State.init(kit.Random.seeded(0));
    s.paused = true;
    const b = g.body(0, s.clock);
    tick(&s, &press(b.x, b.y));
    try testing.expectEqual(@as(i32, 0), s.selected);
    // Just outside the box but inside the halo: lets it go.
    tick(&s, &press(b.x + b.size * 0.7, b.y));
    try testing.expectEqual(@as(i32, -1), s.selected);
}

test "a frame draws the orrery, the walkers, the name and the minimap in few draw calls" {
    var r: kit.Renderer = undefined;
    r.initInPlace();
    r.font = kit.Font.load();
    r.font.?.tex.id = 1;
    const s = g.State.init(kit.Random.seeded(0));
    r.begin(g.background);
    g.draw(&s, .{ .sheet = .{ .id = 2, .w = 64, .h = 48 } }, &r, .{ .w = 1280, .h = 720, .world = .identity, .viewport = undefined });
    try testing.expectEqual(@as(usize, 1), r.batch_len);
    r.end();
}
