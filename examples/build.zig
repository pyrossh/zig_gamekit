//! Plum's three example games and a lab for the newer kit parts, built with zig_gamekit as any other game would be.
//!   zig build                 zig-out/web and, on macOS, zig-out/apps/<Title>.app
//!   zig build test            the games' tests
//!   zig build test-browser    the games in headless Chrome
//!   zig build serve           http://127.0.0.1:8080
//!   zig build run-clockwork   a game in its own window (macOS)
const std = @import("std");
const gamekit = @import("zig_gamekit");

pub fn build(b: *std.Build) void {
    gamekit.addGames(b, b.dependency("zig_gamekit", .{}), .{
        .title = "Zig Games",
        .assets_dir = b.path("assets"),
        .browser_tests = b.path("tests/browser/games_test.zig"),
        .games = &.{
            .{
                .name = "orbit_runner",
                .title = "Orbit Runner",
                .root = b.path("src/orbit_runner.zig"),
                .blurb = "Steer the ship, collect orbs, dodge mines",
                .hint = "Arrows or WASD to steer · collect the orbs, dodge the mines · Enter plays again",
                .assets = &.{ "sprites.png", "pickup.wav", "hit.wav", "gameover.wav", "music.wav" },
            },
            .{
                .name = "balloon_pop",
                .title = "Balloon Pop",
                .root = b.path("src/balloon_pop.zig"),
                .blurb = "Pop the balloons; every tenth is a party",
                .hint = "Click or tap the balloons · Z or Backspace takes a pop back",
                .assets = &.{ "pickup.wav", "gameover.wav", "music.wav" },
            },
            .{
                .name = "clockwork",
                .title = "Clockwork",
                .root = b.path("src/clockwork.zig"),
                .blurb = "An orrery of planets, moons and walkers",
                .hint = "Click a planet or a moon · click a walker to bring it forward · Space pauses",
                // A cover (`Game.cover`): the orrery starts behind it.
                .cover =
                \\<style>#cover { display: grid; place-items: center; background: rgba(10, 13, 26, .92);
                \\  color: #e6ecf8; font: 16px system-ui, sans-serif; }</style>
                \\<div><h1>Clockwork</h1><p>An orrery of planets, moons and walkers.</p>
                \\<button data-gk-play>Start</button></div>
                ,
                .assets = &.{"sprites.png"},
            },
            .{
                .name = "terrain_lab",
                .title = "Terrain Lab",
                .root = b.path("src/terrain_lab.zig"),
                .blurb = "Quads lit at every corner, a tile fetched as a file",
                .hint = "Move the mouse to light the terrain · wheel zooms · S draws 200,000 quads",
                .asset_dirs = &.{"data"},
            },
        },
    });
}
