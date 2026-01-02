const std = @import("std");

const ParseError = @import("root.zig").ParseError;

const Arc = @import("Arc.zig");

const serializing = @import("serializing.zig");
const formatting = @import("formatting.zig");

const Data = @import("data.zig").Data;
const Dictionary = @import("Dictionary.zig");

const any_value = @import("value.zig");

/// To differentiate between byte arrays and strings, separate types are constructed for these fields
pub const SliceType = enum{ string, bytes };

/// The order of fields matters for meta programming and parsing purposes.
pub const Structure = union(enum) {
    node: Node,
    relationship: Relationship,
    unbound_relationship: UnboundRelationship,
    path: Path,
    date: Date,
    time: Time,
    local_time: LocalTime,
    date_time: DateTime,
    date_time_zone_id: DateTimeZoneId,
    local_date_time: LocalDateTime,
    duration: Duration,
    point_2d: Point2D,
    point_3d: Point3D,
    vector: Vector,
    unsupported_type: UnsupportedType,

    // /// Requests the connection to be authorized for use with the remote database.
    // hello: Hello,
    // /// Carries an authentication request
    // logon: Logon,
    // /// Logs off the currently authenticated user.
    // /// The connection is then ready for another LOGON message.
    // logoff,
    // /// Contains an integer representing which driver API was used.
    // telemetry: Telemetry,
    // /// Notifies the server that the connection is terminating gracefully.
    // /// On receipt of this message, the server should immediately shut down the socket
    // /// on its side without sending a response.
    // goodbye,
    //
    // /// Requests that the connection should be set back to its initial RESET state,
    // /// as if a HELLO (and a LOGON in v5.1+) had just successfully completed
    // reset,
    // /// Requests that a Cypher query is executed with a set of parameters and additional extra data.
    // run: Run,
    // /// Requests that the remainder of the result stream should be thrown away.
    // discard: Discard,
    // /// Requests data from the remainder of the result stream.
    // pull: Pull,
    // /// Requests the creation of a new Explicit Transaction.
    // /// This message should then be followed by a RUN message.
    // /// The Explicit Transaction is closed with either the COMMIT message or ROLLBACK message.
    // begin: Begin,
    // /// Requests that the Explicit Transaction is done.
    // commit,
    // /// Requests that the Explicit Transaction rolls back.
    // rollback,
    // /// Instructs the server to return the current routing table.
    // route: Route,
    //
    // success: Success,
    // record: Record,
    // ignored,
    // failure: Failure,

    pub fn serialize(self: @This(), writer: *std.io.Writer) serializing.Error!void {
        return serializeStructure(
            self,
            writer,
            @This().toTag,
        );
    }

    pub fn parse(allocator: std.mem.Allocator, reader: *std.io.Reader, marker: u8) ParseError!@This() {
        const size: usize = marker - 0xB0;
        const structure_tag = try fromTag(
            reader.takeByte() catch return error.ProtocolViolation
        );
        return switch (structure_tag) { inline else => |union_tag|
            parseStructure(
                @This(), @tagName(union_tag),
                allocator,
                reader, size
            )
        };
    }

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.*) {
            .node => |*x| {
                allocator.free(x.labels);
                x.properties.deinit(allocator);
            },
            .relationship => |*x| {
                x.properties.deinit(allocator);
            },
            .unbound_relationship => |*x| {
                x.properties.deinit(allocator);
            },
            .path => |*x| {
                allocator.free(x.nodes);
                allocator.free(x.rels);
                allocator.free(x.indices);
            },

            .date, .time, .local_time, .date_time, .date_time_zone_id,
            .local_date_time, .duration, .point_2d, .point_3d,
            .vector, .unsupported_type,
            => {},
        }
    }

    pub fn toTag(self: @This()) u8 {
        return switch (self) {
            .node => 0x4E,
            .relationship => 0x52,
            .unbound_relationship => 0x72,
            .path => 0x50,
            .date => 0x44,
            .time => 0x54,
            .local_time => 0x74,
            .date_time => 0x49,
            .date_time_zone_id => 0x69,
            .local_date_time => 0x64,
            .duration => 0x45,
            .point_2d => 0x58,
            .point_3d => 0x59,
            .vector => 0x56,
            .unsupported_type => 0x3F,
        };
    }

    pub fn fromTag(tag: u8) error{ProtocolViolation}!std.meta.FieldEnum(@This()) {
        return switch (tag) {
            0x4E => .node,
            0x52 => .relationship,
            0x72 => .unbound_relationship,
            0x50 => .path,
            0x44 => .date,
            0x54 => .time,
            0x74 => .local_time,
            0x49 => .date_time,
            0x69 => .date_time_zone_id,
            0x64 => .local_date_time,
            0x45 => .duration,
            0x58 => .point_2d,
            0x59 => .point_3d,
            0x56 => .vector,
            0x3F => .unsupported_type,

            else => return error.ProtocolViolation
        };
    }

    pub fn format(structure: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        return formatStructure(structure, writer);
    }
};

