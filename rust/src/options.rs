use std::error::Error;

#[derive(Default)]
pub struct Options {
    pub decode: bool,
    pub spaces: bool,
    pub strip: bool,
    pub textual: bool,
    pub auto: bool,
    pub untagged: bool,
    pub raw_input: bool,
    pub strict: bool,
    pub ndjson: bool,
    pub preserve: String,
    pub profile: Preserve,
    pub passthrough: bool,
    pub hex: bool,
    pub container: bool,
    pub format: Option<(usize, usize)>,
    pub file: Option<String>,
    pub skip_check: bool,
    pub report: Option<Report>,
    pub start: isize,
    pub end: Option<usize>,
}

#[derive(Clone, Copy)]
pub enum Report {
    Json,
    Csv,
    Table,
    Help,
    About,
}

pub const HELP: &str = "Usage: printable-binary-rs [options] [file|-] [start-end]
Options:
  -d, --decode           Decode input (default: encode)
  --textual              Preserve Unicode, tagged by default
  --untagged             Use an explicit textual payload
  --raw-input            Encode literal leading tags
  --decode-auto          Decode tagged textual/bytewise or legacy bytewise
  --strict               Suppress output on decode errors
  --ndjson-stderr        Emit structured error events and summary
  -s, --spaces           Preserve literal spaces
  -t, --tabs             Preserve tabs
  -n, --crlf             Preserve CR and LF
  -w, --preserve-whitespace   Preserve all four
  -P, --preserve CHARS   Keep printable ASCII on both sides (untagged only)
  -S, --strip-whitespace Ignore transport whitespace
  -p, --passthrough      Send input to stdout, encoded bytes to stderr
  -X, --hexlike          Encode/decode hex runs marked with Greek Οχ
  -C, --container        Encode/decode a .pbf.json file
  -f, --format[=NxM]     Group glyphs (default 8x10)
  --range X-Y, --start X, --end Y    Inclusive byte offsets
  --no-double-encode-check   Disable the double encoding warning
  --mappings, --mappings-csv, --mappings-json   Dump active byte map
  --about                Show version and platform
  -h, --help             Show help";

fn number(s: &str) -> Option<usize> {
    if let Some(hex) = s.strip_prefix("0x").or_else(|| s.strip_prefix("0X")) {
        usize::from_str_radix(hex, 16).ok()
    } else {
        s.parse().ok()
    }
}

fn range(s: &str) -> Option<(isize, Option<usize>)> {
    let (lo, hi) = s.split_once('-')?;
    if s == "-" {
        return None;
    }
    let start = if lo.is_empty() {
        0
    } else {
        number(lo)?.try_into().ok()?
    };
    Some((
        start,
        if hi.is_empty() {
            None
        } else {
            Some(number(hi)?)
        },
    ))
}

fn groups(s: &str) -> Option<(usize, usize)> {
    let (n, m) = s.split_once('x')?;
    let pair = (n.parse().ok()?, m.parse().ok()?);
    (pair.0 > 0 && pair.1 > 0).then_some(pair)
}

