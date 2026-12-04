"""
Tests for the standalone Python time generator (time/python/generate_time_table.py).

The generator has its own minute-grain schema (see time/python/USAGE.md), so
these tests pin that schema directly: shape, column names and order, dtypes,
keys and labels on every row (against values computed independently here),
golden edge rows, and the CSV/Parquet writers and script entry point.

The columns it shares in meaning with usp_TimeTable (bin keys, most labels,
time text and seconds) are also compared with the procedure at minute grain.
That part needs a SQL Server with usp_TimeTable deployed, from PARITY_CONN
(same as date/tests/test_parity.py); without one it skips, or fails when
PARITY_REQUIRED=1, as in CI.

    pytest -q time/tests/test_generate_time_table.py
"""
from __future__ import annotations

import os
import pathlib
import subprocess
import sys

import numpy as np
import pandas as pd
import pytest

_PY_DIR = pathlib.Path(__file__).resolve().parents[1] / "python"
# Put the script folder (not time/) on sys.path: a top-level `time` package
# would shadow Python's built-in time module.
sys.path.insert(0, str(_PY_DIR))
import generate_time_table as gtt  # noqa: E402

_LABELLED = [
    "TimeKey", "Hour", "Minute", "TimeText",
    "TimeKey15", "Bin15Label", "TimeKey30", "Bin30Label", "TimeKey60", "Bin60Label",
    "TimeKey360", "Bin6hLabel", "TimeKey720", "Bin12hLabel",
    "TimeBucketKey4", "TimeBucket4", "TimeSeconds", "TimeOfDay",
]
_UNLABELLED = [
    "TimeKey", "Hour", "Minute", "TimeText",
    "TimeKey15", "TimeKey30", "TimeKey60", "TimeKey360", "TimeKey720",
    "TimeBucketKey4", "TimeBucket4", "TimeSeconds", "TimeOfDay",
]
_INT_COLS = ["TimeKey", "Hour", "Minute", "TimeKey15", "TimeKey30", "TimeKey60",
             "TimeKey360", "TimeKey720", "TimeBucketKey4", "TimeSeconds"]


@pytest.fixture(scope="module")
def df() -> pd.DataFrame:
    return gtt.generate_time_table()


def _hhmm(m: int) -> str:
    return f"{m // 60:02d}:{m % 60:02d}"


def _expected() -> pd.DataFrame:
    """The table rebuilt row by row with plain Python, independent of the generator."""
    rows = []
    for m in range(1440):
        h = m // 60
        rows.append({
            "TimeKey": m, "Hour": h, "Minute": m % 60, "TimeText": _hhmm(m),
            "TimeKey15": m // 15, "Bin15Label": f"{_hhmm(m // 15 * 15)}-{_hhmm(m // 15 * 15 + 15)}",
            "TimeKey30": m // 30, "Bin30Label": f"{_hhmm(m // 30 * 30)}-{_hhmm(m // 30 * 30 + 30)}",
            "TimeKey60": h, "Bin60Label": f"{_hhmm(h * 60)}-{_hhmm(h * 60 + 60)}",
            "TimeKey360": h // 6, "Bin6hLabel": f"{_hhmm(h // 6 * 360)}-{_hhmm(h // 6 * 360 + 359)}",
            "TimeKey720": h // 12, "Bin12hLabel": f"{_hhmm(h // 12 * 720)}-{_hhmm(h // 12 * 720 + 719)}",
            "TimeBucketKey4": h // 6, "TimeBucket4": ["Night", "Morning", "Afternoon", "Evening"][h // 6],
            "TimeSeconds": m * 60, "TimeOfDay": _hhmm(m) + ":00",
        })
    return pd.DataFrame(rows)


# ---------------------------------------------------------------------------
# Shape and schema
# ---------------------------------------------------------------------------

def test_columns_and_order_with_labels(df):
    assert df.shape == (1440, 18)
    assert list(df.columns) == _LABELLED


