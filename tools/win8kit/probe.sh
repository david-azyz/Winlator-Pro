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
mkdir -p /tmp/k && cd /tmp/k
while read n u; do curl -fsSL -o $n "$u" && echo "OK $n $(stat -c%s $n) $(sha256sum $n|cut -c1-16)" || echo "FAIL $n"; done < $OLDPWD/tools/win8kit/urls.txt
cd -
export WINEPREFIX=$P HOME=$R/home/xuser WINEDEBUG=-all
W=$R/opt/wine/bin/wine
Xvfb :9 & export DISPLAY=:9; sleep 2
time timeout 600 $W cmd /c ver; echo rc=$?
time timeout 900 $W /tmp/k/vc2022_x64.exe /install /quiet /norestart; echo rcvc=$?
ls $P/drive_c/windows/system32 | grep -i -E "msvcp140|vcruntime140"
$W reg query 'HKLM\Software\Microsoft\Windows NT\CurrentVersion' /v ProductName
$W reg query 'HKLM\Software\Microsoft\NET Framework Setup\NDP' /s | head -20
cat $P/.update-timestamp
$R/opt/wine/bin/wineserver -w
exit 0
