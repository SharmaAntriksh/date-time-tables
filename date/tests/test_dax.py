"""
DAX vs Python tests for the date dimension (optional, Windows only).

Evaluates date/dax/DateTable.dax (calculated table) and
date/dax/DateTable.udf.dax (user-defined functions) with the engine of a
running Power BI Desktop (via tools/dax_runner) and asserts every column matches
the standalone Python generator (which test_parity.py locks to usp_DateTable),
across the same configurations as the Power Query tests. Also checks both
column-name styles against usp_DateTable's names and order.

Skipped unless Power BI Desktop is running with a report that has at least one
table (the engine only answers queries in such a model; nothing in it is
changed), so it never runs in CI. Set DAX_CONNECTION to use another engine.

    pytest -q date/tests/test_dax.py
"""
from __future__ import annotations

import datetime as dt
import itertools
import pathlib
import re
import sys

import pandas as pd
import pytest

_HERE = pathlib.Path(__file__).resolve().parent
_DAX_FILE = _HERE.parents[0] / "dax" / "DateTable.dax"
_UDF_FILE = _HERE.parents[0] / "dax" / "DateTable.udf.dax"
_SQL_FILE = _HERE.parents[0] / "sql-server" / "usp_DateTable.sql"
sys.path.insert(0, str(_HERE.parents[0] / "python"))
sys.path.insert(0, str(_HERE.parents[1] / "tools" / "dax_runner"))
from generate_date_table import generate_date_table, WeeklyFiscalConfig  # noqa: E402
import daxquery  # noqa: E402

pytestmark = pytest.mark.skipif(not daxquery.available(), reason=daxquery.SKIP_REASON)

# Same grid and edge cases as test_power_query.py, plus dates further back.
_CONFIGS = []
for i, (fy, wtype) in enumerate(itertools.product([1, 7, 11, 12], ["Last", "Nearest"])):
    _CONFIGS.append(dict(id=f"fy{fy}-{wtype}", start="2003-01-01", end="2007-06-30", asof="2005-03-15",
                         fy=fy, wtype=wtype, tsy=i % 2, qwt=["445", "454", "544"][i % 3], fdow=[0, 1, 3, 6][i % 4]))
_CONFIGS += [
    dict(id="dec-start-53wk", start="2003-01-01", end="2003-12-31", asof="2003-01-01",
         fy=12, wtype="Last", tsy=0, qwt="445", fdow=0),
    dict(id="asof-after-range", start="2015-01-01", end="2016-12-31", asof="2026-12-04",
         fy=7, wtype="Last", tsy=1, qwt="445", fdow=0),
    dict(id="asof-before-range", start="2020-03-01", end="2020-12-31", asof="2012-05-05",
         fy=1, wtype="Nearest", tsy=0, qwt="454", fdow=1),
    dict(id="asof-past-fw-range", start="2024-01-01", end="2024-03-31", asof="9997-12-31",
         fy=7, wtype="Last", tsy=1, qwt="445", fdow=0),
    # Week index before the 1900-12-30 reference; dates before 1900, which
    # DATE() cannot build directly.
    dict(id="pre-1901", start="1899-12-01", end="1901-02-28", asof="1900-06-15",
         fy=1, wtype="Last", tsy=1, qwt="445", fdow=0),
    dict(id="1800s", start="1858-01-01", end="1861-12-31", asof="1860-02-29",
         fy=10, wtype="Nearest", tsy=0, qwt="544", fdow=4),
    # DAX's EDATE/EOMONTH return wrong days in years such as 1803 (and 103,
    # 203, ...); the table must not depend on them.
    dict(id="1803", start="1802-11-01", end="1804-03-31", asof="1803-12-31",
         fy=1, wtype="Last", tsy=0, qwt="445", fdow=0),
    dict(id="1803-fiscal", start="1802-11-01", end="1804-03-31", asof="1803-06-30",
         fy=12, wtype="Nearest", tsy=1, qwt="454", fdow=5),
    dict(id="fdow-negative", start="2024-01-01", end="2024-03-31", asof="2024-02-01",
         fy=1, wtype="Last", tsy=1, qwt="445", fdow=-1),
    dict(id="early-1900s", start="1901-01-01", end="1903-12-31", asof="1902-06-15",
         fy=4, wtype="Nearest", tsy=1, qwt="544", fdow=2),
    dict(id="leap-years", start="2023-12-01", end="2025-03-31", asof="2024-02-29",
         fy=3, wtype="Last", tsy=0, qwt="454", fdow=1),
]


def _dax_date(s: str) -> str:
    y, m, d = (int(x) for x in s.split("-"))
    if y < 1900:  # DATE() reads years 0-1899 as 1900-3799; count back from 1900 instead
        return f"DATE ( 1900, 1, 1 ) - {(dt.date(1900, 1, 1) - dt.date(y, m, d)).days}"
    return f"DATE ( {y}, {m}, {d} )"


