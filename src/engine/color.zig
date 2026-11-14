//! A colour of float channels 0..1, as plum's std/game Color.

pub const Color = struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32 = 1,

    pub const white: Color = .{ .r = 1, .g = 1, .b = 1 };
    pub const black: Color = .{ .r = 0, .g = 0, .b = 0 };
    pub const red: Color = .{ .r = 1, .g = 0, .b = 0 };
    pub const yellow: Color = .{ .r = 1, .g = 1, .b = 0 };
    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

    pub fn rgb(r: f32, g: f32, b: f32) Color {
        return .{ .r = r, .g = g, .b = b };
    }

    pub fn rgba(r: f32, g: f32, b: f32, a: f32) Color {
        return .{ .r = r, .g = g, .b = b, .a = a };
    }

    pub fn withAlpha(self: Color, a: f32) Color {
        return .{ .r = self.r, .g = self.g, .b = self.b, .a = a };
    }

    /// 0xRRGGBBAA, the bridge's wire form.
    pub fn pack(self: Color) u32 {
        return @as(u32, byte(self.r)) << 24 | @as(u32, byte(self.g)) << 16 | @as(u32, byte(self.b)) << 8 | byte(self.a);
    }

    fn byte(v: f32) u8 {
        return @intFromFloat(@round(@max(0, @min(1, v)) * 255));
    }
};
