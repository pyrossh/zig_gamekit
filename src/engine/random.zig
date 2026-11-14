//! A seeded random stream (splitmix64): the same seed gives the same game.

pub const Random = struct {
    state: u64,

    pub fn seeded(seed: u64) Random {
        return .{ .state = seed };
    }

    pub fn next(self: *Random) u64 {
        self.state +%= 0x9E3779B97F4A7C15;
        var z = self.state;
        z = (z ^ (z >> 30)) *% 0xBF58476D1CE4E5B9;
        z = (z ^ (z >> 27)) *% 0x94D049BB133111EB;
        return z ^ (z >> 31);
    }

    /// A float in [0, 1).
    pub fn float(self: *Random) f32 {
        return @as(f32, @floatFromInt(self.next() >> 40)) / @as(f32, 1 << 24);
    }
};
