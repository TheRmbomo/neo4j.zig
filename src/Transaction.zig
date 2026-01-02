const std = @import("std");

const Arc = @import("Arc.zig");
const Dictionary = @import("Dictionary.zig");

const Connection = @import("Connection.zig");
const SendError = Connection.SendError;
const ParseError = @import("root.zig").ParseError;

const mock = @import("mock.zig");
const structures = @import("structures.zig");

const Response = @import("Response.zig");

connection: *Connection,

// TODO Implement Bolt v5.8
// Resolved user’s home database that the transaction will run into. The field is only present if the client did not explicitly provide a database to start the transaction for
// db: ?[]const u8,

closed: bool = false,
rolled_back: bool = false,

pub const Type = enum { implicit, explicit };

pub const Data = union(Type) {
    /// "db" field is in implicit type in Bolt 5.8
    implicit,
    explicit: struct {
        /// Specifies the server assigned statement ID to reference the server side result-set
        query_id: i64,
    }
};

pub const TransactionError = error{TransactionClosed} || SendError || ParseError;

// High-level call to RUN a query and PULL all results
// Uses default metadata (database, user, etc.)
pub fn query(
    self: *@This(),
    query_string: []const u8,
    /// parameters: may be either a neo4j.Dictionary or a custom struct
    parameters: anytype,
) TransactionError!Response.ResultStream {
    if (self.closed) return error.TransactionClosed;
    return self.connection.queryExtra(
        query_string, parameters,
        .{}, .explicit
    ) catch |e| switch (e) {
        error.InTransaction => unreachable,
        else => |other| other
    };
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
) TransactionError!Response.ResultStream {
    if (self.closed) return error.TransactionClosed;
    return self.connection.queryExtra(
        query_string,
        parameters,
        metadata,
        .explicit,
    );
}

/// Call to RUN a query. Caller is required to PULL or DISCARD results
/// Uses default metadata (database, user, etc.)
pub fn run(
    self: *@This(),
    query_string: []const u8,
    /// parameters: may be either a neo4j.Dictionary or a custom struct
    parameters: anytype,
) TransactionError!Response.Run {
    if (self.closed) return error.TransactionClosed;
    return Response.Run.run(
        self.connection,
        query_string, parameters,
        .{}, .explicit,
    ) catch |e| switch (e) {
        error.InTransaction => unreachable,
        else => |other| other
    };
}

/// Call to RUN a query. Caller is required to PULL or DISCARD results
pub fn runExtra(
    self: *@This(),
    query_string: []const u8,
    /// parameters: may be either a neo4j.Dictionary or a custom struct
    parameters: anytype,
    /// `metadata` Set explicit database, user impersonation, etc.
    /// default: .{}
    metadata: structures.QueryMetadata,
) TransactionError!Response.Run {
    if (self.closed) return error.TransactionClosed;
    return self.connection.runExtra(
        query_string, parameters,
        metadata, .explicit,
    ) catch |e| switch (e) {
        error.InTransaction => unreachable,
        else => |other| other
    };
}

pub fn commit(self: *@This()) TransactionError!Response {
    if (self.closed) return error.TransactionClosed;

    self.closed = true;
    const response = try self.connection.send(.commit);
    if (response.summary.inner == .success) self.connection.in_transaction = false;
    return response;
}

pub fn rollback(self: *@This()) TransactionError!Response {
    if (self.closed) return error.TransactionClosed;

    self.closed = true;
    self.rolled_back = true;

    const response = try self.connection.send(.rollback);
    if (response.summary.inner == .success) self.connection.in_transaction = false;
    return response;
}

test "transaction" {
    const allocator = std.testing.allocator;

    const tests: []const mock.MockServerSettings = &.{
        .{},
        .{ .fail_on = .{ .hello = true } },
        .{ .fail_on = .{ .logon = true } },

        .{ .fail_on = .{ .begin = true } },
        .{ .fail_on = .{ .begin = true, .reset = true } },

        .{ .fail_on = .{ .run = true } },
        .{ .fail_on = .{ .run = true, .reset = true } },

        .{ .fail_on = .{ .pull = true, .discard = true } },
        .{ .fail_on = .{
            .pull = true, .discard = true, .reset = true
        } },

        .{ .fail_on = .{ .commit = true, .rollback = true } },
        .{ .fail_on = .{
            .commit = true, .rollback = true, .reset = true
        } },
    };

    for (tests) |t| {
        const mock_client = mock.start(allocator, t) catch |e| switch (e) {
            error.ConnectionFailed => continue,
            else => |other| return other
        };
        defer mock_client.close();

        const connection = mock_client.client;

        var tx_result = try connection.startTransaction(.{});
        defer tx_result.deinit(allocator);

        const tx = tx_result.getTransaction()
            orelse continue;
        errdefer e: {
            var rollback_response = tx.rollback() catch break :e;
            rollback_response.deinit(allocator);
        }

        var query_response = try tx.query(
            "MATCH (n) RETURN n LIMIT 10",
            .{}
        );
        defer query_response.deinit(allocator);

        var run_response = try tx.run("MATCH (n) WHERE n.content = \"never\" DELETE n FINISH", .{});
        defer run_response.deinit(allocator);

        if (run_response.getSuccess()) |success| s: {
            var discard_response = try success.discardRest() orelse break :s;
            defer discard_response.deinit(allocator);
        }

        var commit_response = try tx.commit();
        commit_response.deinit(allocator);
    }
}

