import Codec
import Map

## Whole-value v1 transport and arbitrary-byte textual payloads.
Textual := {}.{
	has_prefix : List(U8) -> Bool
	has_prefix = |input| List.starts_with(input, textual_prefix) or List.starts_with(input, bytewise_prefix)

	frame : List(U8), Bool -> Try(Frame, Str)
	frame = |input, require_textual| {
		textual = List.starts_with(input, textual_prefix)
		if Bool.not(textual) and Bool.not(List.starts_with(input, bytewise_prefix)) {
			if require_textual {
				return Err("MissingTag")
			}
			return Ok({ textual: False, offset: 0, bytes: input })
		}
		version = List.drop_first(input, 7)
		offset = if List.starts_with(version, [95]) {
			8.U64
		} else if List.starts_with(version, [49, 95]) {
			9
		} else {
			first = List.get(version, 0) ?? 0
			second = List.get(version, 1) ?? 0
			if first < 48 or first > 57 or (first == 49 and (second < 48 or second > 57)) {
				return Err("MalformedTag")
			}
			return Err("UnsupportedVersion")
		}
		if require_textual and Bool.not(textual) {
			return Err("MismatchedTag")
		}
		body = List.drop_first(input, offset)
		if List.len(body) >= 8 {
			stop = List.len(body) - 8
			tail = List.drop_first(body, stop)
			if tail == (if textual bytewise_end else textual_end) {
				return Err("MismatchedTag")
			}
			if tail == (if textual textual_end else bytewise_end) {
				return Ok({ textual, offset, bytes: List.take_first(body, stop) })
			}
		}
		Ok({ textual, offset, bytes: body })
	}

	encode : List(U8), Bool -> List(U8)
	encode = |input, tagged| encode_value(input, tagged, Map.glyphs)

	## An override from Codec.profile is for bare payloads only.
	encode_payload : List(U8), List(List(U8)) -> List(U8)
	encode_payload = |input, mapping| encode_value(input, False, mapping)

	decode_strict : List(U8) -> Try(List(U8), [InvalidPayload])
	decode_strict = |payload| Textual.decode_strict_with(payload, Map.glyphs)

	decode_strict_with : List(U8), List(List(U8)) -> Try(List(U8), [InvalidPayload])
	decode_strict_with = |payload, mapping| {
		result = Textual.decode_report_with(payload, mapping)
		if result.report.invalid_events == 0 Ok(result.bytes) else Err(InvalidPayload)
	}

	decode_report : List(U8) -> Codec.Decoded
	decode_report = |payload| Textual.decode_report_with(payload, Map.glyphs)

	decode_report_with : List(U8), List(List(U8)) -> Codec.Decoded
	decode_report_with = |payload, mapping| {
		var $out = List.with_capacity(List.len(payload))
		var $index = 0.U64
		var $events = 0.U64
		var $invalid = 0.U64
		var $pending = False
		while $index < List.len(payload) {
			unit = source_unit(List.drop_first(payload, $index), mapping)
			if unit.invalid {
				if Bool.not($pending) {
					$events = $events + 1
				}
				$invalid = $invalid + unit.used
			}
			$pending = unit.invalid
			$out = List.concat($out, unit.bytes)
			$index = $index + unit.used
		}
		{ bytes: $out, report: { invalid_events: $events, invalid_bytes: $invalid } }
	}

	## Scan only when diagnostics are needed; never retain an event list.
	next_event : List(U8), U64, Codec.Cursor -> Codec.NextEvent
	next_event = |payload, base, cursor| Textual.next_event_with(payload, base, cursor, Map.glyphs)

	next_event_with : List(U8), U64, Codec.Cursor, List(List(U8)) -> Codec.NextEvent
	next_event_with = |payload, base, cursor, mapping| {
		var $index = cursor.input_offset
		var $output = cursor.output_offset
		var $start = cursor
		var $found = False
		while $index < List.len(payload) {
			unit = source_unit(List.drop_first(payload, $index), mapping)
			if $found and Bool.not(unit.invalid) {
				break
			}
			if unit.invalid and Bool.not($found) {
				$start = { input_offset: $index, output_offset: $output }
				$found = True
			}
			$index = $index + unit.used
			$output = $output + List.len(unit.bytes)
		}
		if $found {
			Event({ input_offset: base + $start.input_offset, output_offset: $start.output_offset, input_length: $index - $start.input_offset, output_length: $output - $start.output_offset }, { input_offset: $index, output_offset: $output })
		} else {
			Done
		}
	}
}

Frame : { textual : Bool, offset : U64, bytes : List(U8) }
Token : { used : U64, bytes : List(U8) }
Unit : { used : U64, bytes : List(U8), invalid : Bool }

marker = "\u(f000)".to_utf8()
textual_prefix = "\u(f000)ρΤ".to_utf8()
bytewise_prefix = "\u(f000)ρΒ".to_utf8()
textual_end = "\u(f000)/ρΤ".to_utf8()
bytewise_end = "\u(f000)/ρΒ".to_utf8()

encode_value : List(U8), Bool, List(List(U8)) -> List(U8)
encode_value = |input, tagged, mapping| {
	var $out = List.with_capacity(List.len(input) * 3 + 9)
	if tagged {
		$out = List.concat($out, "\u(f000)ρΤ1_".to_utf8())
	}
	var $index = 0.U64
	while $index < List.len(input) {
		remaining = List.drop_first(input, $index)
		width = scalar_width(remaining)
		$out = List.concat($out, spelling(List.take_first(remaining, width), mapping))
		$index = $index + width
	}
	$out
}

