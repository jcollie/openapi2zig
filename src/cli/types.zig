const std = @import("std");
const model_names = @import("../generators/unified/model_names.zig");

pub const ResourceWrapperMode = enum {
    none,
    tags,
    paths,
    hybrid,
};

pub const MultipleClientsMode = enum {
    per_tag,
    per_endpoint,

    pub fn displayName(self: MultipleClientsMode) []const u8 {
        return switch (self) {
            .per_tag => "PerTag",
            .per_endpoint => "PerEndpoint",
        };
    }
};

/// How operation ids become Zig declaration names.
pub const OperationNameMode = enum {
    /// Keep an operation id that is already a valid identifier exactly as the
    /// spec's author wrote it.
    preserve,
    /// Lowercase the first letter of every operation name, and capitalize the
    /// first letter of every parameters struct type, so functions and types
    /// follow Zig's naming conventions whatever case the spec used.
    camel_case,
};

/// The declaration name to give one operation in place of the one derived
/// from its operation id.
pub const OperationNameOverride = struct {
    operation_id: []const u8,
    name: []const u8,
};

pub const FileKind = enum {
    models,
    runtime,
    client,

    pub fn fromString(value: []const u8) ?FileKind {
        if (std.mem.eql(u8, value, "models")) return .models;
        if (std.mem.eql(u8, value, "runtime")) return .runtime;
        if (std.mem.eql(u8, value, "client")) return .client;
        return null;
    }

    pub fn defaultName(self: FileKind) []const u8 {
        return switch (self) {
            .models => "models.zig",
            .runtime => "runtime.zig",
            .client => "client.zig",
        };
    }
};

pub const FileNameOverrides = struct {
    models: ?[]const u8 = null,
    runtime: ?[]const u8 = null,
    client: ?[]const u8 = null,

    pub fn get(self: FileNameOverrides, kind: FileKind) ?[]const u8 {
        return switch (kind) {
            .models => self.models,
            .runtime => self.runtime,
            .client => self.client,
        };
    }

    pub fn set(self: *FileNameOverrides, kind: FileKind, name: []const u8) error{DuplicateFileOverride}!void {
        switch (kind) {
            .models => {
                if (self.models != null) return error.DuplicateFileOverride;
                self.models = name;
            },
            .runtime => {
                if (self.runtime != null) return error.DuplicateFileOverride;
                self.runtime = name;
            },
            .client => {
                if (self.client != null) return error.DuplicateFileOverride;
                self.client = name;
            },
        }
    }

    pub fn any(self: FileNameOverrides) bool {
        return self.models != null or self.runtime != null or self.client != null;
    }
};

pub const CliArgs = struct {
    input_path: []const u8,
    output_path: ?[]const u8 = null,
    base_url: ?[]const u8 = null,
    resource_wrappers: ResourceWrapperMode = .paths,
    models_only: bool = false,
    multiple_files: bool = false,
    multiple_clients: ?MultipleClientsMode = null,
    file_names: FileNameOverrides = .{},
    /// Optional import path to an existing runtime.zig. When set, no
    /// runtime.zig is generated and the client imports this path instead.
    /// The path is relative to the generated client file.
    runtime_module: ?[]const u8 = null,
    /// OpenAPI tags to include. When empty, no tag filtering is applied.
    /// The slice is freed by `deinit(allocator)` when `owns_tags` is true.
    tags: []const []const u8 = &.{},
    /// Whether `tags` was allocated by the parser and must be freed.
    owns_tags: bool = false,
    force: bool = false,
    /// Generate only the runtime module. The input spec is not required and,
    /// when given, is ignored entirely.
    runtime_only: bool = false,
    /// Wrap non-body method parameters in a single `options` struct instead of
    /// emitting them as individual function arguments.
    parameters_as_struct: bool = false,
    /// Suffix of the type name of each operation's parameters struct, when
    /// `parameters_as_struct` is set.
    params_suffix: []const u8 = "Options",
    operation_names: OperationNameMode = .preserve,
    /// Names to use for particular operations, by operation id, exactly as
    /// given: `operation_names` does not apply to them. For resolving a
    /// collision without the underscore suffix it would otherwise get.
    /// The slice is freed by `deinit(allocator)` when
    /// `owns_operation_name_overrides` is true.
    operation_name_overrides: []const OperationNameOverride = &.{},
    owns_operation_name_overrides: bool = false,
    /// Turn a schema's `enum` into a Zig enum rather than `[]const u8`. Off by
    /// default, because it changes the type of every field carrying one.
    generate_enums: bool = false,
    /// Carry the specification's summaries and descriptions into the output
    /// as doc comments -- on each operation and its parameters, and on each
    /// model and its fields -- rather than as plain comments, or not at all.
    doc_comments: bool = false,
    /// The `User-Agent` a generated client sends unless its `default_headers`
    /// carry one: the default of its `user_agent` field, which a program can
    /// still change. Null sends none of the client's own, which leaves the
    /// standard library's `zig/<version> (std.http)` when the client uses
    /// `std.http.Client`, and nothing at all through a `Transport` that adds
    /// none. Some servers refuse a request with no `User-Agent`.
    user_agent: ?[]const u8 = null,
    /// Declare `operation_info`, a namespace with one `OperationInfo` per
    /// operation: its method and path, its summary, and each parameter's
    /// location, description and allowed values, for a program that has to
    /// know them at run time -- a command line built over the client, say.
    operation_info: bool = false,
    /// Give every parameters struct an `extra_query` field, a slice of
    /// `QueryParam` sent after the parameters the description declares. It is
    /// for query parameters the description cannot know about -- filters a
    /// server builds at run time, such as NetBox's `cf_<name>` custom-field
    /// filters. Needs `parameters_as_struct`; off by default, so existing
    /// output is unchanged.
    extra_query: bool = false,
    /// How component schema names become Zig type names.
    model_naming: model_names.Mode = .raw,
    /// Emit a `Pager` and `...Pages` functions for operations marked `x-ms-pageable`.
    pagination: bool = false,
    /// Declare named string enums as Zig enums.
    string_enums: bool = false,
    /// Emit `ApiError` and `parseApiError` for the API's common error model.
    typed_errors: bool = false,
    /// Put the operations of each tag in their own file (`client/<tag>.zig`).
    split_by_tag: bool = false,
    /// Generate a complete SDK repository (sources plus build files, docs,
    /// CI workflows and examples) instead of bare Zig sources.
    sdk: bool = false,
    /// Path to the SDK config file. Defaults to `<output>/openapi2zig.json`.
    sdk_config_path: ?[]const u8 = null,
    /// SDK package name, used when no config file exists yet.
    sdk_name: ?[]const u8 = null,

    pub fn deinit(self: *CliArgs, allocator: std.mem.Allocator) void {
        if (self.owns_tags) allocator.free(self.tags);
        self.tags = &.{};
        self.owns_tags = false;
        if (self.owns_operation_name_overrides) allocator.free(self.operation_name_overrides);
        self.operation_name_overrides = &.{};
        self.owns_operation_name_overrides = false;
    }
};

pub const ParsedArgs = struct {
    args: CliArgs,
    upgrade: bool = false,
    help: bool = false,

    pub fn deinit(self: *ParsedArgs, allocator: std.mem.Allocator) void {
        self.args.deinit(allocator);
    }
};
