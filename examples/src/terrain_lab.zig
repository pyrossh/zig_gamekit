//! Terrain Lab: a grid of tiles lit by the pointer, to try the kit's newer parts. The tile
//! is a file (`data/tile.bin`, 8 by 8 RGBA pixels) fetched at run time and made a texture
//! with `Texture.fromPixels`; each cell is a `Renderer.quad` with a light at each corner;
//! the wheel zooms; the world is the window (`world_mode = .window`) ticking at 30 Hz;
//! the number of visits is kept with `Storage`. Press S to draw 200,000 quads in a frame.

const std = @import("std");
const kit = @import("gamekit");
const Color = kit.Color;
const Key = kit.Key;
const Renderer = kit.Renderer;

pub const title = "Terrain Lab";
pub const background = Color.rgb(10.0 / 255.0, 13.0 / 255.0, 26.0 / 255.0);
pub const world_mode = .window;
pub const tick_hz: u32 = 30;

pub const tile_path = "assets/data/tile.bin";
pub const tile_size = 8;
pub const cols = 48;
pub const rows = 32;
pub const cell_size: f32 = 16;
pub const light_radius: f32 = 240;
pub const zoom_per_notch: f32 = 1.1;
pub const stress_quads = 200_000;

pub const State = struct {
    file: kit.File,
    tile: kit.Texture = .none,
    loaded: bool = false,
    zoom: f32 = 1,
    pointer: kit.Pointer = .{},
    left_held: bool = false,
    right_clicks: u32 = 0,
    typed: u32 = 0,
    visits: u32 = 0,
    stress: bool = false,
    dt: f32 = 0,

    /// Starts fetching the tile and counts this visit.
    pub fn init(_: kit.Random) State {
        var visits: u32 = 0;
        if (kit.Storage.load("visits", kit.allocator)) |old| {
            defer kit.allocator.free(old);
            if (old.len == 4) visits = std.mem.readInt(u32, old[0..4], .little);
        }
        visits += 1;
        var saved: [4]u8 = undefined;
        std.mem.writeInt(u32, &saved, visits, .little);
        _ = kit.Storage.save("visits", &saved);
        return .{ .file = kit.File.fetch(tile_path), .visits = visits };
    }
};

pub const Events = struct {
    pub fn slice(_: *const Events) []const u8 {
        return &.{};
    }
};

pub const Assets = struct {
    pub fn load() Assets {
        return .{};
    }
};

pub fn start(_: Assets) void {}

pub fn playSounds(_: []const u8, _: Assets) void {}

pub fn update(s: *State, in: *const kit.Input, dt: f32, _: *Events) void {
    s.dt = dt;
    if (!s.loaded and s.file.state() == .ready) {
        const bytes = s.file.bytes();
        s.tile = kit.Texture.fromPixels(tile_size, tile_size, bytes);
        s.file.release();
        s.loaded = s.tile.id >= 0;
    }
    for (in.events) |ev| switch (ev) {
        .wheel => |notches| s.zoom = std.math.clamp(s.zoom * std.math.pow(f32, zoom_per_notch, notches), 0.25, 8),
        .mouse_down => |m| if (m.button == .right) {
            s.right_clicks += 1;
        },
        .text_input => s.typed += 1,
        .key_down => |k| if (k == Key.s) {
            s.stress = !s.stress;
        },
        else => {},
    };
    s.pointer = in.pointer;
    s.left_held = in.isButtonHeld(.left);
}

/// Numbers the browser tests read: 0 the tile's state (0 loading, 1 loaded, 2 failed), 1 its
/// texture's width, 2 the zoom, 3 and 4 the pointer in the window's pixels, 5 right clicks,
/// 6 left button held, 7 characters typed, 8 visits, 9 the update step in ms, 10 whether
/// 200k quads are drawn.
pub fn probe(s: *const State, i: u32) f64 {
    return switch (i) {
        0 => if (s.loaded) 1 else switch (s.file.state()) {
            .failed => 2,
            else => 0,
        },
        1 => s.tile.w,
        2 => s.zoom,
        3 => s.pointer.sx,
        4 => s.pointer.sy,
        5 => @floatFromInt(s.right_clicks),
        6 => if (s.left_held) 1 else 0,
        7 => @floatFromInt(s.typed),
        8 => @floatFromInt(s.visits),
        9 => s.dt * 1000,
        10 => if (s.stress) 1 else 0,
        else => 0,
    };
}

/// The light at a corner: full at the pointer, none `light_radius` away.
pub fn light(px: f32, py: f32, x: f32, y: f32) Color {
    const l = std.math.clamp(1 - std.math.hypot(x - px, y - py) / light_radius, 0.15, 1);
    return Color.rgb(l, l, l);
}

