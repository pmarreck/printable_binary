/*
 * PrintableBinary - Thin C wrapper for Zig FFI
 *
 * This is a minimal CLI that calls the Zig library via C FFI.
 * It handles argument parsing and I/O, delegating all encoding/decoding
 * to the Zig implementation.
 *
 * Build: Link against the Zig static library (libprintable_binary.a)
 */

#define _POSIX_C_SOURCE 200809L

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <unistd.h>
#endif
#include <ctype.h>
#include <errno.h>
#include <time.h>

#include "printable_binary.h"
#include "container_json.h"
#include "platform_identity.h"
#include "cli_diagnostics.h"
#define fprintf pb_cli_fprintf
#define perror pb_cli_perror

#include "ffi_options.h"

static bool env_var_truthy(const char *value) {
    if (!value || !*value) return false;
    while (*value && isspace((unsigned char)*value)) value++;
    if (!*value) return false;
    if (*value == '1') return true;
    char lower[8] = {0};
    for (int i = 0; i < 7 && value[i]; i++) {
        lower[i] = (char)tolower((unsigned char)value[i]);
    }
    return strcmp(lower, "true") == 0 || strcmp(lower, "yes") == 0;
}

/// Return a monotonic wall-clock timestamp for comparable CLI pipeline rates.
static double throughput_now_seconds(void) {
#if defined(_WIN32)
    static LARGE_INTEGER frequency;
    LARGE_INTEGER counter;
    if (frequency.QuadPart == 0) QueryPerformanceFrequency(&frequency);
    QueryPerformanceCounter(&counter);
    return (double)counter.QuadPart / (double)frequency.QuadPart;
#else
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) == 0) {
        return (double)ts.tv_sec + (double)ts.tv_nsec / 1000000000.0;
    }
    return (double)clock() / (double)CLOCKS_PER_SEC;
#endif
}

/// Emit input-byte throughput after output is flushed so UTF-8 expansion is explicit.
static void print_input_throughput(bool enabled, size_t input_bytes_read, double started_at) {
    if (!enabled) return;
    double elapsed = throughput_now_seconds() - started_at;
    if (elapsed < 0.0005) elapsed = 0.0005;
    double megabytes = (double)input_bytes_read / 1000000.0;
    fprintf(stderr, "Input throughput: %.2f MB read in %.3f s (%.2f MB/s)\n",
            megabytes, elapsed, megabytes / elapsed);
}


/* ASCII names for mappings output */
static const char *ascii_names[] = {
    "NUL","SOH","STX","ETX","EOT","ENQ","ACK","BEL",
    "BS","TAB","LF","VT","FF","CR","SO","SI",
    "DLE","DC1","DC2","DC3","DC4","NAK","SYN","ETB",
    "CAN","EM","SUB","ESC","FS","GS","RS","US",
    "SPACE"
};

