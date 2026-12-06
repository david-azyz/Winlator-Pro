#!/usr/bin/env python3
"""Overlays the patched iphlpapi.dll (i386 + x86_64) into rootfs_patches.tzst,
so the rootfs Wine loads the fixed builtin on every container.
Usage: add_iphlpapi_to_rootfs_patches.py <assets_dir> <dir_with_iphlpapi_dlls>"""
import io, os, subprocess, sys, tarfile, time
assets, src = sys.argv[1:3]
path = os.path.join(assets, "rootfs_patches.tzst")
raw = subprocess.run(["zstd", "-dc", path], check=True, capture_output=True).stdout
tin = tarfile.open(fileobj=io.BytesIO(raw), mode="r:")
names = tin.getnames()
prefix = "./" if any(n.startswith("./") for n in names) else ""
add = {
    prefix + "opt/wine/lib/wine/i386-windows/iphlpapi.dll": "iphlpapi_i386.dll",
    prefix + "opt/wine/lib/wine/x86_64-windows/iphlpapi.dll": "iphlpapi_x86_64.dll",
}
out = io.BytesIO()
tout = tarfile.open(fileobj=out, mode="w:", format=tin.format)
for m in tin.getmembers():
    if m.name in add: continue
    tout.addfile(m, tin.extractfile(m) if m.isfile() else None)
for name, f in add.items():
    data = open(os.path.join(src, f), "rb").read()
    ti = tarfile.TarInfo(name); ti.size = len(data); ti.mode = 0o644; ti.mtime = int(time.time())
    tout.addfile(ti, io.BytesIO(data))
    print("added", name, len(data))
tout.close()
comp = subprocess.run(["zstd", "-19", "-T0", "-q", "-c"], input=out.getvalue(), check=True, capture_output=True).stdout
open(path, "wb").write(comp)
print("rootfs_patches.tzst updated")
