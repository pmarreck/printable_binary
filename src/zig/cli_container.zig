const std = @import("std");
const pb = @import("printable_binary");
const Options = @import("cli_options.zig").Options;

// ============================================================================
// Container (.pbf.json) support (issue #1)
//
// Hand-rolled flat-JSON, naturally transport-resistant: the `data` value is read
// to its closing quote regardless of any whitespace a text transport injected
// inside it, then canonicalized (whitespace stripped) before the crc check and
// decode. crc32 is vector-pinned in the core (CRC32("123456789")=0xCBF43926), so
// every implementation agrees. Architecture A2: the JSON envelope is assembled
// here, the codec + crc32 come from the shared core.
// ============================================================================

/// Strip transport whitespace from an encoded payload. Normally space/tab/CR/LF
/// are all transport noise. When keep_spaces is set (container --spaces), literal
/// spaces are DATA, so only tab/CR/LF are stripped as noise.
fn canonicalPayload(allocator: std.mem.Allocator, data: []const u8, keep_spaces: bool) ![]u8 {
    var count: usize = 0;
    for (data) |c| {
        const strip = c == '\t' or c == '\r' or c == '\n' or (!keep_spaces and c == ' ');
        if (!strip) count += 1;
    }
    const out = try allocator.alloc(u8, count);
    var n: usize = 0;
    for (data) |c| {
        const strip = c == '\t' or c == '\r' or c == '\n' or (!keep_spaces and c == ' ');
        if (!strip) {
            out[n] = c;
            n += 1;
        }
    }
    return out;
}

/// Extract the raw string value of `key` from a flat JSON object (bytes between
/// the quotes; no unescaping — our data/crc fields carry no escapes). Tolerant
/// of surrounding whitespace. null if absent.
fn jsonGetString(json: []const u8, key: []const u8) ?[]const u8 {
    var keybuf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&keybuf, "\"{s}\"", .{key}) catch return null;
    const kpos = std.mem.indexOf(u8, json, needle) orelse return null;
    var i = kpos + needle.len;
    while (i < json.len and (json[i] == ' ' or json[i] == '\t' or json[i] == '\r' or json[i] == '\n' or json[i] == ':')) : (i += 1) {}
    if (i >= json.len or json[i] != '"') return null;
    i += 1;
    const start = i;
    while (i < json.len) : (i += 1) {
        if (json[i] == '\\') {
            i += 1;
            continue;
        }
        if (json[i] == '"') break;
    }
    if (i >= json.len) return null;
    return json[start..i];
}
/// JSON-escape `s` into a freshly allocated buffer.
fn jsonEscapeAlloc(allocator: std.mem.Allocator, s: []const u8) ![]u8 {
    var extra: usize = 0;
    for (s) |c| {
        if (c == '"' or c == '\\' or c == '\n' or c == '\r' or c == '\t') extra += 1;
    }
    const out = try allocator.alloc(u8, s.len + extra);
    var n: usize = 0;
    for (s) |c| {
        switch (c) {
            '"' => {
                out[n] = '\\';
                out[n + 1] = '"';
                n += 2;
            },
            '\\' => {
                out[n] = '\\';
                out[n + 1] = '\\';
                n += 2;
            },
            '\n' => {
                out[n] = '\\';
                out[n + 1] = 'n';
                n += 2;
            },
            '\r' => {
                out[n] = '\\';
                out[n + 1] = 'r';
                n += 2;
            },
            '\t' => {
                out[n] = '\\';
                out[n + 1] = 't';
                n += 2;
            },
            else => {
                out[n] = c;
                n += 1;
            },
        }
    }
    return out;
}

fn basenameOf(path: []const u8) []const u8 {
    var start: usize = 0;
    for (path, 0..) |c, idx| {
        if (c == '/' or c == '\\') start = idx + 1;
    }
    return path[start..];
}

