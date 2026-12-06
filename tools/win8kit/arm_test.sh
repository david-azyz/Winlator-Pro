#!/bin/bash
# Runs the built container pattern the way the phone does: on ARM64, with the
# app's Box64 running the rootfs Wine (x86_64). Checks that a .NET WinForms
# program starts with Microsoft .NET 4.8, and with Wine Mono when switched back.
# Usage: arm_test.sh <assets_dir_with_built_pattern>
set -u
A=$(realpath "$1")
R=/data/data/pro.winlator/files/rootfs
LOG=$PWD/arm-test.log; : > "$LOG"
log() { echo "[armtest] $*" | tee -a "$LOG"; }
uname -m | tee -a "$LOG"
sudo mkdir -p $R && sudo chown -R "$(id -un)" /data/data
tar --zstd -xf "$A/rootfs.tzst" -C $R
tar --zstd -xf "$A/rootfs_patches.tzst" -C $R
tar --zstd -xf "$A"/box64/box64-*.tzst -C $R
mkdir -p $R/etc $R/tmp/shm && cp "$A/box64/default.box64rc" $R/etc/config.box64rc
mkdir -p $R/home/xuser && tar --zstd -xf "$A/container_pattern.tzst" -C $R/home/xuser
P=$R/home/xuser/.wine
python3 - "$R" "$P" "$A/common_dlls.json" <<'PY'
import json, shutil, sys, os
R, P, j = sys.argv[1:4]
d = json.load(open(j))
for src, dst in (("x86_64-windows", "system32"), ("i386-windows", "syswow64")):
    for name in d[dst]:
        s = os.path.join(R, "opt/wine/lib/wine", src, name); t = os.path.join(P, "drive_c/windows", dst, name)
        if os.path.isfile(s) and not os.path.isfile(t): shutil.copy2(s, t)   # as ContainerManager (keeps native)
PY
file $R/usr/local/bin/box64 | tee -a "$LOG"
ls -la "$P/drive_c/windows/system32/mscoree.dll" "$P/drive_c/windows/syswow64/mscoree.dll" | tee -a "$LOG"

cat > /tmp/nettest_net.cs <<'CS'
using System; using System.IO; using System.Net.NetworkInformation;
class N { static void Main() {
  // GetAllNetworkInterfaces() -> GetAdaptersAddresses: this crashed the whole
  // process before the iphlpapi fix when a per-family table was missing.
  int n = 0; try { n = NetworkInterface.GetAllNetworkInterfaces().Length; } catch {}
  File.WriteAllText(@"C:\netif_ok.txt", "OK interfaces=" + n); } }
CS
cat > /tmp/nettest.cs <<'CS'
using System; using System.IO; using System.Windows.Forms;
class T { [STAThread] static void Main() {
  var f = new Form(); f.Text = "teste"; var t = new Timer(); t.Interval = 3000;
  t.Tick += (s, e) => {
    string rt = Type.GetType("Mono.Runtime") != null ? "WineMono" : "MicrosoftNET";
    File.WriteAllText(@"C:\nettest_ok.txt", "OK " + rt + " " + Environment.Version + (Environment.Is64BitProcess ? " 64bit" : " 32bit")); Application.Exit(); };
  f.Load += (s, e) => t.Start(); Application.Run(f); } }
CS
mkdir -p "$P/drive_c/nettest"
mcs -nologo -out:"$P/drive_c/nettest/netif.exe" /tmp/nettest_net.cs
mcs -nologo -target:winexe -r:System.Windows.Forms.dll -out:"$P/drive_c/nettest/nettest.exe" /tmp/nettest.cs
cp "$P/drive_c/nettest/nettest.exe" "$P/drive_c/nettest/monotest.exe"
mcs -nologo -target:winexe -platform:x86 -r:System.Windows.Forms.dll -out:"$P/drive_c/nettest/nettest32.exe" /tmp/nettest.cs
cp "$P/drive_c/nettest/nettest32.exe" "$P/drive_c/nettest/monotest32.exe"
chmod +x $R/usr/local/bin/box64 $R/lib/ld-linux-aarch64.so.1 2>/dev/null
ls -la $R/usr/local/bin/box64 $R/lib/ld-linux-aarch64.so.1 | tee -a "$LOG"
Xvfb :9 -screen 0 1280x720x24 >/dev/null 2>&1 &
sleep 3
# Winlator's libX11 looks for the X socket inside the rootfs (like the app's X server)
mkdir -p $R/tmp/.X11-unix && ln -sf /tmp/.X11-unix/X9 $R/tmp/.X11-unix/X9
ls -la /tmp/.X11-unix $R/tmp/.X11-unix | tee -a "$LOG"
export HOME=$R/home/xuser USER=xuser TMPDIR=$R/tmp WINEPREFIX=$P WINEDEBUG=err+all,warn+module
export PATH=$R/opt/wine/bin:$R/usr/local/bin:$PATH
export BOX64_LD_LIBRARY_PATH=$R/lib/x86_64-linux-gnu
export BOX64_RCFILE=$R/etc/config.box64rc BOX64_NOBANNER=1 BOX64_DYNAREC=1 BOX64_LOG=0
export WINEESYNC=1
export DISPLAY=:9
cd $R
B="$R/usr/local/bin/box64"
bw() { local name=$1 to=$2; shift 2; log "== $name"; local t0=$(date +%s)
  timeout "$to" env LD_LIBRARY_PATH=$R/lib "$B" wine "$@" >>"$LOG" 2>&1; local rc=$?
  timeout 120 env LD_LIBRARY_PATH=$R/lib "$B" wineserver -w || env LD_LIBRARY_PATH=$R/lib "$B" wineserver -k
  log "   $name -> rc=$rc ($(( $(date +%s)-t0 ))s)"; }

bw version 300 --version
bw boot 1200 cmd /c ver


FAIL=0
at() { # exe expected
  bw "$1" 2400 "C:\\nettest\\$1"
  local r=$(cat "$P/drive_c/nettest_ok.txt" 2>/dev/null || echo FAILED); rm -f "$P/drive_c/nettest_ok.txt"
  log "RESULT $1 (Box64): $r"
  case "$r" in "$2"*) ;; *) FAIL=1;; esac
}
at nettest.exe "OK MicrosoftNET"
at nettest32.exe "OK MicrosoftNET"
bw set_fallback 300 reg add 'HKCU\Software\Wine\AppDefaults\monotest.exe\DllOverrides' /v mscoree /t REG_SZ /d builtin /f
bw set_fallback32 300 reg add 'HKCU\Software\Wine\AppDefaults\monotest32.exe\DllOverrides' /v mscoree /t REG_SZ /d builtin /f
at monotest.exe "OK WineMono"
at monotest32.exe "OK WineMono"

# Network-enumeration fix: GetAllNetworkInterfaces must not crash the process.
bw netif 900 "C:\\nettest\\netif.exe"
NETIF=$(cat "$P/drive_c/netif_ok.txt" 2>/dev/null || echo FAILED)
log "RESULT netif (Box64): $NETIF"
case "$NETIF" in "OK interfaces="*) ;; *) FAIL=1;; esac

echo "----- log -----"; grep -v "^\[armtest\]" "$LOG" | grep -vE "fixme:" | tail -150
exit $FAIL