pub fn draw(s: *const State, _: Assets, r: *Renderer, _: kit.Screen) void {
    const unit: [4][2]f32 = .{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    const cell = cell_size * s.zoom;
    const p = s.pointer;
    for (0..rows) |row| {
        for (0..cols) |col| {
            const x: f32 = @as(f32, @floatFromInt(col)) * cell;
            const y: f32 = @as(f32, @floatFromInt(row)) * cell;
            const xy: [4][2]f32 = .{ .{ x, y }, .{ x + cell, y }, .{ x + cell, y + cell }, .{ x, y + cell } };
            var colors: [4]Color = undefined;
            for (xy, &colors) |c, *out| out.* = light(p.sx, p.sy, c[0], c[1]);
            r.quad(s.tile, unit, xy, colors);
        }
    }

    // Fixed swatches on black: the tile (its top-left quarter half transparent) and a
    // gradient from a colour at each corner.
    r.rect(90, 90, 120, 120, Color.black);
    r.quad(s.tile, unit, .{ .{ 100, 100 }, .{ 200, 100 }, .{ 200, 200 }, .{ 100, 200 } }, @splat(Color.white));
    r.rect(240, 90, 120, 120, Color.black);
    r.quad(.none, unit, .{ .{ 250, 100 }, .{ 350, 100 }, .{ 350, 200 }, .{ 250, 200 } }, .{ Color.red, Color.rgb(0, 1, 0), Color.rgb(0, 0, 1), Color.white });

    if (s.stress) {
        for (0..stress_quads) |i| {
            const x: f32 = @floatFromInt(i % 500);
            const y: f32 = @floatFromInt(i / 500);
            r.quad(s.tile, unit, .{ .{ x, y }, .{ x + 0.5, y }, .{ x + 0.5, y + 0.5 }, .{ x, y + 0.5 } }, @splat(Color.white));
        }
    }
}

const testing = std.testing;

fn tick(s: *State, events: []const kit.Event) void {
    var in: kit.Input = .{ .events = events };
    in.pointer = .{ .x = 30, .y = 40, .sx = 30, .sy = 40 };
    in.buttons = 1;
    var out: Events = .{};
    update(s, &in, 1.0 / @as(f32, tick_hz), &out);
}

test "the tile arrives as a file and becomes a texture, once" {
    var s = State.init(kit.Random.seeded(1));
    tick(&s, &.{});
    try testing.expectEqual(@as(f64, 0), probe(&s, 0));
    var pixels: [tile_size * tile_size * 4]u8 = @splat(7);
    @memcpy(kit.File.reserve(s.file.id, pixels.len).?, &pixels);
    kit.File.hostDone(s.file.id, true);
    tick(&s, &.{});
    try testing.expectEqual(@as(f64, 1), probe(&s, 0));
    try testing.expectEqual(@as(f64, tile_size), probe(&s, 1));
    try testing.expectEqual(kit.File.State.failed, s.file.state()); // released after upload
}

test "the wheel zooms by notches, the pointer and buttons are read, typing is counted" {
    var s = State.init(kit.Random.seeded(1));
    tick(&s, &.{ .{ .wheel = 2 }, .{ .mouse_down = .{ .x = 1, .y = 1, .button = .right } }, .{ .text_input = 'a' }, .{ .text_input = 0xe9 } });
    try testing.expectApproxEqAbs(@as(f64, 1.21), probe(&s, 2), 1e-5);
    try testing.expectEqual(@as(f64, 1), probe(&s, 5));
    try testing.expectEqual(@as(f64, 1), probe(&s, 6));
    try testing.expectEqual(@as(f64, 2), probe(&s, 7));
    try testing.expectEqual(@as(f64, 30), probe(&s, 3));
    tick(&s, &.{.{ .wheel = -100 }});
    try testing.expectEqual(@as(f64, 0.25), probe(&s, 2)); // clamped
    try testing.expectApproxEqAbs(@as(f64, 33.333), probe(&s, 9), 1e-3); // 30 Hz
}

test "each visit is counted in storage" {
    const first = State.init(kit.Random.seeded(1)).visits;
    try testing.expectEqual(first + 1, State.init(kit.Random.seeded(1)).visits);
}

test "the light is full at the pointer and dims to a floor" {
    try testing.expectEqual(@as(f32, 1), light(10, 10, 10, 10).r);
    try testing.expectEqual(@as(f32, 0.15), light(0, 0, 1000, 0).r);
}

test "drawing a frame sends the cells and swatches in one draw" {
    var r: Renderer = .{};
    r.begin(background);
    const s = State.init(kit.Random.seeded(1));
    draw(&s, .load(), &r, .{ .w = 800, .h = 600, .world = .identity, .viewport = .window });
    r.end();
    try testing.expectEqual(@as(usize, 1), r.draws);
}
