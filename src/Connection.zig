const std = @import("std");
const builtin = @import("builtin");

const lib = @import("lib");

const ParseError = @import("root.zig").ParseError;

const Arc = @import("Arc.zig");
const MessageQueue = @import("MessageQueue.zig");

const Data = @import("data.zig").Data;
const Dictionary = @import("Dictionary.zig");

const mock = @import("mock.zig");
const structures = @import("structures.zig");
const serializing = @import("serializing.zig");
const formatting = @import("formatting.zig");

const Response = @import("Response.zig");
const Transaction = @import("Transaction.zig");
pub const Version = @import("Version.zig");

// const VarIntByte = packed struct {
//     next: bool,
//     value: u7,
// };

allocator: std.mem.Allocator,
stream: std.net.Stream,
version: Version,

write_buffer: []u8,
read_buffer: []u8,

writer: std.net.Stream.Writer,
reader: std.net.Stream.Reader,

queue: MessageQueue,
read_ready: ReaderReady = .{},
shutdown_flag: std.atomic.Value(bool),
read_thread: ?std.Thread = null,

in_transaction: bool = false,

const Connection = @This();

pub const OpenResult = union(structures.Summary.Type) {
    success: *Connection,
    failure: Failure,

    pub fn getConnection(self: *@This()) ?*Connection {
        return switch (self.*) {
            .success => |c| c,
            .failure => null,
        };
    }

    pub fn debugGetConnection(self: *@This()) ?*Connection {
        return switch (self.*) {
            .success => |c| c,
            .failure => |f| {
                switch (builtin.mode) {
                    .Debug => std.debug.print("Open Failure: {f}\n", .{f}),
                    else => {},
                }
                return null;
            },
        };
    }

    /// Connection is guaranteed to be closed upon `open` failure.
    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.*) {
            .success => {},
            .failure => |*f| {
                f.metadata.deinit(allocator);
                f.arc.deinit(allocator);
                // f.deinit(allocator);
            }
        }
    }
};

pub const Failure = struct {
    arc: Arc,
    metadata: Dictionary,

    // pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
    //     self.metadata.deinit(allocator);
    //     self.arc.deinit(allocator);
    // }

    pub fn format(self: @This(), writer: *std.io.Writer) !void {
        return formatting.value(self.metadata, writer, null);
    }
};

/// Primary method to open a Neo4j connection to a known host address/port over TCP
pub fn open(
    allocator: std.mem.Allocator,

    /// e.g. "localhost" or "x.x.x.x" or "www.example.com"
    address: []const u8,

    /// Neo4J's default port is 7687
    port: u16,

    write_buffer: []u8,
    read_buffer: []u8,

    /// For Neo4J to identify your application
    /// As per Bolt protocol, it should follow the format "Name/Version"
    /// e.g. "my-app/0.1.0"
    user_agent: []const u8,

    auth: structures.Logon.Auth,
) (OpenError || std.net.TcpConnectToHostError)!OpenResult {
    const tcp = try std.net.tcpConnectToHost(allocator, address, port);
    errdefer tcp.close();

    return openWithStream(
        allocator, tcp,
        write_buffer, read_buffer,
        user_agent, auth,
    );
}

pub const OpenError = (
    error{DriverError, UnsupportedVersion}
    || SendError || ParseError || std.Thread.SpawnError
);

