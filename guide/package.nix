{ pkgs, printableBinaryWasm }:
let
  pages = import ./elm { inherit pkgs; };
  shared = name: hash: pkgs.fetchurl {
    url = "https://raw.githubusercontent.com/pmarreck/xattr_stream/9bc6368c499c60d5c1f307ad6afacb800ba555a2/web/shared/ghostty/v1/${name}.mjs";
    inherit hash;
  };
  terminal = pkgs.fetchurl {
    url = "https://registry.npmjs.org/ghostty-web/-/ghostty-web-0.4.0.tgz";
    hash = "sha256-kL9HO2x/Q6teUu6Y2CleBPscawe5KOl5VInfHoy4gC4=";
  };
in pkgs.runCommand "printable-binary-guide" {
  nativeBuildInputs = [ pkgs.nodejs_24 pkgs.esbuild ];
} ''
  tar -xzf ${terminal} package/LICENSE package/dist/ghostty-web.umd.cjs
  mkdir -p "$out"
  cp ${shared "ghostty" "sha256-4sC0jIh7OLUTU6kNE2cW43DKs7nJf4/pnHjfZ3X5mZI="} "$out/ghostty.mjs"
  cp ${shared "frames" "sha256-aIaC/F1UfAqbbsEfs9tyN+wVppqRdd6cUPbwopE0Ick="} "$out/frames.mjs"
  cp ${shared "renderer-check" "sha256-VTvg0TzjEjCL4CJZ9m3s5yh2IRkfZhgj972G3AmzjqM="} "$out/renderer-check.mjs"
  mkdir guide
  cp ${./file-job.js} guide/file-job.js
  cp ${../printable_binary.js} printable_binary.js
  cp -r ${../js} js
  esbuild guide/file-job.js --bundle --format=esm '--external:node:*' \
    --define:process=undefined --define:module=undefined --minify --outfile=file-job.js
  node ${./.}/generate.mjs ${../README.md} ${../LICENSE} \
    ${printableBinaryWasm}/bin/printable-binary.wasm ${../character_map.txt} ${pages} "$out"
''
