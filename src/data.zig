const std = @import("std");

const any_value = @import("value.zig");

const structures = @import("structures.zig");
const SliceType = structures.SliceType;
const Structure = structures.Structure;

const formatting = @import("formatting.zig");

const Dictionary = @import("Dictionary.zig");

pub const Data = union(enum) {
    null,
    bool: bool,
    integer: i64,
    float: f64,
    bytes: []const u8,
    string: []const u8,
    list: []Data,
    dictionary: Dictionary,
    structure: Structure,

    pub fn serialize(
        self: @This(),
        writer: *std.io.Writer,
    ) error{
        InvalidUTF8,
        DataTooLong,
        WriteFailed,
    }!void {
        return switch (self) {
            .null => any_value.serialize(null, writer, null),
            inline else => |inner| any_value.serialize(
                inner, writer,
                if (self == .bytes) .bytes else .string,
            ),
        };
    }

    pub fn parse(allocator: std.mem.Allocator, reader: *std.io.Reader) error{
        ProtocolViolation,
        MissingField,
        OutOfMemory,
    }!@This() {
        const marker = reader.takeByte() catch return error.ProtocolViolation;
        return switch (marker) {
            0xC0 => .null,
            0xC2 => .{ .bool = false },
            0xC3 => .{ .bool = true },

            0xF0...0xFF,
            0x00...0x7F => .{ .integer = markerToInt(marker) },
            0xC8 => readInt(reader, i8),
            0xC9 => readInt(reader, i16),
            0xCA => readInt(reader, i32),
            0xCB => readInt(reader, i64),

            0xC1 => .{
                .float = @bitCast(
                    reader.takeInt(u64, .big) catch return error.ProtocolViolation
                )
            },

            0xCC => .{ .bytes = try readBySize(reader, u8) },
            0xCD => .{ .bytes = try readBySize(reader, u16) },
            0xCE => .{ .bytes = try readBySize(reader, u32) },

            0x80...0x8F => .{
                .string = reader.take(marker - 0x80) catch return error.ProtocolViolation
            },
            0xD0 => .{ .string = try readBySize(reader, u8) },
            0xD1 => .{ .string = try readBySize(reader, u16) },
            0xD2 => .{ .string = try readBySize(reader, u32) },

            0x90...0x9F,
            0xD4...0xD6,
            => {
                const size: usize = switch (marker) {
                    0x90...0x9F => marker - 0x90,
                    0xD4 => reader.takeInt(u8, .big) catch return error.ProtocolViolation,
                    0xD5 => reader.takeInt(u16, .big) catch return error.ProtocolViolation,
                    0xD6 => reader.takeInt(u32, .big) catch return error.ProtocolViolation,
                    else => unreachable
                };

                const list = try allocator.alloc(Data, size);
                errdefer allocator.free(list);

                for (0..size) |i| {
                    errdefer for (0..i) |j| list[i - j].deinit(allocator);
                    list[i] = try parse(allocator, reader);
                }

                return .{ .list = list };
            },

            0xA0...0xAF,
            0xD8...0xDA,
            => {
                const size: usize = switch (marker) {
                    0xA0...0xAF => marker - 0xA0,
                    0xD8 => reader.takeInt(u8, .big) catch return error.ProtocolViolation,
                    0xD9 => reader.takeInt(u16, .big) catch return error.ProtocolViolation,
                    0xDA => reader.takeInt(u32, .big) catch return error.ProtocolViolation,
                    else => unreachable
                };

                return .{ .dictionary = try Dictionary.fromParsing(allocator, size, reader) };
            },

            0xB0...0xBF => .{
                .structure = try Structure.parse(
                    allocator,
                    reader,
                    marker
                )
            },

            else => return error.ProtocolViolation
        };
    }

    pub fn fromValue(
        allocator: std.mem.Allocator,
        value: anytype,
        comptime metadata: anytype,
    ) error{OutOfMemory}!@This() {
        const T = @TypeOf(value);
        switch (T) {
            @This() => return value,
            Dictionary => return .{
                .dictionary = value,
            },
            else => {},
        }

        inline for (@typeInfo(Structure).@"union".fields) |s| {
            if (T == s.type) return .{
                .structure = @unionInit(
                    Structure,
                    s.name,
                    value
                )
            };
        }

        const type_info = @typeInfo(T);
        return switch (type_info) {
            .optional => (
                if (value) |v| fromValue(
                    allocator,
                    v,
                    metadata,
                )
                else .null
            ),
            .int => |int_type| {
                if (int_type.bits > 64 or int_type.signedness == .unsigned and int_type.bits > 63) @compileError(
                    (if (int_type.signedness == .signed) "i" else "u")
                    ++ std.fmt.comptimePrint("{d}", .{int_type.bits})
                    ++ " is not supported.",
                );
                return .{ .integer = @intCast(value) };
            },
            .array => @compileError("Arrays are not able to be stored without allocation. Please supply a slice to the data."),
            .pointer => |ptr_type| {
                switch (ptr_type.size) {
                    .slice => {},
                    .one => return switch (@typeInfo(ptr_type.child)) {
                        .array => |array_type| switch (array_type.child) {
                            u8 => fromValue(
                                allocator,
                                @as([]const u8, @ptrCast(value)),
                                metadata
                            ),
                            else => @compileError(@typeName(T) ++ ": " ++ @tagName(type_info) ++ " is unimplemented."),
                        },
                        else => fromValue(allocator, value.*, metadata)
                    },
                    .c => return fromValue(allocator, value.*, metadata),
                    .many => @compileError(@typeName(T) ++ ": many-item pointers are not supported."),
                }

                return switch (ptr_type.child) {
                    // []const u8 is implied to be of type string by default
                    // To cast as a byte array, explicitly wrap in a neo4j.Data:
                    // .e.g .id = neo4j.Data{ .string = id }
                    //
                    // or declare a _tags struct
                    // e.g. const MyParentStruct {
                    //      id: []const u8,
                    //      content: []const u8,
                    //
                    //      pub const _tags = .{
                    //          .id = neo4j.structures.SliceType.string, // This is optional
                    //          .content = neo4j.structures.SliceType.bytes,
                    //      }
                    // }
                    u8 => {
                        const slice_type: SliceType = (
                            if (metadata) |m| if (@TypeOf(m) == SliceType) m 
                            else .string else .string
                        );

                        return switch (slice_type) {
                            .bytes => .{ .bytes = value },
                            .string => .{ .string = value },
                        };
                    },
                    Data => .{ .list = value },
                    else => {
                        const old_list: []ptr_type.child = value;

                        const items = try allocator.alloc(Data, old_list.len);
                        errdefer allocator.free(items);

                        for (value, 0..) |item, i| {
                            errdefer for (items[0..i]) |*x| x.deinit(allocator);

                            items[i] = try fromValue(
                                allocator,
                                item,
                                metadata,
                            );
                        }

                        return .{ .list = items };
                    },
                };
            },
            .@"struct" => |struct_info| .{
                .dictionary = try Dictionary.fromStruct(
                    allocator,
                    value,
                    struct_info,
                ),
            },
            .@"union" => switch (value) { inline else => |union_value, tag| fromValue(
                allocator,
                union_value,
                metadata orelse structures.fieldMetadata(
                    structures.tagsOf(T),
                    @tagName(tag),
                ),
            ) },
            else => @compileError(@typeName(T) ++ ": " ++ @tagName(type_info) ++ " is unimplemented."),
        };
    }

    pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
        switch (self.*) {
            .list => |l| {
                for (l) |*x| x.deinit(allocator);
                allocator.free(l);
            },
            .dictionary => |*d| d.deinit(allocator),
            .structure => |*s| s.deinit(allocator),
            else => {}
        }
    }

    pub fn getNode(self: @This()) ?structures.Node {
        return switch (self) {
            .structure => |s| switch (s) {
                .node => |n| n,
                else => null
            },
            else => null
        };
    }

    pub fn format(
        self: @This(),
        writer: *std.io.Writer,
    ) error{WriteFailed}!void {
        try switch (self) {
            .null =>
                writer.writeAll("null"),
            .bool => |b|
                writer.print("{any}", .{b}),
            .integer => |i|
                writer.print("{d}", .{i}),
            .float => |f|
                writer.print("{d:.2}", .{f}),
            .bytes => |bytes|
                formatting.bytes(bytes, writer),
            .string => |string|
                writer.print("\"{s}\"", .{string}),
            .list => |items|
                formatting.list(Data, items, writer, null),
            .dictionary => |dictionary|
                dictionary.format(writer),
            .structure => |structure|
                structure.format(writer),
            // else => unreachable,
        };
    }

    pub fn formatAddress(
        self: @This(),
        writer: *std.io.Writer,
    ) error{WriteFailed}!void {
        try switch (self) {
            .null,
            .bool,
            .integer,
            .float =>
                writer.writeAll("null"),
            .bytes => |bytes|
                writer.printAddress(bytes),
            .string => |string|
                writer.printAddress(string),
            .list => |items| {
                try writer.printAddress(items);
                try writer.writeAll(" [");
                defer writer.writeByte(']') catch {};

                for (items, 0..) |x, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try x.formatAddress(writer);
                }
            },
            .dictionary => |d| {
                try writer.printAddress(d);
                try writer.writeAll(" {");
                defer writer.writeByte('}') catch {};

                const slice = d.entries.slice();
                for (slice.items(.key), slice.items(.value), 0..) |k, v, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try writer.writeByte('[');
                    try writer.printAddress(k);
                    try writer.writeAll("]: ");
                    try v.formatAddress(writer);
                }
            },
            .structure => |structure| {
                try writer.print(".{s}{", .{@tagName(structure)});
                defer writer.writeByte('}') catch {};

                inline for (@typeInfo(structure).@"struct".fields, 0..) |field, i| {
                    if (i > 0) try writer.writeAll(", ");
                    try writer.print(".{s} = ", .{field.name});
                    try @field(structure, field.name).formatAddress(writer);
                }
            },
        };
    }
};

fn readInt(reader: *std.io.Reader, comptime T: type) error{
    ProtocolViolation
}!Data {
    return .{
        .integer = @as(i64, reader.takeInt(T, .big) catch return error.ProtocolViolation)
    };
}

fn readBySize(reader: *std.io.Reader, comptime T: type) error{
    ProtocolViolation
}![]const u8 {
    const size = reader.takeInt(T, .big) catch return error.ProtocolViolation;
    const bytes = reader.take(size) catch return error.ProtocolViolation;
    return bytes;
}

fn markerToInt(x: u8) i8 {
    // zlinter-disable-next-line declaration_naming
    const n1: u9 = @intCast(x);
    // zlinter-disable-next-line declaration_naming
    const n2: i9 = @intCast(@mod(n1 + 16, 0x100));
    return @intCast(n2 - 16);
}