/// Alternative method to open a Neo4j connection with an already existing Stream
pub fn openWithStream(
    allocator: std.mem.Allocator,

    stream: std.net.Stream,

    write_buffer: []u8,
    read_buffer: []u8,

    /// For Neo4J to identify your application
    /// As per Bolt protocol, it should follow the format "Name/Version"
    /// e.g. "my-app/0.1.0"
    user_agent: []const u8,

    auth: structures.Logon.Auth,
) OpenError!OpenResult {
    const self = try init(
        allocator, stream,
        write_buffer, read_buffer,
    );
    errdefer self.queue.deinit(allocator);

    // Connection handshake

    const writer = &self.writer.interface;
    const reader = &self.reader.file_reader.interface;

    // Identification
    writer.writeAll(&[4]u8{ 0x60, 0x60, 0xB0, 0x17 }) catch return error.ConnectionError;
    writer.flush() catch return error.ConnectionError;

    // Suggest 4 versions to use to server (big-endian)
    // May use a zero value as a placeholder for less than four versions.
    
    // writer.writeAll(&Version.v5_7.value) catch return error.ConnectionError;
    writer.writeAll(&Version.v5_6.value) catch return error.ConnectionError;
    // writer.writeAll(&Version.v5_4.value) catch return error.ConnectionError;
    // writer.writeAll(&Version.manifest_v1.value) catch return error.ConnectionError;
    writer.writeAll(&Version.none.value) catch return error.ConnectionError;
    writer.writeAll(&Version.none.value) catch return error.ConnectionError;
    writer.writeAll(&Version.none.value) catch return error.ConnectionError;

    writer.flush() catch return error.ConnectionError;

    var server_version: Version = .{ .value = (
        reader.takeArray(4) catch return error.ConnectionError
    ).* };
    if (std.mem.eql(u8, &server_version.value, &Version.none.value)) {
        return error.UnsupportedVersion;
    }

    // TODO: Test Manifest Connection
    // if (std.mem.eql(u8, &server_version.value, &Version.manifest_v1.value)) {
        // server_version = try self.connectManifestV1(allocator);
    // }

    self.version = server_version;

    // Read Thread Initialization

    try self.startReadLoop();
    errdefer {
        self.shutdown_flag.store(true, .release);
        if (self.read_thread) |rt| rt.join();
    }

    // Connection initialization

    const platform = try getPlatformName(allocator);
    defer allocator.free(platform);

    var hello_response = self.send(.{ .hello = .{ .fields = .{
        .user_agent = user_agent,
        .bolt_agent = .{
            .product = lib.name ++ ".zig/" ++ lib.version,
            .platform = platform,
            .language = "zig/" ++ builtin.zig_version_string,
            .language_details = @tagName(builtin.zig_backend),
        }
    } } }) catch |e| switch (e) {
        error.ConnectionError => return error.ConnectionError,

        error.InvalidUTF8,
        error.DataTooLong,
        error.MissingField
            => return error.DriverError,

        else => |other| return other
    };

    switch (hello_response.summary.inner) {
        .success => hello_response.deinit(allocator),
        .failure => |f| {
            defer self.close();
            return .{ .failure = .{
                .arc = hello_response.summary.arc,
                .metadata = f.metadata,
            } };
        },
    }
    
    var logon_response = self.send(.{ .logon = .{ .auth = auth } }) catch |e| switch (e) {
        error.ConnectionError => return error.ConnectionError,
        error.InvalidUTF8,
        error.DataTooLong,
        error.MissingField
            => return error.DriverError,
        else => |other| return other
    };
    defer logon_response.deinit(allocator);

    errdefer self.sendRaw(.goodbye) catch {};

    return switch (logon_response.summary.inner) {
        .success => return .{ .success = self },
        .failure => |f| {
            // A logon failure doesn't need to result in connection termination, and logon may be retried,
            // But that isn't implemented here.
            defer self.close();
            return .{ .failure = .{
                .arc = logon_response.summary.arc.clone(),
                .metadata = f.metadata,
            } };
        },
    };
}

/// Does not handshake with server, login, or start the read thread
/// Most cases will want to use `open` or `openWithStream` instead.
/// `version` is left undefined and is illegal to be read from without being set.
pub fn init(
    allocator: std.mem.Allocator,
    stream: std.net.Stream,
    write_buffer: []u8,
    read_buffer: []u8,
) error{OutOfMemory}!*@This() {
    const self = try allocator.create(@This());
    self.* = .{
        .allocator = allocator,
        .stream = stream,
        .version = undefined,
        .write_buffer = write_buffer,
        .read_buffer = read_buffer,
        .writer = stream.writer(write_buffer),
        .reader = stream.reader(read_buffer),

        .shutdown_flag = .init(false),
        .queue = undefined,
    };
    self.queue = .{ .shutdown = &self.shutdown_flag };
    return self;
}

/// Used to start read loop outside of the typical `open[WithStream]` implementation.
/// Primarily used for server mocking
pub fn startReadLoop(self: *@This()) std.Thread.SpawnError!void {
    self.read_thread = try std.Thread.spawn(.{}, readLoop, .{
        self.allocator,
        &self.reader.file_reader.interface,
        &self.queue,
        &self.read_ready,
        &self.shutdown_flag,
    });

    self.read_ready.mutex.lock();
    while (!self.read_ready.ready) {
        self.read_ready.cond.wait(&self.read_ready.mutex);
    }
    self.read_ready.mutex.unlock();
}

