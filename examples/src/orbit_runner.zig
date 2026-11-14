//! Orbit Runner: steer the ship to collect orbs and dodge the mines. Three lives; Enter or
//! R plays again after game over.
//!
//! The game is plain data and three functions:
//!   update(state, input, dt, events)  one fixed tick of the rules; what happened goes in `events`
//!   draw(state, renderer)             the frame, immediate mode, in arena coordinates
//!   playSounds(events, assets)        the sounds of what happened
//! Everything is in fixed-size arrays, so a tick allocates nothing, and the game is
//! deterministic given its seed and each tick's input (enough to record and replay a run).
//! Positions are centres.

const std = @import("std");
const kit = @import("gamekit");
const e = kit;
const gfx = kit.gfx;
const Color = kit.Color;
const Key = kit.Key;

pub const title = "Orbit Runner";
pub const arena_w: f32 = 800;
pub const arena_h: f32 = 600;
pub const world_w = arena_w;
pub const world_h = arena_h;

/// sprites.png: rows of 16 px cells (ship, orb, mine), four frames each, drawn 48 px.
const cell: f32 = 16;
const sprite_size: f32 = 48;

pub const orb_count = 3;
pub const max_mines = 8;
pub const max_rings = 16;
pub const start_lives: i32 = 3;
pub const orb_points: i32 = 10;

pub const Event = enum { scored, hit, game_over, restarted };

pub const Events = struct {
    buf: [16]Event = undefined,
    len: usize = 0,

    pub fn push(self: *Events, ev: Event) void {
        if (self.len < self.buf.len) {
            self.buf[self.len] = ev;
            self.len += 1;
        }
    }

    pub fn slice(self: *const Events) []const Event {
        return self.buf[0..self.len];
    }
};

/// The frame of a strip of `frames` played at `fps`, `clock` seconds in, looping.
pub fn frameAt(clock: f32, fps: f32, frames: i32) i32 {
    return @mod(@as(i32, @intFromFloat(clock * fps)), frames);
}

fn cellOf(row: f32, frame: i32) gfx.Rect {
    return .{ .x = @as(f32, @floatFromInt(frame)) * cell, .y = row * cell, .w = cell, .h = cell };
}

/// Something that drifts across the arena and bounces off its walls.
pub const Body = struct {
    x: f32,
    y: f32,
    vx: f32,
    vy: f32,

    /// Somewhere in the arena at least `gap` from (ax, ay) (if 20 tries find one), heading
    /// anywhere at 0.4 to 1 times `speed`.
    pub fn spawn(rng: *e.Random, ax: f32, ay: f32, gap: f32, speed: f32) Body {
        const margin: f32 = 30;
        var b: Body = .{ .x = 0, .y = 0, .vx = 0, .vy = 0 };
        for (0..20) |_| {
            b.x = margin + rng.float() * (arena_w - 2 * margin);
            b.y = margin + rng.float() * (arena_h - 2 * margin);
            if (std.math.hypot(b.x - ax, b.y - ay) >= gap) break;
        }
        const heading = rng.float() * std.math.tau;
        const pace = speed * (0.4 + 0.6 * rng.float());
        b.vx = @cos(heading) * pace;
        b.vy = @sin(heading) * pace;
        return b;
    }

    /// Moves on by `dt`, bouncing off the walls `r` in.
    pub fn drift(b: *Body, r: f32, dt: f32) void {
        b.x += b.vx * dt;
        b.y += b.vy * dt;
        if (b.x < r or b.x > arena_w - r) {
            b.vx = -b.vx;
            b.x = std.math.clamp(b.x, r, arena_w - r);
        }
        if (b.y < r or b.y > arena_h - r) {
            b.vy = -b.vy;
            b.y = std.math.clamp(b.y, r, arena_h - r);
        }
    }

    pub fn touches(b: Body, r: f32, x: f32, y: f32, other_r: f32) bool {
        return std.math.hypot(b.x - x, b.y - y) < r + other_r;
    }
};

