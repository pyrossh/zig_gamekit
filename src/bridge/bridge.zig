//! The game's end of the bridge to the browser host: the command buffer the schema's
//! commands are written into (`cmd`), the few direct imports that return a value, and the
//! input buffer the host fills before each frame.
//!
//! Off wasm (the native tests) the imports are stubs: commands still encode into the
//! buffer, so a test can read what a frame sent, and `flush` just empties it.

const std = @import("std");
const builtin = @import("builtin");
/// The commands, for tests that read what a frame sent (`schema.opcode`).
pub const schema = @import("schema.zig");
const Color = @import("../engine/color.zig").Color;

pub const is_wasm = builtin.cpu.arch.isWasm();

/// The text atlas the host draws once at start: printable ASCII (32..126) in a grid of
/// `cols` cells of `cell_w` by `cell_h` pixels, each glyph at its cell's top-left, drawn
/// `px` high; `advance` is each glyph's width in pixels at `px`.
pub const FontInfo = extern struct {
    px: f32,
    cell_w: f32,
    cell_h: f32,
    cols: f32,
    atlas_w: f32,
    atlas_h: f32,
    advance: [95]f32,
};

const host = if (is_wasm) struct {
    extern "env" fn flush(ptr: [*]const u8, len: u32) void;
    extern "env" fn textureLoad(ptr: [*]const u8, len: u32, size: *[2]u32) i32;
    extern "env" fn textureFromPixels(ptr: [*]const u8, w: u32, h: u32, linear: u32) i32;
    extern "env" fn fontLoad(info: *FontInfo) i32;
    extern "env" fn soundLoad(ptr: [*]const u8, len: u32) i32;
    extern "env" fn soundFromBytes(ptr: [*]const u8, len: u32) i32;
    extern "env" fn fileFetch(id: u32, ptr: [*]const u8, len: u32, cached: u32) void;
    extern "env" fn storageSave(kptr: [*]const u8, klen: u32, vptr: [*]const u8, vlen: u32) u32;
    extern "env" fn storageSize(kptr: [*]const u8, klen: u32) i32;
    extern "env" fn storageRead(kptr: [*]const u8, klen: u32, dst: [*]u8) u32;
    extern "env" fn randomSeed() u32;
    extern "env" fn log(ptr: [*]const u8, len: u32) void;
} else struct {
    fn flush(_: [*]const u8, _: u32) void {}
    fn textureLoad(_: [*]const u8, _: u32, size: *[2]u32) i32 {
        size.* = .{ 64, 48 };
        return -1;
    }
    var pixel_textures: i32 = 0;
    /// Handles from 1 up, as the host's: nothing is kept.
    fn textureFromPixels(_: [*]const u8, _: u32, _: u32, _: u32) i32 {
        pixel_textures += 1;
        return pixel_textures;
    }
    /// A stand-in font for the tests: 10 px cells, every glyph 6 px wide at 10 px.
    fn fontLoad(info: *FontInfo) i32 {
        info.* = .{ .px = 10, .cell_w = 10, .cell_h = 10, .cols = 16, .atlas_w = 160, .atlas_h = 60, .advance = @splat(6) };
        return -1;
    }
    fn soundLoad(_: [*]const u8, _: u32) i32 {
        return -1;
    }
    var byte_sounds: i32 = 0;
    /// Handles from 0 up, as the host's: nothing is kept.
    fn soundFromBytes(_: [*]const u8, _: u32) i32 {
        byte_sounds += 1;
        return byte_sounds - 1;
    }
    /// A fetch that never completes: tests drive `File.hostAlloc` and `hostDone` themselves.
    fn fileFetch(_: u32, _: [*]const u8, _: u32, _: u32) void {}
    /// An in-memory store for the tests.
    var store: std.StringHashMapUnmanaged([]u8) = .empty;
    fn storageSave(kptr: [*]const u8, klen: u32, vptr: [*]const u8, vlen: u32) u32 {
        const gpa = std.heap.smp_allocator;
        const value = gpa.dupe(u8, vptr[0..vlen]) catch return 0;
        const entry = store.getOrPut(gpa, kptr[0..klen]) catch return 0;
        if (entry.found_existing) {
            gpa.free(entry.value_ptr.*);
        } else {
            entry.key_ptr.* = gpa.dupe(u8, kptr[0..klen]) catch return 0;
        }
        entry.value_ptr.* = value;
        return 1;
    }
    fn storageSize(kptr: [*]const u8, klen: u32) i32 {
        return if (store.get(kptr[0..klen])) |v| @intCast(v.len) else -1;
    }
    fn storageRead(kptr: [*]const u8, klen: u32, dst: [*]u8) u32 {
        const v = store.get(kptr[0..klen]) orelse return 0;
        @memcpy(dst[0..v.len], v);
        return 1;
    }
    fn randomSeed() u32 {
        return 7;
    }
    fn log(_: [*]const u8, _: u32) void {}
};

// --- the command buffer ---------------------------------------------------------------

pub const capacity = 64 * 1024;
var buf: [capacity]u8 align(4) = undefined;
var len: usize = 0;

/// Sends the buffered commands to the host, which runs them in order.
pub fn flush() void {
    if (len > 0) host.flush(&buf, @intCast(len));
    len = 0;
}

/// What is buffered and not yet flushed (for tests).
pub fn pending() []const u8 {
    return buf[0..len];
}

fn pad4(n: usize) usize {
    return (n + 3) & ~@as(usize, 3);
}

fn put(v: u32) void {
    std.mem.writeInt(u32, buf[len..][0..4], v, .little);
    len += 4;
}

