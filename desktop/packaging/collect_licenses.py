"""Copy the licence files of every bundled third-party package (and Python's own) into
<dist>/licenses, as their licences require. Run with the build venv's Python."""

from __future__ import annotations

import re
import shutil
import sys
from importlib import metadata
from pathlib import Path

LICENSE_RE = re.compile(r"(^|/)(LICEN[CS]E|COPYING|NOTICE|AUTHORS)[^/]*$", re.I)
SKIP = {"sixten", "pip", "pyinstaller", "pyinstaller-hooks-contrib", "altgraph", "pefile",
        "pywin32-ctypes", "setuptools", "packaging"}  # build-only tools aren't shipped


def main(dist_dir: str) -> None:
    out = Path(dist_dir) / "licenses"
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    count = 0
    for d in metadata.distributions():
        name = (d.metadata["Name"] or "").strip()
        if not name or name.lower() in SKIP:
            continue
        files = [f for f in (d.files or []) if LICENSE_RE.search(str(f).replace("\\", "/"))]
        target = out / f"{name}-{d.version}"
        if files:
            target.mkdir(exist_ok=True)
            for f in files:
                src = Path(d.locate_file(f))
                if src.is_file():
                    shutil.copy2(src, target / src.name)
                    count += 1
        lic = d.metadata.get("License-Expression") or d.metadata.get("License") or ""
        if not files and lic:
            target.mkdir(exist_ok=True)
            (target / "LICENSE-SUMMARY.txt").write_text(f"{name} {d.version}: {lic[:2000]}\n", encoding="utf-8")
            count += 1
    py_lic = Path(sys.base_prefix) / "LICENSE.txt"
    if py_lic.is_file():
        (out / "Python").mkdir(exist_ok=True)
        shutil.copy2(py_lic, out / "Python" / "LICENSE.txt")
        count += 1
    print(f"collected {count} licence file(s) into {out}")


if __name__ == "__main__":
    main(sys.argv[1])
