//! Balloon Pop: balloons drift up the sky; click or tap them to pop them. Every tenth pop
//! throws a party. Z or Backspace takes the last pop back.
//!
//! Ported from plum's examples/games/balloonpop. The undoable part of the game is a
//! `Field` (plain data), so taking a pop back restores the field as it was before it.

const std = @import("std");
const kit = @import("gamekit");
const Color = kit.Color;
const Key = kit.Key;
const Renderer = kit.Renderer;

pub const title = "Balloon Pop";
pub const world_w: f32 = 800;
pub const world_h: f32 = 600;
pub const background = Color.rgb(0.55, 0.8, 1.0);

pub const balloon_count = 6;
pub const party_every = 10;
pub const party_time: f32 = 2.5;
pub const max_undo = 32;

pub const Hue = struct {
    name: []const u8,
    color: Color,

    pub const count = 7;

    pub fn of(i: usize) Hue {
        return switch (i % count) {
            0 => .{ .name = "Red", .color = Color.rgb(0.93, 0.2, 0.22) },
            1 => .{ .name = "Blue", .color = Color.rgb(0.2, 0.45, 0.95) },
            2 => .{ .name = "Yellow", .color = Color.rgb(1.0, 0.85, 0.15) },
            3 => .{ .name = "Green", .color = Color.rgb(0.25, 0.75, 0.3) },
            4 => .{ .name = "Orange", .color = Color.rgb(1.0, 0.55, 0.1) },
            5 => .{ .name = "Purple", .color = Color.rgb(0.6, 0.3, 0.85) },
            else => .{ .name = "Pink", .color = Color.rgb(1.0, 0.5, 0.75) },
        };
    }
};

pub const Balloon = struct {
    pub const radius: f32 = 40;
    pub const min_speed: f32 = 35;
    pub const max_speed: f32 = 70;
    pub const pop_time: f32 = 0.6;
    pub const first_id = 100;

    id: u32,
    x: f32,
    y: f32,
    speed: f32,
    hue: usize,
    phase: f32,
    clock: f32,
    popped_at: f32 = -1,

    /// A balloon `depth` below the bottom of the sky, somewhere across it.
    pub fn spawn(id: u32, rng: *kit.Random, depth: f32, clock: f32) Balloon {
        const rx = rng.float();
        const rs = rng.float();
        const hue: usize = @intFromFloat(rng.float() * Hue.count);
        return .{
            .id = id,
            .x = 60 + rx * (world_w - 120),
            .y = world_h + radius + depth,
            .speed = min_speed + rs * (max_speed - min_speed),
            .hue = hue,
            .phase = rx * std.math.tau,
            .clock = clock,
        };
    }

    pub fn popped(b: Balloon) bool {
        return b.popped_at >= 0;
    }

    /// Where it is drawn across: it sways while it floats.
    pub fn drawnX(b: Balloon) f32 {
        return if (b.popped()) b.x else b.x + 14 * @sin(b.clock * 1.3 + b.phase);
    }

    pub fn stringX(b: Balloon) f32 {
        return 6 * @sin(b.clock * 3 + b.phase);
    }

    pub fn pop(b: *Balloon) void {
        b.x = b.drawnX();
        b.popped_at = b.clock;
    }

    pub fn step(b: *Balloon, dt: f32) void {
        b.clock += dt;
        if (!b.popped()) b.y -= b.speed * dt;
    }

    /// Off the top of the sky, or popped and its burst over.
    pub fn done(b: Balloon) bool {
        return b.y < -radius * 3 or (b.popped() and b.clock - b.popped_at > pop_time);
    }

    /// Whether the world point (px, py) is on the balloon, its knot or its string.
    pub fn hit(b: Balloon, px: f32, py: f32) bool {
        if (b.popped()) return false;
        const x = px - b.drawnX();
        const y = py - b.y;
        const r = radius;
        return std.math.hypot(x, y) <= r or std.math.hypot(x, y - (r + 2)) <= 6 or nearLine(0, r, b.stringX(), r * 2.6, 2, x, y);
    }
};

fn nearLine(x1: f32, y1: f32, x2: f32, y2: f32, thickness: f32, px: f32, py: f32) bool {
    const dx = x2 - x1;
    const dy = y2 - y1;
    const len2 = dx * dx + dy * dy;
    const t = if (len2 != 0) ((px - x1) * dx + (py - y1) * dy) / len2 else 0;
    const tc = std.math.clamp(t, 0, 1);
    return std.math.hypot(px - (x1 + dx * tc), py - (y1 + dy * tc)) <= @max(thickness, 1) / 2;
}

