//! Caller must deinit Response memory

const std = @import("std");
const builtin = @import("builtin");

const Arc = @import("Arc.zig");

const Dictionary = @import("Dictionary.zig");
const Connection = @import("Connection.zig");

const SendError = Connection.SendError;
const ParseError = @import("root.zig").ParseError;

const structures = @import("structures.zig");
const any_value = @import("value.zig");
const formatting = @import("formatting.zig");

const Transaction = @import("Transaction.zig");

const Response = @This();

details: []structures.Detail,
summary: structures.Summary,

pub fn succeeded(self: @This()) bool {
    return switch (self.summary.inner) {
        .success => true,
        .failure => false,
    };
}

pub fn getSuccess(self: *@This()) ?*structures.Success {
    return switch (self.summary.inner) {
        .success => |*s| s,
        .failure => null,
    };
}

/// Prints failure metadata to stderr
pub fn debugGetSuccess(self: *@This()) ?*structures.Success {
    return switch (self.summary.inner) {
        .success => |*s| s,
        .failure => |f| {
            switch (builtin.mode) {
                .Debug => std.debug.print("Response Failure: {f}\n", .{f}),
                else => {},
            }
            return null;
        },
    };
}

/// Returns true for failure and prints failure metadata to stderr
pub fn debugFailure(self: @This()) bool {
    return switch (builtin.mode) {
        .Debug => switch (self.summary.inner) {
            .success => false,
            .failure => |f| {
                std.debug.print("Response Failure: {f}\n", .{f});
                return true;
            },
        },
        else => !self.succeeded()
    };
}

pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
    self.deinitDetails(allocator);
    self.summary.deinit(allocator);
}

pub fn deinitDetails(self: *@This(), allocator: std.mem.Allocator) void {
    for (self.details) |*detail| detail.deinit(allocator);
    allocator.free(self.details);
}

pub fn format(self: @This(), writer: *std.io.Writer) !void {
    for (self.details) |detail| try writer.print("[record]: {f}\n", .{detail});
    try writer.print("[{s}]: {f}", .{@tagName(self.summary.inner), self.summary});
}

//

pub const RunError = error{InTransaction} || SendError || ParseError;

