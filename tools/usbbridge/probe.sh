#!/bin/bash
A=$PWD/app/src/main/assets; R=/tmp/r; mkdir -p $R
tar --zstd -xf $A/rootfs.tzst -C $R
W=$R/opt/wine/lib/wine
echo "== wineusb / ntoskrnl / winedevice"
ls -la $W/x86_64-unix | grep -iE "usb|hid" ; ls $W/x86_64-windows | grep -iE "wineusb|ntoskrnl|winedevice|hidclass|winebus|usbd|hidparse"
ls $W/i386-windows | grep -iE "wineusb|ntoskrnl|winedevice|usbd" 
echo "== libusb in rootfs"; find $R -iname "libusb*" | head
echo "== winebus.so deps"; readelf -d $W/x86_64-unix/winebus.so 2>/dev/null | grep NEEDED
echo "== wine build info"; strings $W/x86_64-unix/ntdll.so | grep -iE "^wine-[0-9]|Wine 1[0-9]\.|staging|proton" | head
strings $W/x86_64-unix/ntdll.so | grep -iE "configure|--prefix|CFLAGS" | head -5
ls $R/opt/wine/share/wine 2>/dev/null | head; cat $R/opt/wine/share/wine/*.txt 2>/dev/null | head
echo "== box64 wrapped libs mention usb"; strings $R/usr/local/bin/box64 | grep -i "libusb" | head
echo "== glibc x86_64 version"; ls $R/lib/x86_64-linux-gnu | grep -E "^libc\.so|^libc-" ; strings $R/lib/x86_64-linux-gnu/libc.so.6 | grep "GNU C Library" | head -1
file $W/x86_64-unix/ntdll.so
readelf -d $W/x86_64-unix/ntdll.so | grep -E "NEEDED|RUNPATH"
readelf -s --wide $W/x86_64-unix/ntdll.so | grep -c GLIBC_2
readelf -V $W/x86_64-unix/ntdll.so | grep -oE "GLIBC_2\.[0-9]+" | sort -V | tail -1
