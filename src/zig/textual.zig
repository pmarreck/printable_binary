//! Canonical arbitrary-byte textual v1 codec.
const std = @import("std");

pub const Profile = struct {
	bits: [256]bool = @splat(false),

	// @big_o {"function":"Profile.init","id":"ascii_list","n":"list bytes","work":"byte checks","model":"O(n)"}
	pub fn init(chars: []const u8) !Profile {
		var profile: Profile = .{};
		for (chars) |c| {
			if (c < 32 or c > 126) return error.InvalidPreserve;
			profile.bits[c] = true;
		}
		return profile;
	}
};

pub fn Codec(comptime map: [256][]const u8) type {
	return struct {
		pub const marker = "\u{f000}";
		pub const tag = "\u{f000}ρΤ1_";
		pub const Kind = enum { bytewise, textual };
		pub const Frame = struct { kind: Kind, payload: []const u8 };
		const textual_namespace = "\u{f000}ρΤ";
		const bytewise_namespace = "\u{f000}ρΒ";

		/// One tagged value. Library input is raw, including literal tag examples.
		pub fn encode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
			const payload = try encodePayload(allocator, input);
			defer allocator.free(payload);
			return std.mem.concat(allocator, u8, &.{ tag, payload });
		}

		pub fn decode(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
			const value = try frame(input) orelse return error.MissingTag;
			if (value.kind != .textual) return error.MismatchedTag;
			return decodePayload(allocator, value.payload);
		}

		/// Whole-value transport parsing, not mixed-region excerpt expansion.
		pub fn frame(input: []const u8) !?Frame {
			const kind: Kind = if (std.mem.startsWith(u8, input, textual_namespace))
				.textual
			else if (std.mem.startsWith(u8, input, bytewise_namespace))
				.bytewise
			else
				return null;
			const namespace = if (kind == .textual) textual_namespace else bytewise_namespace;
			const version = input[namespace.len..];
			const suffix_length: usize = if (std.mem.startsWith(u8, version, "_"))
				1
			else if (std.mem.startsWith(u8, version, "1_"))
				2
			else if (version.len == 0 or std.mem.eql(u8, version, "1"))
				return error.MalformedTag
			else if (version[0] == '1' and !std.ascii.isDigit(version[1]))
				return error.MalformedTag
			else if (std.ascii.isDigit(version[0]))
				return error.UnsupportedVersion
			else
				return error.MalformedTag;
			const body = input[namespace.len + suffix_length..];
			const ending = if (kind == .textual) "\u{f000}/ρΤ" else "\u{f000}/ρΒ";
			const other_ending = if (kind == .textual) "\u{f000}/ρΒ" else "\u{f000}/ρΤ";
			if (std.mem.endsWith(u8, body, other_ending)) return error.MismatchedTag;
			const payload = if (std.mem.endsWith(u8, body, ending)) body[0 .. body.len - ending.len] else body;
			return .{ .kind = kind, .payload = payload };
		}
		const reverse = std.StaticStringMap(u8).initComptime(blk: {
			var pairs: [256]struct { []const u8, u8 } = undefined;
			for (map, 0..) |entry, byte| {
				pairs[byte] = .{ if (byte == ' ') " " else entry, @intCast(byte) };
			}
			break :blk pairs;
		});
		const max_expansion = blk: {
			var max: usize = 3; // A quote adds three bytes to a >=2-byte scalar.
			for (map) |entry| max = @max(max, entry.len);
			break :blk max;
		};

		fn glyph(byte: u8) []const u8 {
			return if (byte == ' ') " " else map[byte];
		}

		fn append(output: []u8, offset: *usize, bytes: []const u8) void {
			@memcpy(output[offset.*..][0..bytes.len], bytes);
			offset.* += bytes.len;
		}

		fn sensitive(cp: u21) bool {
			const ranges = @import("textual_policy.zig").sensitive_ranges;
			var low: usize = 0;
			var high: usize = ranges.len;
			while (low < high) {
				const middle = low + (high - low) / 2;
				if (cp < ranges[middle][0]) high = middle else if (cp > ranges[middle][1]) low = middle + 1 else return true;
			}
			return false;
		}

		fn scalar(input: []const u8) ?struct { len: usize, cp: u21 } {
			const len = std.unicode.utf8ByteSequenceLength(input[0]) catch return null;
			if (len > input.len) return null;
			const cp = std.unicode.utf8Decode(input[0..len]) catch return null;
			return .{ .len = len, .cp = cp };
		}

		/// Caller owns the result. Incomplete/invalid source bytes use PB glyphs.
		pub const EncodedUnit = struct { bytes: [4 * max_expansion]u8, length: usize, consumed: usize };
		pub fn encodeUnit(input: []const u8) EncodedUnit {
			return encodeUnitWith(input, &.{});
		}
		fn reserved(bytes: []const u8, profile: *const Profile) ?u8 {
			const byte = reverse.get(bytes) orelse return null;
			return if (profile.bits[byte]) null else byte;
		}
		pub fn encodeUnitWith(input: []const u8, profile: *const Profile) EncodedUnit {
			var result: EncodedUnit = .{ .bytes = undefined, .length = 0, .consumed = 1 };
			const unit = scalar(input) orelse {
				append(&result.bytes, &result.length, glyph(input[0]));
				return result;
			};
			result.consumed = unit.len;
			const bytes = input[0..unit.len];
			if (unit.cp < 128) append(&result.bytes, &result.length, if (profile.bits[input[0]]) bytes else glyph(input[0]))
			else if (unit.cp == 0xf000) {
				append(&result.bytes, &result.length, marker);
				append(&result.bytes, &result.length, bytes);
			} else if (sensitive(unit.cp)) {
				for (bytes) |byte| append(&result.bytes, &result.length, glyph(byte));
			} else {
				if (reserved(bytes, profile) != null) append(&result.bytes, &result.length, marker);
				append(&result.bytes, &result.length, bytes);
			}
			return result;
		}

		pub fn encodePayload(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
			return encodePayloadPreserve(allocator, input, "");
		}
		// @big_o {"function":"encodePayloadPreserve","id":"textual_profile","n":"input and profile bytes","work":"byte visits","model":"O(n)"}
		pub fn encodePayloadPreserve(allocator: std.mem.Allocator, input: []const u8, chars: []const u8) ![]u8 {
			const profile = try Profile.init(chars);
			const output = try allocator.alloc(u8, try std.math.mul(usize, input.len, max_expansion));
			errdefer allocator.free(output);
			var source: usize = 0;
			var target: usize = 0;
			while (source < input.len) {
				const unit = encodeUnitWith(input[source..], &profile);
				append(output, &target, unit.bytes[0..unit.length]);
				source += unit.consumed;
			}
			return allocator.realloc(output, target);
		}

		/// Reject invalid quoting, invalid UTF-8 and noncanonical alternate spellings.
		pub fn decodePayload(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
			return decodePayloadPreserve(allocator, input, "");
		}
		// @big_o {"function":"decodePayloadPreserve","id":"strict_profile","n":"input and profile bytes","work":"byte visits","model":"O(n)"}
		pub fn decodePayloadPreserve(allocator: std.mem.Allocator, input: []const u8, chars: []const u8) ![]u8 {
			const profile = try Profile.init(chars);
			const view = try std.unicode.Utf8View.init(input);
			var iterator = view.iterator();
			const output = try allocator.alloc(u8, input.len);
			errdefer allocator.free(output);
			var target: usize = 0;
			while (iterator.nextCodepointSlice()) |bytes| {
				if (std.mem.eql(u8, bytes, marker)) {
					const quoted = iterator.nextCodepointSlice() orelse return error.InvalidEscape;
					if (!std.mem.eql(u8, quoted, marker) and !(quoted.len > 1 and reserved(quoted, &profile) != null)) return error.InvalidEscape;
					append(output, &target, quoted);
				} else if (reserved(bytes, &profile)) |byte| {
					output[target] = byte;
					target += 1;
				} else append(output, &target, bytes);
			}
			const canonical = try encodePayloadPreserve(allocator, output[0..target], chars);
			defer allocator.free(canonical);
			if (!std.mem.eql(u8, canonical, input)) return error.NonCanonical;
			return allocator.realloc(output, target);
		}
	};
}
