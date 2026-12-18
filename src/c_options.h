#ifndef PB_C_OPTIONS_H
#define PB_C_OPTIONS_H
typedef enum {
    MAPPINGS_NONE = 0,
    MAPPINGS_TABLE,
    MAPPINGS_JSON,
    MAPPINGS_CSV
} mappings_mode_t;

// Program options
typedef struct {
    bool decode_mode;
    bool passthrough_mode;
    bool format_mode;
    bool help_mode;
    bool about_mode;
    bool spaces_mode;
    bool tabs_mode;
    bool crlf_mode;
    bool strip_whitespace;
    char preserve_chars[256];
    int format_group;
    int format_groups_per_line;
    mappings_mode_t mappings_mode;
    char *input_file;
    bool has_range_start;
    bool has_range_end;
    int64_t range_start;
    int64_t range_end;
    bool no_double_encode_check;
    bool hexlike_mode;
    bool container_mode;
    bool strict;
    bool textual, auto_decode, raw_input, untagged;
} options_t;

#include "cli_textual.h"

static void parse_format_spec(options_t *opts, const char *format_str) {
    if (!format_str || format_str[0] == '\0') {
        fprintf(stderr, "Error: --format requires a value like 8x10\n");
        exit(1);
    }

    while (*format_str == '=' || isspace((unsigned char)*format_str)) {
        format_str++;
    }

    if (*format_str == '\0') {
        fprintf(stderr, "Error: --format requires a value like 8x10\n");
        exit(1);
    }

    int group = 0;
    int groups_per_line = 0;
    if (sscanf(format_str, "%dx%d", &group, &groups_per_line) != 2 ||
        group <= 0 || groups_per_line <= 0) {
        fprintf(stderr, "Invalid format specification: %s\n", format_str);
        fprintf(stderr, "Expected format like: -f=8x10\n");
        exit(1);
    }

    opts->format_mode = true;
    opts->format_group = group;
    opts->format_groups_per_line = groups_per_line;
}

static void set_mappings_mode(options_t *opts, mappings_mode_t new_mode) {
    if (opts->mappings_mode != MAPPINGS_NONE && opts->mappings_mode != new_mode) {
        fprintf(stderr, "Error: Only one mappings output option can be specified\n");
        exit(1);
    }
    opts->mappings_mode = new_mode;
}

static bool long_option_equals(const char *name, size_t len, const char *option) {
    size_t option_len = strlen(option);
    return len == option_len && strncmp(name, option, option_len) == 0;
}

static const char *resolve_program_name(const char *argv0) {
#ifdef PRINTABLE_BINARY_HELP_NAME
    (void)argv0;
    return PRINTABLE_BINARY_HELP_NAME;
#else
    if (argv0 && argv0[0] != '\0') {
        return argv0;
    }
    return "printable-binary";
#endif
}

