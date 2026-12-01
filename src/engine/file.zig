//! Binary files fetched from the page's server, asynchronously: `File.fetch` returns at
//! once, the host `fetch`es the URL, and when the bytes arrive it asks the kit for memory
//! (`hostAlloc`, so the bytes live in the wasm's own heap), copies them in and says it is
//! done (`hostDone`). A game polls `state` each frame.
//!
//! A path is relative to the page: "assets/data/map.bin" for `data/map.bin` of a game's
//! `asset_dirs` (see `addGames`).

const std = @import("std");
const bridge = @import("../bridge/bridge.zig");
const memory = @import("memory.zig");

const Slot = struct {
    state: File.State = .loading,
    bytes: []align(16) u8 = &.{},
    /// In use by a File handle (a released file whose fetch is still on its way is not).
    held: bool = false,
    /// Released while loading: the slot is freed when the host reports it is done.
    orphan: bool = false,
    /// Bytes arrived so far and the size the server announced (0 when it gave none).
    received: u32 = 0,
    expected: u32 = 0,
};

var slots: std.ArrayList(Slot) = .empty;
var free_ids: std.ArrayList(u32) = .empty;

pub const File = struct {
    id: u32,

    pub const State = enum { loading, ready, failed };

    /// How much of a file has arrived, for a download bar: `total` is the size the server
    /// announced (Content-Length, the bytes on the wire), 0 when unknown. Once the file is
    /// ready both are its length.
    pub const Progress = struct {
        received: u32 = 0,
        total: u32 = 0,
    };

    /// Starts fetching `path` (relative to the page) and returns its handle at once.
    pub fn fetch(path: []const u8) File {
        return start(path, false);
    }

    /// `fetch`, kept in the browser's Cache Storage: a later visit reads it from there
    /// instead of the network. The URL is the key, so give a file that changes a version in
    /// it (`"assets/all.pack?v=3f2a"`); fetching it drops the copies of the same path under
    /// other versions. Where there is no Cache Storage it is a plain `fetch`.
    pub fn fetchCached(url: []const u8) File {
        return start(url, true);
    }

    fn start(path: []const u8, cached: bool) File {
        const gpa = memory.allocator;
        const id: u32 = free_ids.pop() orelse blk: {
            slots.append(gpa, .{}) catch @panic("out of memory");
            break :blk @intCast(slots.items.len - 1);
        };
        slots.items[id] = .{ .held = true };
        bridge.fileFetch(id, path, cached);
        return .{ .id = id };
    }

    fn slot(self: File) ?*Slot {
        if (self.id >= slots.items.len) return null;
        const s = &slots.items[self.id];
        return if (s.held) s else null;
    }

    /// Whether the bytes are still on their way, arrived, or could not be fetched (a
    /// missing file, a network error, no memory). A released file is `failed`.
    pub fn state(self: File) State {
        return (self.slot() orelse return .failed).state;
    }

    /// The file's contents, once `state` is `.ready` (else empty). The kit owns the
    /// memory, 16-byte aligned, until `release`.
    pub fn bytes(self: File) []const u8 {
        const s = self.slot() orelse return &.{};
        return if (s.state == .ready) s.bytes else &.{};
    }

    /// How much has arrived (zero for a released or failed file).
    pub fn progress(self: File) Progress {
        const s = self.slot() orelse return .{};
        return switch (s.state) {
            .loading => .{ .received = s.received, .total = s.expected },
            .ready => .{ .received = @intCast(s.bytes.len), .total = @intCast(s.bytes.len) },
            .failed => .{},
        };
    }

    /// Frees the file's memory; the handle is dead afterwards. Fine while loading.
    pub fn release(self: File) void {
        const s = self.slot() orelse return;
        s.held = false;
        memory.allocator.free(s.bytes);
        s.bytes = &.{};
        if (s.state == .loading) {
            s.orphan = true;
        } else {
            free_ids.append(memory.allocator, self.id) catch {};
        }
    }

    /// Called by the host with the size of file `id` once it has arrived: room for the
    /// bytes to be copied into, or null if there is no memory (or nobody wants the file).
    pub fn reserve(id: u32, len: u32) ?[]u8 {
        if (id >= slots.items.len) return null;
        const s = &slots.items[id];
        if (!s.held or s.state != .loading) return null;
        const buf = memory.allocator.alignedAlloc(u8, .@"16", @max(len, 1)) catch return null;
        s.bytes = buf[0..len];
        return s.bytes;
    }

    /// `reserve` for the host: the address of the room, 0 for none.
    pub fn hostAlloc(id: u32, len: u32) u32 {
        const room = reserve(id, len) orelse return 0;
        return @truncate(@intFromPtr(room.ptr));
    }

    /// Called by the host as file `id` streams in: `received` bytes so far of `total`
    /// (0 when the server did not say).
    pub fn hostProgress(id: u32, received: u32, total: u32) void {
        if (id >= slots.items.len) return;
        const s = &slots.items[id];
        if (!s.held or s.state != .loading) return;
        s.received = received;
        s.expected = total;
    }

    /// Called by the host after copying (`ok`) or failing to fetch file `id`.
    pub fn hostDone(id: u32, ok: bool) void {
        if (id >= slots.items.len) return;
        const s = &slots.items[id];
        if (s.orphan) {
            s.orphan = false;
            free_ids.append(memory.allocator, id) catch {};
            return;
        }
        if (!s.held) return;
        if (!ok) {
            memory.allocator.free(s.bytes);
            s.bytes = &.{};
        }
        s.state = if (ok) .ready else .failed;
    }
};

test "a fetch is loading until the host has copied the bytes in" {
    const f = File.fetch("assets/data/a.bin");
    try std.testing.expectEqual(File.State.loading, f.state());
    try std.testing.expectEqual(@as(usize, 0), f.bytes().len);
    File.reserve(f.id, 3).?[0..3].* = .{ 1, 2, 3 };
    File.hostDone(f.id, true);
    try std.testing.expectEqual(File.State.ready, f.state());
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, f.bytes());
    try std.testing.expect(@intFromPtr(f.bytes().ptr) % 16 == 0);
    f.release();
    try std.testing.expectEqual(File.State.failed, f.state());
    try std.testing.expectEqual(@as(usize, 0), f.bytes().len);
}

test "progress follows the host until the file is ready" {
    const f = File.fetch("assets/data/big.bin");
    defer f.release();
    try std.testing.expectEqual(File.Progress{}, f.progress());
    File.hostProgress(f.id, 100, 400);
    try std.testing.expectEqual(File.Progress{ .received = 100, .total = 400 }, f.progress());
    File.reserve(f.id, 5).?[0..5].* = .{ 1, 2, 3, 4, 5 };
    File.hostDone(f.id, true);
    // Ready: the length of the bytes, whatever the wire said.
    try std.testing.expectEqual(File.Progress{ .received = 5, .total = 5 }, f.progress());
}

test "a failed fetch is failed, and a released slot is reused" {
    const f = File.fetch("assets/missing.bin");
    File.hostDone(f.id, false);
    try std.testing.expectEqual(File.State.failed, f.state());
    f.release();
    const g = File.fetch("assets/b.bin");
    try std.testing.expectEqual(f.id, g.id);
    try std.testing.expectEqual(File.State.loading, g.state());
    g.release(); // while loading: the slot stays taken until the host reports
    try std.testing.expect(File.reserve(g.id, 4) == null);
    File.hostDone(g.id, false);
    try std.testing.expectEqual(g.id, File.fetch("assets/c.bin").id);
}
