#ifndef PB_C_TABLES_H
#define PB_C_TABLES_H
// Helper function to create UTF-8 sequence
static utf8_sequence_t make_utf8(const char *bytes) {
    utf8_sequence_t seq = {0};
    size_t len = strlen(bytes);
    if (len > MAX_UTF8_BYTES) len = MAX_UTF8_BYTES; /* never overflow seq.bytes[4] */
    seq.length = len;
    memcpy(seq.bytes, bytes, len);
    return seq;
}

static uint64_t make_key(const uint8_t *bytes, uint8_t len) {
    uint64_t key = len;
    for (uint8_t i = 0; i < len; i++) {
        key = (key << 8) | bytes[i];
    }
    return key;
}

static int compare_decode_entries(const void *a, const void *b) {
    const decode_entry_t *ea = (const decode_entry_t *)a;
    const decode_entry_t *eb = (const decode_entry_t *)b;
    if (ea->key < eb->key) return -1;
    if (ea->key > eb->key) return 1;
    return 0;
}

static bool load_map_from_path(const char *path) {
    if (!path) {
        return false;
    }

#ifdef __EMSCRIPTEN__
    char *contents = getenv("PB_WASM_MAP");
    if (!contents) return false;
    size_t length = strlen(contents);
    if (length == 0 || length >= 65536) {
        fprintf(stderr, "Error: WASM map must contain between 1 and 65535 bytes\n");
        exit(1);
    }
    FILE *fp = fmemopen(contents, length, "r");
    if (!fp) {
        perror("Error opening WASM map");
        exit(1);
    }
#else
    FILE *fp = fopen(path, "rb");
#endif
    if (!fp) {
        return false;
    }

    /* Lines beginning with "##" are full-line comments; blank lines are skipped.
     * The glyph is the first whitespace-delimited token, so a trailing
     * "<glyph> ## comment" is ignored. Mirrors the Zig/Lua/JS parsers. */
    char buffer[512];
    int i = 0;
    while (i < 256) {
        if (!fgets(buffer, sizeof(buffer), fp)) {
            fprintf(stderr, "Error: character map '%s' must contain 256 glyph lines\n", path);
            fclose(fp);
            exit(1);
        }

        size_t len = strlen(buffer);
        bool complete_line = (len > 0 && buffer[len - 1] == '\n');
        while (len > 0 && (buffer[len - 1] == '\n' || buffer[len - 1] == '\r')) {
            buffer[--len] = '\0';
        }
        /* Discard the remainder if the line was longer than the buffer. */
        if (!complete_line) {
            int ch;
            while ((ch = fgetc(fp)) != EOF && ch != '\n') {
            }
        }

        if (len == 0) {
            continue; /* blank line */
        }
        if (len >= 2 && buffer[0] == '#' && buffer[1] == '#') {
            continue; /* "##" comment */
        }

        /* Truncate at first whitespace: glyph is the first token. */
        for (size_t j = 0; j < len; j++) {
            if (buffer[j] == ' ' || buffer[j] == '\t') {
                buffer[j] = '\0';
                break;
            }
        }

        if (strlen(buffer) > MAX_UTF8_BYTES) {
            fprintf(stderr, "Error: character map '%s' glyph at index %d exceeds %d bytes\n",
                    path, i, MAX_UTF8_BYTES);
            fclose(fp);
            exit(1);
        }

        encode_table[i] = make_utf8(buffer);
        i++;
    }

    fclose(fp);
    return true;
}

static void finalize_decode_entries(void) {
    decode_entry_count = 0;
    for (int i = 0; i < 256; i++) {
        utf8_sequence_t seq = encode_table[i];
        if (seq.length == 0) {
            fprintf(stderr, "Error: missing character mapping for byte %d\n", i);
            exit(1);
        }
        decode_entries[decode_entry_count].key = make_key(seq.bytes, seq.length);
        decode_entries[decode_entry_count].value = (uint8_t)i;
        decode_entry_count++;
    }

    qsort(decode_entries, decode_entry_count, sizeof(decode_entry_t), compare_decode_entries);

    for (size_t i = 1; i < decode_entry_count; i++) {
        if (decode_entries[i].key == decode_entries[i - 1].key) {
            fprintf(stderr, "Error: duplicate character mapping detected\n");
            exit(1);
        }
    }

    memset(decode_1byte, 0xFF, sizeof decode_1byte); /* 0xFFFF == -1 */
    memset(decode_2byte, 0xFF, sizeof decode_2byte);
    for (int i = 0; i < 256; i++) {
        utf8_sequence_t seq = encode_table[i];
        if (seq.length == 1) {
            decode_1byte[seq.bytes[0]] = (int16_t)i;
        } else if (seq.length == 2) {
            decode_2byte[seq.bytes[0] & 0x1F][seq.bytes[1] & 0x3F] = (int16_t)i;
        }
    }

    // Build high-confidence set: any byte whose glyph is not the identity mapping
    memset(high_confidence_set, 0, sizeof(high_confidence_set));
    for (int i = 0; i < 256; i++) {
        utf8_sequence_t seq = encode_table[i];
        if (seq.length != 1 || seq.bytes[0] != (uint8_t)i) {
            high_confidence_set[i] = true;
        }
    }
}

