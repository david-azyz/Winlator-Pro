#!/bin/bash
# Pre-installs Windows 8 requirements (VC++ 2005-2022, DirectX Jun2010,
# .NET Framework 4.8) into the container pattern, using the same Wine that
# ships in the rootfs (x86_64, runs natively on the CI runner).
# Usage: build_prefix.sh <assets_dir> <download_dir>
set -u
A=$(realpath "$1"); K=$(realpath "$2")
HERE=$(dirname "$(realpath "$0")")
R=/data/data/pro.winlator/files/rootfs
LOG=$PWD/win8kit-build.log
: > "$LOG"
log() { echo "[win8kit] $*" | tee -a "$LOG"; }

sudo mkdir -p $R && sudo chown -R "$(id -un)" /data/data
tar --zstd -xf "$A/rootfs.tzst" -C $R
tar --zstd -xf "$A/rootfs_patches.tzst" -C $R 2>/dev/null || true
mkdir -p $R/home/xuser
tar --zstd -xf "$A/container_pattern.tzst" -C $R/home/xuser
P=$R/home/xuser/.wine

# Same as ContainerManager.copyCommonDlls on the device
python3 - "$R" "$P" "$A/common_dlls.json" <<'PY'
import json, shutil, sys, os
R, P, j = sys.argv[1:4]
d = json.load(open(j))
for src, dst in (("x86_64-windows", "system32"), ("i386-windows", "syswow64")):
    n = 0
    for name in d[dst]:
        s = os.path.join(R, "opt/wine/lib/wine", src, name)
        if os.path.isfile(s):
            shutil.copy2(s, os.path.join(P, "drive_c/windows", dst, name)); n += 1
    print("[win8kit] common dlls", dst, n)
