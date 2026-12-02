//! zig_gamekit: small 2D games in Zig for the browser (wasm32-freestanding on a WebGL2
//! host) and as macOS apps, with browser tests in headless Chrome. Zig is the only tool.
//!
//! In a game's build.zig.zon:   zig fetch --save git+https://…/zig_gamekit
//! In its build.zig:
//!
//!     const gamekit = @import("zig_gamekit");
//!     pub fn build(b: *std.Build) void {
//!         gamekit.addGames(b, b.dependency("zig_gamekit", .{}), .{
//!             .title = "My Games",
//!             .games = &.{.{ .name = "my_game", .title = "My Game", .root = b.path("src/my_game.zig") }},
//!             .assets_dir = b.path("assets"),
//!             .browser_tests = b.path("tests/browser.zig"),
//!         });
//!     }
//!
//! A game module imports `gamekit` and declares what src/kit.zig lists (State, update,
//! draw…). See examples/ for three games built this way.
const std = @import("std");
const LazyPath = std.Build.LazyPath;

pub const Game = struct {
    /// The game's id: its wasm (<name>.wasm), its page (play.html?game=<name>, or index.html when it is the only game), its app and
    /// its `run-<name>` step.
    name: []const u8,
    title: []const u8,
    /// The game module (it imports `gamekit`). Its tests run in `zig build test`.
    root: LazyPath,
    /// Files in `Options.assets_dir` the game loads (Texture.load("assets/<file>"), …).
    /// Each is fetched, decoded and ready before the game starts.
    assets: []const []const u8 = &.{},
    /// Whole subdirectories of `Options.assets_dir`, embedded recursively and served as
    /// "assets/<dir>/<file>" for `File.fetch` to load at run time, as big as you like:
    /// they are in the site (and the macOS apps), never in the wasm.
    asset_dirs: []const []const u8 = &.{},
    /// Files the build makes (a packed archive, generated data), served at `path` (e.g.
    /// "assets/packs/core.pack") for `File.fetch`, like the files of `asset_dirs`.
    site_files: []const SiteFile = &.{},
    /// A line under the title on the index page.
    blurb: []const u8 = "",
    /// The controls, shown at the bottom of the game's page until the first key or click.
    hint: []const u8 = "",
    /// An HTML fragment shown over the game's page when it opens (an intro, credits, a
    /// notice), with its own `<style>`. The game starts loading behind it at once; the
    /// cover closes when an element of it with a `data-gk-play` attribute is clicked, and
    /// until then the game gets no keys. Empty: none.
    cover: []const u8 = "",
    /// The macOS app's window size.
    width: f64 = 960,
    height: f64 = 720,
};

/// A generated file of the site: `src` served at `path` (relative to the page).
pub const SiteFile = struct {
    path: []const u8,
    src: LazyPath,
};

pub const Options = struct {
    /// The index page's title.
    title: []const u8 = "Games",
    games: []const Game,
    /// Where `Game.assets` and `Game.asset_dirs` are: a path in the package (`b.path`).
    assets_dir: ?LazyPath = null,
    /// A test file run in headless Chrome by `zig build test-browser`; it imports
    /// `gamekit_browser` (src/testing/browser.zig).
    browser_tests: ?LazyPath = null,
    /// The wasm's optimization; by default the `-Doptimize` option, else small.
    optimize: ?std.builtin.OptimizeMode = null,
};

/// The package's own build: the `gamekit` module, and the kit's tests (`zig build test`).
pub fn build(b: *std.Build) void {
    _ = b.addModule("gamekit", .{ .root_source_file = b.path("src/kit.zig") });
    const kit_tests = b.addTest(.{
        .name = "gamekit",
        .root_module = b.createModule(.{ .root_source_file = b.path("src/kit.zig"), .target = b.graph.host }),
    });
    b.step("test", "Run the kit's tests").dependOn(&b.addRunArtifact(kit_tests).step);
}

