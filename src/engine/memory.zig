//! The allocator games use for data that outlives a frame (loaded files, decoded
//! pixels): the page allocator of the wasm module's linear memory in the browser, and a
//! thread-safe general-purpose one in the native tests.

const std = @import("std");
const bridge = @import("../bridge/bridge.zig");

pub const allocator: std.mem.Allocator = if (bridge.is_wasm) std.heap.wasm_allocator else std.heap.smp_allocator;
