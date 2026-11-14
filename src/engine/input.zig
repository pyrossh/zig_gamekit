//! Keys, presses and a tick's input: the keys held through the tick and the events since
//! the last one. Keys are numbered as GLFW's; a press is in world coordinates by the time
//! a game sees it (the app maps it through the viewport).

const std = @import("std");

pub const Key = struct {
    pub const space = 32;
    pub const a = 65;
    pub const d = 68;
    pub const r = 82;
    pub const s = 83;
    pub const w = 87;
    pub const z = 90;
    pub const escape = 256;
    pub const enter = 257;
    pub const backspace = 259;
    pub const right = 262;
    pub const left = 263;
    pub const down = 264;
    pub const up = 265;
};

pub const Event = union(enum) {
    key_down: u16,
    key_up: u16,
    /// A mouse button or touch going down at (x, y).
    pointer_down: [2]f32,
};

pub const max_held = 32;
pub const max_events = 64;

pub const Input = struct {
    held_keys: [max_held]u16 = undefined,
    held_len: usize = 0,
    events: []const Event = &.{},

    pub fn isHeld(self: *const Input, key: u16) bool {
        for (self.held_keys[0..self.held_len]) |k| if (k == key) return true;
        return false;
    }

    /// -1 while only `neg` is held, 1 while only `pos` is, else 0.
    pub fn axis(self: *const Input, neg: u16, pos: u16) f32 {
        const n: f32 = if (self.isHeld(neg)) 1 else 0;
        const p: f32 = if (self.isHeld(pos)) 1 else 0;
        return p - n;
    }

    /// Whether `key` went down since the last tick.
    pub fn pressed(self: *const Input, key: u16) bool {
        for (self.events) |ev| switch (ev) {
            .key_down => |k| if (k == key) return true,
            else => {},
        };
        return false;
    }

    pub fn hold(self: *Input, key: u16) void {
        if (self.isHeld(key) or self.held_len == max_held) return;
        self.held_keys[self.held_len] = key;
        self.held_len += 1;
    }

    pub fn release(self: *Input, key: u16) void {
        for (self.held_keys[0..self.held_len], 0..) |k, i| {
            if (k == key) {
                self.held_keys[i] = self.held_keys[self.held_len - 1];
                self.held_len -= 1;
                return;
            }
        }
    }

    /// Input with the keys `keys` held and no events.
    pub fn holding(keys: []const u16) Input {
        var in: Input = .{};
        for (keys) |k| in.hold(k);
        return in;
    }
};

test "an axis cancels when both ways are held" {
    const in = Input.holding(&.{ Key.left, Key.right, Key.up });
    try std.testing.expectEqual(@as(f32, 0), in.axis(Key.left, Key.right));
    try std.testing.expectEqual(@as(f32, -1), in.axis(Key.up, Key.down));
}

test "a key pressed is a key down among the events" {
    const evs = [_]Event{ .{ .key_up = Key.r }, .{ .key_down = Key.enter } };
    const in: Input = .{ .events = &evs };
    try std.testing.expect(in.pressed(Key.enter));
    try std.testing.expect(!in.pressed(Key.r));
}
