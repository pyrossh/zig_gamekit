//! An immediate-mode 2D renderer that batches in wasm memory.
//!
//! Each draw call (`rect`, `circle`, `sprite`, `text`) appends vertices and u16 indices to
//! static buffers, through the current `transform` (the camera). A run of draws with the
//! same blend mode is one batch, whatever its textures, up to `max_batch_textures` of them
//! (each vertex carries its texture's slot, as PixiJS batches). At `end` the renderer sends the host where
//! the buffers are (`geometry`) and one `draw` per batch, so per-sprite work stays in
//! wasm and the host makes one buffer upload and a few GL draw calls a frame. If the
//! buffers fill up mid-frame, what is there is sent and they start over.
//!
//! Untextured shapes sample the host's 1x1 white texture (handle 0). Text samples the
//! host's glyph atlas (`Font`).

const std = @import("std");
const bridge = @import("../bridge/bridge.zig");
const Color = @import("../engine/color.zig").Color;

pub const white_texture: i32 = 0;

pub const Blend = enum(u32) { normal = 0, add = 1 };

/// The 2D affine transform (x, y) -> (a x + c y + e, b x + d y + f).
pub const Transform = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    e: f32 = 0,
    f: f32 = 0,

    pub const identity: Transform = .{};

    pub fn scaleTranslate(s: f32, tx: f32, ty: f32) Transform {
        return .{ .a = s, .d = s, .e = tx, .f = ty };
    }

    pub fn apply(m: Transform, x: f32, y: f32) [2]f32 {
        return .{ m.a * x + m.c * y + m.e, m.b * x + m.d * y + m.f };
    }

    /// The uniform scale of the transform (it has no shear or squash here).
    pub fn scale(m: Transform) f32 {
        return std.math.hypot(m.a, m.b);
    }
};

pub const Texture = struct {
    id: i32,
    w: f32,
    h: f32,

    pub const none: Texture = .{ .id = -1, .w = 1, .h = 1 };

    pub fn load(path: []const u8) Texture {
        var size: [2]u32 = .{ 1, 1 };
        const id = bridge.textureLoad(path, &size);
        return .{ .id = id, .w = @floatFromInt(@max(size[0], 1)), .h = @floatFromInt(@max(size[1], 1)) };
    }

    /// The largest `fromPixels` size on either side.
    pub const max_size = 4096;

    /// A texture of `w` by `h` straight (non-premultiplied) RGBA8 pixels, row by row from the
    /// top-left, filtered nearest. The pixels are copied to the GPU at once, so `rgba` can be
    /// freed or reused after. `none` if the size is 0, over `max_size`, or `rgba` is not
    /// exactly `w * h * 4` bytes.
    pub fn fromPixels(w: u32, h: u32, rgba: []const u8) Texture {
        return fromPixelsFilter(w, h, rgba, .nearest);
    }

    pub const Filter = enum { nearest, linear };

    /// `fromPixels` with the filter chosen (linear has no mipmaps).
    pub fn fromPixelsFilter(w: u32, h: u32, rgba: []const u8, filter: Filter) Texture {
        if (w == 0 or h == 0 or w > max_size or h > max_size) return none;
        if (rgba.len != @as(usize, w) * h * 4) return none;
        const id = bridge.textureFromPixels(rgba, w, h, filter == .linear);
        if (id < 0) return none;
        return .{ .id = id, .w = @floatFromInt(w), .h = @floatFromInt(h) };
    }

    /// Frees the texture's GPU memory; the handle is dead afterwards. Only for textures
    /// made by `fromPixels`.
    pub fn release(self: Texture) void {
        if (self.id > 0) bridge.cmd("textureRelease", .{self.id});
    }
};

/// A region of a texture, in its pixels.
pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };

pub const Font = struct {
    tex: Texture,
    info: bridge.FontInfo,

    pub fn load() Font {
        var info: bridge.FontInfo = undefined;
        const id = bridge.fontLoad(&info);
        return .{ .tex = .{ .id = id, .w = info.atlas_w, .h = info.atlas_h }, .info = info };
    }

    /// How wide `s` is drawn `size` high.
    pub fn width(self: Font, s: []const u8, size: f32) f32 {
        var w: f32 = 0;
        for (s) |ch| w += self.advance(ch);
        return w * size / self.info.px;
    }

    fn advance(self: Font, ch: u8) f32 {
        return if (ch >= 32 and ch <= 126) self.info.advance[ch - 32] else self.info.advance['?' - 32];
    }
};

