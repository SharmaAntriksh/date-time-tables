"""
Power Query vs Python tests for the date dimension (optional, Windows only).

Evaluates the standalone fn_DateTable.pq and the modular fn_Orchestrate path
(date/power-query/functions) with the mashup engine bundled with Power BI
Desktop, and asserts every column matches the standalone Python generator
(which test_parity.py locks to usp_DateTable). Also checks that names stay
English under a German locale and that invalid ranges raise clear errors.

Skipped unless Power BI Desktop and the .NET Framework C# compiler are present,
so it never runs in CI. Point PBI_DESKTOP_BIN at Power BI Desktop's bin folder
if it is not in the default location.

    pytest -q date/tests/test_power_query.py
"""
from __future__ import annotations

import itertools
import os
import pathlib
import subprocess
import sys

import pandas as pd
import pytest

_HERE = pathlib.Path(__file__).resolve().parent
_PQ_DIR = _HERE.parents[0] / "power-query"
sys.path.insert(0, str(_HERE.parents[0] / "python"))
from generate_date_table import generate_date_table, WeeklyFiscalConfig  # noqa: E402

_BIN_CANDIDATES = [
    os.environ.get("PBI_DESKTOP_BIN", ""),
    r"C:\Program Files\Microsoft Power BI Desktop\bin",
    r"C:\Program Files (x86)\Microsoft Power BI Desktop\bin",
]
_CSC = pathlib.Path(os.environ.get("WINDIR", r"C:\Windows")) / "Microsoft.NET" / "Framework64" / "v4.0.30319" / "csc.exe"


def _find_bin():
    for c in _BIN_CANDIDATES:
        if c and (pathlib.Path(c) / "Microsoft.Data.Mashup.dll").is_file():
            return pathlib.Path(c)
    return None


_BIN = _find_bin() if sys.platform == "win32" else None
pytestmark = pytest.mark.skipif(
    _BIN is None or not _CSC.is_file(),
    reason="needs Windows with Power BI Desktop (set PBI_DESKTOP_BIN) and the .NET Framework csc.exe",
)

# ---------------------------------------------------------------------------
# Configurations: fiscal start x week rule (with rotating labels, quarter
# pattern and first day of week) plus the edge cases that broke before.
# ---------------------------------------------------------------------------
_CONFIGS = []
for i, (fy, wtype) in enumerate(itertools.product([1, 7, 11, 12], ["Last", "Nearest"])):
    _CONFIGS.append(dict(id=f"fy{fy}-{wtype}", start="2003-01-01", end="2007-06-30", asof="2005-03-15",
                         fy=fy, wtype=wtype, tsy=i % 2, qwt=["445", "454", "544"][i % 3], fdow=[0, 1, 3, 6][i % 4]))
_CONFIGS += [
    # Q1 after a 53-week year with a December start (golden: 2003-01-01 -> 2002-09-25)
    dict(id="dec-start-53wk", start="2003-01-01", end="2003-12-31", asof="2003-01-01",
         fy=12, wtype="Last", tsy=0, qwt="445", fdow=0),
    # As-of outside the table, and past the supported FW years (null offsets)
    dict(id="asof-after-range", start="2015-01-01", end="2016-12-31", asof="2026-12-04",
         fy=7, wtype="Last", tsy=1, qwt="445", fdow=0),
    dict(id="asof-past-fw-range", start="2024-01-01", end="2024-03-31", asof="9997-12-31",
         fy=7, wtype="Last", tsy=1, qwt="445", fdow=0),
    # Week index before the 1900-12-30 reference; negative first day of week
    dict(id="pre-1901", start="1899-12-01", end="1901-02-28", asof="1900-06-15",
         fy=1, wtype="Last", tsy=1, qwt="445", fdow=0),
    dict(id="fdow-negative", start="2024-01-01", end="2024-03-31", asof="2024-02-01",
         fy=1, wtype="Last", tsy=1, qwt="445", fdow=-1),
]
_GERMAN = [c for c in _CONFIGS if c["id"] == "fy7-Nearest"]


def _m_date(s: str) -> str:
    y, m, d = (int(x) for x in s.split("-"))
    return f"#date({y}, {m}, {d})"


def _m_call(fn: str, start, end, asof, fy=1, weekly=True, fdow=0, wtype="Last", qwt="445", tsy=1):
    return (f"{fn}({_m_date(start)}, {_m_date(end)}, {_m_date(asof)}, {fy}, {'true' if weekly else 'false'}, "
            f"{fdow}, \"{wtype}\", \"{qwt}\", {tsy}, \"PascalCase\")")


def _section(variant: str, queries: dict) -> str:
    """A section with the variant's function(s) as `fn` plus the given queries."""
    if variant == "standalone":
        members = "shared fn = " + (_PQ_DIR / "fn_DateTable.pq").read_text(encoding="utf-8") + "\n;\n"
    else:
        members = "".join(f"shared {f.stem} = " + f.read_text(encoding="utf-8") + "\n;\n"
                          for f in sorted((_PQ_DIR / "functions").glob("fn_*.pq")))
        members += "shared fn = fn_Orchestrate;\n"
    return "section Section1;\n" + members + "".join(f"shared {k} = {v};\n" for k, v in queries.items())


