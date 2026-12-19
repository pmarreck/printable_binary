-- Loadable via require("printable_binary") with lua/?.lua on package.path.
-- No dependence on the calling program's arg table or command-line parser.
local directory = debug.getinfo(1, "S").source:sub(2):match("(.*/)") or "./"
local textual = dofile(directory .. "pb_textual.lua")
local buffer = require("string.buffer")
-- PrintableBinary: A utility to encode/decode binary data into human-readable UTF-8
-- Module definition
local PrintableBinary = {}
PrintableBinary.textual_tag = textual.tag
PrintableBinary.bytewise_tag = textual.bytewise_tag

local encode_map = {} -- number (0-255) -> string (UTF-8 bytes)
local decode_map = {} -- string (UTF-8 bytes) -> number (0-255)
local decode_trie = {}

local control_names = {
  "NUL", "SOH", "STX", "ETX", "EOT", "ENQ", "ACK", "BEL",
  "BS", "TAB", "LF", "VT", "FF", "CR", "SO", "SI",
  "DLE", "DC1", "DC2", "DC3", "DC4", "NAK", "SYN", "ETB",
  "CAN", "EM", "SUB", "ESC", "FS", "GS", "RS", "US"
}

local function ascii_name(byte_val)
  if byte_val <= 31 then
    return control_names[byte_val + 1]
  elseif byte_val == 32 then
    return "SPACE"
  elseif byte_val == 127 then
    return "DEL"
  elseif byte_val >= 33 and byte_val <= 126 then
    local ch = string.char(byte_val)
    if ch == "\\" or ch == "'" then
      ch = "\\" .. ch
    end
    return "'" .. ch .. "'"
  else
    return string.format("0x%02X", byte_val)
  end
end

local function build_mapping_entries()
  local entries = {}
  for byte_val = 0, 255 do
    local mapping = encode_map[byte_val] or ""
    entries[#entries + 1] = {
      byte = byte_val,
      hex = string.format("0x%02X", byte_val),
      dec = byte_val,
      ascii = ascii_name(byte_val),
      mapping = mapping
    }
  end
  return entries
end

function PrintableBinary.get_mappings()
  return build_mapping_entries()
end

-- Helper to define an encoding and its reverse mapping
local function def_char(enc, dec, trie, byte_val, utf8_str)
  enc[byte_val] = utf8_str
  dec[utf8_str] = byte_val
  local node = trie
  for i = 1, #utf8_str do
    local byte = utf8_str:byte(i)
    if not node[byte] then node[byte] = {} end
    node = node[byte]
  end
  node.value = byte_val
end

local function load_character_map()
  local candidates = {}

  local env_path = os.getenv("PRINTABLE_BINARY_MAP")
  if env_path and #env_path > 0 then
    table.insert(candidates, env_path)
  end

  table.insert(candidates, directory .. "../bin/character_map.txt")
  table.insert(candidates, directory .. "../character_map.txt")
  table.insert(candidates, "character_map.txt")

  for _, path in ipairs(candidates) do
    local file = io.open(path, "r")
    if file then
      local map = {}
      local index = 0
      for line in file:lines() do
        line = line:gsub("\r$", "")
        -- skip blank and full-line `#` comments; glyph = first non-space token
        if line ~= "" and line:sub(1, 2) ~= "##" then
          if index >= 256 then break end
          map[index] = line:match("^(%S+)")
          index = index + 1
        end
      end
      file:close()
      if index == 256 then
        return map
      end
    end
  end

  return nil
end

local function build_maps()
  local map = load_character_map()
  if not map then
    error("Unable to load character_map.txt. Set PRINTABLE_BINARY_MAP or run from the repository root.")
  end

  for i = 0, 255 do
    local ch = map[i]
    if not ch then
      error(string.format("Character map missing entry at index %d", i))
    end
    def_char(encode_map, decode_map, decode_trie, i, ch)
  end
end

build_maps()

-- @big_o {"function":"PrintableBinary.validate_preserve","id":"lua_preserve_validate","n":"profile bytes","work":"bytes inspected","model":"O(n)"}
function PrintableBinary.validate_preserve(chars, options)
  if chars == nil or chars == "" then return "" end
  if type(chars) ~= "string" or chars:find("[^ -~]") then
    error("--preserve requires printable ASCII (0x20 through 0x7e)", 0)
  end
  options = options or {}
  if options.decode_auto or options.container or options.hexlike
    or options.textual and not options.untagged or options.untagged and not options.textual then
    error("--preserve requires bytewise or untagged textual input; incompatible with tags, auto, container and hexlike", 0)
  end
  if options.strip_whitespace and chars:find(" ", 1, true) then
    error("--preserve with a space is incompatible with --strip-whitespace", 0)
  end
  return chars
