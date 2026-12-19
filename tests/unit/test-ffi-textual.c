/* External C consumer. Build unchanged against the public header and each backend. */
#include <assert.h>
#include <string.h>
#include "printable_binary.h"
#ifdef NDEBUG
#error "The external consumer must run with assertions enabled"
#endif

#define TAG "\uF000ρΤ1_"
#define BAD TAG "¶\xff\x80" "A"
#define LEN(text) (sizeof(text) - 1)

static void expected(pb_ffi_result_t result, const char *bytes, size_t size) {
    assert(result.error_code == 0 && result.data && result.len == size);
    assert(memcmp(result.data, bytes, size) == 0);
    pb_free(result.data, result.len);
}

static void rejected(pb_ffi_result_t result, int code) {
    assert(result.error_code == code && !result.data && !result.len);
}

typedef struct { int calls, stop; } sink_t;
static int report(void *context, const pb_decode_event_t *event) {
    sink_t *sink = context;
    sink->calls++;
    assert(event->input_offset == 7 + LEN(TAG "¶") && event->output_offset == 1);
    assert(event->input_length == 2 && event->output_length == 2);
    assert(memcmp(event->bytes, "\xff\x80", 2) == 0);
    return sink->stop;
}

static void profiles(void) {
    const char text[] = "中文!ǃ \0";
    const char wire[] = "中文!ǃ ·";
    const unsigned t = PB_PROFILE_TEXTUAL;
    expected(pb_encode_profile(text, LEN(text), t, "!!", 2), wire, LEN(wire));
    expected(pb_decode_profile(wire, LEN(wire), t, "!", 1), text, LEN(text));
    rejected(pb_decode_profile("\uF000ǃ", LEN("\uF000ǃ"), t, "!", 1), PB_V1_INVALID);
    expected(pb_decode_profile("!·", LEN("!·"), 0, "!", 1), "!\0", 2);
    rejected(pb_decode_profile("ǃ", LEN("ǃ"), 0, "!", 1), PB_V1_INVALID);
    expected(pb_decode_profile("ǃ", LEN("ǃ"), 0, NULL, 0), "!", 1);
    rejected(pb_decode_profile("!", 1, 0, NULL, 0), PB_V1_INVALID);
    pb_decode_report_t event = pb_decode_profile_report("!ǃ!", LEN("!ǃ!"), 0, "!", 1, 7, NULL, NULL);
    assert(event.invalid_events == 1 && event.invalid_bytes == LEN("ǃ"));
    expected(event.output, "!ǃ!", LEN("!ǃ!"));
    rejected(pb_decode_profile(" ", 1, PB_DECODE_STRIP_WS, " ", 1), 1);
    rejected(pb_decode_profile(" ", 1, PB_V1_AUTO, "!", 1), 1);
    rejected(pb_encode_profile(NULL, 0, t, NULL, 1), 1);
    rejected(pb_decode_profile(NULL, 0, t, NULL, 1), 1);
    for (int byte = 0; byte < 256; byte++) {
        const char ch = (char)byte;
        for (int mode = 0; mode < 2; mode++) {
            unsigned flags = mode ? t : 0;
            if (byte >= 32 && byte <= 126) {
                expected(pb_encode_profile(&ch, 1, flags, &ch, 1), &ch, 1);
                expected(pb_decode_profile(&ch, 1, flags, &ch, 1), &ch, 1);
                const char *glyph = pb_get_mapping((uint8_t)byte);
                size_t len = pb_get_mapping_len((uint8_t)byte);
                if (len > 1) {
                    if (mode) expected(pb_decode_profile(glyph, len, flags, &ch, 1), glyph, len);
                    else rejected(pb_decode_profile(glyph, len, flags, &ch, 1), PB_V1_INVALID);
                }
            } else {
                rejected(pb_encode_profile("A", 1, flags, &ch, 1), 1);
                rejected(pb_decode_profile("A", 1, flags, &ch, 1), 1);
            }
        }
    }
}

