const std = @import("std");
const pb = @import("printable_binary");
const cli_textual = @import("cli_textual.zig");

pub const Options = struct {
    codec: cli_textual.Options = .{},
    decode_mode: bool = false,
    passthrough_mode: bool = false,
    spaces_mode: bool = false,
    tabs_mode: bool = false,
    crlf_mode: bool = false,
    strip_whitespace: bool = false,
    format_mode: bool = false,
    format_group: usize = 8,
    format_groups_per_line: usize = 10,
    help_mode: bool = false,
    about_mode: bool = false,
    mappings_mode: MappingsMode = .none,
    input_file: ?[]const u8 = null,
    preserve_chars: ?[]const u8 = null, // null = not set, allocated if set
    range_start: ?i64 = null,
    range_end: ?i64 = null,
    no_double_encode_check: bool = false,
    hexlike: bool = false,
    container: bool = false,
    ndjson_stderr: bool = false,
    strict: bool = false,
};

pub const MappingsMode = enum { none, table, json, csv };

// ============================================================================
// Argument Parsing (I/O boundary - reads from OS)
// ============================================================================

fn parseFormatSpec(spec: []const u8) !struct { group: usize, per_line: usize } {
    var it = std.mem.splitScalar(u8, spec, 'x');
    const group_str = it.next() orelse return error.InvalidFormat;
    const per_line_str = it.next() orelse return error.InvalidFormat;
    if (it.next() != null) return error.InvalidFormat;

    const group = std.fmt.parseInt(usize, group_str, 10) catch return error.InvalidFormat;
    const per_line = std.fmt.parseInt(usize, per_line_str, 10) catch return error.InvalidFormat;

    if (group == 0 or per_line == 0) return error.InvalidFormat;
    return .{ .group = group, .per_line = per_line };
}

// Parse offset value (supports hex 0x prefix and decimal, optionally negative)
fn parseOffsetValue(s: []const u8) !i64 {
    if (s.len == 0) return error.InvalidFormat;
    if (s[0] == '-') {
        // Negative value
        const abs = try parseOffsetValue(s[1..]);
        return -abs;
    }
    if (s.len > 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) {
        const val = std.fmt.parseInt(u64, s[2..], 16) catch return error.InvalidFormat;
        return @intCast(val);
    }
    const val = std.fmt.parseInt(i64, s, 10) catch return error.InvalidFormat;
    return val;
}

// Parse range spec "X-Y", "-Y", "X-"
fn parseRangeSpec(spec: []const u8) !struct { start: ?i64, end: ?i64 } {
    if (spec.len == 0) return error.InvalidFormat;

    // Find separator hyphen (not inside hex prefix)
    var sep_idx: ?usize = null;
    var i: usize = 0;
    // Skip hex prefix if present
    if (spec.len > 2 and spec[0] == '0' and (spec[1] == 'x' or spec[1] == 'X')) {
        i = 2;
        while (i < spec.len and std.ascii.isHex(spec[i])) : (i += 1) {}
    } else {
        while (i < spec.len and std.ascii.isDigit(spec[i])) : (i += 1) {}
    }
    if (i < spec.len and spec[i] == '-') {
        sep_idx = i;
    } else if (spec[0] == '-') {
        sep_idx = 0;
    } else {
        return error.InvalidFormat;
    }

    const sep = sep_idx.?;
    var start: ?i64 = null;
    var end_val: ?i64 = null;

    if (sep > 0) {
        start = try parseOffsetValue(spec[0..sep]);
    }
    if (sep + 1 < spec.len) {
        end_val = try parseOffsetValue(spec[sep + 1 ..]);
    }

    return .{ .start = start, .end = end_val };
}

// Check if string looks like a positional range
fn isPositionalRange(s: []const u8) bool {
    if (s.len == 0 or s[0] == '-') return false;
    var i: usize = 0;
    // Skip hex prefix or digits
    if (s.len > 2 and s[0] == '0' and (s[1] == 'x' or s[1] == 'X')) {
        i = 2;
        while (i < s.len and std.ascii.isHex(s[i])) : (i += 1) {}
    } else if (std.ascii.isDigit(s[0])) {
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {}
    } else {
        return false;
    }
    return i < s.len and s[i] == '-';
}

