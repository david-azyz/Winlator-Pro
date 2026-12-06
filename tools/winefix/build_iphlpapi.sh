#!/bin/bash
# Builds a patched iphlpapi.dll (i386 + x86_64 PE) for the rootfs Wine 10.10,
# with the network-enumeration robustness fix (tools/winefix/patch_iphlpapi.py).
# Runs inside debian:bookworm. Usage: build_iphlpapi.sh <out_dir>
set -ex
OUT=$(realpath -m "$1"); mkdir -p "$OUT"
HERE=$(dirname "$(realpath "$0")")
WINE_VER=10.10
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq build-essential gcc-mingw-w64-x86-64 gcc-mingw-w64-i686 \
  flex bison pkg-config wget xz-utils python3 file ca-certificates > /dev/null
cd /tmp
wget -q https://dl.winehq.org/wine/source/10.x/wine-$WINE_VER.tar.xz
tar xf wine-$WINE_VER.tar.xz
cd wine-$WINE_VER
python3 "$HERE/patch_iphlpapi.py" dlls/iphlpapi/iphlpapi_main.c
./configure -q --enable-archs=i386,x86_64 --disable-tests --without-x --without-freetype > /dev/null \
  || { tail -40 config.log; exit 1; }
make -s -j"$(nproc)" __tooldeps__ > /dev/null
make -s -j"$(nproc)" dlls/iphlpapi/i386-windows/iphlpapi.dll dlls/iphlpapi/x86_64-windows/iphlpapi.dll
cp dlls/iphlpapi/i386-windows/iphlpapi.dll "$OUT/iphlpapi_i386.dll"
cp dlls/iphlpapi/x86_64-windows/iphlpapi.dll "$OUT/iphlpapi_x86_64.dll"
file "$OUT"/*.dll