static void load_map_from_embedded(void) {
    for (int i = 0; i < 256; i++) {
        const char *entry = embedded_character_map[i];
        if (!entry || entry[0] == '\0') {
            fprintf(stderr, "Error: embedded character map has an empty entry at index %d\n", i);
            exit(1);
        }
        encode_table[i] = make_utf8(entry);
    }
    finalize_decode_entries();
}

static void load_character_map(const char *argv0) {
    const char *env_path = getenv("PRINTABLE_BINARY_MAP");
    if (env_path && load_map_from_path(env_path)) {
        finalize_decode_entries();
        return;
    }

    if (argv0) {
        char path_buffer[512];
        const char *slash = strrchr(argv0, '/');
#ifdef _WIN32
        const char *backslash = strrchr(argv0, '\\');
        if (!slash || (backslash && backslash > slash)) {
            slash = backslash;
        }
#endif
        if (slash) {
            size_t dir_len = (size_t)(slash - argv0) + 1;
            if (dir_len + strlen("character_map.txt") < sizeof(path_buffer)) {
                memcpy(path_buffer, argv0, dir_len);
                strcpy(path_buffer + dir_len, "character_map.txt");
                if (load_map_from_path(path_buffer)) {
                    finalize_decode_entries();
                    return;
                }
            }
        }
    }

    if (load_map_from_path("character_map.txt")) {
        finalize_decode_entries();
        return;
    }

    /* The embedded map is the guaranteed final fallback (load_map_from_embedded
     * exits on a malformed embed), so reaching here always succeeds. */
    load_map_from_embedded();
}

static const char *ascii_name_for_byte(uint8_t value, char *buffer, size_t buffer_size) {
    static const char *control_names[] = {
        "NUL","SOH","STX","ETX","EOT","ENQ","ACK","BEL",
        "BS","TAB","LF","VT","FF","CR","SO","SI",
        "DLE","DC1","DC2","DC3","DC4","NAK","SYN","ETB",
        "CAN","EM","SUB","ESC","FS","GS","RS","US"
    };

    if (value <= 0x1F) {
        return control_names[value];
    }
    if (value == 0x20) {
        return "SPACE";
    }
    if (value == 0x7F) {
        return "DEL";
    }
    if (value >= 0x21 && value <= 0x7E) {
        if (buffer_size < 4) {
            return "";
        }
        size_t idx = 0;
        buffer[idx++] = '\'';
        if (value == '\'' || value == '\\') {
            if (idx + 2 >= buffer_size) {
                buffer[0] = '\0';
                return buffer;
            }
            buffer[idx++] = '\\';
        }
        buffer[idx++] = (char)value;
        buffer[idx++] = '\'';
        buffer[idx] = '\0';
        return buffer;
    }
    snprintf(buffer, buffer_size, "0x%02X", value);
    return buffer;
}

static void utf8_sequence_to_string(const utf8_sequence_t *seq, char *buffer, size_t buffer_size) {
    if (buffer_size == 0) {
        return;
    }
    if (!seq || seq->length == 0) {
        buffer[0] = '\0';
        return;
    }
    size_t copy_len = seq->length;
    if (copy_len >= buffer_size) {
        copy_len = buffer_size - 1;
    }
    memcpy(buffer, seq->bytes, copy_len);
    buffer[copy_len] = '\0';
}

static void json_escape_and_print(FILE *out, const char *str) {
    for (const unsigned char *p = (const unsigned char *)str; *p; ++p) {
        if (*p == '"' || *p == '\\') {
            fputc('\\', out);
            fputc(*p, out);
        } else if (*p >= 0x20) {
            fputc(*p, out);
        } else {
            fprintf(out, "\\u%04X", *p);
        }
    }
}

static void csv_escape_and_print(FILE *out, const char *str) {
    fputc('"', out);
    for (const unsigned char *p = (const unsigned char *)str; *p; ++p) {
        if (*p == '"') {
            fputc('"', out);
            fputc('"', out);
        } else {
            fputc(*p, out);
        }
    }
    fputc('"', out);
}

