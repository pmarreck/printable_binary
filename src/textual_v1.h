/* Standalone C codec. Uses the initialized immutable lookup tables, without
 * locale-dependent Unicode classification or a second copy of the mapping. */
#ifndef PB_TEXTUAL_V1_H
#define PB_TEXTUAL_V1_H
#define MARKER "\uF000"
#define TEXT_PREFIX MARKER "ρΤ"
#define BYTE_PREFIX MARKER "ρΒ"
#define TEXT_TAG TEXT_PREFIX "1_"
#define TEXT_END MARKER "/ρΤ"
#define BYTE_END MARKER "/ρΒ"

/* Frozen Unicode 16 Cc/Cf/White_Space except SPACE, ZWNJ and ZWJ. */
static bool sensitive(uint32_t cp) {
    static const uint32_t ranges[][2] = {
        { 0x0, 0x1f },
        { 0x7f, 0xa0 },
        { 0xad, 0xad },
        { 0x600, 0x605 },
        { 0x61c, 0x61c },
        { 0x6dd, 0x6dd },
        { 0x70f, 0x70f },
        { 0x890, 0x891 },
        { 0x8e2, 0x8e2 },
        { 0x1680, 0x1680 },
        { 0x180e, 0x180e },
        { 0x2000, 0x200b },
        { 0x200e, 0x200f },
        { 0x2028, 0x202f },
        { 0x205f, 0x2064 },
        { 0x2066, 0x206f },
        { 0x3000, 0x3000 },
        { 0xfeff, 0xfeff },
        { 0xfff9, 0xfffb },
        { 0x110bd, 0x110bd },
        { 0x110cd, 0x110cd },
        { 0x13430, 0x1343f },
        { 0x1bca0, 0x1bca3 },
        { 0x1d173, 0x1d17a },
        { 0xe0001, 0xe0001 },
        { 0xe0020, 0xe007f },
    };
    size_t lo = 0, hi = sizeof ranges / sizeof ranges[0];
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        if (cp < ranges[mid][0]) hi = mid;
        else if (cp > ranges[mid][1]) lo = mid + 1;
        else return true;
    }
    return false;
}

/* Return zero on any malformed, truncated or non-scalar sequence. */
static size_t scalar(const uint8_t *s, size_t len) {
    if (!len) return 0;
    if (s[0] < 128) return 1;
    if (s[0] < 0xc2 || s[0] > 0xf4) return 0;
    size_t n = utf8_sequence_length(s[0]);
    if (len < n) return 0;
    for (size_t i = 1; i < n; i++) if ((s[i] & 0xc0) != 0x80) return 0;
    if ((s[0] == 0xe0 && s[1] < 0xa0) || (s[0] == 0xed && s[1] >= 0xa0) ||
        (s[0] == 0xf0 && s[1] < 0x90) || (s[0] == 0xf4 && s[1] >= 0x90)) return 0;
    return n;
}

static int text_mapping(const uint8_t *s, size_t len, const profile_t *profile) {
    size_t width;
    int byte = profile_mapping(s, len, &width, profile);
    return byte == ' ' ? -1 : byte;
}

static bool quotable(const uint8_t *s, size_t n, const profile_t *profile) {
    return n > 1 && ((n == sizeof MARKER - 1 && !memcmp(s, MARKER, n)) ||
                     text_mapping(s, n, profile) >= 0);
}

/* Both the encoder and the canonicality check use a bounded single unit. */
typedef struct { uint8_t bytes[4 * MAX_UTF8_BYTES]; size_t size, consumed; } text_unit_t;

static text_unit_t encode_unit(const uint8_t *s, size_t len, const profile_t *profile) {
    size_t n = scalar(s, len);
    text_unit_t out = {.consumed = n ? n : 1};
    if (s[0] == ' ' || (profile && profile->selected[s[0]])) {
        out.bytes[out.size++] = s[0];
    } else if (n < 2 || sensitive(decode_utf8_codepoint(s, (uint8_t)n))) {
        for (size_t i = 0; i < out.consumed; i++) {
            utf8_sequence_t entry = encode_table[s[i]];
            memcpy(out.bytes + out.size, entry.bytes, entry.length);
            out.size += entry.length;
        }
    } else {
        if (quotable(s, n, profile)) {
            memcpy(out.bytes, MARKER, sizeof MARKER - 1);
            out.size = sizeof MARKER - 1;
        }
        memcpy(out.bytes + out.size, s, n);
        out.size += n;
    }
    return out;
}

