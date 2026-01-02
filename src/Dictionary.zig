const std = @import("std");

const ParseError = @import("root.zig").ParseError;

const any_value = @import("value.zig");
const Data = @import("data.zig").Data;
const structures = @import("structures.zig");
const serializing = @import("serializing.zig");
const formatting = @import("formatting.zig");

pub const empty = @This(){};

map: std.StringArrayHashMapUnmanaged(Data) = .empty,

pub fn fromParsing(allocator: std.mem.Allocator, size: usize, reader: *std.io.Reader) error{
    ProtocolViolation,

    MissingField,

    OutOfMemory,
}!@This() {
    var self: @This() = .empty;
    errdefer self.deinit(allocator);

    try self.map.ensureTotalCapacity(allocator, size);

    for (0..size) |_| self.map.putAssumeCapacity(
        switch(try Data.parse(allocator, reader)) {
            .string => |s| s,
            else => return error.ProtocolViolation
        },
        try Data.parse(allocator, reader)
    );

    return self;
}

pub fn fromStruct(
    allocator: std.mem.Allocator,
    value: anytype,
    struct_info: std.builtin.Type.Struct,
) error{
    DataTooLong,
    OutOfMemory,
}!@This() {
    var self: @This() = .empty;
    try self.map.ensureTotalCapacity(allocator, struct_info.fields.len);
    errdefer self.deinit(allocator);

    inline for (struct_info.fields) |field| {
        self.map.putAssumeCapacity(field.name, try .fromValue(
            allocator,
            @field(value, field.name), 
            structures.fieldMetadata(structures.tagsOf(@TypeOf(value)), field.name),
        ));
    }
    
    return self;
}

pub fn serialize(self: @This(), writer: *std.io.Writer) serializing.Error!void {
    const len = self.map.entries.len;
    const marker: u8 = switch (len) {
        0...15 => 0xA0 + @as(u8, @intCast(len)),
        16...std.math.maxInt(u8) => 0xD8,
        std.math.maxInt(u8) + 1...std.math.maxInt(u16) => 0xD9,
        std.math.maxInt(u16) + 1...std.math.maxInt(u32) => 0xDA,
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

    const slice = self.map.entries.slice();
    for (slice.items(.key), slice.items(.value)) |_key, _value| {
        const key: []const u8 = _key;
        const value: Data = _value;
        try any_value.serialize(key, writer, .string);
        try any_value.serialize(value, writer, null);
    }
}

pub fn serializeFromStruct(value: anytype, writer: *std.io.Writer) !void {
    const struct_info = @typeInfo(@TypeOf(value)).@"struct";

    const len = struct_info.fields.len;
    const marker: u8 = switch (len) {
        0...15 => 0xA0 + @as(u8, @intCast(len)),
        16...std.math.maxInt(u8) => 0xD8,
        std.math.maxInt(u8) + 1...std.math.maxInt(u16) => 0xD9,
        std.math.maxInt(u16) + 1...std.math.maxInt(u32) => 0xDA,
        else => return error.DataTooLong
    };
    try writer.writeByte(marker);

    switch (len) {
        0...15 => {},
        16...std.math.maxInt(u8) =>
            serializing.writeSize(u8, @intCast(len), writer),
        std.math.maxInt(u8) + 1...std.math.maxInt(u16) =>
            serializing.writeSize(u16, @intCast(len), writer),
        std.math.maxInt(u16) + 1...std.math.maxInt(u32) =>
            serializing.writeSize(u32, @intCast(len), writer),
        else => return error.DataTooLong
    }

    inline for (struct_info.fields) |field| {
        try any_value.serialize(
            field.name,
            writer,
            .string,
        );
        try any_value.serialize(
            @field(value, field.name),
            writer,
            null,
        );
    }
}

pub fn parseToStruct(self: *@This(), allocator: std.mem.Allocator, comptime T: type) ParseError!T {
    var st: T = undefined;

    const struct_info = @typeInfo(T).@"struct";
    var fields_seen = [_]bool{false} ** struct_info.fields.len;

    inline for (struct_info.fields, 0..) |field, i| {
        if (self.map.fetchSwapRemove(field.name)) |entry| {
            const data = entry.value;
            @field(st, field.name) = try any_value.fromData(
                field.type,
                data,
                allocator,
                structures.fieldMetadata(
                    structures.tagsOf(T),
                    field.name
                )
            );

            fields_seen[i] = true;
        }
    }

    inline for (struct_info.fields, 0..) |field, i| {
        if (!fields_seen[i]) {
            if (field.defaultValue()) |default| {
                @field(st, field.name) = default;
            } else {
                std.debug.print("{s}: Missing field \"{s}\"\n", .{@typeName(T), field.name});
                return error.MissingField;
            }
        }
    }

    return st;
}

pub fn deinit(self: *@This(), allocator: std.mem.Allocator) void {
    const slice = self.map.entries.slice();
    const values: []Data = slice.items(.value);
    for (0..values.len) |i| {
        const data: *Data = &values[values.len - 1 - i];
        data.deinit(allocator);
    }

    self.map.deinit(allocator);
}

pub fn format(self: @This(), writer: *std.io.Writer) !void {
    if (self.map.entries.len == 0) return writer.writeAll("Dictionary{}");

    try writer.writeAll("Dictionary{ ");
    defer writer.writeAll(" }") catch {};

    const slice = self.map.entries.slice();
    for (slice.items(.key), slice.items(.value), 0..) |key, entry_value, i| {
        if (i != 0) try writer.writeAll(", ");
        try writer.print("\"{s}\": {f}", .{key, entry_value});
    }
}

pub fn formatStruct(d: anytype, writer: *std.io.Writer) !void {
    const T = @TypeOf(d);
    const fields = @typeInfo(T).@"struct".fields;

    if (fields.len == 0) return writer.writeAll("Dictionary{}");

    try writer.writeAll("Dictionary{ ");
    defer writer.writeAll(" }") catch {};

    inline for (fields, 0..) |field, i| {
        if (i != 0) try writer.writeAll(", ");
        try writer.print("\"{s}\": ", .{field.name});

        try formatting.value(
            @field(d, field.name),
            writer,
            structures.fieldMetadata(structures.tagsOf(T), field.name),
        );
    }
}
