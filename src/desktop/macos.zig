//! A game as a macOS app: a native window holding a WKWebView (the system's WebKit, so
//! nothing is bundled) that plays the game from the build embedded in this executable.
//! The page loads from game://app/, a URL scheme this app answers from memory: no web
//! server, no socket, no files next to the app.
//!
//! AppKit is driven through the Objective-C runtime directly (objc_msgSend cast to each
//! call's signature), so this is all Zig: no C, no Objective-C, no webview library.
const std = @import("std");
const site = @import("site");
const options = @import("app_options");

pub fn main() void {
    runApp(
        std.fmt.comptimePrint("{s}", .{options.title}),
        std.fmt.comptimePrint("game://app/play.html?game={s}", .{options.name}),
        options.width,
        options.height,
    );
}

// --- the Objective-C runtime ---

const Id = ?*anyopaque;
const Sel = ?*anyopaque;
const CGRect = extern struct { x: f64, y: f64, w: f64, h: f64 };

extern "objc" fn objc_getClass(name: [*:0]const u8) Id;
extern "objc" fn sel_registerName(name: [*:0]const u8) Sel;
extern "objc" fn objc_msgSend() void;
extern "objc" fn objc_allocateClassPair(superclass: Id, name: [*:0]const u8, extra: usize) Id;
extern "objc" fn objc_registerClassPair(class: Id) void;
extern "objc" fn class_addMethod(class: Id, sel: Sel, imp: *const anyopaque, types: [*:0]const u8) bool;
extern "objc" fn objc_autoreleasePoolPush() ?*anyopaque;
extern "objc" fn objc_getProtocol(name: [*:0]const u8) ?*anyopaque;
extern "objc" fn class_addProtocol(class: Id, protocol: ?*anyopaque) bool;

fn class(name: [*:0]const u8) Id {
    return objc_getClass(name) orelse std.debug.panic("no Objective-C class {s}", .{name});
}

/// `[target sel args…]`, with objc_msgSend called as a function of exactly these types.
fn msg(comptime R: type, target: Id, sel: [*:0]const u8, args: anytype) R {
    const A = @TypeOf(args);
    const n = @typeInfo(A).@"struct".field_names.len;
    const s = sel_registerName(sel);
    const f = &objc_msgSend;
    return switch (n) {
        0 => @as(*const fn (Id, Sel) callconv(.c) R, @ptrCast(f))(target, s),
        1 => @as(*const fn (Id, Sel, @TypeOf(args[0])) callconv(.c) R, @ptrCast(f))(target, s, args[0]),
        2 => @as(*const fn (Id, Sel, @TypeOf(args[0]), @TypeOf(args[1])) callconv(.c) R, @ptrCast(f))(target, s, args[0], args[1]),
        3 => @as(*const fn (Id, Sel, @TypeOf(args[0]), @TypeOf(args[1]), @TypeOf(args[2])) callconv(.c) R, @ptrCast(f))(target, s, args[0], args[1], args[2]),
        4 => @as(*const fn (Id, Sel, @TypeOf(args[0]), @TypeOf(args[1]), @TypeOf(args[2]), @TypeOf(args[3])) callconv(.c) R, @ptrCast(f))(target, s, args[0], args[1], args[2], args[3]),
        else => @compileError("add an arity"),
    };
}

fn nsString(s: [*:0]const u8) Id {
    return msg(Id, class("NSString"), "stringWithUTF8String:", .{s});
}

fn new(name: [*:0]const u8) Id {
    return msg(Id, class(name), "new", .{});
}

// --- the app ---

const NSWindowStyleMask = struct {
    const titled: u64 = 1 << 0;
    const closable: u64 = 1 << 1;
    const miniaturizable: u64 = 1 << 2;
    const resizable: u64 = 1 << 3;
};
const NSBackingStoreBuffered: u64 = 2;
const NSApplicationActivationPolicyRegular: i64 = 0;
const WKAudiovisualMediaTypeNone: u64 = 0;

// --- game://app/<path>: the embedded files, answered from memory ---