end

-- Build independent forward and reverse tables, including the bytewise trie.
-- A nested decode in a diagnostic callback must still see its own profile.
-- @big_o {"function":"printable_binary.active_maps","id":"lua_preserve_map","n":"profile bytes","work":"byte lookups and fixed map rebuild","model":"O(n)"}
local function active_maps(options)
  local chars = PrintableBinary.validate_preserve(options.preserve, options)
  if chars == "" then return encode_map, decode_map, decode_trie end
  local enc, dec, trie = {}, {}, {}
  for i = 1, #chars do enc[chars:byte(i)] = chars:sub(i, i) end
  for byte = 0, 255 do def_char(enc, dec, trie, byte, enc[byte] or encode_map[byte]) end
  return enc, dec, trie
end

-- Build set of "high-confidence" glyphs for double-encode detection
-- These are glyphs unlikely to appear in normal text, signaling already-encoded data
local high_confidence_glyphs = {}
local function build_detection_set()
  -- Control character glyphs (0x00-0x1F) - very unlikely in normal text
  for byte = 0, 31 do
    if encode_map[byte] then
      high_confidence_glyphs[encode_map[byte]] = true
    end
  end
  -- High-byte glyphs (0x80-0xFF) - Latin Extended chars specific to PB
  for byte = 128, 255 do
    if encode_map[byte] then
      high_confidence_glyphs[encode_map[byte]] = true
    end
  end
  -- DEL (0x7F)
  if encode_map[127] then
    high_confidence_glyphs[encode_map[127]] = true
  end
  -- Replaced ASCII glyphs (space, punctuation replacements)
  -- These are less reliable but still useful: ␣ ǃ ˵ ♯ etc.
  local replaced_ascii = {32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45,
                          58, 60, 61, 62, 63, 91, 92, 93, 96, 123, 124, 125, 126}
  for _, byte in ipairs(replaced_ascii) do
    if encode_map[byte] then
      high_confidence_glyphs[encode_map[byte]] = true
    end
  end
end
build_detection_set()

-- Detect if input appears to be already printable-binary encoded
-- Returns: is_likely_encoded (bool), confidence (float 0-1)
function PrintableBinary.detect_double_encode(input_string, threshold)
  threshold = threshold or 0.05  -- 5% default
  if type(input_string) ~= "string" or #input_string == 0 then
    return false, 0
  end

  local glyph_count = 0
  local char_count = 0
  local i = 1
  local len = #input_string

  while i <= len do
    local byte = string.byte(input_string, i)
    local char_len = 1

    -- Determine UTF-8 character length
    if byte >= 0xF0 then char_len = 4
    elseif byte >= 0xE0 then char_len = 3
    elseif byte >= 0xC0 then char_len = 2
    end

    -- Extract the full UTF-8 character
    if i + char_len - 1 <= len then
      local char = string.sub(input_string, i, i + char_len - 1)
      char_count = char_count + 1
      if high_confidence_glyphs[char] then
        glyph_count = glyph_count + 1
      end
    end

    i = i + char_len
  end

  if char_count == 0 then
    return false, 0
  end

  local confidence = glyph_count / char_count
  return confidence >= threshold, confidence
end

-- Hexlike passthrough set: bytes that pass through as-is in hexlike mode
-- . 0-9 @ A-Z ^ _ a-z (the same bytes that are identity-mapped in the character map)
local hexlike_passthrough = {}
hexlike_passthrough[46] = true   -- .
for b = 48, 57 do hexlike_passthrough[b] = true end   -- 0-9
hexlike_passthrough[64] = true   -- @
for b = 65, 90 do hexlike_passthrough[b] = true end   -- A-Z
hexlike_passthrough[94] = true   -- ^
hexlike_passthrough[95] = true   -- _
for b = 97, 122 do hexlike_passthrough[b] = true end   -- a-z

-- Οχ prefix: Greek Omicron (U+039F) + Greek Chi (U+03C7) — NOT ASCII "0x"
local OX = "\xCE\x9F\xCF\x87"

-- Precomputed hexlike lookup tables (built once at load) so the per-byte hot
-- loops touch a table instead of string.format / tonumber+match per byte.
-- HEX2[b]   -> the two-char uppercase hex string for byte b (encode side).
-- HEXVAL[c] -> the nibble value (0-15) for an ASCII hex-digit byte c, else nil
--              (decode side; lets us combine two nibbles with no concat/regex).
local HEX2 = {}
for b = 0, 255 do HEX2[b] = string.format("%02X", b) end
local HEXVAL = {}
for c = 0, 9 do HEXVAL[48 + c] = c end          -- '0'-'9'
for c = 0, 5 do HEXVAL[65 + c] = 10 + c end     -- 'A'-'F'
for c = 0, 5 do HEXVAL[97 + c] = 10 + c end     -- 'a'-'f'