static void print_usage(const char *program_name) {
    fprintf(stderr, "PrintableBinary C - Encode binary data as printable UTF-8 and decode it back\n\n");
    fprintf(stderr, "Usage: %s [options] [file]\n", program_name);
    fprintf(stderr, "Options:\n");
    fprintf(stderr, "  -d, --decode       Decode mode (default is encode mode)\n");
    print_textual_usage();
    fprintf(stderr, "  --strict           Withhold decoded output if input errors occur\n");
    fprintf(stderr, "  --ndjson-stderr    JSON input errors and final summary (raw PB mode)\n");
    fprintf(stderr, "  -p, --passthrough  Pass input to stdout unchanged, send encoded data to stderr\n");
    fprintf(stderr, "\nEncoding modes:\n");
    fprintf(stderr, "  -X, --hexlike    Hexlike mode: passthrough ASCII stays as-is, all other bytes\n");
    fprintf(stderr, "  -C, --container  Container mode: encode a file to a self-verifying .pbf.json\n");
    fprintf(stderr, "                   (keeps filename + crc32). With -d, decode a container back.\n");
    fprintf(stderr, "                   shown as uppercase hex runs prefixed by \xCE\x9F\xCF\x87 (Greek Omicron+Chi,\n");
    fprintf(stderr, "                   NOT ASCII 0x \xe2\x80\x94 beware when copying hex for other purposes).\n");
    fprintf(stderr, "                   Use with -d to decode hexlike-encoded data back to binary.\n");
    fprintf(stderr, "\nEncode options (preserve literal characters instead of encoding):\n");
    fprintf(stderr, "  -s, --spaces       Preserve literal spaces (don't encode to visible glyph)\n");
    fprintf(stderr, "  -t, --tabs         Preserve literal tabs (don't encode to visible glyph)\n");
    fprintf(stderr, "  -n, --crlf         Preserve literal CR/LF (don't encode to visible glyph)\n");
    fprintf(stderr, "  -w, --preserve-whitespace  Shorthand for -stn (preserve all whitespace)\n");
    fprintf(stderr, "  -P, --preserve=CHARS       Preserve specific characters\n");
    fprintf(stderr, "\nRange options (select byte range from input before processing):\n");
    fprintf(stderr, "  --range X-Y              Byte range, 0-indexed inclusive (e.g., --range 0-9)\n");
    fprintf(stderr, "  --start X                Start offset (negative = from end, like xxd -s)\n");
    fprintf(stderr, "  --end Y                  End offset (inclusive)\n");
    fprintf(stderr, "  X-Y (positional)         Shorthand for --range X-Y\n");
    fprintf(stderr, "  Hex offsets supported: --range 0x0A-0xFF\n");
    fprintf(stderr, "  Omitted bounds: --range -9 (first 10 bytes), --range 10- (byte 10 to EOF)\n");
    fprintf(stderr, "\nEncode detection:\n");
    fprintf(stderr, "  --no-double-encode-check   Skip detection of already-encoded input\n");
    fprintf(stderr, "\nDecode options:\n");
    fprintf(stderr, "  -S, --strip-whitespace     Ignore transport whitespace without joining glyph fragments\n");
    fprintf(stderr, "\nFormat and output options:\n");
    fprintf(stderr, "  -f[=NxM], --format[=NxM]   Format output in groups\n");
    fprintf(stderr, "                              Default: 8x10 (groups of 8 chars, 10 groups per line)\n");
    fprintf(stderr, "  --mappings         Show the byte-to-character mapping table\n");
    fprintf(stderr, "  --mappings-json    Output mappings as JSON\n");
    fprintf(stderr, "  --mappings-csv     Output mappings as CSV\n");
    fprintf(stderr, "      --about        Print version and target metadata\n");
    fprintf(stderr, "  -h, --help         Show this help\n");
    fprintf(stderr, "\n");
    fprintf(stderr, "If no file is specified, input is read from stdin.\n");
    fprintf(stderr, "Output is written to stdout, unless --passthrough is used.\n\n");
    fprintf(stderr, "PrintableBinary encodes every byte (quotes, backslashes, tabs, CR/LF, etc.) into visible, but clearly related, glyphs.\n");
    fprintf(stderr, "Use --strip-whitespace to ignore ASCII transport whitespace between complete glyphs. Unknown bytes are preserved and reported.\n");
    fprintf(stderr, "With --spaces, literal spaces are treated as data (and we warn on indented lines).\n");
    fprintf(stderr, "Examples: SPACE→␣, TAB→⇥, CR→⏎, LF→↧, single quote→ʼ, double quote→ˮ, backslash→⧷.\n");
    fprintf(stderr, "This avoids shell-escaping surprises while keeping context obvious.\n\n");
    fprintf(stderr, "When --passthrough is used:\n");
    fprintf(stderr, "  - Original binary data is passed unchanged to stdout\n");
    fprintf(stderr, "  - Encoded representation is sent to stderr\n");
    fprintf(stderr, "  - This allows using the tool in pipelines to monitor binary data\n\n");
    fprintf(stderr, "Environment variables:\n");
    fprintf(stderr, "  PRINTABLE_BINARY_MAP        Override character map lookup path\n");
    fprintf(stderr, "  PRINTABLE_BINARY_MUTE_STATS Set to 1/true/yes to suppress stderr stats\n\n");
    fprintf(stderr, "Examples:\n");
    fprintf(stderr, "  %s binary_file               # Encode binary to UTF-8\n", program_name);
    fprintf(stderr, "  %s -d encoded_file           # Decode UTF-8 to binary\n", program_name);
    fprintf(stderr, "  %s -f=4x10 binary_file       # Encode with formatting\n", program_name);
    fprintf(stderr, "  %s --passthrough file | tool # Monitor binary stream\n", program_name);
}

