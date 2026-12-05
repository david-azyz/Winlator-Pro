#!/bin/bash
set -x
A=$PWD/app/src/main/assets
R=/data/data/pro.winlator/files/rootfs
sudo mkdir -p $R && sudo chown -R $USER /data/data
tar --zstd -xf $A/rootfs.tzst -C $R
tar --zstd -xf $A/rootfs_patches.tzst -C $R || true
mkdir -p $R/home/xuser && tar --zstd -xf $A/container_pattern.tzst -C $R/home/xuser
P=$R/home/xuser/.wine
ls -la $P/dosdevices
ls -la $P/drive_c/windows/system32 | head -20; ls $P/drive_c/windows/system32 | wc -l
ls $R/opt/wine/lib/wine; ls $R/opt/wine/lib/wine/x86_64-windows | wc -l
cd $P/dosdevices && ln -sfn ../drive_c c: && ln -sfn / z: && cd -
export WINEPREFIX=$P HOME=$R/home/xuser WINEDEBUG=-all
W=$R/opt/wine/bin/wine
Xvfb :9 & export DISPLAY=:9; sleep 2
ls $R/lib/x86_64-linux-gnu | head -50
ldd $R/opt/wine/lib/wine/x86_64-unix/ntdll.so
ldd $W
ls -la $R/opt/wine/lib/wine/x86_64-windows | head -5; file $R/opt/wine/lib/wine/x86_64-windows/kernel32.dll
WINEDEBUG=+module,+loaddll,err+all timeout 120 $W cmd /c ver 2>&1 | head -60
export LD_LIBRARY_PATH=$R/lib/x86_64-linux-gnu
WINEDEBUG=+module,+loaddll,err+all timeout 120 $W cmd /c ver 2>&1 | head -40
exit 0
