#ifndef PB_C_CODEC_H
#define PB_C_CODEC_H
// CRC-32/ISO-HDLC (vector-pinned: CRC32("123456789")=0xCBF43926). Self-contained
// (the standalone build does not link the Zig lib). Backs .pbf.json container
// integrity; bitwise, ample for container-sized payloads.
uint32_t pb_crc32(const char *input, size_t input_len) {
    if (!input || input_len == 0) return 0u;
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < input_len; i++) {
        crc ^= (unsigned char)input[i];
        for (int k = 0; k < 8; k++) {
            crc = (crc & 1u) ? ((crc >> 1) ^ 0xEDB88320u) : (crc >> 1);
        }
    }
    return ~crc;
}

// Hexlike passthrough set: bytes that pass through as-is in hexlike mode
// . 0-9 @ A-Z ^ _ a-z (the same bytes that are identity-mapped in the character map)
static bool is_hexlike_passthrough(uint8_t byte, bool spaces_mode) {
    if (byte == 46) return true;                          // .
    if (byte >= 48 && byte <= 57) return true;            // 0-9
    if (byte == 64) return true;                          // @
    if (byte >= 65 && byte <= 90) return true;            // A-Z
    if (byte == 94) return true;                          // ^
    if (byte == 95) return true;                          // _
    if (byte >= 97 && byte <= 122) return true;           // a-z
    if (spaces_mode && byte == 32) return true;           // space (only with --spaces)
    return false;
}

// Οχ prefix: Greek Omicron (U+039F) + Greek Chi (U+03C7) — NOT ASCII "0x"
// Bytes: 0xCE 0x9F 0xCF 0x87 (4 bytes in UTF-8)
static const uint8_t OX_PREFIX[] = { 0xCE, 0x9F, 0xCF, 0x87 };
#define OX_PREFIX_LEN 4

// Detect Οχ hex sequences in input (for cross-format warnings)
static bool detect_hexlike(const uint8_t *input, size_t input_len) {
    if (!input || input_len < OX_PREFIX_LEN + 2) return false;

    for (size_t i = 0; i + OX_PREFIX_LEN + 1 < input_len; i++) {
        if (memcmp(input + i, OX_PREFIX, OX_PREFIX_LEN) == 0) {
            // Check that at least two hex digits follow
            uint8_t h1 = input[i + OX_PREFIX_LEN];
            uint8_t h2 = input[i + OX_PREFIX_LEN + 1];
            if (isxdigit(h1) && isxdigit(h2) &&
                ((h1 >= '0' && h1 <= '9') || (h1 >= 'A' && h1 <= 'F')) &&
                ((h2 >= '0' && h2 <= '9') || (h2 >= 'A' && h2 <= 'F'))) {
                return true;
            }
        }
    }
    return false;
}

// Encode binary data to hexlike format
static void hexlike_encode_into(buffer_t *output, const uint8_t *input, size_t input_len, bool spaces) {

    size_t i = 0;
    bool has_output = false;  // track whether we've written anything yet

    while (i < input_len) {
        uint8_t byte = input[i];

        if (is_hexlike_passthrough(byte, spaces)) {
            // Passthrough run: collect consecutive passthrough bytes
            size_t run_start = i;
            while (i < input_len && is_hexlike_passthrough(input[i], spaces)) {
                i++;
            }
            buffer_append(output, input + run_start, i - run_start);
            has_output = true;
        } else {
            // Non-passthrough run: collect hex pairs
            // Delimiter space before Οχ (unless at start of output)
            if (has_output) {
                buffer_append_char(output, ' ');
            }
            // Write Οχ prefix
            buffer_append(output, OX_PREFIX, OX_PREFIX_LEN);

            // Collect hex pairs for consecutive non-passthrough bytes
            while (i < input_len && !is_hexlike_passthrough(input[i], spaces)) {
                char hex[3];
                snprintf(hex, sizeof(hex), "%02X", input[i]);
                buffer_append(output, hex, 2);
                i++;
            }

            // Delimiter space after hex run (unless at end of input)
            if (i < input_len) {
                buffer_append_char(output, ' ');
            }
            has_output = true;
        }
    }
}

static buffer_t hexlike_encode(const uint8_t *input, size_t input_len, const options_t *opts) {
    buffer_t output;
    buffer_init(&output, INITIAL_BUFFER_SIZE);
    hexlike_encode_into(&output, input, input_len, opts->spaces_mode);
    buffer_prepare_return(&output);
    return output;
}

