#if defined(__COSMOPOLITAN__) && !defined(_COSMO_SOURCE)
/* Expose Cosmopolitan's runtime OS accessors before system headers. */
#define _COSMO_SOURCE
#endif
#define _POSIX_C_SOURCE 200809L
/*
 * PrintableBinary C Implementation
 * High-performance C version of the printable_binary tool
 * Encodes binary data into human-readable UTF-8 and decodes it back
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>
#if defined(_WIN32)
#include <windows.h>
#include <psapi.h>
#else
#include <unistd.h>
#endif
#include <time.h>
#if defined(__APPLE__)
#include <mach/mach.h>
#endif
#include <sys/stat.h>
#include <ctype.h>
#include <errno.h>

#include "character_map_embedded.h"
#include "printable_binary.h"
#include "container_json.h"
#include "platform_identity.h"
#include "cli_diagnostics.h"
#define fprintf pb_cli_fprintf
#define perror pb_cli_perror

#ifdef __EMSCRIPTEN__
// Standalone WASM builds shouldn't depend on host-provided env functions.
__attribute__((used)) void emscripten_notify_memory_growth(int memory_index) {
    (void)memory_index;
}
#endif

static bool env_var_truthy(const char *value) {
    if (!value) {
        return false;
    }

    while (*value && isspace((unsigned char)*value)) {
        value++;
    }

    size_t len = strlen(value);
    while (len > 0 && isspace((unsigned char)value[len - 1])) {
        len--;
    }

    if (len == 0) {
        return false;
    }

    if (len == 1 && value[0] == '1') {
        return true;
    }

    if (len >= 8) {
        return false;
    }

    char lowered[8];
    for (size_t i = 0; i < len; i++) {
        lowered[i] = (char)tolower((unsigned char)value[i]);
    }
    lowered[len] = '\0';

    return (strcmp(lowered, "true") == 0 || strcmp(lowered, "yes") == 0);
}

#define MAX_UTF8_BYTES 4
#define INITIAL_BUFFER_SIZE 8192
#define BUFFER_GROW_FACTOR 2
#define STACK_BUFFER_SIZE 4096

// UTF-8 encoding structure
typedef struct {
    uint8_t bytes[MAX_UTF8_BYTES];
    uint8_t length;
} utf8_sequence_t;

// Global encoding and decoding tables
static utf8_sequence_t *encode_table;

typedef struct {
    uint64_t key;
    uint8_t value;
} decode_entry_t;

static decode_entry_t decode_entries[256];
static size_t decode_entry_count = 0;
/* O(1) decode lookups for 1- and 2-byte glyphs (-1 = no mapping). */
static int16_t decode_1byte[256];
static int16_t decode_2byte[32][64];

// High-confidence set for double-encoding detection.
// A byte is high-confidence if its PB glyph differs from the raw byte.
static bool high_confidence_set[256];

#include "c_options.h"
#include "c_io.h"
#include "c_tables.h"
#include "c_codec.h"
#include "c_ffi.h"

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


#ifndef PRINTABLE_BINARY_NO_MAIN
/* CLI-only leak-test support: the WASM build excludes the buffer_free/CLI path. */
#ifndef __EMSCRIPTEN__
/* ---- memory-leak suite support (driven by tests/leak_test via --leak-seconds) ---- */
static long pb_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000L + ts.tv_nsec / 1000000L;
}
static long pb_rss_kb(void) {
#if defined(__APPLE__)
    mach_task_basic_info_data_t info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
    return (long)(info.resident_size / 1024);
#elif defined(_WIN32)
    PROCESS_MEMORY_COUNTERS pmc;
    if (!GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc))) return -1;
    return (long)(pmc.WorkingSetSize / 1024);
#else
    FILE *f = fopen("/proc/self/statm", "r");
    if (!f) return -1;
    long total = 0, resident = 0;
    int n = fscanf(f, "%ld %ld", &total, &resident);
    fclose(f);
    return n == 2 ? resident * (sysconf(_SC_PAGESIZE) / 1024) : -1;
#endif
}
/* Time-bounded encode/decode loop that self-reports RSS, so the leak suite can
 * watch the C standalone's buffer_t alloc/free path for growth over time. */
