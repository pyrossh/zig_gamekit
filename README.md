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
zig fetch --save git+https://github.com/pyrossh/zig_gamekit#v0.1.1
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
zig build                 # zig-out/web: index.html, play.html?game=catch, catch.wasm, assets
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
1/60 s, maps the window to the world and calls `draw` each frame. A game module imports
`gamekit` and declares:

| Declaration | What it is |
|---|---|
| `title`, `world_w`, `world_h`, `background` | its name, its world's size (fitted to the window, letterboxed) and the clear colour |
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
  size is in `Screen`). Everything is batched: a frame is usually 1–3 draw calls.
- **Assets:** `gk.Texture.load("assets/sheet.png")` (with `.w`, `.h`) and
  `gk.Sound.load("assets/hit.wav")` with `play(volume)`, `loop(volume)` and `stop()`.
- **Input** (`gk.Input`): `isHeld(key)`, `pressed(key)` (this tick), `axis(neg_key,
  pos_key)` (-1, 0 or 1), and `events`, which includes `.pointer_down` with the click or tap
  in world coordinates. Keys are in `gk.Key` (arrows, space, enter, escape, backspace,
  some letters); any letter is its uppercase ASCII code (`'Q'`).
- **Other:** `gk.Color` (`rgb`, `rgba`, `withAlpha`, a few named colours), `gk.Random`
  (seeded, deterministic: `float()`, `next()`), `gk.List(T, capacity)` (a fixed-capacity
  list with no allocator) and `gk.tick_dt`.

## Browser tests

`browser_tests` is a test file run in headless Chrome against the real build, through the
`gamekit_browser` module. Requests go to the embedded build, so no server runs:

```zig
const std = @import("std");
const gb = @import("gamekit_browser");

test "the arrow keys move the square" {
    const b = try gb.open("catch"); // headless Chrome on play.html?game=catch, once running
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

## Several games in one site

`games` takes any number; each gets `play.html?game=<name>`, an entry on `index.html`
(`title` and `blurb`), a macOS app and a `run-<name>` step. `hint` is shown at the bottom
of its page until the first key or click. `width` and `height` set its app window.

## The examples

`examples/` holds plum's three games, built with the package exactly as another game would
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
