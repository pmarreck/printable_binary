#ifndef PB_FFI_OPTIONS_H
#define PB_FFI_OPTIONS_H
/* Program options */
typedef struct {
    bool decode_mode;
    bool passthrough_mode;
    bool spaces_mode;
    bool tabs_mode;
    bool crlf_mode;
    bool strip_whitespace;
    bool hexlike_mode;
    bool format_mode;
    bool help_mode;
    bool about_mode;
    int format_group;
    int format_groups_per_line;
    int mappings_mode; /* 0=none, 1=table, 2=json, 3=csv */
    char *preserve_chars;
    char *input_file;
    bool has_range_start;
    bool has_range_end;
    int64_t range_start;
    int64_t range_end;
    bool no_double_encode_check;
    bool container_mode;
    bool strict;
    bool textual, auto_decode, raw_input, untagged;
} options_t;

#include "cli_textual.h"

static void print_usage(const char *name) {
    fprintf(stderr, "PrintableBinary (Zig core) - Encode binary data as printable UTF-8\n\n");
    fprintf(stderr, "Usage: %s [options] [file]\n", name);
    fprintf(stderr, "Options:\n");
    fprintf(stderr, "  -d, --decode       Decode mode (default is encode mode)\n");
    print_textual_usage();
    fprintf(stderr, "  --strict           Withhold decoded output if input errors occur\n");
    fprintf(stderr, "  --ndjson-stderr    JSON input errors and final summary (raw PB mode)\n");
    fprintf(stderr, "  -p, --passthrough  Pass input to stdout unchanged, send encoded data to stderr\n");
    fprintf(stderr, "  -X, --hexlike      Hexlike mode (passthrough ASCII as-is, other bytes as \xce\x9f\xcf\x87-prefixed hex)\n");
    fprintf(stderr, "  -C, --container    Container mode: encode a file to a self-verifying .pbf.json\n");
    fprintf(stderr, "                     (keeps filename + crc32). With -d, decode a container back.\n");
    fprintf(stderr, "\nEncode options (preserve literal characters instead of encoding):\n");
    fprintf(stderr, "  -s, --spaces       Preserve literal spaces\n");
    fprintf(stderr, "  -t, --tabs         Preserve literal tabs\n");
    fprintf(stderr, "  -n, --crlf         Preserve literal CR/LF\n");
    fprintf(stderr, "  -w, --preserve-whitespace  Shorthand for -stn\n");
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
    fprintf(stderr, "  -f[=NxM], --format[=NxM]   Format output in groups (default: 8x10)\n");
    fprintf(stderr, "  --mappings         Show the byte-to-character mapping table\n");
    fprintf(stderr, "  --mappings-json    Output mappings as JSON\n");
    fprintf(stderr, "  --mappings-csv     Output mappings as CSV\n");
    fprintf(stderr, "      --about        Print version and compilation target\n");
    fprintf(stderr, "  -h, --help         Show this help\n");
}

