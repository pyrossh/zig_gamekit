//! Small persistent data (saves, settings) that outlives the page: the browser's
//! localStorage, base64-encoded, one entry per key, apart for each game. The macOS app
//! plays in a WebView, so it is the same there. Browsers cap localStorage at about 5 MB of
//! text per site, so this suits saves, not assets.

const std = @import("std");
const bridge = @import("../bridge/bridge.zig");

pub const Storage = struct {
    /// Stores `bytes` under `key`, replacing what was there. False if the browser refused
    /// (storage off or full).
    pub fn save(key: []const u8, bytes: []const u8) bool {
        return bridge.storageSave(key, bytes);
    }

    /// What `save` stored under `key`, in memory from `gpa` for the caller to free; null
    /// if there is nothing or it cannot be read.
    pub fn load(key: []const u8, gpa: std.mem.Allocator) ?[]u8 {
        const n = bridge.storageSize(key);
        if (n < 0) return null;
        const buf = gpa.alloc(u8, @intCast(n)) catch return null;
        if (!bridge.storageRead(key, buf)) {
            gpa.free(buf);
            return null;
        }
        return buf;
    }
};

test "a saved value loads back, and a missing key is null" {
    const gpa = std.testing.allocator;
    try std.testing.expect(Storage.save("slot1", "hello\x00world"));
    const got = Storage.load("slot1", gpa).?;
    defer gpa.free(got);
    try std.testing.expectEqualSlices(u8, "hello\x00world", got);
    try std.testing.expect(Storage.save("slot1", ""));
    const empty = Storage.load("slot1", gpa).?;
    try std.testing.expectEqual(@as(usize, 0), empty.len);
    gpa.free(empty);
    try std.testing.expect(Storage.load("nothing here", gpa) == null);
}