/// 24 bytes: position in CSS pixels, texture coordinates, straight-alpha colour, and the
/// slot of the batch's texture it samples.
pub const Vertex = extern struct {
    x: f32,
    y: f32,
    u: f32,
    v: f32,
    rgba: [4]u8,
    slot: [4]u8,
};

/// Textures one draw call can sample (WebGL2 guarantees 16 units).
pub const max_batch_textures = 8;

const Batch = struct {
    blend: Blend,
    first: u32,
    count: u32,
    textures: [max_batch_textures]i32 = @splat(-1),
    texture_len: u8 = 0,

    /// The slot of `tex` in the batch, adding it if there is room.
    fn slotOf(b: *Batch, tex: i32) ?u8 {
        for (b.textures[0..b.texture_len], 0..) |t, i| if (t == tex) return @intCast(i);
        if (b.texture_len == max_batch_textures) return null;
        b.textures[b.texture_len] = tex;
        b.texture_len += 1;
        return b.texture_len - 1;
    }
};

/// Vertices per geometry upload: the most a u16 index reaches. A frame with more is sent in
/// several uploads (200k quads is a dozen), a small game's frame is one.
pub const max_vertices = 64 * 1024;
pub const max_indices = max_vertices * 3 / 2;
pub const max_batches = 512;