/// Builds `options.games` into a site and apps, and adds the steps:
///   install       zig-out/web (index.html, play.html?game=… (with one game, index.html is the
///                 game's page and there is no play.html), the wasm, the assets) and,
///                 on macOS, zig-out/apps/<title>.app
///   test          each game's tests, natively
///   test-browser  `options.browser_tests` in headless Chrome
///   serve         the site on http://127.0.0.1:8080 (-- -p PORT)
///   run-<name>    a game in its own window (macOS)
pub fn addGames(b: *std.Build, dep: *std.Build.Dependency, options: Options) void {
    const optimize = options.optimize orelse
        b.option(std.builtin.OptimizeMode, "optimize", "Optimization of the wasm (default small)") orelse .small;
    const host = b.graph.host;
    const wasm_target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const wasm_kit = b.createModule(.{ .root_source_file = dep.path("src/kit.zig"), .target = wasm_target, .optimize = optimize });
    const host_kit = b.createModule(.{ .root_source_file = dep.path("src/kit.zig"), .target = host, .optimize = .debug });

    // Everything the browser loads, gathered next to a generated module that embeds it.
    var site: Site = .{ .b = b, .dir = b.addWriteFiles() };
    // With exactly one game the site is that game: index.html is its page, with no list of games.
    if (options.games.len == 1) {
        site.add(dep.path("web/game.html"), "index.html");
    } else {
        site.add(dep.path("web/index.html"), "index.html");
        site.add(dep.path("web/game.html"), "play.html");
    }
    site.add(dep.path("web/host.js"), "host.js");
    site.write("games.js", gamesJs(b, options));
    if (options.assets_dir) |dir| {
        for (options.games) |g| {
            for (g.assets) |asset| site.add(dir.path(b, asset), b.fmt("assets/{s}", .{asset}));
            for (g.asset_dirs) |sub| site.addDirectory(dir, sub);
        }
    }
    for (options.games) |g| {
        for (g.site_files) |f| site.add(f.src, f.path);
    }

    // The JS decoder of the command buffer, generated from the bridge's schema.
    const gen = b.addExecutable(.{
        .name = "gen_bridge",
        .root_module = b.createModule(.{
            .root_source_file = dep.path("tools/gen_bridge.zig"),
            .target = host,
            .imports = &.{.{ .name = "schema", .module = b.createModule(.{ .root_source_file = dep.path("src/bridge/schema.zig") }) }},
        }),
    });
    site.add(b.addRunArtifact(gen).addOutputFileArg("bridge_gen.js"), "bridge_gen.js");

    const test_step = b.step("test", "Run the games' tests");
    for (options.games) |g| {
        const game = b.createModule(.{
            .root_source_file = g.root,
            .target = wasm_target,
            .optimize = optimize,
            .imports = &.{.{ .name = "gamekit", .module = wasm_kit }},
        });
        const wasm = b.addExecutable(.{
            .name = g.name,
            .root_module = b.createModule(.{
                .root_source_file = dep.path("src/main_wasm.zig"),
                .target = wasm_target,
                .optimize = optimize,
                .imports = &.{ .{ .name = "gamekit", .module = wasm_kit }, .{ .name = "game", .module = game } },
            }),
        });
        wasm.entry = .disabled;
        wasm.rdynamic = true;
        site.add(wasm.getEmittedBin(), b.fmt("{s}.wasm", .{g.name}));

        const game_tests = b.addTest(.{
            .name = g.name,
            .root_module = b.createModule(.{
                .root_source_file = g.root,
                .target = host,
                .imports = &.{.{ .name = "gamekit", .module = host_kit }},
            }),
        });
        test_step.dependOn(&b.addRunArtifact(game_tests).step);
    }

    // The site: installed, embedded and served.
    const install_site = b.addInstallDirectory(.{
        .source_dir = site.dir.getDirectory(),
        .install_dir = .{ .custom = "web" },
        .install_subdir = "",
        .exclude_extensions = &.{".zig"},
    });
    b.getInstallStep().dependOn(&install_site.step);
    // The edit loop: the site alone, without the desktop apps that embed it.
    b.step("web", "Build the site only (zig-out/web), no desktop apps").dependOn(&install_site.step);
    const site_files = site.dir.add("site_files.zig", b.fmt(
        \\//! Generated by zig_gamekit's addGames: the games' web build, embedded.
        \\pub const File = struct {{ path: []const u8, data: []const u8 }};
        \\pub const files = [_]File{{
        \\{s}}};
        \\
    , .{site.list.items}));
    const site_mod = b.createModule(.{
        .root_source_file = dep.path("src/site/server.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{.{ .name = "site_files", .module = b.createModule(.{ .root_source_file = site_files }) }},
    });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .name = "site", .root_module = site_mod })).step);

    const serve = b.addRunArtifact(b.addExecutable(.{
        .name = "serve",
        .root_module = b.createModule(.{
            .root_source_file = dep.path("tools/serve.zig"),
            .target = host,
            .optimize = .safe,
            .imports = &.{.{ .name = "site", .module = site_mod }},
        }),
    }));
    serve.addPassthruArgs();
    b.step("serve", "Serve the games on http://127.0.0.1:8080 (-- -p PORT)").dependOn(&serve.step);

    if (options.browser_tests) |tests| {
        const browser_tests = b.addTest(.{
            .name = "browser",
            .root_module = b.createModule(.{
                .root_source_file = tests,
                .target = host,
                .imports = &.{.{ .name = "gamekit_browser", .module = b.createModule(.{
                    .root_source_file = dep.path("src/testing/browser.zig"),
                    .imports = &.{.{ .name = "site", .module = site_mod }},
                }) }},
            }),
        });
        const run = b.addRunArtifact(browser_tests);
        run.has_side_effects = true;
        b.step("test-browser", "Run the games in headless Chrome ($CHROME to pick one)").dependOn(&run.step);
    }

    // Each game as a macOS app: a native window with the system WebView, the site embedded.
    if (host.result.os.tag == .macos) {
        const desktop_step = b.step("desktop", "Build the games as macOS apps (zig-out/apps)");
        b.getInstallStep().dependOn(desktop_step);
        for (options.games) |g| {
            const app_options = b.addOptions();
            app_options.addOption([]const u8, "name", g.name);
            app_options.addOption([]const u8, "title", g.title);
            app_options.addOption([]const u8, "page", if (options.games.len == 1) "" else b.fmt("play.html?game={s}", .{g.name}));
            app_options.addOption(f64, "width", g.width);
            app_options.addOption(f64, "height", g.height);
            const app = b.addExecutable(.{
                .name = g.name,
                .root_module = b.createModule(.{
                    .root_source_file = dep.path("src/desktop/macos.zig"),
                    .target = host,
                    .optimize = .small,
                    .link_libc = true,
                    .imports = &.{
                        .{ .name = "site", .module = site_mod },
                        .{ .name = "app_options", .module = app_options.createModule() },
                    },
                }),
            });
            app.root_module.linkFramework("AppKit", .{});
            app.root_module.linkFramework("WebKit", .{});
            app.root_module.linkSystemLibrary("objc", .{});

            const contents = b.fmt("apps/{s}.app/Contents", .{g.title});
            desktop_step.dependOn(&b.addInstallArtifact(app, .{
                .dest_dir = .{ .override = .{ .custom = b.fmt("{s}/MacOS", .{contents}) } },
            }).step);
            const plist = b.addWriteFiles().add("Info.plist", b.fmt(info_plist, .{ g.name, g.name, g.title }));
            desktop_step.dependOn(&b.addInstallFileWithDir(plist, .{ .custom = contents }, "Info.plist").step);

            b.step(b.fmt("run-{s}", .{g.name}), b.fmt("Play {s} in its own window", .{g.title}))
                .dependOn(&b.addRunArtifact(app).step);
        }
    }
}

