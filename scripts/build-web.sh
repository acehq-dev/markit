#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/package-notices.sh
rm -rf web/pkg web/pkg-grammars
cargo build -p markit-wasm --release --locked --target wasm32-unknown-unknown
# A page holds the whole file for as long as it runs, function names included.
wasm-bindgen target/wasm32-unknown-unknown/release/markit_wasm.wasm --target web --remove-name-section --out-dir web/pkg
# Grammar syntaxes are opt-in and loaded only by LineHighlighter or grammar highlighting. The
# module has nothing else in it, because the page already has the one above.
cargo build -p markit-wasm --release --locked --no-default-features --features grammars --target wasm32-unknown-unknown
wasm-bindgen target/wasm32-unknown-unknown/release/markit_wasm.wasm --target web --remove-name-section --out-dir web/pkg-grammars
