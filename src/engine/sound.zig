//! A sound handle of the host; -1 is none, which plays nothing (what a test's assets hold).

const std = @import("std");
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

    /// Plays the sound once as its own `Voice`, at `volume` (0..1) and stereo `pan` (-1 left,
    /// 0 centre, 1 right), and returns its handle, so the game can move it (a sound in the
    /// world as the camera pans) while it plays. `Voice.none` for `Sound.none`. The voice is
    /// one of the sound's: `stop`, `setVolume` and `release` of the sound reach it too.
    pub fn playVoice(self: Sound, volume: f32, pan: f32) Voice {
        if (self.id < 0) return .none;
        const v: Voice = .{ .id = next_voice };
        next_voice = if (next_voice == std.math.maxInt(i32)) 0 else next_voice + 1;
        bridge.cmd("voicePlay", .{ self.id, v.id, volume, clampPan(pan) });
        return v;
    }
};

/// The next voice handle. The game numbers its voices, so playing one sends a command and
/// waits for no answer.
var next_voice: i32 = 0;

fn clampPan(pan: f32) f32 {
    return if (pan != pan) 0 else @max(-1, @min(1, pan));
}

/// One playing instance of a `Sound` (from `Sound.playVoice`). The host frees it when it
/// ends; `set` and `stop` on a voice that has ended do nothing, so a game may keep the
/// handle past the sound's end.
pub const Voice = struct {
    id: i32,

    pub const none: Voice = .{ .id = -1 };

    /// Its volume (0..1) and stereo pan (-1..1, clamped), from now on.
    pub fn set(self: Voice, volume: f32, pan: f32) void {
        if (self.id >= 0) bridge.cmd("voiceSet", .{ self.id, volume, clampPan(pan) });
    }

    pub fn stop(self: Voice) void {
        if (self.id >= 0) bridge.cmd("voiceStop", .{self.id});
    }
};

test "a sound from bytes gets a handle, and empty bytes or none play nothing" {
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

fn word(b: []const u8, i: usize) u32 {
    return std.mem.readInt(u32, b[i * 4 ..][0..4], .little);
}

fn float(b: []const u8, i: usize) f32 {
    return @bitCast(word(b, i));
}

test "a voice is numbered by the game and played, moved and stopped by its handle" {
    const schema = @import("../bridge/schema.zig");
    bridge.flush();
    const s: Sound = .{ .id = 3 };
    const a = s.playVoice(0.5, -0.25);
    const b = s.playVoice(1, 7);
    try std.testing.expectEqual(a.id + 1, b.id);
    a.set(0.125, 0.5);
    b.stop();
    const p = bridge.pending();
    // voicePlay(s, v, vol, pan), voicePlay, voiceSet(v, vol, pan), voiceStop(v).
    try std.testing.expectEqual(@as(usize, 4 * (5 + 5 + 4 + 2)), p.len);
    try std.testing.expectEqual(schema.opcode("voicePlay"), word(p, 0));
    try std.testing.expectEqual(@as(u32, 3), word(p, 1));
    try std.testing.expectEqual(@as(u32, @intCast(a.id)), word(p, 2));
    try std.testing.expectEqual(@as(f32, 0.5), float(p, 3));
    try std.testing.expectEqual(@as(f32, -0.25), float(p, 4));
    // A pan past the edge is clamped.
    try std.testing.expectEqual(@as(f32, 1), float(p, 9));
    try std.testing.expectEqual(schema.opcode("voiceSet"), word(p, 10));
    try std.testing.expectEqual(@as(u32, @intCast(a.id)), word(p, 11));
    try std.testing.expectEqual(@as(f32, 0.125), float(p, 12));
    try std.testing.expectEqual(@as(f32, 0.5), float(p, 13));
    try std.testing.expectEqual(schema.opcode("voiceStop"), word(p, 14));
    try std.testing.expectEqual(@as(u32, @intCast(b.id)), word(p, 15));
    bridge.flush();
}

test "the voice of no sound is none, and none sends nothing" {
    bridge.flush();
    const v = Sound.none.playVoice(1, 0);
    try std.testing.expectEqual(Voice.none, v);
    v.set(1, 0);
    v.stop();
    try std.testing.expectEqual(@as(usize, 0), bridge.pending().len);
}
