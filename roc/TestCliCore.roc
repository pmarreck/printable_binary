import CliCore
import Map

expect {
	match CliCore.parse(["-P", "!\n"]) {
		ParseError(_) => True
		_ => False
	}
}

expect {
	match CliCore.parse(["-P", " ", "-S", "-d"]) {
		ParseError(_) => True
		_ => False
	}
}

expect {
	match CliCore.parse(["--strict", "--ndjson-stderr", "-d"]) {
		Run(options) => options.strict and options.ndjson_stderr and options.decode
		_ => False
	}
}

expect {
	options = { ..CliCore.default_options, range_start: Present(-3) }
	CliCore.range_input("abcde".to_utf8(), options) == { bytes: "cde".to_utf8(), input_base: 2 }
}

expect {
	options = { ..CliCore.default_options, range_start: Present(-99) }
	CliCore.range_input("abcde".to_utf8(), options) == { bytes: "abcde".to_utf8(), input_base: 0 }
}

expect {
	match CliCore.parse(["-d", "--spaces", "-S", "--range", "0x05-0x09", "input.bin"]) {
		Run(options) =>
			options.decode
				and options.spaces
					and options.strip_whitespace
						and options.range_start == Present(5)
							and options.range_end == Present(9)
								and options.input == Input("input.bin")
		_ => False
	}
}

expect {
	match CliCore.parse(["-stn"]) {
		Run(options) => options.spaces and options.tabs and options.crlf
		_ => False
	}
}

expect {
	base = CliCore.default_options
	options = { ..base, spaces: True, tabs: True, crlf: True, preserve: "!".to_utf8() }
	CliCore.transform([32, 9, 10, 13, 33], options, Map.glyphs) == [32, 9, 10, 13, 33]
}

expect {
	base = CliCore.default_options
	options = { ..base, decode: True, spaces: True, strip_whitespace: True }
	CliCore.transform("A B\nC\tD\rE".to_utf8(), options, Map.glyphs) == "A BCDE".to_utf8()
}

expect {
	base = CliCore.default_options
	options = { ..base, range_start: Present(-5) }
	CliCore.transform("abcdefghijklmnopqrstuvwxyz".to_utf8(), options, Map.glyphs) == "vwxyz".to_utf8()
}

expect CliCore.range_warning("abc".to_utf8(), Present(0), Present(99)) == RangeEndClamped

expect CliCore.range_warning("abc".to_utf8(), Present(99), Present(100)) == RangeStartExceedsInput

expect CliCore.range_warning("abcdefghijklmnopqrstuvwxyz".to_utf8(), Present(10), Present(5)) == EmptyRange

expect CliCore.has_indented_spaces_after_newline("A\n  B".to_utf8())

expect Bool.not(CliCore.has_indented_spaces_after_newline("A\nB C".to_utf8()))

expect {
	match CliCore.parse(["--hexlike"]) {
		Run(options) => CliCore.transform("Hello, World!".to_utf8(), options, Map.glyphs) == "Hello Οχ2C20 World Οχ21".to_utf8()
		_ => False
	}
}

expect {
	match CliCore.parse(["-X", "--spaces"]) {
		Run(options) => CliCore.transform("Hello, World!".to_utf8(), options, Map.glyphs) == "Hello Οχ2C  World Οχ21".to_utf8()
		_ => False
	}
}

expect {
	match CliCore.parse(["-dX"]) {
		Run(options) => CliCore.transform("Hello Οχ2C20 World Οχ21".to_utf8(), options, Map.glyphs) == "Hello, World!".to_utf8()
		_ => False
	}
}

expect {
	match CliCore.parse(["-f=2x2"]) {
		Run(options) => CliCore.transform("AAAABBBB".to_utf8(), options, Map.glyphs) == "AA AA\nBB BB".to_utf8()
		_ => False
	}
}

expect {
	match CliCore.parse(["--format", "2x2", "--spaces"]) {
		Run(options) => CliCore.transform("AAAABBBB".to_utf8(), options, Map.glyphs) == "AA\tAA\nBB\tBB".to_utf8()
		_ => False
	}
}

expect {
	match CliCore.parse(["--format=1x2"]) {
		Run(options) => CliCore.transform([0, 9, 10], options, Map.glyphs) == "· ⇥\n¶".to_utf8()
		_ => False
	}
}

expect {
	match CliCore.parse(["--format=0x2"]) {
		ParseError(_) => True
		_ => False
	}
}
