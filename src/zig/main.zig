//! PrintableBinary CLI - Thin I/O adapter around the core library
//!
//! This is a hexagonal architecture adapter that handles:
//! - Command line argument parsing
//! - File/stdin reading
//! - Stdout/stderr writing
//! - Exit codes
//!
//! All encoding/decoding logic is in the core library.

const std = @import("std");
const pb = @import("printable_binary");
const identity = @import("platform_identity.zig");
const cli_textual = @import("cli_textual.zig");
const cli_recovery = @import("cli_recovery.zig");
const cli = @import("cli_options.zig");
const container = @import("cli_container.zig");

// ============================================================================
// I/O Adapters (Zig 0.16 buffered I/O — io threaded through)
// ============================================================================

// Module-level pointer to the environ_map so writeStats (which can be called
// from any error path without explicit io threading) can still check the
// mute env var. Set once at the start of main().
var g_environ_map: ?*const std.process.Environ.Map = null;

// Module-level Io handle so fire-and-forget stderr/stdout writers (writeStats,
// writeStdout, and the ad-hoc warning writes inside encode/decode branches)
// can emit text without threading io through every call site. Set once at the
// start of main(). Using std.Io.File.{stderr,stdout}().writeStreamingAll is
// the portable Zig 0.16 way for unbuffered stderr/stdout writes; the previous
// raw POSIX-syscall approach didn't compile on Windows because Windows has no
// POSIX write syscall and the libc shim expects a HANDLE, not an i32 fd.
var g_io: ?std.Io = null;
var g_allocator: ?std.mem.Allocator = null;
var g_ndjson = false;
var g_output_bytes: usize = 0;
var g_recovery_summary: pb.recovery.Summary = .{};
var g_warnings: [8][]const u8 = undefined;
var g_warning_count: usize = 0;
var g_warning_total: usize = 0;

fn fatalExit() noreturn {
    if (g_ndjson) {
        if (g_io) |io| {
            if (g_allocator) |allocator| {
                if (cli_recovery.incompleteLine(allocator, g_warnings[0..g_warning_count], g_warning_total - g_warning_count)) |line| {
                    std.Io.File.stderr().writeStreamingAll(io, line) catch {};
                    std.Io.File.stderr().writeStreamingAll(io, "\n") catch {};
                    allocator.free(line);
                    std.process.exit(1);
                } else |_| {}
            }
            std.Io.File.stderr().writeStreamingAll(io,
                "{\"type\":\"summary\",\"complete\":false,\"invalid_events\":null,\"invalid_bytes\":null,\"input_bytes\":null,\"output_bytes\":null}\n") catch {};
        }
    }
    std.process.exit(1);
}

// Fire-and-forget unbuffered write helper. Drops the write on the floor if
// io isn't initialized yet (shouldn't happen since main() sets g_io before
// anything that could call writeStats/writeStdout) or if the underlying
// write fails. Matches the prior fire-and-forget semantics: no buffering,
// no error propagation, just emit the bytes and move on.
fn rawWriteAll(file: std.Io.File, bytes: []const u8) void {
    const io = g_io orelse return;
    if (g_ndjson and file.handle == std.Io.File.stderr().handle) {
        const allocator = g_allocator orelse return;
        if (std.mem.startsWith(u8, bytes, "Warning")) {
            g_warning_total += 1;
            if (g_warning_count < g_warnings.len) {
                g_warnings[g_warning_count] = allocator.dupe(u8, bytes) catch return;
                g_warning_count += 1;
            }
            return;
        }
        const message = std.json.Stringify.valueAlloc(allocator,
            .{ .type = "error", .fatal = true, .message = bytes }, .{}) catch return;
        defer allocator.free(message);
        file.writeStreamingAll(io, message) catch {};
        file.writeStreamingAll(io, "\n") catch {};
        return;
    }
    file.writeStreamingAll(io, bytes) catch {};
}

