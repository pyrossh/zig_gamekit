//! Fixed-step timing: turns the frames' varying lengths into whole 1/60 s ticks.

const std = @import("std");

pub const tick_dt: f32 = 1.0 / 60.0;
/// At most this many ticks run in one frame; a longer stall is dropped, not caught up.
pub const max_ticks_per_frame = 5;

pub const Ticker = struct {
    acc: f64 = 0,
    ticks: u64 = 0,

    /// How many ticks a frame of `dt` seconds holds.
    pub fn advance(self: *Ticker, dt: f32) usize {
        self.acc += @min(@as(f64, dt), 0.25);
        var n: usize = 0;
        while (self.acc >= tick_dt and n < max_ticks_per_frame) : (n += 1) self.acc -= tick_dt;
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
