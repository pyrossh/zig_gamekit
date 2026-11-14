//! The wasm module's exports, which the browser host (web/host.js) calls. Built once per
//! game: the build gives each one its `game` module (src/games/*.zig).
//!   init()                    load the assets and the font, start the game
//!   inputBuffer() -> ptr      where the host writes each frame's input
//!   frame(dt, w, h)           run the frame's ticks and draw it for a w x h (CSS px) canvas
//!   probe(i) -> f64           a number for the browser tests

const kit = @import("gamekit");
const A = kit.App(@import("game"));

pub const panic = kit.panic;

export fn init() void {
    A.init();
}

export fn inputBuffer() [*]u32 {
    return A.inputBuffer();
}

export fn frame(dt: f32, w: f32, h: f32) void {
    A.frame(dt, w, h);
}

export fn probe(i: u32) f64 {
    return A.probe(i);
}
