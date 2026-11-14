//! Fixed-step timing: turns the frames' varying lengths into whole ticks of 1/hz s (a
//! game's `tick_hz`, 60 by default).

const std = @import("std");

/// The default tick rate and its step.
pub const default_hz = 60;
pub const tick_dt: f32 = 1.0 / @as(f32, default_hz);
/// At most this many ticks run in one frame; a longer stall is dropped, not caught up.
pub const max_ticks_per_frame = 5;

pub const Ticker = struct {
    acc: f64 = 0,
    ticks: u64 = 0,
    hz: u32 = default_hz,

    /// The seconds one tick is.
    pub fn step(self: Ticker) f32 {
        return 1.0 / @as(f32, @floatFromInt(self.hz));
    }

    /// How many ticks a frame of `dt` seconds holds.
    pub fn advance(self: *Ticker, dt: f32) usize {
        self.acc += @min(@as(f64, dt), 0.25);
        const step_s: f64 = 1.0 / @as(f64, @floatFromInt(self.hz));
        var n: usize = 0;
        while (self.acc >= step_s and n < max_ticks_per_frame) : (n += 1) self.acc -= step_s;
        if (n == max_ticks_per_frame) self.acc = 0;
        self.ticks += n;
        return n;
    }
};

test "frames add up to whole ticks, and a stall runs a few, not all" {
    var t: Ticker = .{};
    try std.testing.expectEqual(@as(usize, 0), t.advance(0.01));
    try std.testing.expectEqual(@as(usize, 1), t.advance(0.01));
    try std.testing.expectEqual(@as(usize, max_ticks_per_frame), t.advance(2));
    try std.testing.expectEqual(@as(usize, 1), t.advance(1.0 / 60.0));
}

test "a tick rate of the game's own" {
    var t: Ticker = .{ .hz = 20 };
    try std.testing.expectEqual(@as(f32, 0.05), t.step());
    try std.testing.expectEqual(@as(usize, 0), t.advance(0.04));
    try std.testing.expectEqual(@as(usize, 1), t.advance(0.02));
    try std.testing.expectEqual(@as(usize, 2), t.advance(0.1));
}