/// Serialized as Structures
pub const Request = union(enum) {
    /// Requests the connection to be authorized for use with the remote database.
    hello: Hello,
    /// Carries an authentication request
    logon: Logon,
    /// Logs off the currently authenticated user.
    /// The connection is then ready for another LOGON message.
    logoff,
    /// Contains an integer representing which driver API was used.
    telemetry: Telemetry,
    /// Notifies the server that the connection is terminating gracefully.
    /// On receipt of this message, the server should immediately shut down the socket
    /// on its side without sending a response.
    goodbye,

    /// Requests that the connection should be set back to its initial RESET state,
    /// as if a HELLO (and a LOGON in v5.1+) had just successfully completed
    reset,
    /// Requests that a Cypher query is executed with a set of parameters and additional extra data.
    run: Run,
    /// Requests that the remainder of the result stream should be thrown away.
    discard: Discard,
    /// Requests data from the remainder of the result stream.
    pull: Pull,
    /// Requests the creation of a new Explicit Transaction.
    /// This message should then be followed by a RUN message.
    /// The Explicit Transaction is closed with either the COMMIT message or ROLLBACK message.
    begin: Begin,
    /// Requests that the Explicit Transaction is done.
    commit,
    /// Requests that the Explicit Transaction rolls back.
    rollback,
    /// Instructs the server to return the current routing table.
    route: Route,

    pub fn serialize(self: @This(), writer: *std.io.Writer) serializing.Error!void {
        return serializeStructure(
            self,
            writer,
            @This().toSignature,
        );
    }

    /// Used primarily in server mocking
    pub fn parse(allocator: std.mem.Allocator, reader: *std.io.Reader) ParseError!@This() {
        const marker = reader.takeByte() catch |e| switch (e) {
            error.ReadFailed, error.EndOfStream => return error.ProtocolViolation,
        };
        switch (marker) {
            0xB0...0xBF => {},
            else => return error.ProtocolViolation
        }
        const size: usize = marker - 0xB0;

        return switch (
            try fromSignature(
                reader.takeByte() catch |e| switch (e) {
                    error.ReadFailed, error.EndOfStream => return error.ProtocolViolation,
                }
            )
        ) {
            inline else => |tag| parseStructure(
                @This(), @tagName(tag),
                allocator,
                reader, size
            )
        };
    }

    pub fn toSignature(self: @This()) u8 {
        return switch (self) {
            .hello => 0x01,
            .logon => 0x6A,
            .logoff => 0x6B,
            .telemetry => 0x54,
            .goodbye => 0x02,
            .reset => 0x0F,
            .run => 0x10,
            .discard => 0x2F,
            .pull => 0x3F,
            .begin => 0x11,
            .commit => 0x12,
            .rollback => 0x13,
            .route => 0x66,
        };
    }

    pub fn fromSignature(tag: u8) error{ProtocolViolation}!std.meta.FieldEnum(@This()) {
        return switch (tag) {
            0x01 => .hello,
            0x6A => .logon,
            0x6B => .logoff,
            0x54 => .telemetry,
            0x02 => .goodbye,
            0x0F => .reset,
            0x10 => .run,
            0x2F => .discard,
            0x3F => .pull,
            0x11 => .begin,
            0x12 => .commit,
            0x13 => .rollback,
            0x66 => .route,

            else => error.ProtocolViolation
        };
    }

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        any_value.deinitContainers(@TypeOf(self.*), self, allocator);
    }

    pub fn format(structure: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        return formatStructure(structure, writer);
    }
};

