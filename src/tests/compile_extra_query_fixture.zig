//! Code generated with `--parameters-as-struct --extra-query`, compiled and
//! run against a transport that records the URI each request asks for, so
//! what is checked is the query string actually sent rather than the text of
//! the generated code.

const std = @import("std");
const sdk = @import("extra_query_fixture");

const Recorder = struct {
    path: [256]u8 = undefined,
    path_len: usize = 0,
    query: [256]u8 = undefined,
    query_len: ?usize = null,

    fn transport(self: *Recorder) sdk.Transport {
        return .{ .ptr = self, .vtable = &.{ .fetch = fetch } };
    }

    fn sentPath(self: *const Recorder) []const u8 {
        return self.path[0..self.path_len];
    }

    fn fetch(ptr: *anyopaque, allocator: std.mem.Allocator, request: sdk.Transport.Request, body_writer: ?*std.Io.Writer) anyerror!sdk.Transport.Response {
        const self: *Recorder = @ptrCast(@alignCast(ptr));
        const path = switch (request.uri.path) {
            inline else => |value| value,
        };
        @memcpy(self.path[0..path.len], path);
        self.path_len = path.len;
        self.query_len = null;
        if (request.uri.query) |component| {
            const query = switch (component) {
                inline else => |value| value,
            };
            @memcpy(self.query[0..query.len], query);
            self.query_len = query.len;
        }
        if (body_writer) |writer| {
            try writer.writeAll("{}");
            try writer.flush();
        }
        return .{
            .status = .ok,
            .headers = try allocator.alloc(std.http.Header, 0),
            .header_storage = try allocator.alloc(u8, 0),
        };
    }
};

fn initClient(recorder: *Recorder) sdk.Client {
    var client = sdk.Client.init(std.testing.allocator, std.testing.io, "");
    // Nothing listens here: a request that bypassed the transport would fail.
    client.withBaseUrl("http://127.0.0.1:1");
    client.transport = recorder.transport();
    return client;
}

fn expectQuery(recorder: *const Recorder, expected: ?[]const u8) !void {
    if (expected) |want| {
        try std.testing.expect(recorder.query_len != null);
        try std.testing.expectEqualStrings(want, recorder.query[0..recorder.query_len.?]);
    } else {
        try std.testing.expectEqual(@as(?usize, null), recorder.query_len);
    }
}

test "extra pairs follow the declared query parameters" {
    var recorder: Recorder = .{};
    var client = initClient(&recorder);
    defer client.deinit();

    var result = try sdk.listThings(&client, .{
        .limit = 5,
        .name = &.{ "a", "b" },
        .extra_query = &.{
            .{ .name = "cf_role", .value = "core" },
            .{ .name = "cf_role", .value = "edge" },
        },
    });
    result.deinit();
    try std.testing.expectEqualStrings("/things", recorder.sentPath());
    try expectQuery(&recorder, "limit=5&name=a&name=b&cf_role=core&cf_role=edge");
}

test "extra pairs are percent-encoded, name and value alike" {
    var recorder: Recorder = .{};
    var client = initClient(&recorder);
    defer client.deinit();

    var result = try sdk.listThings(&client, .{
        .extra_query = &.{.{ .name = "cf_a b", .value = "x&y=z" }},
    });
    result.deinit();
    try expectQuery(&recorder, "cf_a%20b=x%26y%3Dz");
}

test "an operation with only path parameters still takes extra pairs" {
    var recorder: Recorder = .{};
    var client = initClient(&recorder);
    defer client.deinit();

    var result = try sdk.getThing(&client, .{ .id = 7, .extra_query = &.{.{ .name = "brief", .value = "true" }} });
    result.deinit();
    try std.testing.expectEqualStrings("/things/7", recorder.sentPath());
    try expectQuery(&recorder, "brief=true");

    var bare = try sdk.getThing(&client, .{ .id = 7 });
    bare.deinit();
    try expectQuery(&recorder, null);
}

test "extra pairs join a query fixed in the path with '&'" {
    var recorder: Recorder = .{};
    var client = initClient(&recorder);
    defer client.deinit();

    var result = try sdk.searchFixed(&client, .{ .extra_query = &.{.{ .name = "cf_x", .value = "1" }} });
    result.deinit();
    try expectQuery(&recorder, "kind=all&cf_x=1");
}

test "a declared parameter called extra_query keeps its name" {
    var recorder: Recorder = .{};
    var client = initClient(&recorder);
    defer client.deinit();

    var result = try sdk.oddThing(&client, .{
        .extra_query = "declared",
        .extra_query_ = &.{.{ .name = "cf_x", .value = "1" }},
    });
    result.deinit();
    try expectQuery(&recorder, "extra_query=declared&cf_x=1");
}

test "an operation whose only parameter is its body has no parameters struct" {
    try std.testing.expect(!@hasDecl(sdk, "createThingOptions"));
}