fn readInput(io: std.Io, allocator: std.mem.Allocator, file_path: ?[]const u8) ![]u8 {
    if (file_path) |path| {
        if (!std.mem.eql(u8, path, "-")) {
            const file = try std.Io.Dir.cwd().openFile(io, path, .{});
            defer file.close(io);
            var buf: [4096]u8 = undefined;
            var r = file.reader(io, &buf);
            return try r.interface.allocRemaining(allocator, .unlimited);
        }
    }
    var buf: [4096]u8 = undefined;
    var r = std.Io.File.stdin().readerStreaming(io, &buf);
    return try r.interface.allocRemaining(allocator, .unlimited);
}

fn writeOutput(io: std.Io, data: []const u8, to_stderr: bool) !void {
    var buf: [4096]u8 = undefined;
    if (to_stderr) {
        var w = std.Io.File.stderr().writerStreaming(io, &buf);
        try w.interface.writeAll(data);
        try w.interface.flush();
    } else {
        var w = std.Io.File.stdout().writerStreaming(io, &buf);
        try w.interface.writeAll(data);
        try w.interface.flush();
        g_output_bytes += data.len;
    }
}

fn writeStats(comptime fmt: []const u8, args: anytype) void {
    if (g_ndjson) {
        if (comptime !(std.mem.startsWith(u8, fmt, "Warning") or std.mem.startsWith(u8, fmt, "Error") or
            std.mem.indexOf(u8, fmt, "error:") != null)) return;
        var buffer: [1024]u8 = undefined;
        rawWriteAll(std.Io.File.stderr(), std.fmt.bufPrint(&buffer, fmt, args) catch return);
        return;
    }
    // Fatal diagnostics are not statistics.
    if (comptime !(std.mem.startsWith(u8, fmt, "Error") or std.mem.indexOf(u8, fmt, "error:") != null)) {
        if (g_environ_map) |env| {
            if (env.get("PRINTABLE_BINARY_MUTE_STATS")) |v| {
                if (v.len > 0 and v[0] == '1') return;
            }
        }
    }
    // Fire-and-forget unbuffered write to stderr (no allocation, no buffering).
    var msg_buf: [1024]u8 = undefined;
    const msg = std.fmt.bufPrint(&msg_buf, fmt, args) catch return;
    rawWriteAll(std.Io.File.stderr(), msg);
}

/// Report end-to-end CLI throughput in input bytes so expansion from UTF-8
/// glyphs cannot be mistaken for codec speed; the timer includes read and write I/O.
fn writeInputThroughput(io: std.Io, input_bytes_read: usize, started_at: std.Io.Timestamp) !void {
    const finished = std.Io.Timestamp.now(io, .awake);
    const elapsed_seconds = @max(
        @as(f64, @floatFromInt(finished.nanoseconds - started_at.nanoseconds)) / 1_000_000_000.0,
        0.0005,
    );
    const megabytes = @as(f64, @floatFromInt(input_bytes_read)) / 1_000_000.0;
    if (g_ndjson) {
        const allocator = g_allocator.?;
        const line = try cli_recovery.summaryLine(allocator, .{
            .summary = g_recovery_summary, .input_bytes = input_bytes_read, .output_bytes = g_output_bytes,
            .elapsed_seconds = elapsed_seconds, .debug = @import("builtin").mode == .Debug,
            .warnings = g_warnings[0..g_warning_count], .warnings_omitted = g_warning_total - g_warning_count,
        });
        defer allocator.free(line);
        try std.Io.File.stderr().writeStreamingAll(io, line);
        try std.Io.File.stderr().writeStreamingAll(io, "\n");
        return;
    }
    writeStats("Input throughput: {d:.2} MB read in {d:.3} s ({d:.2} MB/s)\n", .{
        megabytes,
        elapsed_seconds,
        megabytes / elapsed_seconds,
    });
}
fn writeStdout(data: []const u8) void {
    rawWriteAll(std.Io.File.stdout(), data);
}


// ============================================================================
// Main Entry Point
// ============================================================================

pub fn main(init: std.process.Init) void {
    const status = runCli(init) catch |err| {
        writeStats("Error: {s}\n", .{@errorName(err)});
        fatalExit();
    };
    if (status != 0) std.process.exit(status);
}