// Parse offset value (supports hex 0x prefix and decimal, optionally negative)
static bool parse_offset_value(const char *s, int64_t *out) {
    if (!s || !*s) return false;
    char *endptr;
    if (s[0] == '0' && (s[1] == 'x' || s[1] == 'X')) {
        unsigned long long v = strtoull(s, &endptr, 16);
        if (*endptr != '\0') return false;
        *out = (int64_t)v;
        return true;
    }
    long long v = strtoll(s, &endptr, 10);
    if (*endptr != '\0') return false;
    *out = (int64_t)v;
    return true;
}

// Parse a range spec "X-Y", "-Y", "X-"
static bool parse_range_spec(const char *spec, bool *has_start, int64_t *start, bool *has_end, int64_t *end) {
    if (!spec || !*spec) return false;

    // Find the separator hyphen (not part of 0x prefix)
    const char *sep = NULL;
    if (spec[0] == '-') {
        // "-Y" form
        sep = spec;
    } else {
        // Find first hyphen after the start value
        const char *p = spec;
        if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) {
            p += 2;
            while (*p && isxdigit((unsigned char)*p)) p++;
        } else {
            while (*p && isdigit((unsigned char)*p)) p++;
        }
        if (*p == '-') {
            sep = p;
        } else {
            return false;
        }
    }

    // Parse start (before separator)
    *has_start = false;
    *has_end = false;
    if (sep > spec) {
        char start_buf[64];
        size_t slen = (size_t)(sep - spec);
        if (slen >= sizeof(start_buf)) return false;
        memcpy(start_buf, spec, slen);
        start_buf[slen] = '\0';
        if (!parse_offset_value(start_buf, start)) return false;
        *has_start = true;
    }

    // Parse end (after separator)
    const char *end_str = sep + 1;
    if (*end_str != '\0') {
        if (!parse_offset_value(end_str, end)) return false;
        *has_end = true;
    }

    return true;
}

// Check if string matches positional range pattern
static bool is_positional_range(const char *s) {
    if (!s || !*s || s[0] == '-') return false;
    // Must contain a hyphen that's not the first character
    const char *p = s;
    if (p[0] == '0' && (p[1] == 'x' || p[1] == 'X')) {
        p += 2;
        while (*p && isxdigit((unsigned char)*p)) p++;
    } else if (isdigit((unsigned char)*p)) {
        while (*p && isdigit((unsigned char)*p)) p++;
    } else {
        return false;
    }
    return *p == '-';
}