static bool starts(const uint8_t *s, size_t len, const char *prefix) {
    size_t n = strlen(prefix);
    return len >= n && !memcmp(s, prefix, n);
}

void pb_free(char *ptr, size_t len) {
    (void)len;
    free(ptr);
}

static pb_ffi_result_t encode_text_profile(const char *input, size_t len, unsigned flags, const profile_t *profile) {
    const uint8_t *s = (const uint8_t *)input;
    const size_t header = flags == PB_V1_UNTAGGED ? 0 : sizeof TEXT_TAG - 1;
    pb_ffi_result_t result = {.error_code = 1};
    if ((!s && len) || !encode_table || len > (SIZE_MAX - header) / MAX_UTF8_BYTES ||
        (flags && flags != PB_V1_GUARD && flags != PB_V1_UNTAGGED)) return result;
    if (flags == PB_V1_GUARD && (starts(s, len, TEXT_PREFIX) || starts(s, len, BYTE_PREFIX))) {
        result.error_code = PB_V1_ALREADY_TAGGED;
        return result;
    }
    size_t capacity = header + len * MAX_UTF8_BYTES;
    result.data = malloc(capacity ? capacity : 1);
    if (!result.data) return result;
    memcpy(result.data, TEXT_TAG, header);
    result.len = header;
    for (size_t i = 0; i < len;) {
        text_unit_t unit = encode_unit(s + i, len - i, profile);
        memcpy(result.data + result.len, unit.bytes, unit.size);
        result.len += unit.size;
        i += unit.consumed;
    }
    result.error_code = 0;
    return result;
}

pb_ffi_result_t pb_encode_textual(const char *input, size_t len, unsigned flags) {
    return encode_text_profile(input, len, flags, NULL);
}

static text_unit_t decode_token(const uint8_t *s, size_t len, const profile_t *profile) {
    size_t n = scalar(s, len);
    text_unit_t token = {.bytes = {s[0]}, .consumed = 1, .size = 1};
    if (!n) return token;
    token.consumed = n;
    if (starts(s, n, MARKER)) {
        size_t next = scalar(s + n, len - n);
        if (quotable(s + n, next, profile)) {
            token.consumed += next;
            s += n;
            n = next;
        }
    } else {
        int byte = text_mapping(s, n, profile);
        if (byte >= 0) {
            token.bytes[0] = (uint8_t)byte;
            return token;
        }
    }
    memcpy(token.bytes, s, n);
    token.size = n;
    return token;
}

/* Group up to four decoded byte tokens when together they form a scalar.
 * Its canonical wire spelling can differ even when each token alone is legal. */
static text_unit_t decode_unit(const uint8_t *s, size_t len, const profile_t *profile) {
    text_unit_t first = decode_token(s, len, profile);
    if (first.size != 1 || first.bytes[0] < 0xc2 || first.bytes[0] > 0xf4) return first;
    size_t count = utf8_sequence_length(first.bytes[0]);
    text_unit_t unit = first;
    while (unit.size < count) {
        if (unit.consumed == len) return first;
        text_unit_t next = decode_token(s + unit.consumed, len - unit.consumed, profile);
        if (next.size != 1 || (next.bytes[0] & 0xc0) != 0x80) return first;
        unit.bytes[unit.size++] = next.bytes[0];
        unit.consumed += next.consumed;
    }
    return scalar(unit.bytes, unit.size) ? unit : first;
}

