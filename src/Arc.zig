const std = @import("std");

pub fn dropString(optr: *const anyopaque, len: usize, allocator: std.mem.Allocator) void {
    const str_ptr: [*]const u8 = @ptrCast(optr);
    const str = str_ptr[0..len];
    allocator.free(str);
}

const DropFn = *const fn (*const anyopaque, usize, std.mem.Allocator) void;

const Inner = struct {
    ref_count: std.atomic.Value(usize),
    ptr: *const anyopaque,
    len: usize,
    dropFn: DropFn,
};

inner: *Inner,

/// Create an Arc from an already-allocated value
pub fn init(
    allocator: std.mem.Allocator,
    opaque_ptr: *const anyopaque,
    len: usize,
    dropFn: DropFn,
) error{OutOfMemory}!@This() {
    var inner = try allocator.create(Inner);

    inner.ref_count = std.atomic.Value(usize).init(1);
    inner.ptr = opaque_ptr;
    inner.len = len;
    inner.dropFn = dropFn;

    return .{
        .inner = inner,
    };
}

pub fn clone(self: @This()) @This() {
    _ = self.inner.ref_count.fetchAdd(1, .acq_rel);
    return self;
}

pub fn ptr(self: @This()) *const anyopaque {
    return self.inner.ptr;
}

pub fn deinit(self: @This(), allocator: std.mem.Allocator) void {
    const prev = self.inner.ref_count.fetchSub(1, .acq_rel);
    if (prev == 1) {
        self.inner.dropFn(self.inner.ptr, self.inner.len, allocator);
        allocator.destroy(self.inner);
    }
}

pub fn isUnique(self: @This()) bool {
    return self.inner.ref_count.load(.acquire) == 1;
}