/// The undoable part of the game.
pub const Field = struct {
    rng: kit.Random,
    clock: f32 = 0,
    pops: u32 = 0,
    party_at: f32 = -100,
    balloons: [balloon_count]Balloon = undefined,
};

pub const State = struct {
    field: Field,
    undo: kit.List(Field, max_undo) = .{},

    pub fn init(rng: kit.Random) State {
        var f: Field = .{ .rng = rng };
        for (&f.balloons, 0..) |*b, i| {
            b.* = Balloon.spawn(Balloon.first_id + @as(u32, @intCast(i)), &f.rng, @as(f32, @floatFromInt(i)) * 110 - world_h * 0.6, 0);
        }
        return .{ .field = f };
    }

    pub fn partying(s: *const State) bool {
        return s.field.clock - s.field.party_at < party_time;
    }

    /// The topmost floating balloon at (x, y): the last drawn.
    pub fn balloonAt(s: *const State, x: f32, y: f32) ?usize {
        var i: usize = balloon_count;
        while (i > 0) {
            i -= 1;
            if (s.field.balloons[i].hit(x, y)) return i;
        }
        return null;
    }
};

/// A pop says where across the sky it was, -1 left .. 1 right, for its sound's pan.
pub const Event = union(enum) { popped: f32, party };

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

pub const Assets = struct {
    pop: kit.Sound,
    party: kit.Sound,
    music: kit.Sound,

    pub const none: Assets = .{ .pop = .none, .party = .none, .music = .none };

    pub fn load() Assets {
        return .{ .pop = kit.Sound.load("assets/pickup.wav"), .party = kit.Sound.load("assets/gameover.wav"), .music = kit.Sound.load("assets/music.wav") };
    }
};

pub fn start(a: Assets) void {
    a.music.loop(0.2);
}

pub fn update(s: *State, in: *const kit.Input, dt: f32, events: *Events) void {
    for (in.events) |ev| switch (ev) {
        .pointer_down => |p| if (s.balloonAt(p[0], p[1])) |i| {
            if (s.undo.full()) _ = s.undo.orderedRemove(0);
            s.undo.append(s.field);
            const f = &s.field;
            f.balloons[i].pop();
            f.pops += 1;
            events.push(.{ .popped = panOf(f.balloons[i].drawnX()) });
            if (f.pops % party_every == 0) {
                f.party_at = f.clock;
                events.push(.party);
            }
        },
        .key_down => |k| if ((k == Key.z or k == Key.backspace) and s.undo.len > 0) {
            s.field = s.undo.orderedRemove(s.undo.len - 1);
        },
        else => {},
    };

    const f = &s.field;
    for (&f.balloons) |*b| b.step(dt);
    f.clock += dt;
    for (&f.balloons) |*b| {
        if (b.done()) b.* = Balloon.spawn(b.id, &f.rng, 0, f.clock);
    }
}

/// The stereo pan of a point `x` across the sky.
pub fn panOf(x: f32) f32 {
    return std.math.clamp(x / world_w * 2 - 1, -1, 1);
}

pub fn playSounds(events: []const Event, a: Assets) void {
    for (events) |ev| switch (ev) {
        // A voice of its own, panned to where the balloon was.
        .popped => |pan| _ = a.pop.playVoice(0.9, pan),
        .party => a.party.play(0.6),
    };
}

/// Numbers the browser tests read: 0 pops, 1 partying, 2 undo depth, then for balloon i
/// 10 + 3i its x, 11 + 3i its y, 12 + 3i whether it is popped.
pub fn probe(s: *const State, i: u32) f64 {
    if (i >= 10 and i < 10 + 3 * balloon_count) {
        const b = s.field.balloons[(i - 10) / 3];
        return switch ((i - 10) % 3) {
            0 => b.drawnX(),
            1 => b.y,
            else => if (b.popped()) 1 else 0,
        };
    }
    return switch (i) {
        0 => @floatFromInt(s.field.pops),
        1 => if (s.partying()) 1 else 0,
        2 => @floatFromInt(s.undo.len),
        else => 0,
    };
}

