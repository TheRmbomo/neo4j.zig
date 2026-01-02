const std = @import("std");

pub const Data = @import("data.zig").Data;
pub const Dictionary = @import("Dictionary.zig");

pub const mock = @import("mock.zig");

pub const structures = @import("structures.zig");
pub const Request = structures.Request;
pub const Response = structures.Response;
pub const Structure = structures.Structure;

pub const formatting = @import("formatting.zig");

pub const Transaction = @import("Transaction.zig");
pub const Connection = @import("Connection.zig");

pub const ParseError = error{
    ProtocolViolation,
    MissingField,
    OutOfMemory,
};


test {
    std.testing.refAllDecls(@This());
}
