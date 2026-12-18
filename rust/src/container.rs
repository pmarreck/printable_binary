//! Flat v1 file envelope. Only transport whitespace in data is disposable.
use crate::json_string;
use printable_binary::{encode_with_options, recovery, DecodeOptions, EncodeOptions};
use std::collections::BTreeMap;

fn crc(bytes: &[u8]) -> String {
    let mut sum = !0u32;
    for &byte in bytes {
        sum ^= u32::from(byte);
        for _ in 0..8 {
            sum = if sum & 1 == 1 {
                (sum >> 1) ^ 0xedb88320
            } else {
                sum >> 1
            };
        }
    }
    format!("{:08x}", !sum)
}

pub fn pack(input: &[u8], name: &str, spaces: bool) -> Vec<u8> {
    let payload = encode_with_options(input, EncodeOptions { spaces });
    format!("{{\n  \"format\": \"printable-binary-file\",\n  \"version\": 1,\n  \"filename\": \"{}\",\n  \"byte_length\": {},\n  \"crc32\": \"{}\",\n  \"crc32_encoded\": \"{}\",\n  \"data\": \"{}\"\n}}\n",
        json_string(name),input.len(),crc(input),crc(&payload),String::from_utf8_lossy(&payload)).into_bytes()
}

fn string(s: &mut &str) -> Option<String> {
    let mut chars = s.strip_prefix('"')?.chars();
    let mut value = String::new();
    while let Some(c) = chars.next() {
        match c {
            '"' => {
                *s = chars.as_str();
                return Some(value);
            }
            '\\' => value.push(match chars.next()? {
                c @ ('"' | '\\' | '/') => c,
                'n' => '\n',
                'r' => '\r',
                't' => '\t',
                'f' => '\x0c',
                'b' => '\x08',
                'u' => {
                    let mut n = 0;
                    for _ in 0..4 {
                        n = n * 16 + chars.next()?.to_digit(16)?;
                    }
                    char::from_u32(n)?
                }
                _ => return None,
            }),
            _ => value.push(c),
        }
    }
    None
}

fn fields(input: &[u8]) -> Option<BTreeMap<String, String>> {
    let mut s = std::str::from_utf8(input)
        .ok()?
        .trim()
        .strip_prefix('{')?
        .trim_start();
    let mut fields = BTreeMap::new();
    loop {
        let key = string(&mut s)?;
        s = s.trim_start().strip_prefix(':')?.trim_start();
        let value = if s.starts_with('"') {
            string(&mut s)?
        } else {
            let end = s.find([',', '}'])?;
            let value = s[..end].trim();
            if value.is_empty() || matches!(key.as_str(), "data" | "crc32" | "crc32_encoded") {
                return None;
            }
            s = &s[end..];
            value.to_owned()
        };
        if fields.insert(key, value).is_some() {
            return None;
        }
        s = s.trim_start();
        if s == "}" {
            return Some(fields);
        }
        s = s.strip_prefix(',')?.trim_start();
    }
}

pub fn unpack(input: &[u8]) -> Result<(Vec<u8>, bool), &'static str> {
    let fields = fields(input).ok_or("invalid container")?;
    if fields.get("format").map(String::as_str) != Some("printable-binary-file")
        || fields.get("version").map(String::as_str) != Some("1")
    {
        return Err("unknown container format");
    }
    let mut data = fields
        .get("data")
        .ok_or("missing container payload")?
        .to_owned();
    data.retain(|c| !matches!(c, '\r' | '\n' | '\t'));
    let mut warn = false;
    if let Some(check) = fields.get("crc32_encoded") {
        if !check.eq_ignore_ascii_case(&crc(data.as_bytes())) {
            warn = data.contains(' ') && data.contains('␣');
            data.retain(|c| c != ' ');
            if !check.eq_ignore_ascii_case(&crc(data.as_bytes())) {
                return Err("container crc32_encoded mismatch");
            }
        }
    }
    let decoded = recovery::decode_bytewise(
        data.as_bytes(),
        DecodeOptions {
            spaces: true,
            strip_whitespace: false,
        },
        |_| Err("invalid container glyph"),
    )?
    .bytes;
    if fields
        .get("crc32")
        .is_some_and(|s| !s.eq_ignore_ascii_case(&crc(&decoded)))
    {
        return Err("container crc32 mismatch");
    }
    if fields
        .get("byte_length")
        .is_some_and(|s| s.parse() != Ok(decoded.len()))
    {
        return Err("container byte length mismatch");
    }
    Ok((decoded, warn))
}