def _dax_expr(cfg, result="PascalCaseNames") -> str:
    text = _DAX_FILE.read_text(encoding="utf-8")
    text = daxquery.set_vars(
        text,
        StartDate=_dax_date(cfg["start"]), EndDate=_dax_date(cfg["end"]), AsOfDate=_dax_date(cfg["asof"]),
        FiscalStartMonth=str(cfg["fy"]), FirstDayOfWeek=str(cfg["fdow"]), WeeklyType=f'"{cfg["wtype"]}"',
        QuarterWeekType=f'"{cfg["qwt"]}"', TypeStartFiscalYear=str(cfg["tsy"]),
    )
    return daxquery.set_return(text, result)


def _udf_query(cfg, function="DateTable.PascalCase", select=None) -> str:
    """The function file's DEFINE block with an EVALUATE of the function for cfg
    (wrapped in SELECTCOLUMNS ( call, <select> ) when select is given)."""
    text = _UDF_FILE.read_text(encoding="utf-8")
    define = daxquery.define_block(text)
    args = ", ".join([_dax_date(cfg["start"]), _dax_date(cfg["end"]), _dax_date(cfg["asof"]), str(cfg["fy"]),
                      str(cfg["fdow"]), f'"{cfg["wtype"]}"', f'"{cfg["qwt"]}"', str(cfg["tsy"])])
    call = f"{function} ( {args} )"
    return f"{define}EVALUATE\n    " + (f"SELECTCOLUMNS ( {call}, {select} )" if select else call) + "\n"


def _sql_names():
    sql = _SQL_FILE.read_text(encoding="utf-8")
    block = sql[sql.index("INSERT INTO @Cols (PascalName, SpacedName, Phase) VALUES"):]
    block = block[:block.index(";")]
    return re.findall(r"\(N'([^']+)',\s*N'([^']+)',\s*\d\)", block)


@pytest.fixture(scope="module")
def results(tmp_path_factory):
    runner = daxquery.Runner(tmp_path_factory.mktemp("dax"))
    queries = {f"Q{i}": _dax_expr(c) for i, c in enumerate(_CONFIGS)}
    queries["Spaced"] = _dax_expr(_CONFIGS[0], "SpacedNames")
    queries["Reversed"] = _dax_expr(dict(_CONFIGS[0], start="2024-02-01", end="2024-01-01"))
    queries["PastEnd"] = _dax_expr(dict(_CONFIGS[0], start="9998-12-01", end="9999-01-01"))
    queries["BeforeFW"] = _dax_expr(dict(_CONFIGS[0], start="0100-03-01", end="0100-12-31", asof="0100-06-01"))
    # The latest dates, without the weekly fiscal columns (which stop at FW year 9997)
    queries["Late"] = _dax_expr(dict(_CONFIGS[0], start="9998-01-01", end="9998-12-31", asof="9998-06-01", fy=7),
                                'SELECTCOLUMNS ( _Table, "Date", [Date], "NextBusinessDay", [NextBusinessDay], '
                                '"MonthEndDate", [MonthEndDate], "FiscalYearEndDate", [FiscalYearEndDate], '
                                '"DatePreviousYear", [DatePreviousYear] )')
    queries["Default"] = daxquery.set_vars(_DAX_FILE.read_text(encoding="utf-8"))  # file as shipped
    # The same through the user-defined functions
    queries.update({f"F{i}": _udf_query(c) for i, c in enumerate(_CONFIGS)})
    queries["FSpaced"] = _udf_query(_CONFIGS[0], "DateTable.Spaced")
    queries["FReversed"] = _udf_query(dict(_CONFIGS[0], start="2024-02-01", end="2024-01-01"))
    queries["FPastEnd"] = _udf_query(dict(_CONFIGS[0], start="9998-12-01", end="9999-01-01"))
    queries["FBeforeFW"] = _udf_query(dict(_CONFIGS[0], start="0100-03-01", end="0100-12-31", asof="0100-06-01"))
    # A function always computes its weekly fiscal columns: it reaches the end of
    # FW year 9997, and a 9998 date fails even with only calendar columns selected.
    queries["FLate"] = _udf_query(dict(_CONFIGS[0], start="9997-01-01", end="9997-12-20", asof="9997-06-01"))
    queries["F9998"] = _udf_query(dict(_CONFIGS[0], start="9998-01-01", end="9998-01-31", asof="9998-01-01"),
                                  "DateTable.PascalCase", select='"Date", [Date], "Year", [Year]')
    queries["FDefault"] = _UDF_FILE.read_text(encoding="utf-8")  # file as shipped, header comment and all
    return runner.run(queries)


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


