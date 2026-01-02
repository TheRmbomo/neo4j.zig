const std = @import("std");

const Message = []const u8;

shutdown: *std.atomic.Value(bool),
mutex: std.Thread.Mutex = .{},
cond: std.Thread.Condition = .{},
items: std.ArrayList(Message) = .empty,

pub fn push(self: *@This(), allocator: std.mem.Allocator, msg: Message) !void {
    self.mutex.lock();
    defer self.mutex.unlock();
    try self.items.append(allocator, msg);
    self.cond.signal();
}

pub fn pop(self: *@This()) ?Message {
    self.mutex.lock();
    defer self.mutex.unlock();

    while (self.items.items.len == 0) {
        self.cond.wait(&self.mutex);
        if (self.shutdown.load(.acquire)) return null;
    }

    return self.items.orderedRemove(0);
}

pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
    self.mutex.lock();
    defer self.mutex.unlock();

    for (self.items.items) |message| {
        allocator.free(message);
    }

    self.items.deinit(allocator);
}
