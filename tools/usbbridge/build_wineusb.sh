#!/bin/bash
# Builds wineusb.sys (PE) + wineusb.so (unix side, libusb linked statically,
# no udev) for the Wine 10.10 of the rootfs, with the Winlator USB bridge
# patch. Runs inside debian:bookworm (glibc 2.36 <= rootfs glibc 2.38).
# Usage: build_wineusb.sh <out_dir>
set -ex
OUT=$(realpath -m "$1"); mkdir -p "$OUT"
HERE=$(dirname "$(realpath "$0")")
WINE_VER=10.10
LIBUSB_VER=1.0.27
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq build-essential gcc-mingw-w64-x86-64 flex bison pkg-config \
  wget xz-utils bzip2 python3 file ca-certificates > /dev/null
W=/tmp/wb; mkdir -p $W; cd $W

wget -q https://github.com/libusb/libusb/releases/download/v$LIBUSB_VER/libusb-$LIBUSB_VER.tar.bz2
tar xf libusb-$LIBUSB_VER.tar.bz2
# Android: /dev/bus/usb exists but cannot be listed (SELinux), so libusb's
# usbfs lookup fails. With the Winlator bridge the devices come as file
# descriptors (no discovery), so the path only has to be set.
python3 - libusb-$LIBUSB_VER/libusb/os/linux_usbfs.c <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
old = "\tusbfs_path = find_usbfs_path();\n\tif (!usbfs_path) {"
new = ("\tusbfs_path = find_usbfs_path();\n"
       "\tif (!usbfs_path && getenv(\"WINLATOR_USB_SOCKET\"))\n"
       "\t\tusbfs_path = USB_DEVTMPFS_PATH;\n"
       "\tif (!usbfs_path) {")
assert old in s, "libusb patch point not found"
s = s.replace(old, new)
if "#include <stdlib.h>" not in s:
    s = s.replace("#include <errno.h>", "#include <errno.h>\n#include <stdlib.h>", 1)
open(p, "w").write(s)
print("libusb patched for Android")
PY
( cd libusb-$LIBUSB_VER && ./configure -q --prefix=/opt/libusb --disable-udev \
    --enable-static --disable-shared --with-pic CFLAGS="-O2 -fPIC" && make -s -j"$(nproc)" install )

wget -q https://dl.winehq.org/wine/source/10.x/wine-$WINE_VER.tar.xz
tar xf wine-$WINE_VER.tar.xz
cd wine-$WINE_VER
python3 "$HERE/patch_wineusb.py" dlls/wineusb.sys/unixlib.c
# only the static libusb exists in /opt/libusb, so -lusb-1.0 links it in
export PKG_CONFIG_PATH=/opt/libusb/lib/pkgconfig
./configure -q --enable-win64 --disable-tests --without-x --without-freetype \
  --with-usb LDFLAGS="-L/opt/libusb/lib" > /dev/null || { tail -40 config.log; exit 1; }
grep -E "^USB_(CFLAGS|LIBS)" Makefile
make -s -j"$(nproc)" __tooldeps__ > /dev/null
make -s -j"$(nproc)" dlls/wineusb.sys/x86_64-windows/wineusb.sys dlls/wineusb.sys/wineusb.so
cp dlls/wineusb.sys/x86_64-windows/wineusb.sys dlls/wineusb.sys/wineusb.so "$OUT"/
file "$OUT"/*
readelf -d "$OUT/wineusb.so" | grep NEEDED
readelf -V "$OUT/wineusb.so" | grep -oE "GLIBC_2\.[0-9]+" | sort -Vu | tail -3
