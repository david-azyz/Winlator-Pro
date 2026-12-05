#!/bin/bash
set -x
A=$PWD/app/src/main/assets
R=/data/data/pro.winlator/files/rootfs
sudo mkdir -p $R && sudo chown -R $USER /data/data
tar --zstd -xf $A/rootfs.tzst -C $R
tar --zstd -xf $A/rootfs_patches.tzst -C $R || true
ls $R; ls $R/opt; ls $R/opt/wine/bin | head; ls $R/lib | head -30
file $R/opt/wine/bin/wine* $R/usr/local/bin/box64 | head
readelf -l $R/opt/wine/bin/wine | grep -i interp
ls $R/lib/x86_64-linux-gnu | grep -E "^ld-|^libc\.so" 
mkdir -p $R/home/xuser && tar --zstd -xf $A/container_pattern.tzst -C $R/home/xuser
ls -la $R/home/xuser $R/home/xuser/.wine | head -30
head -5 $R/home/xuser/.wine/system.reg
ls $R/home/xuser/.wine/drive_c/windows | head -50
ls $R/home/xuser/.wine/drive_c/windows/Microsoft.NET 2>&1; ls $R/home/xuser/.wine/drive_c/windows/mono 2>&1 | head
du -sh $R/home/xuser/.wine
export WINEPREFIX=$R/home/xuser/.wine HOME=$R/home/xuser WINEDEBUG=-all
export LD_LIBRARY_PATH=$R/lib/x86_64-linux-gnu:$R/opt/wine/lib/wine/x86_64-unix
LDSO=$(ls $R/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2 2>/dev/null)
echo LDSO=$LDSO
$R/opt/wine/bin/wine --version; echo rc=$?
[ -n "$LDSO" ] && $LDSO $R/opt/wine/bin/wine --version; echo rc2=$?
timeout 600 xvfb-run -a $R/opt/wine/bin/wine cmd /c ver; echo rc3=$?
timeout 600 xvfb-run -a $R/opt/wine/bin/wine reg query "HKCU\\Software\\Wine"; echo rc4=$?
exit 0