pub const Renderer = struct {
    vertices: [max_vertices]Vertex = undefined,
    vertex_len: usize = 0,
    indices: [max_indices]u16 = undefined,
    index_len: usize = 0,
    batches: [max_batches]Batch = undefined,
    batch_len: usize = 0,

    transform: Transform = .identity,
    blend: Blend = .normal,
    font: ?Font = null,
    /// Batches sent this frame (for tests and stats).
    draws: usize = 0,

    /// Sets up a renderer in place (a global one is `undefined`, so its big buffers take
    /// no room in the wasm file).
    pub fn initInPlace(self: *Renderer) void {
        self.vertex_len = 0;
        self.index_len = 0;
        self.batch_len = 0;
        self.transform = .identity;
        self.blend = .normal;
        self.font = null;
        self.draws = 0;
    }

    /// Starts a frame: clears the canvas to `bg` and resets the camera.
    pub fn begin(self: *Renderer, bg: Color) void {
        self.vertex_len = 0;
        self.index_len = 0;
        self.batch_len = 0;
        self.transform = .identity;
        self.blend = .normal;
        self.draws = 0;
        bridge.cmd("clear", .{bg});
    }

    /// Sends the frame's geometry and draws, and flushes the command buffer.
    pub fn end(self: *Renderer) void {
        self.submit();
        bridge.flush();
    }

    fn submit(self: *Renderer) void {
        if (self.batch_len == 0) return;
        bridge.cmd("geometry", .{
            ptrInt(&self.vertices), @as(u32, @intCast(self.vertex_len * @sizeOf(Vertex))),
            ptrInt(&self.indices),  @as(u32, @intCast(self.index_len * 2)),
        });
        for (self.batches[0..self.batch_len]) |b| {
            const t = b.textures;
            bridge.cmd("draw", .{ @intFromEnum(b.blend), b.first, b.count, t[0], t[1], t[2], t[3], t[4], t[5], t[6], t[7] });
        }
        self.draws += self.batch_len;
        // The host reads the buffers at the flush, so they must not change before it.
        bridge.flush();
        self.vertex_len = 0;
        self.index_len = 0;
        self.batch_len = 0;
    }

    fn ptrInt(p: anytype) u32 {
        return @truncate(@intFromPtr(p));
    }

    /// Room for `nv` vertices and `ni` indices sampling `tex`: the base index of the first
    /// vertex and the texture's slot in its batch. A new batch starts when the blend mode
    /// changes or the batch has no slot left.
    fn reserve(self: *Renderer, tex: i32, nv: usize, ni: usize) struct { base: u16, slot: u8 } {
        if (self.vertex_len + nv > max_vertices or self.index_len + ni > max_indices) self.submit();
        if (self.batch_len > 0) {
            const last = &self.batches[self.batch_len - 1];
            if (last.blend == self.blend) {
                if (last.slotOf(tex)) |slot| {
                    last.count += @intCast(ni);
                    return .{ .base = @intCast(self.vertex_len), .slot = slot };
                }
            }
        }
        if (self.batch_len == max_batches) self.submit();
        self.batches[self.batch_len] = .{ .blend = self.blend, .first = @intCast(self.index_len), .count = @intCast(ni) };
        const slot = self.batches[self.batch_len].slotOf(tex).?;
        self.batch_len += 1;
        return .{ .base = @intCast(self.vertex_len), .slot = slot };
    }

    fn vertex(self: *Renderer, x: f32, y: f32, u: f32, v: f32, rgba: [4]u8, slot: u8) void {
        const p = self.transform.apply(x, y);
        self.vertices[self.vertex_len] = .{ .x = p[0], .y = p[1], .u = u, .v = v, .rgba = rgba, .slot = .{ slot, 0, 0, 0 } };
        self.vertex_len += 1;
    }

    fn index(self: *Renderer, i: u16) void {
        self.indices[self.index_len] = i;
        self.index_len += 1;
    }

    fn bytes(c: Color) [4]u8 {
        const p = c.pack();
        return .{ @truncate(p >> 24), @truncate(p >> 16), @truncate(p >> 8), @truncate(p) };
    }

    /// A quad of the four corners (in order round it) with the four texture coordinates.
    fn flatQuad(self: *Renderer, tex: i32, corners: [4][2]f32, uv: [4][2]f32, c: Color) void {
        const at = self.reserve(tex, 4, 6);
        const rgba = bytes(c);
        for (corners, uv) |p, t| self.vertex(p[0], p[1], t[0], t[1], rgba, at.slot);
        for ([_]u16{ 0, 1, 2, 0, 2, 3 }) |k| self.index(at.base + k);
    }

    /// A quad of `tex` with a colour at each corner, blended across it: the corners `xy`
    /// in order round it (top-left, top-right, bottom-right, bottom-left), the texture
    /// coordinates `uv` of each in 0..1, and `colors` multiplying the texels (use an
    /// untextured `Texture.none` for plain colour). For terrain with a light per vertex.
    pub fn quad(self: *Renderer, tex: Texture, uv: [4][2]f32, xy: [4][2]f32, colors: [4]Color) void {
        const id = if (tex.id < 0) white_texture else tex.id;
        const at = self.reserve(id, 4, 6);
        for (xy, uv, colors) |p, t, c| self.vertex(p[0], p[1], t[0], t[1], bytes(c), at.slot);
        for ([_]u16{ 0, 1, 2, 0, 2, 3 }) |k| self.index(at.base + k);
    }

    /// A box with its top-left at (x, y).
    pub fn rect(self: *Renderer, x: f32, y: f32, w: f32, h: f32, c: Color) void {
        self.flatQuad(white_texture, .{ .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h } }, @splat(.{ 0.5, 0.5 }), c);
    }

    /// A line `width` thick from (x1, y1) to (x2, y2).
    pub fn line(self: *Renderer, x1: f32, y1: f32, x2: f32, y2: f32, width: f32, c: Color) void {
        const len = std.math.hypot(x2 - x1, y2 - y1);
        if (len == 0) return;
        const nx = -(y2 - y1) / len * width / 2;
        const ny = (x2 - x1) / len * width / 2;
        self.flatQuad(white_texture, .{ .{ x1 + nx, y1 + ny }, .{ x2 + nx, y2 + ny }, .{ x2 - nx, y2 - ny }, .{ x1 - nx, y1 - ny } }, @splat(.{ 0.5, 0.5 }), c);
    }

    /// A filled circle, with as many segments as its size on screen needs.
    pub fn circle(self: *Renderer, cx: f32, cy: f32, r: f32, c: Color) void {
        if (r <= 0) return;
        const on_screen = r * self.transform.scale();
        const n: usize = @intFromFloat(std.math.clamp(on_screen * 0.6 + 8, 10, 64));
        const at = self.reserve(white_texture, n + 1, n * 3);
        const base = at.base;
        const rgba = bytes(c);
        self.vertex(cx, cy, 0.5, 0.5, rgba, at.slot);
        for (0..n) |i| {
            const t = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n)) * std.math.tau;
            self.vertex(cx + @cos(t) * r, cy + @sin(t) * r, 0.5, 0.5, rgba, at.slot);
        }
        for (0..n) |i| {
            self.index(base);
            self.index(base + 1 + @as(u16, @intCast(i)));
            self.index(base + 1 + @as(u16, @intCast((i + 1) % n)));
        }
    }

    /// The region `src` of `tex` drawn `w` by `h`, centred on (cx, cy) and turned `rot`
    /// radians clockwise about its centre, tinted `tint`.
    pub fn sprite(self: *Renderer, tex: Texture, src: Rect, cx: f32, cy: f32, w: f32, h: f32, rot: f32, tint: Color) void {
        if (tex.id < 0) return;
        const cs = @cos(rot);
        const sn = @sin(rot);
        var corners: [4][2]f32 = undefined;
        const unit = [4][2]f32{ .{ -0.5, -0.5 }, .{ 0.5, -0.5 }, .{ 0.5, 0.5 }, .{ -0.5, 0.5 } };
        for (unit, 0..) |k, i| {
            const dx = k[0] * w;
            const dy = k[1] * h;
            corners[i] = .{ cx + dx * cs - dy * sn, cy + dx * sn + dy * cs };
        }
        const u_0 = src.x / tex.w;
        const v_0 = src.y / tex.h;
        const u_1 = (src.x + src.w) / tex.w;
        const v_1 = (src.y + src.h) / tex.h;
        self.flatQuad(tex.id, corners, .{ .{ u_0, v_0 }, .{ u_1, v_0 }, .{ u_1, v_1 }, .{ u_0, v_1 } }, tint);
    }

    /// `s` with its top-left at (x, y), `size` high. ASCII only; other bytes draw as '?'.
    pub fn text(self: *Renderer, s: []const u8, x: f32, y: f32, size: f32, c: Color) void {
        const font = self.font orelse return;
        if (font.tex.id < 0) return;
        const k = size / font.info.px;
        const cw = font.info.cell_w;
        const ch_h = font.info.cell_h;
        const cols: usize = @intFromFloat(font.info.cols);
        var pen = x;
        for (s) |byte| {
            const ch: u8 = if (byte >= 32 and byte <= 126) byte else '?';
            const g = ch - 32;
            if (ch != ' ') {
                const src: Rect = .{ .x = @as(f32, @floatFromInt(g % cols)) * cw, .y = @as(f32, @floatFromInt(g / cols)) * ch_h, .w = cw, .h = ch_h };
                const u_0 = src.x / font.tex.w;
                const v_0 = src.y / font.tex.h;
                const u_1 = (src.x + src.w) / font.tex.w;
                const v_1 = (src.y + src.h) / font.tex.h;
                const w = cw * k;
                const h = ch_h * k;
                self.flatQuad(font.tex.id, .{ .{ pen, y }, .{ pen + w, y }, .{ pen + w, y + h }, .{ pen, y + h } }, .{ .{ u_0, v_0 }, .{ u_1, v_0 }, .{ u_1, v_1 }, .{ u_0, v_1 } }, c);
            }
            pen += font.info.advance[g] * k;
        }
    }
};