pub const Ship = struct {
    pub const radius: f32 = 10;
    pub const thrust: f32 = 900;
    pub const drag: f32 = 2.2;
    pub const hurt_time: f32 = 1.5;

    x: f32 = arena_w / 2,
    y: f32 = arena_h / 2,
    vx: f32 = 0,
    vy: f32 = 0,
    rot: f32 = 0,
    hurt: f32 = 0,
    clock: f32 = 0,

    /// Thrusts along (ax, ay) (each -1..1) for `dt`, with drag, stopping at the walls.
    pub fn step(s: *Ship, ax: f32, ay: f32, dt: f32) void {
        s.clock += dt;
        s.hurt = @max(s.hurt - dt, 0);
        s.vx += ax * thrust * dt;
        s.vy += ay * thrust * dt;
        const keep = @max(1 - drag * dt, 0);
        s.vx *= keep;
        s.vy *= keep;
        s.x += s.vx * dt;
        s.y += s.vy * dt;
        if (s.x < radius or s.x > arena_w - radius) {
            s.x = std.math.clamp(s.x, radius, arena_w - radius);
            s.vx = 0;
        }
        if (s.y < radius or s.y > arena_h - radius) {
            s.y = std.math.clamp(s.y, radius, arena_h - radius);
            s.vy = 0;
        }
        if (s.vx * s.vx + s.vy * s.vy > 400) s.rot = std.math.atan2(s.vx, -s.vy);
    }

    /// Off on the blink's off beats while it is hurt.
    pub fn lit(s: Ship) bool {
        return !(s.hurt > 0 and frameAt(s.clock, 10, 2) == 0);
    }
};

pub const Orb = struct {
    pub const radius: f32 = 10;
    body: Body,
    phase: f32,
    clock: f32 = 0,
};

pub const Mine = struct {
    pub const radius: f32 = 11;
    body: Body,
    rot: f32 = 0,
    clock: f32 = 0,

    /// How many mines are out at a score.
    pub fn countFor(score: i32) usize {
        return @intCast(@min(3 + @divTrunc(score, 50), max_mines));
    }
};

/// The red ring a hit leaves: it grows to `reach` and fades over `secs`.
pub const Ring = struct {
    pub const reach: f32 = 40;
    pub const secs: f32 = 0.4;
    x: f32,
    y: f32,
    age: f32 = 0,
};

pub const Assets = struct {
    sheet: gfx.Texture,
    pickup: e.Sound,
    hit: e.Sound,
    over: e.Sound,
    music: e.Sound,

    pub const music_volume: f32 = 0.3;
    pub const none: Assets = .{ .sheet = .none, .pickup = .none, .hit = .none, .over = .none, .music = .none };

    pub fn load() Assets {
        return .{
            .sheet = gfx.Texture.load("assets/sprites.png"),
            .pickup = e.Sound.load("assets/pickup.wav"),
            .hit = e.Sound.load("assets/hit.wav"),
            .over = e.Sound.load("assets/gameover.wav"),
            .music = e.Sound.load("assets/music.wav"),
        };
    }

    pub fn startMusic(a: Assets) void {
        a.music.stop();
        a.music.loop(music_volume);
    }
};

