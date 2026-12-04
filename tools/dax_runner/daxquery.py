"""
Run DAX queries against the Analysis Services engine of a running Power BI
Desktop, for the DAX tests (date/tests/test_dax.py, time/tests/test_time_dax.py).

Windows only: it compiles RunDax.cs with the .NET Framework C# compiler and
loads Power BI Desktop's ADOMD client. Queries are EVALUATE statements, so
nothing in the open report is changed; the report must contain at least one
table (the engine only answers queries in a model that has one).

Connection: DAX_CONNECTION (an ADOMD connection string, e.g.
"Data Source=localhost:54321"), else the most recently started Power BI Desktop
that answers a test query (one with a closed report, a stale workspace or no
table is skipped). Set PBI_DESKTOP_BIN if Power BI Desktop is not in the
default folder.
"""
from __future__ import annotations

import csv
import functools
import glob
import hashlib
import itertools
import os
import pathlib
import re
import subprocess
import sys
import tempfile

import pandas as pd

_HERE = pathlib.Path(__file__).resolve().parent
_BIN_CANDIDATES = [
    os.environ.get("PBI_DESKTOP_BIN", ""),
    r"C:\Program Files\Microsoft Power BI Desktop\bin",
    r"C:\Program Files (x86)\Microsoft Power BI Desktop\bin",
]
CSC = pathlib.Path(os.environ.get("WINDIR", r"C:\Windows")) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"
SKIP_REASON = ("needs Windows, Power BI Desktop (set PBI_DESKTOP_BIN) with a report open that has at least "
               "one table (or DAX_CONNECTION), and the .NET Framework csc.exe")
_PROBE = "EVALUATE { 1 }"
_last_probe_error = ""


def find_bin() -> pathlib.Path | None:
    if sys.platform != "win32":
        return None
    for c in _BIN_CANDIDATES:
        if c and (pathlib.Path(c) / "Microsoft.PowerBI.AdomdClient.dll").is_file():
            return pathlib.Path(c)
    return None


@functools.lru_cache(maxsize=None)
def _exe() -> pathlib.Path | None:
    """RunDax.exe, compiled once per version of RunDax.cs into a shared temp folder."""
    bin_dir = find_bin()
    if bin_dir is None or not CSC.is_file():
        return None
    src = _HERE / "RunDax.cs"
    tag = hashlib.sha1(src.read_bytes() + str(bin_dir).encode()).hexdigest()[:12]
    exe = pathlib.Path(tempfile.gettempdir()) / f"dax_runner-{tag}" / "RunDax.exe"
    if not exe.is_file():
        exe.parent.mkdir(parents=True, exist_ok=True)
        tmp = exe.with_name(f"RunDax-{os.getpid()}.exe")
        build = subprocess.run(
            [str(CSC), "-nologo", "-platform:x64", f"-out:{tmp}",
             f"-r:{bin_dir / 'Microsoft.PowerBI.AdomdClient.dll'}", str(src)],
            capture_output=True, text=True,
        )
        if build.returncode != 0:
            raise RuntimeError("RunDax.cs failed to compile:\n" + build.stdout + build.stderr)
        os.replace(tmp, exe)  # atomic, so concurrent test runs never see a half-written exe
    return exe


def _answers(exe: pathlib.Path, conn: str) -> bool:
    """True if the engine at conn evaluates a trivial query (it is up and has a table)."""
    global _last_probe_error
    with tempfile.TemporaryDirectory() as d:
        q = pathlib.Path(d) / "probe.dax"
        q.write_text(_PROBE, encoding="utf-8")
        try:
            p = subprocess.run([str(exe), str(find_bin()), conn, d, str(q)],
                               capture_output=True, text=True, timeout=60)
        except subprocess.TimeoutExpired:
            _last_probe_error = f"{conn}: no answer within 60 s"
            return False
        if (pathlib.Path(d) / "probe.tsv").is_file():
            return True
        err = pathlib.Path(d) / "probe.error.txt"
        _last_probe_error = f"{conn}: " + (err.read_text(encoding="utf-8") if err.is_file() else p.stderr.strip())
        return False


