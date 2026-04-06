const std = @import("std");

//! IMAP wire framing — streaming byte-level state machine.
//! Handles TCP read framing, IMAP literal ({N}\r\n<N bytes>),
//! continuation parsing, and response tokenization.
//!
//! Built when IMAP adapter ships (second priority, after JMAP).
//! Compiled with -Doptimize=ReleaseSafe (keeps bounds checks).
//!
//! Clean boundary: Rust owns protocol state + MIME structure.
//! Zig owns raw byte framing only.

/// Framed IMAP response ready for Rust consumption.
const FramedResponse = extern struct {
    data_ptr: ?[*]const u8,
    data_len: usize,
    tag_ptr: ?[*]const u8,
    tag_len: usize,
    response_type: ResponseType,
    error_code: i32,
};

const ResponseType = enum(i32) {
    tagged = 0,
    untagged = 1,
    continuation = 2,
};

/// Feed raw TCP bytes into the framer. Returns a framed response
/// when a complete IMAP response line/literal has been assembled.
export fn ferro_imap_feed(data: [*]const u8, len: usize, out: *FramedResponse) callconv(.C) i32 {
    _ = data;
    _ = len;
    out.* = FramedResponse{
        .data_ptr = null,
        .data_len = 0,
        .tag_ptr = null,
        .tag_len = 0,
        .response_type = .untagged,
        .error_code = -1,
    };
    return -1; // not yet implemented
}

/// Free any allocations from framing.
export fn ferro_imap_free(_result: *FramedResponse) callconv(.C) void {}

test "placeholder" {
    try std.testing.expect(true);
}