pub const Run = struct {
    arc: Arc,
    inner: union(structures.Summary.Type) {
        success: Success,
        failure: structures.Failure,
    },

    /// Call to RUN a query. Caller is required to PULL or DISCARD results
    pub fn run(
        connection: *Connection,
        query_string: []const u8,
        /// parameters: may be either a neo4j.Dictionary or a custom struct
        parameters: anytype,
        /// `metadata` Set explicit database, user impersonation, etc.
        /// default: .{}
        metadata: structures.QueryMetadata,
        transaction_type: Transaction.Type
    ) RunError!@This() {
        if (connection.in_transaction and transaction_type == .implicit)
            return error.InTransaction;

        comptime var parameters_allocated: bool = false;

        var parameter_map: Dictionary = switch (@TypeOf(parameters)) {
            Dictionary => parameters,
            else => |T| switch (@typeInfo(T)) {
                .enum_literal => @field(Dictionary, @tagName(parameters)),
                .@"struct" => |struct_info| d: {
                    parameters_allocated = true;
                    break :d try Dictionary.fromStruct(
                               connection.allocator,
                               parameters,
                               struct_info,
                           );
                       },
                       else => @compileError("parameters must be a neo4j.Dictionary or a struct map. Got " ++ @typeName(T)),
            }
        };

        defer if (parameters_allocated) {
            parameter_map.deinit(connection.allocator);
        };
        var response = try connection.send(.{ .run = .{
            .query = query_string,
            .parameters = parameter_map,
            .extra = metadata,
        } });

        // No detail messages should be returned.
        response.deinitDetails(connection.allocator);
        errdefer response.summary.deinit(connection.allocator);

        return .{
            .arc = response.summary.arc,
            .inner = switch (response.summary.inner) {
                .success => |*s| .{ .success = try .fromRunSuccess(connection, s, transaction_type) },
                .failure => |f| .{ .failure = f },
            },
        };
    }

    pub fn getSuccess(self: *@This()) ?*Success {
        return switch (self.inner) {
            .success => |*s| s,
            .failure => null,
        };
    }

    /// Prints failure metadata to stderr
    pub fn debugGetSuccess(self: *@This()) ?*Success {
        return switch (self.inner) {
            .success => |*s| s,
            .failure => |f| {
                switch (builtin.mode) {
                    .Debug => std.debug.print("Run Failure: {f}\n", .{f}),
                    else => {},
                }
                return null;
            },
        };
    }

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.inner) {
            .success => |*s| {
                const alc = s.connection.allocator;
                alc.free(s.fields);
                s.metadata.deinit(alc);
            },
            .failure => |*f| f.metadata.deinit(allocator),
        }
        self.arc.deinit(allocator);
    }

    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        switch (self.inner) {
            .success => |s| {
                try writer.writeAll("<Run Success> [");
                for (s.fields) |field| try writer.print("{s}, ",.{field});
                writer.undo(2);
                try writer.print("] {f}", .{s.metadata});
            },
            .failure => |f| try f.format(writer)
        }
    }

    pub const Success = struct {
        connection: *Connection,
        fields: []const []const u8,
        /// The approximate timestamp, relative to UTC 1970-01-01 and specified in ms, at which the first record in the result stream is available
        /// null = no records left
        results_available: ?i64,
        data: Transaction.Data,
        /// Extra metadata in the response,
        metadata: Dictionary,

        pub fn fromRunSuccess(
            connection: *Connection,
            success: *structures.Success,
            transaction_type: Transaction.Type,
        ) ParseError!@This() {
            const allocator = connection.allocator;

            const fields = if (success.metadata.map.fetchSwapRemove("fields")) |entry| switch (entry.value) {
                .list => |list| l: {
                    const new_list = try allocator.alloc([]const u8, list.len);
                    errdefer allocator.free(new_list);

                    for (new_list, list) |*field, data| switch (data) {
                        .string => |str| field.* = str,
                        else => return error.ProtocolViolation
                    };

                    allocator.free(list);
                    break :l new_list;
                },
                else => return error.ProtocolViolation
            } else return error.ProtocolViolation;
            errdefer allocator.free(fields);

            return .{
                .connection = connection,
                .fields = fields,
                .results_available = if (success.metadata.map.fetchSwapRemove("t_first")) |entry| switch (entry.value) {
                    .integer => |i| when: {
                        const now = std.time.milliTimestamp();
                        break :when now + i;
                    },
                    else => return error.ProtocolViolation
                } else return error.ProtocolViolation,
                .data = switch (transaction_type) {
                    .implicit => .implicit,
                    .explicit => .{ .explicit = .{
                        .query_id = if (success.metadata.map.fetchSwapRemove("qid")) |entry| switch (entry.value) {
                            .integer => |i| @intCast(i),
                            else => return error.ProtocolViolation
                        } else return error.ProtocolViolation
                    } },
                },
                .metadata = success.metadata,
            };
        }

        /// Requests the next N records from the result stream.
        pub fn pullNextN(self: *@This(), n: u63) (SendError || ParseError)!?ResultStream {
            const now = std.time.milliTimestamp();

            const results_available = self.results_available orelse return null;
            if (results_available > now) {
                std.Thread.sleep(@intCast((results_available - now) * std.time.ns_per_ms));
            }

            var response: ResultStream = try .pull(
                self.connection,
                .{
                    .extra = .{
                        .n = .{ .n = n },
                        .qid = switch (self.data) {
                            .implicit => .last_statement,
                            .explicit => |e| .{ .query_id = e.query_id },
                        },
                    }
                }, 
                switch (self.data) { .implicit => .implicit, .explicit => .explicit }
            );
            errdefer response.deinit(self.connection.allocator);

            switch (response.summary.inner) {
                .success => |s| switch (s) {
                    .has_more => {},
                    .data => {
                        const now_2 = std.time.milliTimestamp();
                        self.results_available = (
                            if (s.data.t_first) |t_first| now_2 + t_first
                            else null
                        );
                    },
                },
                .failure => {},
            }

            return response;
        }

        /// Requests the remaining records from the result stream.
        pub fn pullRest(self: *@This()) (SendError || ParseError)!?ResultStream {
            const now = std.time.milliTimestamp();

            const results_available = self.results_available orelse return null;
            if (results_available > now) {
                std.Thread.sleep(@intCast((results_available - now) * std.time.ns_per_ms));
            }

            var response: ResultStream = try .pull(
                self.connection,
                .{
                    .extra = .{
                        .n = .all_records,
                        .qid = switch (self.data) {
                            .implicit => .last_statement,
                            .explicit => |e| .{ .query_id = e.query_id },
                        },
                    }
                }, 
                switch (self.data) { .implicit => .implicit, .explicit => .explicit }
            );
            errdefer response.deinit(self.connection.allocator);

            self.results_available = null;

            return response;
        }

        /// Discards the next N records in the result stream.
        pub fn discardNextN(self: *@This(), n: u63) (SendError || ParseError)!?ResultStream {
            const now = std.time.milliTimestamp();

            const results_available = self.results_available orelse return null;
            if (results_available > now) {
                std.Thread.sleep(@intCast((results_available - now) * std.time.ns_per_ms));
            }

            var response: ResultStream = try .discard(
                self.connection,
                .{
                    .extra = .{
                        .n = .{ .n = n },
                        .qid = switch (self.data) {
                            .implicit => .last_statement,
                            .explicit => |e| .{ .query_id = e.query_id },
                        },
                    }
                }, 
                switch (self.data) { .implicit => .implicit, .explicit => .explicit }
            );
            errdefer response.deinit(self.connection.allocator);

            switch (response.summary.inner) {
                .success => |s| switch (s) {
                    .has_more => {},
                    .data => {
                        const now_2 = std.time.milliTimestamp();
                        self.results_available = (
                            if (s.data.t_first) |t_first| now_2 + t_first
                            else null
                        );
                    },
                },
                .failure => {},
            }

            return response;
        }

        /// Discards the remaining records from the result stream.
        pub fn discardRest(self: *@This()) (SendError || ParseError)!?ResultStream {
            const now = std.time.milliTimestamp();

            const results_available = self.results_available orelse return null;
            if (results_available > now) {
                std.Thread.sleep(@intCast((results_available - now) * std.time.ns_per_ms));
            }

            var response: ResultStream = try .discard(
                self.connection,
                .{
                    .extra = .{
                        .n = .all_records,
                        .qid = switch (self.data) {
                            .implicit => .last_statement,
                            .explicit => |e| .{ .query_id = e.query_id },
                        },
                    }
                }, 
                switch (self.data) { .implicit => .implicit, .explicit => .explicit }
            );
            errdefer response.deinit(self.connection.allocator);

            self.results_available = null;

            return response;
        }

        // pub fn deinit(self: *@This()) void {
        //     const allocator = self.connection.allocator;
        //
        //     allocator.free(self.fields);
        //     self.metadata.deinit(allocator);
        // }
    };
};

