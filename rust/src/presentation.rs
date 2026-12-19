use crate::json_string;
use crate::options::Report;
use printable_binary::{encode, Preserve};
use std::io::{self, Write};

const OX: &[u8] = "Οχ".as_bytes();

pub fn hexlike(input: &[u8], spaces: bool) -> Vec<u8> {
    let mut out = Vec::new();
    let mut prior = None;
    let hex = b"0123456789ABCDEF";
    for &b in input {
        let literal = b.is_ascii_alphanumeric() || b".@^_".contains(&b) || spaces && b == 32;
        if prior != Some(literal) {
            if prior.is_some() {
                out.push(32);
            }
            if !literal {
                out.extend(OX);
            }
            prior = Some(literal);
        }
        if literal {
            out.push(b)
        } else {
            out.push(hex[(b >> 4) as usize]);
            out.push(hex[(b & 15) as usize]);
        }
    }
    out
}

pub fn has_hex(input: &[u8]) -> bool {
    input
        .windows(OX.len() + 2)
        .any(|w| w.starts_with(OX) && w[OX.len()..].iter().all(u8::is_ascii_hexdigit))
}

pub fn unhex(mut input: &[u8]) -> Vec<u8> {
    let mut out = Vec::new();
    while !input.is_empty() {
        if input[0] == 32 && input[1..].starts_with(OX) {
            input = &input[1..];
        }
        if let Some(hex) = input.strip_prefix(OX) {
            input = hex;
            while let [a, b, rest @ ..] = input {
                let (Some(h), Some(l)) = ((*a as char).to_digit(16), (*b as char).to_digit(16))
                else {
                    break;
                };
                out.push((h * 16 + l) as u8);
                input = rest;
            }
            input = input.strip_prefix(b" ").unwrap_or(input);
        } else {
            out.push(input[0]);
            input = &input[1..];
        }
    }
    out
}

pub fn likely_encoded(input: &[u8]) -> bool {
    if input.is_ascii() {
        return false;
    }
    let Ok(text) = std::str::from_utf8(input) else {
        return false;
    };
    let glyphs = encode(&(0..=255).collect::<Vec<_>>());
    let glyphs = String::from_utf8_lossy(&glyphs);
    let sample = text.chars().take(4096);
    let n = sample.clone().count();
    sample
        .filter(|c| !c.is_ascii() && glyphs.contains(*c))
        .count()
        * 20
        > n
}

pub fn format_bytes(
    input: &[u8],
    preserve: &str,
    profile: Preserve,
    spaces: bool,
    format: Option<(usize, usize)>,
) -> Vec<u8> {
    let table: Vec<_> = (0..=255)
        .map(|b| {
            if profile.contains(b) || preserve.as_bytes().contains(&b) || spaces && b == 32 {
                vec![b]
            } else {
                encode(&[b])
            }
        })
        .collect();
    let mut output = Vec::with_capacity(input.len());
    for (i, &b) in input.iter().enumerate() {
        if let Some((size, groups)) = format {
            if i > 0 && i % size == 0 {
                output.push(if (i / size) % groups == 0 { b'\n' } else { 32 });
            }
        }
        output.extend_from_slice(&table[b as usize]);
    }
    output
}

fn ascii(b: u8) -> String {
    const CONTROLS: [&str; 33] = [
        "NUL", "SOH", "STX", "ETX", "EOT", "ENQ", "ACK", "BEL", "BS", "HT", "LF", "VT", "FF", "CR",
        "SO", "SI", "DLE", "DC1", "DC2", "DC3", "DC4", "NAK", "SYN", "ETB", "CAN", "EM", "SUB",
        "ESC", "FS", "GS", "RS", "US", "SPACE",
    ];
    match b {
        0..=32 => CONTROLS[b as usize].into(),
        33..=126 => format!("'{}'", b as char),
        127 => "DEL".into(),
        _ => format!("0x{b:02X}"),
    }
}

pub fn mappings(kind: Report, mut out: impl Write) -> io::Result<()> {
    match kind {
        Report::Table => writeln!(out, "Byte   Hex    ASCII  Mapping")?,
        Report::Csv => writeln!(out, "byte,hex,dec,ascii,mapping")?,
        Report::Json => writeln!(out, "[")?,
        Report::Help | Report::About => return Err(io::Error::other("not a mapping report")),
    }
    for b in 0..=255 {
        let name = ascii(b);
        let bytes = encode(&[b]);
        let glyph = String::from_utf8_lossy(&bytes);
        match kind {
            Report::Table=>writeln!(out,"{b:3}    0x{b:02X}   {name:5}  {glyph}")?,
            Report::Csv=>writeln!(out,"{b},0x{b:02X},{b},\"{}\",\"{}\"",name.replace('"',"\"\""),glyph.replace('"',"\"\""))?,
            Report::Json=>writeln!(out,"  {{\"byte\":{b},\"hex\":\"0x{b:02X}\",\"dec\":{b},\"ascii\":\"{}\",\"mapping\":\"{}\"}}{}",
                json_string(&name),json_string(&glyph),if b==255 {""} else {","})?,
            Report::Help|Report::About=>unreachable!(),
        }
    }
    if matches!(kind, Report::Json) {
        writeln!(out, "]")?;
    }
    Ok(())
}