fn readLoop(
    allocator: std.mem.Allocator,
    reader: *std.io.Reader,
    queue: *MessageQueue,
    ready: *ReaderReady,
    shutdown: *std.atomic.Value(bool),
) error{OutOfMemory, ReadFailed, WriteFailed, EndOfStream}!void {
    var in_message = false;

    var writer: std.io.Writer.Allocating = .init(allocator);
    defer writer.deinit();

    ready.mutex.lock();
    ready.ready = true;
    ready.cond.signal();
    ready.mutex.unlock();

    while (!shutdown.load(.acquire)) {
        const chunk_size = reader.takeInt(u16, .big)
            catch break;

        if (chunk_size == 0) {
            if (in_message) {
                in_message = false;
                var array_list = writer.toArrayList();
                const message = try array_list.toOwnedSlice(allocator);
                errdefer allocator.free(message);
                try queue.push(allocator, message);
            } else continue;
        } else {
            in_message = true;
            try reader.streamExact(&writer.writer, chunk_size);
        }
    }
}

/// High-level call to RUN a query and PULL all results
/// Uses default metadata (database, user, etc.) and runs an implicit transaction
pub fn query(
    self: *@This(),
    query_string: []const u8,
    /// parameters: may be either a neo4j.Dictionary or a custom struct
    parameters: anytype,
) Response.RunError!Response.ResultStream {
    return self.queryExtra(
        query_string, parameters,
         .{}, .implicit,
    );
}

/// High-level call to RUN a query and PULL all results
pub fn queryExtra(
    self: *@This(),
    query_string: []const u8,
    /// parameters: may be either a neo4j.Dictionary or a custom struct
    parameters: anytype,
    /// `metadata` Set explicit database, user impersonation, etc.
    /// default: .{}
    metadata: structures.QueryMetadata,
    transaction_type: Transaction.Type,
) Response.RunError!Response.ResultStream {
    var response = try Response.Run.run(
        self, query_string, parameters,
        metadata, transaction_type,
    );

    return switch (response.inner) {
        .success => |*s| {
            defer response.deinit(self.allocator);
            return try s.pullRest() orelse unreachable;
        },
        .failure => |f| .{
            .details = &.{},
            .summary = .{
                .arc = response.arc,
                .inner = .{ .failure = f },
            },
        },
    };
}

pub fn queryIf(comptime condition: []const u8, comptime query_string: []const u8) []const u8 {
    return "FOREACH (_ IN CASE WHEN " ++ condition ++ " THEN [1] ELSE [] END | " ++ query_string ++ ")";
}

/// Call to RUN a query
/// Caller is required to PULL or DISCARD results
/// Uses default metadata (database, user, etc.) and runs an implicit transaction
pub fn run(
    self: *@This(),
    query_string: []const u8,
    /// parameters: may be either a neo4j.Dictionary or a custom struct
    parameters: anytype,
) Response.RunError!Response.Run {
    return .run(
        self,
        query_string, parameters,
        .{}, .implicit,
    );
}

/// Call to RUN a query. Caller is required to PULL or DISCARD results
pub fn runExtra(
    self: *Connection,
    query_string: []const u8,
    /// parameters: may be either a neo4j.Dictionary or a custom struct
    parameters: anytype,
    /// `metadata` Set explicit database, user impersonation, etc.
    /// default: .{}
    metadata: structures.QueryMetadata,
    transaction_type: Transaction.Type
) Response.RunError!Response.Run {
    return .run(
        self,
        query_string, parameters,
        metadata, transaction_type,
    );
}

pub const StartTransactionResponse = union(structures.Summary.Type) {
    success: Transaction,
    failure: Failure,

    pub fn getTransaction(self: *@This()) ?*Transaction {
        return switch (self.*) {
            .success => |*s| s,
            .failure => null,
        };
    }

    /// Prints failure metadata to stderr
    pub fn debugGetTransaction(self: *@This()) ?*Transaction {
        return switch (self.*) {
            .success => |*s| s,
            .failure => |f| {
                switch (builtin.mode) {
                    .Debug => std.debug.print("Start Transaction Failure: {f}\n", .{f}),
                    else => {},
                }
                return null;
            },
        };
    }
    
    /// Does not close the Transaction. Will panic if the transaction has not been closed.
    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.*) {
            .success => |tx| if (!tx.closed)
                @panic("Transaction has not been closed with either commit or rollback."),
            .failure => |*f| {
                f.metadata.deinit(allocator);
                f.arc.deinit(allocator);
                // f.deinit(allocator)
            },
        }
    }
};