fn runCli(init: std.process.Init) !u8 {
    const allocator = init.gpa;
    const io = init.io;
    g_environ_map = init.environ_map;
    g_io = io;
    g_allocator = allocator;
    defer for (g_warnings[0..g_warning_count]) |warning| allocator.free(warning);

    // Materialize argv as []const []const u8 (toSlice gives [:0]const u8 entries)
    const args_z = try init.minimal.args.toSlice(init.arena.allocator());
    const args_buf = try init.arena.allocator().alloc([]const u8, args_z.len);
    for (args_z, 0..) |a, idx| args_buf[idx] = a;
    for (args_buf) |arg| if (std.mem.eql(u8, arg, "--ndjson-stderr")) { g_ndjson = true; };
    if (@import("builtin").mode == .Debug and !g_ndjson)
        rawWriteAll(std.Io.File.stderr(), "\x1b[33mDEBUG BUILD!\x1b[0m\n");

    for (args_buf) |a| {
        if (std.mem.eql(u8, a, "--bench")) {
            runBench(io, allocator) catch |e| {
                writeStats("bench error: {}\n", .{e});
                fatalExit();
            };
            return 0;
        }
    }

    const opts = cli.parseArgs(allocator, args_buf) catch |err| {
        switch (err) {
            error.UnknownOption => writeStats("Error: Unknown option\n", .{}),
            error.InvalidFormat => writeStats("Error: Invalid format specification\n", .{}),
            error.MissingValue => writeStats("Error: Missing value for option\n", .{}),
            error.MultipleInputFiles => writeStats("Error: Multiple input files specified\n", .{}),
            else => writeStats("Error parsing arguments: {}\n", .{err}),
        }
        fatalExit();
    };
    // Free allocated strings on exit
    defer if (opts.input_file) |f| allocator.free(f);
    defer if (opts.preserve_chars) |p| allocator.free(p);
    if (opts.ndjson_stderr and (opts.passthrough_mode and !opts.decode_mode or opts.container or opts.hexlike) or
        opts.strict and (!opts.decode_mode or opts.container or opts.hexlike)) {
        writeStats("Error: incompatible diagnostic/strict options\n", .{});
        fatalExit();
    }

    if (opts.help_mode) {
        cli.printUsage(io, allocator, g_ndjson);
        return 0;
    }
    if (opts.about_mode) {
        writeStdout("printable-binary 1.0.0 (Zig) Encode bytes as printable UTF-8; " ++ identity.fields ++ "\n");
        return 0;
    }

    cli_textual.validate(opts.codec, opts.decode_mode) catch |err| {
        switch (err) {
            error.TextualModeRequired => writeStats("Error: --untagged/--raw-input requires --textual\n", .{}),
            error.RawInputEncodeOnly => writeStats("Error: --raw-input requires textual encoding, not decoding\n", .{}),
            else => writeStats("Error: incompatible codec modes ({s})\n", .{@errorName(err)}),
        }
        fatalExit();
    };
    const chars = opts.preserve_chars orelse "";
    if (chars.len != 0 and (opts.container or opts.hexlike or (opts.codec.active() and !opts.codec.untagged) or
        (opts.strip_whitespace and std.mem.indexOfScalar(u8, chars, ' ') != null))) {
        writeStats("Error: --preserve requires untagged data without --container, --hexlike or stripping preserved space\n", .{});
        fatalExit();
    }
    if (opts.codec.active() and (opts.container or opts.hexlike or opts.format_mode or opts.passthrough_mode or
        opts.tabs_mode or opts.crlf_mode or (opts.codec.textual and opts.strip_whitespace)))
    {
        writeStats("Error: incompatible formatting, container or preservation options for textual/tag-aware mode\n", .{});
        fatalExit();
    }

    // The Zig build uses a compiled-in map and cannot honor a runtime PRINTABLE_BINARY_MAP
    // file (unlike the C/Lua/Node builds). Say so explicitly instead of silently ignoring it.
    if (g_environ_map) |env| {
        if (env.get("PRINTABLE_BINARY_MAP")) |_| {
            rawWriteAll(std.Io.File.stderr(), "Warning: PRINTABLE_BINARY_MAP is ignored by the Zig build (compiled-in map); use the C, Lua, or Node build for custom maps.\n");
        }
    }

    if (opts.mappings_mode != .none) {
        try cli.printMappings(opts.mappings_mode, writeStdout);
        return 0;
    }

    // Measure the user-visible pipeline: input read, codec work, and output write.
    const throughput_started_at = std.Io.Timestamp.now(io, .awake);

    // Read input (I/O boundary)
    const raw_input = readInput(io, allocator, opts.input_file) catch |err| {
        writeStats("Error reading input: {}\n", .{err});
        fatalExit();
    };
    defer allocator.free(raw_input);

    // Apply byte range if specified (policy logic lives in core library)
    var input: []const u8 = raw_input;
    var input_base: usize = 0;
    if (opts.range_start != null or opts.range_end != null) {
        const range = pb.applyRange(raw_input.len, opts.range_start, opts.range_end);
        switch (range.warning) {
            .start_exceeds_input => writeStats("Warning: start offset {d} exceeds input size {d}\n", .{
                opts.range_start orelse 0, raw_input.len,
            }),
            .empty_range => writeStats("Warning: start offset exceeds end offset, empty range\n", .{}),
            .end_clamped => writeStats("Warning: end offset {d} exceeds input size {d}, clamping to {d}\n", .{
                opts.range_end orelse 0, raw_input.len, raw_input.len - 1,
            }),
            .none => {},
        }
        input = raw_input[range.offset .. range.offset + range.length];
        input_base = range.offset;
    }

    if (opts.decode_mode and !opts.container and !opts.hexlike) {
        if (opts.passthrough_mode) rawWriteAll(std.Io.File.stderr(), "Warning: --passthrough ignored in decode mode\n");
        if (!opts.codec.active() and opts.spaces_mode and opts.strip_whitespace and
            (std.mem.indexOf(u8, input, "\n  ") != null or std.mem.indexOf(u8, input, "\r  ") != null))
            writeStats("Warning: spaces after newline are treated as data in --spaces mode\n", .{});
        if (!opts.codec.active() and pb.detectHexlike(input)) rawWriteAll(std.Io.File.stderr(),
            "Warning: input appears to contain hexlike (Οχ) encoding; use --hexlike -d to decode\n");
        var sink: cli_recovery.Sink = .{ .io = io, .ndjson = opts.ndjson_stderr, .input_base = input_base };
        const decoded = if (opts.codec.auto_decode)
            try pb.recovery.decodeAuto(allocator, input, .{ .spaces = opts.spaces_mode, .strip_whitespace = opts.strip_whitespace }, &sink)
        else if (opts.codec.textual)
            (if (opts.codec.untagged) try pb.recovery.decodeTextualPayloadPreserve(allocator, input, chars, &sink)
             else try pb.recovery.decodeTextual(allocator, input, &sink))
        else try pb.recovery.decodeBytewise(allocator, input, .{ .preserve_chars = chars, .spaces = opts.spaces_mode, .strip_whitespace = opts.strip_whitespace }, &sink);
        defer allocator.free(decoded.bytes);
        g_recovery_summary = decoded.summary;
        if (!opts.strict or decoded.summary.invalid_events == 0) try writeOutput(io, decoded.bytes, false);
        if (!g_ndjson and decoded.summary.invalid_events != 0) {
            var buffer: [128]u8 = undefined;
            rawWriteAll(std.Io.File.stderr(), try std.fmt.bufPrint(&buffer, "Invalid input: {d} events, {d} bytes\n",
                .{ decoded.summary.invalid_events, decoded.summary.invalid_bytes }));
        }
        writeStats("Decoding mode: Input size is {d} bytes\n", .{input.len});
        writeStats("Decoded result size: {d} bytes\n", .{decoded.bytes.len});
        try writeInputThroughput(io, raw_input.len, throughput_started_at);
        return decoded.summary.exitCode();
    }

    if (opts.codec.active()) {
        const output = cli_textual.convert(allocator, input, opts.codec, opts.decode_mode, .{
            .preserve_chars = chars,
            .spaces = opts.spaces_mode,
            .strip_whitespace = opts.strip_whitespace,
        }) catch |err| {
            if (err == error.AlreadyTaggedInput) {
                writeStats("Error: input starts with a reserved tag; use --raw-input to encode literal source bytes\n", .{});
            } else writeStats("Codec error: {s}\n", .{@errorName(err)});
            fatalExit();
        };
        defer allocator.free(output);
        writeStats("Processed {d} input bytes to {d} output bytes\n", .{ input.len, output.len });
        try writeOutput(io, output, false);
        try writeInputThroughput(io, raw_input.len, throughput_started_at);
        return 0;
    }

    if (opts.container) {
        container.handleContainer(writeStats, writeOutput, fatalExit, io, allocator, opts, input) catch |err| {
            writeStats("Container error: {}\n", .{err});
            fatalExit();
        };
        try writeInputThroughput(io, raw_input.len, throughput_started_at);
        return 0;
    }

    if (opts.decode_mode) {
        // Decode mode - call core library
        if (opts.passthrough_mode) {
            writeStats("Warning: --passthrough ignored in decode mode\n", .{});
        }

        if (opts.hexlike) {
            // Hexlike decode
            const dr = pb.hexlikeDecode(allocator, input, .{
                .spaces = opts.spaces_mode,
            }) catch |err| {
                writeStats("Decode error: {}\n", .{err});
                fatalExit();
            };
            defer allocator.free(dr.data);

            // Warn if no Οχ sequences found
            if (!dr.found_hex) {
                const m: []const u8 = "Warning: no hexlike (\xCE\x9F\xCF\x87) sequences found in input\n";
                rawWriteAll(std.Io.File.stderr(), m);
            }

            // Warn if PB-style encoding detected
            const de_info = pb.detectDoubleEncode(input, 0.05);
            if (de_info.detected != 0) {
                const m: []const u8 = "Warning: input appears to contain standard printable-binary encoding\n";
                rawWriteAll(std.Io.File.stderr(), m);
            }

            writeStats("Decoding mode: Input size is {d} bytes\n", .{input.len});
            writeStats("Decoded result size: {d} bytes\n", .{dr.data.len});
            try writeOutput(io, dr.data, false);
        } else {
            // Regular PB decode

            // Warn about spaces after newlines in spaces + strip-whitespace mode
            // (two consecutive spaces after newline suggests indentation being treated as data)
            if (opts.spaces_mode and opts.strip_whitespace) {
                var prev1: u8 = 0;
                var prev2: u8 = 0;
                for (input) |c| {
                    if (c == ' ' and prev1 == ' ' and (prev2 == '\n' or prev2 == '\r')) {
                        writeStats("Warning: spaces after newline are treated as data in --spaces mode\n", .{});
                        break;
                    }
                    prev2 = prev1;
                    prev1 = c;
                }
            }

            // Warn if hexlike encoding detected in regular PB decode
            if (pb.detectHexlike(input)) {
                const m: []const u8 = "Warning: input appears to contain hexlike (\xCE\x9F\xCF\x87) encoding; use --hexlike -d to decode\n";
                rawWriteAll(std.Io.File.stderr(), m);
            }

            const decoded = pb.decode(allocator, input, .{
                .spaces = opts.spaces_mode,
                .strip_whitespace = opts.strip_whitespace,
            }) catch |err| {
                writeStats("Decode error: {}\n", .{err});
                fatalExit();
            };
            defer allocator.free(decoded);

            writeStats("Decoding mode: Input size is {d} bytes\n", .{input.len});
            writeStats("Decoded result size: {d} bytes\n", .{decoded.len});
            try writeOutput(io, decoded, false);
        }
    } else {
        // Encode mode - check for double-encoding first
        if (!opts.no_double_encode_check) {
            const de_info = pb.detectDoubleEncode(input, 0.05);
            if (de_info.detected != 0) {
                var msg_buf: [256]u8 = undefined;
                const msg = std.fmt.bufPrint(&msg_buf, "Warning: Input appears to already be printable-binary encoded ({d:.1}% detection).\n         Use --no-double-encode-check to suppress this warning.\n", .{de_info.confidence * 100.0}) catch unreachable;
                rawWriteAll(std.Io.File.stderr(), msg);
            }
        }

        if (opts.passthrough_mode) {
            try writeOutput(io, input, false);
        }

        if (opts.hexlike) {
            // Hexlike encode
            const encoded = pb.hexlikeEncode(allocator, input, .{
                .spaces = opts.spaces_mode,
            }) catch |err| {
                writeStats("Encode error: {}\n", .{err});
                fatalExit();
            };
            defer allocator.free(encoded);

            writeStats("Encoded {d} bytes of input to {d} bytes\n", .{ input.len, encoded.len });
            try writeOutput(io, encoded, opts.passthrough_mode);
        } else {
            // Regular PB encode
            const encoded = pb.encode(allocator, input, .{
                .spaces = opts.spaces_mode,
                .tabs = opts.tabs_mode,
                .crlf = opts.crlf_mode,
                .preserve_chars = opts.preserve_chars orelse &.{},
            }) catch |err| {
                writeStats("Encode error: {}\n", .{err});
                fatalExit();
            };
            defer allocator.free(encoded);

            var output = encoded;
            var formatted: ?[]u8 = null;
            defer if (formatted) |f| allocator.free(f);

            if (opts.format_mode) {
                formatted = pb.format(allocator, encoded, .{
                    .group_size = opts.format_group,
                    .groups_per_line = opts.format_groups_per_line,
                    .use_tabs = opts.spaces_mode,
                }) catch |err| {
                    writeStats("Format error: {}\n", .{err});
                    fatalExit();
                };
                output = formatted.?;
            }

            writeStats("Encoded {d} bytes of input to {d} bytes\n", .{ input.len, output.len });
            try writeOutput(io, output, opts.passthrough_mode);
        }
    }

    try writeInputThroughput(io, raw_input.len, throughput_started_at);
    return 0;
}

