//! A generated client given a `Transport` sends every request through it,
//! streams included, and never opens a connection of its own. These tests
//! hand it a fake transport that answers from a script, which is also the way
//! to test code built on a generated client without a network.

const std = @import("std");
const sdk = @import("provider_fixture");

const Canned = struct {
    status: std.http.Status = .ok,
    body: []const u8 = "{}",
    headers: []const std.http.Header = &.{},
};

const FakeTransport = struct {
    responses: []const Canned,
    /// How many bytes each write of the response body carries, so that a
    /// stream arrives split at awkward places.
    chunk: usize = 1,
    failure: ?anyerror = null,
    calls: usize = 0,
    discarded_error_body: bool = false,
    user_agent: [64]u8 = undefined,
    user_agent_len: usize = 0,
    request_body: [512]u8 = undefined,
    request_body_len: usize = 0,

    fn transport(self: *FakeTransport) sdk.Transport {
        return .{ .ptr = self, .vtable = &.{ .fetch = fetch } };
    }

    fn sentBody(self: *const FakeTransport) []const u8 {
        return self.request_body[0..self.request_body_len];
    }

    fn fetch(ptr: *anyopaque, allocator: std.mem.Allocator, request: sdk.Transport.Request, body_writer: ?*std.Io.Writer) anyerror!sdk.Transport.Response {
        const self: *FakeTransport = @ptrCast(@alignCast(ptr));
        defer self.calls += 1;
        if (self.failure) |err| return err;

        try std.testing.expectEqual(std.http.Method.POST, request.method);
        const path = switch (request.uri.path) {
            inline else => |value| value,
        };
        try std.testing.expectEqualStrings("/v1/messages", path);
        try std.testing.expectEqualStrings("Bearer fixture-key", sdk.findHeader(request.headers, "authorization").?);
        var user_agents: usize = 0;
        for (request.headers) |header| {
            if (!std.ascii.eqlIgnoreCase(header.name, "user-agent")) continue;
            user_agents += 1;
            @memcpy(self.user_agent[0..header.value.len], header.value);
            self.user_agent_len = header.value.len;
        }
        try std.testing.expect(user_agents <= 1);
        var sent: std.Io.Writer = .fixed(&self.request_body);
        try request.body.writeTo(&sent);
        self.request_body_len = sent.end;
        try std.testing.expectEqual(@as(u64, sent.end), request.body.len());

        const canned = self.responses[@min(self.calls, self.responses.len - 1)];
        const discard = request.discard_error_body and canned.status.class() != .success;
        if (discard) self.discarded_error_body = true;
        if (body_writer) |writer| {
            if (!discard) {
                var rest = canned.body;
                while (rest.len > 0) {
                    const n = @min(self.chunk, rest.len);
                    try writer.writeAll(rest[0..n]);
                    rest = rest[n..];
                }
                try writer.flush();
            }
        }

        var size: usize = 0;
        for (canned.headers) |header| size += header.name.len + header.value.len;
        const headers = try allocator.alloc(std.http.Header, canned.headers.len);
        errdefer allocator.free(headers);
        const storage = try allocator.alloc(u8, size);
        var offset: usize = 0;
        for (canned.headers, headers) |source, *copy| {
            @memcpy(storage[offset..][0..source.name.len], source.name);
            copy.name = storage[offset..][0..source.name.len];
            offset += source.name.len;
            @memcpy(storage[offset..][0..source.value.len], source.value);
            copy.value = storage[offset..][0..source.value.len];
            offset += source.value.len;
        }
        return .{ .status = canned.status, .headers = headers, .header_storage = storage };
    }
};

fn initClient(fake: *FakeTransport) sdk.Client {
    var client = sdk.Client.init(std.testing.allocator, std.testing.io, "fixture-key");
    // Nothing listens here: a request that bypassed the transport would fail.
    client.withBaseUrl("http://127.0.0.1:1");
    client.transport = fake.transport();
    return client;
}

fn create(client: *sdk.Client) !void {
    var result = if (comptime @hasDecl(sdk, "messages_postOptions"))
        try sdk.messages_post(client, .{}, .{ .stream = false })
    else
        try sdk.messages_post(client, null, null, null, .{ .stream = false });
    result.deinit();
}

fn stream(client: *sdk.Client, callback: anytype, token: ?*sdk.CancellationToken) !void {
    if (comptime @hasDecl(sdk, "messages_postOptions")) {
        try sdk.messages_postStreaming(client, .{}, .{ .stream = false }, callback, token);
    } else {
        try sdk.messages_postStreaming(client, null, null, null, .{ .stream = false }, callback, token);
    }
}

const Collect = struct {
    events: [4][64]u8 = undefined,
    lens: [4]usize = @splat(0),
    count: usize = 0,
    cancel_after: ?*sdk.CancellationToken = null,
    fail: bool = false,

    pub fn event(self: *@This(), data: []const u8) !void {
        if (self.fail) return error.CallbackRefused;
        @memcpy(self.events[self.count][0..data.len], data);
        self.lens[self.count] = data.len;
        self.count += 1;
        if (self.cancel_after) |token| token.cancel();
    }

    fn get(self: *const @This(), index: usize) []const u8 {
        return self.events[index][0..self.lens[index]];
    }
};

const two_events = "data: {\"text\":\"one\"}\r\n\r\n: a comment\ndata: {\"text\":\n" ++
    "data: \"two\"}\n\ndata: [DONE]\n\ndata: {\"text\":\"after\"}\n\n";