pub const ResultStream = struct {
    /// Records returned from result stream
    details: []structures.Detail,
    summary: struct {
        arc: Arc,
        inner: union(structures.Summary.Type) {
            success: Success,
            failure: structures.Failure,
        },

        pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
            switch (self.inner) {
                .success => |*s| {
                    switch (s.*) {
                        .has_more => |*data| {
                            data.metadata.deinit(allocator);
                        },
                        .data => |*data| {
                            for (data.statuses) |*status| status.deinit(allocator);
                            allocator.free(data.statuses);
                            if (data.plan) |*p| p.deinit(allocator);
                            if (data.profile) |*p| p.deinit(allocator);
                            if (data.stats) |*stats| stats.deinit(allocator);
                            data.metadata.deinit(allocator);
                        },
                    }
                },
                .failure => |*f| f.metadata.deinit(allocator),
            }
            self.arc.deinit(allocator);
        }

        pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
            switch (self.inner) {
                .success => |s| try s.format(writer),
                .failure => |f| try f.format(writer),
            }
        }
    },

    pub fn pull(
        connection: *Connection,
        args: structures.Pull,
        transaction_type: Transaction.Type
    ) (SendError || ParseError)!@This() {
        var response = try connection.send(.{ .pull = args });
        errdefer response.deinit(connection.allocator);

        return .{
            .details = response.details,
            .summary = .{
                .arc = response.summary.arc,
                .inner = switch (response.summary.inner) {
                    .success => |*s| .{ .success = try .fromSuccess(connection, s, transaction_type) },
                    .failure => |f| .{ .failure = f },
                }
            },
        };
    }

    pub fn discard(
        connection: *Connection,
        args: structures.Discard,
        transaction_type: Transaction.Type
    ) (SendError || ParseError)!@This() {
        var response = try connection.send(.{ .discard = args });
        // No detail messages should be returned.
        response.deinitDetails(connection.allocator);
        errdefer response.summary.deinit(connection.allocator);

        return .{
            .details = &.{},
            .summary = .{
                .arc = response.summary.arc,
                .inner = switch (response.summary.inner) {
                    .success => |*s| .{ .success = try .fromSuccess(connection, s, transaction_type) },
                    .failure => |f| .{ .failure = f },
                }
            },
        };
    }

    pub fn succeeded(self: @This()) bool {
        return switch (self.summary.inner) {
            .success => true,
            .failure => false,
        };
    }

    pub fn getSuccess(self: *@This()) ?*Success {
        return switch (self.summary.inner) {
            .success => |*s| s,
            .failure => null,
        };
    }

    pub fn debugGetSuccess(self: *@This()) ?*Success {
        return switch (self.summary.inner) {
            .success => |*s| s,
            .failure => |f| {
                switch (builtin.mode) {
                    .Debug => std.debug.print("Result Stream Failure: {f}\n", .{f}),
                    else => {},
                }
                return null;
            },
        };
    }

    /// Returns true for failure and prints failure metadata to stderr
    pub fn debugFailure(self: @This()) bool {
        return switch (builtin.mode) {
            .Debug => switch (self.summary.inner) {
                .success => false,
                .failure => |f| {
                    std.debug.print("Result Stream Failure: {f}\n", .{f});
                    return true;
                },
                },
            else => !self.succeeded()
        };
    }

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        for (self.details) |*detail| detail.deinit(allocator);
        allocator.free(self.details);
        self.summary.deinit(allocator);
    }

    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        for (self.details) |detail| try writer.print("[record]: {f}\n", .{detail});
        try writer.print("[{s}]: {f}", .{@tagName(self.summary.inner), self.summary});
    }

    pub const Success = union(enum) {
        /// If there are more records to stream
        has_more: struct {
            metadata: Dictionary,
        },

        data: struct {
            t: union(Transaction.Type) {
                implicit: struct {
                    bookmark: []const u8,
                },
                explicit,
            },
            db: []const u8,
            statuses: []Dictionary,
            plan: ?Dictionary,
            profile: ?Dictionary,
            stats: ?Dictionary,
            t_last: u63,
            t_first: ?u63,
            type: structures.Mode,
            metadata: Dictionary,
        },

        pub fn fromSuccess(
            connection: *Connection,
            success: *structures.Success,
            transaction_type: Transaction.Type,
        ) ParseError!@This() {
            const allocator = connection.allocator;

            if (success.metadata.map.fetchSwapRemove("has_more")) |entry| switch (entry.value) {
                .bool => |b| if (b) {
                    return .{ .has_more = .{
                        .metadata = success.metadata
                    } };
                },
                else => return error.ProtocolViolation
            };

            const statuses = if (success.metadata.map.fetchSwapRemove("statuses")) |entry| switch (entry.value) {
                .list => |list| l: {
                    const new_list = try allocator.alloc(Dictionary, list.len);
                    errdefer allocator.free(new_list);

                    for (new_list, list) |*dict, data| {
                        dict.* = switch (data) {
                            .dictionary => |d| d,
                            else => return error.ProtocolViolation
                        };
                    }

                    allocator.free(list);
                    break :l new_list;
                },
                else => return error.ProtocolViolation
            } else return error.ProtocolViolation;
            errdefer {
                for (statuses) |*status| status.deinit(allocator);
                allocator.free(statuses);
            }

            var plan = if (success.metadata.map.fetchSwapRemove("plan")) |entry| switch (entry.value) {
                .dictionary => |d| d,
                else => return error.ProtocolViolation
            } else null;
            errdefer if (plan) |*p| p.deinit(allocator);

            var profile = if (success.metadata.map.fetchSwapRemove("profile")) |entry| switch (entry.value) {
                .dictionary => |d| d,
                else => return error.ProtocolViolation
            } else null;
            errdefer if (profile) |*p| p.deinit(allocator);

            var stats = if (success.metadata.map.fetchSwapRemove("stats")) |entry| switch (entry.value) {
                .dictionary => |d| d,
                else => return error.ProtocolViolation
            } else null;
            errdefer if (stats) |*s| s.deinit(allocator);

            const t_last: u63 = if (success.metadata.map.fetchSwapRemove("t_last")) |entry| switch (entry.value) {
                .integer => |i| @intCast(i),
                else => return error.ProtocolViolation
            } else return error.ProtocolViolation;

            const t_first: ?u63 = if (success.metadata.map.fetchSwapRemove("t_first")) |entry| switch (entry.value) {
                .integer => |i| @intCast(i),
                else => return error.ProtocolViolation
            } else null;

            return .{ .data = .{
                .t = switch (transaction_type) {
                    .implicit => .{ .implicit = .{
                        .bookmark = if (success.metadata.map.fetchSwapRemove("bookmark")) |entry| switch (entry.value) {
                            .string => |s| s,
                            else => return error.ProtocolViolation
                        } else return error.ProtocolViolation
                    } },
                    .explicit => .explicit,
                },
                .db = if (success.metadata.map.fetchSwapRemove("db")) |entry| switch (entry.value) {
                    .string => |s| s,
                    else => return error.ProtocolViolation
                } else return error.ProtocolViolation,
                .statuses = statuses,
                .plan = plan,
                .profile = profile,
                .stats = stats,
                .t_last = t_last,
                .t_first = t_first,
                .type = if (success.metadata.map.fetchSwapRemove("type")) |entry| switch (entry.value) {
                    .string => |s| (
                        if (std.mem.eql(u8, s, "r")) .read_only
                        else if (std.mem.eql(u8, s, "w")) .write_only
                        else if (std.mem.eql(u8, s, "s")) .schema_only
                        else if (std.mem.eql(u8, s, "rw")) .read_write
                        else {
                            if (builtin.mode == .Debug) {
                                std.debug.print("Invalid \"type\": {s}\n", .{s});
                            }
                            return error.ProtocolViolation;
                        }
                    ),
                    else => return error.ProtocolViolation
                } else return error.ProtocolViolation,
                .metadata = success.metadata,
            } };
        }

        // pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        //     switch (self.*) {
        //         .has_more => |*data| {
        //             data.metadata.deinit(allocator);
        //         },
        //         .data => |*data| {
        //             for (data.statuses) |*status| status.deinit(allocator);
        //             allocator.free(data.statuses);
        //             if (data.plan) |*p| p.deinit(allocator);
        //             if (data.profile) |*p| p.deinit(allocator);
        //             if (data.stats) |*s| s.deinit(allocator);
        //             data.metadata.deinit(allocator);
        //         },
        //     }
        // }

        pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
            switch (self) {
                .has_more => writer.undo(2),
                .data => |data| {
                    try data.metadata.format(writer);
                },
            }
        }
    };
};
