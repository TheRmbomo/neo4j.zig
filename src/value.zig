const std = @import("std");

const ParseError = @import("root.zig").ParseError;
const Data = @import("data.zig").Data;
const Dictionary = @import("Dictionary.zig");

const structures = @import("structures.zig");
const Structure = structures.Structure;
const Request = structures.Request;
const serializing = @import("serializing.zig");

pub fn serialize(
    value: anytype,
    writer: *std.io.Writer,
    slice_type: ?structures.SliceType,
) serializing.Error!void {
    const T = @TypeOf(value);
    const type_info = @typeInfo(T);

    switch (T) {
        Data => return value.serialize(writer),
        Structure, Request, Dictionary => return value.serialize(writer),
        structures.ResultStreamN => switch (@as(structures.ResultStreamN, value)) {
            .all_records => return serialize(@as(i8, -1), writer, slice_type),
            .n => |n| return serialize(n, writer, slice_type),
        },
        structures.ResultStreamQueryID => switch (@as(structures.ResultStreamQueryID, value)) {
            .last_statement => return serialize(@as(i8, -1), writer, slice_type),
            .query_id => |qid| return serialize(qid, writer, slice_type),
        },
        else => {}
    }

    switch (type_info) {
        .null => {
            const marker: u8 = 0xC0;
            try writer.writeByte(marker);
        },
        .optional => (
            if (value) |v| try serialize(v, writer, slice_type)
            else try serialize(null, writer, slice_type)
        ),
        .bool => {
            const marker: u8 = if (value) 0xC3 else 0xC2;
            try writer.writeByte(marker);
        },
        .int => |int_type| {
            if (int_type.bits > 64 or int_type.signedness == .unsigned and int_type.bits > 63) @compileError(
                (if (int_type.signedness == .signed) "i" else "u")
                ++ std.fmt.comptimePrint("{d}", .{int_type.bits})
                ++ " is not supported.",
            );
            const int: i64 = @intCast(value);

            const marker: u8 = switch (int) {
                -16...std.math.maxInt(i8) =>
                    @intCast(@mod(0xF0 + int + 16, 0x100)),

                std.math.minInt(i8)...-17 =>
                    0xC8,

                std.math.minInt(i16)...std.math.minInt(i8) - 1,
                std.math.maxInt(i8) + 1...std.math.maxInt(i16) =>
                    0xC9,

                std.math.minInt(i32)...std.math.minInt(i16) - 1,
                std.math.maxInt(i16) + 1...std.math.maxInt(i32) =>
                    0xCA,

                std.math.minInt(i64)...std.math.minInt(i32) - 1,
                std.math.maxInt(i32) + 1...std.math.maxInt(i64) =>
                    0xCB,
            };

            try writer.writeByte(marker);
            try switch (int) {
                -16...std.math.maxInt(i8) => {},

                std.math.minInt(i8)...-17 =>
                    serializing.writeSize(i8, @intCast(int), writer),

                std.math.minInt(i16)...std.math.minInt(i8) - 1,
                std.math.maxInt(i8) + 1...std.math.maxInt(i16) =>
                    serializing.writeSize(i16, @intCast(int), writer),

                std.math.minInt(i32)...std.math.minInt(i16) - 1,
                std.math.maxInt(i16) + 1...std.math.maxInt(i32) =>
                    serializing.writeSize(i32, @intCast(int), writer),

                std.math.minInt(i64)...std.math.minInt(i32) - 1,
                std.math.maxInt(i32) + 1...std.math.maxInt(i64) =>
                    serializing.writeSize(i64, @intCast(int), writer),
            };
        },
        .float => |float_type| {
            if (float_type.bits > 64) @compileError(
                std.fmt.comptimePrint("f{d}", .{float_type.bits})
                ++ " is not supported.",
            );
            const float: f64 = @floatCast(value);

            const marker = 0xC1;
            try writer.writeByte(marker);

            var bytes: [@sizeOf(f64)]u8 = @bitCast(float);
            try writer.writeSliceEndian(u8, &bytes, .big);
        },
        .array => |array_type| switch (array_type.child) {
            u8 => return serialize(
                @as([]const u8, @ptrCast(&value)),
                writer, slice_type
            ),
            else => return for (value) |item| serialize(
                item, writer, slice_type
            ),
        },
        .pointer => |ptr_type| {
            switch (ptr_type.size) {
                .slice => {},
                .one => switch (ptr_type.child) {
                    u8 => return serialize(@as([]const u8, @ptrCast(value)), writer, slice_type),
                    else => return serialize(value.*, writer, slice_type)
                },
                .c => return serialize(value.*, writer, slice_type),
                .many => @compileError(@typeName(T) ++ ": many-item pointers cannot be serialized."),
            }

            switch (ptr_type.child) {
                u8 => {
                    const bytes: []const u8 = value;
                    const len = bytes.len;

                    // []const u8 is implied to be of type string by default
                    // To cast as a byte array, explicitly wrap in a neo4j.Data:
                    // .e.g .id = neo4j.Data{ .bytes = id }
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
                    switch (slice_type orelse .string) {
                        .bytes => {
                            const marker: u8 = switch (len) {
                                0...std.math.maxInt(u8) => 0xCC,
                                std.math.maxInt(u8) + 1...std.math.maxInt(u16) => 0xCD,
                                std.math.maxInt(u16) + 1...std.math.maxInt(u32) => 0xCE,
                                else => return error.DataTooLong
                            };
                            try writer.writeByte(marker);

                            try switch (len) {
                                0...std.math.maxInt(u8) =>
                                    serializing.writeSize(u8, @intCast(len), writer),
                                std.math.maxInt(u8) + 1...std.math.maxInt(u16) =>
                                    serializing.writeSize(u16, @intCast(len), writer),
                                std.math.maxInt(u16) + 1...std.math.maxInt(u32) =>
                                    serializing.writeSize(u32, @intCast(len), writer),
                                else => return error.DataTooLong
                            };
                        },
                        .string => {
                            // Neo4j expects valid UTF-8 for its strings and will replace invalid bytes
                            // with the Replacement Character [0xEF 0xBF 0xBD]
                            // This is likely an error in the type the caller has set,
                            // e.g. raw bytes vs. string
                            if (!std.unicode.utf8ValidateSlice(bytes))
                                return error.InvalidUTF8;

                            const marker: u8 = switch (len) {
                                0...15 => 0x80 + @as(u8, @intCast(len)),
                                16...std.math.maxInt(u8) => 0xD0,
                                std.math.maxInt(u8) + 1...std.math.maxInt(u16) => 0xD1,
                                std.math.maxInt(u16) + 1...std.math.maxInt(u32) => 0xD2,
                                else => return error.DataTooLong
                            };
                            try writer.writeByte(marker);

                            try switch (len) {
                                0...15 => {},
                                16...std.math.maxInt(u8) =>
                                    serializing.writeSize(u8, @intCast(len), writer),
                                std.math.maxInt(u8) + 1...std.math.maxInt(u16) =>
                                    serializing.writeSize(u16, @intCast(len), writer),
                                std.math.maxInt(u16) + 1...std.math.maxInt(u32) =>
                                    serializing.writeSize(u32, @intCast(len), writer),
                                else => return error.DataTooLong
                            };
                        },
                    }

                    try writer.writeAll(bytes);
                },
                else => {
                    const list: []const ptr_type.child = value;
                    const len = list.len;

                    const marker: u8 = switch (len) {
                        0...15 => 0x90 + @as(u8, @intCast(len)),
                        16...std.math.maxInt(u8) => 0xD4,
                        std.math.maxInt(u8) + 1...std.math.maxInt(u16) => 0xD5,
                        std.math.maxInt(u16) + 1...std.math.maxInt(u32) => 0xD6,
                        else => return error.DataTooLong
                    };
                    try writer.writeByte(marker);

                    try switch (len) {
                        0...15 => {},
                        16...std.math.maxInt(u8) =>
                            serializing.writeSize(u8, @intCast(len), writer),
                        std.math.maxInt(u8) + 1...std.math.maxInt(u16) =>
                            serializing.writeSize(u16, @intCast(len), writer),
                        std.math.maxInt(u16) + 1...std.math.maxInt(u32) =>
                            serializing.writeSize(u32, @intCast(len), writer),
                        else => return error.DataTooLong
                    };

                    for (list) |item| try serialize(
                        item, writer, slice_type,
                    );
                },
            }
        },
        .@"struct" => try Dictionary.serializeFromStruct(
            value,
            writer,
        ),
        .@"union" => switch (value) { inline else => |union_value, tag| {
            const metadata = structures.fieldMetadata(
                structures.tagsOf(T),
                @tagName(tag),
            );
            const new_slice_type: ?structures.SliceType = (
                if (metadata) |m| if (@TypeOf(m) == structures.SliceType) m 
                else .string else .string
            );
            try serialize(
                union_value,
                writer,
                new_slice_type,
            );
        } },
        .@"enum" => {
            if (@hasDecl(T, "serialize"))
                return T.serialize(value, writer, slice_type);

            return serialize(@intFromEnum(value), writer, slice_type);
        },
        else => @compileError(@typeName(T) ++ ": " ++ @tagName(type_info) ++ " cannot be serialized."),
    }
}

