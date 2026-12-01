//! The kit every game is built on: the bridge to the browser host, input, randomness,
//! sound, timing, the batching renderer, the viewport, and `App`, which turns a game
//! module into the wasm module's exports.
//!
//! A game module (src/games/*.zig) provides:
//!   title, world_w, world_h, background       what it is and how big its world is
//!   tick_hz (optional, 60)                    ticks a second; update gets dt = 1 / tick_hz
//!   world_mode (optional, .window)            world units are the canvas's CSS pixels (world_w/h unused)
//!   Assets with load()                        its textures and sounds
//!   State with init(Random)                   everything that changes, as plain data
//!   Events with slice()                       what a tick reports (for sound)
//!   start(Assets)                             once, after loading (music)
//!   update(*State, *const Input, dt, *Events) one fixed tick of the rules
//!   playSounds([]const Event, Assets)         the sounds of a tick's events
//!   draw(*const State, Assets, *Renderer, Screen)  the frame, immediate mode
//!   probe(*const State, u32) f64              numbers the browser tests read

const std = @import("std");

pub const bridge = @import("bridge/bridge.zig");
pub const Color = @import("engine/color.zig").Color;
const input = @import("engine/input.zig");
pub const Key = input.Key;
pub const Event = input.Event;
pub const Input = input.Input;
pub const Button = input.Button;
pub const Pointer = input.Pointer;
pub const MouseEvent = input.MouseEvent;
pub const max_events = input.max_events;
/// Where a game allocates what outlives a frame (a file's decoded contents, pixels for
/// `Texture.fromPixels`): `std.heap.wasm_allocator` in the browser (the module's linear
/// memory, grown as needed) and `std.heap.smp_allocator` in the native tests.
pub const allocator = @import("engine/memory.zig").allocator;
const file = @import("engine/file.zig");
pub const File = file.File;
pub const Storage = @import("engine/storage.zig").Storage;
pub const Random = @import("engine/random.zig").Random;
pub const Sound = @import("engine/sound.zig").Sound;
pub const Voice = @import("engine/sound.zig").Voice;
const ticker = @import("engine/ticker.zig");
pub const Ticker = ticker.Ticker;
pub const tick_dt = ticker.tick_dt;
pub const gfx = @import("gfx/renderer.zig");
pub const Renderer = gfx.Renderer;
pub const Texture = gfx.Texture;
pub const Rect = gfx.Rect;
pub const Font = gfx.Font;
pub const Transform = gfx.Transform;
pub const Viewport = @import("gfx/viewport.zig").Viewport;

/// Puts the page in full screen, or takes it out. Call it from the frame that handled the
/// player's click: browsers only allow full screen shortly after a gesture.
pub fn toggleFullscreen() void {
    bridge.cmd("toggleFullscreen", .{});
}

/// Hides the system pointer over the game (or shows it again), for a game that draws its own
/// cursor at `Input.mouse_pos`. Native builds (tests) ignore it.
pub fn setCursorHidden(hidden: bool) void {
    bridge.cmd("cursorHidden", .{@as(i32, @intFromBool(hidden))});
}
const app = @import("app.zig");
pub const App = app.App;
pub const Screen = app.Screen;
pub const panic = app.panic;

/// A fixed-capacity list, for a game's actors: no allocator, copyable, comparable.
pub fn List(comptime T: type, comptime capacity: usize) type {
    return struct {
        const Self = @This();
        items_buf: [capacity]T = undefined,
        len: usize = 0,

        pub fn items(self: anytype) switch (@TypeOf(self)) {
            *Self => []T,
            else => []const T,
        } {
            return self.items_buf[0..self.len];
        }

        pub fn append(self: *Self, v: T) void {
            if (self.len == capacity) return;
            self.items_buf[self.len] = v;
            self.len += 1;
        }

        pub fn full(self: *const Self) bool {
            return self.len == capacity;
        }

        pub fn clear(self: *Self) void {
            self.len = 0;
        }

        /// Removes the item at `i`, keeping the order of the rest.
        pub fn orderedRemove(self: *Self, i: usize) T {
            const v = self.items_buf[i];
            std.mem.copyForwards(T, self.items_buf[i .. self.len - 1], self.items_buf[i + 1 .. self.len]);
            self.len -= 1;
            return v;
        }

        /// Keeps the items `keep` says yes to, in order.
        pub fn retain(self: *Self, ctx: anytype, comptime keep: fn (@TypeOf(ctx), T) bool) void {
            var n: usize = 0;
            for (self.items_buf[0..self.len]) |v| {
                if (keep(ctx, v)) {
                    self.items_buf[n] = v;
                    n += 1;
                }
            }
            self.len = n;
        }
    };
}

test {
    comptime std.debug.assert(bridge.input_words == input.buffer_words);
    _ = bridge;
    _ = input;
    _ = file;
    _ = @import("engine/sound.zig");
    _ = @import("engine/storage.zig");
    _ = ticker;
    _ = gfx;
    _ = @import("gfx/viewport.zig");
}

test "a list appends up to its capacity, removes in order and retains" {
    var l: List(u8, 4) = .{};
    for (0..6) |i| l.append(@intCast(i));
    try std.testing.expectEqualSlices(u8, &.{ 0, 1, 2, 3 }, l.items());
    try std.testing.expectEqual(@as(u8, 1), l.orderedRemove(1));
    try std.testing.expectEqualSlices(u8, &.{ 0, 2, 3 }, l.items());
    l.retain({}, struct {
        fn odd(_: void, v: u8) bool {
            return v % 2 == 1;
        }
    }.odd);
    try std.testing.expectEqualSlices(u8, &.{3}, l.items());
}
