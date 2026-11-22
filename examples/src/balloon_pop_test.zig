const std = @import("std");
const testing = std.testing;
const kit = @import("gamekit");
const g = @import("balloon_pop.zig");

const dt = kit.tick_dt;

fn press(x: f32, y: f32) [1]kit.Event {
    return .{.{ .pointer_down = .{ x, y } }};
}

fn key(k: u16) [1]kit.Event {
    return .{.{ .key_down = k }};
}

fn tags(evs: []const g.Event, out: *[16]std.meta.Tag(g.Event)) []const std.meta.Tag(g.Event) {
    for (evs, 0..) |e, i| out[i] = std.meta.activeTag(e);
    return out[0..evs.len];
}

fn tick(s: *g.State, evs: []const kit.Event, out: *g.Events) []const g.Event {
    out.* = .{};
    const in: kit.Input = .{ .events = evs };
    g.update(s, &in, dt, out);
    return out.slice();
}

/// A sky whose first balloon floats still in the middle.
fn centred() g.State {
    var s = g.State.init(kit.Random.seeded(3));
    for (&s.field.balloons) |*b| b.y = 5000;
    const b = &s.field.balloons[0];
    b.x = 400;
    b.y = 300;
    b.speed = 0;
    b.phase = 0;
    b.clock = 0;
    return s;
}

test "six balloons start below the sky, spread out, and float up" {
    var s = g.State.init(kit.Random.seeded(1));
    var ev: g.Events = .{};
    for (s.field.balloons, 0..) |b, i| {
        try testing.expectEqual(@as(u32, g.Balloon.first_id + @as(u32, @intCast(i))), b.id);
        try testing.expect(b.x >= 60 and b.x <= g.world_w - 60);
        try testing.expect(b.speed >= g.Balloon.min_speed and b.speed <= g.Balloon.max_speed);
    }
    const y0 = s.field.balloons[5].y;
    for (0..60) |_| _ = tick(&s, &.{}, &ev);
    try testing.expect(s.field.balloons[5].y < y0);
}

test "a press on a balloon pops it, counts it and says so; a press on the sky does nothing" {
    var s = centred();
    var ev: g.Events = .{};
    try testing.expectEqual(@as(usize, 0), tick(&s, &press(100, 100), &ev).len);
    const popped = tick(&s, &press(410, 310), &ev);
    try testing.expectEqual(@as(usize, 1), popped.len);
    // A balloon in the middle of the sky pops centred.
    try testing.expectApproxEqAbs(@as(f32, 0), popped[0].popped, 0.01);
    try testing.expect(s.field.balloons[0].popped());
    try testing.expectEqual(@as(u32, 1), s.field.pops);
    // A popped balloon is not hit again.
    try testing.expectEqual(@as(usize, 0), tick(&s, &press(400, 300), &ev).len);
}

test "the string and the knot are part of the balloon" {
    const s = centred();
    const r = g.Balloon.radius;
    try testing.expectEqual(@as(?usize, 0), s.balloonAt(400, 300 + r + 2));
    try testing.expectEqual(@as(?usize, 0), s.balloonAt(400 + s.field.balloons[0].stringX() * 0.5, 300 + r * 1.8));
    try testing.expectEqual(@as(?usize, null), s.balloonAt(400 + 20, 300 + r * 2));
}

test "a popped balloon bursts, then comes back from below with the same id" {
    var s = centred();
    var ev: g.Events = .{};
    _ = tick(&s, &press(400, 300), &ev);
    for (0..@as(usize, @intFromFloat(g.Balloon.pop_time / dt)) + 2) |_| _ = tick(&s, &.{}, &ev);
    const b = s.field.balloons[0];
    try testing.expect(!b.popped());
    try testing.expectEqual(@as(u32, g.Balloon.first_id), b.id);
    try testing.expect(b.y > g.world_h);
}

test "every tenth pop throws a party for a while" {
    var s = centred();
    var ev: g.Events = .{};
    s.field.pops = 9;
    var t: [16]std.meta.Tag(g.Event) = undefined;
    try testing.expectEqualSlices(std.meta.Tag(g.Event), &.{ .popped, .party }, tags(tick(&s, &press(400, 300), &ev), &t));
    try testing.expect(s.partying());
    for (0..@as(usize, @intFromFloat(g.party_time / dt)) + 2) |_| _ = tick(&s, &.{}, &ev);
    try testing.expect(!s.partying());
}

test "Z or Backspace takes the last pop back, field and all, one pop at a time" {
    var s = centred();
    var ev: g.Events = .{};
    const before = s.field;
    _ = tick(&s, &press(400, 300), &ev);
    try testing.expectEqual(@as(u32, 1), s.field.pops);
    _ = tick(&s, &key(kit.Key.z), &ev);
    try testing.expectEqual(@as(u32, 0), s.field.pops);
    try testing.expect(!s.field.balloons[0].popped());
    // Taken back to the field before the pop, then the tick goes on from there.
    try testing.expectApproxEqAbs(before.clock + dt, s.field.clock, 1e-6);
    // Nothing more to take back.
    _ = tick(&s, &key(kit.Key.backspace), &ev);
    try testing.expectEqual(@as(u32, 0), s.field.pops);
}

test "the party labels pulse" {
    try testing.expectEqual(@as(f32, 1), g.partyScale(0));
    try testing.expectApproxEqAbs(@as(f32, 1.4), g.partyScale(0.25), 1e-5);
    try testing.expect(g.partyScale(0.6) < 1.4);
}

test "the same seed and presses play out the same way" {
    var a = g.State.init(kit.Random.seeded(9));
    var b = g.State.init(kit.Random.seeded(9));
    var ev: g.Events = .{};
    for (0..900) |i| {
        const evs: []const kit.Event = if (i % 7 == 6) &press(@floatFromInt((i * 37) % 760 + 20), @floatFromInt((i * 53) % 500 + 50)) else &.{};
        _ = tick(&a, evs, &ev);
        _ = tick(&b, evs, &ev);
    }
    try testing.expect(std.meta.eql(a.field, b.field));
    try testing.expect(a.field.pops > 0);
}

test "a frame draws the sky, the balloons and the count in few draw calls" {
    var r: kit.Renderer = undefined;
    r.initInPlace();
    r.font = kit.Font.load();
    r.font.?.tex.id = 1;
    const s = g.State.init(kit.Random.seeded(2));
    r.begin(g.background);
    g.draw(&s, g.Assets.none, &r, undefined);
    try testing.expectEqual(@as(usize, 1), r.batch_len);
    r.end();
}

test "a pop pans with its balloon across the sky" {
    try testing.expectEqual(@as(f32, -1), g.panOf(0));
    try testing.expectEqual(@as(f32, 0), g.panOf(400));
    try testing.expectEqual(@as(f32, 0.5), g.panOf(600));
    try testing.expectEqual(@as(f32, 1), g.panOf(900));
}