const testing = std.testing;

test "draws of the same blend share a batch across textures; a blend change starts a new one" {
    var r: Renderer = .{};
    r.begin(Color.black);
    r.rect(0, 0, 10, 10, Color.white);
    const sheet: Texture = .{ .id = 2, .w = 48, .h = 48 };
    r.sprite(sheet, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, 24, 24, 48, 48, 0, Color.white);
    r.circle(5, 5, 3, Color.red);
    try testing.expectEqual(@as(usize, 1), r.batch_len);
    try testing.expectEqual(@as(u8, 2), r.batches[0].texture_len);
    try testing.expectEqual(@as(u8, 1), r.vertices[4].slot[0]); // the sprite samples slot 1
    try testing.expectEqual(@as(u8, 0), r.vertices[8].slot[0]); // the circle, the white texture again
    r.blend = .add;
    r.circle(5, 5, 3, Color.red);
    try testing.expectEqual(@as(usize, 2), r.batch_len);
    try testing.expectEqual(Blend.add, r.batches[1].blend);
    r.end();
    try testing.expectEqual(@as(usize, 2), r.draws);
}

test "a texture from pixels checks its size and carries it" {
    bridge.flush();
    var px: [2 * 3 * 4]u8 = @splat(255);
    const t = Texture.fromPixels(2, 3, &px);
    try testing.expect(t.id > 0);
    try testing.expectEqual(@as(f32, 2), t.w);
    try testing.expectEqual(@as(f32, 3), t.h);
    try testing.expectEqual(@as(i32, -1), Texture.fromPixels(2, 2, &px).id); // too few bytes
    try testing.expectEqual(@as(i32, -1), Texture.fromPixelsFilter(0, 3, &px, .linear).id);
    try testing.expectEqual(@as(i32, -1), Texture.fromPixels(Texture.max_size + 1, 1, &px).id);
    t.release();
    try testing.expectEqual(@as(usize, 8), bridge.pending().len); // opcode and handle
    bridge.flush();
}

