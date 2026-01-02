//! Example for Neo4J.zig driver
//! This will attempt to connect to a local Neo4J server using environment variables NEO4J_USER and NEO4J_PASSWORD, or the default "neo4j"/"neo4j", for ease of use and demonstration.
//! This only MATCHes data with explicit limits and does not modify data, however caution should always be exercised before running code.

const std = @import("std");

const neo4j = @import("neo4j");

pub fn main() !void {
    var dba = std.heap.DebugAllocator(.{}).init;
    defer _ = dba.deinit();
    const allocator = dba.allocator();

    // # Initialization

    var write_buf: [4096]u8 = undefined;
    var read_buf: [4096]u8 = undefined;

    // Replace with your own environment variables or otherwise source your authentication.

    var principal_allocated = true;
    const principal = std.process.getEnvVarOwned(allocator, "NEO4J_USER") catch |e| switch (e) {
        error.EnvironmentVariableNotFound => env: {
            principal_allocated = false;
            break :env "neo4j";
        },
        else => |other| return other
    };
    defer if (principal_allocated) allocator.free(principal);

    var credentials_allocated = true;
    const credentials = std.process.getEnvVarOwned(allocator, "NEO4J_PASSWORD") catch |e| switch (e) {
        error.EnvironmentVariableNotFound => env: {
            credentials_allocated = false;
            break :env "neo4j";
        },
        else => |other| return other
    };
    defer if (credentials_allocated) allocator.free(credentials);

    const user_agent = "example/0.1.0";
    var open_result = neo4j.Connection.open(
        allocator,
        "localhost", 7687,
        &write_buf,
        &read_buf,
        user_agent,
        .{ .basic = .{
            .principal = principal,
            .credentials = credentials,
        } }
    ) catch |e| {
        std.debug.print("Failed to connect to Neo4j server\n", .{});
        return e;
    };
    defer open_result.deinit(allocator);

    const connection = open_result.debugGetConnection()
        orelse return error.FailedToConnect;

    std.debug.print("Connected to Neo4j server\n", .{});

    defer {
        connection.close();
        std.debug.print("Disconnected from Neo4j server\n", .{});
    }

    // # Standard query (RUN + PULL all records)

    {
        var query_result = try connection.query(
            "MATCH (n) RETURN n LIMIT 5",
            .empty
        );
        defer query_result.deinit(allocator);
        std.debug.print("Query 1: {f}\n", .{query_result});
    }

    // explicit RUN + PULL

    query2: {
        var query_result = try connection.runExtra(
            "MATCH (p:People) WHERE p.firstName = $first_name RETURN p LIMIT 25",
            .{ .first_name = "Mark" },
            .{
                .mode = .read_only,
            },
            .implicit,
        );
        defer query_result.deinit(allocator);

        const success = query_result.debugGetSuccess()
            orelse return error.QueryFailed;

        var i: usize = 0;
        while (try success.pullNextN(5)) |_r| {
            defer i += 1;

            var result = _r;
            defer result.deinit(allocator);
            std.debug.print("Query 2 Pull Response: {f}\n", .{result});
        }

        var discard_response = try success.discardRest()
            orelse break :query2;
        defer discard_response.deinit(allocator);
    }

    // # Explicit transaction
    
    transaction: {
        var tx_response = try connection.startTransaction(.{});
        // This will not close the transaction and is to ensure the program must handle closing
        // explicitly and cannot continue running while a transaction hasn't been closed.
        defer tx_response.deinit(allocator);

        var tx = tx_response.debugGetTransaction()
            orelse return error.StartTransactionFailed;

        errdefer rollback: {
            std.debug.print("Rollback\n", .{});

            var rollback_response = tx.rollback()
                // Already in a failure state so just exit
                catch break :rollback;
            defer rollback_response.deinit(allocator);

            switch (rollback_response.summary.inner) {
                // rollback success has no expected metadata as of Bolt v5.6
                .success => {},
                .failure => |f| {
                    _ = f;
                    // ... process failure metadata
                },
            }
        }

        var parameters = neo4j.Dictionary{};
        defer parameters.deinit(allocator);

        try parameters.map.put(allocator, "type", .{ .string = "reply" });

        var run_response = try tx.runExtra(
            "MATCH (m:Message {type: $type}) RETURN m LIMIT 25",
            parameters,
            .{ .mode = .read_only },
        );
        defer run_response.deinit(allocator);

        const run = run_response.debugGetSuccess()
            orelse return error.QueryError;

        var pull_response = try run.pullNextN(8)
            orelse return error.MissingResults;
        defer pull_response.deinit(allocator);

        const pull_success = pull_response.debugGetSuccess()
            orelse break :transaction;

        // Process pull results
        std.debug.print("Transaction Pull Response: {f}\n", .{pull_response});

        switch (pull_success.*) {
            .has_more => |hm| {
                _ = hm;
                // ...
            },
            .data => |data| {
                _ = data;
                // ...
            },
        }

        var discard_response = try run.discardRest();
        if (discard_response) |*r| {
            _ = r.debugFailure();
            r.deinit(allocator);
            break :transaction;
        }

        // ... make changes to the database (CREATE, MERGE, DELETE, etc.)

        var commit_response = try tx.commit();
        defer commit_response.deinit(allocator);
    }
}