pub fn fromData(
    comptime T: type,
    data: Data,
    allocator: std.mem.Allocator,
    comptime metadata: anytype,
) ParseError!T {
    switch (T) {
        Data => data,
        Dictionary => switch (data) {
            .dictionary => |dictionary| return dictionary,
            else => return error.ProtocolViolation,
        },
        else => {},
    }

    const info = @typeInfo(T);

    inline for (@typeInfo(Structure).@"union".fields) |s| {
        if (T == s.type) return switch (data) {
            .structure => |structure| switch (structure) {
                inline else => |inner| {
                    if (T != @TypeOf(inner)) return error.ProtocolViolation;
                    return inner;
                },
            },
            else => error.ProtocolViolation
        };
    }
    
    return switch (info) {
        .void, .null => switch (data) {
            .null => null,
            else => error.ProtocolViolation
        },
        .optional => |opt_type| switch (data) {
            .null => null,
            else => try fromData(opt_type.child, data, allocator, metadata)
        },
        .bool => switch (data) {
            .bool => |b| b,
            else => error.ProtocolViolation
        },
        .int => |int_type| switch (data) {
            .integer => |n| {
                if (int_type.bits > 64 or int_type.signedness == .unsigned and int_type.bits > 63) @compileError(
                    (if (int_type.signedness == .signed) "i" else "u")
                    ++ std.fmt.comptimePrint("{d}", .{int_type.bits})
                    ++ " is not supported.",
                );
                return @intCast(n);
            },
            else => error.ProtocolViolation
        },
        .float => |float_type| switch (data) {
            .float => |f| {
                if (float_type.bits > 64) @compileError(
                    std.fmt.comptimePrint("f{d} is not supported.", .{float_type.bits})
                );
                return @floatCast(f);
            },
            else => error.ProtocolViolation
        },
        .array => |array_type| switch (array_type.child) {
            u8 => {
                const slice_type: structures.SliceType = (
                    if (metadata) |m| if (@TypeOf(m) == structures.SliceType) m 
                    else .string else .string
                );

                return switch (data) {
                    .bytes => |b| (
                        if (slice_type != .bytes) error.ProtocolViolation
                        else if (b.len != array_type.len) error.ProtocolViolation
                        else b
                    ),
                    .string => |s| (
                        if (slice_type != .string) error.ProtocolViolation
                        else if (s.len != array_type.len) error.ProtocolViolation
                        else s
                    ),
                    else => error.ProtocolViolation
                };
            },
            else => @compileError("Non-u8 arrays are not supported.")
        },
        .pointer => |ptr_type| switch (ptr_type.size) {
            .slice => switch (ptr_type.child) {
                u8 => {
                    const slice_type: structures.SliceType = (
                        if (metadata) |m| if (@TypeOf(m) == structures.SliceType) m 
                        else .string else .string
                    );

                    return switch (data) {
                        .bytes => |b| (
                            if (slice_type != .bytes) error.ProtocolViolation
                            else b
                        ),
                        .string => |s| (
                            if (slice_type != .string) error.ProtocolViolation
                            else s
                        ),
                        else => error.ProtocolViolation
                    };
                },
                Data => switch (data) {
                    .list => |list| return list,
                    else => error.ProtocolViolation
                },
                else => switch (data) {
                    .list => |list| {
                        defer allocator.free(list);

                        const new_list = try allocator.alloc(ptr_type.child, list.len);
                        errdefer allocator.free(new_list);

                        for (list, 0..) |data_item, i| new_list[i] = try fromData(
                            ptr_type.child,
                            data_item, allocator,
                            metadata
                        );

                        return new_list;
                    },
                    else => error.ProtocolViolation
                }
            },
            else => @compileError("Non-slice pointers are not supported.")
        },
        .@"struct" => {
            if (std.meta.hasFn(T, "fromData"))
                return T.fromData(allocator, data);

            var d = switch (data) {
                .dictionary => |d| d,
                else => return error.ProtocolViolation
            };
            defer d.deinit(allocator);

            return Dictionary.parseToStruct(&d, allocator, T);
        },
        .@"union" => {
            if (std.meta.hasFn(T, "fromData"))
                return T.fromData(allocator, data);

            @compileError(@typeName(T) ++ " is not supported.");
        },
        .@"enum" => switch (data) {
            .integer => |i| @enumFromInt(i),
            else => error.ProtocolViolation
        },
        else => @compileError(@typeName(T) ++ " is not supported.")
    };
}

