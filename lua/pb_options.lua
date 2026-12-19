return function(arg, io, os, ndjson_stderr, PrintableBinary, json_escape)
  local function csv_escape(str)
    return '"' .. str:gsub('"', '""') .. '"'
  end

  local function output_mappings(format)
    local entries = PrintableBinary.get_mappings()
    if format == "json" then
      local fragments = {}
      for _, entry in ipairs(entries) do
        fragments[#fragments + 1] = string.format(
          '{"byte":%d,"hex":"%s","dec":%d,"ascii":"%s","mapping":"%s"}',
          entry.byte,
          entry.hex,
          entry.dec,
          json_escape(entry.ascii),
          json_escape(entry.mapping)
        )
      end
      io.write("[" .. table.concat(fragments, ",") .. "]\n")
    elseif format == "csv" then
      io.write("byte,hex,dec,ascii,mapping\n")
      for _, entry in ipairs(entries) do
        io.write(string.format(
          "%d,%s,%d,%s,%s\n",
          entry.byte,
          entry.hex,
          entry.dec,
          csv_escape(entry.ascii),
          csv_escape(entry.mapping)
        ))
      end
    else
      io.write(string.format("%-6s %-5s %-12s %s\n", "Byte", "Dec", "ASCII", "Mapping"))
      for _, entry in ipairs(entries) do
        io.write(string.format("%-6s %-5d %-12s %s\n", entry.hex, entry.dec, entry.ascii, entry.mapping))
      end
    end
  end

  local function print_usage()
    local progname = arg[0] or "printable-binary"

    io.stderr:write("PrintableBinary - Encode binary data as printable UTF-8 and decode it back\n\n")
    io.stderr:write("Usage: " .. progname .. " [options] [file]\n")
    io.stderr:write("Options:\n")
    io.stderr:write("  -d, --decode     Decode mode (default is encode mode)\n")
    io.stderr:write("  -p, --passthrough                  Pass input to stdout unchanged, send encoded data to stderr\n")
    io.stderr:write("\n")
    io.stderr:write("Encoding modes:\n")
    io.stderr:write("  --textual        Encode readable Unicode or decode one tagged textual v1 value\n")
    io.stderr:write("  --untagged       Omit the tag with --textual, including on decode\n")
    io.stderr:write("  --raw-input      Allow literal leading tags with --textual on encode\n")
    io.stderr:write("  --decode-auto    Decode either tag or legacy untagged bytewise input\n")
    io.stderr:write("  -X, --hexlike    Hexlike mode: passthrough ASCII stays as-is, all other bytes\n")
    io.stderr:write("  -C, --container  Container mode: encode a file to a self-verifying .pbf.json\n")
    io.stderr:write("                   (keeps filename + crc32). With -d, decode a container back.\n")
    io.stderr:write("                   shown as uppercase hex runs prefixed by Οχ (Greek Omicron+Chi,\n")
    io.stderr:write("                   NOT ASCII 0x — beware when copying hex for other purposes).\n")
    io.stderr:write("                   Use with -d to decode hexlike-encoded data back to binary.\n")
    io.stderr:write("\n")
    io.stderr:write("Encode options (preserve literal characters instead of encoding them):\n")
    io.stderr:write("  -s, --spaces, --preserve-spaces    Preserve literal spaces\n")
    io.stderr:write("  -t, --tabs, --preserve-tabs        Preserve literal tabs\n")
    io.stderr:write("  -n, --crlf, --preserve-newlines    Preserve literal CR/LF\n")
    io.stderr:write("  -w, --preserve-whitespace          Preserve all whitespace (spaces, tabs, CR/LF)\n")
    io.stderr:write("  -P, --preserve <chars>             Keep printable ASCII literal on encode and decode\n")
    io.stderr:write("                                      (bytewise or --textual --untagged; same chars)\n")
    io.stderr:write("  --no-double-encode-check           Skip detection of already-encoded input\n")
    io.stderr:write("\n")
    io.stderr:write("Range options (select byte range from input before processing):\n")
    io.stderr:write("  --range X-Y              Byte range, 0-indexed inclusive (e.g., --range 0-9)\n")
    io.stderr:write("  --start X                Start offset (negative = from end, like xxd -s)\n")
    io.stderr:write("  --end Y                  End offset (inclusive)\n")
    io.stderr:write("  X-Y (positional)         Shorthand for --range X-Y\n")
    io.stderr:write("  Hex offsets supported: --range 0x0A-0xFF\n")
    io.stderr:write("  Omitted bounds: --range -9 (first 10 bytes), --range 10- (byte 10 to EOF)\n")
    io.stderr:write("\n")
    io.stderr:write("Decode options:\n")
    io.stderr:write("  -S, --strip-whitespace   Ignore transport whitespace without joining glyph fragments\n")
    io.stderr:write("  --strict                Report invalid decode input without emitting payload\n")
    io.stderr:write("  --ndjson-stderr          Emit JSON error events and a final summary on stderr\n")
    io.stderr:write("\n")
    io.stderr:write("Output options:\n")
    io.stderr:write("  -f[=NxM], --format[=NxM]   Format output in groups\n")
    io.stderr:write("                              Default: 8x10 (groups of 8 chars, 10 groups per line)\n")
    io.stderr:write("  --mappings                 Show the current byte-to-character mapping table\n")
    io.stderr:write("  --mappings-json            Output mappings as JSON\n")
    io.stderr:write("  --mappings-csv             Output mappings as CSV\n")
    io.stderr:write("      --about                Print version and execution platform\n")
    io.stderr:write("  -h, --help                 Show this help\n")
    io.stderr:write("\n")
    io.stderr:write("Short flags can be combined: -stn is equivalent to -s -t -n\n")
    io.stderr:write("\n")
    io.stderr:write("If no file is specified, input is read from stdin.\n")
    io.stderr:write("Output is written to stdout, unless --passthrough is used.\n\n")
    io.stderr:write("PrintableBinary encodes every byte into visible, but clearly related, glyphs.\n")
    io.stderr:write("Examples: SPACE→␣, TAB→⇥, CR→⏎, LF→↧, single quote→ʼ, double quote→˵, backslash→⧷.\n\n")
    io.stderr:write("Decode behavior: Unrecognized characters pass through unchanged (idempotent).\n")
    io.stderr:write("Use --strip-whitespace for block-formatted encoded data with whitespace separators.\n\n")
    io.stderr:write("When --passthrough is used:\n")
    io.stderr:write("  - Original binary data is passed unchanged to stdout\n")
    io.stderr:write("  - Encoded representation is sent to stderr\n")
    io.stderr:write("  - This allows using the tool in pipelines to monitor binary data\n\n")
    io.stderr:write("Environment variables:\n")
    io.stderr:write("  PRINTABLE_BINARY_MAP        Override character map lookup path\n")
    io.stderr:write("  PRINTABLE_BINARY_MUTE_STATS Set to 1/true/yes to suppress stderr stats\n\n")
    io.stderr:write("Examples:\n")
    io.stderr:write("  " .. progname .. " binary_file               # Encode binary to UTF-8\n")
    io.stderr:write("  " .. progname .. " -d encoded_file           # Decode UTF-8 to binary\n")
    io.stderr:write("  " .. progname .. " -d -S encoded_file        # Decode, stripping whitespace first\n")
    io.stderr:write("  " .. progname .. " -stn binary_file          # Encode, preserving all whitespace\n")
    io.stderr:write("  " .. progname .. " -p '!\"' binary_file       # Encode, preserving ! and \"\n")
    io.stderr:write("  " .. progname .. " -f=4x10 binary_file       # Encode with formatting\n")
    io.stderr:write("  " .. progname .. " --passthrough file | tool # Monitor binary stream\n")
  end

  if #arg == 0 then
    -- Check if stdin is a terminal
    local isatty = false
    local status, result = pcall(function() return io.stdin:isatty() end)
    if status and result then
      isatty = true
    end

    if isatty then
      print_usage()
      os.exit(0)
    end
  end

  -- Command line argument parsing
  local decode_mode = false
  local format_mode = false
  local file_path = nil
  local format_spec = nil
  local passthrough_mode = false
  local spaces_mode = false
  local tabs_mode = false
  local crlf_mode = false
  local strip_whitespace = false
  local preserve_chars
  local textual, untagged, decode_auto, raw_input = false, false, false, false
  local skip_double_encode_check = false
  local hexlike_mode = false
  local container_mode = false
  local strict = false
  local range_start = nil  -- nil means not set
  local range_end = nil    -- nil means not set

  -- Parse a range value (supports hex 0x prefix and decimal)
  local function parse_range_value(s)
    if not s or s == "" then return nil end
    if not s:match('^0[xX]%x+$') and not s:match('^%-?%d+$') then return nil end
    local value = tonumber(s)
    if not value or value % 1 ~= 0 or math.abs(value) > 9007199254740991 then return nil end
    return value
  end

  -- Parse a range spec like "X-Y", "-Y", "X-", or "X"
  -- In --range form, hyphen is separator (no negatives)
  local function parse_range_spec(spec)
    -- Find the separator hyphen
    -- Could be "0x0A-0xFF" so we need to find the right hyphen
    -- Strategy: find first hyphen that is not inside a 0x prefix
    local start_str, end_str
    -- Try to match patterns
    if spec:match("^(0[xX]%x+)%-(.*)$") then
      start_str, end_str = spec:match("^(0[xX]%x+)%-(.*)$")
    elseif spec:match("^(%d+)%-(.*)$") then
      start_str, end_str = spec:match("^(%d+)%-(.*)$")
    elseif spec:match("^%-(.+)$") then
      -- "-Y" form (omitted start)
      start_str = nil
      end_str = spec:match("^%-(.+)$")
    else
      -- Could be just a number (error)
      io.stderr:write("Error: Invalid range specification: " .. spec .. "\n")
      os.exit(1)
    end

    local s = start_str and parse_range_value(start_str) or nil
    local e = end_str and end_str ~= "" and parse_range_value(end_str) or nil
    if start_str and s == nil or end_str and end_str ~= '' and e == nil then
      error('Invalid byte range: ' .. spec, 0)
    end

    return s, e
  end

  -- Check if a string looks like a positional range (e.g., "5-9", "0x0A-0xFF")
  local function is_positional_range(s)
    return s:match("^(0[xX]%x+%-%S*)$") or s:match("^(%d+%-%S*)$")
  end

  -- Default formatting groups
  local format_group = 8
  local format_groups_per_line = 10
  local mappings_mode = nil

  -- Helper to process a single short flag character
  local function process_short_flag(flag, get_next_arg)
    if flag == "h" then
      print_usage()
      os.exit(0)
    elseif flag == "d" then
      decode_mode = true
    elseif flag == "s" then
      spaces_mode = true
    elseif flag == "t" then
      tabs_mode = true
    elseif flag == "n" then
      crlf_mode = true
    elseif flag == "w" then
      spaces_mode = true
      tabs_mode = true
      crlf_mode = true
    elseif flag == "S" then
      strip_whitespace = true
    elseif flag == "p" then
      passthrough_mode = true
    elseif flag == "P" then
      local next_arg = get_next_arg()
      if not next_arg then
        io.stderr:write("Error: -P requires an argument\n")
        os.exit(1)
      end
      preserve_chars = PrintableBinary.validate_preserve(next_arg)
      return true  -- consumed next argument
    elseif flag == "X" then
      hexlike_mode = true
    elseif flag == "C" then
      container_mode = true
    elseif flag == "f" then
      format_mode = true
    else
      io.stderr:write("Unknown flag: -" .. flag .. "\n")
      print_usage()
      os.exit(1)
    end
    return false  -- did not consume next argument
  end

  local i = 1
  while i <= #arg do
    local current_arg = arg[i]

    if current_arg == "--help" or current_arg == "-h" then
      print_usage()
      os.exit(0)
    elseif current_arg == "--about" then
      local os_name = ({ Linux = "linux", OSX = "macos", Windows = "mswin" })[jit.os]
      local arch = ({ x64 = "amd64", arm64 = "arm64" })[jit.arch]
      if not os_name or not arch or (os_name == "macos" and arch ~= "arm64") then
        io.stderr:write("Unsupported execution platform\n")
        os.exit(1)
      end
      io.write("printable-binary 1.0.0 (LuaJIT) Encode bytes as printable UTF-8; PF=" .. os_name .. "-" .. arch .. "\n")
      os.exit(0)
    elseif current_arg == "--decode" then
      decode_mode = true
    elseif current_arg == "--textual" then textual = true
    elseif current_arg == "--untagged" then untagged = true
    elseif current_arg == "--raw-input" then raw_input = true
    elseif current_arg == "--decode-auto" then decode_auto, decode_mode = true, true
    elseif current_arg == "--strict" then
      strict = true
    elseif current_arg == "--ndjson-stderr" then
      -- Pre-scanned so diagnostics are structured regardless of argument order.
    elseif current_arg == "--passthrough" then
      passthrough_mode = true
    elseif current_arg == "--spaces" or current_arg == "--preserve-spaces" then
      spaces_mode = true
    elseif current_arg == "--tabs" or current_arg == "--preserve-tabs" then
      tabs_mode = true
    elseif current_arg == "--crlf" or current_arg == "--preserve-newlines" then
      crlf_mode = true
    elseif current_arg == "--preserve-whitespace" then
      spaces_mode = true
      tabs_mode = true
      crlf_mode = true
    elseif current_arg == "--strip-whitespace" then
      strip_whitespace = true
    elseif current_arg == "--hexlike" then
      hexlike_mode = true
    elseif current_arg == "--container" then
      container_mode = true
    elseif current_arg == "--no-double-encode-check" then
      skip_double_encode_check = true
    elseif current_arg == "--range" then
      i = i + 1
      if not arg[i] then
        io.stderr:write("Error: --range requires an argument\n")
        os.exit(1)
      end
      local s, e = parse_range_spec(arg[i])
      if s then range_start = s end
      if e then range_end = e end
    elseif current_arg == "--start" then
      i = i + 1
      if not arg[i] then
        io.stderr:write("Error: --start requires an argument\n")
        os.exit(1)
      end
      range_start = parse_range_value(arg[i])
      if not range_start then
        io.stderr:write("Error: --start value must be a number\n")
        os.exit(1)
      end
    elseif current_arg == "--end" then
      i = i + 1
      if not arg[i] then
        io.stderr:write("Error: --end requires an argument\n")
        os.exit(1)
      end
      range_end = parse_range_value(arg[i])
      if not range_end then
        io.stderr:write("Error: --end value must be a number\n")
        os.exit(1)
      end
    elseif current_arg:match("^%-%-preserve=") then
      preserve_chars = PrintableBinary.validate_preserve(current_arg:match("^%-%-preserve=(.*)"))
    elseif current_arg == "--preserve" then
      i = i + 1
      if not arg[i] then
        io.stderr:write("Error: --preserve requires an argument\n")
        os.exit(1)
      end
      preserve_chars = PrintableBinary.validate_preserve(arg[i])
    elseif current_arg == "--format" then
      format_mode = true
    elseif current_arg:match("^%-f=") then
      format_mode = true
      format_spec = current_arg:match("^%-f=(.*)")
      if format_spec then
        local group, groups_per_line = format_spec:match("^([1-9]%d*)x([1-9]%d*)$")
        if group and groups_per_line then
          format_group = tonumber(group)
          format_groups_per_line = tonumber(groups_per_line)
        else
          io.stderr:write("Invalid format specification: " .. format_spec .. "\n")
          io.stderr:write("Expected format like: -f=8x10 (groups of 8 chars, 10 groups per line)\n")
          print_usage()
          os.exit(1)
        end
      end
    elseif current_arg:match("^%-%-format=") then
      format_mode = true
      format_spec = current_arg:match("^%-%-format=(.*)")
      if format_spec then
        local group, groups_per_line = format_spec:match("^([1-9]%d*)x([1-9]%d*)$")
        if group and groups_per_line then
          format_group = tonumber(group)
          format_groups_per_line = tonumber(groups_per_line)
        else
          io.stderr:write("Invalid format specification: " .. format_spec .. "\n")
          io.stderr:write("Expected format like: -f=8x10 (groups of 8 chars, 10 groups per line)\n")
          print_usage()
          os.exit(1)
        end
      end
    elseif current_arg == "--mappings" then
      if mappings_mode and mappings_mode ~= "table" then
        io.stderr:write("Only one mappings output mode can be specified\n")
        os.exit(1)
      end
      mappings_mode = "table"
    elseif current_arg == "--mappings-json" then
      if mappings_mode and mappings_mode ~= "json" then
        io.stderr:write("Only one mappings output mode can be specified\n")
        os.exit(1)
      end
      mappings_mode = "json"
    elseif current_arg == "--mappings-csv" then
      if mappings_mode and mappings_mode ~= "csv" then
        io.stderr:write("Only one mappings output mode can be specified\n")
        os.exit(1)
      end
      mappings_mode = "csv"
    elseif current_arg:match("^%-[^-]") then
      -- Combined short flags like -stn or single flags like -d
      local flags = current_arg:sub(2)
      local j = 1
      while j <= #flags do
        local flag = flags:sub(j, j)
        local consumed = process_short_flag(flag, function()
          -- Check if there's more in this arg group or need next arg
          if j < #flags then
            -- Rest of this arg is the value
            local val = flags:sub(j + 1)
            j = #flags  -- skip rest
            return val
          else
            -- Need next argument
            i = i + 1
            return arg[i]
          end
        end)
        if consumed and j < #flags then
          break  -- already consumed rest of flags as argument
        end
        j = j + 1
      end
    elseif not file_path and (current_arg == "-" or not current_arg:match("^%-")) then
      -- Check if this is a positional range like "5-9" or "0x0A-0xFF"
      if is_positional_range(current_arg) then
        local s, e = parse_range_spec(current_arg)
        if s then range_start = s end
        if e then range_end = e end
      else
        file_path = current_arg
      end
    else
      io.stderr:write("Unknown option: " .. current_arg .. "\n")
      print_usage()
      os.exit(1)
    end
    i = i + 1
  end

  if strict and not decode_mode then error('--strict requires --decode', 0) end
  if (untagged or raw_input) and not textual then error('--untagged/--raw-input requires --textual', 0) end
  if raw_input and decode_mode then error('--raw-input requires encoding', 0) end
  PrintableBinary.validate_preserve(preserve_chars, {textual=textual, untagged=untagged,
    decode_auto=decode_auto, strip_whitespace=strip_whitespace, container=container_mode, hexlike=hexlike_mode})
  if (textual or decode_auto) and (textual and decode_auto or textual and strip_whitespace
    or hexlike_mode or container_mode or format_mode or passthrough_mode or tabs_mode or crlf_mode)
    then error('Incompatible textual/tag-aware options', 0) end
  if format_group > 9007199254740991 or format_groups_per_line > 9007199254740991 then
    error('Format dimensions must be positive safe integers', 0)
  end
  if (strict or ndjson_stderr) and (hexlike_mode or container_mode) then
    error('--strict/--ndjson-stderr are incompatible with --hexlike/--container', 0)
  end
  if ndjson_stderr and (mappings_mode or passthrough_mode and not decode_mode) then
    error('--ndjson-stderr cannot be combined with mappings or encode --passthrough', 0)
  end
  if mappings_mode then
    output_mappings(mappings_mode)
    os.exit(0)
  end
  return {
    decode_mode = decode_mode,
    format_mode = format_mode,
    file_path = file_path,
    passthrough_mode = passthrough_mode,
    spaces_mode = spaces_mode,
    tabs_mode = tabs_mode,
    crlf_mode = crlf_mode,
    strip_whitespace = strip_whitespace,
    preserve_chars = preserve_chars or "",
    skip_double_encode_check = skip_double_encode_check,
    hexlike_mode = hexlike_mode,
    container_mode = container_mode,
    strict = strict,
    range_start = range_start,
    range_end = range_end,
    format_group = format_group,
    format_groups_per_line = format_groups_per_line,
    textual = textual,
    untagged = untagged,
    raw_input = raw_input,
    decode_auto = decode_auto,
  }
end
