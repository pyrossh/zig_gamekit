//! Keys, the pointer and a tick's input: the keys and mouse buttons held through the tick,
//! the pointer's place, and the events since the last tick. Keys are numbered as GLFW's;
//! positions are in world coordinates by the time a game sees them (the app maps them
//! through the viewport).

const std = @import("std");

/// Key codes, GLFW's. Letters are their capitals' ASCII (`Key.a` is 65, whichever the
/// case typed), digits their ASCII (`Key.num0` is 48) and punctuation its US-layout
/// ASCII; keys are by position (KeyboardEvent.code), so on other layouts they are the
/// US key in that place. `text_input` events carry what was typed.
pub const Key = struct {
    pub const space = 32;
    pub const apostrophe = 39;
    pub const comma = 44;
    pub const minus = 45;
    pub const period = 46;
    pub const slash = 47;
    pub const num0 = 48;
    pub const num1 = 49;
    pub const num2 = 50;
    pub const num3 = 51;
    pub const num4 = 52;
    pub const num5 = 53;
    pub const num6 = 54;
    pub const num7 = 55;
    pub const num8 = 56;
    pub const num9 = 57;
    pub const semicolon = 59;
    pub const equal = 61;
    pub const a = 65;
    pub const b = 66;
    pub const c = 67;
    pub const d = 68;
    pub const e = 69;
    pub const f = 70;
    pub const g = 71;
    pub const h = 72;
    pub const i = 73;
    pub const j = 74;
    pub const k = 75;
    pub const l = 76;
    pub const m = 77;
    pub const n = 78;
    pub const o = 79;
    pub const p = 80;
    pub const q = 81;
    pub const r = 82;
    pub const s = 83;
    pub const t = 84;
    pub const u = 85;
    pub const v = 86;
    pub const w = 87;
    pub const x = 88;
    pub const y = 89;
    pub const z = 90;
    pub const left_bracket = 91;
    pub const backslash = 92;
    pub const right_bracket = 93;
    pub const grave = 96;
    pub const escape = 256;
    /// Enter and the numpad's Enter.
    pub const enter = 257;
    pub const tab = 258;
    pub const backspace = 259;
    pub const insert = 260;
    pub const delete = 261;
    pub const right = 262;
    pub const left = 263;
    pub const down = 264;
    pub const up = 265;
    pub const page_up = 266;
    pub const page_down = 267;
    pub const home = 268;
    pub const end = 269;
    pub const caps_lock = 280;
    pub const f1 = 290;
    pub const f2 = 291;
    pub const f3 = 292;
    pub const f4 = 293;
    pub const f5 = 294;
    pub const f6 = 295;
    pub const f7 = 296;
    pub const f8 = 297;
    pub const f9 = 298;
    pub const f10 = 299;
    pub const f11 = 300;
    pub const f12 = 301;
    /// The numpad's digits are `kp0 + n`.
    pub const kp0 = 320;
    pub const kp_decimal = 330;
    pub const kp_divide = 331;
    pub const kp_multiply = 332;
    pub const kp_subtract = 333;
    pub const kp_add = 334;
    pub const left_shift = 340;
    pub const left_control = 341;
    pub const left_alt = 342;
    pub const left_super = 343;
    pub const right_shift = 344;
    pub const right_control = 345;
    pub const right_alt = 346;
    pub const right_super = 347;
};

/// A mouse button.
pub const Button = enum(u2) { left, right, middle };

/// Where the pointer is: in world units (`x`, `y`) and in CSS pixels of the canvas (`sx`,
/// `sy`, for UI laid out on the screen). It keeps the last place it was seen at.
pub const Pointer = struct {
    x: f32 = 0,
    y: f32 = 0,
    sx: f32 = 0,
    sy: f32 = 0,
};

/// A mouse button going down or up at (x, y), in world units.
pub const MouseEvent = struct {
    x: f32,
    y: f32,
    button: Button,
};