/// Parsed top-level structures
pub const Response = union(enum) {
    success: Success,
    record: Record,
    ignored,
    failure: Failure,

    /// Used primarily in server mocking
    pub fn serialize(self: @This(), writer: *std.io.Writer) serializing.Error!void {
        return serializeStructure(
            self,
            writer,
            @This().toSignature,
        );
    }

    pub fn parse(allocator: std.mem.Allocator, reader: *std.io.Reader) ParseError!@This() {
        const marker = reader.takeByte() catch |e| switch (e) {
            error.ReadFailed, error.EndOfStream => return error.ProtocolViolation,
        };
        switch (marker) {
            0xB0...0xBF => {},
            else => return error.ProtocolViolation
        }
        const size: usize = marker - 0xB0;

        return switch (
            try fromSignature(
                reader.takeByte() catch |e| switch (e) {
                    error.ReadFailed, error.EndOfStream => return error.ProtocolViolation,
                }
            )
        ) {
            inline else => |tag| parseStructure(
                @This(), @tagName(tag),
                allocator,
                reader, size
            )
        };
    }

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.*) {
            .success => |*x| x.metadata.deinit(allocator),
            .failure => |*x| x.metadata.deinit(allocator),
            .ignored => {},
            .record => |*x| {
                for (x.data) |*datum| datum.deinit(allocator);
                allocator.free(x.data);
            },
        }
    }

    pub fn toSignature(self: @This()) u8 {
        return switch (self) {
            .success => 0x70,
            .record => 0x71,
            .ignored => 0x7E,
            .failure => 0x7F,
        };
    }

    pub fn fromSignature(tag: u8) error{ProtocolViolation}!std.meta.FieldEnum(@This()) {
        return switch (tag) {
            0x70 => .success,
            0x71 => .record,
            0x7E => .ignored,
            0x7F => .failure,

            else => error.ProtocolViolation
        };
    }

    pub fn format(structure: @This(), writer: *std.io.Writer) !void {
        return formatStructure(structure, writer);
    }
};

fn serializeStructure(
    structure: anytype,
    writer: *std.io.Writer,
    toTagByte: *const fn (@TypeOf(structure)) u8,
) serializing.Error!void {
    switch (structure) {
        inline else => |inner, union_tag| switch (@typeInfo(@TypeOf(inner))) {
            // Treat void as a structure with no fields
            .@"void" => {
                const marker = 0xB0;
                const tag_byte: u8 = toTagByte(structure);
                try writer.writeByte(marker);
                try writer.writeByte(tag_byte);
            },
            .@"struct" => |struct_type| {
                const marker: u8 = 0xB0 + @as(u8, @intCast(struct_type.fields.len));
                const tag_byte = toTagByte(structure);
                writer.writeByte(marker) catch return error.WriteFailed;
                writer.writeByte(tag_byte) catch return error.WriteFailed;

                const InnerType = @TypeOf(inner);

                inline for (struct_type.fields) |field| {
                    const metadata = fieldMetadata(tagsOf(InnerType), field.name);
                    const slice_type: SliceType = (
                        if (metadata) |m| if (@TypeOf(m) == SliceType) m 
                        else .string else .string
                    );
                    try any_value.serialize(
                        @field(inner, field.name),
                        writer,
                        slice_type,
                    );
                }
            },
            else => |info| @compileError(@tagName(union_tag) ++ ": " ++ @tagName(info) ++ " is invalid.")
        }
    }
}

