const std = @import("std");

value: [4]u8,

pub const none = @This(){ .value = .{0, 0, 0, 0} };
// pub const v5_7 = @This(){ .value = .{0, 0, 7, 5} };
pub const v5_6 = @This(){ .value = .{0, 0, 6, 5} };
// pub const v5_4 = @This(){ .value = .{0, 0, 4, 5} };

pub const manifest_v1 = @This(){ .value = .{0, 0, 0x01, 0xFF} };

pub fn format(self: @This(), writer: *std.io.Writer) !void {
    if (std.mem.eql(u8, &self.value, &none.value)) {
        try writer.print("None", .{});
    } else if (std.mem.eql(u8, &self.value, &manifest_v1.value)) {
        try writer.print("Manifest v{d}", .{self.value[2]});
    } else {
        try writer.print("{d}.{d}", .{self.value[3], self.value[2]});
    }
}
