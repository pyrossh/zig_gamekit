//! The wasm module's exports, which the browser host (web/host.js) calls. Built once per
//! game: the build gives each one its `game` module (src/games/*.zig).
//!   init()                    load the assets and the font, start the game
//!   inputBuffer() -> ptr      where the host writes each frame's input (inputWords() u32s)
//!   frame(dt, w, h)           run the frame's ticks and draw it for a w x h (CSS px) canvas
//!   probe(i) -> f64           a number for the browser tests
//!   fileAlloc(id, len) -> ptr, fileDone(id, ok)   a fetched file arriving (kit.File)

const kit = @import("gamekit");
const A = kit.App(@import("game"));

pub const panic = kit.panic;

export fn init() void {
    A.init();
}

export fn inputBuffer() [*]u32 {
    return A.inputBuffer();
}

export fn inputWords() u32 {
    return kit.bridge.input_words;
}

export fn frame(dt: f32, w: f32, h: f32) void {
    A.frame(dt, w, h);
}

export fn probe(i: u32) f64 {
    return A.probe(i);
}

/// Called by the host when the fetched file `id` has arrived: where to copy its `len`
/// bytes (0 if there is no room).
export fn fileAlloc(id: u32, len: u32) u32 {
    return kit.File.hostAlloc(id, len);
}

/// Called by the host as the file `id` streams in: `received` of `total` bytes (0 if unknown).
export fn fileProgress(id: u32, received: u32, total: u32) void {
    kit.File.hostProgress(id, received, total);
}

/// Called by the host after it copied (ok = 1) or failed to fetch the file `id`.
export fn fileDone(id: u32, ok: u32) void {
    kit.File.hostDone(id, ok != 0);
}