test "a batch takes up to max_batch_textures textures, then another starts" {
    var r: Renderer = .{};
    r.begin(Color.black);
    for (0..max_batch_textures + 1) |i| {
        r.sprite(.{ .id = @intCast(i + 1), .w = 16, .h = 16 }, .{ .x = 0, .y = 0, .w = 16, .h = 16 }, 0, 0, 16, 16, 0, Color.white);
    }
    try testing.expectEqual(@as(usize, 2), r.batch_len);
    try testing.expectEqual(@as(u8, max_batch_textures), r.batches[0].texture_len);
    r.end();
}

test "a sprite's corners turn about its centre and its UVs are its region of the texture" {
    var r: Renderer = .{};
    r.begin(Color.black);
    const sheet: Texture = .{ .id = 2, .w = 64, .h = 48 };
    r.sprite(sheet, .{ .x = 16, .y = 16, .w = 16, .h = 16 }, 100, 50, 20, 10, std.math.pi / 2.0, Color.white);
    const v = r.vertices[0];
    try testing.expectApproxEqAbs(@as(f32, 105), v.x, 1e-4); // top-left corner turned a quarter
    try testing.expectApproxEqAbs(@as(f32, 40), v.y, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0.25), v.u, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 2.0 / 3.0), r.vertices[2].v, 1e-6);
    r.end();
}

test "the camera transform applies to every vertex" {
    var r: Renderer = .{};
    r.begin(Color.black);
    r.transform = Transform.scaleTranslate(2, 10, 20);
    r.rect(1, 1, 2, 2, Color.white);
    try testing.expectEqual(@as(f32, 12), r.vertices[0].x);
    try testing.expectEqual(@as(f32, 26), r.vertices[2].y);
    r.end();
}

test "text lays glyphs out by their advances, skipping spaces" {
    var r: Renderer = .{ .font = Font.load() }; // the stand-in font: 6 px advances at 10 px
    r.font.?.tex.id = 1;
    r.begin(Color.black);
    r.text("A B", 0, 0, 20, Color.white);
    try testing.expectEqual(@as(usize, 8), r.vertex_len); // two glyph quads
    try testing.expectEqual(@as(f32, 24), r.vertices[4].x); // 'B' after two 12 px advances
    try testing.expectEqual(@as(f32, 36), r.font.?.width("A B", 20));
    r.end();
}

test "a quad has a colour per corner and goes through the camera" {
    var r: Renderer = .{};
    r.begin(Color.black);
    r.transform = Transform.scaleTranslate(2, 10, 0);
    const sheet: Texture = .{ .id = 3, .w = 8, .h = 8 };
    r.quad(sheet, .{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, .{ .{ 0, 0 }, .{ 4, 0 }, .{ 4, 2 }, .{ 0, 2 } }, .{ Color.red, Color.rgb(0, 1, 0), Color.rgb(0, 0, 1), Color.white });
    try testing.expectEqual(@as(usize, 4), r.vertex_len);
    try testing.expectEqual(@as(f32, 18), r.vertices[1].x);
    try testing.expectEqual(@as(f32, 4), r.vertices[2].y);
    try testing.expectEqual(@as(f32, 1), r.vertices[2].u);
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, r.vertices[0].rgba);
    try testing.expectEqual([4]u8{ 0, 0, 255, 255 }, r.vertices[2].rgba);
    try testing.expectEqual(@as(u8, 0), r.vertices[0].slot[0]);
    try testing.expectEqual(@as(usize, 6), r.index_len);
    r.end();
}

test "a frame of 200k quads is sent in parts, a small one in one draw" {
    var r: Renderer = .{};
    r.begin(Color.black);
    r.rect(0, 0, 1, 1, Color.white);
    r.end();
    try testing.expectEqual(@as(usize, 1), r.draws);
    r.begin(Color.black);
    const tex: Texture = .{ .id = 2, .w = 4, .h = 4 };
    const uv: [4][2]f32 = .{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
    for (0..200_000) |i| {
        const x: f32 = @floatFromInt(i % 500);
        const y: f32 = @floatFromInt(i / 500);
        r.quad(tex, uv, .{ .{ x, y }, .{ x + 1, y }, .{ x + 1, y + 1 }, .{ x, y + 1 } }, @splat(Color.white));
    }
    r.end();
    try testing.expectEqual((200_000 + max_vertices / 4 - 1) / (max_vertices / 4), r.draws);
}

test "a frame that fills the buffers is sent in parts" {
    var r: Renderer = .{};
    r.begin(Color.black);
    for (0..max_vertices / 4 + 10) |_| r.rect(0, 0, 1, 1, Color.white);
    try testing.expectEqual(@as(usize, 1), r.draws);
    r.end();
    try testing.expectEqual(@as(usize, 2), r.draws);
}
