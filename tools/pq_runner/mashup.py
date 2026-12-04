"""
Evaluate Power Query (M) with the mashup engine bundled with Power BI Desktop.

Shared by the Power Query tests (date/tests/test_power_query.py and
time/tests/test_time_parity.py). Windows only: it compiles RunM.cs with the
.NET Framework C# compiler and loads Power BI Desktop's assemblies. Point
PBI_DESKTOP_BIN at Power BI Desktop's bin folder if it is not in the default
location.
"""
from __future__ import annotations

import itertools
import os
import pathlib
import subprocess
import sys

import pandas as pd

_HERE = pathlib.Path(__file__).resolve().parent
_BIN_CANDIDATES = [
    os.environ.get("PBI_DESKTOP_BIN", ""),
    r"C:\Program Files\Microsoft Power BI Desktop\bin",
    r"C:\Program Files (x86)\Microsoft Power BI Desktop\bin",
]
CSC = pathlib.Path(os.environ.get("WINDIR", r"C:\Windows")) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"
SKIP_REASON = "needs Windows with Power BI Desktop (set PBI_DESKTOP_BIN) and the .NET Framework csc.exe"


def find_bin() -> pathlib.Path | None:
    """Power BI Desktop's bin folder, or None when it is not installed (or not on Windows)."""
    if sys.platform != "win32":
        return None
    for c in _BIN_CANDIDATES:
        if c and (pathlib.Path(c) / "Microsoft.Data.Mashup.dll").is_file():
            return pathlib.Path(c)
    return None


def available() -> bool:
    return find_bin() is not None and CSC.is_file()


class Runner:
    """Compiles RunM.exe once into work_dir; call run() to evaluate queries."""

    def __init__(self, work_dir: pathlib.Path):
        self.bin = find_bin()
        if self.bin is None or not CSC.is_file():
            raise RuntimeError(SKIP_REASON)
        self.work = pathlib.Path(work_dir)
        self.exe = self.work / "RunM.exe"
        build = subprocess.run(
            [str(CSC), "-nologo", "-platform:x64", f"-out:{self.exe}",
             f"-r:{self.bin / 'Microsoft.Data.Mashup.dll'}", str(_HERE / "RunM.cs")],
            capture_output=True, text=True,
        )
        if build.returncode != 0:
            raise RuntimeError("RunM.cs failed to compile:\n" + build.stdout + build.stderr)
        self._counter = itertools.count()

    def run(self, section: str, queries, culture: str = "-", timeout: int = 1800) -> dict:
        """Evaluate the named shared queries of an M section document.

        Returns {name: DataFrame of strings} (dates yyyy-MM-dd, logicals 0/1,
        null as ""), or {name: error message} for a query that raised.
        """
        out = self.work / f"run-{next(self._counter)}"
        out.mkdir()
        sec = out / "section.m"
        sec.write_text(section, encoding="utf-8")
        names = list(queries)
        p = subprocess.run([str(self.exe), str(self.bin), str(sec), culture, str(out), *names],
                           capture_output=True, text=True, timeout=timeout)
        if p.returncode != 0:
            raise RuntimeError(f"RunM.exe exited with {p.returncode}:\n{p.stdout}{p.stderr}")
        results = {}
        for name in names:
            err = out / f"{name}.error.txt"
            results[name] = (err.read_text(encoding="utf-8") if err.exists()
                             else pd.read_csv(out / f"{name}.tsv", sep="\t", dtype=str, keep_default_na=False))
        return results