pub fn deinitContainers(comptime T: type, value: *T, allocator: std.mem.Allocator) void {
    switch (T) {
        Data, Dictionary => {
            value.deinit(allocator);
            return;
        },
        else => {},
    }

    switch (@typeInfo(T)) {
        .optional => |opt_type| {
            const v: *?opt_type.child = value;
            if (v.*) |*non_null| deinitContainers(opt_type.child, non_null, allocator);
        },
        .pointer => |ptr_type| switch (ptr_type.size) {
            .slice => {
                if (ptr_type.is_const) return;

                switch (ptr_type.child) {
                    u8 => return,
                    else =>
                        for (value.*) |*item| deinitContainers(ptr_type.child, item, allocator)
                }
                allocator.free(value.*);
            },
            else => @compileError(@typeName(T) ++ ": non-slice pointer not implemented.")
        },
        .@"struct" => |struct_type| {
            inline for (struct_type.fields) |field| deinitContainers(
                @FieldType(T, field.name),
                &@field(value, field.name),
                allocator
            );
        },
        .@"union" => switch (value.*) { inline else => |*union_value| {
            deinitContainers(@TypeOf(union_value.*), union_value, allocator);
        } },

        .void, .null, .bool, .int, .float, .@"enum",
            => {},

        else =>
            @compileError(@typeName(T) ++ " is unimplemented.")
    }
}