pub fn parseArgs(allocator: std.mem.Allocator, args: []const []const u8) !Options {
    var opts = Options{};
    var i: usize = 1;

    while (i < args.len) : (i += 1) {
        const arg = args[i];

        if (std.mem.eql(u8, arg, "--")) {
            if (i + 1 < args.len) opts.input_file = try allocator.dupe(u8, args[i + 1]);
            break;
        }

        if (arg.len == 0 or arg[0] != '-' or std.mem.eql(u8, arg, "-")) {
            if (isPositionalRange(arg)) {
                if (parseRangeSpec(arg)) |parsed| {
                    if (parsed.start) |s| opts.range_start = s;
                    if (parsed.end) |e| opts.range_end = e;
                    continue;
                } else |_| {}
            }
            if (opts.input_file != null) return error.MultipleInputFiles;
            opts.input_file = try allocator.dupe(u8, arg);
            continue;
        }

        if (arg.len > 1 and arg[1] == '-') {
            const name = arg[2..];
            if (std.mem.startsWith(u8, name, "format=")) {
                const parsed = try parseFormatSpec(name[7..]);
                opts.format_mode = true;
                opts.format_group = parsed.group;
                opts.format_groups_per_line = parsed.per_line;
            } else if (std.mem.startsWith(u8, name, "preserve=")) {
                _ = try pb.Profile.init(name[9..]);
                if (opts.preserve_chars) |old| allocator.free(old);
                opts.preserve_chars = try allocator.dupe(u8, name[9..]);
            } else if (std.mem.eql(u8, name, "preserve")) {
                // --preserve CHARS (space-separated)
                if (i + 1 < args.len) {
                    i += 1;
                    _ = try pb.Profile.init(args[i]);
                    if (opts.preserve_chars) |old| allocator.free(old);
                    opts.preserve_chars = try allocator.dupe(u8, args[i]);
                } else {
                    return error.MissingValue;
                }
            } else if (std.mem.eql(u8, name, "about")) {
                opts.about_mode = true;
            } else if (std.mem.eql(u8, name, "decode")) {
                opts.decode_mode = true;
            } else if (std.mem.eql(u8, name, "ndjson-stderr")) {
                opts.ndjson_stderr = true;
            } else if (std.mem.eql(u8, name, "strict")) {
                opts.strict = true;
            } else if (std.mem.eql(u8, name, "textual")) {
                opts.codec.textual = true;
            } else if (std.mem.eql(u8, name, "decode-auto")) {
                opts.codec.auto_decode = true;
                opts.decode_mode = true;
            } else if (std.mem.eql(u8, name, "untagged")) {
                opts.codec.untagged = true;
            } else if (std.mem.eql(u8, name, "raw-input")) {
                opts.codec.raw_input = true;
            } else if (std.mem.eql(u8, name, "passthrough")) {
                opts.passthrough_mode = true;
            } else if (std.mem.eql(u8, name, "spaces")) {
                opts.spaces_mode = true;
            } else if (std.mem.eql(u8, name, "tabs")) {
                opts.tabs_mode = true;
            } else if (std.mem.eql(u8, name, "crlf")) {
                opts.crlf_mode = true;
            } else if (std.mem.eql(u8, name, "preserve-whitespace")) {
                opts.spaces_mode = true;
                opts.tabs_mode = true;
                opts.crlf_mode = true;
            } else if (std.mem.eql(u8, name, "strip-whitespace")) {
                opts.strip_whitespace = true;
            } else if (std.mem.eql(u8, name, "range")) {
                if (i + 1 < args.len) {
                    i += 1;
                    const parsed = parseRangeSpec(args[i]) catch return error.InvalidFormat;
                    if (parsed.start) |s| opts.range_start = s;
                    if (parsed.end) |e| opts.range_end = e;
                } else {
                    return error.MissingValue;
                }
            } else if (std.mem.startsWith(u8, name, "range=")) {
                const parsed = parseRangeSpec(name[6..]) catch return error.InvalidFormat;
                if (parsed.start) |s| opts.range_start = s;
                if (parsed.end) |e| opts.range_end = e;
            } else if (std.mem.eql(u8, name, "start")) {
                if (i + 1 < args.len) {
                    i += 1;
                    opts.range_start = parseOffsetValue(args[i]) catch return error.InvalidFormat;
                } else {
                    return error.MissingValue;
                }
            } else if (std.mem.startsWith(u8, name, "start=")) {
                opts.range_start = parseOffsetValue(name[6..]) catch return error.InvalidFormat;
            } else if (std.mem.eql(u8, name, "end")) {
                if (i + 1 < args.len) {
                    i += 1;
                    opts.range_end = parseOffsetValue(args[i]) catch return error.InvalidFormat;
                } else {
                    return error.MissingValue;
                }
            } else if (std.mem.startsWith(u8, name, "end=")) {
                opts.range_end = parseOffsetValue(name[4..]) catch return error.InvalidFormat;
            } else if (std.mem.eql(u8, name, "format")) {
                opts.format_mode = true;
            } else if (std.mem.eql(u8, name, "mappings")) {
                opts.mappings_mode = .table;
            } else if (std.mem.eql(u8, name, "mappings-json")) {
                opts.mappings_mode = .json;
            } else if (std.mem.eql(u8, name, "mappings-csv")) {
                opts.mappings_mode = .csv;
            } else if (std.mem.eql(u8, name, "no-double-encode-check")) {
                opts.no_double_encode_check = true;
            } else if (std.mem.eql(u8, name, "hexlike")) {
                opts.hexlike = true;
            } else if (std.mem.eql(u8, name, "container")) {
                opts.container = true;
            } else if (std.mem.eql(u8, name, "help")) {
                opts.help_mode = true;
            } else {
                return error.UnknownOption;
            }
        } else {
            // Short options
            var j: usize = 1;
            while (j < arg.len) : (j += 1) {
                switch (arg[j]) {
                    'd' => opts.decode_mode = true,
                    'p' => opts.passthrough_mode = true,
                    's' => opts.spaces_mode = true,
                    't' => opts.tabs_mode = true,
                    'n' => opts.crlf_mode = true,
                    'w' => {
                        opts.spaces_mode = true;
                        opts.tabs_mode = true;
                        opts.crlf_mode = true;
                    },
                    'S' => opts.strip_whitespace = true,
                    'X' => opts.hexlike = true,
                    'C' => opts.container = true,
                    'h' => opts.help_mode = true,
                    'f' => {
                        if (j + 1 < arg.len) {
                            // Accept both -f8x10 and -f=8x10 (strip an optional '=').
                            const spec = arg[j + 1 ..];
                            const spec_trimmed = if (spec.len > 0 and spec[0] == '=') spec[1..] else spec;
                            const parsed = parseFormatSpec(spec_trimmed) catch return error.InvalidFormat;
                            opts.format_mode = true;
                            opts.format_group = parsed.group;
                            opts.format_groups_per_line = parsed.per_line;
                            break;
                        } else {
                            opts.format_mode = true;
                        }
                    },
                    'P' => {
                        if (j + 1 < arg.len) {
                            _ = try pb.Profile.init(arg[j + 1 ..]);
                            if (opts.preserve_chars) |old| allocator.free(old);
                            opts.preserve_chars = try allocator.dupe(u8, arg[j + 1 ..]);
                            break;
                        } else if (i + 1 < args.len) {
                            i += 1;
                            _ = try pb.Profile.init(args[i]);
                            if (opts.preserve_chars) |old| allocator.free(old);
                            opts.preserve_chars = try allocator.dupe(u8, args[i]);
                        } else {
                            return error.MissingValue;
                        }
                    },
                    else => return error.UnknownOption,
                }
            }
        }
    }
    return opts;
}

