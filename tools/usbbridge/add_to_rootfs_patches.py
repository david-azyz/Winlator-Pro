#!/usr/bin/env python3
"""Adds wineusb.sys / wineusb.so to rootfs_patches.tzst (extracted over the
rootfs by the app on every update) under opt/wine/lib/wine/.
Usage: add_to_rootfs_patches.py <assets_dir> <dir_with_wineusb_files>"""
import io, os, subprocess, sys, tarfile, time
assets, src = sys.argv[1:3]
path = os.path.join(assets, "rootfs_patches.tzst")
raw = subprocess.run(["zstd", "-dc", path], check=True, capture_output=True).stdout
tin = tarfile.open(fileobj=io.BytesIO(raw), mode="r:")
names = tin.getnames()
print("rootfs_patches sample:", names[:8])
prefix = "./" if any(n.startswith("./") for n in names) else ""
add = {
    prefix + "opt/wine/lib/wine/x86_64-windows/wineusb.sys": "wineusb.sys",
    prefix + "opt/wine/lib/wine/x86_64-unix/wineusb.so": "wineusb.so",
}
out = io.BytesIO()
tout = tarfile.open(fileobj=out, mode="w:", format=tin.format)
for m in tin.getmembers():
    if m.name in add: continue
    tout.addfile(m, tin.extractfile(m) if m.isfile() else None)
for name, f in add.items():
    data = open(os.path.join(src, f), "rb").read()
    ti = tarfile.TarInfo(name); ti.size = len(data); ti.mode = 0o755 if f.endswith(".so") else 0o644
    ti.mtime = int(time.time())
    tout.addfile(ti, io.BytesIO(data))
    print("added", name, len(data))
tout.close()
comp = subprocess.run(["zstd", "-19", "-T0", "-q", "-c"], input=out.getvalue(), check=True, capture_output=True).stdout
open(path, "wb").write(comp)