fn parseStructure(
    comptime StructureType: type,
    comptime inner_tag_name: []const u8,
    allocator: std.mem.Allocator,
    reader: *std.io.Reader,
    size: usize,
) ParseError!StructureType {
    const InnerType = @FieldType(StructureType, inner_tag_name);
    var value: InnerType = undefined;

    switch (@typeInfo(InnerType)) {
        .@"void" => if (size != 0) return error.ProtocolViolation,
        .@"struct" => |struct_info| {
            inline for (struct_info.fields, 0..) |field, i| {
                errdefer inline for (struct_info.fields[0..i]) |field_deinit| {
                    any_value.deinitContainers(
                        @FieldType(InnerType, field_deinit.name),
                        &@field(value, field_deinit.name),
                        allocator
                    );
                };

                if (i > size - 1) return error.ProtocolViolation;

                var field_data = try Data.parse(allocator, reader);
                errdefer field_data.deinit(allocator);
                
                @field(value, field.name) = try any_value.fromData(
                    field.type,
                    field_data,
                    allocator,
                    fieldMetadata(tagsOf(InnerType), field.name)
                );
            }
        },
        else => @compileError(inner_tag_name ++ ": " ++ @typeName(InnerType) ++ " is invalid.")
    }

    return @unionInit(StructureType, inner_tag_name, value);
}

fn formatStructure(structure: anytype, writer: *std.io.Writer) error{WriteFailed}!void {
    try writer.print(".{s}", .{@tagName(structure)});
    switch (structure) { inline else => |structure_value| {
        const T = @TypeOf(structure_value);
        switch (@typeInfo(T)) {
            .@"void" => {
                try writer.writeAll("{}");
            },
            .@"struct" => |struct_info| {
                try writer.writeAll("{ ");
                defer writer.writeAll(" }") catch {};

                inline for (struct_info.fields, 0..) |field, i| {
                    if (i != 0) try writer.writeAll(", ");
                    try writer.print(".{s} = ", .{field.name});
                    try formatting.value(
                        @field(structure_value, field.name),
                        writer,
                        fieldMetadata(tagsOf(T), field.name),
                    );
                }
            },
            .@"union" => |union_type| {
                if (union_type.tag_type == null or @typeInfo(union_type.tag_type.?) != .@"enum")
                    @compileError(@tagName(union_type) ++ ": Expected tagged union");

                try switch (structure_value) { inline else => |union_value| formatting.value(
                    writer,
                    union_value,
                    null,
                ) };
            },
            else => @compileError(@typeName(T) ++ " is unsupported.")
        }
    } }
}

pub const Detail = struct {
    arc: Arc,
    record: Record,

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        for (self.record.data) |*datum| datum.deinit(allocator);
        allocator.free(self.record.data);
        self.arc.deinit(allocator);
    }

    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        try self.record.format(writer);
    }
};

pub const Summary = struct {
    pub const Type = enum { success, failure };

    arc: Arc,
    inner: union(Type) {
        success: Success,
        failure: Failure,
    },

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.inner) {
            .success => |*s| s.metadata.deinit(allocator),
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
};

pub const Node = struct {
    id: i64,
    labels: [][]const u8,
    properties: Dictionary,
    element_id: []const u8,
    
    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        try writer.writeByte('(');
        for (self.labels) |label| try writer.print(":{s}", .{label});
        if (self.properties.entries.len > 0) {
            try writer.writeByte(' ');
            try formatting.dictionary(self.properties, writer);
        }
        try writer.writeAll(")");
    }
};

pub const Relationship = struct {
    id: i64,
    start_node_id: i64,
    end_node_id: i64,
    type: []const u8,
    properties: Dictionary,
    element_id: []const u8,
    start_node_element_id: []const u8,
    end_node_element_id: []const u8,

    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        try writer.writeAll("-[");
        try writer.print(":{s}", .{self.type});
        if (self.properties.entries.len > 0) {
            try writer.writeByte(' ');
            try formatting.dictionary(self.properties, writer);
        }
        try writer.writeAll("]-");
    }
};

pub const UnboundRelationship = struct {
    id: i64,
    type: []const u8,
    properties: Dictionary,
    element_id: []const u8,

    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        try writer.writeAll("-[");
        try writer.print(":{s}", .{self.type});
        if (self.properties.entries.len > 0) {
            try writer.writeByte(' ');
            try formatting.dictionary(self.properties, writer);
        }
        try writer.writeAll("]-");
    }
};

