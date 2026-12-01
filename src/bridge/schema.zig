//! The bridge schema: every command the game sends the browser host, in one place.
//!
//! In the manner of webcc (github.com/io-eric/webcc), a void call does not cross the
//! wasm/JS boundary. It is written into a command buffer in linear memory as a u32 opcode
//! (its index here) and its arguments, and the host decodes the whole buffer at
//! `flush`, once a frame. Both ends come from this file: the Zig encoder is comptime code
//! over `commands` (src/bridge/bridge.zig), and the JS decoder is generated from it at
//! build time (tools/gen_bridge.zig -> bridge_gen.js). Adding a command is one entry here
//! plus the host method its `js` calls.
//!
//! The commands are GPU-level: the game's renderer (src/gfx/renderer.zig) batches sprites,
//! shapes and text into one vertex/index buffer in wasm memory, and sends `geometry` (where
//! that data is) and one `draw` per run of the same blend mode (up to 8 textures). The host
//! uploads straight from wasm memory, so no vertex is copied through JS.
//!
//! Wire format, little-endian, every field 4-byte aligned:
//!   f32, i32, u32  4 bytes
//!   color          u32 0xRRGGBBAA
//!   str            u32 byte length, the UTF-8 bytes, zero padding to 4
//!
//! Calls that return a value (loading a texture, the font or a sound, the random seed)
//! are plain wasm imports instead; they flush the buffer first so they run in order.

pub const Ty = enum { f32, i32, u32, color, str };

pub const Param = struct { name: []const u8, ty: Ty };

pub const Command = struct {
    name: []const u8,
    params: []const Param,
    /// The JS run for the command: the params by name, the host object as `h`.
    js: []const u8,
};

fn p(name: []const u8, ty: Ty) Param {
    return .{ .name = name, .ty = ty };
}

pub const commands = [_]Command{
    // Graphics.
    .{ .name = "clear", .params = &.{p("c", .color)}, .js = "h.clear(c);" },
    // The frame's vertices (24 bytes each: x, y, u, v f32 in CSS pixels, RGBA u8, texture slot u8 + 3 pad) and u16
    // indices, as byte ranges of wasm memory.
    .{ .name = "geometry", .params = &.{ p("vptr", .u32), p("vbytes", .u32), p("iptr", .u32), p("ibytes", .u32) }, .js = "h.geometry(vptr, vbytes, iptr, ibytes);" },
    // `count` indices from `first` of the last geometry, in a blend mode (0 normal, 1
    // additive), with textures t0..t7 in slots 0..7 (-1 for an unused slot).
    .{
        .name = "draw",
        .params = &.{ p("blend", .u32), p("first", .u32), p("count", .u32), p("t0", .i32), p("t1", .i32), p("t2", .i32), p("t3", .i32), p("t4", .i32), p("t5", .i32), p("t6", .i32), p("t7", .i32) },
        .js = "h.draw(blend, first, count, [t0, t1, t2, t3, t4, t5, t6, t7]);",
    },
    // Frees a texture made by textureFromPixels (its handle may be reused).
    .{ .name = "textureRelease", .params = &.{p("t", .i32)}, .js = "h.textureRelease(t);" },
    // Sound. Volume is 0..1.
    .{ .name = "soundPlay", .params = &.{ p("s", .i32), p("vol", .f32) }, .js = "h.soundPlay(s, vol);" },
    .{ .name = "soundLoop", .params = &.{ p("s", .i32), p("vol", .f32) }, .js = "h.soundLoop(s, vol);" },
    .{ .name = "soundStop", .params = &.{p("s", .i32)}, .js = "h.soundStop(s);" },
    .{ .name = "soundSetVolume", .params = &.{ p("s", .i32), p("vol", .f32) }, .js = "h.soundSetVolume(s, vol);" },
    // Voices: one playing instance of sound `s`, numbered `v` by the game (engine/sound.zig),
    // at a volume and a stereo pan (-1 left .. 1 right). The host forgets a voice when it ends.
    .{ .name = "voicePlay", .params = &.{ p("s", .i32), p("v", .i32), p("vol", .f32), p("pan", .f32) }, .js = "h.voicePlay(s, v, vol, pan);" },
    .{ .name = "voiceSet", .params = &.{ p("v", .i32), p("vol", .f32), p("pan", .f32) }, .js = "h.voiceSet(v, vol, pan);" },
    .{ .name = "voiceStop", .params = &.{p("v", .i32)}, .js = "h.voiceStop(v);" },
    // Stops a sound made by soundFromBytes and frees its decoded audio (the handle is dead).
    .{ .name = "soundRelease", .params = &.{p("s", .i32)}, .js = "h.soundRelease(s);" },
    // Page. The game fills the whole screen, or leaves full screen (the browser's Fullscreen
    // API; it needs a recent click, which a button the player pressed is).
    .{ .name = "toggleFullscreen", .params = &.{}, .js = "h.toggleFullscreen();" },
    // Hides the system pointer over the canvas (CSS `cursor: none`), or shows it again, for a
    // game that draws its own cursor sprite at the pointer.
    .{ .name = "cursorHidden", .params = &.{p("hidden", .i32)}, .js = "h.cursorHidden(hidden);" },
};

/// The opcode of a command, by name; a compile error for a name the schema lacks.
pub fn opcode(comptime name: []const u8) u32 {
    inline for (commands, 0..) |c, i| {
        if (comptime eql(c.name, name)) return i;
    }
    @compileError("bridge schema has no command '" ++ name ++ "'");
}

fn eql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x != y) return false;
    return true;
}
