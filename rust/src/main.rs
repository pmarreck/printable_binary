//! CLI adapter: automatic recovery, injected diagnostics and raw stdout.
#![forbid(unsafe_code)]
mod container;
mod options;
mod presentation;

use crate::container::{pack, unpack};
use crate::options::{Options, Report, HELP};
use crate::presentation::{format_bytes, has_hex, hexlike, likely_encoded, mappings, unhex};
use printable_binary::{
    encode_with_options, recovery, textual, DecodeOptions, EncodeOptions, Preserve,
};
use std::io::{Read, Write};
use std::process::ExitCode;
use std::time::Instant;
fn stats_enabled() -> bool {
    !matches!(
        std::env::var("PRINTABLE_BINARY_MUTE_STATS").ok().as_deref(),
        Some("1" | "true" | "yes")
    )
}
fn about() {
    let pf = match (std::env::consts::OS, std::env::consts::ARCH) {
        ("linux", "x86_64") => "linux-amd64",
        ("linux", "aarch64") => "linux-arm64",
        ("macos", "aarch64") => "macos-arm64",
        ("windows", "x86_64") => "mswin-amd64",
        ("windows", "aarch64") => "mswin-arm64",
        _ => panic!("unsupported compilation platform"),
    };
    let variant = if cfg!(target_env = "gnu") {
        " VARIANT=gnu"
    } else if cfg!(target_env = "musl") {
        " VARIANT=musl"
    } else {
        ""
    };
    println!(
        "printable-binary {} (Rust) Encode bytes as printable UTF-8; PF={pf}{variant}",
        env!("CARGO_PKG_VERSION")
    );
}
fn event(
    writer: &mut impl Write,
    event: recovery::ErrorEvent<'_>,
    ndjson: bool,
) -> std::io::Result<()> {
    if ndjson {
        write!(writer, "{{\"type\":\"error\",\"input_offset\":{},\"output_offset\":{},\"input_length\":{},\"output_length\":{},\"hex\":\"",
			event.input_offset, event.output_offset, event.input_length, event.output_length)?;
    } else {
        write!(writer, "Error: invalid encoded input input_offset={} output_offset={} input_length={} output_length={} hex=",
			event.input_offset, event.output_offset, event.input_length, event.output_length)?;
    }
    const HEX: &[u8] = b"0123456789abcdef";
    let mut buffer = [0u8; 512];
    for chunk in event.bytes.chunks(256) {
        for (index, &byte) in chunk.iter().enumerate() {
            buffer[index * 2] = HEX[(byte >> 4) as usize];
            buffer[index * 2 + 1] = HEX[(byte & 15) as usize];
        }
        writer.write_all(&buffer[..chunk.len() * 2])?;
    }
    writer.write_all(if ndjson { b"\"}\n" } else { b"\n" })
}
fn run(args: &[String], stderr: &mut impl Write) -> Result<u8, Box<dyn std::error::Error>> {
    let options = Options::parse(args)?;
    if let Some(kind) = options.report {
        match kind {
            Report::Help => println!("{HELP}"),
            Report::About => about(),
            _ => mappings(kind, std::io::stdout().lock())?,
        }
        return Ok(0);
    }
    let started = Instant::now();
    let path = options.file.as_deref().filter(|s| *s != "-");
    let source = if let Some(file) = path {
        std::fs::read(file)?
    } else {
        let mut bytes = Vec::new();
        std::io::stdin().read_to_end(&mut bytes)?;
        bytes
    };
    let mut warn = |s: &str| -> std::io::Result<()> {
        if !options.ndjson {
            writeln!(stderr, "Warning: {s}")?;
        }
        Ok(())
    };
    if std::env::var_os("PRINTABLE_BINARY_MAP").is_some() {
        warn("PRINTABLE_BINARY_MAP is ignored by the Rust build (compiled-in map)")?;
    }
    let base = if options.start < 0 {
        source.len().saturating_sub(options.start.unsigned_abs())
    } else {
        options.start as usize
    };
    let end = options
        .end
        .map(|n| n.saturating_add(1))
        .unwrap_or(source.len());
    if base > source.len() {
        warn("start offset exceeds input size")?;
    } else if options.end.is_some_and(|n| n < base) {
        warn("start exceeds end, empty range")?;
    } else if end > source.len() {
        warn("end exceeds input size, clamping")?;
    }
    let input = source.get(base..end.min(source.len())).unwrap_or_default();
    if options.decode && options.passthrough {
        warn("--passthrough ignored in decode mode")?;
    }
    if options.decode && options.spaces && options.strip && input.windows(2).any(|s| s == b"\n ") {
        warn("spaces after newline are treated as data in --spaces mode")?;
    }
    if !options.textual && !options.auto && !options.container {
        if options.decode && !options.hex && has_hex(input) {
            warn("possible hexlike input; use -dX")?;
        }
        if !options.decode && !options.skip_check && likely_encoded(input) {
            warn("input may already be encoded")?;
        }
    }
    let decode_options = DecodeOptions {
        spaces: options.spaces,
        strip_whitespace: options.strip,
    };
    let result = if options.container {
        let bytes = if options.decode {
            let (data, ambiguous) = unpack(input)?;
            if ambiguous {
                warn("literal spaces treated as formatting because ␣ was also present")?;
            }
            data
        } else {
            let name = path
                .and_then(|p| std::path::Path::new(p).file_name())
                .and_then(|n| n.to_str())
                .unwrap_or("");
            pack(input, name, options.spaces)
        };
        recovery::Decoded {
            bytes,
            summary: recovery::Summary::default(),
        }
    } else if options.hex {
        let bytes = if options.decode {
            if !has_hex(input) {
                warn("no hexlike content detected")?;
            }
            if likely_encoded(input) {
                warn("input looks like printable-binary")?;
            }
            unhex(input)
        } else {
            hexlike(input, options.spaces)
        };
        recovery::Decoded {
            bytes,
            summary: recovery::Summary::default(),
        }
    } else if options.decode {
        let emit = |mut item: recovery::ErrorEvent<'_>| {
            item.input_offset += base;
            event(stderr, item, options.ndjson)
        };
        if options.auto {
            recovery::decode_auto(&input, decode_options, emit)?
        } else if options.textual {
            if options.untagged {
                recovery::decode_textual_payload_with(input, options.profile, emit)?
            } else {
                recovery::decode_textual(&input, emit)?
            }
        } else {
            recovery::decode_bytewise_with(input, decode_options, options.profile, emit)?
        }
    } else {
        let bytes = if options.textual {
            if !options.untagged && !options.raw_input && textual::has_reserved_prefix(&input) {
                return Err(
                    "input starts with a reserved tag; use --raw-input for literal input".into(),
                );
            }
            if options.untagged {
                textual::encode_payload_with(input, options.profile)
            } else {
                textual::encode(&input)
            }
        } else if options.format.is_some()
            || !options.preserve.is_empty()
            || options.spaces && options.profile != Preserve::default()
        {
            format_bytes(
                input,
                &options.preserve,
                options.profile,
                options.spaces,
                options.format,
            )
        } else if options.profile != Preserve::default() && !options.spaces {
            options.profile.encode(input)
        } else {
            encode_with_options(
                input,
                EncodeOptions {
                    spaces: options.spaces,
                },
            )
        };
        recovery::Decoded {
            bytes,
            summary: recovery::Summary::default(),
        }
    };
    let suppress = options.strict && result.summary.invalid_events != 0;
    let mut stdout = std::io::stdout().lock();
    if options.passthrough && !options.decode {
        stdout.write_all(input)?;
        stderr.write_all(&result.bytes)?;
        writeln!(stderr)?;
    } else if !suppress {
        stdout.write_all(&result.bytes)?;
    }
    stdout.flush()?;
    let elapsed = started.elapsed().as_secs_f64().max(0.0005);
    let mb = source.len() as f64 / 1_000_000.0;
    if options.ndjson {
        writeln!(stderr, "{{\"type\":\"summary\",\"invalid_events\":{},\"invalid_bytes\":{},\"input_bytes\":{},\"output_bytes\":{},\"complete\":true,\"elapsed_seconds\":{},\"input_mbps\":{},\"debug\":{}}}",
			result.summary.invalid_events, result.summary.invalid_bytes, source.len(),
			if suppress { 0 } else { result.bytes.len() }, elapsed, mb / elapsed, cfg!(debug_assertions))?;
    } else {
        if result.summary.invalid_events != 0 {
            writeln!(
                stderr,
                "Invalid input: {} events, {} bytes",
                result.summary.invalid_events, result.summary.invalid_bytes
            )?;
        }
        if stats_enabled() {
            writeln!(
                stderr,
                "Input throughput: {mb:.2} MB read in {elapsed:.3} s ({:.2} MB/s)",
                mb / elapsed
            )?;
        }
    }
    Ok(result.summary.exit_code())
}
fn json_string(input: &str) -> String {
    let mut output = String::new();
    for character in input.chars() {
        match character {
            '"' => output.push_str("\\\""),
            '\\' => output.push_str("\\\\"),
            c if c <= '\u{1f}' => output.push_str(&format!("\\u{:04x}", c as u32)),
            c => output.push(c),
        }
    }
    output
}
fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let ndjson = args.iter().any(|arg| arg == "--ndjson-stderr");
    let mut stderr = std::io::stderr().lock();
    if cfg!(debug_assertions) && !ndjson {
        let _ = writeln!(stderr, "\x1b[33mDEBUG BUILD!\x1b[0m");
    }
    match run(&args, &mut stderr) {
        Ok(status) => ExitCode::from(status),
        Err(error) => {
            if ndjson {
                let _ = writeln!(
                    stderr,
                    "{{\"type\":\"error\",\"fatal\":true,\"message\":\"{}\"}}",
                    json_string(&error.to_string())
                );
                let _ = writeln!(stderr, "{{\"type\":\"summary\",\"complete\":false,\"invalid_events\":null,\"invalid_bytes\":null,\"input_bytes\":null,\"output_bytes\":null}}");
            } else {
                let _ = writeln!(stderr, "Error: {error}");
            }
            ExitCode::FAILURE
        }
    }
}
