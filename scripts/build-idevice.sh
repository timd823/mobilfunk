#!/usr/bin/env bash
# Builds the idevice FFI static library and header into Vendor/idevice.
#   scripts/build-idevice.sh            # iOS device (aarch64-apple-ios), needs a Mac
#   scripts/build-idevice.sh native     # host build, used by the Linux bridge test
set -euo pipefail

IDEVICE_REPO="https://github.com/jkcoxson/idevice"
# Pinned so every build uses the same, tested library.
IDEVICE_REV="b907d7887b8c71290970c94972ece1dc1d1bbe6a"
FEATURES="ring,tcp,core_device_proxy,tunnel_tcp_stack,rsd,dvt,location_simulation,mobile_image_mounter,tss,heartbeat,core_device,syslog_relay"

TARGET="${1:-aarch64-apple-ios}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${IDEVICE_WORK:-$ROOT/.build-idevice}"
OUT="$ROOT/Vendor/idevice"

if [ ! -d "$WORK/.git" ]; then
  git init -q "$WORK"
  git -C "$WORK" remote add origin "$IDEVICE_REPO"
fi
git -C "$WORK" fetch -q --depth 1 origin "$IDEVICE_REV"
git -C "$WORK" checkout -q --force FETCH_HEAD
# Our own FFI additions: the live log of the modem, and connecting through the VPN interface.
for MODULE in rs_log rs_net; do
  cp "$ROOT/native/$MODULE.rs" "$WORK/ffi/src/$MODULE.rs"
  echo "pub mod $MODULE;" >> "$WORK/ffi/src/lib.rs"
done
TUNNEL="$WORK/ffi/src/tunnel_provider.rs"
sed -i.bak 's/tokio::net::TcpStream::connect(/crate::rs_net::connect(/' "$TUNNEL"
rm -f "$TUNNEL.bak"
grep -q 'crate::rs_net::connect(tunnel_addr)' "$TUNNEL"

cd "$WORK/ffi"
if [ "$TARGET" = "native" ]; then
  cargo build --release --no-default-features --features "$FEATURES"
  LIB="$WORK/target/release/libidevice_ffi.a"
else
  rustup target add "$TARGET"
  export IPHONEOS_DEPLOYMENT_TARGET=17.0
  cargo build --release --target "$TARGET" --no-default-features --features "$FEATURES"
  LIB="$WORK/target/$TARGET/release/libidevice_ffi.a"
fi

mkdir -p "$OUT/include" "$OUT/lib"
cp "$WORK/ffi/idevice.h" "$OUT/include/idevice.h"
cp "$LIB" "$OUT/lib/libidevice_ffi.a"
echo "idevice $IDEVICE_REV ($TARGET) -> $OUT"
