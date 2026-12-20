{ pkgs, printableBinaryWasm }:
let
  terminal = pkgs.fetchurl {
    url = "https://registry.npmjs.org/ghostty-web/-/ghostty-web-0.4.0.tgz";
    hash = "sha256-kL9HO2x/Q6teUu6Y2CleBPscawe5KOl5VInfHoy4gC4=";
  };
in pkgs.runCommand "printable-binary-guide" {
  nativeBuildInputs = [ pkgs.nodejs_24 ];
} ''
  tar -xzf ${terminal} package/LICENSE package/dist/ghostty-web.umd.cjs
  mkdir -p "$out"
  node ${./.}/generate.mjs ${../README.md} ${../LICENSE} \
    ${printableBinaryWasm}/bin/printable-binary.wasm ${../character_map.txt} > "$out/README.html"
''
