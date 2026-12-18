/* Standalone C exports for the same pointer-plus-length ABI as Zig.
 * Allocate each result up front using the kernel's expansion bound. This
 * keeps the CLI's fatal, grow-on-demand allocator off the library path. */
#ifndef PB_C_FFI_H
#define PB_C_FFI_H

static bool allocate_result(buffer_t *out, const char *input, size_t len, size_t expansion) {
    if ((!input && len) || len > SIZE_MAX / expansion) return false;
    size_t capacity = len ? len * expansion : 1;
    *out = (buffer_t){.data = malloc(capacity), .capacity = capacity};
    return out->data != NULL;
}

static const pb_ffi_result_t invalid_result = {.error_code = 1};

pb_ffi_result_t pb_encode(const char *input, size_t len, unsigned flags, const char *preserve, size_t count) {
    buffer_t output;
    if (!encode_table || !allocate_result(&output, input, len, MAX_UTF8_BYTES)) return invalid_result;
    options_t opts = {
        .spaces_mode = flags & PB_ENCODE_PRESERVE_SPACES,
        .tabs_mode = flags & PB_ENCODE_PRESERVE_TABS,
        .crlf_mode = flags & PB_ENCODE_PRESERVE_CRLF,
    };
    encode_data_into(&output, (const uint8_t *)input, len, &opts, preserve, preserve ? count : 0);
    return (pb_ffi_result_t){output.data, output.size, 0};
}

pb_decode_report_t pb_decode_report(const char *input, size_t len, unsigned flags, size_t base,
                                    pb_decode_event_fn callback, void *context) {
    if (!encode_table) return (pb_decode_report_t){.output = invalid_result};
    decoded_report_t report = decode_report_data((const uint8_t *)input, len,
        flags & PB_DECODE_SPACES_MODE, flags & PB_DECODE_STRIP_WS, base, callback, context);
    if (report.error_code) return (pb_decode_report_t){.output = {.error_code = report.error_code}};
    return (pb_decode_report_t){
        .output = {report.bytes.data, report.bytes.size, 0},
        .invalid_events = report.invalid_events, .invalid_bytes = report.invalid_bytes,
    };
}

pb_ffi_result_t pb_decode(const char *input, size_t len, unsigned flags) {
    return pb_decode_report(input, len, flags, 0, NULL, NULL).output;
}

pb_ffi_result_t pb_format(const char *input, size_t len, size_t group, size_t per_line, int tabs) {
    buffer_t output;
    if (!allocate_result(&output, input, len, 2)) return invalid_result;
    format_output_into(&output, input, len, group ? group : 8, per_line ? per_line : 10, tabs != 0);
    return (pb_ffi_result_t){output.data, output.size, 0};
}

pb_ffi_result_t pb_hexlike_encode(const char *input, size_t len, int spaces) {
    buffer_t output;
    /* Each run uses at most two delimiters, a four-byte prefix and two hex digits per byte. */
    if (!allocate_result(&output, input, len, OX_PREFIX_LEN + 4)) return invalid_result;
    hexlike_encode_into(&output, (const uint8_t *)input, len, spaces != 0);
    return (pb_ffi_result_t){output.data, output.size, 0};
}

pb_ffi_result_t pb_hexlike_decode(const char *input, size_t len, int spaces) {
    (void)spaces;
    buffer_t output;
    bool found;
    if (!allocate_result(&output, input, len, 1)) return invalid_result;
    hexlike_decode_into(&output, (const uint8_t *)input, len, &found);
    return (pb_ffi_result_t){output.data, output.size, 0};
}

int pb_detect_hexlike(const char *input, size_t len) {
    return detect_hexlike((const uint8_t *)input, len);
}

const char *pb_get_mapping(uint8_t byte) {
    return encode_table ? (const char *)encode_table[byte].bytes : NULL;
}

size_t pb_get_mapping_len(uint8_t byte) {
    return encode_table ? encode_table[byte].length : 0;
}

pb_range_result_t pb_apply_range(size_t len, int has_start, int64_t start, int has_end, int64_t end) {
    if (!len) return (pb_range_result_t){0};
    if (!has_start) start = 0;
    if (start < 0) {
        start += (int64_t)len;
        if (start < 0) start = 0;
    }
    if ((uint64_t)start >= len) return (pb_range_result_t){.warning = PB_RANGE_START_EXCEEDS};
    if (!has_end) end = (int64_t)len - 1;
    if (start > end) return (pb_range_result_t){.warning = PB_RANGE_EMPTY};
    bool clamp = (uint64_t)end >= len;
    size_t stop = clamp ? len : (size_t)end + 1;
    return (pb_range_result_t){(size_t)start, stop - (size_t)start, clamp ? PB_RANGE_END_CLAMPED : PB_RANGE_OK};
}
#endif
