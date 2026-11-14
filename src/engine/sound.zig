//! A sound handle of the host; -1 is none, which plays nothing (what a test's assets hold).

const bridge = @import("../bridge/bridge.zig");

pub const Sound = struct {
    id: i32,

    pub const none: Sound = .{ .id = -1 };

    pub fn load(path: []const u8) Sound {
        return .{ .id = bridge.soundLoad(path) };
    }

    pub fn play(self: Sound, volume: f32) void {
        if (self.id >= 0) bridge.cmd("soundPlay", .{ self.id, volume });
    }

    pub fn loop(self: Sound, volume: f32) void {
        if (self.id >= 0) bridge.cmd("soundLoop", .{ self.id, volume });
    }

    pub fn stop(self: Sound) void {
        if (self.id >= 0) bridge.cmd("soundStop", .{self.id});
    }
};