/// Starts an explicit transaction
/// Run query/run and pull/discard from the returned transaction
/// Call commit or rollback to close the transaction. Remember to clean up resources from returned responses
pub fn startTransaction(
    self: *@This(),
    /// `metadata` Set explicit database, user impersonation, etc.
    /// default: .{}
    metadata: structures.QueryMetadata,
) (SendError || ParseError)!StartTransactionResponse {
    var response = try self.send(.{ .begin = .{ .extra = metadata } });

    return switch (response.summary.inner) {
        .success => {
            // No expected success metadata for Bolt v5.6
            response.deinit(self.allocator);
            self.in_transaction = true;
            return .{ .success = .{ .connection = self } };
        },
        .failure => |*f| {
            // No expected details for BEGIN
            response.deinitDetails(self.allocator);
            return .{ .failure = .{
                .arc = response.summary.arc,
                .metadata = f.metadata,
            } };
        },
    };
}

pub const SendError = error{
    ConnectionError,
    InvalidUTF8,
    DataTooLong,
};

/// Low-level method to send a Request structure as per the Bolt protocol and
/// receive all details and summary of the response.
pub fn send(self: *@This(), request: structures.Request) (SendError || ParseError)!Response {
    try self.sendRaw(request);
    const r = self.receiveResponse() catch |e| switch (e) {
        error.Reset => {
            var reset_response = try self.send(.reset);
            defer reset_response.deinit(self.allocator);

            switch (reset_response.summary.inner) {
                .success => {
                    return self.send(request);
                },
                .failure => {
                    return error.ConnectionError;
                },
            }
        },
        else => |rest| rest
    };
    return r;
}

/// Low-level function that serializes a request and writes it onto the stream
fn sendRaw(self: *@This(), request: structures.Request) SendError!void {
    const writer: *std.io.Writer = &self.writer.interface;
    var serialized_bytes = std.io.Writer.Allocating.init(self.allocator);
    defer serialized_bytes.deinit();
    const serialized_writer = &serialized_bytes.writer;

    request.serialize(serialized_writer) catch |e| switch (e) {
        error.WriteFailed => return error.ConnectionError,
        else => |el| return el
    };

    writeChunkedMessage(writer, serialized_writer.buffered()) catch |e| switch (e) {
        error.WriteFailed => return error.ConnectionError,
    };
}

/// Low-level function that serializes a response and writes it onto the stream
/// Used for mocking server responses
pub fn sendRawResponse(self: *@This(), response: structures.Response) SendError!void {
    const writer: *std.io.Writer = &self.writer.interface;
    var serialized_bytes = std.io.Writer.Allocating.init(self.allocator);
    defer serialized_bytes.deinit();
    const serialized_writer = &serialized_bytes.writer;

    response.serialize(serialized_writer) catch |e| switch (e) {
        error.WriteFailed => return error.ConnectionError,
        else => |el| return el
    };

    writeChunkedMessage(writer, serialized_writer.buffered()) catch |e| switch (e) {
        error.WriteFailed => return error.ConnectionError,
    };
}

fn receiveResponse(self: *@This()) (
    error{ConnectionError, Reset, OutOfMemory}
    || SendError || ParseError
)!Response {
    var details = std.ArrayList(structures.Detail).empty;
    defer details.deinit(self.allocator);
    errdefer for (details.items) |*detail| detail.deinit(self.allocator);  

    var summary: structures.Summary = undefined;
    while (true) {
        var message_owned = false;
        const message = self.queue.pop() orelse return error.ConnectionError;
        errdefer if (!message_owned) self.allocator.free(message);

        const arc: Arc = try Arc.init(
            self.allocator,
            @ptrCast(message),
            message.len,
            Arc.dropString,
        );
        errdefer arc.deinit(self.allocator);
        message_owned = true;

        var reader = std.io.Reader.fixed(message);
        var response_structure = try structures.Response.parse(
            self.allocator,
            &reader,
        );
        errdefer response_structure.deinit(self.allocator);

        switch (response_structure) {
            // Detail messages

            .record => |r| {
                try details.append(self.allocator, .{
                    .arc = arc,
                    .record = r,
                });
            },

            // Summary messages

            .success => |s| {
                summary = .{
                    .arc = arc,
                    .inner = .{ .success = s },
                };
                break;
            },
            .failure => |f| {
                summary = .{
                    .arc = arc,
                    .inner = .{ .failure = f },
                };
                break;
            },
            .ignored => {
                response_structure.deinit(self.allocator);
                return error.Reset;
            },
        }
    }

    return .{
        .details = try details.toOwnedSlice(self.allocator),
        .summary = summary,
    };
}

const ReaderReady = struct {
    mutex: std.Thread.Mutex = .{},
    cond: std.Thread.Condition = .{},
    ready: bool = false,
};

