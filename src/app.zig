//! Turns a game module into the wasm module's exports. A game's root file is:
//!
//!   const A = @import("gamekit").App(@import("game"));
//!   pub const panic = @import("gamekit").panic;
//!   export fn init() void { A.init(); }
//!   ...
//!
//! (src/main_wasm.zig, built once per game.) Each frame: read the input the host wrote,
//! run the frame's fixed ticks (the game's `tick_hz`, 60 by default) (key and press events go to the first, presses mapped into
//! world coordinates), play their sounds, and draw through the viewport.

const std = @import("std");
const bridge = @import("bridge/bridge.zig");
const input = @import("engine/input.zig");
const Random = @import("engine/random.zig").Random;
const ticker = @import("engine/ticker.zig");
const gfx = @import("gfx/renderer.zig");
const Viewport = @import("gfx/viewport.zig").Viewport;

/// What a game draws on: the canvas's size in CSS pixels and the world's camera. The
/// renderer starts each frame with `world` as its transform; a game sets `.identity` to
/// draw in window pixels (a HUD).
pub const Screen = struct {
    w: f32,
    h: f32,
    world: gfx.Transform,
    viewport: Viewport,
};

pub const panic = std.debug.FullPanic(onPanic);

fn onPanic(msg: []const u8, _: ?usize) noreturn {
    bridge.log(msg);
    @trap();
}

/// Event kinds in the input buffer.
pub const ev_key_down = 1;
pub const ev_key_up = 2;
pub const ev_pointer_down = 3;

pub fn App(comptime G: type) type {
    return struct {
        /// The game's `tick_hz`, 60 if it has none.
        const tick_hz: u32 = if (@hasDecl(G, "tick_hz")) G.tick_hz else ticker.default_hz;
        /// Whether the game's `world_mode` is `.window`: world units are the canvas's CSS
        /// pixels, there is no letterbox, and `world_w` and `world_h` are not needed.
        const window_world = @hasDecl(G, "world_mode") and G.world_mode == .window;

        var state: G.State = undefined;
        var assets: G.Assets = undefined;
        var renderer: gfx.Renderer = undefined;
        var clock: ticker.Ticker = .{ .hz = tick_hz };
        var viewport: Viewport = fitWorld(0, 0);

        fn fitWorld(w: f32, h: f32) Viewport {
            if (window_world) return Viewport.window;
            return Viewport.fit(G.world_w, G.world_h, if (w > 0) w else G.world_w, if (h > 0) h else G.world_h);
        }
        var pending: [input.max_events]input.Event = undefined;
        var pending_len: usize = 0;

        pub fn init() void {
            renderer.initInPlace();
            renderer.font = gfx.Font.load();
            assets = G.Assets.load();
            G.start(assets);
            state = G.State.init(Random.seeded(bridge.randomSeed()));
            bridge.flush();
        }

        pub fn inputBuffer() [*]u32 {
            return &bridge.input_buf;
        }

        /// The held keys and new events the host wrote:
        ///   [held count, held keys..., event count, (kind, a, b) per event]
        /// a and b being the key (and 0), or a press's x and y in CSS pixels as f32 bits.
        fn readInput() input.Input {
            const words = &bridge.input_buf;
            var held: input.Input = .{};
            var i: usize = 1;
            for (0..@min(words[0], input.max_held)) |_| {
                held.hold(@truncate(words[i]));
                i += 1;
            }
            const n = @min(words[i], (bridge.input_words - i - 1) / 3);
            i += 1;
            for (0..n) |_| {
                const kind = words[i];
                const a = words[i + 1];
                const b = words[i + 2];
                i += 3;
                if (pending_len == pending.len) continue;
                pending[pending_len] = switch (kind) {
                    ev_key_down => .{ .key_down = @truncate(a) },
                    ev_key_up => .{ .key_up = @truncate(a) },
                    ev_pointer_down => .{ .pointer_down = viewport.toWorld(@bitCast(a), @bitCast(b)) },
                    else => continue,
                };
                pending_len += 1;
            }
            return held;
        }

        pub fn frame(dt: f32, w: f32, h: f32) void {
            viewport = fitWorld(w, h);
            var in = readInput();
            for (0..clock.advance(dt)) |_| {
                in.events = pending[0..pending_len];
                var events: G.Events = .{};
                G.update(&state, &in, clock.step(), &events);
                G.playSounds(events.slice(), assets);
                pending_len = 0;
            }

            renderer.begin(G.background);
            const world = viewport.transform();
            renderer.transform = world;
            G.draw(&state, assets, &renderer, .{ .w = w, .h = h, .world = world, .viewport = viewport });
            renderer.end();
        }

        /// A number for the browser tests: the game's, or the camera's (1000 scale,
        /// 1001/1002 the world point at the canvas's top-left, 1003 draw calls last frame).
        pub fn probe(i: u32) f64 {
            return switch (i) {
                1000 => viewport.s,
                1001 => viewport.x,
                1002 => viewport.y,
                1003 => @floatFromInt(renderer.draws),
                else => G.probe(&state, i),
            };
        }
    };
}
