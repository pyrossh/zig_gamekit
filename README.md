# zig_gamekit

Small 2D games in Zig, for the browser (`wasm32-freestanding` on a WebGL2 host) and as macOS
apps, with browser tests in headless Chrome. Zig is the only tool: no emsdk, no C, no
renderer library, no Node or Python. A game is about 20 KB of wasm (about 11 KB gzipped),
plus a 16 KB host.

`examples/` holds plum's three games (Orbit Runner, Balloon Pop, Clockwork), built with the
package exactly as another game would be:

```sh
cd examples
zig build                  # zig-out/web (the site) and zig-out/apps/<Title>.app (macOS)
zig build test             # the games' tests
zig build test-browser     # the games in headless Chrome ($CHROME to pick one)
zig build serve            # http://127.0.0.1:8080 (-- -p PORT)
zig build run-clockwork    # a game in its own window (macOS)
```

`zig build test` at the root runs the kit's own tests.

## Using it in a game

```sh
zig fetch --save git+https://<host>/<you>/zig_gamekit
```

```zig
// build.zig
const std = @import("std");
const gamekit = @import("zig_gamekit");

pub fn build(b: *std.Build) void {
    gamekit.addGames(b, b.dependency("zig_gamekit", .{}), .{
        .title = "My Games",
        .assets_dir = b.path("assets"),
        .browser_tests = b.path("tests/browser.zig"), // optional; imports "gamekit_browser"
        .games = &.{.{
            .name = "my_game",
            .title = "My Game",
            .root = b.path("src/my_game.zig"),        // imports "gamekit"
            .assets = &.{ "hero.png", "jump.wav" },
            .hint = "Arrows to move · Space to jump",
        }},
    });
}
```

`addGames` adds the steps `install`, `test`, `test-browser`, `serve`, `desktop` and
`run-<name>`. A game module declares what `src/kit.zig` lists: `title`, `world_w`,
`world_h`, `background`, `Assets`, `State`, `Events`, `start`, `update`, `playSounds`,
`draw` and `probe`. See `examples/src`.

| Example | Controls |
|---|---|
| Orbit Runner | Arrows/WASD steer; collect orbs, dodge mines; Enter or R plays again |
| Balloon Pop | Click or tap balloons; every tenth is a party; Z or Backspace takes a pop back |
| Clockwork | Click a planet or moon to name it; click a walker to bring it forward; Space pauses |

## How it fits together

- **A game** (`examples/src/<game>.zig`) is plain data and functions. `State` (fixed-size
  arrays, no allocation), `update(state, input, dt, events)` for one fixed 1/60 s tick,
  `draw(state, assets, renderer, screen)` for immediate-mode drawing, `playSounds(events)`,
  and `probe(i)`, which exposes numbers to the browser tests. Each game's tests sit next to
  it (`<game>_test.zig`).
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
  which `addGames` generates. They check that each game
  starts without errors, its draw-call counts, its pixel colours and how the viewport fits
  the window. They also drive each game: steering the ship, popping and un-popping a
  balloon, selecting a planet, pausing, and bringing a walker forward.

The examples' sprites and sounds are plum's (`examples/assets/`). Differences from plum: Orbit Runner's bodies
are positioned by their centres, so they bounce off all four walls alike. Balloon Pop's
undo restores the field as it was before the last pop. Clockwork computes the orrery from
its clock instead of keeping a tree of rotating views.