static void print_mappings(int mode) {
    switch (mode) {
        case 1: /* table */
            printf("Byte   Dec   ASCII        Mapping\n");
            for (int i = 0; i < 256; i++) {
                const char *ascii = (i < 33) ? ascii_names[i] :
                                    (i == 127) ? "DEL" :
                                    (i < 128) ? "" : "";
                char ascii_buf[4] = {0};
                if (i >= 33 && i < 127) {
                    ascii_buf[0] = '\'';
                    ascii_buf[1] = (char)i;
                    ascii_buf[2] = '\'';
                }
                printf("0x%02X   %-5d %-12s %.*s\n", i, i,
                       (i >= 33 && i < 127) ? ascii_buf : ascii,
                       (int)pb_get_mapping_len((uint8_t)i), pb_get_mapping((uint8_t)i));
            }
            break;
        case 2: /* json */
            printf("[\n");
            for (int i = 0; i < 256; i++) {
                const char *ascii = (i < 33) ? ascii_names[i] :
                                    (i == 127) ? "DEL" : "";
                char ascii_esc[16] = {0};
                if (i >= 33 && i < 127) {
                    if (i == '"' || i == '\\') {
                        snprintf(ascii_esc, sizeof(ascii_esc), "\\%c", (char)i);
                    } else {
                        ascii_esc[0] = (char)i;
                    }
                } else {
                    strncpy(ascii_esc, ascii, sizeof(ascii_esc) - 1);
                }
                printf("  {\"byte\": %d, \"ascii\": \"%s\", \"mapping\": \"%.*s\"}%s\n",
                       i, ascii_esc,
                       (int)pb_get_mapping_len((uint8_t)i), pb_get_mapping((uint8_t)i),
                       (i < 255) ? "," : "");
            }
            printf("]\n");
            break;
        case 3: /* csv */
            printf("byte,hex,dec,ascii,mapping\n");
            for (int i = 0; i < 256; i++) {
                const char *ascii = (i < 33) ? ascii_names[i] :
                                    (i == 127) ? "DEL" : "";
                char ascii_buf[4] = {0};
                if (i >= 33 && i < 127) {
                    ascii_buf[0] = (char)i;
                }
                printf("%d,0x%02X,%d,\"%s\",\"%.*s\"\n", i, i, i,
                       (i >= 33 && i < 127) ? ascii_buf : ascii,
                       (int)pb_get_mapping_len((uint8_t)i), pb_get_mapping((uint8_t)i));
            }
            break;
    }
}

/* Read entire input into buffer */
static char *read_input(const char *filename, size_t *len_out) {
    FILE *fp = stdin;
    if (filename && strcmp(filename, "-") != 0) {
        fp = fopen(filename, "rb");
        if (!fp) {
            perror("Error opening file");
            exit(1);
        }
    }

    size_t capacity = 8192;
    size_t len = 0;
    char *buf = malloc(capacity);
    if (!buf) {
        fprintf(stderr, "Memory allocation failed\n");
        exit(1);
    }

    while (1) {
        size_t n = fread(buf + len, 1, capacity - len, fp);
        if (n == 0) {
            if (ferror(fp)) {
                perror("Error reading input");
                free(buf);
                if (fp != stdin) fclose(fp);
                exit(1);
            }
            break;
        }
        len += n;
        if (len >= capacity) {
            capacity *= 2;
            char *new_buf = realloc(buf, capacity);
            if (!new_buf) {
                free(buf);
                fprintf(stderr, "Memory allocation failed\n");
                exit(1);
            }
            buf = new_buf;
        }
    }

    if (fp != stdin) fclose(fp);
    *len_out = len;
    return buf;
}