-- Detect Οχ hex sequences in input (for cross-format warnings)
function PrintableBinary.detect_hexlike(input_string)
  if type(input_string) ~= "string" or #input_string == 0 then
    return false
  end
  return input_string:find(OX .. "[0-9A-F][0-9A-F]") ~= nil
end

-- Encode binary data to hexlike format
function PrintableBinary.hexlike_encode(binary_data, options)
  PrintableBinary.validate_preserve(options and options.preserve, {hexlike=true})
  if type(binary_data) ~= "string" then
    error("Input must be a string")
  end

  options = options or {}
  local spaces_mode = options.spaces == true

  -- Build effective passthrough set (space added if --spaces)
  local pt = {}
  for k, v in pairs(hexlike_passthrough) do pt[k] = v end
  if spaces_mode then pt[32] = true end

  -- One growable buffer instead of an accumulator table + final table.concat.
  -- Hex output is ~3x the input at most (2 hex chars + delimiters per byte),
  -- so size the buffer generously to avoid mid-loop growth.
  local sbuf = buffer.new(#binary_data * 3)
  local i = 1
  local len = #binary_data
  local wrote = false   -- tracks "have we emitted anything yet" (was #result > 0)

  while i <= len do
    local byte = string.byte(binary_data, i)

    if pt[byte] then
      -- Passthrough run: copy the whole run as one slice
      local run_start = i
      while i <= len and pt[string.byte(binary_data, i)] do
        i = i + 1
      end
      sbuf:put(string.sub(binary_data, run_start, i - 1))
      wrote = true
    else
      -- Non-passthrough run: emit Οχ then per-byte hex via the precomputed LUT
      -- Delimiter space before Οχ (unless at start of output)
      if wrote then sbuf:put(" ") end
      sbuf:put(OX)
      while i <= len and not pt[string.byte(binary_data, i)] do
        sbuf:put(HEX2[string.byte(binary_data, i)])
        i = i + 1
      end
      wrote = true
      -- Delimiter space after hex run (unless at end of output)
      if i <= len then
        sbuf:put(" ")
      end
    end
  end

  return sbuf:tostring()
end

-- Decode hexlike format back to binary
function PrintableBinary.hexlike_decode(printable_string, options)
  PrintableBinary.validate_preserve(options and options.preserve, {hexlike=true})
  if type(printable_string) ~= "string" then
    error("Input must be a string")
  end

  options = options or {}
  local len = #printable_string
  local found_hex = false

  -- Decode shrinks (each hex pair -> 1 byte, passthrough char -> 1 byte, Οχ and
  -- spaces drop out), so output never exceeds the input length. Reserve once and
  -- write bytes straight into the buffer via FFI — no per-byte string.char alloc,
  -- no accumulator table, no final concat. The hex pairs combine two nibble
  -- lookups (HEXVAL) instead of substring + match + tonumber(h1..h2,16).
  local out_cap = len
  if out_cap < 1 then out_cap = 1 end
  local dbuf = buffer.new(out_cap)
  local dptr = dbuf:reserve(out_cap)
  local dn = 0
  local i = 1

  while i <= len do
    -- Check for Οχ (possibly preceded by delimiter space)
    local at_ox = false

    if i + 3 <= len and printable_string:sub(i, i + 3) == OX then
      at_ox = true
    elseif i + 4 <= len and printable_string:sub(i, i) == " "
           and printable_string:sub(i + 1, i + 4) == OX then
      i = i + 1  -- consume delimiter space
      at_ox = true
    end

    if at_ox then
      found_hex = true
      i = i + 4  -- skip past Οχ
      -- Read uppercase hex pairs
      while i + 1 <= len do
        local n1 = HEXVAL[string.byte(printable_string, i)]
        local n2 = HEXVAL[string.byte(printable_string, i + 1)]
        if n1 and n2 then
          dptr[dn] = n1 * 16 + n2
          dn = dn + 1
          i = i + 2
        else
          break
        end
      end
      -- Consume trailing delimiter space (if present)
      if i <= len and string.byte(printable_string, i) == 32 then
        i = i + 1
      end
    else
      -- Passthrough byte
      dptr[dn] = string.byte(printable_string, i)
      dn = dn + 1
      i = i + 1
    end
  end

  dbuf:commit(dn)
  return dbuf:tostring(), found_hex
end

-- Encode binary data to printable UTF-8
function PrintableBinary.encode(binary_data, options)
  if type(binary_data) ~= "string" then
    error("Input must be a string")
  end

  options = options or {}
  local enc, dec = active_maps(options)
  if options.textual then return textual.encode(binary_data, options, enc, dec) end
  local spaces_mode = options.spaces == true
  local tabs_mode = options.tabs == true
  local crlf_mode = options.crlf == true
  local sbuf = buffer.new(#binary_data * 2)

  for i = 1, #binary_data do
    local byte = string.byte(binary_data, i)

    -- Check preservation modes (string.char only when a byte is preserved literally)
    if spaces_mode and byte == 32 then
      sbuf:put(" ")
    elseif tabs_mode and byte == 9 then
      sbuf:put("\t")
    elseif crlf_mode and (byte == 10 or byte == 13) then
      sbuf:put(string.char(byte))
    else
      sbuf:put(enc[byte])
    end
  end

  return sbuf:tostring()
end

-- Decode printable UTF-8 back to binary
local function warn_spaces_after_newline(str, emit)
  if str:match("\r\n  +") or str:match("\n  +") or str:match("\r  +") then
    local message = "Warning: spaces after newline are treated as data in --spaces mode\n"
    if emit then emit(message) else io.stderr:write(message) end
  end
end

function PrintableBinary.decode(printable_string, options)
  local output = PrintableBinary.decode_report(printable_string, options)
  return output
end

-- Returning no partial bytes on any invalid input lets strict consumers use
-- pcall without having to manage an event accumulator or a CLI subprocess.
function PrintableBinary.decode_strict(input, options)
  local bytes = PrintableBinary.decode_report(input, options, function(event)
    error("Invalid encoded input at byte " .. event.input_offset, 0)
  end)
  return bytes
end

-- The callback borrows input through event.input and the one-based input_start;
-- it may throw to abort immediately. No copied spans or event lists are kept.
function PrintableBinary.decode_report(printable_string, options, emit)
  if type(printable_string) ~= "string" then
    error("Input must be a string")
  end

  options = options or {}
  local enc, dec, trie = active_maps(options)
  local spaces_mode = options.spaces == true
  local strip_whitespace = options.strip_whitespace == true and not options.skip_clean
  local warn_on_indent = options.warn_on_indent == true

  if spaces_mode and warn_on_indent then
    warn_spaces_after_newline(printable_string)
  end
  local base = options.input_offset or 0
  if type(base) ~= 'number' or base < 0 or base % 1 ~= 0 or base + #printable_string > 9007199254740991 then
    error('Input offset must be a nonnegative safe integer')
  end
  if emit ~= nil and type(emit) ~= 'function' then error('Diagnostic callback must be a function') end
  local out_cap = #printable_string
  if out_cap < 1 then out_cap = 1 end
  local dbuf = buffer.new(out_cap)
  local dptr = dbuf:reserve(out_cap)
  local dn = 0
  local is_textual, i, s_len = textual.bounds(printable_string, options)
  local invalid_start, invalid_output
  local summary = {invalid_events = 0, invalid_bytes = 0}
  local function close_event()
    if not invalid_start then return end
    local length = i - invalid_start
    if emit then emit({type = 'error', input_offset = base + invalid_start - 1,
      output_offset = invalid_output, input_length = length, output_length = dn - invalid_output,
      input = printable_string, input_start = invalid_start}) end
    summary.invalid_events = summary.invalid_events + 1
    summary.invalid_bytes = summary.invalid_bytes + length
    invalid_start = nil
  end
  while is_textual and i <= s_len do
    local bytes, consumed, valid = textual.recover(printable_string, i, s_len, enc, dec)
    if valid then close_event()
    elseif not invalid_start then invalid_start, invalid_output = i, dn end
    for index = 1, #bytes do dptr[dn] = bytes:byte(index); dn = dn + 1 end
    i = i + consumed
  end
  while i <= s_len do
    local byte = printable_string:byte(i)
    local ignored = strip_whitespace and (byte == 32 or byte == 9 or byte == 13 or byte == 10)
      and not (spaces_mode and byte == 32)
    local value, length
    if spaces_mode and byte == 32 then value, length = 32, 1
    elseif not ignored then
      local node = trie
      local next_pos = i
      while next_pos <= s_len do
        node = node[printable_string:byte(next_pos)]
        if not node then break end
        if node.value ~= nil then value, length = node.value, next_pos - i + 1 end
        next_pos = next_pos + 1
      end
    end
    if ignored or length then
      close_event()
      if ignored then i = i + 1
      else dptr[dn] = value; dn = dn + 1; i = i + length end
    else
      if not invalid_start then invalid_start, invalid_output = i, dn end
      dptr[dn] = byte; dn = dn + 1; i = i + 1
    end
  end
  close_event()
  dbuf:commit(dn)
  local result = dbuf:tostring()
  return result, summary
end

PrintableBinary.warn_spaces_after_newline = warn_spaces_after_newline
return PrintableBinary
