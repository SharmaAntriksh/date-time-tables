"""
DAX vs SQL Server tests for the time dimension (optional, Windows only).

Evaluates time/dax/TimeTable.dax (calculated table) and
time/dax/TimeTable.udf.dax (user-defined functions) with the engine of a
running Power BI Desktop (via tools/dax_runner) and asserts each of their four
results (SecondSpaced, SecondPascalCase, MinuteSpaced, MinutePascalCase) returns
exactly what dbo.usp_TimeTable returns for that grain and naming style: same
column names, same order, same values.

Skipped unless Power BI Desktop is running with a report that has at least one
table (the engine only answers queries in such a model; nothing in it is
changed), so it never runs in CI. The SQL comparison also needs a reachable SQL
Server with usp_TimeTable deployed, from PARITY_CONN (same as
date/tests/test_parity.py); without one those tests skip, or fail when
PARITY_REQUIRED=1. The checks that need no SQL Server still run.

    pytest -q time/tests/test_time_dax.py
"""
from __future__ import annotations

import datetime as dt
import os
import pathlib
import sys

import pandas as pd
import pytest

_HERE = pathlib.Path(__file__).resolve().parent
_DAX_FILE = _HERE.parents[0] / "dax" / "TimeTable.dax"
_UDF_FILE = _HERE.parents[0] / "dax" / "TimeTable.udf.dax"
sys.path.insert(0, str(_HERE.parents[1] / "tools" / "dax_runner"))
import daxquery  # noqa: E402

pytestmark = pytest.mark.skipif(not daxquery.available(), reason=daxquery.SKIP_REASON)

_CONN_STR = os.environ.get(
    "PARITY_CONN",
    "DRIVER={ODBC Driver 18 for SQL Server};SERVER=localhost;UID=sa;"
    "PWD=Test@Passw0rd!;DATABASE=TestDB;Encrypt=yes;TrustServerCertificate=yes",
)

_CASES = [("Second", "Spaced"), ("Second", "PascalCase"), ("Minute", "Spaced"), ("Minute", "PascalCase")]


def _var(grain: str, style: str) -> str:
    return grain + style


@pytest.fixture(scope="module")
def dax_results(tmp_path_factory):
    """Evaluate the four results, plus the file as shipped, in one run."""
    text = _DAX_FILE.read_text(encoding="utf-8")
    queries = {_var(g, s): daxquery.set_return(text, _var(g, s)) for g, s in _CASES}
    queries["Default"] = text
    udf = _UDF_FILE.read_text(encoding="utf-8")
    define = daxquery.define_block(udf)
    queries.update({"F" + _var(g, s): f"{define}EVALUATE\n    TimeTable.{_var(g, s)} ( )\n" for g, s in _CASES})
    queries["FDefault"] = udf  # file as shipped, header comment and all
    out = daxquery.Runner(tmp_path_factory.mktemp("dax_time")).run(queries)
    for name, df in out.items():
        if isinstance(df, pd.DataFrame):
            # Rows come back in no set order; the runner prints midnight on
            # 1899-12-30 (the Time column's 00:00:00) as a date.
            df[df.columns[0]] = df[df.columns[0]].replace("1899-12-30", "00:00:00")
            out[name] = df.sort_values(df.columns[0]).reset_index(drop=True)
    return out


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

    df = pd.DataFrame([[text(v) for v in r] for r in rows], columns=cols)
    return df.sort_values(cols[0]).reset_index(drop=True)


@pytest.mark.parametrize("variant", ["", "F"], ids=["table", "function"])
@pytest.mark.parametrize("grain,style", _CASES, ids=[f"{g}-{s}" for g, s in _CASES])
def test_dax_matches_sql(dax_results, conn, grain, style, variant):
    dax = dax_results[variant + _var(grain, style)]
    assert isinstance(dax, pd.DataFrame), f"DAX error: {dax}"
    sql = _sql(conn, grain, style)

    assert list(dax.columns) == list(sql.columns), (
        f"column names/order differ:\n  DAX: {list(dax.columns)}\n  SQL: {list(sql.columns)}")
    assert len(dax) == len(sql) == (86400 if grain == "Second" else 1440)

    diffs = []
    for col in sql.columns:
        bad = dax[col].ne(sql[col])
        if bad.any():
            i = bad[bad].index[0]
            diffs.append(f"{col} row {i}: dax={dax[col][i]!r} sql={sql[col][i]!r} ({int(bad.sum())} rows)")
    assert not diffs, "DAX/SQL mismatches:\n  " + "\n  ".join(diffs)


# ---------------------------------------------------------------------------
# Checks that need no SQL Server
# ---------------------------------------------------------------------------

@pytest.mark.parametrize("variant", ["", "F"], ids=["table", "function"])
def test_spaced_and_pascal_case_hold_the_same_data(dax_results, variant):
    for grain in ("Second", "Minute"):
        spaced, pascal = dax_results[variant + _var(grain, "Spaced")], dax_results[variant + _var(grain, "PascalCase")]
        assert isinstance(spaced, pd.DataFrame) and isinstance(pascal, pd.DataFrame)
        assert "Hour 24" in spaced.columns and "Hour24" in pascal.columns
        pd.testing.assert_frame_equal(spaced.set_axis(list(pascal.columns), axis=1), pascal)


@pytest.mark.parametrize("variant", ["", "F"], ids=["table", "function"])
def test_minute_grain_is_second_zero_of_each_minute(dax_results, variant):
    sec, mins = dax_results[variant + "SecondPascalCase"], dax_results[variant + "MinutePascalCase"]
    assert len(sec) == 86400 and len(mins) == 1440
    assert "Second" in sec.columns and "Second" not in mins.columns
    top = sec[sec["Second"] == "0"].drop(columns="Second").reset_index(drop=True)
    # Only the key differs: HHMMSS at second grain, HHMM at minute grain.
    assert (top["TimeKey"].astype(int) // 100).astype(str).tolist() == mins["TimeKey"].tolist()
    pd.testing.assert_frame_equal(top.drop(columns="TimeKey"), mins.drop(columns="TimeKey"))


@pytest.mark.parametrize("variant", ["", "F"], ids=["table", "function"])
def test_golden_rows(dax_results, variant):
    sec = dax_results[variant + "SecondPascalCase"].set_index("TimeSeconds")
    first, last = sec.loc["0"], sec.loc["86399"]
    assert (first["Time"], first["TimeKey"], first["Hour12Text"], first["PeriodOfDayName"]) == (
        "00:00:00", "0", "12 AM", "Midnight")
    assert (last["Time"], last["TimeKey"], last["Bin15mLabel"], last["Bin1hLabel"], last["Bin12hName"]) == (
        "23:59:59", "235959", "23:45-24:00", "23:00-23:59", "After Noon")


@pytest.mark.parametrize("name", ["Default", "FDefault"], ids=["table", "function"])
def test_file_as_shipped_evaluates(dax_results, name):
    df = dax_results[name]
    assert isinstance(df, pd.DataFrame), f"DAX error: {df}"
    assert df.shape == (86400, 36) and "Hour 24" in df.columns  # second grain, spaced names
