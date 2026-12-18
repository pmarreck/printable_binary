-- Whole-value textual v1. All offsets here are Lua string indexes (one-based);
-- only the public recovery events convert to zero-based offsets.
local buffer = require("string.buffer")
local M = {}
local marker = "\xef\x80\x80"
local utf, raw = marker .. "ρΤ", marker .. "ρΒ"
local utf_end, raw_end = marker .. "/ρΤ", marker .. "/ρΒ"
M.tag = utf .. "1_"
M.bytewise_tag = raw .. "1_"

local function kind(input)
  local prefix = input:sub(1, #utf)
  if prefix == utf then return "textual" end
  if prefix == raw then return "bytewise" end
end

function M.bounds(input, options)
  if not options.textual and not options.decode_auto then return false, 1, #input end
  if options.untagged then return true, 1, #input end
  local found = kind(input)
  if not found then
    if options.textual then error("MissingTag", 0) end
    return false, 1, #input
  end
  local start, stop = #utf + 1, #input
  local suffix = input:sub(start, start + 1)
  if suffix:sub(1, 1) == "_" then start = start + 1
  elseif suffix == "1_" then start = start + 2
  elseif suffix:match("^[02-9]") or suffix:match("^1[0-9]") then error("UnsupportedVersion", 0)
  else error("MalformedTag", 0) end
  local ending = input:sub(-#utf_end)
  if ending == utf_end or ending == raw_end then
    if (ending == utf_end) ~= (found == "textual") then error("MismatchedTag", 0) end
    stop = stop - #ending
  end
  if options.textual and found ~= "textual" then error("MismatchedTag", 0) end
  return found == "textual", start, stop
end

-- Unicode 16 Cc/Cf/White_Space minus U+0020, U+200C, U+200D.
local sensitive = {}
for _, range in ipairs({
  {0,31}, {127,160}, {0xad}, {0x600,0x605}, {0x61c}, {0x6dd}, {0x70f},
  {0x890,0x891}, {0x8e2}, {0x1680}, {0x180e}, {0x2000,0x200b},
  {0x200e,0x200f}, {0x2028,0x202f}, {0x205f,0x2064}, {0x2066,0x206f},
  {0x3000}, {0xfeff}, {0xfff9,0xfffb}, {0x110bd}, {0x110cd},
  {0x13430,0x1343f}, {0x1bca0,0x1bca3}, {0x1d173,0x1d17a},
  {0xe0001}, {0xe0020,0xe007f}
}) do
  for c = range[1], range[2] or range[1] do sensitive[c] = true end
end

local function width(b)
  if b >= 0xc2 and b <= 0xdf then return 2 end
  if b >= 0xe0 and b <= 0xef then return 3 end
  if b >= 0xf0 and b <= 0xf4 then return 4 end
  return 1
end

-- A malformed prefix consumes only the first byte. No U+FFFD substitution.
local function scalar(input, i, stop)
  local b = input:byte(i)
  if b < 128 then return b, 1 end
  local n = width(b)
  if n == 1 or i + n - 1 > stop then return nil, 1 end
  local c = b % (n == 2 and 32 or n == 3 and 16 or 8)
  for j = i + 1, i + n - 1 do
    local t = input:byte(j)
    if t < 128 or t > 191 then return nil, 1 end
    c = c * 64 + t - 128
  end
  if n == 3 and c < 0x800 or n == 4 and c < 0x10000
    or c >= 0xd800 and c <= 0xdfff or c > 0x10ffff then return nil, 1 end
  return c, n
end

local function unit(input, pos, enc, dec)
  local c, n = scalar(input, pos, #input)
  if n == 1 then return c == 32 and " " or enc[input:byte(pos)], 1 end
  local text = input:sub(pos, pos + n - 1)
  if sensitive[c] then
    local out = ""
    for i = pos, pos + n - 1 do out = out .. enc[input:byte(i)] end
    return out, n
  end
  if text == marker or dec[text] and dec[text] ~= 32 then return marker .. text, n end
  return text, n
end

function M.encode(input, options, enc, dec)
  local out = buffer.new(math.max(1, #input))
  if not options.untagged then
    if options.guard and kind(input) then
      error("Input starts with a reserved tag; use --raw-input to encode literal bytes", 0)
    end
    out:put(M.tag)
  end
  local pos = 1
  while pos <= #input do
    local text, n = unit(input, pos, enc, dec)
    out:put(text)
    pos = pos + n
  end
  return out:tostring()
end

local function token(input, i, stop, dec)
  local _, n = scalar(input, i, stop)
  local text = input:sub(i, i + n - 1)
  if text == marker and i + n <= stop then
    local _, length = scalar(input, i + n, stop)
    local next_text = input:sub(i + n, i + n + length - 1)
    if next_text == marker or length > 1 and dec[next_text] and dec[next_text] ~= 32 then
      return next_text, n + length
    end
  end
  local mapped = dec[text]
  if mapped and mapped ~= 32 then return string.char(mapped), n end
  return text, n
end

-- Reconstruct one greedy source unit, at most four tokens. Canonicality is
-- exact re-encoding, not just well-formed UTF-8 or successful tokenization.
function M.recover(input, pos, stop, enc, dec)
  local first, consumed = token(input, pos, stop, dec)
  local bytes = first
  if #first == 1 then
    local wanted, count = width(first:byte()), consumed
    while #bytes < wanted and pos + count <= stop do
      local part, n = token(input, pos + count, stop, dec)
      if #part ~= 1 or part:byte() < 128 or part:byte() > 191 then break end
      bytes, count = bytes .. part, count + n
    end
    if #bytes == wanted and scalar(bytes, 1, #bytes) then consumed = count
    else bytes = first end
  end
  return bytes, consumed, unit(bytes, 1, enc, dec) == input:sub(pos, pos + consumed - 1)
end

return M