/// The site's files, copied together with a list for the embedding module.
const Site = struct {
    b: *std.Build,
    dir: *std.Build.Step.WriteFile,
    list: std.ArrayList(u8) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,

    /// Copies `src` to `path` of the site, once however many games name it.
    fn add(s: *Site, src: LazyPath, path: []const u8) void {
        if ((s.seen.fetchPut(s.b.allocator, path, {}) catch @panic("OOM")) != null) return;
        _ = s.dir.addCopyFile(src, path);
        s.listFile(path);
    }

    fn write(s: *Site, path: []const u8, bytes: []const u8) void {
        _ = s.dir.add(path, bytes);
        s.listFile(path);
    }

    /// Every file under `sub` of the source directory `root`, as "assets/<sub>/<file>".
    fn addDirectory(s: *Site, root: LazyPath, sub: []const u8) void {
        const b = s.b;
        const src = switch (root) {
            .src_path => |sp| sp,
            else => @panic("assets_dir must be a path in the package (b.path(...)) to use asset_dirs"),
        };
        const io = b.graph.io;
        var dir = src.owner.root.openDir(io, b.pathJoin(&.{ src.sub_path, sub }), .{ .iterate = true }) catch |err|
            std.debug.panic("asset_dirs: cannot open {s}/{s}: {t}", .{ src.sub_path, sub, err });
        defer dir.close(io);
        var walker = dir.walk(b.allocator) catch @panic("OOM");
        defer walker.deinit();
        // The configure phase is cached: a file added to or removed from any directory of
        // the walk must run it again.
        b.dependOnDirectoryMetadata(root.path(b, sub));
        while (walker.next(io) catch |err| std.debug.panic("asset_dirs: cannot walk {s}: {t}", .{ sub, err })) |entry| {
            if (entry.kind == .directory) b.dependOnDirectoryMetadata(root.path(b, b.pathJoin(&.{ sub, entry.path })));
            if (entry.kind != .file) continue;
            const rel = b.pathJoin(&.{ sub, entry.path });
            s.add(root.path(b, rel), b.fmt("assets/{s}", .{rel}));
        }
    }

    fn listFile(s: *Site, path: []const u8) void {
        s.list.appendSlice(s.b.allocator, s.b.fmt("    .{{ .path = \"/{s}\", .data = @embedFile(\"{s}\") }},\n", .{ path, path })) catch @panic("OOM");
    }
};

