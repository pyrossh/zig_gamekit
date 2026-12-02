# zig_gamekit

Small 2D games in Zig, for the browser (`wasm32-freestanding` on a WebGL2 host) and as macOS
apps, with browser tests in headless Chrome. Zig is the only tool: no emsdk, no C, no
renderer library, no Node or Python. A game is about 20 KB of wasm (about 11 KB gzipped),
plus a 16 KB host.

**Needs:** Zig 0.17.1. The macOS apps need macOS (they use its WebKit). The browser tests
need Google Chrome or Chromium; set `CHROME` to its executable if it isn't in the usual place.

## Quick start

```sh
mkdir my-games && cd my-games
zig init --minimal
zig fetch --save git+https://github.com/pyrossh/zig_gamekit#v0.2.0
mkdir src assets tests
```

Replace the generated `build.zig` with:

```zig
const std = @import("std");
const gamekit = @import("zig_gamekit");

pub fn build(b: *std.Build) void {
    gamekit.addGames(b, b.dependency("zig_gamekit", .{}), .{
        .title = "My Games",
        .assets_dir = b.path("assets"),
        .browser_tests = b.path("tests/browser.zig"),
        .games = &.{.{
            .name = "catch",
            .title = "Catch",
            .root = b.path("src/catch.zig"),
            .assets = &.{"pickup.wav"},
            .blurb = "Steer the square onto the dot",
            .hint = "Arrow keys to move",
        }},
    });
}
```

Put the sounds and images your games load in `assets/` (this one loads `pickup.wav`), and
the game in `src/catch.zig`. The whole game:

```zig
//! Catch: steer the square onto the dot.
const std = @import("std");
const gk = @import("gamekit");

pub const title = "Catch";
pub const world_w: f32 = 800;
pub const world_h: f32 = 600;
pub const background = gk.Color.rgb(0.05, 0.06, 0.1);

pub const Assets = struct {
    pickup: gk.Sound,

    pub fn load() Assets {
        return .{ .pickup = gk.Sound.load("assets/pickup.wav") };
    }
};

/// What a tick reports, for its sounds.
pub const Event = enum { caught };
pub const Events = struct {
    buf: [8]Event = undefined,
    len: usize = 0,

    pub fn push(e: *Events, ev: Event) void {
        if (e.len < e.buf.len) {
            e.buf[e.len] = ev;
            e.len += 1;
        }
    }

    pub fn slice(e: *const Events) []const Event {
        return e.buf[0..e.len];
    }
};

/// Everything that changes, as plain data.
pub const State = struct {
    rng: gk.Random,
    x: f32 = world_w / 2,
    y: f32 = world_h / 2,
    dot: [2]f32 = .{ 0, 0 },
    score: u32 = 0,

    pub fn init(rng: gk.Random) State {
        var s: State = .{ .rng = rng };
        s.moveDot();
        return s;
    }

    fn moveDot(s: *State) void {
        s.dot = .{ 40 + s.rng.float() * (world_w - 80), 40 + s.rng.float() * (world_h - 80) };
    }
};

const speed = 300;

/// Once, after the assets load (start music here).
pub fn start(_: Assets) void {}

/// One fixed 1/60 s tick of the rules.
pub fn update(s: *State, in: *const gk.Input, dt: f32, events: *Events) void {
    s.x = std.math.clamp(s.x + in.axis(gk.Key.left, gk.Key.right) * speed * dt, 20, world_w - 20);
    s.y = std.math.clamp(s.y + in.axis(gk.Key.up, gk.Key.down) * speed * dt, 20, world_h - 20);
    if (@abs(s.x - s.dot[0]) < 30 and @abs(s.y - s.dot[1]) < 30) {
        s.score += 1;
        s.moveDot();
        events.push(.caught);
    }
}

pub fn playSounds(events: []const Event, a: Assets) void {
    for (events) |ev| switch (ev) {
        .caught => a.pickup.play(0.8),
    };
}

/// The frame, immediate mode, in world coordinates (the kit fits the world to the window).
pub fn draw(s: *const State, _: Assets, r: *gk.Renderer, _: gk.Screen) void {
    r.circle(s.dot[0], s.dot[1], 10, gk.Color.yellow);
    r.rect(s.x - 20, s.y - 20, 40, 40, gk.Color.white);
    var buf: [32]u8 = undefined;
    r.text(std.fmt.bufPrint(&buf, "Score {d}", .{s.score}) catch "", 16, 12, 28, gk.Color.white);
}

/// Numbers for the browser tests: 0 the score, 1 and 2 the square.
pub fn probe(s: *const State, i: u32) f64 {
    return switch (i) {
        0 => @floatFromInt(s.score),
        1 => s.x,
        2 => s.y,
        else => 0,
    };
}

test "holding right moves the square right" {
    var s = State.init(gk.Random.seeded(1));
    const in = gk.Input.holding(&.{gk.Key.right});
    var events: Events = .{};
    const x0 = s.x;
    update(&s, &in, gk.tick_dt, &events);
    try std.testing.expect(s.x > x0);
}
```

