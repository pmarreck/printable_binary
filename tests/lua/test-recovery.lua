local saved_arg = arg
local root = arg[1] or '.'
arg = nil
local pb = dofile(root .. '/bin/printable-binary-luajit')
arg = saved_arg

local function check(input, expected, events, options)
  local seen = 0
  local output, summary = pb.decode_report(input, options, function(event)
    seen = seen + 1
    local want = events[seen]
    assert(want, 'unexpected event')
    assert(event.type == 'error')
    assert(event.input == input, 'diagnostics retain the original wire input, not copied spans')
    assert(event.input_offset == want[1] and event.output_offset == want[2])
    assert(event.input_length == #want[3] and event.output_length == #want[3])
    assert(input:sub(event.input_start, event.input_start + event.input_length - 1) == want[3])
  end)
  assert(output == expected, 'byte-preserving recovery')
  assert(seen == #events and summary.invalid_events == seen)
  local invalid_bytes = 0
  for _, event in ipairs(events) do invalid_bytes = invalid_bytes + #event[3] end
  assert(summary.invalid_bytes == invalid_bytes)
  assert(pb.decode(input, options) == output, 'convenience decoder shares recovery semantics')
end
check('\224\194\182', '\224\10', {{0, 0, '\224'}})
check('\255\128A\0', '\255\128A\0', {{0, 0, '\255\128'}, {3, 3, '\0'}})
check('\194 \182', '\194\182', {{0, 0, '\194'}, {2, 1, '\182'}}, {strip_whitespace = true})
check('\255 \128', '\255 \128', {{7, 0, '\255'}, {9, 2, '\128'}}, {spaces = true, input_offset = 7})
check('¶\239\191\191A', '\10\239\191\191A', {{2, 1, '\239\191\191'}})
check('', '', {})
local sentinel = {}
local ok, failure = pcall(pb.decode_report, '\255', {}, function() error(sentinel) end)
assert(not ok and failure == sentinel, 'diagnostic sink failures propagate')
local values = {}
for byte = 0, 255 do values[#values + 1] = string.char(byte) end
local all = table.concat(values)
assert(pb.decode(pb.encode(all)) == all, 'exhaustive byte-map inverse')
-- The consumer loads a library without hiding its own arguments or using
-- the CLI. The legacy dofile route above stays covered too.
package.path = root .. '/lua/?.lua'
local codec = require("printable_binary")
local marker, tag = "", "ρΤ1_"
local textual, payload, auto = {textual=true}, {textual=true, untagged=true}, {decode_auto=true}
local printable = all:sub(33,127)
local profile = {preserve=printable .. '""'}
local readable = {preserve=profile.preserve, textual=true, untagged=true}
check(printable, printable, {}, profile)
for _, opts in ipairs({profile, readable}) do
  assert(codec.encode(printable, opts) == printable)
  assert(codec.decode_strict(printable, opts) == printable)
end
for _, entry in ipairs(codec.get_mappings()) do
  local glyph = entry.mapping
  if entry.byte >= 32 and entry.byte <= 126 and glyph ~= string.char(entry.byte) then
    check(glyph, glyph, {{0,0,glyph}}, profile)
    assert(not pcall(codec.decode_strict, glyph, profile))
    assert(codec.encode(glyph, readable) == glyph)
    assert(codec.decode_strict(glyph, readable) == glyph)
    assert(not pcall(codec.decode_strict, marker .. glyph, readable))
  end
end
assert(codec.encode('"') == 'ˮ', 'preserve must not mutate the base codec')
for _, preserve in ipairs({'\0','\n','\31','\127','é','中','x\t','🙂'}) do
  assert(not pcall(codec.encode, '', {preserve=preserve}))
  assert(not pcall(codec.decode, '', {preserve=preserve}))
end
for _, opts in ipairs({{textual=true,preserve='!'}, {decode_auto=true,preserve='!'},
    {strip_whitespace=true,preserve=' '}}) do
  assert(not pcall(codec.decode, '', opts))
end
assert(not pcall(codec.encode, '', {textual=true,preserve='!'}))
assert(not pcall(codec.hexlike_encode, '', profile))
assert(not pcall(codec.hexlike_decode, '', profile))
assert(codec.encode("中文 ¶\n" .. marker, textual) == tag .. "中文 ¶¶" .. marker .. marker)
assert(codec.decode_strict("ρΒ_·¶/ρΒ", auto) == "\0\n")
assert(codec.decode_strict("ρΤ_·¶/ρΤ", textual) == "\0\n")
assert(codec.decode_strict("␣", payload) == "␣")
assert(codec.decode_strict(codec.encode(all)) == all)
for _, input in ipairs({all, tag, marker, "👨‍👦", "\0\255\224\194\182", "␣", "中"}) do
  assert(codec.decode_strict(codec.encode(input, textual), auto) == input)
  assert(codec.decode_strict(codec.encode(input, payload), payload) == input)
end
assert(not pcall(codec.decode_strict, "中"))
assert(not pcall(codec.decode_strict, "中", textual))
assert(not pcall(codec.decode_strict, "ρΤ2_", auto))
for _, malformed in ipairs({marker, marker .. "␣", "\n", "\255", codec.encode("中")}) do
  assert(not pcall(codec.decode_strict, malformed, payload))
  assert(not pcall(codec.decode_strict, tag .. malformed, auto))
end
local redundant = codec.encode("中")
local wire = tag .. "¶" .. redundant
local bytes, report = codec.decode_report(wire, auto, function(event)
  assert(event.input == wire and event.input_offset == 11 and event.input_start == 12)
  assert(event.output_offset == 1 and event.output_length == 3 and event.input_length == #redundant)
end)
assert(bytes == "\n中" and report.invalid_events == 1 and report.invalid_bytes == #redundant)
print('PASS: LuaJIT strict/automatic codecs, quotes, malformed source and noncanonical recovery')
print('PASS: LuaJIT bytewise recovery, borrowed spans and sink failures')
