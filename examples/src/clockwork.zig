//! Clockwork: an orrery. Four planets circle a spinning sun, moons circle the planets, and
//! sixty walkers stroll along the bottom, the nearer drawn over the farther. Click a planet
//! or a moon to light it and see its name (again to let it go); click a walker to bring it
//! to the front. Space pauses. A minimap sits in the window's corner.
//!
//! Ported from plum's examples/games/clockwork, where the orrery is a tree of rotating
//! views. Here every orbit turns at a constant speed, so where a body is follows from the
//! clock alone (`body`); only the walkers carry state.

const std = @import("std");
const kit = @import("gamekit");
const Color = kit.Color;
const Key = kit.Key;
const Renderer = kit.Renderer;

pub const title = "Clockwork";
pub const world_w: f32 = 800;
pub const world_h: f32 = 600;
pub const background = Color.rgb(0.02, 0.025, 0.05);

const cx: f32 = 400;
const cy: f32 = 300;
const cell: f32 = 16;

pub const planet_count = 4;
pub const walker_count = 60;
pub const planet_names = [planet_count][]const u8{ "Ember", "Cinder", "Ashen", "Glacier" };
pub const moons_of = [planet_count]usize{ 0, 1, 2, 1 };
/// Each planet, then its moons.
pub const body_count = blk: {
    var n = planet_count;
    for (moons_of) |m| n += m;
    break :blk n;
};

/// A planet or a moon, where it is at a moment.
pub const Body = struct {
    x: f32,
    y: f32,
    rot: f32,
    size: f32,
    row: f32,
    frame: f32,

    pub fn haloR(b: Body) f32 {
        return b.size * 0.8;
    }

    /// Whether the world point (px, py) is on its turned box, or on its halo while lit.
    pub fn hit(b: Body, px: f32, py: f32, lit: bool) bool {
        const dx = px - b.x;
        const dy = py - b.y;
        const cs = @cos(-b.rot);
        const sn = @sin(-b.rot);
        const lx = dx * cs - dy * sn;
        const ly = dx * sn + dy * cs;
        const half = b.size / 2;
        return (@abs(lx) <= half and @abs(ly) <= half) or (lit and std.math.hypot(dx, dy) <= b.haloR());
    }
};

/// Body `i` (planets and moons in order) at `clock` seconds of turning.
pub fn body(i: usize, clock: f32) Body {
    var n: usize = 0;
    for (0..planet_count) |p| {
        const pf: f32 = @floatFromInt(p);
        const a = 0.9 / (1 + pf) * clock;
        const arm = 90 + pf * 60;
        const px = cx + @cos(a) * arm;
        const py = cy + @sin(a) * arm;
        if (n == i) return .{ .x = px, .y = py, .rot = a + 1.5 * clock, .size = 40, .row = 2, .frame = pf };
        n += 1;
        for (0..moons_of[p]) |m| {
            const mf: f32 = @floatFromInt(m);
            const b = a + (2 + mf) * clock;
            const moon_arm = 36 + mf * 16;
            if (n == i) return .{ .x = px + @cos(b) * moon_arm, .y = py + @sin(b) * moon_arm, .rot = b + 3 * clock, .size = 18, .row = 1, .frame = mf };
            n += 1;
        }
    }
    unreachable;
}

/// Body `i`'s name: "Cinder" or "Ashen moon 2".
pub fn bodyName(i: usize, buf: []u8) []const u8 {
    var n: usize = 0;
    for (0..planet_count) |p| {
        if (n == i) return planet_names[p];
        n += 1;
        for (0..moons_of[p]) |m| {
            if (n == i) return std.fmt.bufPrint(buf, "{s} moon {d}", .{ planet_names[p], m + 1 }) catch "";
            n += 1;
        }
    }
    return "";
}