pub const Path = struct {
    /// 0-indexed
    nodes: []Node,
    /// 1-indexed
    rels: []UnboundRelationship,
    /// Path always starts with node[0], which is not included here
    /// index 0, 2, 4... are rels. Position for forward direction ->, negative for backward direction <-
    /// index 1, 3, 5... are nodes
    indices: []i64,

    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        try self.nodes[0].format(writer);

        for (self.indices, 0..) |index, i| switch (i % 2) {
            // Rels
            0 => {
                if (index < 0) try writer.writeByte('<');
                try self.rels[@abs(index) - 1].format(writer);
                if (index > 0) try writer.writeByte('>');
            },
            // Nodes
            1 => try self.nodes[@intCast(index)].format(writer),
            else => unreachable
        };
    }
};

pub const Date = struct {
    days: i64,
};

pub const Time = struct {
    nanoseconds: i64,
    tz_offset_seconds: i64,
};

pub const LocalTime = struct {
    nanoseconds: i64,
};

pub const DateTime = struct {
    seconds: i64,
    nanoseconds: i64,
    tz_offset_seconds: i64,
};

pub const DateTimeZoneId = struct {
    seconds: i64,
    nanoseconds: i64,
    tz_id: []const u8,
};

pub const LocalDateTime = struct {
    seconds: i64,
    nanoseconds: i64,
};

pub const Duration = struct {
    months: i64,
    days: i64,
    seconds: i64,
    nanoseconds: i64,
};

pub const Point2D = struct {
    srid: i64,
    x: i64,
    y: i64,
};

pub const Point3D = struct {
    srid: i64,
    x: i64,
    y: i64,
    z: i64,
};

pub const Vector = struct {
    type_marker: []const u8,
    data: []const u8,

    pub const _tags = .{
        .type_marker = SliceType.bytes,
        .data = SliceType.bytes,
    };
};

pub const UnsupportedType = struct {
    name: []const u8,
    minimum_protocol_major: i64,
    minimum_protocol_minor: i64,
    extra: Dictionary,
};

// Messages

pub const Hello = struct {
    fields: struct {
        user_agent: []const u8,
        routing: ?struct {
            address: ?[]const u8,
        } = null,
        notifications_minimum_severity: []const u8 = "WARNING",
        notifications_disabled_classifications: [][]const u8 = &.{},
        bolt_agent: struct {
            product: []const u8,
            platform: []const u8,
            language: []const u8,
            language_details: []const u8,
        },
    }
};

pub const Logon = struct {
    auth: Auth,

    pub const Auth = union(enum) {
        none: None,
        basic: Basic,
        bearer: Bearer,
        // kerberos,

        pub const None = struct {
            scheme: []const u8 = "none",
        };

        pub const Basic = struct {
            scheme: []const u8 = "basic",
            principal: []const u8,
            credentials: []const u8,
        };

        pub const Bearer = struct {
            scheme: []const u8 = "bearer",
            credentials: []const u8,
        };

        pub fn fromData(allocator: std.mem.Allocator, data: Data) error{ProtocolViolation}!@This() {
            var dictionary = switch (data) {
                .dictionary => |d| d,
                else => return error.ProtocolViolation
            };
            defer dictionary.deinit(allocator);

            const scheme = if (dictionary.map.get("scheme")) |scheme_data| switch (scheme_data) {
                .string => |scheme| scheme,
                else => return error.ProtocolViolation
            } else return error.ProtocolViolation;

            return if (std.mem.eql(u8, scheme, "none")) .{
                .none = .{}
            } else if (std.mem.eql(u8, scheme, "basic")) .{
                .basic = .{
                    .principal = if (dictionary.map.get("principal")) |principal_data| switch (principal_data) {
                        .string => |str| str,
                        else => return error.ProtocolViolation
                    } else return error.ProtocolViolation,
                    .credentials = if (dictionary.map.get("credentials")) |credentials_data| switch (credentials_data) {
                        .string => |str| str,
                        else => return error.ProtocolViolation
                    } else return error.ProtocolViolation,
                }
            } else if (std.mem.eql(u8, scheme, "bearer")) .{
                .bearer = .{
                    .credentials = if (dictionary.map.get("credentials")) |credentials_data| switch (credentials_data) {
                        .string => |str| str,
                        else => return error.ProtocolViolation
                    } else return error.ProtocolViolation,
                }
            } else return error.ProtocolViolation;
        }
    };
};