@pytest.mark.parametrize("variant", ["Q", "F"], ids=["table", "function"])
@pytest.mark.parametrize("idx", range(len(_CONFIGS)), ids=[c["id"] for c in _CONFIGS])
def test_dax_matches_python(results, idx, variant):
    cfg = _CONFIGS[idx]
    dax = results[f"{variant}{idx}"]
    assert isinstance(dax, pd.DataFrame), f"[{cfg['id']}] DAX error: {dax}"
    dax = dax.set_index("Date")
    py = _python(cfg)
    assert list(dax.index) == list(py.index), f"[{cfg['id']}] date ranges differ"
    assert set(dax.columns) == set(py.columns), (
        f"[{cfg['id']}] column sets differ: DAX-only={sorted(set(dax.columns) - set(py.columns))} "
        f"Python-only={sorted(set(py.columns) - set(dax.columns))}")
    diffs = []
    for col in py.columns:
        a, b = dax[col].str.strip(), _canonical(py[col]).str.strip()
        bad = a.ne(b)
        if bad.any():
            d = bad[bad].index[0]
            diffs.append(f"{col} @ {d}: dax={a[d]!r} py={b[d]!r} ({int(bad.sum())} rows)")
    assert not diffs, f"[{cfg['id']}] DAX/Python mismatches:\n  " + "\n  ".join(diffs[:25])


@pytest.mark.parametrize("pascal,spaced", [("Q0", "Spaced"), ("F0", "FSpaced")], ids=["table", "function"])
def test_column_names_and_order_match_usp_date_table(results, pascal, spaced):
    names = _sql_names()
    pascal, spaced = results[pascal], results[spaced]
    assert isinstance(pascal, pd.DataFrame), f"DAX error: {pascal}"
    assert list(pascal.columns) == [p for p, _ in names]
    assert isinstance(spaced, pd.DataFrame), f"DAX error: {spaced}"
    assert list(spaced.columns) == [s for _, s in names]
    pd.testing.assert_frame_equal(spaced.set_axis(list(pascal.columns), axis=1), pascal)


@pytest.mark.parametrize("name", ["Reversed", "FReversed"], ids=["table", "function"])
def test_reversed_range_raises(results, name):
    assert "EndDate must be on or after StartDate" in str(results[name])


@pytest.mark.parametrize("name", ["PastEnd", "FPastEnd"], ids=["table", "function"])
def test_end_date_after_9998_raises(results, name):
    assert "EndDate must be on or before 9998-12-31" in str(results[name])


@pytest.mark.parametrize("name,advice", [("BeforeFW", "or leave those columns out."), ("FBeforeFW", "Narrow the date range.")],
                         ids=["table", "function"])
def test_weekly_fiscal_before_year_101_raises(results, name, advice):
    # A function caller cannot leave the weekly fiscal columns out, so its message does not suggest it.
    err = str(results[name])
    assert "Weekly fiscal columns cover fiscal years 101-9997 only" in err and advice in err
    assert name == "BeforeFW" or "leave those columns out" not in err


def test_function_reaches_end_of_weekly_fiscal_year_9997(results):
    df = results["FLate"]
    assert isinstance(df, pd.DataFrame), f"DAX error: {df}"
    df = df.sort_values("Date")
    assert len(df) == 354 and df["Date"].iloc[-1] == "9997-12-20" and df["FWYearNumber"].iloc[-1] == "9997"


def test_function_needs_dates_in_weekly_fiscal_range(results):
    # Unlike the calculated table, selecting only calendar columns does not skip the weekly fiscal ones.
    assert "Weekly fiscal columns cover fiscal years 101-9997 only. Narrow the date range." in str(results["F9998"])


def test_latest_dates_without_weekly_fiscal(results):
    df = results["Late"]
    assert isinstance(df, pd.DataFrame), f"DAX error: {df}"
    last = df.set_index("Date").loc["9998-12-31"]
    friday = dt.date(9998, 12, 31).weekday() == 4
    assert last["NextBusinessDay"] == ("9999-01-03" if friday else "9999-01-01")
    assert (last["MonthEndDate"], last["FiscalYearEndDate"], last["DatePreviousYear"]) == (
        "9998-12-31", "9999-06-30", "9997-12-31")
    assert len(df) == 365


@pytest.mark.parametrize("name", ["Default", "FDefault"], ids=["table", "function"])
def test_file_as_shipped_evaluates(results, name):
    df = results[name]
    assert isinstance(df, pd.DataFrame), f"DAX error: {df}"
    assert df.columns[0] == "Date" and "Day of Week" in df.columns  # spaced names by default
    assert df["Date"].iloc[0] == "2020-01-01" and df["Date"].iloc[-1] == "2030-12-31"