pub const Walker = struct {
    pub const min: f32 = 500;
    pub const max: f32 = 1300;
    pub const size: f32 = 24;

    id: u8,
    x: f32,
    y: f32,
    pace: f32,
    phase: f32,

    pub fn init(i: usize) Walker {
        const speed = 20 + @as(f32, @floatFromInt(i % 7)) * 9;
        return .{
            .id = @intCast(i),
            .x = max - 1800 + @as(f32, @floatFromInt(i * 61 % 1800)),
            .y = 510,
            .pace = if (i % 2 == 0) -speed else speed,
            .phase = @floatFromInt(i),
        };
    }

    /// Walks on, wrapping round past either end, along a wave.
    pub fn step(w: *Walker, dt: f32) void {
        var nx = w.x + dt * w.pace;
        if (nx > max) nx = -min;
        if (nx < -min) nx = max;
        w.x = nx;
        w.y = 510 + 50 * @sin(nx / 90 + w.phase);
    }

    pub fn hit(w: Walker, px: f32, py: f32) bool {
        return px >= w.x and px <= w.x + size and py >= w.y and py <= w.y + size;
    }
};

pub const State = struct {
    clock: f32 = 0,
    paused: bool = false,
    /// The lit body, or -1.
    selected: i32 = -1,
    /// In drawing order: the nearer (lower) last, the walker brought forward after all.
    walkers: [walker_count]Walker = undefined,
    front: ?u8 = null,

    pub fn init(_: kit.Random) State {
        var s: State = .{};
        for (&s.walkers, 0..) |*w, i| w.* = Walker.init(i);
        return s;
    }

    /// Sorts the walkers by depth (a stable insertion sort: they are nearly sorted every
    /// tick), then puts the one brought forward last.
    fn order(s: *State) void {
        const ws = &s.walkers;
        for (1..ws.len) |i| {
            const w = ws[i];
            var j = i;
            while (j > 0 and ws[j - 1].y > w.y) : (j -= 1) ws[j] = ws[j - 1];
            ws[j] = w;
        }
        if (s.front) |id| s.toFront(id);
    }

    fn toFront(s: *State, id: u8) void {
        for (s.walkers, 0..) |w, i| {
            if (w.id != id) continue;
            std.mem.copyForwards(Walker, s.walkers[i .. walker_count - 1], s.walkers[i + 1 ..]);
            s.walkers[walker_count - 1] = w;
            return;
        }
    }

    /// What a press at (x, y) lands on, topmost first: a walker, the sun, a body.
    pub fn pick(s: *State, x: f32, y: f32) void {
        var i: i32 = -1;
        var k: usize = walker_count;
        const on_walker = while (k > 0) {
            k -= 1;
            if (s.walkers[k].hit(x, y)) break s.walkers[k].id;
        } else null;
        if (on_walker) |id| {
            s.toFront(id);
            s.front = id;
        } else if (std.math.hypot(x - cx, y - cy) > 48) {
            var b: usize = body_count;
            while (b > 0) {
                b -= 1;
                if (body(b, s.clock).hit(x, y, s.selected == @as(i32, @intCast(b)))) {
                    i = @intCast(b);
                    break;
                }
            }
        }
        s.selected = if (i == s.selected) -1 else i;
    }
};

pub const Events = struct {
    pub fn slice(_: *const Events) []const void {
        return &.{};
    }
};

pub const Assets = struct {
    sheet: kit.Texture,
    pub const none: Assets = .{ .sheet = .none };
    pub fn load() Assets {
        return .{ .sheet = kit.Texture.load("assets/sprites.png") };
    }
};

pub fn start(_: Assets) void {}

pub fn update(s: *State, in: *const kit.Input, dt: f32, _: *Events) void {
    for (in.events) |ev| switch (ev) {
        .key_down => |k| if (k == Key.space) {
            s.paused = !s.paused;
        },
        .pointer_down => |p| s.pick(p[0], p[1]),
        .key_up => {},
    };
    if (s.paused) return;
    s.clock += dt;
    for (&s.walkers) |*w| w.step(dt);
    s.order();
}

pub fn playSounds(_: []const void, _: Assets) void {}