// In-process codec micro-benchmark (`--bench`): pure encode/decode throughput,
// no stdio, using the Zig 0.16 monotonic clock via the Io interface — for a fair
// codec-vs-codec comparison with the other implementations.
fn runBench(io: std.Io, allocator: std.mem.Allocator) !void {
    const n: usize = 10_000_000;
    const data = try allocator.alloc(u8, n);
    defer allocator.free(data);
    for (data, 0..) |*b, i| b.* = @truncate(i *% 2654435761);
    const enc0 = try pb.encode(allocator, data, .{});
    defer allocator.free(enc0);
    {
        const d = try pb.decode(allocator, enc0, .{});
        defer allocator.free(d);
        if (d.len != n) return error.BenchMismatch;
    }
    const iters: usize = 20;
    const t0 = std.Io.Timestamp.now(io, .awake);
    var k: usize = 0;
    while (k < iters) : (k += 1) {
        const e = try pb.encode(allocator, data, .{});
        allocator.free(e);
    }
    const t1 = std.Io.Timestamp.now(io, .awake);
    k = 0;
    while (k < iters) : (k += 1) {
        const d = try pb.decode(allocator, enc0, .{});
        allocator.free(d);
    }
    const t2 = std.Io.Timestamp.now(io, .awake);
    const mb: f64 = @as(f64, @floatFromInt(n)) / 1e6;
    const iters_f: f64 = @as(f64, @floatFromInt(iters));
    const es: f64 = @as(f64, @floatFromInt(@as(i128, t1.toNanoseconds()) - @as(i128, t0.toNanoseconds()))) / 1e9 / iters_f;
    const ds: f64 = @as(f64, @floatFromInt(@as(i128, t2.toNanoseconds()) - @as(i128, t1.toNanoseconds()))) / 1e9 / iters_f;
    var buf: [256]u8 = undefined;
    const msg = std.fmt.bufPrint(&buf, "Zig codec (in-process, alloc/call): encode {d:.0} MB/s ({d:.2} ms), decode {d:.0} MB/s ({d:.2} ms)\n", .{ mb / es, es * 1000.0, mb / ds, ds * 1000.0 }) catch return;
    rawWriteAll(std.Io.File.stderr(), msg);
}