PY
# Z: maps to the rootfs, not to /, so installers must be inside the prefix
KD="$P/drive_c/win8kit_tmp"; mkdir -p "$KD"; cp "$K"/*.exe "$K"/*.msi "$KD"/
K='C:\win8kit_tmp'
cd "$P/drive_c"
export WINEPREFIX=$P HOME=$R/home/xuser USER=xuser LOGNAME=xuser WINEDEBUG=-all
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 WINEDLLOVERRIDES="mshtml=d"
W="$R/opt/wine/bin/wine"; WS="$R/opt/wine/bin/wineserver"
Xvfb :77 -screen 0 1280x720x24 >/dev/null 2>&1 & export DISPLAY=:77; sleep 2

wexec() { # name timeout cmd...
  local name=$1 to=$2; shift 2
  log "== $name"
  local t0=$(date +%s)
  timeout "$to" "$W" "$@" >>"$LOG" 2>&1; local rc=$?
  if ! timeout 120 "$WS" -w; then log "   (killing leftover wine processes)"; "$WS" -k; sleep 2; fi
  log "   $name -> rc=$rc ($(( $(date +%s)-t0 ))s)"
  return $rc
}
reg() { "$W" reg "$@" >>"$LOG" 2>&1; }

# A root\wine\wineusb device left without driver (Wine built without
# libusb) would block the install of the new wineusb.sys: drop it.
python3 - "$P/system.reg" <<'PY'
import re, sys
p = sys.argv[1]; s = open(p, encoding="utf-8", errors="surrogateescape").read()
blocks = re.split(r"(?m)^(?=\[)", s)
keep = [b for b in blocks if not b.lower().startswith("[system\\\\currentcontrolset\\\\enum\\\\root\\\\wine\\\\wineusb")]
print("[win8kit] removed", len(blocks) - len(keep), "stale wineusb registry keys")
open(p, "w", encoding="utf-8", errors="surrogateescape").write("".join(keep))
PY
# wineboot without X: its "updating" window hits an X error under Xvfb and
# wineboot dies before installing the root PnP devices (wineusb).
unset DISPLAY
for i in 1 2 3; do
  wexec wineboot_$i 300 wineboot -u
  log "   system32 files: $(ls "$P/drive_c/windows/system32" | wc -l), kernel32: $(ls "$P/drive_c/windows/system32/kernel32.dll" 2>&1)"
  [ -f "$P/drive_c/windows/system32/kernel32.dll" ] && break
  sleep 3
done
if [ ! -f "$P/drive_c/windows/system32/kernel32.dll" ]; then
  WINEDEBUG=+module,+loaddll,err+all timeout 300 "$W" wineboot -u 2>&1 | grep -vE "map_image_into_view" | tail -80 | tee -a "$LOG"
fi
[ -f "$P/drive_c/windows/system32/kernel32.dll" ] || { log "FATAL: wineboot failed"; exit 1; }

export DISPLAY=:77
log "   wineusb: $(ls "$P/drive_c/windows/system32/drivers/wineusb.sys" "$P/drive_c/windows/inf/wineusb.inf" 2>&1 | tr '\n' ' ')"
usbsvc() { timeout 60 "$W" reg query 'HKLM\System\CurrentControlSet\Enum\ROOT\WINE\WINEUSB' /s 2>/dev/null | grep -ciE "^ +Service +REG_SZ +wineusb"; }
if [ -f "$P/drive_c/windows/system32/drivers/wineusb.sys" ] && [ "$(usbsvc)" = 0 ]; then
  # wineusb.inf did not exist yet when wineboot created the root device:
  # recreate the device now that the inf is in place.
  "$W" reg delete 'HKLM\System\CurrentControlSet\Enum\ROOT\WINE\WINEUSB' /f >>"$LOG" 2>&1
  timeout 60 "$WS" -w || "$WS" -k
  log "== wineboot_usb (debug)"
  WINEDEBUG=err+all,+plugplay,+wineusb,+ntoskrnl,+wineboot env -u DISPLAY timeout 300 "$W" wineboot -u > /tmp/wbusb.log 2>&1
  log "   rc=$?"
  timeout 120 "$WS" -w || "$WS" -k
  grep -iE "wineusb|err:|UpdateDriver|InstallDevice|install_root|SetupDi.*fail|failed" /tmp/wbusb.log | grep -v "fixme" | head -60
fi
log "   wineusb device installed: $(usbsvc)"
"$W" reg query 'HKLM\System\CurrentControlSet\Enum\ROOT\WINE\WINEUSB' /s 2>&1 | grep -iE "service|driver|hardwareid|class" | head -8 | tee -a "$LOG"
"$W" reg query 'HKLM\System\CurrentControlSet\Services\wineusb' 2>&1 | head -8 | tee -a "$LOG"
wexec winver_win7 300 winecfg -v win7

[ -n "${QUICK:-}" ] || {
wexec vc2005_x86 300 "$K\\vc2005_x86.exe" /Q
wexec vc2005_x64 300 "$K\\vc2005_x64.exe" /Q
wexec vc2008_x86 300 "$K\\vc2008_x86.exe" /q
wexec vc2008_x64 300 "$K\\vc2008_x64.exe" /q
wexec vc2010_x86 300 "$K\\vc2010_x86.exe" /q /norestart
wexec vc2010_x64 300 "$K\\vc2010_x64.exe" /q /norestart
wexec vc2012_x86 300 "$K\\vc2012_x86.exe" /install /quiet /norestart
wexec vc2012_x64 300 "$K\\vc2012_x64.exe" /install /quiet /norestart
wexec vc2013_x86 300 "$K\\vc2013_x86.exe" /install /quiet /norestart
wexec vc2013_x64 300 "$K\\vc2013_x64.exe" /install /quiet /norestart
}
# The current VC++ 2015-2022 redistributable refuses Windows 7/8
wexec winver_win10 300 winecfg -v win10
# Like winetricks: copy the runtime DLLs out of the bundle (the WiX
# installer's elevated engine fails under Wine) and register the runtime.
for a in x86 x64; do
  if [ $a = x86 ]; then dst=syswow64; sfx=x86; else dst=system32; sfx=amd64; fi
  t="$KD/vc22_$a"; mkdir -p "$t/out"
  cabextract -q -d "$t" "$KD/vc2022_$a.exe" 2>/dev/null
  for c in "$t"/a*; do [ -f "$c" ] && cabextract -q -L -d "$t/out" "$c" 2>/dev/null; done
  n=0
  for f in "$t"/out/*.dll_$sfx; do
    [ -f "$f" ] || continue
    b=$(basename "$f" "_$sfx"); cp "$f" "$P/drive_c/windows/$dst/$b"; n=$((n+1))
  done
  log "   vc2022_$a: $n DLLs copied to $dst"
done
# Registered like the real installer: application installers check these
# keys before running their own copy of the redistributable.
VCV=$(strings -el "$KD/vc2022_x64.exe" 2>/dev/null | grep -m1 -oE '^14\.[0-9]+\.[0-9]+(\.[0-9]+)?$')
[ -z "$VCV" ] && VCV=14.44.35211.0
IFS=. read -r V1 V2 V3 V4 <<< "$VCV"; V4=${V4:-0}
for key in 'HKLM\Software\Microsoft\VisualStudio\14.0\VC\Runtimes\x64' 'HKLM\Software\Wow6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\x86' 'HKLM\Software\Microsoft\VisualStudio\14.0\VC\Runtimes\x86'; do
  reg add "$key" /v Installed /t REG_DWORD /d 1 /f
  reg add "$key" /v Version /t REG_SZ /d "v$V1.$V2.$V3.0$V4" /f
  reg add "$key" /v Major /t REG_DWORD /d "$V1" /f
  reg add "$key" /v Minor /t REG_DWORD /d "$V2" /f
  reg add "$key" /v Bld /t REG_DWORD /d "$V3" /f
  reg add "$key" /v Rbld /t REG_DWORD /d "$V4" /f
done
log "   VC++ 2015-2022 registered as $VCV"

# Use the installed Microsoft runtimes instead of Wine's builtin copies
# (same overrides that winetricks sets for vcrun2005..vcrun2022).
for d in atl80 msvcm80 msvcp80 msvcr80 vcomp atl90 msvcm90 msvcp90 msvcr90 vcomp90 \
         atl100 msvcp100 msvcr100 vcomp100 atl110 msvcp110 msvcr110 vcomp110 \
         atl120 msvcp120 msvcr120 vcomp120 concrt140 msvcp140 msvcp140_1 msvcp140_2 \
         msvcp140_atomic_wait msvcp140_codecvt_ids vcamp140 vccorlib140 vcomp140 \
         vcruntime140 vcruntime140_1 mfc140 mfc140u mfcm140 mfcm140u; do
  reg add 'HKCU\Software\Wine\DllOverrides' /v "$d" /t REG_SZ /d native,builtin /f
done
for f in "$P"/drive_c/users/xuser/AppData/Local/Temp/dd_vc_redist*.log; do
  [ -f "$f" ] || continue; echo "---- $f"; grep -iE "error|fail|0x8|block|condition|exit code" "$f" | tail -25
done

[ -n "${QUICK:-}" ] && exit 0
mkdir -p "$P/drive_c/dxtmp"
wexec directx_extract 300 "$K\\directx_jun2010.exe" /Q '/T:C:\dxtmp'
wexec directx_setup 600 'C:\dxtmp\DXSETUP.exe' /silent
# DXSETUP does not work under Wine: copy the runtime DLLs from the cabs,
# the same way winetricks does (x64 cabs -> system32, x86 cabs -> syswow64).
DXN=0
for cab in "$P"/drive_c/dxtmp/*.cab; do
  case "$(basename "$cab")" in
    *_x64.cab) dst=system32 ;; *_x86.cab) dst=syswow64 ;; *) continue ;;
  esac
  cabextract -q -L -d "$P/drive_c/windows/$dst" -F '*.dll' "$cab" && DXN=$((DXN+1))
done
log "   DirectX cabs extracted: $DXN"
rm -rf "$P/drive_c/dxtmp"

# .NET, two runtimes side by side:
#  - Microsoft .NET Framework 4.8: the default (INSITE's obfuscated
#    assemblies crash Wine Mono, real .NET runs them)
#  - Wine Mono: kept as a per-program fallback
wexec wine_mono 600 msiexec /i "$K\\wine-mono.msi" /qn
NETOK=0; [ -d "$P/drive_c/windows/mono/mono-2.0" ] && NETOK=1
log "Wine Mono installed: $NETOK"

# Wine Mono registers itself as .NET 4.x; hide that from the .NET 4.8
# installer (it would think 4.8 is already there). If .NET 4.8 fails, the
# Wine Mono keys are put back.
"$W" reg export 'HKLM\Software\Microsoft\NET Framework Setup\NDP' 'C:\ndp_mono.reg' /y >>"$LOG" 2>&1
"$W" reg delete 'HKLM\Software\Microsoft\NET Framework Setup\NDP\v4' /f >>"$LOG" 2>&1
"$W" reg delete 'HKLM\Software\Wow6432Node\Microsoft\NET Framework Setup\NDP\v4' /f >>"$LOG" 2>&1
wexec winver_win7_net 300 winecfg -v win7
reg add 'HKCU\Software\Wine\DllOverrides' /v mscoree /t REG_SZ /d native,builtin /f
wexec dotnet48 2400 "$K\\ndp48.exe" /q /norestart
NET48=0
[ -f "$P/drive_c/windows/Microsoft.NET/Framework/v4.0.30319/clr.dll" ] && \
[ -f "$P/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/clr.dll" ] && NET48=1
log ".NET 4.8 files installed: $NET48"
"$W" reg query 'HKLM\Software\Microsoft\NET Framework Setup\NDP\v4\Full' /v Release 2>&1 | tee -a "$LOG"

# The installer leaves Wine's builtin mscoree.dll in system32/syswow64 (that
# broke pro-4): take Microsoft's mscoree.dll out of the installer package.
pe_name() { strings -el "$1" 2>/dev/null | grep -A1 -m1 -x OriginalFilename | tail -1; }
if [ "$NET48" = 1 ]; then
  X=/tmp/ndpx; rm -rf "$X"; mkdir -p "$X/top"
  cabextract -q -d "$X/top" "$KD/ndp48.exe" >>"$LOG" 2>&1 || true
  for c in $(find "$X/top" -type f \( -iname '*.cab' -o -iname '*.mzz' \)); do
    mkdir -p "$X/cab"; cabextract -q -d "$X/cab" "$c" >>"$LOG" 2>&1 || true
  done
  for m in $(find "$X/top" -type f -iname '*.msi'); do
    d="$X/msi_$(basename "$m" .msi)"; mkdir -p "$d"
    (cd "$(dirname "$m")" && msiextract -C "$d" "$m" >>"$LOG" 2>&1) || true
  done
  log "   ndp48 unpacked: $(find "$X" -type f | wc -l) files"
  best64=""; best32=""
  while IFS= read -r f; do
    bn=$(basename "$f" | tr A-Z a-z)
    if [ "$(pe_name "$f" | tr A-Z a-z)" != "mscoree.dll" ] && ! echo "$bn" | grep -qE '(^|_)mscoree([._]dll|$)'; then continue; fi
    log "   candidate: ${f#$X/} ($(file -b "$f" | cut -c1-40), $(stat -c%s "$f") bytes, name=$(pe_name "$f"))"
    case "$(file -b "$f")" in
      PE32+*) [ -z "$best64" ] || [ "$(stat -c%s "$f")" -gt "$(stat -c%s "$best64")" ] && best64="$f" ;;
      PE32*)  [ -z "$best32" ] || [ "$(stat -c%s "$f")" -gt "$(stat -c%s "$best32")" ] && best32="$f" ;;
    esac
  done < <(find "$X" -type f -size +100k)
  log "   mscoree x64: ${best64#$X/}"
  log "   mscoree x86: ${best32#$X/}"
  if [ -n "$best64" ] && [ -n "$best32" ]; then
    cp "$best64" "$P/drive_c/windows/system32/mscoree.dll"
    cp "$best32" "$P/drive_c/windows/syswow64/mscoree.dll"
    file "$P/drive_c/windows/system32/mscoree.dll" "$P/drive_c/windows/syswow64/mscoree.dll" | tee -a "$LOG"
  else
    NET48=0; log "   Microsoft mscoree.dll not found: .NET 4.8 disabled"
  fi
  rm -rf "$X"
fi

# Microsoft .NET 4.8 (native mscoree) for every program. Wine Mono stays
# installed as a fallback: a program can be switched back to it with
# AppDefaults\<exe>\DllOverrides mscoree=builtin.
if [ "$NET48" = 1 ]; then
  reg add 'HKCU\Software\Wine\DllOverrides' /v mscoree /t REG_SZ /d native,builtin /f
  log ".NET 4.8 is the default .NET for all programs (Wine Mono as fallback)"
else
  reg add 'HKCU\Software\Wine\DllOverrides' /v mscoree /t REG_SZ /d builtin /f
  "$W" reg import 'C:\ndp_mono.reg' >>"$LOG" 2>&1
  log ".NET 4.8 NOT available: Wine Mono only"
fi
rm -f "$P/drive_c/ndp_mono.reg"

# Windows 10: the most compatible choice for current installers
# (Windows version can be changed per container in Winlator settings)
wexec winver_final 300 winecfg -v win10
"$W" reg query 'HKLM\Software\Microsoft\Windows NT\CurrentVersion' /v ProductName | tee -a "$LOG"
for d in 'C:\Temp' 'C:\Users\Public\Documents'; do "$W" cmd /c mkdir "$d" >/dev/null 2>&1; done
timeout 120 "$WS" -w; "$WS" -k 2>/dev/null; sleep 2

# report
log "== VC++ runtimes in system32 / syswow64:"
for f in msvcr80 msvcr90 msvcr100 msvcr110 msvcr120 msvcp140 vcruntime140 vcruntime140_1 d3dx9_43 xinput1_3 d3dcompiler_43; do
  a=$(ls "$P/drive_c/windows/system32" 2>/dev/null | grep -ic "^$f.dll$"); b=$(ls "$P/drive_c/windows/syswow64" 2>/dev/null | grep -ic "^$f.dll$")
  log "   $f: x64=$a x86=$b"
done
ls "$P/drive_c/windows/winsxs" | grep -ciE "vc80|vc90" | xargs -I{} echo "[win8kit]    winsxs vc80/vc90 entries: {}" | tee -a "$LOG"
du -sh "$P" | tee -a "$LOG"
ls -la "$P/dosdevices" "$P/drive_c/users" | tee -a "$LOG"
du -sh "$P"/drive_c/windows/* 2>/dev/null | sort -h | tail -8 | tee -a "$LOG"
[ "$NETOK" = 1 ] || { log "FATAL: Wine Mono not installed"; exit 2; }
[ "$NET48" = 1 ] || { log "FATAL: .NET 4.8 not installed"; exit 5; }

# .NET smoke tests: a WinForms program (like GELTH) must start on Microsoft
# .NET 4.8, and a program switched to the fallback must start on Wine Mono.
if command -v mcs >/dev/null; then
  cat > /tmp/nettest.cs <<'CS'
using System; using System.IO; using System.Windows.Forms;
class T { [STAThread] static void Main() {
  var f = new Form(); f.Text = "teste"; var t = new Timer(); t.Interval = 3000;
  t.Tick += (s, e) => {
    string rt = Type.GetType("Mono.Runtime") != null ? "WineMono" : "MicrosoftNET";
    File.WriteAllText(@"C:\nettest_ok.txt", "OK " + rt + " " + Environment.Version); Application.Exit(); };
  f.Load += (s, e) => t.Start(); Application.Run(f); } }
CS
  mkdir -p "$P/drive_c/nettest"
  mcs -nologo -target:winexe -r:System.Windows.Forms.dll -out:"$P/drive_c/nettest/nettest.exe" /tmp/nettest.cs
  cp "$P/drive_c/nettest/nettest.exe" "$P/drive_c/nettest/monotest.exe"
  reg add 'HKCU\Software\Wine\AppDefaults\monotest.exe\DllOverrides' /v mscoree /t REG_SZ /d builtin /f
  WANT1="OK MicrosoftNET"; [ "$NET48" = 1 ] || WANT1="OK WineMono"
  timeout 600 "$W" 'C:\nettest\nettest.exe' >>"$LOG" 2>&1
  timeout 60 "$WS" -w || "$WS" -k
  R1=$(cat "$P/drive_c/nettest_ok.txt" 2>/dev/null || echo FAILED); rm -f "$P/drive_c/nettest_ok.txt"
  log "   .NET test (normal program): $R1"
  case "$R1" in "$WANT1"*) ;; *) log "FATAL: .NET program did not run as expected"; exit 3;; esac
  timeout 600 "$W" 'C:\nettest\monotest.exe' >>"$LOG" 2>&1
  timeout 60 "$WS" -w || "$WS" -k
  R2=$(cat "$P/drive_c/nettest_ok.txt" 2>/dev/null || echo FAILED); rm -f "$P/drive_c/nettest_ok.txt"
  log "   .NET test (fallback to Wine Mono): $R2"
  case "$R2" in "OK WineMono"*) ;; *) log "FATAL: Wine Mono fallback did not run"; exit 4;; esac
  "$W" reg delete 'HKCU\Software\Wine\AppDefaults\monotest.exe' /f >>"$LOG" 2>&1
  rm -rf "$P/drive_c/nettest"
fi

rm -rf "$KD"
# Smoke test of the USB bridge: wineusb.sys must load and connect to the
# app's socket (here a python stand-in), as on the device.
if [ -f "$P/drive_c/windows/system32/drivers/wineusb.sys" ]; then
  python3 - > /tmp/usbtest.out 2>&1 <<'PY' &
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind("\0winlator.usb.citest"); s.listen(1); s.settimeout(240)
try:
    c, _ = s.accept(); print("WINEUSB CONNECTED", end="; ")
    # protocol check: hand over a non-USB fd, wineusb must reject it cleanly
    fd = open("/dev/null", "rb")
    socket.send_fds(c, [b"A citest\n"], [fd.fileno()])
    import time; time.sleep(5)
    c.sendall(b"R citest\n"); time.sleep(2)
    print("fd sent")
except Exception as e:
    print("no connection:", e)
PY
  sleep 1
  "$W" reg query 'HKLM\System\CurrentControlSet\Services\wineusb' 2>&1 | tee -a "$LOG"
  "$WS" -w
  # a program that stays open 15 s keeps the driver host running
  echo 'class S { static void Main() { System.Threading.Thread.Sleep(15000); } }' > /tmp/sleep15.cs
  mcs -nologo -out:"$P/drive_c/sleep15.exe" /tmp/sleep15.cs
  # keep the wineserver (and the driver host) alive while the test runs
  WINLATOR_USB_SOCKET=winlator.usb.citest "$WS" -p30
  WINLATOR_USB_SOCKET=winlator.usb.citest WINEDEBUG=err+all,warn+module,+wineusb,+loaddll,+service,+winedevice,+plugplay timeout 200 "$W" 'C:\\sleep15.exe' > /tmp/usbwine.log 2>&1
  timeout 60 "$WS" -w || "$WS" -k
  wait $!
  log "   USB bridge test: $(cat /tmp/usbtest.out)"
  rm -f "$P/drive_c/sleep15.exe"
  grep -q "Failed to wrap Android USB device citest" /tmp/usbwine.log && log "   USB bridge test: fd received by wineusb (protocol OK)"
  grep -iE "usb|libusb|winedevice|service_start|start_service|err:" /tmp/usbwine.log | grep -v "fixme:service:scmdatabase_autostart" | head -60 | tee -a "$LOG"
fi
# Drop common dlls still identical to Wine's builtin ones: the device copies
# them again; keep only files that the installers replaced (native).
python3 - "$R" "$P" "$A/common_dlls.json" <<'PY' | tee -a "$LOG"
import json, filecmp, sys, os
R, P, j = sys.argv[1:4]
d = json.load(open(j))
for src, dst in (("x86_64-windows", "system32"), ("i386-windows", "syswow64")):
    kept = []
    for name in d[dst]:
        s = os.path.join(R, "opt/wine/lib/wine", src, name)
        f = os.path.join(P, "drive_c/windows", dst, name)
        if os.path.isfile(f) and os.path.isfile(s) and filecmp.cmp(s, f, shallow=False):
            os.remove(f)
        elif os.path.isfile(f):
            kept.append(name)
    print("[win8kit] native dlls kept in", dst, len(kept), " ".join(kept))
PY
# repack container pattern
rm -rf "$P/drive_c/windows/temp/"* "$P/drive_c/users/xuser/AppData/Local/Temp/"* 2>/dev/null
( cd $R/home/xuser && tar -cf - .wine | zstd -19 -T0 -q -o "$A/container_pattern.tzst.new" -f )
mv "$A/container_pattern.tzst.new" "$A/container_pattern.tzst"
ls -la "$A/container_pattern.tzst" | tee -a "$LOG"
log "DONE"
