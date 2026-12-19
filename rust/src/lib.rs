//! PrintableBinary — bytewise and canonical Unicode-preserving textual codecs.
//!
//! The bytewise functions produce byte-identical output to Zig/C/Lua/JS (same
//! `character_map.txt`). Built for a Rust-GUI <-> Zig-core transport: the
//! `*_into` variants reuse a caller-owned buffer for zero per-message allocation.
//! The separate [`textual`] module preserves readable Unicode in arbitrary bytes
//! and [`decode_auto`] supports new tagged values alongside legacy bytewise logs.
include!(concat!(env!("OUT_DIR"), "/map.rs"));

/// Canonical Unicode-preserving encoding of arbitrary bytes.
pub mod textual;
/// Byte-preserving decode recovery with exact event counts and injected diagnostics.
pub mod recovery;
mod textual_policy;

/// Decode a tagged value, or a legacy untagged bytewise value.
pub fn decode_auto(input: &[u8]) -> Result<Vec<u8>, textual::DecodeError> {
	decode_auto_with_options(input, DecodeOptions::default())
}

/// Validated per-call alphabet for untagged payloads. Use the same value at
/// both ends. This never changes the canonical map or tagged v1 data.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct Preserve(u128);

impl Preserve {
    // @big_o {"function":"Preserve::new","id":"ascii_list","n":"list bytes","work":"byte checks","model":"O(n)"}
    pub fn new(chars: &[u8]) -> Result<Self, &'static str> {
        let mut bits = 0;
        for &b in chars {
            if !(32..=126).contains(&b) {
                return Err("--preserve requires printable ASCII (0x20..0x7e)");
            }
            bits |= 1u128 << b;
        }
        Ok(Self(bits))
    }

    pub fn contains(self, byte: u8) -> bool {
        byte < 128 && self.0 & (1u128 << byte) != 0
    }

    // @big_o {"function":"Preserve::encode","id":"bytewise_profile","n":"input bytes","work":"table probes","model":"O(n)"}
    pub fn encode(self, input: &[u8]) -> Vec<u8> {
        let mut out = Vec::with_capacity(encode_bound(input.len()));
        encode_into_profile(input, &mut out, EncodeOptions::default(), self);
        out
    }
}

/// Legacy options apply only to bytewise values, not canonical textual data.
pub fn decode_auto_with_options(
	input: &[u8],
	options: DecodeOptions,
) -> Result<Vec<u8>, textual::DecodeError> {
	match textual::frame(input)? {
		Some((textual::Kind::Textual, _, _)) => textual::decode(input),
		Some((textual::Kind::Bytewise, payload, _)) => Ok(decode_with_options(payload, options)),
		None => Ok(decode_with_options(input, options)),
	}
}

/// Encoding choices; defaults retain the canonical raw mapping.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct EncodeOptions {
    /// Preserve source ASCII spaces literally instead of using the space glyph.
    pub spaces: bool,
}

/// Decoding choices; defaults preserve unrecognized bytes and literal whitespace.
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
pub struct DecodeOptions {
    /// Preserve literal ASCII spaces even when transport whitespace is stripped.
    pub spaces: bool,
    /// Ignore literal ASCII space, TAB, CR, and LF; encoded data is still decoded.
    pub strip_whitespace: bool,
}

/// Worst-case encoded length: every byte maps to at most a 3-byte glyph.
#[inline]
pub fn encode_bound(len: usize) -> usize {
    len * 3
}

/// Encode raw bytes to printable-binary UTF-8 (allocating).
pub fn encode(input: &[u8]) -> Vec<u8> {
    encode_with_options(input, EncodeOptions::default())
}

/// Encode with explicit preservation options, returning an owned buffer.
pub fn encode_with_options(input: &[u8], options: EncodeOptions) -> Vec<u8> {
    let mut out = Vec::with_capacity(encode_bound(input.len()));
    encode_into_with_options(input, &mut out, options);
    out
}

/// Encode into a caller-owned buffer (cleared, then filled). Reuses the buffer's
/// allocation across calls — zero allocations per message after warm-up.
pub fn encode_into(input: &[u8], out: &mut Vec<u8>) {
    encode_into_with_options(input, out, EncodeOptions::default());
}

/// Encode with explicit options into a cleared, reusable caller-owned buffer.
pub fn encode_into_with_options(input: &[u8], out: &mut Vec<u8>, options: EncodeOptions) {
    encode_into_profile(input, out, options, Preserve::default());
}

fn encode_into_profile(input: &[u8], out: &mut Vec<u8>, options: EncodeOptions, profile: Preserve) {
    out.clear();
    out.reserve(encode_bound(input.len()));
    for &b in input {
        if profile.contains(b) || options.spaces && b == b' ' {
            out.push(b);
            continue;
        }
        let (off, len) = ENCODE[b as usize];
        let (off, len) = (off as usize, len as usize);
        out.extend_from_slice(&MAP_DATA[off..off + len]);
    }
}

#[inline]
fn utf8_len(b: u8) -> usize {
    if b < 0x80 {
        1
    } else if b < 0xE0 {
        2
    } else if b < 0xF0 {
        3
    } else {
        4
    }
}

/// Decode printable-binary UTF-8 back to raw bytes (allocating). Unrecognized
/// sequences pass through unchanged, matching the other implementations.
pub fn decode(input: &[u8]) -> Vec<u8> {
    decode_with_options(input, DecodeOptions::default())
}

/// Decode with explicit whitespace options, returning an owned buffer.
pub fn decode_with_options(input: &[u8], options: DecodeOptions) -> Vec<u8> {
    let mut out = Vec::with_capacity(input.len());
    decode_into_with_options(input, &mut out, options);
    out
}

/// Decode into a caller-owned buffer (cleared, then filled).
pub fn decode_into(input: &[u8], out: &mut Vec<u8>) {
    decode_into_with_options(input, out, DecodeOptions::default());
}

/// Decode with explicit options into a cleared, reusable caller-owned buffer.
pub fn decode_into_with_options(input: &[u8], out: &mut Vec<u8>, options: DecodeOptions) {
	let result = recovery::decode_bytewise_into(input, out, options, |_| Ok::<_, std::convert::Infallible>(()));
	match result { Ok(_) => {}, Err(never) => match never {} }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn round_trip_all_256_single_bytes() {
        for b in 0u16..256 {
            let b = b as u8;
            let dec = decode(&encode(&[b]));
            assert_eq!(dec, vec![b], "byte {b:#04x} did not round-trip");
        }
    }

    #[test]
    fn round_trip_mixed_buffer() {
        let mut data: Vec<u8> = (0u16..256).map(|x| x as u8).collect();
        data.extend_from_slice(b"Hello, World!\x00\xff\n\t");
        assert_eq!(decode(&encode(&data)), data);
    }

    #[test]
    fn zero_alloc_into_matches_allocating() {
        let data = b"transport \x00\x01\xfe\xff frame";
        let mut ebuf = Vec::new();
        encode_into(data, &mut ebuf);
        assert_eq!(ebuf, encode(data));
        let mut dbuf = Vec::new();
        decode_into(&ebuf, &mut dbuf);
        assert_eq!(dbuf, data.to_vec());
    }
}