static void run_leak_loop(long seconds) {
    if (seconds <= 0) seconds = 8;
    long start = pb_now_ms(), deadline = start + seconds * 1000L, last = start;
    static uint8_t buf[8192];
    uint64_t rng = 0x9E3779B97F4A7C15ULL;
    options_t opts;
    memset(&opts, 0, sizeof opts);
    printf("RSS %ld\n", pb_rss_kb());
    fflush(stdout);
    for (long i = 0;; i++) {
        if ((i & 0x3FF) == 0) {
            long t = pb_now_ms();
            if (t >= deadline) break;
            if (t - last >= 100) { printf("RSS %ld\n", pb_rss_kb()); fflush(stdout); last = t; }
        }
        rng = rng * 6364136223846793005ULL + 1442695040888963407ULL;
        size_t len = (size_t)((rng >> 33) % (sizeof(buf) + 1));
        for (size_t k = 0; k < len; k++) { rng = rng * 6364136223846793005ULL + 1442695040888963407ULL; buf[k] = (uint8_t)(rng >> 33); }
        buffer_t enc = encode_data(buf, len, &opts);
        buffer_t dec = decode_data((uint8_t *)enc.data, enc.size, false);
        buffer_free(&dec);
        buffer_free(&enc);
    }
    printf("RSS %ld\n", pb_rss_kb());
    fflush(stdout);
}
#endif /* !__EMSCRIPTEN__ */