@pytest.fixture(scope="module")
def run_m(tmp_path_factory):
    """Compile the runner once; return run(variant, queries, culture) -> {name: DataFrame | error text}."""
    work = tmp_path_factory.mktemp("pq")
    exe = work / "RunM.exe"
    build = subprocess.run(
        [str(_CSC), "-nologo", "-platform:x64", f"-out:{exe}",
         f"-r:{_BIN / 'Microsoft.Data.Mashup.dll'}", str(_HERE / "pq_runner" / "RunM.cs")],
        capture_output=True, text=True,
    )
    assert build.returncode == 0, build.stdout + build.stderr

    counter = itertools.count()

    def run(variant: str, queries: dict, culture: str = "-") -> dict:
        out = work / f"{variant}-{culture}-{next(counter)}"
        out.mkdir()
        sec = out / "section.m"
        sec.write_text(_section(variant, queries), encoding="utf-8")
        p = subprocess.run([str(exe), str(_BIN), str(sec), culture, str(out), *queries],
                           capture_output=True, text=True, timeout=1800)
        assert p.returncode == 0, p.stdout + p.stderr
        results = {}
        for name in queries:
            err = out / f"{name}.error.txt"
            results[name] = (err.read_text(encoding="utf-8") if err.exists()
                             else pd.read_csv(out / f"{name}.tsv", sep="\t", dtype=str, keep_default_na=False))
        return results

    return run


def _python(cfg) -> pd.DataFrame:
    wf = WeeklyFiscalConfig(enabled=True, first_day_of_week=cfg["fdow"], weekly_type=cfg["wtype"],
                            quarter_week_type=cfg["qwt"], type_start_fiscal_year=cfg["tsy"])
    df = generate_date_table(cfg["start"], cfg["end"], cfg["fy"], as_of_date=cfg["asof"],
                             include_calendar=True, include_iso=True, include_fiscal=True, weekly_fiscal_cfg=wf)
    df.index = df.pop("Date").dt.strftime("%Y-%m-%d")
    return df


def _canonical(s: pd.Series) -> pd.Series:
    if pd.api.types.is_datetime64_any_dtype(s):
        out = s.dt.strftime("%Y-%m-%d")
    elif pd.api.types.is_bool_dtype(s):
        out = s.astype(int).astype(str)
    else:
        out = s.astype(str)
    return out.where(s.notna(), "")


def _assert_matches_python(pq: pd.DataFrame, cfg, label: str):
    assert isinstance(pq, pd.DataFrame), f"[{label}] Power Query error: {pq}"
    pq = pq.set_index("Date")
    py = _python(cfg)
    assert list(pq.index) == list(py.index), f"[{label}] date ranges differ"
    assert set(pq.columns) == set(py.columns), (
        f"[{label}] column sets differ: PQ-only={sorted(set(pq.columns) - set(py.columns))} "
        f"Python-only={sorted(set(py.columns) - set(pq.columns))}")
    diffs = []
    for col in py.columns:
        a, b = pq[col].str.strip(), _canonical(py[col]).str.strip()
        bad = a.ne(b)
        if bad.any():
            d = bad[bad].index[0]
            diffs.append(f"{col} @ {d}: pq={a[d]!r} py={b[d]!r} ({int(bad.sum())} rows)")
    assert not diffs, f"[{label}] Power Query/Python mismatches:\n  " + "\n  ".join(diffs[:25])


@pytest.fixture(scope="module", params=["standalone", "modular"])
def variant_results(request, run_m):
    queries = {f"Q{i}": _m_call("fn", c["start"], c["end"], c["asof"], c["fy"], True, c["fdow"], c["wtype"],
                                c["qwt"], c["tsy"]) for i, c in enumerate(_CONFIGS)}
    return request.param, run_m(request.param, queries)


@pytest.mark.parametrize("idx", range(len(_CONFIGS)), ids=[c["id"] for c in _CONFIGS])
def test_power_query_matches_python(variant_results, idx):
    variant, results = variant_results
    _assert_matches_python(results[f"Q{idx}"], _CONFIGS[idx], f"{variant} {_CONFIGS[idx]['id']}")


@pytest.mark.parametrize("variant", ["standalone", "modular"])
def test_names_are_english_under_german_locale(run_m, variant):
    queries = {f"G{i}": _m_call("fn", c["start"], c["end"], c["asof"], c["fy"], True, c["fdow"], c["wtype"],
                                c["qwt"], c["tsy"]) for i, c in enumerate(_GERMAN)}
    results = run_m(variant, queries, culture="de-DE")
    for i, cfg in enumerate(_GERMAN):
        _assert_matches_python(results[f"G{i}"], cfg, f"{variant} de-DE {cfg['id']}")


@pytest.mark.parametrize("variant", ["standalone", "modular"])
def test_invalid_ranges_raise_clear_errors(run_m, variant):
    results = run_m(variant, {
        "Reversed": _m_call("fn", "2024-02-01", "2024-01-01", "2024-01-01"),
        "PastFWRange": _m_call("fn", "9998-01-01", "9998-01-31", "9998-01-01"),
    })
    assert "EndDate (2024-01-01) must be on or after StartDate (2024-02-01)" in str(results["Reversed"])
    assert "fiscal years 3-9997 only; 9998-01-01 is outside them" in str(results["PastFWRange"])
