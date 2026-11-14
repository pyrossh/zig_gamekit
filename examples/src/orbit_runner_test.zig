//! The game's tests: the rules ported from plum's examples/games/orbitrunner, asserting on
//! the state and the events a tick reports.

const std = @import("std");
const testing = std.testing;
const kit = @import("gamekit");
const e = kit;
const gfx = kit.gfx;
const g = @import("orbit_runner.zig");
const Key = e.Key;

const dt = e.tick_dt;
const far: g.Body = .{ .x = 5000, .y = 0, .vx = 0, .vy = 0 };

/// A run with every orb and mine moved far off, at `score` with `lives` left.
fn emptied(score: i32, lives: i32) g.State {
    var s = g.State.init(e.Random.seeded(7));
    s.score = score;
    s.lives = lives;
    for (&s.orbs) |*o| o.body = far;
    for (s.minesOut()) |*m| m.body = far;
    return s;
}

fn onShip(s: *const g.State) g.Body {
    return .{ .x = s.ship.x, .y = s.ship.y, .vx = 0, .vy = 0 };
}

/// One tick with `in`; the events it reported.
fn tick(s: *g.State, in: *const e.Input, ev: *g.Events) []const g.Event {
    ev.* = .{};
    g.update(s, in, dt, ev);
    return ev.slice();
}

const idle: e.Input = .{};

fn pressing(key: u16) e.Input {
    const S = struct {
        var buf: [1]e.Event = undefined;
    };
    S.buf[0] = .{ .key_down = key };
    return .{ .events = &S.buf };
}

test "a mine spins as it drifts, and orbs bounce off the walls" {
    var s = emptied(0, 3);
    s.mines[0].body = .{ .x = 400, .y = 300, .vx = 10, .vy = 0 };
    s.orbs[0].body = .{ .x = g.arena_w - 11, .y = 100, .vx = 100, .vy = 0 };
    var ev: g.Events = .{};
    for (0..30) |_| _ = tick(&s, &idle, &ev);
    try testing.expectApproxEqAbs(@as(f32, 1), s.mines[0].rot, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 405), s.mines[0].body.x, 0.01);
    try testing.expect(s.orbs[0].body.vx < 0);
    try testing.expect(s.orbs[0].body.x <= g.arena_w - g.Orb.radius);
}

test "more mines are out as the score grows" {
    try testing.expectEqual(@as(usize, 3), g.Mine.countFor(0));
    try testing.expectEqual(@as(usize, 5), g.Mine.countFor(100));
    try testing.expectEqual(@as(usize, 8), g.Mine.countFor(10000));
}

test "steering accelerates, drag slows the ship, and it stops at the walls" {
    var ship: g.Ship = .{};
    ship.step(1, 0, 0.1);
    try testing.expect(ship.vx > 0 and ship.x > g.arena_w / 2);
    const fast = ship.vx;
    for (0..30) |_| ship.step(0, 0, 0.1);
    try testing.expect(ship.vx < fast / 4);
    ship = .{ .x = 20, .y = 20 };
    for (0..20) |_| ship.step(-1, -1, 0.1);
    try testing.expectEqual(g.Ship.radius, ship.x);
    try testing.expectEqual(g.Ship.radius, ship.y);
    try testing.expectEqual(@as(f32, 0), ship.vx);
}

test "the arrows and WASD steer alike, and the axes cancel when both ways are held" {
    var s = emptied(0, 3);
    var ev: g.Events = .{};
    var in = e.Input.holding(&.{ Key.right, Key.w });
    _ = tick(&s, &in, &ev);
    try testing.expect(s.ship.vx > 0 and s.ship.vy < 0);
    var t = emptied(0, 3);
    in = e.Input.holding(&.{ Key.left, Key.d, Key.up, Key.s });
    _ = tick(&t, &in, &ev);
    try testing.expectEqual(@as(f32, 0), t.ship.vx);
    try testing.expectEqual(@as(f32, 0), t.ship.vy);
}

test "collecting an orb scores and respawns it away from the ship" {
    var s = emptied(0, 3);
    s.orbs[0].body = onShip(&s);
    var ev: g.Events = .{};
    const out = tick(&s, &idle, &ev);
    try testing.expectEqualSlices(g.Event, &.{.scored}, out);
    try testing.expectEqual(g.orb_points, s.score);
    try testing.expect(std.math.hypot(s.orbs[0].body.x - s.ship.x, s.orbs[0].body.y - s.ship.y) >= 120);
}