pub const State = struct {
    rng: e.Random,
    score: i32 = 0,
    best: i32 = 0,
    lives: i32 = start_lives,
    over: bool = false,
    clock: f32 = 0,
    ship: Ship = .{},
    orbs: [orb_count]Orb = undefined,
    mines: [max_mines]Mine = undefined,
    mine_len: usize = 0,
    rings: [max_rings]Ring = undefined,
    ring_len: usize = 0,

    pub fn init(rng: e.Random) State {
        var s: State = .{ .rng = rng };
        s.deal();
        return s;
    }

    pub fn minesOut(s: *State) []Mine {
        return s.mines[0..s.mine_len];
    }

    pub fn ringsOut(s: *State) []Ring {
        return s.rings[0..s.ring_len];
    }

    /// A fresh field: the ship in the middle, the orbs and the first mines away from it.
    fn deal(s: *State) void {
        s.clock = 0;
        s.ship = .{};
        for (&s.orbs, 0..) |*o, i| o.* = .{ .body = Body.spawn(&s.rng, s.ship.x, s.ship.y, 120, 40), .phase = @as(f32, @floatFromInt(i)) * 0.1 };
        s.mine_len = 0;
        s.ring_len = 0;
        s.topUpMines();
    }

    fn topUpMines(s: *State) void {
        while (s.mine_len < Mine.countFor(s.score)) : (s.mine_len += 1) {
            s.mines[s.mine_len] = .{ .body = Body.spawn(&s.rng, s.ship.x, s.ship.y, 220, 90) };
        }
    }

    fn ageRings(s: *State, dt: f32) void {
        var kept: usize = 0;
        for (s.ringsOut()) |r| {
            var ring = r;
            ring.age += dt;
            if (ring.age < Ring.secs) {
                s.rings[kept] = ring;
                kept += 1;
            }
        }
        s.ring_len = kept;
    }

    fn restart(s: *State) void {
        s.best = @max(s.best, s.score);
        s.score = 0;
        s.lives = start_lives;
        s.over = false;
        s.deal();
    }
};

/// One fixed tick of the rules.
pub fn update(s: *State, in: *const e.Input, dt: f32, events: *Events) void {
    s.clock += dt;
    if (s.over) {
        // The field stands still; the stars twinkle on and the last ring finishes.
        s.ageRings(dt);
        if (in.pressed(Key.enter) or in.pressed(Key.r)) {
            s.restart();
            events.push(.restarted);
        }
        return;
    }

    const ax = std.math.clamp(in.axis(Key.left, Key.right) + in.axis(Key.a, Key.d), -1, 1);
    const ay = std.math.clamp(in.axis(Key.up, Key.down) + in.axis(Key.w, Key.s), -1, 1);
    for (s.minesOut()) |*m| {
        m.clock += dt;
        m.body.drift(Mine.radius, dt);
        m.rot += 2 * dt;
    }
    for (&s.orbs) |*o| {
        o.clock += dt;
        o.body.drift(Orb.radius, dt);
    }
    s.ship.step(ax, ay, dt);
    s.ageRings(dt);

    var points: i32 = 0;
    for (&s.orbs) |*o| {
        if (o.body.touches(Orb.radius, s.ship.x, s.ship.y, Ship.radius)) {
            points += orb_points;
            o.body = Body.spawn(&s.rng, s.ship.x, s.ship.y, 120, 40);
        }
    }
    if (points > 0) {
        s.score += points;
        events.push(.scored);
    }
    s.topUpMines();

    for (s.minesOut()) |m| {
        if (s.ship.hurt > 0 or !m.body.touches(Mine.radius, s.ship.x, s.ship.y, Ship.radius)) continue;
        s.lives -= 1;
        s.ship.hurt = Ship.hurt_time;
        if (s.ring_len < max_rings) {
            s.rings[s.ring_len] = .{ .x = s.ship.x, .y = s.ship.y };
            s.ring_len += 1;
        }
        if (s.lives <= 0) {
            s.over = true;
            s.best = @max(s.best, s.score);
            events.push(.game_over);
        } else {
            events.push(.hit);
        }
    }
}

pub fn playSounds(events: []const Event, a: Assets) void {
    for (events) |ev| switch (ev) {
        .scored => a.pickup.play(0.8),
        .hit => a.hit.play(1),
        .game_over => {
            a.music.stop();
            a.over.play(1);
        },
        .restarted => a.startMusic(),
    };
}

pub fn start(a: Assets) void {
    a.startMusic();
}