# A malformed or incomplete source scalar consumes one byte.
lead_width : U8 -> U64
lead_width = |lead| {
	if lead < 194 or lead > 244 1 else if lead < 224 2 else if lead < 240 3 else 4
}

scalar_width : List(U8) -> U64
scalar_width = |input| {
	lead = List.get(input, 0) ?? 0
	width = lead_width(lead)
	if width == 1 or List.len(input) < width {
		return 1
	}
	second = List.get(input, 1) ?? 0
	if (lead == 224 and second < 160) or (lead == 237 and second >= 160) or (lead == 240 and second < 144) or (lead == 244 and second >= 144) {
		return 1
	}
	for index in (1.U64).until(width) {
		byte = List.get(input, index) ?? 0
		if byte < 128 or byte > 191 {
			return 1
		}
	}
	width
}

# Frozen Unicode 16.0 sensitive ranges; ASCII is handled separately.
sensitive : List(U8) -> Bool
sensitive = |bytes| {
	lead = List.get(bytes, 0) ?? 0
	mask = if List.len(bytes) == 2 32.U8 else if List.len(bytes) == 3 16 else 8
	var $cp = U8.to_u64(lead % mask)
	for byte in List.drop_first(bytes, 1) {
		$cp = $cp * 64 + U8.to_u64(byte % 64)
	}
	cp = $cp
	cp <= 160 or cp == 173 or (cp >= 0x600 and cp <= 0x605)
		or cp == 0x61c or cp == 0x6dd or cp == 0x70f or cp == 0x890 or cp == 0x891
		or cp == 0x8e2 or cp == 0x1680 or cp == 0x180e
		or (cp >= 0x2000 and cp <= 0x200b) or cp == 0x200e or cp == 0x200f
		or (cp >= 0x2028 and cp <= 0x202f) or (cp >= 0x205f and cp <= 0x2064)
		or (cp >= 0x2066 and cp <= 0x206f) or cp == 0x3000 or cp == 0xfeff
		or (cp >= 0xfff9 and cp <= 0xfffb) or cp == 0x110bd or cp == 0x110cd
		or (cp >= 0x13430 and cp <= 0x1343f) or (cp >= 0x1bca0 and cp <= 0x1bca3)
		or (cp >= 0x1d173 and cp <= 0x1d17a) or cp == 0xe0001 or (cp >= 0xe0020 and cp <= 0xe007f)
}

# Only non-ASCII glyphs can collide. The bytewise space glyph is
# ordinary text here, because textual byte 32 spells a literal space.
mapped : List(U8), List(List(U8)) -> I64
mapped = |glyph, mapping| {
	if List.len(glyph) == 1 {
		return -1
	}
	for index in (0.U64).until(List.len(mapping)) {
		if index != 32 and (List.get(mapping, index) ?? []) == glyph {
			return U64.to_i64_wrap(index)
		}
	}
	-1
}

spelling : List(U8), List(List(U8)) -> List(U8)
spelling = |bytes, mapping| {
	if List.len(bytes) == 1 or sensitive(bytes) {
		Codec.encode_spaces(bytes, mapping, True)
	} else if bytes == marker or mapped(bytes, mapping) >= 0 {
		List.concat(marker, bytes)
	} else {
		bytes
	}
}

token : List(U8), List(List(U8)) -> Token
token = |input, mapping| {
	width = scalar_width(input)
	glyph = List.take_first(input, width)
	if glyph == marker and List.len(input) > width {
		tail = List.drop_first(input, width)
		quoted = List.take_first(tail, scalar_width(tail))
		if quoted == marker or mapped(quoted, mapping) >= 0 {
			return { bytes: quoted, used: width + List.len(quoted) }
		}
	}
	value = mapped(glyph, mapping)
	{ used: width, bytes: if value < 0 glyph else [I64.to_u8_wrap(value)] }
}

# Greedy lookahead over decoded tokens avoids accepting a bytewise spelling
# of a preserved scalar. Never consume past an incomplete or malformed unit.
combine : List(U8), Token, List(List(U8)) -> Token
combine = |input, first, mapping| {
	if List.len(first.bytes) != 1 {
		return first
	}
	wanted = lead_width(List.get(first.bytes, 0) ?? 0)
	if wanted == 1 {
		return first
	}
	var $bytes = first.bytes
	var $used = first.used
	while List.len($bytes) < wanted {
		if $used == List.len(input) {
			return first
		}
		next = token(List.drop_first(input, $used), mapping)
		byte = List.get(next.bytes, 0) ?? 0
		if List.len(next.bytes) != 1 or byte < 128 or byte > 191 {
			return first
		}
		$bytes = List.append($bytes, byte)
		$used = $used + next.used
	}
	if scalar_width($bytes) == wanted { { used: $used, bytes: $bytes } } else first
}

source_unit : List(U8), List(List(U8)) -> Unit
source_unit = |input, mapping| {
	current = combine(input, token(input, mapping), mapping)
	invalid = spelling(current.bytes, mapping) != List.take_first(input, current.used)
	{ used: current.used, bytes: current.bytes, invalid }
}