int main(int argc, char *argv[]) {
    pb_cli_diagnostics_init(argc, argv);
    if (!pb_cli_diag.ndjson) pb_announce_debug_build();
#ifndef __EMSCRIPTEN__
    // Leak-test mode (tests/leak_test): long-lived encode/decode loop, then exit.
    for (int ai = 1; ai < argc; ai++) {
        if (strcmp(argv[ai], "--leak-seconds") == 0 && ai + 1 < argc) {
            init_tables(argv[0]);
            run_leak_loop(atol(argv[ai + 1]));
            return 0;
        }
    }
#endif /* !__EMSCRIPTEN__ */
    // Parse command line options first (needed for help/usage)
    options_t opts = parse_options(argc, argv);
    if (!valid_codec_options(&opts)) return 1;
    if ((pb_cli_diag.ndjson && ((opts.passthrough_mode && !opts.decode_mode) || opts.container_mode || opts.hexlike_mode)) ||
        (opts.strict && (!opts.decode_mode || opts.container_mode || opts.hexlike_mode))) {
        fprintf(stderr, "Error: diagnostic/strict options require ordinary PB mode without passthrough\n");
        return 1;
    }
#ifdef __EMSCRIPTEN__
    if (getenv("PB_WASM_PROBE")) {
        pb_cli_diag.complete = true;
        if (!opts.help_mode && !opts.about_mode && !opts.mappings_mode &&
            opts.input_file && strcmp(opts.input_file, "-")) {
            for (int i = 1; i < argc; i++) {
                if (opts.input_file == argv[i]) { printf("%d", i); return 0; }
            }
            return 1;
        }
        return 0;
    }
#endif
    if (opts.about_mode) {
#if defined(__COSMOPOLITAN__)
        pb_print_about("APE");
#elif defined(__EMSCRIPTEN__)
        pb_print_about("WASM");
#else
        pb_print_about("C");
#endif
        pb_cli_diag.complete = true;
        return 0;
    }
    const char *program_display_name = resolve_program_name(argv[0]);
    bool stats_enabled = !pb_cli_diag.ndjson && !env_var_truthy(getenv("PRINTABLE_BINARY_MUTE_STATS"));

    // Initialize encoding/decoding tables (after options so argv[0] is available)
    init_tables(argv[0]);

    if (opts.help_mode) {
        pb_cli_diag.help = pb_cli_diag.ndjson;
        print_usage(program_display_name);
        pb_cli_diag.complete = true;
        return 0;
    }

    if (opts.mappings_mode != MAPPINGS_NONE) {
        print_mappings(opts.mappings_mode);
        pb_cli_diag.complete = true;
        return 0;
    }

    // Check for terminal input when no file specified
    if (!opts.input_file && isatty(STDIN_FILENO)) {
        print_usage(program_display_name);
        return 0;
    }

    // Measure the user-visible pipeline: input read, codec work, and output write.
    double throughput_started_at = throughput_now_seconds();

    // Read input
    const char *input_path = opts.input_file;
#ifdef __EMSCRIPTEN__
    if (getenv("PB_WASM_INPUT")) input_path = NULL;
#endif
    buffer_t input = read_file(input_path);
    size_t input_bytes_read = input.size;
    size_t input_base = 0, invalid_events = 0, invalid_bytes = 0, output_bytes = 0;

    // Apply byte range if specified
    if (opts.has_range_start || opts.has_range_end) {
        pb_range_result_t range = pb_apply_range(input.size, opts.has_range_start, opts.range_start,
                                                 opts.has_range_end, opts.range_end);
        if (range.warning == PB_RANGE_START_EXCEEDS) {
            fprintf(stderr, "Warning: start offset %lld exceeds input size %zu\n",
                    (long long)opts.range_start, input.size);
        } else if (range.warning == PB_RANGE_EMPTY) {
            fprintf(stderr, "Warning: start offset exceeds end offset, empty range\n");
        } else if (range.warning == PB_RANGE_END_CLAMPED) {
            fprintf(stderr, "Warning: end offset %lld exceeds input size %zu, clamping to %zu\n",
                    (long long)opts.range_end, input.size, input.size - 1);
        }
        if (range.offset) memmove(input.data, input.data + range.offset, range.length);
        input.size = range.length;
        input_base = range.offset;
    }

    if (opts.container_mode) {
        /* Only --spaces is honored in container mode; --tabs/--crlf/-w/--preserve
         * would put raw tab/CR/LF (or arbitrary chars) into the JSON value, breaking
         * single-line-JSON validity and the tab/CR/LF-stripping transport-resistance. */
        if (opts.tabs_mode || opts.crlf_mode || opts.preserve_chars[0] != '\0') {
            fprintf(stderr, "Error: --tabs/--crlf/-w/--preserve are not supported with --container (only --spaces is honored; other whitespace stays encoded)\n");
            return 1;
        }
        if (opts.decode_mode) {
            size_t dlen;
            const char *draw = cj_get_string(input.data, input.size, "data", &dlen);
            if (!draw) { fprintf(stderr, "Error: not a printable-binary-file container (missing 'data')\n"); return 1; }
            /* Flagless crc-probe: no schema flag records whether --spaces was used; the
             * crc32_encoded oracle disambiguates. Try keeping literal spaces (DATA in a
             * --spaces container); if the crc mismatches, strip them as transport noise. */
            size_t clen;
            char *clean = cj_canonical(draw, dlen, &clen, 1);
            bool spaces = true;
            size_t celen;
            const char *ce = cj_get_string(input.data, input.size, "crc32_encoded", &celen);
            if (ce) {
                char hx[9]; snprintf(hx, 9, "%08x", (unsigned int)pb_crc32(clean, clen));
                if (celen != 8 || memcmp(hx, ce, 8) != 0) {
                    size_t slen;
                    char *stripped = cj_canonical(draw, dlen, &slen, 0);
                    char hs[9]; snprintf(hs, 9, "%08x", (unsigned int)pb_crc32(stripped, slen));
                    if (celen == 8 && memcmp(hs, ce, 8) == 0) {
                        /* Literal spaces were noise. If the space glyph is ALSO present, the
                         * payload mixed real (glyph) spaces with formatting spaces -> warn. */
                        const char *sg = (const char *)encode_table[' '].bytes;
                        size_t sglen = encode_table[' '].length;
                        if (cj_contains(clean, clen, sg, sglen)) {
                            fprintf(stderr, "Warning: literal spaces in container data were assumed to be ignorable formatting because the space glyph %.*s was also present; stripping them\n", (int)sglen, sg);
                        }
                        free(clean);
                        clean = stripped;
                        clen = slen;
                        spaces = false;
                    } else {
                        free(stripped); free(clean);
                        fprintf(stderr, "Error: container crc32_encoded mismatch (data corrupted)\n");
                        return 1;
                    }
                }
            }
            buffer_t dec = decode_data((uint8_t *)clean, clen, spaces);
            free(clean);
            size_t colen;
            const char *co = cj_get_string(input.data, input.size, "crc32", &colen);
            if (co) {
                char hx[9]; snprintf(hx, 9, "%08x", (unsigned int)pb_crc32(dec.data, dec.size));
                if (colen != 8 || memcmp(hx, co, 8) != 0) { fprintf(stderr, "Error: container crc32 mismatch (decoded data corrupted)\n"); return 1; }
            }
            fwrite(dec.data, 1, dec.size, stdout);
            fflush(stdout);
            print_input_throughput(stats_enabled, input_bytes_read, throughput_started_at);
            return 0;
        } else {
            options_t enc_opts = opts;
            enc_opts.tabs_mode = false;
            enc_opts.crlf_mode = false;
            enc_opts.preserve_chars = "";
            buffer_t enc = encode_data((uint8_t *)input.data, input.size, &enc_opts);
            size_t clen;
            char *clean = cj_canonical(enc.data, enc.size, &clen, opts.spaces_mode ? 1 : 0);
            char crc_orig[9], crc_enc[9];
            snprintf(crc_orig, 9, "%08x", (unsigned int)pb_crc32(input.data, input.size));
            snprintf(crc_enc, 9, "%08x", (unsigned int)pb_crc32(clean, clen));
            free(clean);
            const char *fname = (opts.input_file && strcmp(opts.input_file, "-") != 0) ? cj_basename(opts.input_file) : "";
            printf("{\n  \"format\": \"printable-binary-file\",\n  \"version\": 1,\n  \"filename\": \"");
            cj_fputs_escaped(stdout, fname, strlen(fname));
            printf("\",\n  \"byte_length\": %zu,\n  \"crc32\": \"%s\",\n  \"crc32_encoded\": \"%s\",\n  \"data\": \"", input.size, crc_orig, crc_enc);
            fwrite(enc.data, 1, enc.size, stdout);
            printf("\"\n}\n");
            fflush(stdout);
            print_input_throughput(stats_enabled, input_bytes_read, throughput_started_at);
            return 0;
        }
    }


    if (opts.textual || opts.auto_decode) {
        if (convert_v1(&opts, input.data, input.size, input_base, stats_enabled,
                       &invalid_events, &invalid_bytes, &output_bytes)) {
            free(input.data);
            return 1;
        }
    } else if (opts.decode_mode) {
        if (opts.passthrough_mode) {
            fprintf(stderr, "Warning: --passthrough ignored in decode mode\n");
        }

        if (stats_enabled) {
            fprintf(stderr, "Decoding mode: Input size is %zu bytes\n", input.size);
        }

        if (opts.hexlike_mode) {
            // Hexlike decode path
            bool found_hex = false;
            buffer_t decoded = hexlike_decode((uint8_t*)input.data, input.size, &found_hex);

            if (!found_hex) {
                fprintf(stderr, "Warning: no hexlike (\xCE\x9F\xCF\x87) sequences found in input\n");
                // Also check for PB glyphs
                pb_double_encode_info_t de_info = detect_double_encode(input.data, input.size, 0.05f);
                if (de_info.detected) {
                    fprintf(stderr, "Warning: input appears to contain standard printable-binary encoding\n");
                }
            }

            if (stats_enabled) {
                fprintf(stderr, "Decoded result size: %zu bytes\n", decoded.size);
            }

            output_bytes = fwrite(decoded.data, 1, decoded.size, stdout);
            free(decoded.data);
        } else {
            // Standard PB decode path
            if (opts.spaces_mode && opts.strip_whitespace) {
                for (size_t i = 2; i < input.size; i++) {
                    if (input.data[i] == ' ' && input.data[i - 1] == ' ' &&
                        (input.data[i - 2] == '\n' || input.data[i - 2] == '\r')) {
                        fprintf(stderr, "Warning: spaces after newline are treated as data in --spaces mode\n");
                        break;
                    }
                }
            }
            unsigned flags = (opts.spaces_mode ? PB_DECODE_SPACES_MODE : 0) |
                             (opts.strip_whitespace ? PB_DECODE_STRIP_WS : 0);
            pb_decode_report_t report = pb_decode_profile_report(input.data, input.size, flags,
                opts.preserve_chars, strlen(opts.preserve_chars), input_base, pb_cli_event, stderr);
            if (report.output.error_code) {
                fprintf(stderr, "Error: decode report failed\n");
                free(input.data);
                return 1;
            }
            buffer_t decoded = {.data = report.output.data, .size = report.output.len};
            invalid_events = report.invalid_events; invalid_bytes = report.invalid_bytes;
            if (stats_enabled) {
                fprintf(stderr, "Decoded result size: %zu bytes\n", decoded.size);
            }

            // Warn if hexlike encoding detected in regular PB decode
            if (detect_hexlike((uint8_t*)input.data, input.size)) {
                fprintf(stderr, "Warning: input appears to contain hexlike (\xCE\x9F\xCF\x87) encoding; use --hexlike -d to decode\n");
            }

            // Write decoded data to stdout
            if (!opts.strict || invalid_events == 0) output_bytes = fwrite(decoded.data, 1, decoded.size, stdout);

            free(decoded.data);
        }
    } else {
        // Encode mode

        if (opts.hexlike_mode) {
            // Hexlike encode path
            if (opts.passthrough_mode) {
                fwrite(input.data, 1, input.size, stdout);
            }

            buffer_t encoded = hexlike_encode((uint8_t*)input.data, input.size, &opts);
            if (stats_enabled) {
                fprintf(stderr, "Encoded %zu bytes of input to %zu bytes\n", input.size, encoded.size);
            }

            if (opts.passthrough_mode) {
                fwrite(encoded.data, 1, encoded.size, stderr);
            } else {
                output_bytes = fwrite(encoded.data, 1, encoded.size, stdout);
            }

            free(encoded.data);
        } else {
            // Standard PB encode path

            // Check for double-encoding
            if (!opts.no_double_encode_check) {
                pb_double_encode_info_t de_info = detect_double_encode(input.data, input.size, 0.05f);
                if (de_info.detected) {
                    fprintf(stderr,
                        "Warning: Input appears to already be printable-binary encoded (%.1f%% detection).\n"
                        "         Use --no-double-encode-check to suppress this warning.\n",
                        de_info.confidence * 100.0f);
                }
            }

            if (opts.passthrough_mode) {
                // Write original data to stdout
                fwrite(input.data, 1, input.size, stdout);
            }

            // Encode the data
            buffer_t encoded = encode_data((uint8_t*)input.data, input.size, &opts);
            if (stats_enabled) {
                fprintf(stderr, "Encoded %zu bytes of input to %zu bytes\n", input.size, encoded.size);
            }

            buffer_t *output = &encoded;
            buffer_t formatted;

            // Apply formatting if requested
            if (opts.format_mode) {
                formatted = format_output(&encoded, opts.format_group, opts.format_groups_per_line, opts.spaces_mode);
                output = &formatted;
            }

            // Write encoded output
            if (opts.passthrough_mode) {
                // Send encoded data to stderr
                fwrite(output->data, 1, output->size, stderr);
            } else {
                // Send encoded data to stdout
                output_bytes = fwrite(output->data, 1, output->size, stdout);
            }

            free(encoded.data);
            if (opts.format_mode) {
                free(formatted.data);
            }
        }
    }

    if (fflush(stdout) != 0 || ferror(stdout)) {
        fprintf(stderr, "Error: writing decoded/encoded output failed\n");
        free(input.data);
        return 1;
    }
    fflush(stderr);
    print_input_throughput(stats_enabled, input_bytes_read, throughput_started_at);
    int diagnostic_status = pb_cli_summary(invalid_events, invalid_bytes, input_bytes_read, output_bytes, throughput_now_seconds() - throughput_started_at);
    free(input.data);
    if (diagnostic_status) return 1;
    return invalid_events < 255 ? (int)invalid_events : 255;
}
#endif /* PRINTABLE_BINARY_NO_MAIN */
