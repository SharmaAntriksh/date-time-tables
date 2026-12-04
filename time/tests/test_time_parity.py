"""
Power Query vs SQL Server tests for the time dimension (optional, Windows only).

Evaluates time/power-query/time.pq with the mashup engine bundled with Power BI
Desktop (via tools/pq_runner) and asserts it returns exactly what
dbo.usp_TimeTable returns: same column names, same column order, same values,
at both grains and in both naming styles. Also checks that an invalid Grain
raises a clear error instead of silently picking a grain.

Skipped unless Power BI Desktop and the .NET Framework C# compiler are present,
so it never runs in CI. The SQL comparison also needs a reachable SQL Server
with usp_TimeTable deployed, from the PARITY_CONN env var (same as
date/tests/test_parity.py); without one those tests skip, or fail when
PARITY_REQUIRED=1.

    pytest -q time/tests/test_time_parity.py
"""
from __future__ import annotations

import datetime as dt
import os
import pathlib
import sys

import pandas as pd
import pytest

_HERE = pathlib.Path(__file__).resolve().parent
_PQ_FILE = _HERE.parents[0] / "power-query" / "time.pq"
sys.path.insert(0, str(_HERE.parents[1] / "tools" / "pq_runner"))
import mashup  # noqa: E402

pytestmark = pytest.mark.skipif(not mashup.available(), reason=mashup.SKIP_REASON)

_CONN_STR = os.environ.get(
    "PARITY_CONN",
    "DRIVER={ODBC Driver 18 for SQL Server};SERVER=localhost;UID=sa;"
    "PWD=Test@Passw0rd!;DATABASE=TestDB;Encrypt=yes;TrustServerCertificate=yes",
)

_CASES = [("Second", "Spaced"), ("Second", "PascalCase"), ("Minute", "Spaced"), ("Minute", "PascalCase")]


def _section(queries: dict) -> str:
    return ("section Section1;\nshared fn = " + _PQ_FILE.read_text(encoding="utf-8") + "\n;\n"
            + "".join(f"shared {k} = {v};\n" for k, v in queries.items()))


@pytest.fixture(scope="module")
def pq_results(tmp_path_factory):
    """Evaluate every case, plus the validation queries, in one engine run."""
    queries = {f"Q_{g}_{s}": f'fn("{g}", "{s}")' for g, s in _CASES}
    queries.update({
        "BadGrain": 'fn("Minutes")',
        "NullGrain": 'Table.RowCount(fn(null))',
        "MixedCaseGrain": 'Table.RowCount(fn(" mInUtE "))',
    })
    runner = mashup.Runner(tmp_path_factory.mktemp("pq_time"))
    return runner.run(_section(queries), queries)


@pytest.fixture(scope="module")
def conn():
    pyodbc = pytest.importorskip("pyodbc")
    try:
        c = pyodbc.connect(_CONN_STR, autocommit=True, timeout=10)
    except pyodbc.Error as exc:  # pragma: no cover - env dependent
        if os.environ.get("PARITY_REQUIRED") == "1":
            pytest.fail(f"PARITY_REQUIRED=1 but no SQL Server reachable: {exc}")
        pytest.skip(f"No SQL Server reachable for the time parity test: {exc}")
    yield c
    c.close()


def _sql(conn, grain: str, style: str) -> pd.DataFrame:
    cur = conn.cursor()
    cur.execute("SET NOCOUNT ON; EXEC dbo.usp_TimeTable @Grain = ?, @ColumnNamingStyle = ?", grain, style)
    cols = [d[0] for d in cur.description]
    rows = cur.fetchall()
    cur.close()

    def text(v):
        if v is None:
            return ""
        if isinstance(v, dt.time):
            return v.strftime("%H:%M:%S")
        return str(v)

    return pd.DataFrame([[text(v) for v in r] for r in rows], columns=cols)


@pytest.mark.parametrize("grain,style", _CASES, ids=[f"{g}-{s}" for g, s in _CASES])
def test_power_query_matches_sql(pq_results, conn, grain, style):
    pq = pq_results[f"Q_{grain}_{style}"]
    assert isinstance(pq, pd.DataFrame), f"Power Query error: {pq}"
    sql = _sql(conn, grain, style)

    assert list(pq.columns) == list(sql.columns), (
        f"column names/order differ:\n  PQ : {list(pq.columns)}\n  SQL: {list(sql.columns)}")
    assert len(pq) == len(sql) == (86400 if grain == "Second" else 1440)

    diffs = []
    for col in sql.columns:
        bad = pq[col].ne(sql[col])
        if bad.any():
            i = bad[bad].index[0]
            diffs.append(f"{col} row {i}: pq={pq[col][i]!r} sql={sql[col][i]!r} ({int(bad.sum())} rows)")
    assert not diffs, "Power Query/SQL mismatches:\n  " + "\n  ".join(diffs)


def test_invalid_grain_raises(pq_results):
    assert 'Invalid Grain: Minutes. Use "Second" or "Minute".' in str(pq_results["BadGrain"])


def test_grain_null_and_case(pq_results):
    assert pq_results["NullGrain"].iloc[0, 0] == "86400"
    assert pq_results["MixedCaseGrain"].iloc[0, 0] == "1440"