def _candidates() -> list[str]:
    """DAX_CONNECTION, else every Power BI Desktop engine port on record, newest first."""
    if os.environ.get("DAX_CONNECTION"):
        return [os.environ["DAX_CONNECTION"]]
    roots = [
        pathlib.Path(os.environ.get("LOCALAPPDATA", "")) / "Microsoft" / "Power BI Desktop" / "AnalysisServicesWorkspaces",
        pathlib.Path(os.environ.get("USERPROFILE", "")) / "Microsoft" / "Power BI Desktop Store App" / "AnalysisServicesWorkspaces",
    ]
    ports = []
    for root in roots:
        for f in glob.glob(str(root / "*" / "Data" / "msmdsrv.port.txt")):
            try:
                raw = pathlib.Path(f).read_bytes()
                text = raw.decode("utf-16") if raw[:2] in (b"\xff\xfe", b"\xfe\xff") or b"\x00" in raw else raw.decode()
                port = int(text.strip().strip("\ufeff"))
            except (OSError, ValueError):
                continue
            ports.append((pathlib.Path(f).stat().st_mtime, port))
    return [f"Data Source=localhost:{port}" for _, port in sorted(ports, reverse=True)]


@functools.lru_cache(maxsize=None)
def find_connection() -> str | None:
    """The first candidate engine that answers a test query, or None."""
    exe = _exe()
    if exe is None:
        return None
    return next((c for c in _candidates() if _answers(exe, c)), None)


def available() -> bool:
    """Whether DAX queries can run here; if not, SKIP_REASON says why."""
    global SKIP_REASON
    ok = find_bin() is not None and CSC.is_file() and find_connection() is not None
    if not ok and _last_probe_error:
        SKIP_REASON = f"{SKIP_REASON} (last attempt: {_last_probe_error.strip()[:200]})"
    return ok


def set_vars(dax: str, **values: str) -> str:
    """Replace the value of top-level `VAR Name = ...` settings lines (up to a trailing -- comment)."""
    for name, value in values.items():
        dax, n = re.subn(rf"(?m)^VAR {name} = .*?(?=\s*--|\r?$)", f"VAR {name} = {value}", dax, count=1)
        assert n == 1, f"setting {name} not found"
    return dax


def set_return(dax: str, var: str) -> str:
    """Point the final RETURN at another result variable."""
    dax, n = re.subn(r"(?s)\nRETURN\s+\w+[^\n]*\s*$", f"\nRETURN\n    {var}\n", dax)
    assert n == 1, "final RETURN not found"
    return dax


# Leading whitespace and comments (/* */, --, //), then DEFINE or EVALUATE.
_QUERY_START = re.compile(r"(?:\s+|/\*.*?\*/|--[^\n]*|//[^\n]*)*(DEFINE|EVALUATE)\b", re.S | re.I)


def is_query(text: str) -> bool:
    """True for a full query (DEFINE ... / EVALUATE ...), False for a bare table expression."""
    return _QUERY_START.match(text) is not None


def define_block(text: str) -> str:
    """The DEFINE ... part of a query file: from the DEFINE that starts a line up to
    the last EVALUATE that starts a line (comments that mention either are skipped)."""
    start = re.search(r"(?m)^DEFINE\b", text)
    ends = list(re.finditer(r"(?m)^EVALUATE\b", text))
    if start is None or not ends or ends[-1].start() < start.start():
        raise ValueError("no DEFINE ... EVALUATE block starting at the beginning of a line")
    return text[start.start():ends[-1].start()]


class Runner:
    """Runs queries against the engine find_connection() picked; output goes under work_dir."""

    def __init__(self, work_dir: pathlib.Path):
        self.bin = find_bin()
        self.exe = _exe()
        self.conn = find_connection()
        if self.bin is None or self.exe is None or self.conn is None:
            raise RuntimeError(SKIP_REASON)
        self.work = pathlib.Path(work_dir)
        self._counter = itertools.count()

    def run(self, queries: dict, timeout: int = 1800) -> dict:
        """Evaluate {name: table expression or full DEFINE ... EVALUATE query};
        returns {name: DataFrame of strings | error text}."""
        out = self.work / f"run-{next(self._counter)}"
        out.mkdir()
        files = []
        for name, expr in queries.items():
            f = out / f"{name}.dax"
            f.write_text(expr if is_query(expr) else "EVALUATE\n" + expr, encoding="utf-8")
            files.append(str(f))
        p = subprocess.run([str(self.exe), str(self.bin), self.conn, str(out), *files],
                           capture_output=True, text=True, timeout=timeout)
        if p.returncode != 0:
            raise RuntimeError(f"RunDax.exe exited with {p.returncode}:\n{p.stdout}{p.stderr}")
        results = {}
        for name in queries:
            err = out / f"{name}.error.txt"
            results[name] = (err.read_text(encoding="utf-8") if err.exists()
                             else pd.read_csv(out / f"{name}.tsv", sep="\t", dtype=str, keep_default_na=False,
                                              quoting=csv.QUOTE_NONE))
        return results