pub const Telemetry = struct {
    api: enum(u8) {
        managed_transaction,
        explicit_transaction,
        implicit_transaction,
        driver_level_execute_query,

        pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
            try writer.print("{d}", .{@intFromEnum(self)});
        }
    },
};

pub const Run = struct {
    query: []const u8,
    parameters: Dictionary,
    /// ### Implicit Transactions only
    extra: QueryMetadata = .{},
};

pub const Discard = struct {
    extra: ResultStreamMetadata = .{},
};

pub const Pull = struct {
    extra: ResultStreamMetadata = .{},
};

pub const Begin = struct {
    extra: QueryMetadata = .{},
};

pub const Route = struct {
    /// Should contain routing context information and the address field that should
    /// contain the address that the client initially tries to connect with.
    /// e.g. "x.example.com:9001"
    /// Key-value entries in the routing context should correspond exactly to those
    /// in the original URI query string.
    routing: Dictionary,
    /// Containing some kind of bookmark identification.
    /// e.g ["neo4j-bookmark-transaction:1", "neo4j-bookmark-transaction:2"]
    bookmarks: []const []const u8 = &.{},
    extra: struct {
        /// specifies the database name for multi-database to select where the transaction takes place.
        /// null denotes the server-side configured default database
        db: ?[]const u8 = null,
        /// Specifies the impersonated user for the purposes of resolving their home database.
        /// null denotes no impersonation (execution takes place as the current user)
        imp_user: ?[]const u8 = null,

        pub fn fromData(allocator: std.mem.Allocator, data: Data) ParseError!@This() {
            var dictionary = switch (data) {
                .dictionary => |d| d,
                else => return error.ProtocolViolation
            };
            defer dictionary.deinit(allocator);
            return Dictionary.parseToStruct(&dictionary, allocator, @This());
        }
    } = .{},
};

pub const Mode = enum{
    read_only, write_only, schema_only,
    read_write,

    pub fn serialize(
        value: @This(),
        writer: *std.io.Writer,
        _: ?SliceType,
    ) serializing.Error!void {
        return switch (value) {
            .read_only => any_value.serialize("r", writer, .string),
            .write_only => any_value.serialize("w", writer, .string),
            .schema_only => any_value.serialize("s", writer, .string),
            .read_write => any_value.serialize("rw", writer, .string),
        };
    }
};

/// Used in RUN and BEGIN requests
pub const QueryMetadata = struct {
    /// Containing some kind of bookmark identification.
    /// e.g ["neo4j-bookmark-transaction:1", "neo4j-bookmark-transaction:2"]
    bookmarks: []const []const u8 = &.{},
    /// Specifies a transaction timeout in ms.
    /// Default: server-side configured timeout
    tx_timeout: ?u63 = null,
    /// Can contain some metadata information, mainly used for logging.
    tx_metadata: ?Dictionary = null,
    /// Specifies what kind of server the RUN message is targeting.
    /// Defaults to write access if no mode is sent
    mode: ?Mode = null,
    /// Specifies the database name for multi-database to select where the transaction takes place
    /// null and "" denote the server-side configured default database.
    db: ?[]const u8 = null,
    /// Specifies the impersonated user which executes this transaction
    /// null denotes no impersonation (execution takes place as the current user)
    imp_user: ?[]const u8 = null,
    /// Specifies the minimum severity a notification needs to have to be returned.
    /// Please see the Status Codes → Server notification grouping and filtering
    /// for acceptable entries, with the special value "OFF" added to the protocol,
    /// which disables all notifications.
    notifications_minimum_severity: []const u8 = "WARNING",
    /// A list of notification classifications/categories that will not be returned.
    /// Please see Status Codes → Server notification grouping and filtering
    /// for available classifications/categories.
    notifications_disabled_classifications: []const []const u8 = &.{},

    pub fn fromData(allocator: std.mem.Allocator, data: Data) ParseError!@This() {
        var dictionary = switch (data) {
            .dictionary => |d| d,
            else => return error.ProtocolViolation
        };
        defer dictionary.deinit(allocator);
        return Dictionary.parseToStruct(&dictionary, allocator, @This());
    }
};