/// Numbers the browser tests read: 0 score, 1 lives, 2 over (0 or 1), 3 and 4 the ship.
pub fn probe(s: *const State, i: u32) f64 {
    return switch (i) {
        0 => @floatFromInt(s.score),
        1 => @floatFromInt(s.lives),
        2 => if (s.over) 1 else 0,
        3 => s.ship.x,
        4 => s.ship.y,
        else => 0,
    };
}

pub const background = Color.rgb(0.04, 0.05, 0.1);

/// The frame, in arena coordinates (the app sets the renderer's camera).
pub fn draw(s: *const State, a: Assets, r: *gfx.Renderer, _: kit.Screen) void {
    const sheet = a.sheet;
    r.rect(0, 0, arena_w, arena_h, Color.rgb(0.07, 0.08, 0.16));

    for (0..40) |i| {
        const n: i32 = @intCast(i);
        const twinkle = 0.25 + 0.2 * @sin(s.clock * 2 + @as(f32, @floatFromInt(n)));
        const x: f32 = @floatFromInt(@mod(n * 7919, 800));
        const y: f32 = @floatFromInt(@mod(n * 104729, 600));
        r.circle(x, y, 1 + @as(f32, @floatFromInt(@mod(n, 3))) * 0.5, Color.rgba(0.7, 0.8, 1, twinkle));
    }

    for (s.mines[0..s.mine_len]) |m| {
        r.sprite(sheet, cellOf(2, frameAt(m.clock, 4, 4)), m.body.x, m.body.y, sprite_size, sprite_size, m.rot, Color.white);
    }

    r.blend = .add;
    for (s.orbs) |o| {
        r.circle(o.body.x, o.body.y, 26, Color.rgba(0.35, 0.22, 0, 0.5));
        r.circle(o.body.x, o.body.y, 17, Color.rgba(0.6, 0.4, 0.05, 0.5));
    }
    r.blend = .normal;
    for (s.orbs) |o| {
        r.sprite(sheet, cellOf(1, frameAt(o.clock + o.phase, 8, 4)), o.body.x, o.body.y, sprite_size, sprite_size, 0, Color.white);
    }

    if (!s.over and s.ship.lit()) {
        r.circle(s.ship.x, s.ship.y, 17, Color.rgba(0.4, 0.8, 1, 0.12));
        r.sprite(sheet, cellOf(0, frameAt(s.ship.clock, 14, 4)), s.ship.x, s.ship.y, sprite_size, sprite_size, s.ship.rot, Color.white);
    }

    for (s.rings[0..s.ring_len]) |ring| {
        const k = ring.age / Ring.secs;
        r.circle(ring.x, ring.y, Ring.reach * k, Color.red.withAlpha(1 - k));
    }

    var buf: [32]u8 = undefined;
    r.text(std.fmt.bufPrint(&buf, "Score {d}", .{s.score}) catch "", 16, 12, 28, Color.white);
    r.text(std.fmt.bufPrint(&buf, "Best {d}", .{@max(s.best, s.score)}) catch "", 16, 44, 20, Color.yellow);
    var i: i32 = 0;
    while (i < s.lives) : (i += 1) {
        r.sprite(sheet, cellOf(0, 0), arena_w - 24 - @as(f32, @floatFromInt(i)) * 36, 28, 32, 32, 0, Color.white);
    }

    if (s.over) {
        r.rect(0, 0, arena_w, arena_h, Color.rgba(0, 0, 0, 0.6));
        centred(r, "Game over", 258, 48, Color.red);
        centred(r, "Press Enter to play again", 316, 24, Color.white);
    }
}

fn centred(r: *gfx.Renderer, s: []const u8, y: f32, size: f32, c: Color) void {
    const w = if (r.font) |f| f.width(s, size) else 0;
    r.text(s, (arena_w - w) / 2, y, size, c);
}

test {
    _ = @import("orbit_runner_test.zig");
}