int main(void) {
#ifdef PB_NATIVE_C
    pb_init(NULL);
#endif
    profiles();
    /* All prior exports remain usable from the same packaged header. */
    expected(pb_encode("\0\n", 2, 0, NULL, 0), "·¶", LEN("·¶"));
    rejected(pb_encode("\0\n", 2, 0, "\0", 1), 1);
    rejected(pb_encode("!", 1, 0, NULL, 1), 1);
    expected(pb_encode("!\0\n", 3, 0, "!!", 2), "!·¶", LEN("!·¶"));
    expected(pb_decode("·¶", LEN("·¶"), 0), "\0\n", 2);
    expected(pb_decode_report("·", LEN("·"), 0, 0, NULL, NULL).output, "\0", 1);
    assert(pb_apply_range(8, 1, 1, 1, 3).length == 3);
    assert(pb_get_mapping_len(0) == 2 && !memcmp(pb_get_mapping(0), "·", 2));
    assert(pb_detect_hexlike("Οχ00", LEN("Οχ00")));
    expected(pb_hexlike_encode("A", 1, 0), "A", 1);
    expected(pb_hexlike_decode("Οχ00", LEN("Οχ00"), 0), "\0", 1);
    expected(pb_format("AB", 2, 1, 2, 0), "A B", 3);
    rejected(pb_format(NULL, 1, 1, 2, 0), 1);
    rejected(pb_encode(NULL, 1, 0, NULL, 0), 1);
    rejected(pb_decode(NULL, 1, 0), 1);
    rejected(pb_hexlike_encode(NULL, 1, 0), 1);
    rejected(pb_hexlike_decode(NULL, 1, 0), 1);
    assert(pb_crc32("123456789", 9) == 0xcbf43926);
    assert(pb_validate("·", LEN("·"), 0).is_valid);
    assert(!pb_validate(NULL, 1, 0).is_valid);
    assert(pb_detect_double_encode("¶", LEN("¶"), 0.05f).detected);
    const char source[] = "中 \0\n¶\uF000";
    const char wire[] = TAG "中 ·¶\uF000¶\uF000\uF000";
    expected(pb_encode_textual(source, LEN(source), 0), wire, LEN(wire));
    expected(pb_decode_v1(wire, LEN(wire), 0), source, LEN(source));
    expected(pb_encode_textual(NULL, 0, 0), TAG, LEN(TAG));
    expected(pb_decode_v1(NULL, 0, PB_V1_UNTAGGED), "", 0);
    expected(pb_decode_v1("\uF000ρΒ_·\uF000/ρΒ", LEN("\uF000ρΒ_·\uF000/ρΒ"), PB_V1_AUTO), "\0", 1);
    expected(pb_decode_v1("· ", LEN("· "), PB_V1_AUTO | PB_DECODE_SPACES_MODE), "\0 ", 2);
    expected(pb_encode_textual(TAG, LEN(TAG), 0), TAG "\uF000" TAG, LEN(TAG "\uF000" TAG));
    rejected(pb_encode_textual(TAG, LEN(TAG), PB_V1_GUARD), PB_V1_ALREADY_TAGGED);
    rejected(pb_encode_textual(NULL, 1, 0), 1);
    rejected(pb_decode_v1(NULL, 1, 0), 1);
    rejected(pb_decode_v1(NULL, 0, PB_V1_UNTAGGED | PB_V1_AUTO), 1);
    rejected(pb_decode_v1("\n", 1, PB_V1_UNTAGGED), PB_V1_INVALID);
    rejected(pb_decode_v1(BAD, LEN(BAD), 0), PB_V1_INVALID);
    rejected(pb_decode_v1("\uF000ρΤ2_", LEN("\uF000ρΤ2_"), PB_V1_AUTO), PB_V1_VERSION);
    rejected(pb_decode_v1("\uF000ρΤ", LEN("\uF000ρΤ"), PB_V1_AUTO), PB_V1_MALFORMED);
    rejected(pb_decode_v1("\uF000ρΒ_", LEN("\uF000ρΒ_"), 0), PB_V1_MISMATCH);
    rejected(pb_decode_v1("A", 1, 0), PB_V1_MISSING);
    rejected(pb_decode_v1_report(BAD, LEN(BAD), 0, SIZE_MAX, NULL, NULL).output, 1);
    sink_t sink = {0};
    pb_decode_report_t result = pb_decode_v1_report(BAD, LEN(BAD), 0, 7, report, &sink);
    assert(result.invalid_events == 1 && result.invalid_bytes == 2 && sink.calls == 1);
    expected(result.output, "\n\xff\x80" "A", 4);
    sink.stop = 1;
    rejected(pb_decode_v1_report(BAD, LEN(BAD), PB_V1_AUTO, 7, report, &sink).output, 2);
    assert(sink.calls == 2);
    char all[256];
    for (int i = 0; i < 256; ++i) all[i] = (char)i;
    pb_ffi_result_t bytewise = pb_encode(all, sizeof all, 0, NULL, 0);
    assert(!bytewise.error_code && bytewise.data);
    expected(pb_decode(bytewise.data, bytewise.len, 0), all, sizeof all);
    pb_free(bytewise.data, bytewise.len);
    pb_ffi_result_t hex = pb_hexlike_encode(all, sizeof all, 0);
    assert(!hex.error_code && hex.data);
    expected(pb_hexlike_decode(hex.data, hex.len, 0), all, sizeof all);
    pb_free(hex.data, hex.len);
    pb_ffi_result_t payload = pb_encode_textual(all, sizeof all, PB_V1_UNTAGGED);
    assert(!payload.error_code && payload.data);
    expected(pb_decode_v1(payload.data, payload.len, PB_V1_UNTAGGED), all, sizeof all);
    pb_free(payload.data, payload.len);
}