pub const Event = union(enum) {
    key_down: u16,
    key_up: u16,
    /// The primary button (left; a touch) going down at (x, y). Also a `mouse_down`.
    pointer_down: [2]f32,
    /// The primary button going up at (x, y). Also a `mouse_up`.
    pointer_up: [2]f32,
    /// Any mouse button going down.
    mouse_down: MouseEvent,
    /// Any mouse button going up.
    mouse_up: MouseEvent,
    /// The wheel turned this many notches, positive away from the user (up). Trackpads
    /// give fractions.
    wheel: f32,
    /// A character typed (the key's text with the modifiers applied, so not for
    /// shortcuts). Encode it with `std.unicode.utf8Encode`.
    text_input: u21,
    /// The page's `Game.cover` was closed by its play button: a user gesture, so sound can
    /// play from here on (a game that waits for the first click or key to start its music
    /// can start it now).
    cover_closed,
};

pub const max_held = 32;
pub const max_events = 128;

/// The words the host writes before a frame (see `decode`): the header, the held keys
/// and the events.
pub const header_words = 6;
pub const event_words = 4;
pub const buffer_words = header_words + max_held + event_words * max_events;

/// Event kinds in the buffer.
pub const ev_key_down = 1;
pub const ev_key_up = 2;
pub const ev_pointer_down = 3;
pub const ev_pointer_up = 4;
pub const ev_wheel = 5;
pub const ev_text = 6;
pub const ev_cover_closed = 7;