test "a request goes through the client's transport" {
    var fake: FakeTransport = .{ .responses = &.{.{ .body = "{\"id\":\"one\"}" }} };
    var client = initClient(&fake);
    defer client.deinit();
    try create(&client);
    try std.testing.expectEqual(@as(usize, 1), fake.calls);
    const sent = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, fake.sentBody(), .{});
    defer sent.deinit();
    try std.testing.expectEqual(false, sent.value.object.get("stream").?.bool);
}

test "a throttled request is retried through the transport" {
    var fake: FakeTransport = .{ .responses = &.{
        .{ .status = .too_many_requests, .body = "slow down", .headers = &.{.{ .name = "Retry-After", .value = "0" }} },
        .{},
    } };
    var client = initClient(&fake);
    defer client.deinit();
    client.retry = .{ .max_retries = 1 };
    try create(&client);
    try std.testing.expectEqual(@as(usize, 2), fake.calls);
}

test "a transport's error reaches the caller" {
    var fake: FakeTransport = .{ .responses = &.{.{}}, .failure = error.ConnectionRefused };
    var client = initClient(&fake);
    defer client.deinit();
    try std.testing.expectError(error.ConnectionRefused, create(&client));
}

test "a stream is parsed as the transport writes it, a byte at a time" {
    var fake: FakeTransport = .{ .responses = &.{.{ .body = two_events }} };
    var client = initClient(&fake);
    defer client.deinit();
    var callback: Collect = .{};
    try stream(&client, &callback, null);
    try std.testing.expectEqual(@as(usize, 2), callback.count);
    try std.testing.expectEqualStrings("{\"text\":\"one\"}", callback.get(0));
    try std.testing.expectEqualStrings("{\"text\":\n\"two\"}", callback.get(1));
    const sent = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, fake.sentBody(), .{});
    defer sent.deinit();
    try std.testing.expectEqual(true, sent.value.object.get("stream").?.bool);
}

test "a stream's last event needs no blank line after it" {
    var fake: FakeTransport = .{ .responses = &.{.{ .body = "data: last" }}, .chunk = 64 };
    var client = initClient(&fake);
    defer client.deinit();
    var callback: Collect = .{};
    try stream(&client, &callback, null);
    try std.testing.expectEqual(@as(usize, 1), callback.count);
    try std.testing.expectEqualStrings("last", callback.get(0));
}

test "a stream answered with an error status hands no events on" {
    var fake: FakeTransport = .{ .responses = &.{.{ .status = .bad_request, .body = "data: not an event\n\n" }} };
    var client = initClient(&fake);
    defer client.deinit();
    var callback: Collect = .{};
    try std.testing.expectError(error.ResponseError, stream(&client, &callback, null));
    try std.testing.expect(fake.discarded_error_body);
    try std.testing.expectEqual(@as(usize, 0), callback.count);
}

test "a callback's error ends the stream" {
    var fake: FakeTransport = .{ .responses = &.{.{ .body = two_events }} };
    var client = initClient(&fake);
    defer client.deinit();
    var callback: Collect = .{ .fail = true };
    try std.testing.expectError(error.CallbackRefused, stream(&client, &callback, null));
}

test "a cancelled stream stops at the transport's next write" {
    var fake: FakeTransport = .{ .responses = &.{.{ .body = two_events }} };
    var client = initClient(&fake);
    defer client.deinit();
    var token: sdk.CancellationToken = .init();
    var callback: Collect = .{ .cancel_after = &token };
    try std.testing.expectError(error.Cancelled, stream(&client, &callback, &token));
    try std.testing.expectEqual(@as(usize, 1), callback.count);
}

test "a stream's lines are bounded" {
    const long = "data: " ++ @as([300 * 1024]u8, @splat('x'));
    var fake: FakeTransport = .{ .responses = &.{.{ .body = long }}, .chunk = 4096 };
    var client = initClient(&fake);
    defer client.deinit();
    var callback: Collect = .{};
    try std.testing.expectError(error.SseLineTooLong, stream(&client, &callback, null));
}

test "a JSON null where an array is documented reads as an empty array" {
    const Item = struct { id: i64 };
    var empty = try sdk.parseBody([]const Item, std.testing.allocator, "null");
    defer empty.deinit();
    try std.testing.expectEqual(@as(usize, 0), empty.value.len);

    var some = try sdk.parseBody([]const Item, std.testing.allocator, "[{\"id\":7}]");
    defer some.deinit();
    try std.testing.expectEqual(@as(i64, 7), some.value[0].id);

    // A string is not an array, and null is still no string.
    try std.testing.expectError(error.UnexpectedToken, sdk.parseBody([]const u8, std.testing.allocator, "null"));
    // Nor is anything else made of a null.
    try std.testing.expectError(error.UnexpectedToken, sdk.parseBody(Item, std.testing.allocator, "null"));
}

test "the client's user_agent is sent, unless default_headers carry one" {
    var fake: FakeTransport = .{ .responses = &.{.{ .body = "{\"id\":\"one\"}" }} };
    var client = initClient(&fake);
    defer client.deinit();

    client.user_agent = null;
    try create(&client);
    try std.testing.expectEqual(@as(usize, 0), fake.user_agent_len);

    client.user_agent = "fixture/1.0";
    try create(&client);
    try std.testing.expectEqualStrings("fixture/1.0", fake.user_agent[0..fake.user_agent_len]);

    client.default_headers = &.{.{ .name = "user-agent", .value = "chosen/2.0" }};
    try create(&client);
    try std.testing.expectEqualStrings("chosen/2.0", fake.user_agent[0..fake.user_agent_len]);
}