const max_chunk_size = std.math.maxInt(u16);
fn writeChunkedMessage(writer: *std.io.Writer, bytes: []const u8) error{WriteFailed}!void {
    for (0..@divFloor(bytes.len +| max_chunk_size -| 1, max_chunk_size)) |c| {
        const start = c*max_chunk_size;
        const end = @min(bytes.len - start, (c+1)*max_chunk_size);
        const size: u16 = @intCast(end - start);
        try writer.writeInt(u16, size, .big);
        try writer.writeAll(bytes[start..end]);
    }

    try writer.writeAll(&.{ 0x00, 0x00 });
    try writer.flush();
}

// TODO: Implement Bolt v5.7 and test Manifest Connection
// fn connectManifestV1(self: *@This(), allocator: std.mem.Allocator) !Version {
//     const writer = &self.writer.interface;
//     const reader = &self.reader.file_reader.interface;
//
//     var version_list = std.ArrayList(Version).empty;
//     defer version_list.deinit(allocator);
//
//     const n = try self.receiveVarInt(u64);
//     if (n == 0) return error.InvalidManifest;
//
//     var version: Version = undefined;
//     for (0..n) |_| {
//         try reader.readSliceAll(&version.value);
//         try version_list.append(allocator, version);
//     }
//
//     // Server-suggested capabilities
//     // const capabilities = try self.receiveVarInt(u64);
//
//     // Select a version
//     try writer.writeAll(&version_list.items[0].value);
//
//     // Capabilities - Unimplemented
//     try writer.writeAll(&.{ 0x00 });
//     try writer.flush();
//
//     return version_list.items[0];
// }

/// Gracefully shuts down the stream and cleans up resources
pub fn close(self: *@This()) void {
    self.shutdown_flag.store(true, .release);

    // Server doesn't reply to a goodbye
    self.sendRaw(.goodbye) catch {};
    self.stream.close();

    if (self.read_thread) |rt| rt.join();

    self.queue.deinit(self.allocator);

    self.allocator.destroy(self);
}

// TODO: Implement Bolt v5.7
// fn receiveVarInt(self: *@This(), comptime T: type) !T {
//     const reader = &self.reader.file_reader.interface;
//
//     var x: T = 0;
//     var n: usize = 0;
//
//     var byte: VarIntByte = undefined;
//     while (true) : (n += 1) {
//         try reader.readSliceAll(@ptrCast(&byte.value));
//         const bits = @bitSizeOf(@FieldType(VarIntByte, "value"));
//         x += try std.math.shlExact(T, byte.value, @intCast(n * bits));
//         if (!byte.next) break;
//     }
//
//     return x;
// }

// fn receiveVarIntAllocSlice(self: *@This(), allocator: std.mem.Allocator) []VarIntByte {
//     const reader = self.reader.file_reader.interface;
//
//     var list = std.ArrayList(VarIntByte).empty;
//
//     const byte: VarIntByte = undefined;
//     while (true) {
//         try reader.readSliceAll(&byte);
//         list.append(allocator, byte);
//         if (!byte.next) break;
//     }
//
//     return list.toOwnedSlice(allocator);
// }

extern "kernel32" fn GetNativeSystemInfo(
    lpSystemInfo: *std.os.windows.SYSTEM_INFO,
) callconv(.winapi) void;

fn getPlatformName(allocator: std.mem.Allocator) ![]const u8 {
    if (builtin.os.tag == .windows) {
        const windows = std.os.windows;

        var ver: windows.OSVERSIONINFOW = undefined;
        ver.dwOSVersionInfoSize = @sizeOf(windows.OSVERSIONINFOW);

        const ntdll = windows.ntdll;
        if (ntdll.RtlGetVersion(&ver) != 0)
            return error.VersionFailed;

        var info: windows.SYSTEM_INFO = undefined;
        GetNativeSystemInfo(&info);

        const machine = switch (info.anon1) {
            .anon2 => |anon2| switch (anon2.wProcessorArchitecture) {
                0 => "x86",
                5 => "arm",
                6 => "ia64",
                9 => "x86_64",
                12 => "aarch64",
                else => "unknown",
            },
            else => "unknown",
        };

        return std.fmt.allocPrint(allocator, "{s} {d}.{d}.{d}; {s}", .{
            "Windows",
            ver.dwMajorVersion, ver.dwMinorVersion, ver.dwBuildNumber,
            machine,
        });
    }

    const uname = std.posix.uname();
    return std.fmt.allocPrint(allocator, "{s} {s}; {s}", .{
        std.mem.span((&uname.sysname).ptr),
        std.mem.span((&uname.release).ptr),
        std.mem.span((&uname.machine).ptr),
    });
}