// Helper: parse a hex digit, returns -1 on invalid
static int hex_digit_value(uint8_t c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

// Decode hexlike format back to binary
// Sets *found_hex to true if any Οχ sequences were found
static void hexlike_decode_into(buffer_t *output, const uint8_t *input, size_t input_len, bool *found_hex) {

    *found_hex = false;
    size_t i = 0;

    while (i < input_len) {
        bool at_ox = false;

        // Check for Οχ (4 bytes: CE 9F CF 87), possibly preceded by delimiter space
        if (i + OX_PREFIX_LEN <= input_len &&
            memcmp(input + i, OX_PREFIX, OX_PREFIX_LEN) == 0) {
            at_ox = true;
        } else if (i + 1 + OX_PREFIX_LEN <= input_len &&
                   input[i] == ' ' &&
                   memcmp(input + i + 1, OX_PREFIX, OX_PREFIX_LEN) == 0) {
            i++;  // consume delimiter space
            at_ox = true;
        }

        if (at_ox) {
            *found_hex = true;
            i += OX_PREFIX_LEN;  // skip past Οχ

            // Read hex pairs until non-hex char
            while (i + 1 < input_len) {
                int h1 = hex_digit_value(input[i]);
                int h2 = hex_digit_value(input[i + 1]);
                if (h1 >= 0 && h2 >= 0) {
                    uint8_t byte = (uint8_t)((h1 << 4) | h2);
                    buffer_append_char(output, (char)byte);
                    i += 2;
                } else {
                    break;
                }
            }

            // Consume trailing delimiter space (if present)
            if (i < input_len && input[i] == ' ') {
                i++;
            }
        } else {
            // Passthrough byte
            buffer_append_char(output, (char)input[i]);
            i++;
        }
    }
}

static buffer_t hexlike_decode(const uint8_t *input, size_t input_len, bool *found_hex) {
    buffer_t output;
    buffer_init(&output, INITIAL_BUFFER_SIZE);
    hexlike_decode_into(&output, input, input_len, found_hex);
    buffer_prepare_return(&output);
    return output;
}

typedef struct { bool selected[256]; } profile_t;

static bool init_profile(profile_t *profile, const char *preserve, size_t count) {
    if (!preserve && count) return false;
    *profile = (profile_t){0};
    for (size_t j = 0; j < count; j++) {
        uint8_t byte = (uint8_t)preserve[j];
        if (byte < 32 || byte > 126) return false;
        profile->selected[byte] = true;
    }
    return true;
}

// Encode binary data to printable UTF-8
static void encode_data_into(buffer_t *output, const uint8_t *input, size_t input_len,
                             const options_t *opts, const profile_t *profile) {
    for (size_t i = 0; i < input_len; i++) {
        uint8_t byte = input[i];

        // Check preservation modes
        if (opts->spaces_mode && byte == ' ') {
            buffer_append_char(output, ' ');
        } else if (opts->tabs_mode && byte == '\t') {
            buffer_append_char(output, '\t');
        } else if (opts->crlf_mode && (byte == '\n' || byte == '\r')) {
            buffer_append_char(output, (char)byte);
        } else if (profile->selected[byte]) {
            buffer_append_char(output, (char)byte);
        } else {
            utf8_sequence_t seq = encode_table[byte];
            if (seq.length > 0) {
                buffer_append(output, seq.bytes, seq.length);
            }
        }
    }
}

static buffer_t encode_data(const uint8_t *input, size_t input_len, const options_t *opts) {
    buffer_t output;
    // Start with reasonable initial size, will grow as needed
    buffer_init(&output, INITIAL_BUFFER_SIZE);
    profile_t profile;
    const char *chars = opts->preserve_chars ? opts->preserve_chars : "";
    init_profile(&profile, chars, strlen(chars)); /* validated by the CLI */
    encode_data_into(&output, input, input_len, opts, &profile);
    buffer_prepare_return(&output);
    return output;
}

/* Exact glyph lookup. Unknown bytes are resynchronized by the caller. */
static int mapped_byte(const uint8_t *input, size_t len, size_t *width) {
    size_t count = utf8_sequence_length(input[0]);
    if (count > len) return -1;
    *width = count;
    if (count == 1) return decode_1byte[input[0]];
    if (count == 2) {
        if (input[0] < 0xc2 || input[0] > 0xdf || (input[1] & 0xc0) != 0x80) return -1;
        return decode_2byte[input[0] & 0x1f][input[1] & 0x3f];
    }
    uint64_t key = make_key(input, (uint8_t)count);
    size_t left = 0, right = decode_entry_count;
    while (left < right) {
        size_t mid = left + (right - left) / 2;
        if (decode_entries[mid].key == key) return decode_entries[mid].value;
        if (decode_entries[mid].key < key) left = mid + 1; else right = mid;
    }
    return -1;
}

static int profile_mapping(const uint8_t *s, size_t len, size_t *width, const profile_t *profile) {
    if (profile && profile->selected[s[0]]) {
        *width = 1;
        return s[0];
    }
    int byte = mapped_byte(s, len, width);
    return byte >= 0 && profile && profile->selected[byte] ? -1 : byte;
}

typedef struct {
    buffer_t bytes;
    size_t invalid_events, invalid_bytes;
    int error_code;
} decoded_report_t;

static int close_decode_event(decoded_report_t *report, const uint8_t *input,
    size_t *start, size_t end, size_t output_start, size_t input_base,
    pb_decode_event_fn emit, void *context)
{
    if (*start == SIZE_MAX) return 0;
    pb_decode_event_t event = {
        .input_offset = input_base + *start, .output_offset = output_start,
        .input_length = end - *start, .output_length = report->bytes.size - output_start,
        .bytes = input + *start
    };
    if (emit && emit(context, &event) != 0) return 2;
    report->invalid_events++;
    report->invalid_bytes += event.input_length;
    *start = SIZE_MAX;
    return 0;
}

/* Pure byte policy with a borrowed, fallible event sink. No error list or I/O. */
static decoded_report_t decode_report_profile(const uint8_t *input, size_t len,
    bool spaces, bool strip, size_t input_base, pb_decode_event_fn emit, void *context,
    const profile_t *profile)
{
    decoded_report_t report = {0};
    if ((input == NULL && len != 0) || len > SIZE_MAX - input_base) {
        report.error_code = 1;
        return report;
    }
    /* Decoding cannot expand the input. A single fallible allocation avoids
     * process termination on OOM when called through the public C API. */
    report.bytes.capacity = len ? len : 1;
    report.bytes.data = malloc(report.bytes.capacity);
    if (!report.bytes.data) {
        report.error_code = 1;
        return report;
    }
    size_t start = SIZE_MAX, output_start = 0, i = 0;
    while (i < len) {
        uint8_t byte = input[i];
        bool ignored = strip && (byte == ' ' || byte == '\t' || byte == '\r' || byte == '\n') && !(spaces && byte == ' ');
        size_t width = 1;
        int mapped = spaces && byte == ' ' ? ' ' : profile_mapping(input + i, len - i, &width, profile);
        if (ignored || mapped >= 0) {
            report.error_code = close_decode_event(&report, input, &start, i, output_start, input_base, emit, context);
            if (report.error_code) break;
            if (ignored) i++;
            else { buffer_append_char(&report.bytes, (char)(uint8_t)mapped); i += width; }
        } else {
            if (start == SIZE_MAX) { start = i; output_start = report.bytes.size; }
            buffer_append_char(&report.bytes, (char)byte);
            i++;
        }
    }
    if (!report.error_code)
        report.error_code = close_decode_event(&report, input, &start, i, output_start, input_base, emit, context);
    if (report.error_code) buffer_free(&report.bytes);
    else buffer_prepare_return(&report.bytes);
    return report;
}

static decoded_report_t decode_report_data(const uint8_t *input, size_t len,
    bool spaces, bool strip, size_t base, pb_decode_event_fn emit, void *context) {
    return decode_report_profile(input, len, spaces, strip, base, emit, context, NULL);
}

#include "textual_v1.h"

/* Legacy internal byte-only surface shares exactly the recovery byte policy. */
static buffer_t decode_data(const uint8_t *input, size_t len, bool spaces) {
    decoded_report_t report = decode_report_data(input, len, spaces, false, 0, NULL, NULL);
    if (report.error_code) { fprintf(stderr, "Error: decoding failed\n"); exit(1); }
    return report.bytes;
}

// Apply formatting to encoded output
static void format_output_into(buffer_t *output, const char *input, size_t size, size_t group_size,
                               size_t groups_per_line, bool spaces_mode) {

    size_t char_count = 0;
    size_t i = 0;
    const char group_separator = spaces_mode ? '\t' : ' ';

    while (i < size) {
        // Determine UTF-8 character length
        uint8_t first_byte = (uint8_t)input[i];
        uint8_t char_len = utf8_sequence_length(first_byte);

        // Append the UTF-8 character
        for (uint8_t j = 0; j < char_len && i + j < size; j++) {
            buffer_append_char(output, input[i + j]);
        }

        char_count++;
        i += char_len;

        // Add spacing after each group
        if (char_count % group_size == 0 && i < size) {
            if ((char_count / group_size) % groups_per_line == 0) {
                buffer_append_char(output, '\n');
            } else {
                buffer_append_char(output, group_separator);
            }
        }
    }
}

static buffer_t format_output(const buffer_t *input, int group_size, int groups_per_line, bool spaces_mode) {
    buffer_t output;
    // Start with reasonable initial size, will grow as needed
    buffer_init(&output, INITIAL_BUFFER_SIZE);
    format_output_into(&output, input->data, input->size, (size_t)group_size, (size_t)groups_per_line, spaces_mode);
    buffer_prepare_return(&output);
    return output;
}

#endif