/// games.js: SITE_TITLE and GAMES (title, blurb, hint, cover and asset paths by name) for the pages.
fn gamesJs(b: *std.Build, options: Options) []const u8 {
    var out: std.Io.Writer.Allocating = .init(b.allocator);
    const w = &out.writer;
    const j = std.json.fmt;
    w.print("// Generated by zig_gamekit's addGames.\nconst SITE_TITLE = {f};\nconst GAMES = {{\n", .{j(options.title, .{})}) catch @panic("OOM");
    for (options.games) |g| {
        w.print("  {f}: {{ title: {f}, blurb: {f}, hint: {f}, cover: {f}, assets: [", .{ j(g.name, .{}), j(g.title, .{}), j(g.blurb, .{}), j(g.hint, .{}), j(g.cover, .{}) }) catch @panic("OOM");
        for (g.assets, 0..) |a, i| w.print("{s}{f}", .{ if (i == 0) "" else ", ", j(b.fmt("assets/{s}", .{a}), .{}) }) catch @panic("OOM");
        w.writeAll("] },\n") catch @panic("OOM");
    }
    w.writeAll("};\n") catch @panic("OOM");
    return out.written();
}

const info_plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    \\<plist version="1.0">
    \\<dict>
    \\  <key>CFBundleExecutable</key><string>{s}</string>
    \\  <key>CFBundleIdentifier</key><string>dev.gamekit.{s}</string>
    \\  <key>CFBundleName</key><string>{s}</string>
    \\  <key>CFBundlePackageType</key><string>APPL</string>
    \\  <key>CFBundleShortVersionString</key><string>1.0</string>
    \\  <key>LSMinimumSystemVersion</key><string>12.0</string>
    \\  <key>NSHighResolutionCapable</key><true/>
    \\</dict>
    \\</plist>
    \\
;