static void parse_format_spec(options_t *opts, const char *spec) {
    if (!spec || !*spec) {
        fprintf(stderr, "Error: --format requires a value like 8x10\n");
        exit(1);
    }
    while (*spec == '=' || isspace((unsigned char)*spec)) spec++;
    int group = 0, per_line = 0;
    if (sscanf(spec, "%dx%d", &group, &per_line) != 2 || group <= 0 || per_line <= 0) {
        fprintf(stderr, "Invalid format specification: %s\n", spec);
        exit(1);
    }
    opts->format_mode = true;
    opts->format_group = group;
    opts->format_groups_per_line = per_line;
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
    const char *sep = NULL;
    if (spec[0] == '-') {
        sep = spec;
    } else {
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
    const char *end_str = sep + 1;
    if (*end_str != '\0') {
        if (!parse_offset_value(end_str, end)) return false;
        *has_end = true;
    }
    return true;
}

static bool is_positional_range(const char *s) {
    if (!s || !*s || s[0] == '-') return false;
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

static options_t parse_options(int argc, char *argv[]) {
    options_t opts = {
        .decode_mode = false,
        .passthrough_mode = false,
        .spaces_mode = false,
        .tabs_mode = false,
        .crlf_mode = false,
        .strip_whitespace = false,
        .format_mode = false,
        .help_mode = false,
        .about_mode = false,
        .format_group = 8,
        .format_groups_per_line = 10,
        .mappings_mode = 0,
        .preserve_chars = NULL,
        .input_file = NULL,
        .has_range_start = false,
        .has_range_end = false,
        .range_start = 0,
        .range_end = 0,
        .no_double_encode_check = false
    };

    for (int i = 1; i < argc; i++) {
        char *arg = argv[i];

        if (strcmp(arg, "--") == 0) {
            if (i + 1 < argc) opts.input_file = argv[++i];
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
                fprintf(stderr, "Error: Multiple input files\n");
                exit(1);
            }
            opts.input_file = arg;
            continue;
        }

        if (arg[1] == '-') {
            /* Long options */
            const char *name = arg + 2;
            if (codec_option(&opts, name)) continue;
            if (strncmp(name, "format=", 7) == 0) {
                parse_format_spec(&opts, name + 7);
            } else if (strncmp(name, "preserve=", 9) == 0) {
                free(opts.preserve_chars);
                opts.preserve_chars = strdup(name + 9);
            } else if (strcmp(name, "decode") == 0) {
                opts.decode_mode = true;
            } else if (strcmp(name, "strict") == 0) {
                opts.strict = true;
            } else if (strcmp(name, "ndjson-stderr") == 0) {
                /* Enabled before parsing so argument errors are JSON too. */
            } else if (strcmp(name, "passthrough") == 0) {
                opts.passthrough_mode = true;
            } else if (strcmp(name, "hexlike") == 0) {
                opts.hexlike_mode = true;
            } else if (strcmp(name, "container") == 0) {
                opts.container_mode = true;
            } else if (strcmp(name, "spaces") == 0) {
                opts.spaces_mode = true;
            } else if (strcmp(name, "tabs") == 0) {
                opts.tabs_mode = true;
            } else if (strcmp(name, "crlf") == 0) {
                opts.crlf_mode = true;
            } else if (strcmp(name, "preserve-whitespace") == 0) {
                opts.spaces_mode = opts.tabs_mode = opts.crlf_mode = true;
            } else if (strcmp(name, "strip-whitespace") == 0) {
                opts.strip_whitespace = true;
            } else if (strcmp(name, "range") == 0) {
                if (i + 1 < argc) {
                    bool hs, he;
                    int64_t sv, ev;
                    if (!parse_range_spec(argv[++i], &hs, &sv, &he, &ev)) {
                        fprintf(stderr, "Error: Invalid range specification: %s\n", argv[i]);
                        exit(1);
                    }
                    if (hs) { opts.has_range_start = true; opts.range_start = sv; }
                    if (he) { opts.has_range_end = true; opts.range_end = ev; }
                } else {
                    fprintf(stderr, "Error: --range requires an argument\n");
                    exit(1);
                }
            } else if (strncmp(name, "range=", 6) == 0) {
                bool hs, he;
                int64_t sv, ev;
                if (!parse_range_spec(name + 6, &hs, &sv, &he, &ev)) {
                    fprintf(stderr, "Error: Invalid range specification: %s\n", name + 6);
                    exit(1);
                }
                if (hs) { opts.has_range_start = true; opts.range_start = sv; }
                if (he) { opts.has_range_end = true; opts.range_end = ev; }
            } else if (strcmp(name, "start") == 0) {
                if (i + 1 < argc) {
                    if (!parse_offset_value(argv[++i], &opts.range_start)) {
                        fprintf(stderr, "Error: Invalid start offset: %s\n", argv[i]);
                        exit(1);
                    }
                    opts.has_range_start = true;
                } else {
                    fprintf(stderr, "Error: --start requires an argument\n");
                    exit(1);
                }
            } else if (strncmp(name, "start=", 6) == 0) {
                if (!parse_offset_value(name + 6, &opts.range_start)) {
                    fprintf(stderr, "Error: Invalid start offset: %s\n", name + 6);
                    exit(1);
                }
                opts.has_range_start = true;
            } else if (strcmp(name, "end") == 0) {
                if (i + 1 < argc) {
                    if (!parse_offset_value(argv[++i], &opts.range_end)) {
                        fprintf(stderr, "Error: Invalid end offset: %s\n", argv[i]);
                        exit(1);
                    }
                    opts.has_range_end = true;
                } else {
                    fprintf(stderr, "Error: --end requires an argument\n");
                    exit(1);
                }
            } else if (strncmp(name, "end=", 4) == 0) {
                if (!parse_offset_value(name + 4, &opts.range_end)) {
                    fprintf(stderr, "Error: Invalid end offset: %s\n", name + 4);
                    exit(1);
                }
                opts.has_range_end = true;
            } else if (strcmp(name, "no-double-encode-check") == 0) {
                opts.no_double_encode_check = true;
            } else if (strcmp(name, "format") == 0) {
                opts.format_mode = true;
            } else if (strcmp(name, "mappings") == 0) {
                opts.mappings_mode = 1;
            } else if (strcmp(name, "mappings-json") == 0) {
                opts.mappings_mode = 2;
            } else if (strcmp(name, "mappings-csv") == 0) {
                opts.mappings_mode = 3;
            } else if (strcmp(name, "about") == 0) {
                opts.about_mode = true;
            } else if (strcmp(name, "help") == 0) {
                opts.help_mode = true;
            } else {
                fprintf(stderr, "Unknown option: --%s\n", name);
                exit(1);
            }
        } else {
            /* Short options */
            for (size_t j = 1; arg[j]; j++) {
                switch (arg[j]) {
                    case 'd': opts.decode_mode = true; break;
                    case 'p': opts.passthrough_mode = true; break;
                    case 'X': opts.hexlike_mode = true; break;
                    case 'C': opts.container_mode = true; break;
                    case 's': opts.spaces_mode = true; break;
                    case 't': opts.tabs_mode = true; break;
                    case 'n': opts.crlf_mode = true; break;
                    case 'w': opts.spaces_mode = opts.tabs_mode = opts.crlf_mode = true; break;
                    case 'S': opts.strip_whitespace = true; break;
                    case 'h': opts.help_mode = true; break;
                    case 'f':
                        if (arg[j + 1]) {
                            parse_format_spec(&opts, arg + j + 1);
                            j = strlen(arg) - 1;
                        } else {
                            opts.format_mode = true;
                        }
                        break;
                    case 'P':
                        if (arg[j + 1]) {
                            free(opts.preserve_chars);
                            opts.preserve_chars = strdup(arg + j + 1);
                            j = strlen(arg) - 1;
                        } else if (i + 1 < argc) {
                            free(opts.preserve_chars);
                            opts.preserve_chars = strdup(argv[++i]);
                        } else {
                            fprintf(stderr, "Error: -P requires a value\n");
                            exit(1);
                        }
                        break;
                    default:
                        fprintf(stderr, "Unknown option: -%c\n", arg[j]);
                        exit(1);
                }
            }
        }
    }
    return opts;
}

#endif
