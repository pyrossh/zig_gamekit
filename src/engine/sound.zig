//! A sound handle of the host; -1 is none, which plays nothing (what a test's assets hold).

const bridge = @import("../bridge/bridge.zig");

pub const Sound = struct {
    id: i32,

    pub const none: Sound = .{ .id = -1 };

    pub fn load(path: []const u8) Sound {
        return .{ .id = bridge.soundLoad(path) };
    }

    /// A sound from the bytes of a WAV, OGG or MP3 file the game holds (fetched with `File`,
    /// or cut out of an archive). The host copies and decodes them in the background, so the
    /// bytes can be freed at once. A `loop` asked for before the decoding is done starts
    /// when it is; a `play` too, unless that is more than a second and a half late (an
    /// effect out of time is worse than none). `none` if the host cannot take it.
    pub fn fromBytes(bytes: []const u8) Sound {
        if (bytes.len == 0) return none;
        return .{ .id = bridge.soundFromBytes(bytes) };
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

    /// Stops a sound made by `fromBytes` and frees its decoded audio, which is large for
    /// music (about 10 MB a minute). The handle is dead afterwards.
    pub fn release(self: Sound) void {
        if (self.id >= 0) bridge.cmd("soundRelease", .{self.id});
    }

    /// The volume of the sound's playing voices (a music track fading).
    pub fn setVolume(self: Sound, volume: f32) void {
        if (self.id >= 0) bridge.cmd("soundSetVolume", .{ self.id, volume });
    }
};

test "a sound from bytes gets a handle, and empty bytes or none play nothing" {
    const std = @import("std");
    try std.testing.expectEqual(Sound.none, Sound.fromBytes(""));
    const a = Sound.fromBytes("RIFF");
    const b = Sound.fromBytes("OggS");
    try std.testing.expect(a.id >= 0 and b.id == a.id + 1);
    bridge.flush();
    Sound.none.play(1);
    try std.testing.expectEqual(@as(usize, 0), bridge.pending().len);
    a.play(0.5);
    a.setVolume(0.25);
    a.release();
    Sound.none.release();
    try std.testing.expectEqual(@as(usize, 32), bridge.pending().len);
    bridge.flush();
}
