const std = @import("std");

const structures = @import("structures.zig");
const Connection = @import("Connection.zig");
const Dictionary = @import("Dictionary.zig");

const SendError = Connection.SendError;
const ParseError = @import("root.zig").ParseError;

const Mock = struct {
    client: *Connection,
    server_shutdown: ?*std.atomic.Value(bool),
    server_queue_cond: ?*std.Thread.Condition,
    server_thread: std.Thread,

    pub fn close(self: @This()) void {
        std.posix.shutdown(self.client.stream.handle, .both) catch {};
        self.client.close();
        if (self.server_shutdown) |shutdown| shutdown.store(true, .release);
        if (self.server_queue_cond) |qc| qc.signal();
        self.server_thread.join();
    }
};

pub fn start(allocator: std.mem.Allocator, server_settings: MockServerSettings) (error{
    SocketPairFailed,
    DriverError,
    ConnectionFailed,
    ProtocolViolation,
    UnsupportedVersion,
} || SendError || ParseError || std.Thread.SpawnError)!Mock {
    const c = @cImport({
        @cInclude("sys/socket.h");
    });

    var sockets: [2]c_int = undefined;
    if (c.socketpair(c.AF_UNIX, c.SOCK_STREAM, 0, &sockets) != 0)
        return error.SocketPairFailed;

    const server_stream = std.net.Stream{ .handle = sockets[0] };
    const client_stream = std.net.Stream{ .handle = sockets[1] };
    // streams/sockets are closed elsewhere

    var server_shutdown: ?*std.atomic.Value(bool) = null;
    var server_queue_cond: ?*std.Thread.Condition = null;
    const server_thread = try std.Thread.spawn(
        .{}, mockServer,
        .{
            allocator, server_stream, &server_shutdown, &server_queue_cond,
            server_settings,
        }
    );
    errdefer server_thread.join();

    var write_buffer: [1024]u8 = undefined;
    var read_buffer: [1024]u8 = undefined;

    var open_result = try Connection.openWithStream(
        allocator, client_stream,
        &write_buffer, &read_buffer,
        "Test/0.0.0", .{ .none = .{} }
    );
    defer open_result.deinit(allocator);
    
    const client = open_result.getConnection()
        orelse return error.ConnectionFailed;

    return .{
        .client = client,
        .server_shutdown = server_shutdown,
        .server_queue_cond = server_queue_cond,
        .server_thread = server_thread,
    };
}

pub const MockServerSettings = struct {
    fail_on: packed struct (u12) {
        hello: bool = false,
        logon: bool = false,
        logoff: bool = false,
        telemetry: bool = false,
        reset: bool = false,
        run: bool = false,
        discard: bool = false,
        pull: bool = false,
        begin: bool = false,
        commit: bool = false,
        rollback: bool = false,
        route: bool = false,
    } = .{},
};

fn mockServer(
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    server_shutdown: *?*std.atomic.Value(bool),
    queue_cond: *?*std.Thread.Condition,
    server_settings: MockServerSettings,
) !void {
    var write_buffer: [1024]u8 = undefined;
    var read_buffer: [1024]u8 = undefined;
    const conn = try Connection.init(
        allocator, stream,
        &write_buffer, &read_buffer,
    );
    defer {
        conn.shutdown_flag.store(true, .release);
        std.posix.shutdown(conn.stream.handle, .both) catch {};

        conn.stream.close();
        if (conn.read_thread) |rt| rt.join();

        conn.queue.deinit(allocator);
        allocator.destroy(conn);
    }
    server_shutdown.* = &conn.shutdown_flag;
    queue_cond.* = &conn.queue.cond;

    const reader: *std.io.Reader = &conn.reader.file_reader.interface;
    const writer: *std.io.Writer = &conn.writer.interface;

    _ = try reader.takeArray(20);
    try writer.writeAll(&Connection.Version.v5_6.value);
    try writer.flush();

    try conn.startReadLoop();

    while (true) {
        const message = conn.queue.pop() orelse break;
        defer allocator.free(message);

        var message_reader = std.io.Reader.fixed(message);
        var parsed = try structures.Request.parse(allocator, &message_reader);
        defer parsed.deinit(allocator);

        if (parsed == .goodbye)
            break;

        // std.debug.print("parsed {f}\n", .{parsed});

        var metadata: Dictionary = .empty;
        defer metadata.deinit(allocator);

        switch (parsed) { inline else => |_, tag| {
            if (@hasField(@TypeOf(server_settings.fail_on), @tagName((tag)))) {
                if (@field(server_settings.fail_on, @tagName(tag))) {
                    try conn.sendRawResponse(.{ .failure = .{ .metadata = metadata } });
                    continue;
                }
            }
        } }

        switch (parsed) {
            .run => {
                try metadata.map.put(allocator, "fields", .{ .list = &.{} });
                try metadata.map.put(allocator, "t_first", .{ .integer = 0 });
                try metadata.map.put(allocator, "qid", .{ .integer = 1 });
            },
            .pull, .discard => {
                try metadata.map.put(allocator, "statuses", .{ .list = &.{} });
                try metadata.map.put(allocator, "t_last", .{ .integer = 0 });
                try metadata.map.put(allocator, "db", .{ .string = "main" });
                try metadata.map.put(allocator, "type", .{ .string = "rw" });
            },
            else => {}
        }

        try conn.sendRawResponse(.{ .success = .{ .metadata = metadata } });
    }
}