/// The scale the party's labels pulse at, `age` seconds in.
pub fn partyScale(age: f32) f32 {
    if (age < 0.25) return 1 + 0.4 * age / 0.25;
    var lap = age - 0.25;
    lap -= 0.8 * @floor(lap / 0.8);
    if (lap < 0.4) return 1.4 * (1 - 0.15 * lap / 0.4);
    return 1.4 * 0.85 * (1 + (1.0 / 0.85 - 1) * (lap - 0.4) / 0.4);
}

fn wrapX(x: f32) f32 {
    const span = world_w + 200;
    return x - span * @trunc(x / span) - 100;
}

fn cloud(r: *Renderer, x: f32, y: f32) void {
    const white = Color.white.withAlpha(0.9);
    r.circle(x - 30, y + 8, 24, white);
    r.circle(x, y, 32, white);
    r.circle(x + 32, y + 8, 24, white);
}

fn centred(r: *Renderer, s: []const u8, cx: f32, y: f32, size: f32, c: Color) void {
    const w = if (r.font) |f| f.width(s, size) else 0;
    r.text(s, cx - w / 2, y, size, c);
}

pub fn draw(s: *const State, _: Assets, r: *Renderer, screen: kit.Screen) void {
    const f = &s.field;
    // The sky.
    r.rect(0, 0, world_w, world_h, Color.rgb(0.55, 0.8, 1.0));
    r.rect(0, 0, world_w, 200, Color.rgb(0.45, 0.72, 0.98));
    r.circle(690, 90, 46, Color.rgb(1.0, 0.9, 0.35));
    cloud(r, wrapX(120 + f.clock * 12), 130);
    cloud(r, wrapX(520 + f.clock * 8), 220);
    r.rect(0, world_h - 50, world_w, 50, Color.rgb(0.4, 0.78, 0.35));

    // The balloons.
    var buf: [32]u8 = undefined;
    for (f.balloons) |b| {
        const hue = Hue.of(b.hue);
        const x = b.drawnX();
        const rad = Balloon.radius;
        if (!b.popped()) {
            r.line(x, b.y + rad, x + b.stringX(), b.y + rad * 2.6, 2, Color.rgb(0.35, 0.35, 0.35));
            r.circle(x, b.y + rad + 2, 6, hue.color);
            r.circle(x, b.y, rad, hue.color);
            r.circle(x - rad * 0.35, b.y - rad * 0.4, rad * 0.22, Color.white.withAlpha(0.55));
        } else {
            const t = @min((b.clock - b.popped_at) / Balloon.pop_time, 1);
            const fade = 1 - t;
            const reach = 20 + 70 * t;
            const label = std.fmt.bufPrint(&buf, "{s}!", .{hue.name}) catch "";
            centred(r, label, x, b.y - 20 - 60 * t, 40, Color.rgb(0.15, 0.15, 0.3).withAlpha(fade));
            for (0..8) |i| {
                const a = @as(f32, @floatFromInt(i)) * std.math.tau / 8;
                r.circle(x + @cos(a) * reach, b.y + @sin(a) * reach, 8, hue.color.withAlpha(fade));
            }
        }
    }

    // The party.
    if (s.partying()) {
        const age = f.clock - f.party_at;
        const k = partyScale(age);
        for (0..30) |i| {
            const n: i32 = @intCast(i);
            const x: f32 = @floatFromInt(@mod(n * 7919, 800));
            const y = @as(f32, @floatFromInt(@mod(n * 104729, 200))) - 200 + age * (180 + @as(f32, @floatFromInt(@mod(n, 5))) * 40);
            const wob = 10 * @sin(age * 4 + @as(f32, @floatFromInt(n)));
            r.rect(x + wob, y, 12, 12, Hue.of(i).color);
        }
        centred(r, "Hooray!", world_w / 2, 250 - 40 * k, 72 * k, Color.rgb(0.95, 0.3, 0.5));
        const line2 = std.fmt.bufPrint(&buf, "{d} balloons!", .{f.pops}) catch "";
        centred(r, line2, world_w / 2, 250 + 40 * k, 40 * k, Color.rgb(0.15, 0.15, 0.3));
    }

    // The count, in the window's corner.
    r.transform = .identity;
    _ = screen;
    r.rect(16, 14, 170, 56, Color.white.withAlpha(0.7));
    r.circle(46, 42, 18, Hue.of(0).color);
    r.text(std.fmt.bufPrint(&buf, "{d}", .{f.pops}) catch "", 80, 20, 44, Color.rgb(0.15, 0.15, 0.3));
}

test {
    _ = @import("balloon_pop_test.zig");
}
