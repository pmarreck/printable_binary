{ pkgs }:
let
  base = "https://raw.githubusercontent.com/pmarreck/xattr_stream/e847b1792e4ebeab56bbdd3c4432c43632c28b23/web/shared/ghostty/v1";
  editor = pkgs.fetchurl {
    url = "${base}/LineEditor.elm";
    hash = "sha256-+H6eCpHD1NW6vtiRHkPFMDZdXzPGyyDT5eCYjaQPxmc=";
  };
  notice = pkgs.fetchurl {
    url = "${base}/LICENSE";
    hash = "sha256-Iz258IS7MCPDDBtGWsLOo6GMHKr2vEVcyrMWx/IxYnY=";
  };
  inherit (pkgs) elmPackages;
  inherit (elmPackages) elm;
in
pkgs.stdenvNoCC.mkDerivation {
  name = "printable-binary-pages";
  src = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [ ./elm.json ./src ./tests ./review/elm.json ./review/src ];
  };
  nativeBuildInputs = [
    elm elmPackages.elm-format elmPackages.elm-test-rs elmPackages.elm-review
    pkgs.nodejs_24 pkgs.uglify-js
  ];
  postUnpack = ''
    cp ${editor} "$sourceRoot/src/LineEditor.elm"
  '';
  buildPhase = import ./nix/elm-home.nix {
    inherit pkgs elm;
    projects = [
      { elmJson = ./elm.json; sources = import ./elm-srcs.nix; }
      { elmJson = ./review/elm.json; sources = import ./review/elm-srcs.nix; }
    ];
    extraSources = [ (import ./nix/test-runner-srcs.nix) ];
  } + ''
    export HOME="$TMPDIR" GHCRTS=-N2 RAYON_NUM_THREADS=2
    elm-format --validate src tests review/src
    elm make src/Files.elm --optimize --output=files.js
    elm make src/Lab.elm --optimize --output=lab.js
    elm-test-rs --offline --workers 1 --compiler "$(command -v elm)"
    elm-review --offline --compiler "$(command -v elm)"
  '';
  installPhase = ''
    mkdir -p "$out"
    cp ${notice} "$out/editor-LICENSE"
    set -o pipefail
    for page in files lab; do
      uglifyjs "$page.js" --compress "pure_funcs=[F2,F3,F4,F5,F6,F7,F8,F9,A2,A3,A4,A5,A6,A7,A8,A9],pure_getters,keep_fargs=false,unsafe_comps,unsafe" \
        | uglifyjs --mangle --output "$out/$page.js"
    done
    for package in browser core html json time url virtual-dom; do
      cat "$ELM_HOME"/${elm.version}/packages/elm/"$package"/*/LICENSE >> "$out/elm-LICENSE"
      echo >> "$out/elm-LICENSE"
    done
  '';
}