pub fn handleContainer(comptime writeStats: anytype, comptime writeOutput: anytype, comptime fatalExit: anytype, io: std.Io, allocator: std.mem.Allocator, opts: Options, input: []const u8) !void {
    // Only --spaces is honored in container mode; --tabs/--crlf/-w/--preserve
    // would put raw tab/CR/LF (or arbitrary chars) into the JSON value, breaking
    // single-line-JSON validity and the tab/CR/LF-stripping transport-resistance.
    if (opts.tabs_mode or opts.crlf_mode or opts.preserve_chars != null) {
        writeStats("Error: --tabs/--crlf/-w/--preserve are not supported with --container (only --spaces is honored; other whitespace stays encoded)\n", .{});
        fatalExit();
    }
    if (opts.decode_mode) {
        const data_raw = jsonGetString(input, "data") orelse {
            writeStats("Error: not a printable-binary-file container (missing 'data')\n", .{});
            fatalExit();
        };
        // Flagless crc-probe: no schema flag records whether --spaces was used; the
        // crc32_encoded oracle disambiguates. Try keeping literal spaces (DATA in a
        // --spaces container); if the crc mismatches, strip them as transport noise.
        var clean = try canonicalPayload(allocator, data_raw, true);
        defer allocator.free(clean);
        var spaces = true;
        if (jsonGetString(input, "crc32_encoded")) |want| {
            var gb: [8]u8 = undefined;
            const got = std.fmt.bufPrint(&gb, "{x:0>8}", .{pb.crc32(clean)}) catch unreachable;
            if (!std.mem.eql(u8, got, want)) {
                const stripped = try canonicalPayload(allocator, data_raw, false);
                var sb: [8]u8 = undefined;
                const gots = std.fmt.bufPrint(&sb, "{x:0>8}", .{pb.crc32(stripped)}) catch unreachable;
                if (std.mem.eql(u8, gots, want)) {
                    // Literal spaces were noise. If the space glyph is ALSO present, the
                    // payload mixed real (glyph) spaces with formatting spaces -> warn.
                    const space_glyph = pb.character_map[' '];
                    if (std.mem.indexOf(u8, clean, space_glyph) != null) {
                        writeStats("Warning: literal spaces in container data were assumed to be ignorable formatting because the space glyph {s} was also present; stripping them\n", .{space_glyph});
                    }
                    allocator.free(clean);
                    clean = stripped;
                    spaces = false;
                } else {
                    allocator.free(stripped);
                    writeStats("Error: container crc32_encoded mismatch (data corrupted)\n", .{});
                    fatalExit();
                }
            }
        }
        const decoded = pb.decode(allocator, clean, .{ .spaces = spaces }) catch |err| {
            writeStats("Container decode error: {}\n", .{err});
            fatalExit();
        };
        defer allocator.free(decoded);
        if (jsonGetString(input, "crc32")) |want| {
            var gb: [8]u8 = undefined;
            const got = std.fmt.bufPrint(&gb, "{x:0>8}", .{pb.crc32(decoded)}) catch unreachable;
            if (!std.mem.eql(u8, got, want)) {
                writeStats("Error: container crc32 mismatch (decoded data corrupted)\n", .{});
                fatalExit();
            }
        }
        writeStats("Decoded container: {d} bytes\n", .{decoded.len});
        try writeOutput(io, decoded, false);
    } else {
        const data = pb.encode(allocator, input, .{ .spaces = opts.spaces_mode }) catch |err| {
            writeStats("Container encode error: {}\n", .{err});
            fatalExit();
        };
        defer allocator.free(data);
        const clean = try canonicalPayload(allocator, data, opts.spaces_mode);
        defer allocator.free(clean);
        var ob: [8]u8 = undefined;
        var eb: [8]u8 = undefined;
        const crc_orig = std.fmt.bufPrint(&ob, "{x:0>8}", .{pb.crc32(input)}) catch unreachable;
        const crc_enc = std.fmt.bufPrint(&eb, "{x:0>8}", .{pb.crc32(clean)}) catch unreachable;
        const fname_in: []const u8 = if (opts.input_file) |p| (if (std.mem.eql(u8, p, "-")) "" else basenameOf(p)) else "";
        const fname = try jsonEscapeAlloc(allocator, fname_in);
        defer allocator.free(fname);
        // `data` is LAST so all metadata sits up front.
        const json = try std.fmt.allocPrint(allocator, "{{\n  \"format\": \"printable-binary-file\",\n  \"version\": 1,\n  \"filename\": \"{s}\",\n  \"byte_length\": {d},\n  \"crc32\": \"{s}\",\n  \"crc32_encoded\": \"{s}\",\n  \"data\": \"{s}\"\n}}\n", .{ fname, input.len, crc_orig, crc_enc, data });
        defer allocator.free(json);
        try writeOutput(io, json, false);
    }
}