def test_columns_and_order_without_labels():
    out = gtt.generate_time_table(include_labels=False)
    assert out.shape == (1440, 13)
    assert list(out.columns) == _UNLABELLED
    # Listed base columns are exactly what is returned without labels.
    assert sorted(gtt._BASE_COLS) == sorted(_UNLABELLED)
    assert set(_LABELLED) - set(_UNLABELLED) == set(gtt._LABEL_COLS)


def test_integer_columns_are_int32(df):
    for c in _INT_COLS:
        assert df[c].dtype == np.int32, c


def test_no_nulls_and_unique_keys(df):
    assert not df.isna().any().any()
    assert df["TimeKey"].tolist() == list(range(1440))
    assert df["TimeText"].is_unique and df["TimeOfDay"].is_unique


# ---------------------------------------------------------------------------
# Values
# ---------------------------------------------------------------------------

def test_every_value_matches_independent_computation(df):
    exp = _expected()
    for c in _LABELLED:
        got = df[c].astype(str).tolist() if c not in _INT_COLS else df[c].astype(int).tolist()
        want = exp[c].astype(str).tolist() if c not in _INT_COLS else exp[c].astype(int).tolist()
        bad = [i for i, (a, b) in enumerate(zip(got, want)) if a != b]
        assert not bad, f"{c}: {len(bad)} rows differ, e.g. minute {bad[0]}: {got[bad[0]]!r} != {want[bad[0]]!r}"


@pytest.mark.parametrize("minute,expected", [
    (0, dict(TimeText="00:00", Bin15Label="00:00-00:15", Bin60Label="00:00-01:00",
             Bin6hLabel="00:00-05:59", Bin12hLabel="00:00-11:59", TimeBucket4="Night", TimeSeconds=0)),
    (810, dict(TimeText="13:30", Bin15Label="13:30-13:45", Bin30Label="13:30-14:00", Bin60Label="13:00-14:00",
               Bin6hLabel="12:00-17:59", Bin12hLabel="12:00-23:59", TimeBucket4="Afternoon", TimeSeconds=48600)),
    # The last minute closes the half-open bins at 24:00 and the inclusive ones at 23:59.
    (1439, dict(TimeText="23:59", TimeOfDay="23:59:00", Bin15Label="23:45-24:00", Bin30Label="23:30-24:00",
                Bin60Label="23:00-24:00", Bin6hLabel="18:00-23:59", Bin12hLabel="12:00-23:59",
                TimeBucket4="Evening", TimeSeconds=86340)),
    # Bucket boundaries: 05:59 is still Night, 06:00 is Morning.
    (359, dict(TimeBucket4="Night", TimeBucketKey4=0, Bin6hLabel="00:00-05:59")),
    (360, dict(TimeBucket4="Morning", TimeBucketKey4=1, Bin6hLabel="06:00-11:59")),
])
def test_golden_rows(df, minute, expected):
    row = df.iloc[minute]
    for col, val in expected.items():
        assert row[col] == val, f"minute {minute} {col}: {row[col]!r} != {val!r}"