impl Options {
    pub fn parse(args: &[String]) -> Result<Self, Box<dyn Error>> {
        let mut o = Self::default();
        let mut args = args.iter().peekable();
        let mut positional = false;
        while let Some(arg) = args.next() {
            let (name, value) = arg.split_once('=').unwrap_or((arg, ""));
            let mut required = || -> Result<&str, &str> {
                if arg.contains('=') {
                    Ok(value)
                } else {
                    args.next().map(String::as_str).ok_or("missing value")
                }
            };
            let flags = match name {
                _ if positional => {
                    o.set_file(arg)?;
                    continue;
                }
                "--" => {
                    positional = true;
                    continue;
                }
                "--range" => {
                    (o.start, o.end) = range(required()?).ok_or("invalid range")?;
                    continue;
                }
                "--start" => {
                    let s = required()?;
                    o.start = if s.starts_with('-') {
                        s.parse()?
                    } else {
                        number(s).ok_or("invalid start")?.try_into()?
                    };
                    continue;
                }
                "--end" => {
                    o.end = Some(number(required()?).ok_or("invalid end")?);
                    continue;
                }
                "--preserve" | "-P" => {
                    o.profile = Preserve::new(required()?.as_bytes())?;
                    continue;
                }
                "--format" | "-f" => {
                    o.format = Some(if arg.contains('=') {
                        groups(value).ok_or("invalid format")?
                    } else if let Some(pair) = args.peek().and_then(|s| groups(s)) {
                        args.next();
                        pair
                    } else {
                        (8, 10)
                    });
                    continue;
                }
                _ if name.starts_with('-') && arg.contains('=') => {
                    return Err("unexpected option value".into())
                }
                "--mappings" => {
                    o.report = Some(Report::Table);
                    continue;
                }
                "--mappings-json" => {
                    o.report = Some(Report::Json);
                    continue;
                }
                "--mappings-csv" => {
                    o.report = Some(Report::Csv);
                    continue;
                }
                "--about" => {
                    o.report = Some(Report::About);
                    continue;
                }
                "--help" => "h",
                "--decode" => "d",
                "--spaces" | "--preserve-spaces" => "s",
                "--tabs" | "--preserve-tabs" => "t",
                "--crlf" | "--preserve-newlines" => "n",
                "--preserve-whitespace" => "w",
                "--strip-whitespace" => "S",
                "--hexlike" => "X",
                "--container" => "C",
                "--passthrough" => "p",
                "--textual" => {
                    o.textual = true;
                    continue;
                }
                "--decode-auto" => {
                    o.auto = true;
                    o.decode = true;
                    continue;
                }
                "--untagged" => {
                    o.untagged = true;
                    continue;
                }
                "--raw-input" => {
                    o.raw_input = true;
                    continue;
                }
                "--strict" => {
                    o.strict = true;
                    continue;
                }
                "--ndjson-stderr" => {
                    o.ndjson = true;
                    continue;
                }
                "--no-double-encode-check" => {
                    o.skip_check = true;
                    continue;
                }
                _ if arg.starts_with('-') && arg != "-" => &arg[1..],
                _ => {
                    if let Some(bounds) = range(arg) {
                        (o.start, o.end) = bounds;
                    } else {
                        o.set_file(arg)?;
                    }
                    continue;
                }
            };
            for flag in flags.chars() {
                match flag {
                    'h' => o.report = Some(Report::Help),
                    'd' => o.decode = true,
                    's' => o.spaces = true,
                    't' => o.preserve.push('\t'),
                    'n' => o.preserve.push_str("\r\n"),
                    'w' => {
                        o.spaces = true;
                        o.preserve.push_str("\t\r\n");
                    }
                    'S' => o.strip = true,
                    'X' => o.hex = true,
                    'C' => o.container = true,
                    'p' => o.passthrough = true,
                    'f' => o.format = Some((8, 10)),
                    _ => return Err(format!("unknown option {arg}").into()),
                }
            }
        }
        if o.profile != Preserve::default()
            && (o.container
                || o.hex
                || o.auto
                || o.textual && !o.untagged
                || o.strip && o.profile.contains(b' '))
        {
            return Err("--preserve requires untagged data without --container, --hexlike or stripping preserved space".into());
        }
        if o.container && !o.preserve.is_empty() {
            return Err("incompatible preservation and container options".into());
        }
        if o.textual && (o.auto || o.strip)
            || (o.untagged || o.raw_input) && !o.textual
            || o.raw_input && o.decode
            || o.strict && !o.decode
            || (o.textual || o.auto)
                && (o.container
                    || o.hex
                    || o.format.is_some()
                    || o.passthrough
                    || !o.preserve.is_empty())
            || (o.ndjson || o.strict) && (o.container || o.hex || o.passthrough && !o.decode)
            || o.container && o.hex
            || !o.preserve.is_ascii()
        {
            return Err("incompatible codec options".into());
        }
        Ok(o)
    }
    fn set_file(&mut self, path: &str) -> Result<(), &'static str> {
        if self.file.replace(path.to_owned()).is_some() {
            Err("multiple input files")
        } else {
            Ok(())
        }
    }
}
use printable_binary::Preserve;
