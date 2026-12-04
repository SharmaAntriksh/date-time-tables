"""
SQL-vs-Python parity tests for the date dimension.

Runs dbo.usp_DateTable against a SQL Server, generates the same range with the
standalone Python generator, and asserts the two implementations produce
identical values in EVERY column they share (all 131 with every group on).
This is what locks the two ports together: a future change to either one that
drifts will fail here. Column ORDER is not compared: the two implementations
order columns differently (documented), names and values must match.

Requires a reachable SQL Server with usp_DateTable already deployed. The
connection comes from the PARITY_CONN env var; if no server is reachable the
tests skip (so a plain `pytest` on a dev box without SQL Server is a no-op).

    PARITY_CONN="DRIVER={ODBC Driver 18 for SQL Server};SERVER=localhost;UID=sa;\
PWD=...;DATABASE=TestDB;Encrypt=yes;TrustServerCertificate=yes"
    pytest -q date/tests/test_parity.py
"""
from __future__ import annotations

import itertools
import os
import pathlib
import sys

import pandas as pd
import pytest

# Import the standalone generator from ../python.
_PY_DIR = pathlib.Path(__file__).resolve().parents[1] / "python"
sys.path.insert(0, str(_PY_DIR))
from generate_date_table import generate_date_table, WeeklyFiscalConfig  # noqa: E402

pyodbc = pytest.importorskip("pyodbc")

_CONN_STR = os.environ.get(
    "PARITY_CONN",
    "DRIVER={ODBC Driver 18 for SQL Server};SERVER=localhost;UID=sa;"
    "PWD=Test@Passw0rd!;DATABASE=TestDB;Encrypt=yes;TrustServerCertificate=yes",
)

# Each config is run through both implementations with identical parameters.
_CONFIGS = [
    # Original Last / January-start / Sunday-week family across all three
    # quarter patterns, with partial-period edges and a 53-week span.
    dict(id="445-Last-Sun", start="2021-03-10", end="2024-12-31",
         asof="2024-12-31", fy=1, fdow=0, wtype="Last", qwt="445", tsy=1),
    dict(id="454-Last-Sun", start="2019-01-01", end="2027-12-31",
         asof="2024-06-30", fy=1, fdow=0, wtype="Last", qwt="454", tsy=1),
    dict(id="544-Last-Sun-53wk", start="2015-01-01", end="2030-12-31",
         asof="2025-01-01", fy=1, fdow=0, wtype="Last", qwt="544", tsy=1),
    # As-of dates outside the table (Python used to clamp them to the edge).
    dict(id="asof-after-range", start="2015-01-01", end="2016-12-31",
         asof="2026-12-04", fy=7, fdow=0, wtype="Last", qwt="445", tsy=1),
    dict(id="asof-before-range", start="2020-03-01", end="2020-12-31",
         asof="2012-05-05", fy=1, fdow=1, wtype="Nearest", qwt="454", tsy=0),
    # As-of whose FW year is past the supported range (FW 3..9997): FW
    # month/quarter offsets are NULL on both sides.
    dict(id="asof-past-fw-range", start="2024-01-01", end="2024-03-31",
         asof="9997-12-31", fy=7, fdow=0, wtype="Last", qwt="445", tsy=1),
    # Written through @OutputTable (SELECT INTO + primary key + transaction)
    # and read back, instead of the procedure's result set.
    dict(id="output-table-fy11-Nearest", start="2003-01-01", end="2007-06-30",
         asof="2005-03-15", fy=11, fdow=1, wtype="Nearest", qwt="454", tsy=0,
         output_table=True),
]
# Grid over fiscal start (incl. Nov/Dec, which need the FW year before the
# table's first one), week rule and year labelling; quarter pattern and first
# day of week rotate so every value is exercised. The range starts on Jan 1
# and ends on a Saturday mid-year to cover both table edges.
for i, (fy, wtype, tsy) in enumerate(itertools.product([1, 7, 11, 12], ["Last", "Nearest"], [0, 1])):
    qwt = ["445", "454", "544"][i % 3]
    fdow = [0, 1, 3, 6][i % 4]
    _CONFIGS.append(dict(id=f"grid-fy{fy}-{wtype}-tsy{tsy}-{qwt}-fdow{fdow}",
                         start="2003-01-01", end="2007-06-30", asof="2005-03-15",
                         fy=fy, fdow=fdow, wtype=wtype, qwt=qwt, tsy=tsy))


