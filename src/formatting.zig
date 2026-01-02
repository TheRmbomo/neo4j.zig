const std = @import("std");

const structures = @import("structures.zig");

const Data = @import("data.zig").Data;
const Dictionary = @import("Dictionary.zig");

pub fn value(
    v: anytype,
    writer: *std.io.Writer,
    comptime metadata: anytype,
) !void {
    const T = @TypeOf(v);

    switch (T) {
        Data, Dictionary => return v.format(writer),
        else => {}
    }

    switch (@typeInfo(T)) {
        .@"union", .@"enum", .@"struct" => {
            if (@hasField(T, "format")) return value.format(writer);
        },
        else => {}
    }

    return switch (@typeInfo(T)) {
        .void => writer.writeAll("{}"),
        // .void => {},
        .optional =>
            if (v == null) writer.writeAll("null")
            else value(v, writer, metadata),
        .bool =>
            writer.print("{any}", .{v}),
        .int =>
            writer.print("{d}", .{v}),
        .float =>
            writer.print("{d:.2}", .{v}),
        .pointer => |ptr_type| switch (ptr_type.child) {
            // []const u8 is implied to be of type string by default
            // To cast as a byte array, explicitly wrap in a bolt.Data structure or 
            u8 => if (
                if (metadata) |m|
                    if (@TypeOf(m) == structures.SliceType) @as(?@TypeOf(m), metadata)
                    else @as(?structures.SliceType, .string)
                else @as(?structures.SliceType, .string)
            ) |slice_type| switch (slice_type) {
                .bytes => bytes(v, writer),
                .string => writer.print("\"{s}\"", .{v}),
            },
            else => switch (ptr_type.size) {
                .slice =>
                    list(ptr_type.child, v, writer, metadata),
                else => @compileError("non-slice pointer formatting not implemented.")
            }
        },
        .@"struct" => Dictionary.formatStruct(v, writer),
        .@"union" => |union_type| {
            if (union_type.tag_type == null or @typeInfo(union_type.tag_type.?) != .@"enum")
                @compileError(@tagName(v) ++ ": Expected tagged union");

            switch (v) { inline else => |union_value, union_tag| {
                if (@typeInfo(@TypeOf(union_value)) != .void) {
                    try writer.writeAll(".{ ");
                }

                try writer.print(".{s}", .{@tagName(union_tag)});

                if (@typeInfo(@TypeOf(union_value)) != .void) {
                    try writer.writeAll(" = ");
                    try value(
                        union_value,
                        writer,
                        null,
                    );
                    try writer.writeAll(" }");
                }
            } }
        },
        .@"enum" => try writer.print("{d}", .{@intFromEnum(v)}),
        else => @compileError(@typeName(T) ++ " is unimplemented.")
    };
}

pub fn bytes(b: []const u8, writer: *std.io.Writer) !void {
    for (b, 0..) |n, i| {
        if (i != 0) try writer.writeByte(' ');
        try writer.print("{X:0>2}", .{n});
    }
}

pub fn list(
    comptime T: type,
    items: []const T,
    writer: *std.io.Writer,
    comptime metadata: anytype,
) !void {
    const len = items.len;

    try writer.writeByte('[');
    defer writer.writeByte(']') catch {};

    if (len == 0) return;

    for (items, 0..) |item, i| {
        if (i != 0) try writer.writeAll(", ");
        if (T == Data) try item.format(writer)
        else try value(item, writer, metadata);
    }
}