Then:

```sh
zig build                 # zig-out/web: index.html (the game), catch.wasm, assets
                          # zig-out/apps/Catch.app on macOS
zig build serve           # play at http://127.0.0.1:8080 (-- -p PORT for another port)
zig build run-catch       # play in its own window (macOS)
zig build test            # the game's `test` blocks, natively
zig build test-browser    # tests/browser.zig in headless Chrome
```

`zig-out/web` is a static site: put it on any web host. A `.app` is self-contained (the
site is embedded in it): copy it anywhere.

## What a game declares

`App` (in the package) runs the game: it loads the assets, steps `update` at a fixed
1/60 s (or the game's `tick_hz`), maps the window to the world and calls `draw` each frame. A game module imports
`gamekit` and declares:

| Declaration | What it is |
|---|---|
| `title`, `world_w`, `world_h`, `background` | its name, its world's size (fitted to the window, letterboxed) and the clear colour |
| `tick_hz: u32` (optional, 60) | ticks a second; `update` gets `dt = 1 / tick_hz` |
| `world_mode = .window` (optional) | world units are the canvas's CSS pixels: no letterbox, `world_w` and `world_h` are not needed, and a game lays out its own UI for any window size (`Screen.w`, `Screen.h`) |
| `Assets` with `load() Assets` | its textures and sounds, loaded by path (`assets/<file>`) |
| `State` with `init(gk.Random) State` | everything that changes, as plain data |
| `Event`, and `Events` with `slice() []const Event` | what a tick reports (`update` pushes, `playSounds` reads) |
| `start(Assets)` | once, after loading (start music here) |
| `update(*State, *const gk.Input, dt: f32, *Events)` | one fixed tick of the rules |
| `playSounds([]const Event, Assets)` | the sounds of a tick's events |
| `draw(*const State, Assets, *gk.Renderer, gk.Screen)` | the frame, immediate mode, in world coordinates |
| `probe(*const State, u32) f64` | numbers the browser tests read (return 0 for the rest) |

The rules are plain functions of plain data, so `update` is easy to test natively: build a
`State`, feed it a `gk.Input.holding(&.{gk.Key.right})`, check the result.

## The kit

`const gk = @import("gamekit");`

- **Drawing** (`gk.Renderer`): `rect`, `circle`, `line(x1, y1, x2, y2, width, color)`,
  `sprite(texture, source_rect, cx, cy, w, h, rotation, tint)` and `text(s, x, y, size,
  color)`. Set `r.blend = .add` for glows and back to `.normal` after. Drawing is in world
  coordinates; for a HUD in window pixels, set `r.transform = .identity` (the window's
  size is in `Screen`). Everything is batched: a small game's frame is 1–3 draw calls.
  - `quad(texture, uv, xy, colors)`: one textured quad with a colour at each corner,
    blended across it (terrain with per-corner light). `uv` and `xy` are `[4][2]f32`, the
    corners in order round it (top-left, top-right, bottom-right, bottom-left), `uv`
    normalized 0..1, `xy` in world coordinates, `colors` a `[4]gk.Color` that multiplies
    the texels. `gk.Texture.none` draws plain colour.
  - There is no cap on a frame's size: a frame is sent to the GPU in parts of up to 64k
    vertices (16k quads), so 200,000 quads is about a dozen uploads and draw calls.
- **Assets:** `gk.Texture.load("assets/sheet.png")` (with `.w`, `.h`) and
  `gk.Sound.load("assets/hit.wav")` with `play(volume)`, `loop(volume)` and `stop()`.
  Files in a game's `assets` list are fetched and decoded before it starts.
- **Sounds from bytes:** `gk.Sound.fromBytes(bytes)` makes a sound from a WAV, OGG or MP3
  file the game holds (fetched with `gk.File`, or cut out of an archive). It decodes in
  the background: a `loop` asked for meanwhile starts when it is ready, a `play` too
  unless it would be over 1.5 s late. `setVolume(volume)` changes its playing voices and
  `release()` frees the decoded audio (music is about 10 MB a minute).
- **Voices, panned and moved while they play:** `sound.playVoice(volume, pan) gk.Voice`
  plays a sound once as its own voice, at `volume` (0..1) and stereo `pan` (-1 left, 0
  centre, 1 right, clamped), and returns its handle; `voice.set(volume, pan)` changes it
  as it plays (a sound in the world as the camera pans) and `voice.stop()` ends it. The
  game numbers the voices, so playing one waits for no answer; the host forgets a voice
  when it ends, and `set` or `stop` on an ended voice do nothing. A voice is one of its
  sound's, so the sound's `stop`, `setVolume` and `release` reach it too. The host gives
  each voice a Web Audio `GainNode` and `StereoPannerNode`; the macOS apps run the same
  host in WebKit, so they pan alike (a WebKit too old for `StereoPannerNode`, before
  Safari 14.1, plays voices centred). The browser tests' `stat(b, "voices")` counts the
  voices still playing, `stat(b, "voicePlays")` those started.
- **Textures from pixels:** `gk.Texture.fromPixels(w: u32, h: u32, rgba: []const u8)
  gk.Texture` makes a texture from straight (non-premultiplied) RGBA8 pixels, row by row
  from the top-left, filtered nearest; `gk.Texture.fromPixelsFilter(w, h, rgba, .nearest |
  .linear)` chooses the filter (linear has no mipmaps). The host premultiplies on upload
  and copies the pixels at once, so `rgba` can be freed after. Sizes up to 4096
  (`Texture.max_size`); a bad size or length gives `Texture.none` (id -1). `texture.release()`
  frees the GPU memory (only for these textures). Their contents do not survive a lost
  WebGL context.
- **Files, loaded as the game runs:** `gk.File.fetch(path: []const u8) gk.File` returns a
  handle at once while the host `fetch`es the URL (relative to the page, so
  `"assets/data/map.bin"`). Poll `file.state()` (`.loading`, `.ready`, `.failed`) each
  frame; when ready, `file.bytes() []const u8` is the contents (16-byte aligned; the kit
  owns the memory, in the wasm's heap, until `file.release()`). A file that is missing or
  fails is `.failed`. To serve files, list whole directories of `assets_dir` in the game's
  `asset_dirs`, embedded recursively in the site (and the macOS apps) but never in the
  wasm, so hundreds of MB are fine:

  ```zig
  .{ .name = "kam", .title = "KaM", .root = b.path("src/kam.zig"), .asset_dirs = &.{ "sprites", "data" } },
  ```

  `assets_dir` must be a path in the package (`b.path`). `Game.assets` still lists the
  images and sounds loaded before the game starts. Files the build makes (a packed
  archive) go in `Game.site_files`, each `.{ .path = "assets/packs/core.pack", .src =
  lazy_path }`, served like the rest.

  `file.progress()` says how much has arrived while it loads, for a download bar:
  `.received` bytes of `.total`, the size the server announced (0 when it gave none, and
  the bytes on the wire when it compressed them). Once ready, both are the file's length.

  `gk.File.fetchCached(url)` is `fetch` kept in the browser's Cache Storage, for a big
  download a later visit should not repeat: the URL is the key, so put a version in it
  (`"assets/all.pack?v=3f2a"`); fetching it drops the copies of the same path under other
  versions. Without Cache Storage (a page not served over https or localhost) it is a
  plain `fetch`.
- **Memory:** `gk.allocator: std.mem.Allocator` is for what outlives a frame:
  `std.heap.wasm_allocator` in the browser (the wasm's linear memory, grown on demand; 4 GB
  at most) and `std.heap.smp_allocator` in the native tests. Free what you allocate; `File`
  bytes are the kit's, freed by `release`.
- **Input** (`gk.Input`), read in `update`:
  - `isHeld(key)`, `pressed(key)` (this tick), `axis(neg_key, pos_key)` (-1, 0 or 1).
  - `pointer`: `.x`, `.y` in world coordinates and `.sx`, `.sy` in CSS pixels of the
    canvas (for UI laid out on screen), as of the last pointer move.
  - `isButtonHeld(.left | .right | .middle)`.
  - `shift`, `ctrl`, `alt`: whether the modifier is held.
  - `events`, since the last tick: `.key_down: u16`, `.key_up: u16`; `.pointer_down` and
    `.pointer_up` (`[2]f32` in world coordinates, the primary button or a touch, as in
    0.1); `.mouse_down` and `.mouse_up` (`gk.MouseEvent`: `.x`, `.y`, `.button`, any
    button, so a left click is both a `pointer_down` and a `mouse_down`); `.wheel: f32` in
    notches, positive away from the user (a mouse notch is 1, trackpads give fractions);
    `.text_input: u21`, a typed character as a codepoint (encode with
    `std.unicode.utf8Encode`), for name fields; `.cover_closed`, the page's `cover` closed. Add an `else => {}` to a `switch` over
    events. The canvas's context menu is suppressed.
  - `gk.setCursorHidden(true)` hides the system pointer over the canvas, for a game that
    draws its own cursor at the pointer; `false` shows it again. Native builds ignore it.
  - Keys (`gk.Key`, GLFW's numbers, by physical key): `space`, `a`..`z` (65..90, the
    capital's ASCII, whichever the case typed), `num0`..`num9` (48..57), `apostrophe`,
    `comma`, `minus`, `period`, `slash`, `semicolon`, `equal`, `left_bracket`,
    `backslash`, `right_bracket`, `grave`, `escape` (256), `enter` (257, also the numpad's),
    `tab`, `backspace`, `insert`, `delete`, `right`/`left`/`down`/`up` (262..265), `page_up`,
    `page_down`, `home`, `end`, `caps_lock`, `f1`..`f12` (290..301), `kp0 + n` (320..329),
    `kp_decimal`, `kp_divide`, `kp_multiply`, `kp_subtract`, `kp_add`, `left_shift`,
    `left_control`, `left_alt`, `left_super` and their `right_` twins (340..347).
- **Storage:** `gk.Storage.save(key: []const u8, bytes: []const u8) bool` and
  `gk.Storage.load(key: []const u8, gpa: std.mem.Allocator) ?[]u8` (free the result).
  They keep small data (saves, settings) in the browser's localStorage, base64-encoded,
  apart for each game; the macOS app plays in a WebView, so the same. `save` is false if
  the browser refuses (off, or about 5 MB full); `load` is null if there is nothing.
- **Other:** `gk.Color` (`rgb`, `rgba`, `withAlpha`, a few named colours), `gk.Random`
  (seeded, deterministic: `float()`, `next()`), `gk.List(T, capacity)` (a fixed-capacity
  list with no allocator) and `gk.tick_dt` (1/60; `update`'s `dt` is `1 / tick_hz`).

## Browser tests

`browser_tests` is a test file run in headless Chrome against the real build, through the
`gamekit_browser` module. Requests go to the embedded build, so no server runs:

```zig
const std = @import("std");
const gb = @import("gamekit_browser");

test "the arrow keys move the square" {
    const b = try gb.open("catch"); // headless Chrome on the game page, once running
    defer b.close();
    const x0 = try gb.probe(b, 1);
    try b.keyDown("ArrowRight");
    try b.sleep(300);
    try b.keyUp("ArrowRight");
    try std.testing.expect(try gb.probe(b, 1) > x0 + 20);
    try gb.expectNoErrors(b);
}
```

`gamekit_browser` gives `open(name)` and `launch()`, which return a browser to `close`. It
also has helpers for reading the game:
- `mouseMove(b, x, y)`, `wheel(b, x, y, notches)` (positive away from the user) and
  `rightClick(b, x, y)`, which the game sees as a pointer move, a wheel and a right
  `mouse_down`; the browser also has `mouseDown`/`mouseUp(x, y, .left | .right | .middle)`.
- `probe(b, i)`, which calls your `probe`. Probes 1000–1003 are the camera's scale, its
  x and y, and the last frame's draw calls.
- `waitProbe`
- `stat(b, "frames" | "draws" | "plays")`
- `toScreen(b, world_x, world_y)`, which gives the page point to `click`
- `pixel(b, x, y)`
- `expectNoErrors`

The browser itself can `keyDown`/`keyUp`/`press` (by `KeyboardEvent.code`, e.g.
`"ArrowUp"`, `"KeyZ"`, `"Space"`), `click(x, y)`, `resize(w, h)`, `eval…` JavaScript,
`waitFor(expression, ms)` and `sleep(ms)`.

## Upgrading from 0.1

- `Event` has more variants (`pointer_up`, `mouse_down`, `mouse_up`, `wheel`,
  `text_input`), so a `switch` over `in.events` needs an `else => {}`.
- Control-key presses now reach the game (only the Meta/Command key is left to the
  browser), and a held key list may include modifier keys.

## Several games in one site

`games` takes any number; each gets `play.html?game=<name>`, an entry on `index.html`
(`title` and `blurb`), a macOS app and a `run-<name>` step. A site with exactly one game
is that game: its `index.html` is the game's page (no "All games" link, no `play.html`,
no list), so `/` plays it. `hint` is shown at the bottom
of its page until the first key or click. `width` and `height` set its app window.

`cover` is an HTML fragment shown over the game's page when it opens: an intro, credits,
a notice (with its own `<style>`; the box is `#cover`, fixed over the whole page). The
game starts loading behind it at once. A click on an element with `data-gk-play` (focused
at the start, so Enter or Space presses it) closes the cover; until then keys stay with it.
Closing it is a gesture: the audio is resumed and the game gets a `.cover_closed` event,
so music waiting for the first click can start on the play button.

## The examples

`examples/` holds plum's three games and Terrain Lab (`File.fetch`, `Texture.fromPixels`, `Renderer.quad`, the wheel, `Storage`, `tick_hz` and `world_mode`), built with the package exactly as another game would
be (its build.zig.zon depends on `..`):

```sh
cd examples
zig build                  # zig-out/web and zig-out/apps/<Title>.app
zig build test             # the games' tests
zig build test-browser     # the games in headless Chrome
zig build serve            # http://127.0.0.1:8080
zig build run-clockwork    # also run-orbit_runner, run-balloon_pop
```

| Example | Controls |
|---|---|
| Orbit Runner | Arrows/WASD steer; collect orbs, dodge mines; Enter or R plays again |
| Balloon Pop | Click or tap balloons; every tenth is a party; Z or Backspace takes a pop back |
| Clockwork | Click a planet or moon to name it; click a walker to bring it forward; Space pauses |
| Terrain Lab | Move the mouse to light the terrain; the wheel zooms; S draws 200,000 quads |

The examples' sprites and sounds are plum's (`examples/assets/`). Differences from plum: Orbit Runner's bodies
are positioned by their centres, so they bounce off all four walls alike. Balloon Pop's
undo restores the field as it was before the last pop. Clockwork computes the orrery from
its clock instead of keeping a tree of rotating views.

## How it fits together

- **`build.zig`**: `addGames()`, which builds the wasm, the site and the apps and adds the
  steps. `zig build test` at the root runs the kit's own tests.
- **`src/kit.zig`**: what the games share.
  - `App(Game)` turns a game into the wasm exports. It handles fixed ticks, input and
    viewport mapping.
  - Input, `Random`, `Sound` and a fixed-capacity `List`.
  - The renderer (`src/gfx/renderer.zig`). It batches sprites, shapes, lines and text into
    one vertex/index buffer in wasm memory, with up to 8 textures per draw call. A whole
    frame is 1–3 draw calls.
- **`src/bridge/schema.zig`**: the single list of commands from game to host (an approach
  borrowed from [webcc](https://github.com/io-eric/webcc)). Calls are encoded into a
  command buffer, checked at compile time, and decoded by `bridge_gen.js`, which
  `tools/gen_bridge.zig` generates from the schema. The host uploads vertices straight from
  wasm memory.
- **`web/host.js`**: the WebGL2 host. It also includes the parts of PixiJS worth keeping:
  - multi-texture batching
  - premultiplied alpha, with normal and additive blending
  - MSAA
  - a device-pixel-ratio-aware canvas that follows the window
  - a mipmapped text atlas drawn once with Canvas2D
  - recovery from a lost WebGL context

  Sound uses WebAudio; input comes from the keyboard and pointer.
- **The embedded site** (`src/site/server.zig`): build.zig embeds the pages, host, bridge,
  wasm and assets in a generated module. `zig build serve` serves it over HTTP. The macOS
  apps (`src/desktop/macos.zig`) answer a `game://` URL scheme from it in memory, so there
  is no server, no socket and no loose files. The apps are an AppKit window around the
  system WKWebView, driven through the Objective-C runtime from Zig. Page errors go to
  stderr. Each app is about 390 KB, most of it the music.
- **`src/testing`**: the `gamekit_browser` module, for tests against the real builds in
  headless Chrome. `cdp.zig` is a small Chrome DevTools Protocol client written in Zig (a
  WebSocket and JSON), in place of Playwright. It answers the page's requests from the
  embedded site through the protocol's Fetch domain. `browser.zig` adds game helpers
  (`open`, `probe`, `toScreen`, `pixel`…). See `examples/tests/browser`.
- **`web/`**: the pages and the WebGL2 host. The list of games comes from `games.js`,
  which `addGames` generates.