// Parse command line options
static options_t parse_options(int argc, char *argv[]) {
    options_t opts = {
        .decode_mode = false,
        .passthrough_mode = false,
        .format_mode = false,
        .help_mode = false,
        .about_mode = false,
        .spaces_mode = false,
        .tabs_mode = false,
        .crlf_mode = false,
        .strip_whitespace = false,
        .preserve_chars = "",
        .format_group = 8,
        .format_groups_per_line = 10,
        .mappings_mode = MAPPINGS_NONE,
        .input_file = NULL,
        .has_range_start = false,
        .has_range_end = false,
        .range_start = 0,
        .range_end = 0,
        .no_double_encode_check = false,
        .hexlike_mode = false
    };

    for (int i = 1; i < argc; i++) {
        char *arg = argv[i];

        if (strcmp(arg, "--") == 0) {
            if (i + 1 < argc) {
                if (opts.input_file) {
                    fprintf(stderr, "Error: Multiple input files specified\n");
                    exit(1);
                }
                opts.input_file = argv[++i];
            }
            break;
        }

        if (arg[0] != '-' || strcmp(arg, "-") == 0) {
            if (is_positional_range(arg)) {
                bool hs, he;
                int64_t sv, ev;
                if (parse_range_spec(arg, &hs, &sv, &he, &ev)) {
                    if (hs) { opts.has_range_start = true; opts.range_start = sv; }
                    if (he) { opts.has_range_end = true; opts.range_end = ev; }
                    continue;
                }
            }
            if (opts.input_file) {
                fprintf(stderr, "Error: Multiple input files specified (%s)\n", arg);
                exit(1);
            }
            opts.input_file = arg;
            continue;
        }

        if (arg[1] == '-') {
            const char *name = arg + 2;
            if (codec_option(&opts, name)) continue;
            const char *eq = strchr(name, '=');
            size_t name_len = eq ? (size_t)(eq - name) : strlen(name);
            const char *value = eq ? eq + 1 : NULL;

            if (long_option_equals(name, name_len, "decode")) {
                opts.decode_mode = true;
            } else if (long_option_equals(name, name_len, "strict")) {
                opts.strict = true;
            } else if (long_option_equals(name, name_len, "ndjson-stderr")) {
                /* Enabled before parsing so argument errors are JSON too. */
            } else if (long_option_equals(name, name_len, "passthrough")) {
                opts.passthrough_mode = true;
            } else if (long_option_equals(name, name_len, "spaces")) {
                opts.spaces_mode = true;
            } else if (long_option_equals(name, name_len, "tabs")) {
                opts.tabs_mode = true;
            } else if (long_option_equals(name, name_len, "crlf")) {
                opts.crlf_mode = true;
            } else if (long_option_equals(name, name_len, "strip-whitespace")) {
                opts.strip_whitespace = true;
            } else if (long_option_equals(name, name_len, "range")) {
                if (value && value[0] != '\0') {
                    bool hs, he;
                    int64_t sv, ev;
                    if (!parse_range_spec(value, &hs, &sv, &he, &ev)) {
                        fprintf(stderr, "Error: Invalid range specification: %s\n", value);
                        exit(1);
                    }
                    if (hs) { opts.has_range_start = true; opts.range_start = sv; }
                    if (he) { opts.has_range_end = true; opts.range_end = ev; }
                } else if (i + 1 < argc) {
                    i++;
                    bool hs, he;
                    int64_t sv, ev;
                    if (!parse_range_spec(argv[i], &hs, &sv, &he, &ev)) {
                        fprintf(stderr, "Error: Invalid range specification: %s\n", argv[i]);
                        exit(1);
                    }
                    if (hs) { opts.has_range_start = true; opts.range_start = sv; }
                    if (he) { opts.has_range_end = true; opts.range_end = ev; }
                } else {
                    fprintf(stderr, "Error: --range requires an argument\n");
                    exit(1);
                }
            } else if (long_option_equals(name, name_len, "start")) {
                if (value && value[0] != '\0') {
                    if (!parse_offset_value(value, &opts.range_start)) {
                        fprintf(stderr, "Error: Invalid start offset: %s\n", value);
                        exit(1);
                    }
                    opts.has_range_start = true;
                } else if (i + 1 < argc) {
                    i++;
                    if (!parse_offset_value(argv[i], &opts.range_start)) {
                        fprintf(stderr, "Error: Invalid start offset: %s\n", argv[i]);
                        exit(1);
                    }
                    opts.has_range_start = true;
                } else {
                    fprintf(stderr, "Error: --start requires an argument\n");
                    exit(1);
                }
            } else if (long_option_equals(name, name_len, "end")) {
                if (value && value[0] != '\0') {
                    if (!parse_offset_value(value, &opts.range_end)) {
                        fprintf(stderr, "Error: Invalid end offset: %s\n", value);
                        exit(1);
                    }
                    opts.has_range_end = true;
                } else if (i + 1 < argc) {
                    i++;
                    if (!parse_offset_value(argv[i], &opts.range_end)) {
                        fprintf(stderr, "Error: Invalid end offset: %s\n", argv[i]);
                        exit(1);
                    }
                    opts.has_range_end = true;
                } else {
                    fprintf(stderr, "Error: --end requires an argument\n");
                    exit(1);
                }
            } else if (long_option_equals(name, name_len, "preserve-whitespace")) {
                opts.spaces_mode = true;
                opts.tabs_mode = true;
                opts.crlf_mode = true;
            } else if (long_option_equals(name, name_len, "preserve")) {
                if (value && value[0] != '\0') {
                    strncpy(opts.preserve_chars, value, sizeof(opts.preserve_chars) - 1);
                    opts.preserve_chars[sizeof(opts.preserve_chars) - 1] = '\0';
                } else {
                    fprintf(stderr, "Error: --preserve requires a value (e.g., --preserve=abc)\n");
                    exit(1);
                }
            } else if (long_option_equals(name, name_len, "format")) {
                if (value && value[0] != '\0') {
                    parse_format_spec(&opts, value);
                } else {
                    opts.format_mode = true;
                }
            } else if (long_option_equals(name, name_len, "mappings")) {
                set_mappings_mode(&opts, MAPPINGS_TABLE);
            } else if (long_option_equals(name, name_len, "mappings-json")) {
                set_mappings_mode(&opts, MAPPINGS_JSON);
            } else if (long_option_equals(name, name_len, "mappings-csv")) {
                set_mappings_mode(&opts, MAPPINGS_CSV);
            } else if (long_option_equals(name, name_len, "no-double-encode-check")) {
                opts.no_double_encode_check = true;
            } else if (long_option_equals(name, name_len, "hexlike")) {
                opts.hexlike_mode = true;
            } else if (long_option_equals(name, name_len, "container")) {
                opts.container_mode = true;
            } else if (long_option_equals(name, name_len, "about")) {
                opts.about_mode = true;
            } else if (long_option_equals(name, name_len, "help")) {
                opts.help_mode = true;
            } else {
                fprintf(stderr, "Unknown option: --%.*s\n", (int)name_len, name);
                exit(1);
            }
            continue;
        }

        size_t pos = 1;
        while (arg[pos] != '\0') {
            char opt = arg[pos];
            switch (opt) {
                case 'd':
                    opts.decode_mode = true;
                    pos++;
                    break;
                case 'p':
                    opts.passthrough_mode = true;
                    pos++;
                    break;
                case 's':
                    opts.spaces_mode = true;
                    pos++;
                    break;
                case 't':
                    opts.tabs_mode = true;
                    pos++;
                    break;
                case 'n':
                    opts.crlf_mode = true;
                    pos++;
                    break;
                case 'w':
                    opts.spaces_mode = true;
                    opts.tabs_mode = true;
                    opts.crlf_mode = true;
                    pos++;
                    break;
                case 'S':
                    opts.strip_whitespace = true;
                    pos++;
                    break;
                case 'X':
                    opts.hexlike_mode = true;
                    pos++;
                    break;
                case 'C':
                    opts.container_mode = true;
                    pos++;
                    break;
                case 'P': {
                    if (arg[pos + 1] != '\0') {
                        const char *value = &arg[pos + 1];
                        strncpy(opts.preserve_chars, value, sizeof(opts.preserve_chars) - 1);
                        opts.preserve_chars[sizeof(opts.preserve_chars) - 1] = '\0';
                        pos = strlen(arg);
                    } else if (i + 1 < argc && argv[i + 1][0] != '-') {
                        const char *value = argv[++i];
                        strncpy(opts.preserve_chars, value, sizeof(opts.preserve_chars) - 1);
                        opts.preserve_chars[sizeof(opts.preserve_chars) - 1] = '\0';
                        pos = strlen(arg);
                    } else {
                        fprintf(stderr, "Error: -P requires a value\n");
                        exit(1);
                    }
                    break;
                }
                case 'h':
                    opts.help_mode = true;
                    pos++;
                    break;
                case 'f': {
                    if (arg[pos + 1] != '\0') {
                        const char *value = &arg[pos + 1];
                        pos = strlen(arg);
                        parse_format_spec(&opts, value);
                    } else {
                        opts.format_mode = true;
                        pos++;
                    }
                    break;
                }
                default:
                    fprintf(stderr, "Unknown option: -%c\n", opt);
                    exit(1);
            }
        }
    }

    return opts;
}

#endif