pub const ResultStreamN = union(enum) { all_records, n: u63 };
pub const ResultStreamQueryID = union(enum) { last_statement, query_id: i64 };

pub const ResultStreamMetadata = struct {
    /// Specifies how many records that PULL will fetch or DISCARD will throw away.
    // zlinter-disable-next-line field_naming
    n: ResultStreamN = .all_records,
    /// ### Explicit Transactions only
    /// Specifies for which statement the operation should be carried out
    qid: ResultStreamQueryID = .last_statement,

    pub fn fromData(allocator: std.mem.Allocator, data: Data) ParseError!@This() {
        var d = switch (data) {
            .dictionary => |d| d,
            else => return error.ProtocolViolation
        };
        defer d.deinit(allocator);

        return .{
            .n = if (d.map.get("n")) |n_data| switch (n_data) {
                .integer => |i| switch (i) {
                    -1 => .all_records,
                    0...std.math.maxInt(u63) => |n| .{ .n = @intCast(n) },
                    else => return error.ProtocolViolation
                },
                else => return error.ProtocolViolation
            } else return error.ProtocolViolation,
            .qid = if (d.map.get("qid")) |qid_data| switch (qid_data) {
                .integer => |i| switch (i) {
                    -1 => .last_statement,
                    else => |qid| .{ .query_id = qid },
                },
                else => return error.ProtocolViolation
            } else return error.ProtocolViolation,
        };
    }
};

// Summary messages

pub const Success = struct {
    metadata: Dictionary = .empty,

    // pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
    //     self.metadata.deinit(allocator);
    // }

    pub fn format(self: @This(), writer: *std.io.Writer) error{WriteFailed}!void {
        try writer.writeAll("<Success> ");
        try self.metadata.format(writer);
    }
};

pub const Failure = struct {
    metadata: Dictionary,

    // pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
    //     self.metadata.deinit(allocator);
    // }

    pub fn format(self: @This(), writer: *std.io.Writer) !void {
        try writer.writeAll("<Failure> ");
        try self.metadata.format(writer);
    }
};

// Detail messages

pub const Record = struct {
    data: []Data,

    // pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
    //     for (self.data) |*datum| datum.deinit(allocator);
    //     allocator.free(self.data);
    // }

    pub fn format(self: @This(), writer: *std.io.Writer) !void {
        try formatting.list(Data, self.data, writer, {});
    }
};

//

pub fn tagsOf(comptime T: type) (
    if (@hasDecl(T, "_tags"))
        ?@TypeOf(T._tags)
    else ?void
) {
    return
        if (@hasDecl(T, "_tags")) T._tags
        else null;
}

pub fn fieldMetadata(
    comptime tags: anytype,
    comptime field_name: []const u8
) (
    if (tags) |t|
        if (@hasField(@TypeOf(t), field_name))
            ?@FieldType(@TypeOf(t), field_name)
        else ?void
    else ?void
) {
    if (tags) |t| {
        const T = @TypeOf(t);
        const has_tags = @hasField(T, field_name);
        // @compileError(@typeName(T));
        if (has_tags) {
            return @field(t, field_name);
        }
    }

    return null;
}

fn validateType(comptime T: type, name: []const u8) void {
    const info = @typeInfo(T);
    switch (info) {
        .@"void" => {},
        .@"struct" => |s| if (s.fields.len > 15)
            @compileError("Expected struct with 15 fields or less: \"" ++ name ++ "\""),
        .@"union" => |u| for (u.fields) |union_field|
            validateType(union_field.type, name ++ "." ++ union_field.name),
        else =>
            @compileError(@typeName(T) ++ " is unimplemented.")
    }
}

comptime {
    for (@typeInfo(Structure).@"union".fields) |field| {
        validateType(field.type, field.name);
    }
}