test "a mine hits: a life goes, a ring appears, and the ship blinks, safe, while it is hurt" {
    var s = emptied(0, 3);
    s.mines[0].body = onShip(&s);
    var ev: g.Events = .{};
    try testing.expectEqualSlices(g.Event, &.{.hit}, tick(&s, &idle, &ev));
    try testing.expectEqual(@as(i32, 2), s.lives);
    try testing.expectEqual(@as(usize, 1), s.ring_len);
    try testing.expectEqual(@as(usize, 0), tick(&s, &idle, &ev).len); // briefly safe
    s.mines[0].body = far;
    var dark: usize = 0;
    var lit: usize = 0;
    for (0..100) |_| {
        _ = tick(&s, &idle, &ev);
        if (s.ship.lit()) lit += 1 else dark += 1;
    }
    try testing.expect(dark > 0 and lit > 0);
    try testing.expectEqual(@as(f32, 0), s.ship.hurt);
    try testing.expectEqual(@as(usize, 0), s.ring_len);
    try testing.expectEqual(@as(i32, 2), s.lives);
}

test "the game ends at zero lives; the field stands still and the keys do nothing" {
    var s = emptied(40, 1);
    s.mines[0].body = .{ .x = s.ship.x, .y = s.ship.y, .vx = 10, .vy = 0 };
    var ev: g.Events = .{};
    try testing.expectEqualSlices(g.Event, &.{.game_over}, tick(&s, &idle, &ev));
    try testing.expect(s.over);
    try testing.expectEqual(@as(i32, 40), s.best);
    const mine_x = s.mines[0].body.x;
    const ship_x = s.ship.x;
    const clock = s.clock;
    const held = e.Input.holding(&.{Key.right});
    for (0..30) |_| try testing.expectEqual(@as(usize, 0), tick(&s, &held, &ev).len);
    try testing.expectEqual(mine_x, s.mines[0].body.x);
    try testing.expectEqual(ship_x, s.ship.x);
    try testing.expect(s.clock > clock + 0.4); // the stars twinkle on
    try testing.expectEqual(@as(usize, 0), s.ring_len); // the last ring finished
}

test "Enter or R plays again after game over, keeping the best; in play they do nothing" {
    var s = emptied(30, 1);
    var ev: g.Events = .{};
    var in = pressing(Key.enter);
    try testing.expectEqual(@as(usize, 0), tick(&s, &in, &ev).len);
    s.mines[0].body = onShip(&s);
    _ = tick(&s, &idle, &ev);
    try testing.expect(s.over);
    in = pressing(Key.space);
    _ = tick(&s, &in, &ev);
    try testing.expect(s.over);
    in = pressing(Key.r);
    try testing.expectEqualSlices(g.Event, &.{.restarted}, tick(&s, &in, &ev));
    try testing.expect(!s.over);
    try testing.expectEqual(@as(i32, 0), s.score);
    try testing.expectEqual(@as(i32, 30), s.best);
    try testing.expectEqual(g.start_lives, s.lives);
    try testing.expectEqual(g.Mine.countFor(0), s.mine_len);
    try testing.expectEqual(g.arena_w / 2, s.ship.x);
}

test "more mines appear as the score grows, counting the points of the same tick" {
    var s = emptied(100, 3);
    var ev: g.Events = .{};
    _ = tick(&s, &idle, &ev);
    try testing.expectEqual(@as(usize, 5), s.mine_len);
    var q = emptied(40, 3);
    q.orbs[0].body = onShip(&q);
    _ = tick(&q, &idle, &ev);
    try testing.expectEqual(@as(i32, 50), q.score);
    try testing.expectEqual(g.Mine.countFor(50), q.mine_len);
}

test "the same seed and inputs play out the same way" {
    var a = g.State.init(e.Random.seeded(11));
    var b = g.State.init(e.Random.seeded(11));
    var ev: g.Events = .{};
    for (0..600) |i| {
        const in = e.Input.holding(if (i % 200 < 100) &.{ Key.right, Key.up } else &.{ Key.left, Key.down });
        _ = tick(&a, &in, &ev);
        _ = tick(&b, &in, &ev);
    }
    try testing.expect(std.meta.eql(a, b));
    const c = g.State.init(e.Random.seeded(12));
    try testing.expect(c.orbs[0].body.x != g.State.init(e.Random.seeded(11)).orbs[0].body.x);
}

test "a frame draws the backdrop, stars, mines, orb glows, orbs, ship, HUD and lives in few batches" {
    var r: gfx.Renderer = .{ .font = gfx.Font.load() };
    r.font.?.tex.id = 1;
    const s = g.State.init(e.Random.seeded(7));
    r.begin(g.background);
    var a = g.Assets.none;
    a.sheet = .{ .id = 2, .w = 64, .h = 48 };
    g.draw(&s, a, &r, undefined);
    // everything normal in one batch, but the additive orb glows between: three draw calls
    try testing.expectEqual(@as(usize, 3), r.batch_len);
    r.end();
}
