"""
Regression tests for the standalone Python date generator that need no
database. (SQL Server vs Python parity lives in test_parity.py.)

    pytest -q date/tests/test_generate_date_table.py
"""
from __future__ import annotations

import locale
import pathlib
import sys

import pandas as pd
import pytest

_PY_DIR = pathlib.Path(__file__).resolve().parents[1] / "python"
sys.path.insert(0, str(_PY_DIR))
from generate_date_table import generate_date_table, WeeklyFiscalConfig  # noqa: E402

_OFFSET_COLS = [
    "IsToday", "IsCurrentYear", "IsCurrentMonth", "IsCurrentQuarter",
    "CurrentDayOffset", "YearOffset", "CalendarMonthOffset", "CalendarQuarterOffset",
    "CalendarWeekOffset", "ISOWeekOffset",
    "FiscalMonthOffset", "FiscalQuarterOffset", "FiscalYearOffset",
    "FWWeekOffset", "FWMonthOffset", "FWQuarterOffset",
]


def _table(start, end, *, as_of=None, fy=1, wt="Last", qwt="445", tsy=1, fdow=0):
    return generate_date_table(
        start, end, fy, as_of_date=as_of, include_calendar=True, include_iso=True,
        include_fiscal=True,
        weekly_fiscal_cfg=WeeklyFiscalConfig(
            enabled=True, first_day_of_week=fdow, weekly_type=wt,
            quarter_week_type=qwt, type_start_fiscal_year=tsy,
        ),
    ).set_index("Date")


# ---------------------------------------------------------------------------
# Next/PreviousBusinessDay at the table edges used to fall back to the date
# itself, because they were searched for among the rows present.
# ---------------------------------------------------------------------------
@pytest.mark.parametrize(
    "start,end,probe,col,expected",
    [
        ("2007-06-25", "2007-06-29", "2007-06-29", "NextBusinessDay", "2007-07-02"),      # ends Fri
        ("2007-06-25", "2007-06-30", "2007-06-30", "NextBusinessDay", "2007-07-02"),      # ends Sat
        ("2007-06-25", "2007-06-29", "2007-06-25", "PreviousBusinessDay", "2007-06-22"),  # starts Mon
        ("2007-06-24", "2007-06-29", "2007-06-24", "PreviousBusinessDay", "2007-06-22"),  # starts Sun
        ("2024-03-06", "2024-03-06", "2024-03-06", "NextBusinessDay", "2024-03-07"),      # single day
        ("2024-03-06", "2024-03-06", "2024-03-06", "PreviousBusinessDay", "2024-03-05"),
    ],
)
def test_business_day_at_table_edges(start, end, probe, col, expected):
    df = _table(start, end)
    assert df.loc[pd.Timestamp(probe), col] == pd.Timestamp(expected)


def test_business_days_are_strict_neighbours_everywhere():
    df = _table("2023-12-20", "2024-01-20")
    nxt, prv = df["NextBusinessDay"], df["PreviousBusinessDay"]
    assert (nxt > df.index).all() and (prv < df.index).all()
    assert (nxt.dt.weekday < 5).all() and (prv.dt.weekday < 5).all()
    assert ((nxt - df.index).dt.days <= 3).all() and ((df.index - prv).dt.days <= 3).all()


# ---------------------------------------------------------------------------
# An as-of date outside the table used to be clamped to the table edge, so
# every offset was measured from the wrong date. Offsets in a narrow table must
# equal those of a wide table that contains the as-of date.
# ---------------------------------------------------------------------------
@pytest.mark.parametrize(
    "narrow,as_of,cfg",
    [
        (("2015-01-01", "2016-12-31"), "2026-12-04", dict(fy=7)),
        (("2020-03-01", "2020-12-31"), "2012-05-05", dict(fy=1, wt="Nearest", qwt="454")),
        (("2010-01-01", "2010-12-31"), "2019-01-02", dict(fy=12, tsy=0, fdow=1)),
    ],
)
def test_as_of_outside_table_matches_wide_table(narrow, as_of, cfg):
    lo = min(narrow[0], as_of)
    hi = max(narrow[1], as_of)
    small = _table(*narrow, as_of=as_of, **cfg)
    wide = _table(lo, hi, as_of=as_of, **cfg).loc[small.index]
    for col in _OFFSET_COLS:
        pd.testing.assert_series_equal(small[col], wide[col], check_names=False, obj=col)
    assert not small["IsToday"].any()