def test_bins_partition_the_day(df):
    for key, width in [("TimeKey15", 15), ("TimeKey30", 30), ("TimeKey60", 60), ("TimeKey360", 360), ("TimeKey720", 720)]:
        counts = df.groupby(key).size()
        assert counts.index.tolist() == list(range(1440 // width)), key
        assert (counts == width).all(), key


def test_unlabelled_values_match_labelled(df):
    out = gtt.generate_time_table(include_labels=False)
    pd.testing.assert_frame_equal(out, df[_UNLABELLED])


# ---------------------------------------------------------------------------
# Writers and script entry point
# ---------------------------------------------------------------------------

def test_write_csv_round_trip(df, tmp_path):
    out = gtt._write_csv(df, tmp_path)
    assert out == tmp_path / "time.csv"
    back = pd.read_csv(out, dtype=str, keep_default_na=False)
    assert list(back.columns) == _LABELLED
    assert len(back) == 1440
    assert back.iloc[1439]["Bin15Label"] == "23:45-24:00"


def test_write_parquet_round_trip(df, tmp_path):
    pytest.importorskip("pyarrow")
    out = gtt._write_parquet(df, tmp_path)
    back = pd.read_parquet(out)
    assert list(back.columns) == _LABELLED
    pd.testing.assert_frame_equal(back.astype(str), df.astype(str))


def test_script_writes_csv(tmp_path):
    p = subprocess.run([sys.executable, str(_PY_DIR / "generate_time_table.py")],
                       cwd=tmp_path, capture_output=True, text=True, timeout=300)
    assert p.returncode == 0, p.stdout + p.stderr
    out = tmp_path / "output" / "time.csv"
    assert out.is_file()
    assert "1,440 rows x 18 columns" in p.stdout
    assert len(pd.read_csv(out)) == 1440


# ---------------------------------------------------------------------------
# Shared columns vs usp_TimeTable (minute grain)
# ---------------------------------------------------------------------------

# Python column -> usp_TimeTable PascalCase column with the same meaning.
# Not shared: TimeKey (minute of day here, HHMM in SQL), Bin60Label (half-open
# "13:00-14:00" here, inclusive "13:00-13:59" in SQL) and TimeBucket4.
_SHARED = {
    "Hour": "Hour24", "Minute": "Minute", "TimeText": "TimeText",
    "TimeKey15": "Bin15mKey", "TimeKey30": "Bin30mKey", "TimeKey60": "Bin1hKey",
    "TimeKey360": "Bin6hKey", "TimeKey720": "Bin12hKey",
    "Bin15Label": "Bin15mLabel", "Bin30Label": "Bin30mLabel",
    "Bin6hLabel": "Bin6hLabel", "Bin12hLabel": "Bin12hLabel",
    "TimeSeconds": "TimeSeconds", "TimeOfDay": "TimeOfDay",
}


@pytest.fixture(scope="module")
def sql_minutes() -> pd.DataFrame:
    pyodbc = pytest.importorskip("pyodbc")
    conn_str = os.environ.get(
        "PARITY_CONN",
        "DRIVER={ODBC Driver 18 for SQL Server};SERVER=localhost;UID=sa;"
        "PWD=Test@Passw0rd!;DATABASE=TestDB;Encrypt=yes;TrustServerCertificate=yes",
    )
    try:
        conn = pyodbc.connect(conn_str, autocommit=True, timeout=10)
    except pyodbc.Error as exc:  # pragma: no cover - env dependent
        if os.environ.get("PARITY_REQUIRED") == "1":
            pytest.fail(f"PARITY_REQUIRED=1 but no SQL Server reachable: {exc}")
        pytest.skip(f"No SQL Server reachable for the time parity test: {exc}")
    try:
        cur = conn.cursor()
        cur.execute("SET NOCOUNT ON; EXEC dbo.usp_TimeTable @Grain = 'Minute', @ColumnNamingStyle = 'PascalCase'")
        cols = [d[0] for d in cur.description]
        rows = [list(r) for r in cur.fetchall()]
    finally:
        conn.close()
    return pd.DataFrame(rows, columns=cols)


def test_shared_columns_match_usp_time_table(df, sql_minutes):
    assert len(sql_minutes) == len(df) == 1440
    sql = sql_minutes.sort_values("TimeSeconds").reset_index(drop=True)
    # TimeKey here is the minute of day; check it against SQL's seconds.
    assert df["TimeKey"].tolist() == (sql["TimeSeconds"] // 60).tolist()
    diffs = []
    for py_col, sql_col in _SHARED.items():
        a, b = df[py_col].astype(str), sql[sql_col].astype(str)
        bad = a.ne(b)
        if bad.any():
            i = bad[bad].index[0]
            diffs.append(f"{py_col} vs {sql_col} @ minute {i}: py={a[i]!r} sql={b[i]!r} ({int(bad.sum())} rows)")
    assert not diffs, "Python/SQL mismatches:\n  " + "\n  ".join(diffs)