fn startTask(_: Id, _: Sel, _: Id, task: Id) callconv(.c) void {
    const url = msg(Id, msg(Id, task, "request", .{}), "URL", .{});
    const path = std.mem.span(msg([*:0]const u8, msg(Id, url, "path", .{}), "UTF8String", .{}));
    // NSURL's `path` is already percent-decoded and has no query.
    const file = site.findDecoded(path) orelse {
        const err = msg(Id, class("NSError"), "errorWithDomain:code:userInfo:", .{ nsString("game"), @as(i64, 404), @as(Id, null) });
        msg(void, task, "didFailWithError:", .{err});
        return;
    };
    // An HTTP response, so that fetch() sees status 200 (`res.ok`) and the content type.
    var mime: [64]u8 = undefined;
    const content_type = std.fmt.bufPrintSentinel(&mime, "{s}", .{site.contentType(file.path)}, 0) catch unreachable;
    const headers = msg(Id, class("NSDictionary"), "dictionaryWithObject:forKey:", .{ nsString(content_type), nsString("Content-Type") });
    const response = msg(Id, msg(Id, class("NSHTTPURLResponse"), "alloc", .{}), "initWithURL:statusCode:HTTPVersion:headerFields:", .{
        url, @as(i64, 200), nsString("HTTP/1.1"), headers,
    });
    msg(void, task, "didReceiveResponse:", .{response});
    const data = msg(Id, class("NSData"), "dataWithBytesNoCopy:length:freeWhenDone:", .{ file.data.ptr, file.data.len, false });
    msg(void, task, "didReceiveData:", .{data});
    msg(void, task, "didFinish", .{});
}

fn stopTask(_: Id, _: Sel, _: Id, _: Id) callconv(.c) void {}

fn schemeHandler() Id {
    const c = objc_allocateClassPair(class("NSObject"), "ZigGameSchemeHandler", 0);
    _ = class_addProtocol(c, objc_getProtocol("WKURLSchemeHandler"));
    _ = class_addMethod(c, sel_registerName("webView:startURLSchemeTask:"), @ptrCast(&startTask), "v@:@@");
    _ = class_addMethod(c, sel_registerName("webView:stopURLSchemeTask:"), @ptrCast(&stopTask), "v@:@@");
    objc_registerClassPair(c);
    return msg(Id, c, "new", .{});
}

// --- the page's errors, on stderr ---

/// Injected into the page: uncaught errors and console.error() go to the `log` handler.
const forward_errors =
    \\(() => {
    \\  const post = (m) => webkit.messageHandlers.log.postMessage(String(m));
    \\  addEventListener("error", (e) => post(e.message + " (" + e.filename + ":" + e.lineno + ")"));
    \\  addEventListener("unhandledrejection", (e) => post((e.reason && e.reason.stack) || e.reason));
    \\  const error = console.error;
    \\  console.error = (...args) => { post(args.join(" ")); error(...args); };
    \\})();
;

fn onMessage(_: Id, _: Sel, _: Id, message: Id) callconv(.c) void {
    const body = msg(Id, msg(Id, message, "body", .{}), "description", .{});
    std.debug.print("page error: {s}\n", .{msg([*:0]const u8, body, "UTF8String", .{})});
}

fn errorForwarding(config: Id) void {
    const c = objc_allocateClassPair(class("NSObject"), "ZigGameLog", 0);
    _ = class_addProtocol(c, objc_getProtocol("WKScriptMessageHandler"));
    _ = class_addMethod(c, sel_registerName("userContentController:didReceiveScriptMessage:"), @ptrCast(&onMessage), "v@:@@");
    objc_registerClassPair(c);
    const controller = msg(Id, config, "userContentController", .{});
    msg(void, controller, "addScriptMessageHandler:name:", .{ msg(Id, c, "new", .{}), nsString("log") });
    const WKUserScriptInjectionTimeAtDocumentStart: i64 = 0;
    const script = msg(Id, msg(Id, class("WKUserScript"), "alloc", .{}), "initWithSource:injectionTime:forMainFrameOnly:", .{
        nsString(forward_errors), WKUserScriptInjectionTimeAtDocumentStart, true,
    });
    msg(void, controller, "addUserScript:", .{script});
}

/// The app delegate's one method: quit when the window closes.
fn quitAfterLastWindow(_: Id, _: Sel, _: Id) callconv(.c) bool {
    return true;
}

