#!/usr/bin/env bash
# Re-checks, on any Linux/macOS host, the assumptions IdeviceNativeBackend.swift makes about
# jkcoxson/idevice's C API. Run it again whenever you upgrade the library.
#
#   Tools/idevice-abi/check.sh                 # clones idevice into a temp dir
#   IDEVICE_DIR=~/idevice Tools/idevice-abi/check.sh
#
# Needs: Rust >= 1.85 (edition 2024), a C compiler, openssl, python3.
# It checks three things:
#   1. every C function the Swift file calls still exists in the generated idevice.h
#   2. a pairing file of the right shape is accepted and a provider can be created
#   3. a refused connection reports error code 1, which NativeFailure maps to "unreachable"
#
# Last verified against idevice commit 49e9584 (Dec 2026). It does NOT test a real device,
# and it does NOT compile the Swift.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
dir="${IDEVICE_DIR:-$work/idevice}"
[ -d "$dir" ] || git clone --depth 1 https://github.com/jkcoxson/idevice "$dir"

echo "== building idevice-ffi (generates idevice.h)"
( cd "$dir/ffi" && cargo build --release )
header="$dir/ffi/idevice.h"

echo "== 1. functions used by IdeviceNativeBackend.swift exist in idevice.h"
used=$(grep -oE '\b(idevice|core_device_proxy|adapter|rsd_handshake|remote_server|location_simulation|image_mounter|lockdownd|heartbeat|plist)_[a-z_]+\(' \
        "$here/../../Sources/Spoofing/IdeviceNativeBackend.swift" | tr -d '(' | sort -u)
missing=0
for fn in $used; do
  grep -qE "\b$fn\(" "$header" || { echo "   MISSING: $fn"; missing=1; }
done
[ "$missing" = 0 ] && echo "   all present"

echo "== 2/3. pairing file accepted, refused connection maps to code 1"
( cd "$work" && for n in dev host root; do
    openssl req -x509 -newkey rsa:2048 -nodes -keyout $n.key -out $n.crt -subj "/CN=$n" -days 3 2>/dev/null
  done
  python3 - <<'PY'
import plistlib
r = lambda f: open(f, 'rb').read()
d = {"DeviceCertificate": r("dev.crt"), "HostPrivateKey": r("host.key"), "HostCertificate": r("host.crt"),
     "RootPrivateKey": r("root.key"), "RootCertificate": r("root.crt"),
     "SystemBUID": "TEST", "HostID": "TEST", "WiFiMACAddress": "00:00:00:00:00:00"}
open("pairing.plist", "wb").write(plistlib.dumps(d))
PY
)
gcc -Wall -I"$dir/ffi" "$here/conntest.c" -L"$dir/target/release" -lidevice_ffi \
    -Wl,-rpath,"$dir/target/release" -o "$work/conntest" 2>&1 | grep -v "ignoring return" || true
out="$("$work/conntest" "$work/pairing.plist" 127.0.0.1)"
echo "$out" | sed 's/^/   /'
[ "$(echo "$out" | grep -c 'code=1 ')" = 4 ] || { echo "FAIL: expected code=1 from all four connects"; exit 1; }
[ "$missing" = 0 ] || exit 1
echo "OK"