# ---------------------------------------------------------------------------
# FWDatePreviousMonth/Quarter needed the FW year BEFORE the first one in the
# table (its 52/53-week length); with a Nov/Dec fiscal start and start-year
# labels that year was never computed, so Q1 rows were a week off.
# ---------------------------------------------------------------------------
def test_previous_quarter_across_prior_53_week_year_golden():
    df = _table("2003-01-01", "2003-12-31", as_of="2003-01-01", fy=12, wt="Last", tsy=0)
    row = df.loc[pd.Timestamp("2003-01-01")]
    assert (row["FWYearNumber"], row["FWQuarterNumber"]) == (2002, 1)
    assert row["FWDatePreviousQuarter"] == pd.Timestamp("2002-09-25")  # same as usp_DateTable


@pytest.mark.parametrize("fy", [11, 12])
@pytest.mark.parametrize("wt", ["Last", "Nearest"])
def test_one_year_tables_match_wide_table(fy, wt):
    """Every non-as-of column of a one-year table equals the same dates of a wide table."""
    wide = _table("1999-01-01", "2012-12-31", as_of="2005-06-01", fy=fy, wt=wt, tsy=0)
    cols = [c for c in wide.columns if c not in _OFFSET_COLS]
    for year in range(2001, 2011):
        small = _table(f"{year}-01-01", f"{year}-12-31", as_of=f"{year}-01-01", fy=fy, wt=wt, tsy=0)
        pd.testing.assert_frame_equal(small[cols], wide.loc[small.index, cols], obj=f"{year}")


@pytest.mark.parametrize("as_of", ["9999-12-31", "0001-01-01"])
def test_as_of_beyond_weekly_fiscal_range_does_not_crash(as_of):
    """An as-of with no FW year (past FW 3..9997) used to raise ValueError
    building a year-10000 boundary; like usp_DateTable, its FW month/quarter
    offsets are now NULL while the week offset is still measured."""
    df = _table("2024-01-01", "2024-01-07", as_of=as_of, fy=7)
    assert df["FWMonthOffset"].isna().all() and df["FWQuarterOffset"].isna().all()
    expected_weeks = (df["FWWeekIndex"].astype(int)
                      - ((pd.Timestamp(as_of) - pd.Timestamp("1900-12-30")).days // 7 + 1))
    assert (df["FWWeekOffset"] == expected_weeks).all()


def test_table_beyond_weekly_fiscal_range_raises_clear_error():
    with pytest.raises(ValueError, match="fiscal years 3-9997"):
        _table("9998-01-01", "9998-01-31", as_of="9998-01-01")


# ---------------------------------------------------------------------------
# Names must be English regardless of the process locale (strftime("%B") etc.
# followed LC_TIME, e.g. "Mai"/"Mittwoch" under German).
# ---------------------------------------------------------------------------
def test_names_are_english_under_a_non_english_locale():
    saved = locale.setlocale(locale.LC_TIME)
    for candidate in ("de_DE.UTF-8", "de_DE.utf8", "de_DE", "German_Germany.1252", "German"):
        try:
            locale.setlocale(locale.LC_TIME, candidate)
            break
        except locale.Error:
            continue
    else:
        pytest.skip("no German locale available on this machine")
    try:
        df = _table("2024-05-01", "2024-05-07", as_of="2024-05-01", fy=5)
        row = df.loc[pd.Timestamp("2024-05-01")]
        assert row["MonthName"] == "May" and row["MonthShort"] == "May"
        assert row["DayName"] == "Wednesday" and row["DayShort"] == "Wed"
        assert row["MonthYear"] == "May 2024"
        assert row["FiscalMonthName"] == "May" and row["FWWeekDayNameShort"] == "Wed"
        assert row["CalendarWeekDateRange"] == "Apr 28 - May 04, 2024"
        assert row["ISOWeekDateRange"] == "Apr 29 - May 05, 2024"
        assert row["FWMonthLabel"].startswith("FM ") and row["FWMonthLabel"][3:6] in {"Apr", "May"}
    finally:
        locale.setlocale(locale.LC_TIME, saved)


# ---------------------------------------------------------------------------
# The WeeklyFiscalSystem label used to echo the raw input ("Weekly (999 Foo)")
# even though the calculations had fallen back to 445 / Last.
# ---------------------------------------------------------------------------
@pytest.mark.parametrize(
    "wt,qwt,expected",
    [
        ("Last", "445", "Weekly (445 Last)"),
        # Only inputs usp_DateTable reads the same way: its @QuarterWeekType is
        # nvarchar(3), so a padded " 544 " would be cut to " 54" there.
        (" nearest ", "544", "Weekly (544 Nearest)"),
        ("Foo", "999", "Weekly (445 Last)"),
        (None, None, "Weekly (445 Last)"),
    ],
)
def test_weekly_fiscal_label_reports_normalized_settings(wt, qwt, expected):
    df = _table("2024-01-01", "2024-01-31", wt=wt, qwt=qwt)
    assert set(df["WeeklyFiscalSystem"]) == {expected}