static void print_mappings_table(void) {
    printf("%-6s %-5s %-12s %s\n", "Byte", "Dec", "ASCII", "Mapping");
    for (int i = 0; i < 256; i++) {
        char hex_buf[6];
        snprintf(hex_buf, sizeof(hex_buf), "0x%02X", i);
        char ascii_buf[16];
        const char *ascii_name = ascii_name_for_byte((uint8_t)i, ascii_buf, sizeof(ascii_buf));
        char mapping_buf[32];
        utf8_sequence_to_string(&encode_table[i], mapping_buf, sizeof(mapping_buf));
        printf("%-6s %-5d %-12s %s\n", hex_buf, i, ascii_name, mapping_buf[0] ? mapping_buf : "");
    }
}

static void print_mappings_json(void) {
    fputs("[\n", stdout);
    for (int i = 0; i < 256; i++) {
        char hex_buf[6];
        snprintf(hex_buf, sizeof(hex_buf), "0x%02X", i);
        char ascii_buf[16];
        const char *ascii_name = ascii_name_for_byte((uint8_t)i, ascii_buf, sizeof(ascii_buf));
        char mapping_buf[32];
        utf8_sequence_to_string(&encode_table[i], mapping_buf, sizeof(mapping_buf));
        printf("  {\"byte\":%d,\"hex\":\"%s\",\"dec\":%d,\"ascii\":\"", i, hex_buf, i);
        json_escape_and_print(stdout, ascii_name);
        fputs("\",\"mapping\":\"", stdout);
        json_escape_and_print(stdout, mapping_buf);
        fprintf(stdout, "\"}%s\n", (i == 255) ? "" : ",");
    }
    fputs("]\n", stdout);
}

static void print_mappings_csv(void) {
    fputs("byte,hex,dec,ascii,mapping\n", stdout);
    for (int i = 0; i < 256; i++) {
        char hex_buf[6];
        snprintf(hex_buf, sizeof(hex_buf), "0x%02X", i);
        char ascii_buf[16];
        const char *ascii_name = ascii_name_for_byte((uint8_t)i, ascii_buf, sizeof(ascii_buf));
        char mapping_buf[32];
        utf8_sequence_to_string(&encode_table[i], mapping_buf, sizeof(mapping_buf));
        printf("%d,%s,%d,", i, hex_buf, i);
        csv_escape_and_print(stdout, ascii_name);
        fputc(',', stdout);
        csv_escape_and_print(stdout, mapping_buf);
        fputc('\n', stdout);
    }
}

static void print_mappings(mappings_mode_t mode) {
    switch (mode) {
        case MAPPINGS_TABLE:
            print_mappings_table();
            break;
        case MAPPINGS_JSON:
            print_mappings_json();
            break;
        case MAPPINGS_CSV:
            print_mappings_csv();
            break;
        default:
            break;
    }
}

// Initialize encoding and decoding tables
static void init_tables(const char *argv0) {
    encode_table = calloc(256, sizeof(utf8_sequence_t));
    if (!encode_table) {
        fprintf(stderr, "Memory allocation failed for lookup tables\n");
        exit(1);
    }

    load_character_map(argv0);
}

// Public initialization function for FFI users
void pb_init(const char *argv0) {
    if (encode_table == NULL) {
        init_tables(argv0);
    }
}

// Get UTF-8 sequence length from first byte
static uint8_t utf8_sequence_length(uint8_t first_byte) {
    if (first_byte < 0x80) return 1;
    if (first_byte < 0xE0) return 2;
    if (first_byte < 0xF0) return 3;
    return 4;
}

// Decode a UTF-8 sequence to a Unicode codepoint
static uint32_t decode_utf8_codepoint(const uint8_t *bytes, uint8_t len) {
    if (len == 0) return 0xFFFD; // Replacement character

    uint8_t first = bytes[0];
    if (first < 0x80) {
        return first;
    } else if (first < 0xE0) {
        if (len < 2) return 0xFFFD;
        if ((bytes[1] & 0xC0) != 0x80) return 0xFFFD;
        return ((uint32_t)(first & 0x1F) << 6) | (bytes[1] & 0x3F);
    } else if (first < 0xF0) {
        if (len < 3) return 0xFFFD;
        if ((bytes[1] & 0xC0) != 0x80 || (bytes[2] & 0xC0) != 0x80) return 0xFFFD;
        return ((uint32_t)(first & 0x0F) << 12) | ((uint32_t)(bytes[1] & 0x3F) << 6) | (bytes[2] & 0x3F);
    } else {
        if (len < 4) return 0xFFFD;
        if ((bytes[1] & 0xC0) != 0x80 || (bytes[2] & 0xC0) != 0x80 || (bytes[3] & 0xC0) != 0x80) return 0xFFFD;
        return ((uint32_t)(first & 0x07) << 18) | ((uint32_t)(bytes[1] & 0x3F) << 12) |
               ((uint32_t)(bytes[2] & 0x3F) << 6) | (bytes[3] & 0x3F);
    }
}