/// Numbers the browser tests read: 0 selected, 1 paused, 2 clock, 3 the front walker's id
/// (-1 for none), 4 and 5 the topmost walker's centre, then 10 + 2i and 11 + 2i body i's
/// centre.
pub fn probe(s: *const State, i: u32) f64 {
    if (i >= 10 and i < 10 + 2 * body_count) {
        const b = body((i - 10) / 2, s.clock);
        return if (i % 2 == 0) b.x else b.y;
    }
    const top = s.walkers[walker_count - 1];
    return switch (i) {
        0 => @floatFromInt(s.selected),
        1 => if (s.paused) 1 else 0,
        2 => s.clock,
        3 => if (s.front) |f| @floatFromInt(f) else -1,
        4 => top.x + Walker.size / 2,
        5 => top.y + Walker.size / 2,
        else => 0,
    };
}

fn sheetCell(row: f32, frame: f32) kit.Rect {
    return .{ .x = frame * cell, .y = row * cell, .w = cell, .h = cell };
}

pub fn draw(s: *const State, a: Assets, r: *Renderer, screen: kit.Screen) void {
    r.rect(0, 0, world_w, world_h, Color.rgb(0.04, 0.05, 0.1));
    for (0..40) |i| {
        const n: i32 = @intCast(i);
        const x: f32 = @floatFromInt(@mod(n * 7919, 800));
        const y: f32 = @floatFromInt(@mod(n * 104729, 600));
        r.circle(x, y, 1 + @as(f32, @floatFromInt(@mod(n, 3))) * 0.5, Color.rgba(0.7, 0.8, 1, 0.4));
    }
    for (0..planet_count) |i| r.circle(cx, cy, 90 + @as(f32, @floatFromInt(i)) * 60, Color.rgba(1, 1, 1, 0.04));

    for (0..body_count) |i| {
        const b = body(i, s.clock);
        if (s.selected == @as(i32, @intCast(i))) r.circle(b.x, b.y, b.haloR(), Color.rgba(1, 0.9, 0.5, 0.35));
        r.sprite(a.sheet, sheetCell(b.row, b.frame), b.x, b.y, b.size, b.size, b.rot, Color.white);
    }

    // The sun.
    const sun_frame: f32 = @floatFromInt(@mod(@as(i32, @intFromFloat(s.clock * 6)), 4));
    r.sprite(a.sheet, sheetCell(1, sun_frame), cx, cy, 96, 96, 0.3 * s.clock, Color.white);

    for (s.walkers) |w| {
        r.sprite(a.sheet, sheetCell(1, @floatFromInt(w.id % 3)), w.x + Walker.size / 2, w.y + Walker.size / 2, Walker.size, Walker.size, 0, Color.white);
    }

    var buf: [32]u8 = undefined;
    const name = if (s.selected < 0) "Click a planet" else bodyName(@intCast(s.selected), &buf);
    r.text(name, 16, 12, 20, Color.white);

    // The minimap, in the window's bottom-right corner.
    r.transform = .identity;
    const k: f32 = 0.2;
    const mw: f32 = 160;
    const mh: f32 = 120;
    const ox = screen.w - mw - 8;
    const oy = screen.h - mh - 8;
    r.rect(ox, oy, mw, mh, Color.rgba(0.05, 0.1, 0.2, 0.85));
    r.rect(ox, oy, mw, 1, Color.white);
    r.rect(ox, oy + mh - 1, mw, 1, Color.white);
    r.rect(ox, oy, 1, mh, Color.white);
    r.rect(ox + mw - 1, oy, 1, mh, Color.white);
    r.circle(ox + cx * k, oy + cy * k, 5, Color.yellow);
    for (0..body_count) |i| {
        const b = body(i, s.clock);
        const c = if (s.selected == @as(i32, @intCast(i))) Color.yellow else Color.rgb(0.6, 0.8, 1);
        r.circle(ox + b.x * k, oy + b.y * k, 2, c);
    }
}

test {
    _ = @import("clockwork_test.zig");
}
