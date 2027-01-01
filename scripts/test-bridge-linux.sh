#!/usr/bin/env bash
# Compiles the native part without an iPhone and checks that it fails politely.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/scripts/build-idevice.sh" native
WORK="${IDEVICE_WORK:-$ROOT/.build-idevice}"
FEATURES="$(sed -n 's/^FEATURES="\(.*\)"$/\1/p' "$ROOT/scripts/build-idevice.sh")"
(cd "$WORK/ffi" && cargo test --release --no-default-features --features "$FEATURES" --lib rs_)
cc -Wall -Wextra -Werror -std=c11 -D_DEFAULT_SOURCE \
  -I "$ROOT/Funkblick/Bridge" -I "$ROOT/Vendor/idevice/include" \
  "$ROOT/Funkblick/Bridge/RSBridge.c" "$ROOT/Tests/bridge.c" \
  "$ROOT/Vendor/idevice/lib/libidevice_ffi.a" -lpthread -ldl -lm -o "$WORK/bridgetest"
"$WORK/bridgetest"