@pytest.fixture(scope="module")
def conn():
    try:
        c = pyodbc.connect(_CONN_STR, autocommit=True, timeout=10)
    except pyodbc.Error as exc:  # pragma: no cover - env dependent
        # On a dev box without SQL Server, skip. In CI, PARITY_REQUIRED=1 turns an
        # unreachable server into a hard failure so the parity check can't silently
        # no-op (a green build with the suite skipped would hide SQL/Python drift).
        if os.environ.get("PARITY_REQUIRED") == "1":
            pytest.fail(f"PARITY_REQUIRED=1 but no SQL Server reachable: {exc}")
        pytest.skip(f"No SQL Server reachable for parity test: {exc}")
    yield c
    c.close()


def _sql_df(conn, cfg) -> pd.DataFrame:
    cur = conn.cursor()
    to_table = cfg.get("output_table", False)
    cur.execute(
        "SET NOCOUNT ON; EXEC dbo.usp_DateTable @StartDate=?, @EndDate=?, @AsOfDate=?, "
        "@FiscalStartMonth=?, @IncludeISO=1, @IncludeFiscal=1, @IncludeWeeklyFiscal=1, "
        "@FirstDayOfWeek=?, @WeeklyType=?, @QuarterWeekType=?, @TypeStartFiscalYear=?, "
        "@ColumnNamingStyle='PascalCase', @OutputTable=?;",
        cfg["start"], cfg["end"], cfg["asof"], cfg["fy"], cfg["fdow"],
        cfg["wtype"], cfg["qwt"], cfg["tsy"], "dbo.ParityTest" if to_table else None,
    )
    if to_table:
        while cur.nextset():
            pass
        cur.execute("SELECT * FROM dbo.ParityTest ORDER BY [Date]; DROP TABLE dbo.ParityTest;")
    cols = [d[0] for d in cur.description]
    rows = [tuple(r) for r in cur.fetchall()]
    while cur.nextset():
        pass
    return pd.DataFrame.from_records(rows, columns=cols)


def _py_df(cfg) -> pd.DataFrame:
    wf = WeeklyFiscalConfig(
        enabled=True, first_day_of_week=cfg["fdow"], weekly_type=cfg["wtype"],
        quarter_week_type=cfg["qwt"], type_start_fiscal_year=cfg["tsy"],
    )
    return generate_date_table(
        cfg["start"], cfg["end"], cfg["fy"], as_of_date=cfg["asof"],
        include_calendar=True, include_iso=True, include_fiscal=True,
        weekly_fiscal_cfg=wf,
    )


def _canonical(s: pd.Series) -> pd.Series:
    """Map both sides to comparable strings: dates as YYYY-MM-DD, bools/bits as
    0/1, NULL/None/NA/NaT as "<null>"."""
    return _canonical_values(s).where(s.notna(), "<null>")


def _canonical_values(s: pd.Series) -> pd.Series:
    if pd.api.types.is_datetime64_any_dtype(s):
        return s.dt.strftime("%Y-%m-%d")
    if pd.api.types.is_bool_dtype(s):
        return s.astype(int).astype(str)
    sample = s.dropna()
    first = sample.iloc[0] if len(sample) else None
    if isinstance(first, bool):
        return s.astype(int).astype(str)
    if hasattr(first, "year") and not isinstance(first, str):  # datetime.date from pyodbc
        return pd.to_datetime(s).dt.strftime("%Y-%m-%d")
    return s.astype(str).str.strip()


@pytest.mark.parametrize("cfg", _CONFIGS, ids=[c["id"] for c in _CONFIGS])
def test_sql_python_parity(conn, cfg):
    s = _sql_df(conn, cfg).set_index("Date")
    p = _py_df(cfg).set_index("Date")
    s.index = pd.to_datetime(s.index).normalize()
    p.index = pd.to_datetime(p.index).normalize()

    assert list(s.index) == list(p.index), "SQL and Python produced different date ranges"
    assert set(s.columns) == set(p.columns), (
        f"column sets differ: SQL-only={sorted(set(s.columns) - set(p.columns))} "
        f"Python-only={sorted(set(p.columns) - set(s.columns))}"
    )

    diffs: list[str] = []
    for col in s.columns:
        a, b = _canonical(s[col]), _canonical(p[col])
        mism = a.ne(b)
        if mism.any():
            d = a.index[mism][0]
            diffs.append(f"{col} @ {d.date()}: sql={a.loc[d]!r} py={b.loc[d]!r} "
                         f"({int(mism.sum())} rows)")

    assert not diffs, (
        f"[{cfg['id']}] SQL/Python parity mismatches in {len(diffs)} column(s):\n  "
        + "\n  ".join(diffs[:25])
    )
