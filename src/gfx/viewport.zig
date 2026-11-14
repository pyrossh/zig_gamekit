//! Fits a world `w` by `h` into a screen: as large as it goes with its aspect kept,
//! centred, the rest letterboxed.

const std = @import("std");
const Transform = @import("renderer.zig").Transform;

pub const Viewport = struct {
    /// The world point at the screen's top-left, and pixels per world unit.
    x: f32,
    y: f32,
    s: f32,

    /// The window itself: world units are the canvas's CSS pixels (a game's `world_mode = .window`).
    pub const window: Viewport = .{ .x = 0, .y = 0, .s = 1 };

    pub fn fit(w: f32, h: f32, screen_w: f32, screen_h: f32) Viewport {
        const s = @min(screen_w / w, screen_h / h);
        return .{ .s = s, .x = -(screen_w / s - w) / 2, .y = -(screen_h / s - h) / 2 };
    }

    pub fn toWorld(self: Viewport, px: f32, py: f32) [2]f32 {
        return .{ px / self.s + self.x, py / self.s + self.y };
    }

    /// World coordinates to screen pixels: the renderer's camera.
    pub fn transform(self: Viewport) Transform {
        return Transform.scaleTranslate(self.s, -self.x * self.s, -self.y * self.s);
    }
};

test "the world is fitted into the screen, centred" {
    const v = Viewport.fit(800, 600, 1600, 600);
    const c = v.toWorld(800, 300);
    try std.testing.expectApproxEqAbs(@as(f32, 400), c[0], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, 300), c[1], 0.01);
    try std.testing.expectApproxEqAbs(@as(f32, -400), v.toWorld(0, 0)[0], 0.01);
    const tall = Viewport.fit(800, 600, 400, 600);
    try std.testing.expectApproxEqAbs(@as(f32, -300), tall.toWorld(0, 0)[1], 0.01);
    const p = tall.transform().apply(0, 0);
    try std.testing.expectApproxEqAbs(@as(f32, 150), p[1], 0.01);
}

test "the window viewport is the identity" {
    try std.testing.expectEqual([2]f32{ 30, 40 }, Viewport.window.toWorld(30, 40));
    try std.testing.expectEqual([2]f32{ 30, 40 }, Viewport.window.transform().apply(30, 40));
}