pub const Input = struct {
    held_keys: [max_held]u16 = undefined,
    held_len: usize = 0,
    events: []const Event = &.{},
    pointer: Pointer = .{},
    /// The mouse buttons held, a bit per `Button`.
    buttons: u8 = 0,
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,

    pub fn isHeld(self: *const Input, key: u16) bool {
        for (self.held_keys[0..self.held_len]) |k| if (k == key) return true;
        return false;
    }

    /// Whether the mouse button is down now.
    pub fn isButtonHeld(self: *const Input, button: Button) bool {
        return self.buttons >> @backingInt(button) & 1 != 0;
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

/// The events not yet given to a tick: a frame may bring events and no tick.
pub const Queue = struct {
    items: [max_events]Event = undefined,
    len: usize = 0,

    pub fn push(self: *Queue, ev: Event) void {
        if (self.len == max_events) return;
        self.items[self.len] = ev;
        self.len += 1;
    }

    pub fn slice(self: *const Queue) []const Event {
        return self.items[0..self.len];
    }
};

/// Reads the buffer the host wrote, as u32 words:
///   [pointer x, y (CSS px, f32 bits), mouse buttons held, modifiers (1 shift, 2 ctrl,
///    4 alt), held key count, event count,
///    held keys...,
///    (kind, a, b, c) per event]
/// an event being a key (kind 1 down, 2 up; a the key), a button (3 down, 4 up; a, b the
/// position in CSS px as f32 bits, c the button), a wheel (5; a the notches as f32 bits)
/// or a typed character (6; a the codepoint). `view` (a `Viewport`) maps CSS pixels into
/// world units. Events are appended to `queue`; the rest is the returned input's.
pub fn decode(words: []const u32, view: anytype, queue: *Queue) Input {
    var in: Input = .{};
    const sx: f32 = @bitCast(words[0]);
    const sy: f32 = @bitCast(words[1]);
    const at = view.toWorld(sx, sy);
    in.pointer = .{ .x = at[0], .y = at[1], .sx = sx, .sy = sy };
    in.buttons = @truncate(words[2]);
    in.shift = words[3] & 1 != 0;
    in.ctrl = words[3] & 2 != 0;
    in.alt = words[3] & 4 != 0;
    var i: usize = header_words;
    const held: usize = @min(words[4], max_held, words.len - i);
    for (words[i..][0..held]) |k| in.hold(@truncate(k));
    i += held;
    const n: usize = @min(words[5], (words.len - i) / event_words);
    for (0..n) |_| {
        const kind, const a, const b, const c = .{ words[i], words[i + 1], words[i + 2], words[i + 3] };
        i += event_words;
        switch (kind) {
            ev_key_down => queue.push(.{ .key_down = @truncate(a) }),
            ev_key_up => queue.push(.{ .key_up = @truncate(a) }),
            ev_pointer_down, ev_pointer_up => {
                if (c > @backingInt(Button.middle)) continue;
                const p = view.toWorld(@bitCast(a), @bitCast(b));
                const button: Button = @fromBackingInt(@intCast(c));
                const down = kind == ev_pointer_down;
                queue.push(if (down) .{ .mouse_down = .{ .x = p[0], .y = p[1], .button = button } } else .{ .mouse_up = .{ .x = p[0], .y = p[1], .button = button } });
                if (button == .left) queue.push(if (down) .{ .pointer_down = p } else .{ .pointer_up = p });
            },
            ev_wheel => queue.push(.{ .wheel = @bitCast(a) }),
            ev_cover_closed => queue.push(.cover_closed),
            ev_text => {
                const cp = std.math.cast(u21, a) orelse continue;
                if (std.unicode.utf8ValidCodepoint(cp)) queue.push(.{ .text_input = cp });
            },
            else => {},
        }
    }
    return in;
}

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

test "mouse buttons are bits of the buttons held" {
    const in: Input = .{ .buttons = 0b101 };
    try std.testing.expect(in.isButtonHeld(.left));
    try std.testing.expect(!in.isButtonHeld(.right));
    try std.testing.expect(in.isButtonHeld(.middle));
}

test "the host's words become input and events in world units" {
    const Viewport = @import("../gfx/viewport.zig").Viewport;
    const view: Viewport = .{ .x = 100, .y = 0, .s = 2 };
    var words: [buffer_words]u32 = @splat(0);
    const bits = struct {
        fn f(v: f32) u32 {
            return @bitCast(v);
        }
    }.f;
    words[0..6].* = .{ bits(20), bits(10), 0b11, 0b101, 2, 7 };
    words[6..8].* = .{ Key.w, Key.space };
    const events = [_][4]u32{
        .{ ev_key_down, Key.a, 0, 0 },
        .{ ev_pointer_down, bits(40), bits(8), 0 }, // left: a mouse_down and a pointer_down
        .{ ev_pointer_up, bits(40), bits(8), 1 }, // right: a mouse_up only
        .{ ev_wheel, bits(-1.5), 0, 0 },
        .{ ev_text, 0xe9, 0, 0 },
        .{ ev_text, 0xd800, 0, 0 }, // a surrogate is not a character
        .{ ev_cover_closed, 0, 0, 0 },
    };
    for (events, 0..) |e, k| words[8 + k * 4 ..][0..4].* = e;
    var queue: Queue = .{};
    const in = decode(&words, view, &queue);
    try std.testing.expectEqual(@as(f32, 110), in.pointer.x);
    try std.testing.expectEqual(@as(f32, 5), in.pointer.y);
    try std.testing.expectEqual(@as(f32, 20), in.pointer.sx);
    try std.testing.expect(in.isButtonHeld(.left) and in.isButtonHeld(.right) and !in.isButtonHeld(.middle));
    try std.testing.expect(in.shift and !in.ctrl and in.alt);
    try std.testing.expect(in.isHeld(Key.w) and in.isHeld(Key.space));
    const got = queue.slice();
    try std.testing.expectEqual(@as(usize, 7), got.len);
    try std.testing.expectEqual(@as(u16, Key.a), got[0].key_down);
    try std.testing.expectEqual(Button.left, got[1].mouse_down.button);
    try std.testing.expectEqual(@as(f32, 120), got[1].mouse_down.x);
    try std.testing.expectEqual([2]f32{ 120, 4 }, got[2].pointer_down);
    try std.testing.expectEqual(Button.right, got[3].mouse_up.button);
    try std.testing.expectEqual(@as(f32, -1.5), got[4].wheel);
    try std.testing.expectEqual(@as(u21, 0xe9), got[5].text_input);
    try std.testing.expect(got[6] == .cover_closed);
}
