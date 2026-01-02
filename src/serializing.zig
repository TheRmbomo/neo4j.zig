const std = @import("std");

pub const Error = error{
    InvalidUTF8,
    DataTooLong,
    WriteFailed,
};

pub fn writeSize(
    comptime T: type,
    value: T,
    writer: *std.io.Writer,
) !void {
    if (@typeInfo(T) != .int)
        @compileError("writeSize value expects integer value");

    var bytes: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &bytes, @intCast(value), .big);
    try writer.writeAll(&bytes);
}