static decoded_report_t decode_text(const uint8_t *s, size_t len, size_t base,
                                    pb_decode_event_fn emit, void *context, const profile_t *profile) {
    decoded_report_t report = {0};
    report.bytes.data = malloc(len ? len : 1);
    if (!report.bytes.data) {
        report.error_code = 1;
        return report;
    }
    size_t start = SIZE_MAX, output_start = 0;
    for (size_t i = 0; i < len;) {
        text_unit_t unit = decode_unit(s + i, len - i, profile);
        text_unit_t canonical = encode_unit(unit.bytes, unit.size, profile);
        if (canonical.size == unit.consumed && !memcmp(s + i, canonical.bytes, unit.consumed)) {
            report.error_code = close_decode_event(&report, s, &start, i, output_start, base, emit, context);
            if (report.error_code) break;
        } else if (start == SIZE_MAX) {
            start = i;
            output_start = report.bytes.size;
        }
        memcpy(report.bytes.data + report.bytes.size, unit.bytes, unit.size);
        report.bytes.size += unit.size;
        i += unit.consumed;
    }
    if (!report.error_code)
        report.error_code = close_decode_event(&report, s, &start, len, output_start, base, emit, context);
    if (report.error_code) free(report.bytes.data);
    return report;
}

typedef struct { bool textual; size_t start, len; } frame_t;
static int parse_frame(const uint8_t *s, size_t len, unsigned flags, frame_t *frame) {
    frame->len = len;
    frame->textual = true;
    if (flags == PB_V1_UNTAGGED) return 0;
    bool automatic = (flags & PB_V1_AUTO) != 0;
    if (flags && (!automatic || flags & ~(PB_V1_AUTO | PB_DECODE_SPACES_MODE | PB_DECODE_STRIP_WS))) return 1;
    frame->textual = starts(s, len, TEXT_PREFIX);
    if (!frame->textual && !starts(s, len, BYTE_PREFIX))
        return automatic ? 0 : PB_V1_MISSING;

    size_t i = sizeof TEXT_PREFIX - 1;
    if (i == len) return PB_V1_MALFORMED;
    if (s[i] == '1') {
        if (++i == len) return PB_V1_MALFORMED;
    }
    if (s[i] != '_') return s[i] >= '0' && s[i] <= '9' ? PB_V1_VERSION : PB_V1_MALFORMED;
    frame->start = ++i;
    frame->len -= i;
    size_t end = sizeof TEXT_END - 1;
    if (frame->len >= end) {
        const uint8_t *tail = s + len - end;
        if (starts(tail, end, frame->textual ? BYTE_END : TEXT_END)) return PB_V1_MISMATCH;
        if (starts(tail, end, frame->textual ? TEXT_END : BYTE_END)) frame->len -= end;
    }
    return frame->textual || automatic ? 0 : PB_V1_MISMATCH;
}

pb_decode_report_t pb_decode_v1_report(const char *input, size_t len, unsigned flags,
                                      size_t base, pb_decode_event_fn emit, void *context) {
    pb_decode_report_t result = {.output = {.error_code = 1}};
    if ((!input && len) || !encode_table || len > SIZE_MAX - base) return result;
    const uint8_t *s = (const uint8_t *)(input ? input : "");
    frame_t frame = {0};
    result.output.error_code = parse_frame(s, len, flags, &frame);
    if (result.output.error_code) return result;
    s += frame.start;
    base += frame.start;
    decoded_report_t report = frame.textual
        ? decode_text(s, frame.len, base, emit, context, NULL)
        : decode_report_data(s, frame.len, flags & PB_DECODE_SPACES_MODE, flags & PB_DECODE_STRIP_WS,
                             base, emit, context);
    result.output.error_code = report.error_code;
    if (!report.error_code) {
        result.output.data = report.bytes.data;
        result.output.len = report.bytes.size;
        result.invalid_events = report.invalid_events;
        result.invalid_bytes = report.invalid_bytes;
    }
    return result;
}

pb_ffi_result_t pb_decode_v1(const char *input, size_t len, unsigned flags) {
    pb_decode_report_t report = pb_decode_v1_report(input, len, flags, 0, NULL, NULL);
    if (!report.invalid_events) return report.output;
    pb_free(report.output.data, report.output.len);
    return (pb_ffi_result_t){.error_code = PB_V1_INVALID};
}
#endif