// ============================================================================
// Output Formatting (uses core library, writes to I/O)
// ============================================================================

pub fn printUsage(io: std.Io, allocator: std.mem.Allocator, ndjson: bool) void {
    const help =
        \\PrintableBinary Zig - Encode binary data as printable UTF-8 and decode it back
        \\
        \\Usage: printable-binary [options] [file]
        \\
        \\Options:
        \\  -d, --decode       Decode mode (default is encode mode)
        \\  --ndjson-stderr    JSON recovery events and a final summary on stderr
        \\  --strict           Reject invalid input without emitting recovered payload
        \\  -p, --passthrough  Pass input to stdout unchanged, send encoded data to stderr
        \\
        \\Encoding modes:
        \\  --textual          Preserve readable Unicode; emit a textual v1 tag by default.
        \\                     With -d, strictly decode one tagged textual value.
        \\  --untagged         Use an explicit untagged textual payload (requires --textual).
        \\  --raw-input        Encode literal leading tags (requires textual encoding).
        \\  --decode-auto      Decode tagged textual/bytewise or legacy bytewise input.
        \\                     Plain -d remains bytewise. Textual preserves spaces/joiners;
        \\                     formatting, containers and extra preservation are incompatible.
        \\  -X, --hexlike      Hexlike mode: passthrough ASCII stays as-is, all other bytes
        \\                     shown as uppercase hex runs prefixed by Οχ (Greek Omicron+Chi,
        \\                     NOT ASCII 0x — beware when copying hex for other purposes).
        \\                     Use with -d to decode hexlike-encoded data back to binary.
        \\  -C, --container    Container mode: encode a file to a self-verifying .pbf.json
        \\                     (keeps filename + crc32). With -d, decode a container back.
        \\
        \\Encode options (preserve literal characters instead of encoding):
        \\  -s, --spaces       Preserve literal spaces (don't encode to visible glyph)
        \\  -t, --tabs         Preserve literal tabs (don't encode to visible glyph)
        \\  -n, --crlf         Preserve literal CR/LF (don't encode to visible glyph)
        \\  -w, --preserve-whitespace  Shorthand for -stn (preserve all whitespace)
        \\  -P, --preserve=CHARS       Printable ASCII to preserve on both sides (untagged only)
        \\
        \\Range options (select byte range from input before processing):
        \\  --range X-Y              Byte range, 0-indexed inclusive (e.g., --range 0-9)
        \\  --start X                Start offset (negative = from end, like xxd -s)
        \\  --end Y                  End offset (inclusive)
        \\  X-Y (positional)         Shorthand for --range X-Y
        \\  Hex offsets supported: --range 0x0A-0xFF
        \\  Omitted bounds: --range -9 (first 10 bytes), --range 10- (byte 10 to EOF)
        \\
        \\Encode detection:
        \\  --no-double-encode-check   Skip detection of already-encoded input
        \\
        \\Decode options:
        \\  -S, --strip-whitespace     Ignore transport whitespace without joining glyph fragments
        \\
        \\Format and output options:
        \\  -f[=NxM], --format[=NxM]   Format output in groups
        \\                              Default: 8x10 (groups of 8 chars, 10 groups per line)
        \\  --mappings         Show the byte-to-character mapping table
        \\  --mappings-json    Output mappings as JSON
        \\  --mappings-csv     Output mappings as CSV
        \\      --about        Print version and compilation target
        \\  -h, --help         Show this help
        \\
        \\If no file is specified, input is read from stdin.
        \\
    ;
    if (ndjson) {
        const line = std.json.Stringify.valueAlloc(allocator,
            .{ .type = "summary", .invalid_events = 0, .invalid_bytes = 0, .help = help }, .{}) catch return;
        defer allocator.free(line);
        std.Io.File.stderr().writeStreamingAll(io, line) catch {};
        std.Io.File.stderr().writeStreamingAll(io, "\n") catch {};
    } else std.Io.File.stderr().writeStreamingAll(io, help) catch {};
}

// ASCII names for control characters and special bytes
const ascii_names = [_][]const u8{
    "NUL",   "SOH", "STX",  "ETX", "EOT",    "ENQ", "ACK", "BEL",
    "BS",    "TAB", "LF",   "VT",  "FF",     "CR",  "SO",  "SI",
    "DLE",   "DC1", "DC2",  "DC3", "DC4",    "NAK", "SYN", "ETB",
    "CAN",   "EM",  "SUB",  "ESC", "FS",     "GS",  "RS",  "US",
    "SPACE", "'!'", "'\"'", "'#'", "'$'",    "'%'", "'&'", "'\\''",
    "'('",   "')'", "'*'",  "'+'", "','",    "'-'", "'.'", "'/'",
    "'0'",   "'1'", "'2'",  "'3'", "'4'",    "'5'", "'6'", "'7'",
    "'8'",   "'9'", "':'",  "';'", "'<'",    "'='", "'>'", "'?'",
    "'@'",   "'A'", "'B'",  "'C'", "'D'",    "'E'", "'F'", "'G'",
    "'H'",   "'I'", "'J'",  "'K'", "'L'",    "'M'", "'N'", "'O'",
    "'P'",   "'Q'", "'R'",  "'S'", "'T'",    "'U'", "'V'", "'W'",
    "'X'",   "'Y'", "'Z'",  "'['", "'\\\\'", "']'", "'^'", "'_'",
    "'`'",   "'a'", "'b'",  "'c'", "'d'",    "'e'", "'f'", "'g'",
    "'h'",   "'i'", "'j'",  "'k'", "'l'",    "'m'", "'n'", "'o'",
    "'p'",   "'q'", "'r'",  "'s'", "'t'",    "'u'", "'v'", "'w'",
    "'x'",   "'y'", "'z'",  "'{'", "'|'",    "'}'", "'~'", "DEL",
};



// Append `s` to `buf` (at *len), doubling any '"' so the result is a safe CSV
// field body (RFC 4180). Returns the new length.
fn csvEscapeInto(buf: []u8, len_in: usize, s: []const u8) usize {
    var len = len_in;
    for (s) |c| {
        if (c == '"') {
            if (len + 2 > buf.len) return len;
            buf[len] = '"';
            buf[len + 1] = '"';
            len += 2;
        } else {
            if (len + 1 > buf.len) return len;
            buf[len] = c;
            len += 1;
        }
    }
    return len;
}

// Append `s` to `buf`, escaping '"' and '\\' for a JSON string body.
fn jsonEscapeInto(buf: []u8, len_in: usize, s: []const u8) usize {
    var len = len_in;
    for (s) |c| {
        if (c == '"' or c == '\\') {
            if (len + 2 > buf.len) return len;
            buf[len] = '\\';
            buf[len + 1] = c;
            len += 2;
        } else {
            if (len + 1 > buf.len) return len;
            buf[len] = c;
            len += 1;
        }
    }
    return len;
}

pub fn printMappings(mode: MappingsMode, comptime writeStdout: anytype) !void {
    var line_buf: [256]u8 = undefined;
    switch (mode) {
        .table => {
            writeStdout("Byte   Dec   ASCII        Mapping\n");
            for (0..256) |i| {
                var hex_ascii: [8]u8 = undefined;
                const ascii_name = if (i < 128) ascii_names[i] else (std.fmt.bufPrint(&hex_ascii, "0x{X:0>2}", .{i}) catch "");
                const line = std.fmt.bufPrint(&line_buf, "0x{X:0>2}   {d:<5} {s:<12} {s}\n", .{
                    i, i, ascii_name, pb.character_map[i],
                }) catch continue;
                writeStdout(line);
            }
        },
        .json => {
            writeStdout("[");
            for (0..256) |i| {
                var hex_ascii: [8]u8 = undefined;
                const raw_ascii = if (i < 128) ascii_names[i] else (std.fmt.bufPrint(&hex_ascii, "0x{X:0>2}", .{i}) catch "");
                var ab: [64]u8 = undefined;
                const ascii_len = jsonEscapeInto(&ab, 0, raw_ascii);
                var mb: [64]u8 = undefined;
                const map_len = jsonEscapeInto(&mb, 0, pb.character_map[i]);
                const line = std.fmt.bufPrint(&line_buf, "{s}\n  {{\"byte\": {d}, \"hex\": \"0x{X:0>2}\", \"dec\": {d}, \"ascii\": \"{s}\", \"mapping\": \"{s}\"}}", .{
                    if (i == 0) "" else ",", i, i, i, ab[0..ascii_len], mb[0..map_len],
                }) catch continue;
                writeStdout(line);
            }
            writeStdout("\n]\n");
        },
        .csv => {
            writeStdout("byte,hex,dec,ascii,mapping\n");
            for (0..256) |i| {
                var hex_ascii: [8]u8 = undefined;
                const raw_ascii = if (i < 128) ascii_names[i] else (std.fmt.bufPrint(&hex_ascii, "0x{X:0>2}", .{i}) catch "");
                var ab: [64]u8 = undefined;
                const ascii_len = csvEscapeInto(&ab, 0, raw_ascii);
                var mb: [64]u8 = undefined;
                const map_len = csvEscapeInto(&mb, 0, pb.character_map[i]);
                const line = std.fmt.bufPrint(&line_buf, "{d},0x{X:0>2},{d},\"{s}\",\"{s}\"\n", .{
                    i, i, i, ab[0..ascii_len], mb[0..map_len],
                }) catch continue;
                writeStdout(line);
            }
        },
        .none => {},
    }
}