/// Buffers the schema command `name` with `args`, a tuple in the order of its params.
/// The params' count and types are checked at compile time.
pub fn cmd(comptime name: []const u8, args: anytype) void {
    const op = comptime schema.opcode(name);
    const params = schema.commands[op].params;
    const fields = @typeInfo(@TypeOf(args)).@"struct".field_names;
    if (fields.len != params.len) @compileError(std.fmt.comptimePrint("bridge command '{s}' takes {d} args, got {d}", .{ name, params.len, fields.len }));

    // A string longer than the buffer is cut short; every other command fits.
    var size: usize = 4;
    inline for (params, 0..) |pm, i| {
        size += switch (pm.ty) {
            .str => 4 + pad4(@min(args[i].len, capacity / 2)),
            else => 4,
        };
    }
    if (len + size > capacity) flush();

    put(op);
    inline for (params, 0..) |pm, i| {
        const a = args[i];
        switch (pm.ty) {
            .f32 => put(@bitCast(@as(f32, a))),
            .i32 => put(@bitCast(@as(i32, a))),
            .u32 => put(@as(u32, a)),
            .color => put(@as(Color, a).pack()),
            .str => {
                const s: []const u8 = a;
                const n = @min(s.len, capacity / 2);
                put(@intCast(n));
                @memcpy(buf[len..][0..n], s[0..n]);
                @memset(buf[len + n .. len + pad4(n)], 0);
                len += pad4(n);
            },
        }
    }
}

// --- direct imports -------------------------------------------------------------------

/// A texture handle for an image of the asset root (-1 if it is missing), and its size.
pub fn textureLoad(path: []const u8, size: *[2]u32) i32 {
    flush();
    return host.textureLoad(path.ptr, @intCast(path.len), size);
}

/// A texture handle for `w` by `h` straight-alpha RGBA8 pixels at `rgba` (copied to the GPU
/// before this returns); `linear` filters smoothly, else nearest. -1 if the host cannot.
pub fn textureFromPixels(rgba: []const u8, w: u32, h: u32, linear: bool) i32 {
    flush();
    return host.textureFromPixels(rgba.ptr, w, h, @intFromBool(linear));
}

/// The host's text atlas: its texture handle, and its layout in `info`.
pub fn fontLoad(info: *FontInfo) i32 {
    flush();
    return host.fontLoad(info);
}

/// A sound handle for a WAV or OGG of the asset root; -1 if it is missing.
pub fn soundLoad(path: []const u8) i32 {
    flush();
    return host.soundLoad(path.ptr, @intCast(path.len));
}

/// A sound handle for the WAV, OGG or MP3 file in `bytes`, which the host copies and decodes
/// in the background (silent until then); -1 if it cannot.
pub fn soundFromBytes(bytes: []const u8) i32 {
    flush();
    return host.soundFromBytes(bytes.ptr, @intCast(bytes.len));
}

/// Asks the host to `fetch` `path` (relative to the page) for file `id` (engine/file.zig);
/// `cached`: from the browser's Cache Storage when it is there, and kept there.
pub fn fileFetch(id: u32, path: []const u8, cached: bool) void {
    flush();
    host.fileFetch(id, path.ptr, @intCast(path.len), @intFromBool(cached));
}

/// Stores `value` under `key` in the host's persistent storage; false if it refused.
pub fn storageSave(key: []const u8, value: []const u8) bool {
    return host.storageSave(key.ptr, @intCast(key.len), value.ptr, @intCast(value.len)) != 0;
}

/// The size of the value stored under `key`, -1 if there is none.
pub fn storageSize(key: []const u8) i32 {
    return host.storageSize(key.ptr, @intCast(key.len));
}

/// Copies the value under `key` into `dst` (`storageSize` long); false if it is gone.
pub fn storageRead(key: []const u8, dst: []u8) bool {
    return host.storageRead(key.ptr, @intCast(key.len), dst.ptr) != 0;
}

/// A seed from the host's randomness, for the game's `Random`.
pub fn randomSeed() u32 {
    return host.randomSeed();
}

pub fn log(msg: []const u8) void {
    flush();
    host.log(msg.ptr, @intCast(msg.len));
}

// --- input ----------------------------------------------------------------------------

/// The buffer the host writes a frame's input into before it calls `frame`, as u32 words
/// (the layout is `decode` of engine/input.zig). `input_words` is its length.
pub const input_words = 6 + 32 + 4 * 128;
pub var input_buf: [input_words]u32 = @splat(0);

test "a command is its opcode then its args, each 4 bytes" {
    len = 0;
    cmd("soundStop", .{@as(i32, 3)});
    cmd("soundPlay", .{ @as(i32, 2), @as(f32, 0.5) });
    const b = pending();
    try std.testing.expectEqual(@as(usize, 8 + 12), b.len);
    try std.testing.expectEqual(schema.opcode("soundStop"), std.mem.readInt(u32, b[0..4], .little));
    try std.testing.expectEqual(@as(u32, 3), std.mem.readInt(u32, b[4..8], .little));
    try std.testing.expectEqual(schema.opcode("soundPlay"), std.mem.readInt(u32, b[8..12], .little));
    try std.testing.expectEqual(@as(i32, 2), std.mem.readInt(i32, b[12..16], .little));
    try std.testing.expectEqual(@as(f32, 0.5), @as(f32, @bitCast(std.mem.readInt(u32, b[16..20], .little))));
    flush();
    try std.testing.expectEqual(@as(usize, 0), pending().len);
}

test "a full buffer flushes before the command that would not fit" {
    len = 0;
    var i: usize = 0;
    while (i < capacity / 12 + 10) : (i += 1) cmd("soundPlay", .{ @as(i32, 0), @as(f32, 1) });
    try std.testing.expect(pending().len < capacity);
    try std.testing.expect(pending().len % 12 == 0);
    flush();
}