int main(int argc, char *argv[]) {
    pb_cli_diagnostics_init(argc, argv);
    if (!pb_cli_diag.ndjson) pb_announce_debug_build();
    options_t opts = parse_options(argc, argv);
    if (!valid_codec_options(&opts, opts.preserve_chars != NULL)) return 1;
    if ((pb_cli_diag.ndjson && ((opts.passthrough_mode && !opts.decode_mode) || opts.container_mode || opts.hexlike_mode)) ||
        (opts.strict && (!opts.decode_mode || opts.container_mode || opts.hexlike_mode))) {
        fprintf(stderr, "Error: diagnostic/strict options require ordinary PB mode without passthrough\n");
        return 1;
    }
    if (opts.about_mode) {
        pb_print_about("C FFI");
        pb_cli_diag.complete = true;
        return 0;
    }
    const char *prog_name = argv[0] ? argv[0] : "printable-binary";
    bool stats_enabled = !pb_cli_diag.ndjson && !env_var_truthy(getenv("PRINTABLE_BINARY_MUTE_STATS"));

    if (getenv("PRINTABLE_BINARY_MAP") != NULL) {
        fprintf(stderr, "Warning: PRINTABLE_BINARY_MAP is ignored by the FFI build (compiled-in map); use the C, Lua, or Node build for custom maps.\n");
    }
    if (opts.help_mode) {
        pb_cli_diag.help = pb_cli_diag.ndjson;
        print_usage(prog_name);
        pb_cli_diag.complete = true;
        return 0;
    }

    if (opts.mappings_mode) {
        print_mappings(opts.mappings_mode);
        pb_cli_diag.complete = true;
        return 0;
    }

    /* Check for TTY without input file */
    if (!opts.input_file && isatty(STDIN_FILENO)) {
        print_usage(prog_name);
        return 0;
    }

    /* Measure the user-visible pipeline: input read, codec work, and output write. */
    double throughput_started_at = throughput_now_seconds();

    /* Read input */
    size_t input_len;
    char *input = read_input(opts.input_file, &input_len);
    size_t input_bytes_read = input_len;
    size_t input_base = 0;

    /* Apply byte range if specified (policy logic lives in Zig core) */
    if (opts.has_range_start || opts.has_range_end) {
        pb_range_result_t range = pb_apply_range(input_len,
            opts.has_range_start, opts.range_start,
            opts.has_range_end, opts.range_end);
        switch (range.warning) {
        case PB_RANGE_START_EXCEEDS:
            fprintf(stderr, "Warning: start offset %lld exceeds input size %zu\n",
                    (long long)(opts.has_range_start ? opts.range_start : 0), input_len);
            break;
        case PB_RANGE_EMPTY:
            fprintf(stderr, "Warning: start offset exceeds end offset, empty range\n");
            break;
        case PB_RANGE_END_CLAMPED:
            fprintf(stderr, "Warning: end offset %lld exceeds input size %zu, clamping to %zu\n",
                    (long long)(opts.has_range_end ? opts.range_end : 0), input_len, input_len - 1);
            break;
        case PB_RANGE_OK:
            break;
        }
        if (range.offset > 0) {
            memmove(input, input + range.offset, range.length);
        }
        input_len = range.length;
        input_base = range.offset;
    }

    if (opts.container_mode) {
        /* Only --spaces is honored in container mode; --tabs/--crlf/-w/--preserve
         * would put raw tab/CR/LF (or arbitrary chars) into the JSON value, breaking
         * single-line-JSON validity and the tab/CR/LF-stripping transport-resistance. */
        if (opts.tabs_mode || opts.crlf_mode || (opts.preserve_chars && opts.preserve_chars[0] != '\0')) {
            fprintf(stderr, "Error: --tabs/--crlf/-w/--preserve are not supported with --container (only --spaces is honored; other whitespace stays encoded)\n");
            free(input); return 1;
        }
        if (opts.decode_mode) {
            size_t dlen;
            const char *draw = cj_get_string(input, input_len, "data", &dlen);
            if (!draw) { fprintf(stderr, "Error: not a printable-binary-file container (missing 'data')\n"); free(input); return 1; }
            /* Flagless crc-probe: no schema flag records whether --spaces was used; the
             * crc32_encoded oracle disambiguates. Try keeping literal spaces (DATA in a
             * --spaces container); if the crc mismatches, strip them as transport noise. */
            size_t clen;
            char *clean = cj_canonical(draw, dlen, &clen, 1);
            unsigned int decode_flags = PB_DECODE_SPACES_MODE;
            size_t celen;
            const char *ce = cj_get_string(input, input_len, "crc32_encoded", &celen);
            if (ce) {
                char hx[9]; snprintf(hx, 9, "%08x", pb_crc32(clean, clen));
                if (celen != 8 || memcmp(hx, ce, 8) != 0) {
                    size_t slen;
                    char *stripped = cj_canonical(draw, dlen, &slen, 0);
                    char hs[9]; snprintf(hs, 9, "%08x", pb_crc32(stripped, slen));
                    if (celen == 8 && memcmp(hs, ce, 8) == 0) {
                        /* Literal spaces were noise. If the space glyph is ALSO present, the
                         * payload mixed real (glyph) spaces with formatting spaces -> warn. */
                        const char *sg = pb_get_mapping(' ');
                        size_t sglen = pb_get_mapping_len(' ');
                        if (sg && cj_contains(clean, clen, sg, sglen)) {
                            fprintf(stderr, "Warning: literal spaces in container data were assumed to be ignorable formatting because the space glyph %.*s was also present; stripping them\n", (int)sglen, sg);
                        }
                        free(clean);
                        clean = stripped;
                        clen = slen;
                        decode_flags = 0;
                    } else {
                        free(stripped); free(clean); free(input);
                        fprintf(stderr, "Error: container crc32_encoded mismatch (data corrupted)\n");
                        return 1;
                    }
                }
            }
            pb_ffi_result_t dr = pb_decode(clean, clen, decode_flags);
            free(clean);
            if (dr.error_code) { free(input); fprintf(stderr, "Error: container decode failed\n"); return 1; }
            size_t colen;
            const char *co = cj_get_string(input, input_len, "crc32", &colen);
            if (co) {
                char hx[9]; snprintf(hx, 9, "%08x", pb_crc32(dr.data, dr.len));
                if (colen != 8 || memcmp(hx, co, 8) != 0) { pb_free(dr.data, dr.len); free(input); fprintf(stderr, "Error: container crc32 mismatch (decoded data corrupted)\n"); return 1; }
            }
            fwrite(dr.data, 1, dr.len, stdout);
            fflush(stdout);
            print_input_throughput(stats_enabled, input_bytes_read, throughput_started_at);
            pb_free(dr.data, dr.len);
            free(input);
            return 0;
        } else {
            unsigned int encode_flags = opts.spaces_mode ? PB_ENCODE_PRESERVE_SPACES : 0;
            pb_ffi_result_t er = pb_encode(input, input_len, encode_flags, NULL, 0);
            if (er.error_code) { free(input); fprintf(stderr, "Error: container encode failed\n"); return 1; }
            size_t clen;
            char *clean = cj_canonical(er.data, er.len, &clen, opts.spaces_mode ? 1 : 0);
            char crc_orig[9], crc_enc[9];
            snprintf(crc_orig, 9, "%08x", pb_crc32(input, input_len));
            snprintf(crc_enc, 9, "%08x", pb_crc32(clean, clen));
            free(clean);
            const char *fname = (opts.input_file && strcmp(opts.input_file, "-") != 0) ? cj_basename(opts.input_file) : "";
            printf("{\n  \"format\": \"printable-binary-file\",\n  \"version\": 1,\n  \"filename\": \"");
            cj_fputs_escaped(stdout, fname, strlen(fname));
            printf("\",\n  \"byte_length\": %zu,\n  \"crc32\": \"%s\",\n  \"crc32_encoded\": \"%s\",\n  \"data\": \"", input_len, crc_orig, crc_enc);
            fwrite(er.data, 1, er.len, stdout);
            printf("\"\n}\n");
            fflush(stdout);
            print_input_throughput(stats_enabled, input_bytes_read, throughput_started_at);
            pb_free(er.data, er.len);
            free(input);
            return 0;
        }
    }


    size_t invalid_events = 0, invalid_bytes = 0, output_bytes = 0;
    if (opts.textual || opts.auto_decode) {
        if (convert_v1(&opts, input, input_len, input_base, stats_enabled,
                       &invalid_events, &invalid_bytes, &output_bytes)) {
            free(input);
            return 1;
        }
    } else if (opts.decode_mode) {
        if (opts.passthrough_mode) {
            fprintf(stderr, "Warning: --passthrough ignored in decode mode\n");
        }

        if (stats_enabled) {
            fprintf(stderr, "Decoding mode: Input size is %zu bytes\n", input_len);
        }

        /* Warn about spaces after newlines in spaces + strip-whitespace mode */
        if (opts.spaces_mode && opts.strip_whitespace) {
            char prev1 = 0, prev2 = 0;
            for (size_t i = 0; i < input_len; i++) {
                char c = input[i];
                if (c == ' ' && prev1 == ' ' && (prev2 == '\n' || prev2 == '\r')) {
                    fprintf(stderr, "Warning: spaces after newline are treated as data in --spaces mode\n");
                    break;
                }
                prev2 = prev1;
                prev1 = c;
            }
        }

        /* Build decode flags */
        unsigned int flags = PB_DECODE_NONE;
        if (opts.spaces_mode) flags |= PB_DECODE_SPACES_MODE;
        if (opts.strip_whitespace) flags |= PB_DECODE_STRIP_WS;

        pb_ffi_result_t result;
        if (opts.hexlike_mode) result = pb_hexlike_decode(input, input_len, opts.spaces_mode ? 1 : 0);
        else {
            pb_decode_report_t report = pb_decode_report(input, input_len, flags, input_base, pb_cli_event, stderr);
            result = report.output;
            invalid_events = report.invalid_events; invalid_bytes = report.invalid_bytes;
        }
        if (result.error_code != 0 || !result.data) {
            fprintf(stderr, "Decode error\n");
            free(input);
            return 1;
        }

        if (stats_enabled) {
            fprintf(stderr, "Decoded result size: %zu bytes\n", result.len);
        }

        if (!opts.strict || invalid_events == 0) output_bytes = fwrite(result.data, 1, result.len, stdout);
        pb_free(result.data, result.len);
    } else {
        /* Encode mode */

        /* Check for double-encoding */
        if (!opts.no_double_encode_check) {
            pb_double_encode_info_t de_info = pb_detect_double_encode(input, input_len, 0.05f);
            if (de_info.detected) {
                fprintf(stderr,
                    "Warning: Input appears to already be printable-binary encoded (%.1f%% detection).\n"
                    "         Use --no-double-encode-check to suppress this warning.\n",
                    de_info.confidence * 100.0f);
            }
        }

        if (opts.passthrough_mode) {
            fwrite(input, 1, input_len, stdout);
        }

        /* Build encode flags */
        unsigned int flags = PB_ENCODE_NONE;
        if (opts.spaces_mode) flags |= PB_ENCODE_PRESERVE_SPACES;
        if (opts.tabs_mode) flags |= PB_ENCODE_PRESERVE_TABS;
        if (opts.crlf_mode) flags |= PB_ENCODE_PRESERVE_CRLF;

        size_t preserve_len = opts.preserve_chars ? strlen(opts.preserve_chars) : 0;
        pb_ffi_result_t result = opts.hexlike_mode
            ? pb_hexlike_encode(input, input_len, opts.spaces_mode ? 1 : 0)
            : pb_encode(input, input_len, flags, opts.preserve_chars, preserve_len);
        if (result.error_code != 0 || !result.data) {
            fprintf(stderr, "Encode error\n");
            free(input);
            return 1;
        }

        char *output = result.data;
        size_t output_len = result.len;
        pb_ffi_result_t formatted = {0};

        if (opts.format_mode) {
            formatted = pb_format(result.data, result.len,
                                  (size_t)opts.format_group,
                                  (size_t)opts.format_groups_per_line,
                                  opts.spaces_mode ? 1 : 0);
            if (formatted.error_code == 0 && formatted.data) {
                output = formatted.data;
                output_len = formatted.len;
            }
        }

        if (stats_enabled) {
            fprintf(stderr, "Encoded %zu bytes of input to %zu bytes\n",
                    input_len, output_len);
        }

        if (opts.passthrough_mode) {
            fwrite(output, 1, output_len, stderr);
        } else {
            output_bytes = fwrite(output, 1, output_len, stdout);
        }

        pb_free(result.data, result.len);
        if (formatted.data) {
            pb_free(formatted.data, formatted.len);
        }
    }

    if (fflush(stdout) != 0 || ferror(stdout)) {
        fprintf(stderr, "Error: writing decoded/encoded output failed\n");
        free(input);
        if (opts.preserve_chars) free(opts.preserve_chars);
        return 1;
    }
    fflush(stderr);
    print_input_throughput(stats_enabled, input_bytes_read, throughput_started_at);
    int diagnostic_status = pb_cli_summary(invalid_events, invalid_bytes, input_bytes_read, output_bytes, throughput_now_seconds() - throughput_started_at);
    free(input);
    if (opts.preserve_chars) free(opts.preserve_chars);
    if (diagnostic_status) return 1;
    return invalid_events < 255 ? (int)invalid_events : 255;
}