// Validate that a string contains only valid printable-binary encoded characters
pb_validation_result_t pb_validate(const char *input, size_t input_len, unsigned int ws_flags) {
    pb_validation_result_t result = { .is_valid = 1, .error_position = -1, .error_codepoint = 0 };

    if (!input && input_len) return (pb_validation_result_t){0};
    if (input_len == 0) {
        return result; // Empty input is valid
    }

    const uint8_t *data = (const uint8_t *)input;
    size_t i = 0;

    while (i < input_len) {
        uint8_t byte = data[i];

        // Check whitespace handling
        if (byte == ' ') {
            if (ws_flags & PB_WS_ALLOW_SPACE) {
                i++;
                continue;
            }
        } else if (byte == '\t') {
            if (ws_flags & PB_WS_ALLOW_TAB) {
                i++;
                continue;
            }
        } else if (byte == '\n') {
            if (ws_flags & PB_WS_ALLOW_LF) {
                i++;
                continue;
            }
        } else if (byte == '\r') {
            if (ws_flags & PB_WS_ALLOW_CR) {
                i++;
                continue;
            }
        }

        // Determine UTF-8 sequence length
        uint8_t seq_len = utf8_sequence_length(byte);
        size_t remaining = input_len - i;

        // Check for truncated UTF-8 sequence
        if (seq_len > remaining) {
            result.is_valid = 0;
            result.error_position = (int64_t)i;
            result.error_codepoint = decode_utf8_codepoint(data + i, (uint8_t)remaining);
            return result;
        }

        // Validate UTF-8 continuation bytes
        for (uint8_t j = 1; j < seq_len; j++) {
            if ((data[i + j] & 0xC0) != 0x80) {
                result.is_valid = 0;
                result.error_position = (int64_t)i;
                result.error_codepoint = decode_utf8_codepoint(data + i, seq_len);
                return result;
            }
        }

        // Look up in decode map using binary search
        uint64_t key = make_key(data + i, seq_len);
        bool found = false;
        size_t left = 0, right = decode_entry_count;
        while (left < right) {
            size_t mid = left + (right - left) / 2;
            if (decode_entries[mid].key == key) {
                found = true;
                break;
            } else if (decode_entries[mid].key < key) {
                left = mid + 1;
            } else {
                right = mid;
            }
        }

        if (!found) {
            result.is_valid = 0;
            result.error_position = (int64_t)i;
            result.error_codepoint = decode_utf8_codepoint(data + i, seq_len);
            return result;
        }

        i += seq_len;
    }

    return result;
}

// Detect if input appears to be already printable-binary encoded
static pb_double_encode_info_t detect_double_encode(const char *input, size_t input_len, float threshold) {
    pb_double_encode_info_t result = { .detected = 0, .confidence = 0.0f };
    if (!input || input_len == 0) return result;

    const uint8_t *data = (const uint8_t *)input;
    size_t glyph_count = 0;
    size_t char_count = 0;
    size_t i = 0;

    while (i < input_len) {
        uint8_t first_byte = data[i];
        uint8_t seq_len = utf8_sequence_length(first_byte);
        size_t remaining = input_len - i;
        if (seq_len > remaining) seq_len = (uint8_t)remaining;

        char_count++;

        // Try to look up this UTF-8 char in the decode map
        if (seq_len >= 1 && seq_len <= MAX_UTF8_BYTES) {
            uint64_t key = make_key(data + i, seq_len);
            size_t left = 0, right = decode_entry_count;
            while (left < right) {
                size_t mid = left + (right - left) / 2;
                if (decode_entries[mid].key == key) {
                    uint8_t byte_val = decode_entries[mid].value;
                    if (high_confidence_set[byte_val]) {
                        glyph_count++;
                    }
                    break;
                } else if (decode_entries[mid].key < key) {
                    left = mid + 1;
                } else {
                    right = mid;
                }
            }
        }

        i += seq_len;
    }

    if (char_count == 0) return result;

    result.confidence = (float)glyph_count / (float)char_count;
    result.detected = (result.confidence >= threshold) ? 1 : 0;
    return result;
}

// Standalone C implementation of pb_detect_double_encode for FFI header compatibility
pb_double_encode_info_t pb_detect_double_encode(const char *input, size_t input_len, float threshold) {
    return detect_double_encode(input, input_len, threshold);
}

#endif