fn runApp(title: [*:0]const u8, url: [*:0]const u8, w: f64, h: f64) void {
    _ = objc_autoreleasePoolPush();
    const app = msg(Id, class("NSApplication"), "sharedApplication", .{});
    msg(void, app, "setActivationPolicy:", .{NSApplicationActivationPolicyRegular});

    const delegate_class = objc_allocateClassPair(class("NSObject"), "ZigGameAppDelegate", 0);
    _ = class_addMethod(delegate_class, sel_registerName("applicationShouldTerminateAfterLastWindowClosed:"), @ptrCast(&quitAfterLastWindow), "B@:@");
    objc_registerClassPair(delegate_class);
    msg(void, app, "setDelegate:", .{msg(Id, delegate_class, "new", .{})});

    buildMenu(app);

    const style = NSWindowStyleMask.titled | NSWindowStyleMask.closable | NSWindowStyleMask.miniaturizable | NSWindowStyleMask.resizable;
    const window = msg(Id, msg(Id, class("NSWindow"), "alloc", .{}), "initWithContentRect:styleMask:backing:defer:", .{
        CGRect{ .x = 0, .y = 0, .w = w, .h = h }, style, NSBackingStoreBuffered, false,
    });
    msg(void, window, "setTitle:", .{nsString(title)});
    msg(void, window, "setReleasedWhenClosed:", .{false});

    const config = new("WKWebViewConfiguration");
    msg(void, config, "setURLSchemeHandler:forURLScheme:", .{ schemeHandler(), nsString("game") });
    errorForwarding(config);
    // Let the music start without a click first.
    msg(void, config, "setMediaTypesRequiringUserActionForPlayback:", .{WKAudiovisualMediaTypeNone});
    const webview = msg(Id, msg(Id, class("WKWebView"), "alloc", .{}), "initWithFrame:configuration:", .{
        CGRect{ .x = 0, .y = 0, .w = w, .h = h }, config,
    });
    // Right-click > Inspect Element, for debugging (macOS 13.3+).
    if (msg(bool, webview, "respondsToSelector:", .{sel_registerName("setInspectable:")}))
        msg(void, webview, "setInspectable:", .{true});

    const ns_url = msg(Id, class("NSURL"), "URLWithString:", .{nsString(url)});
    _ = msg(Id, webview, "loadRequest:", .{msg(Id, class("NSURLRequest"), "requestWithURL:", .{ns_url})});

    msg(void, window, "setContentView:", .{webview});
    msg(void, window, "center", .{});
    msg(void, window, "makeKeyAndOrderFront:", .{@as(Id, null)});
    // In front even when started from a terminal, which macOS would otherwise keep active.
    msg(void, window, "orderFrontRegardless", .{});
    _ = msg(bool, window, "makeFirstResponder:", .{webview});
    msg(void, app, "activateIgnoringOtherApps:", .{true});
    msg(void, app, "run", .{});
}

/// The app menu (Quit ⌘Q) and a Window menu (Close ⌘W, Full Screen ⌃⌘F).
fn buildMenu(app: Id) void {
    const bar = new("NSMenu");
    const app_menu = new("NSMenu");
    addItem(app_menu, "Quit", "terminate:", "q");
    addSubmenu(bar, app_menu);

    const window_menu = msg(Id, msg(Id, class("NSMenu"), "alloc", .{}), "initWithTitle:", .{nsString("Window")});
    addItem(window_menu, "Close", "performClose:", "w");
    addItem(window_menu, "Minimize", "performMiniaturize:", "m");
    const full = item("Toggle Full Screen", "toggleFullScreen:", "f");
    msg(void, full, "setKeyEquivalentModifierMask:", .{@as(u64, (1 << 18) | (1 << 20))}); // ⌃⌘
    msg(void, window_menu, "addItem:", .{full});
    addSubmenu(bar, window_menu);

    msg(void, app, "setMainMenu:", .{bar});
}

fn item(label: [*:0]const u8, action: [*:0]const u8, key: [*:0]const u8) Id {
    return msg(Id, msg(Id, class("NSMenuItem"), "alloc", .{}), "initWithTitle:action:keyEquivalent:", .{
        nsString(label), sel_registerName(action), nsString(key),
    });
}

fn addItem(menu: Id, label: [*:0]const u8, action: [*:0]const u8, key: [*:0]const u8) void {
    msg(void, menu, "addItem:", .{item(label, action, key)});
}

fn addSubmenu(bar: Id, menu: Id) void {
    const holder = new("NSMenuItem");
    msg(void, holder, "setSubmenu:", .{menu});
    msg(void, bar, "addItem:", .{holder});
}
