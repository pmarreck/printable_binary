/* Driver shared by both C frontends. All codec policy lives behind the ABI. */
#ifndef PB_CLI_TEXTUAL_H
#define PB_CLI_TEXTUAL_H

static void print_textual_usage(void) {
    fprintf(stderr, "  --textual          Encode textual v1 or decode tagged textual input with -d\n");
    fprintf(stderr, "  --untagged         Use an explicit untagged textual payload\n");
    fprintf(stderr, "  --raw-input        Encode a literal leading tag with --textual\n");
    fprintf(stderr, "  --decode-auto      Decode textual/bytewise tags or legacy bytewise input\n");
}

static bool codec_option(options_t *opts, const char *name) {
    if (!strcmp(name, "textual")) opts->textual = true;
    else if (!strcmp(name, "untagged")) opts->untagged = true;
    else if (!strcmp(name, "raw-input")) opts->raw_input = true;
    else if (!strcmp(name, "decode-auto")) opts->auto_decode = opts->decode_mode = true;
    else return false;
    return true;
}

static void select_preserve(options_t *opts, const char *chars) {
    if (!chars) {
        fprintf(stderr, "Error: --preserve requires a value\n");
        exit(1);
    }
    for (const unsigned char *p = (const unsigned char *)chars; *p; p++) {
        if (*p < 32 || *p > 126) {
            fprintf(stderr, "Error: --preserve requires printable ASCII (0x20..0x7e)\n");
            exit(1);
        }
    }
    opts->preserve_chars = chars;
}

static bool valid_codec_options(const options_t *opts) {
    if ((opts->raw_input || opts->untagged) && !opts->textual)
        fprintf(stderr, "Error: --untagged/--raw-input requires --textual\n");
    else if (opts->raw_input && opts->decode_mode)
        fprintf(stderr, "Error: --raw-input requires textual encoding, not decoding\n");
    else if (*opts->preserve_chars && (opts->container_mode || opts->hexlike_mode || opts->auto_decode ||
             (opts->textual && !opts->untagged)))
        fprintf(stderr, "Error: --preserve requires bytewise or --textual --untagged without --container or --hexlike\n");
    else if (opts->strip_whitespace && strchr(opts->preserve_chars, ' '))
        fprintf(stderr, "Error: --strip-whitespace conflicts with --preserve of space\n");
    else if ((opts->textual || opts->auto_decode) &&
            (opts->container_mode || opts->hexlike_mode || opts->format_mode ||
             opts->passthrough_mode || opts->tabs_mode || opts->crlf_mode ||
             (opts->textual && (opts->strip_whitespace || opts->auto_decode))))
        fprintf(stderr, "Error: incompatible options for textual/tag-aware mode\n");
    else return true;
    return false;
}

static const char *codec_error(int code) {
    switch (code) {
        case PB_V1_MISSING: return "MissingTag";
        case PB_V1_MISMATCH: return "MismatchedTag";
        case PB_V1_MALFORMED: return "MalformedTag";
        case PB_V1_VERSION: return "UnsupportedVersion";
        case PB_V1_ALREADY_TAGGED: return "input starts with a reserved tag; use --raw-input to encode literal source bytes";
        default: return "codec or diagnostic output failed";
    }
}

static int convert_v1(const options_t *opts, const char *input, size_t len, size_t base,
                      bool stats, size_t *events, size_t *invalid, size_t *written) {
    unsigned flags = opts->untagged ? PB_V1_UNTAGGED : 0;
    size_t count = strlen(opts->preserve_chars);
    pb_ffi_result_t result;
    if (opts->decode_mode) {
        if (opts->auto_decode) {
            flags |= PB_V1_AUTO;
            if (opts->spaces_mode) flags |= PB_DECODE_SPACES_MODE;
            if (opts->strip_whitespace) flags |= PB_DECODE_STRIP_WS;
        }
        pb_decode_report_t report = count
            ? pb_decode_profile_report(input, len, PB_PROFILE_TEXTUAL, opts->preserve_chars, count,
                                       base, pb_cli_event, stderr)
            : pb_decode_v1_report(input, len, flags, base, pb_cli_event, stderr);
        *events = report.invalid_events;
        *invalid = report.invalid_bytes;
        result = report.output;
    } else {
        if (!opts->raw_input && !opts->untagged) flags |= PB_V1_GUARD;
        result = count ? pb_encode_profile(input, len, PB_PROFILE_TEXTUAL, opts->preserve_chars, count)
                       : pb_encode_textual(input, len, flags);
    }
    if (result.error_code) {
        fprintf(stderr, "Error: %s\n", codec_error(result.error_code));
        return 1;
    }
    if (stats) fprintf(stderr, "Processed %zu input bytes to %zu output bytes\n", len, result.len);
    if ((!opts->strict || !*events) && result.len)
        *written = fwrite(result.data, 1, result.len, stdout);
    pb_free(result.data, result.len);
    return 0;
}
#endif
