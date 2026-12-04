"""
Generate the DAX user-defined-function (UDF) files from the calculated-table files:

    date/dax/DateTable.dax  ->  date/dax/DateTable.udf.dax
    time/dax/TimeTable.dax  ->  time/dax/TimeTable.udf.dax

The calculated tables are the source: edit them, then run

    python tools/dax_udf/build_udf.py

date/tests/test_dax_udf_sync.py fails (also in CI) when a UDF file is not
what this script generates from the current calculated-table file.
"""
from __future__ import annotations

import pathlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
DATE_SRC, DATE_OUT = "date/dax/DateTable.dax", "date/dax/DateTable.udf.dax"
TIME_SRC, TIME_OUT = "time/dax/TimeTable.dax", "time/dax/TimeTable.udf.dax"
_FW_ERROR_TABLE = "Weekly fiscal columns cover fiscal years 101-9997 only. Narrow the date range or leave those columns out."
_FW_ERROR_UDF = "Weekly fiscal columns cover fiscal years 101-9997 only. Narrow the date range."


def _read(path: str) -> str:
    return (ROOT / path).read_bytes().decode("utf-8").replace("\r\n", "\n")


def _indent(text: str, n: int) -> str:
    return "\n".join((" " * n + ln) if ln.strip() else "" for ln in text.split("\n"))


def _strip_parens(s: str) -> str:
    """'( k + 1 )' -> 'k + 1', but leave '( a ) * ( b )' alone."""
    s = s.strip()
    if s.startswith("( ") and s.endswith(" )"):
        depth = 0
        for i, ch in enumerate(s):
            depth += ch == "("
            depth -= ch == ")"
            if depth == 0 and i < len(s) - 1:
                return s
        return s[2:-2]
    return s


def _sub(pattern: str, repl, text: str, flags: int = 0, count: int | None = None) -> str:
    """re.subn that fails loudly when the source no longer has the expected shape."""
    new, n = re.subn(pattern, repl, text, flags=flags)
    if not n or (count is not None and n != count):
        raise ValueError(f"expected {count or 'some'} match(es), found {n}: {pattern[:80]}")
    return new


_DATE_PARAMS = [
    ("StartDate", "DATETIME", "first date of the table"),
    ("EndDate", "DATETIME", "last date (inclusive)"),
    ("AsOfDate", "DATETIME", "reference date for the Is* and *Offset columns"),
    ("FiscalStartMonth", "INT64", "1-12; month the fiscal year starts"),
    ("FirstDayOfWeek", "INT64", "weekly fiscal weeks: 0 = Sunday .. 6 = Saturday"),
    ("WeeklyType", "STRING", '"Last" or "Nearest"'),
    ("QuarterWeekType", "STRING", '"445", "454" or "544"'),
    ("TypeStartFiscalYear", "INT64", "0 = label FW years by start year, 1 = by end year"),
]


def build_date() -> str:
    src = _read(DATE_SRC)
    body = src[src.index("-- Normalized settings"):src.index("-- Final columns")]
    body = body.replace("-- Normalized settings (same fallbacks as the other implementations)",
                        "-- Normalized parameters (same fallbacks as the other implementations)")
    # The month-start formula becomes the DateTable.MonthStart helper.
    body = _sub(r"-- Month starts are computed.*?VAR _SerialBase = [^\n]*\n\n", "", body, flags=re.S, count=1)
    body = _sub(r'"@Start",\n.*?RETURN f \+ IF \( _WT = "Last" \|\| dw < 5, 1 - dw, 8 - dw \),\n\s*"@NextStart",\n'
                r'.*?RETURN f \+ IF \( _WT = "Last" \|\| dw < 5, 1 - dw, 8 - dw \)\n',
                '"@Start", DateTable.FWYearStart ( [Value], _FY, _OffsetFY * _TSY, _FDOW, _WT ),\n'
                '            "@NextStart", DateTable.FWYearStart ( [Value] + 1, _FY, _OffsetFY * _TSY, _FDOW, _WT )\n',
                body, flags=re.S, count=1)
    body = _sub(r"365 \* INT \( \( (.+?) - 2 \) / 12 \) \+ .*? \+ _SerialBase",
                lambda m: f"DateTable.MonthStart ( {_strip_parens(m.group(1))} )", body)
    body = body.replace("(see _SerialBase)", "(see DateTable.MonthStart)")
    if "_SerialBase" in body:
        raise ValueError("a month-start formula was not converted to DateTable.MonthStart")
    # Week labels become the DateTable.WeekRange helper.
    body = _sub(r'"(\w+DateRange)",\n\s*LEFT \( PATHITEM \( _MonthNames, MONTH \( (\w+) \) \), 3 \) & " " & FORMAT \( DAY \( \2 \), "00" \) & " - "\n'
                r'\s*& LEFT \( PATHITEM \( _MonthNames, MONTH \( (\w+) \) \), 3 \) & " " & FORMAT \( DAY \( \3 \), "00" \) & ", " & YEAR \( \3 \)',
                r'"\1", DateTable.WeekRange ( \2, \3 )', body, count=3)
    # A function caller cannot leave the weekly fiscal columns out (see the header).
    body = _sub(re.escape(_FW_ERROR_TABLE), _FW_ERROR_UDF, body, count=1)
    body = body.rstrip() + "\n"

    def columns(var: str, end: str) -> str:
        block = src[src.index(f"VAR {var} ="):src.index(end)].rstrip()
        cols = block[block.index("_Table,\n") + len("_Table,\n"):block.rindex(")")].rstrip()
        return cols.replace("\n        ", "\n").removeprefix("        ")

    pascal_cols = columns("PascalCaseNames", "VAR SpacedNames =")
    spaced_cols = columns("SpacedNames", "\nRETURN")
    param_lines = ",\n".join(f"        {n} : {t}" for n, t, _ in _DATE_PARAMS)
    param_doc = "\n".join(f"    ///   {n:<20} {d}" for n, _, d in _DATE_PARAMS)
    arg_list = ", ".join(n for n, _, _ in _DATE_PARAMS)

    return f'''/*
    DateTable.udf.dax - Date dimension as DAX user-defined functions (UDFs).

    Same columns and values as DateTable.dax and usp_DateTable (every column
    group on), packaged as functions that take the settings as parameters:

        DateTable.PascalCase ( StartDate, EndDate, AsOfDate, FiscalStartMonth,
            FirstDayOfWeek, WeeklyType, QuarterWeekType, TypeStartFiscalYear )
        DateTable.Spaced ( same parameters )       -- names like "Day of Week"

    HOW TO USE (Power BI Desktop with DAX user-defined functions available)
        1. DAX query view: paste this whole file and run it. The EVALUATE at
           the end previews a table.
        2. Click "Update model with changes" to save the functions to the model.
        3. Modeling > New table, e.g.
               Date = DateTable.Spaced ( DATE ( 2020, 1, 1 ), DATE ( 2030, 12, 31 ),
                          TODAY (), 7, 0, "Last", "445", 0 )
           and mark it as a date table on [Date].

    A function's columns are fixed, so the naming style is chosen by which
    function you call, and every column group is included: to drop some, wrap
    the call in SELECTCOLUMNS with the columns you want.

    Dates before 1900: DATE() reads years 0-1899 as 1900-3799, so pass such a
    StartDate by arithmetic, e.g. DATE ( 1900, 1, 1 ) - 31 for 1899-12-01.
    Range: every date must lie in weekly fiscal years 101-9997 (roughly
    0101-01-01 to 9997-12-31, depending on the settings). Unlike the calculated
    table, a function always computes its weekly fiscal columns, even when
    SELECTCOLUMNS around the call drops them.

    Generated from DateTable.dax by tools/dax_udf/build_udf.py: edit that file
    and rerun the script rather than editing this one.
*/
DEFINE
    /// Serial number (whole-day date value) of the first day of month index
    /// K = year * 12 + month - 1: the days-from-civil formula on a year that
    /// starts in March. Used instead of DATE, EDATE and EOMONTH: DATE reads
    /// years 0-1899 as 1900-3799, and EDATE/EOMONTH return wrong days in some
    /// years before 1900 (e.g. 1803).
    FUNCTION DateTable.MonthStart = ( K : INT64 ) =>
        VAR k2 = K - 2
        RETURN
            365 * INT ( k2 / 12 ) + INT ( k2 / 48 ) - INT ( k2 / 1200 ) + INT ( k2 / 4800 )
                + INT ( ( 153 * MOD ( k2, 12 ) + 2 ) / 5 )
                + INT ( DATE ( 1900, 1, 1 ) ) - 693901          -- the formula gives 693901 for 1900-01

    /// First day of weekly fiscal year FWYear: the first day of week on or
    /// before ("Last") or nearest to ("Nearest") the 1st of the fiscal start
    /// month of calendar year FWYear - YearOffset.
    FUNCTION DateTable.FWYearStart = (
        FWYear : INT64,
        FiscalStartMonth : INT64,
        YearOffset : INT64,
        FirstDayOfWeek : INT64,
        WeeklyType : STRING
    ) =>
        VAR f = DateTable.MonthStart ( ( FWYear - YearOffset ) * 12 + FiscalStartMonth - 1 )
        VAR dw = MOD ( f - 1 - FirstDayOfWeek, 7 ) + 1      -- serial 1 (1899-12-31) is a Sunday
        RETURN f + IF ( WeeklyType = "Last" || dw < 5, 1 - dw, 8 - dw )

    /// Week label such as "Dec 31 - Jan 06, 2024", for the days FirstDay..LastDay.
    FUNCTION DateTable.WeekRange = ( FirstDay : INT64, LastDay : INT64 ) =>
        VAR names = "Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec"
        RETURN
            PATHITEM ( names, MONTH ( FirstDay ) ) & " " & FORMAT ( DAY ( FirstDay ), "00" ) & " - "
                & PATHITEM ( names, MONTH ( LastDay ) ) & " " & FORMAT ( DAY ( LastDay ), "00" ) & ", " & YEAR ( LastDay )

    /// The date table with PascalCase column names, in usp_DateTable's order.
{param_doc}
    FUNCTION DateTable.PascalCase = (
{param_lines}
    ) =>
{_indent(body, 8)}
        RETURN
            SELECTCOLUMNS (
                _Table,
{_indent(pascal_cols, 16)}
            )

    /// The date table with spaced column names ("Day of Week"); same
    /// parameters as DateTable.PascalCase.
    FUNCTION DateTable.Spaced = (
{param_lines}
    ) =>
        SELECTCOLUMNS (
            DateTable.PascalCase ( {arg_list} ),
{_indent(spaced_cols, 12)}
        )

-- Preview; edit the arguments to try other settings.
EVALUATE
    DateTable.Spaced ( DATE ( 2020, 1, 1 ), DATE ( 2030, 12, 31 ), TODAY (), 1, 0, "Last", "445", 0 )
'''


def build_time() -> str:
    src = _read(TIME_SRC)
    rows = src[src.index("    GENERATE (\n"):src.index("VAR _MinuteRows")].rstrip()
    rows = _sub(r'FORMAT \( h, "00" \) & ":" & FORMAT \( mi, "00" \)', "TimeTable.HHMM ( minuteOfDay )", rows, count=1)
    rows = _sub(r'FORMAT \( INT \( (\w+) / 60 \), "00" \) & ":" & FORMAT \( MOD \( \1, 60 \), "00" \)',
                r"TimeTable.HHMM ( \1 )", rows, count=10)
    rows = _sub(r'"(Bin\w+Label)",\n\s*(TimeTable\.HHMM \( \w+ \)) & "-"\n\s*& (TimeTable\.HHMM \( \w+ \))',
                r'"\1", \2 & "-" & \3', rows, count=5)
    rows = "\n".join(ln[4:] if ln.startswith("    ") else ln for ln in rows.split("\n"))

    def function(name: str, minute: bool, doc: str) -> str:
        block = src[src.index(f"VAR {name} =\n"):]
        block = block[:block.index("\n    )\n") + len("\n    )")]
        cols = block[block.index(",\n", block.index("SELECTCOLUMNS")) + 2:block.rindex(")")].rstrip()
        cols = "\n".join(ln[8:] for ln in cols.split("\n"))
        source = "FILTER ( TimeTable.AllSeconds ( ), [Second] = 0 )" if minute else "TimeTable.AllSeconds ( )"
        return (f"    /// {doc}\n    FUNCTION TimeTable.{name} = ( ) =>\n        SELECTCOLUMNS (\n"
                f"            {source},\n{_indent(cols, 12)}\n        )")

    return f'''/*
    TimeTable.udf.dax - Time dimension as DAX user-defined functions (UDFs).

    Same columns and values as TimeTable.dax and usp_TimeTable (labels
    included), one function per grain and naming style:

        TimeTable.SecondSpaced ( )       86,400 rows, names like "Hour 24"
        TimeTable.SecondPascalCase ( )   86,400 rows, names like "Hour24"
        TimeTable.MinuteSpaced ( )       1,440 rows, no Second column, TimeKey as HHMM
        TimeTable.MinutePascalCase ( )   1,440 rows, no Second column, TimeKey as HHMM

    HOW TO USE (Power BI Desktop with DAX user-defined functions available)
        1. DAX query view: paste this whole file and run it. The EVALUATE at
           the end previews a table.
        2. Click "Update model with changes" to save the functions to the model.
        3. Modeling > New table, e.g.  Time = TimeTable.MinuteSpaced ( )
           and set the Time column's data type to Time (DAX returns it as a
           date/time on 1899-12-30).

    To leave columns out, wrap the call in SELECTCOLUMNS with the columns you
    want.

    Generated from TimeTable.dax by tools/dax_udf/build_udf.py: edit that file
    and rerun the script rather than editing this one.
*/
DEFINE
    /// "HH:MM" for a minute of the day, 0-1440 (1440 is "24:00").
    FUNCTION TimeTable.HHMM = ( MinuteOfDay : INT64 ) =>
        FORMAT ( INT ( MinuteOfDay / 60 ), "00" ) & ":" & FORMAT ( MOD ( MinuteOfDay, 60 ), "00" )

    /// Every second of the day with every column under its PascalCase name,
    /// plus @TimeKeyMinute (HHMM) for the minute grain.
    FUNCTION TimeTable.AllSeconds = ( ) =>
{_indent(rows, 8)}

{function("SecondPascalCase", False, "One row per second, PascalCase names, in usp_TimeTable's order.")}

{function("SecondSpaced", False, "One row per second, spaced names, in usp_TimeTable's order.")}

{function("MinutePascalCase", True, "One row per minute (no Second column), PascalCase names.")}

{function("MinuteSpaced", True, "One row per minute (no Second column), spaced names.")}

-- Preview
EVALUATE
    TimeTable.SecondSpaced ( )
'''


def build() -> dict[str, str]:
    """{output path relative to the repo root: generated text (LF line ends)}."""
    return {DATE_OUT: build_date(), TIME_OUT: build_time()}


def main() -> None:
    for path, text in build().items():
        (ROOT / path).write_bytes(text.replace("\n", "\r\n").encode("utf-8"))  # CRLF, like the sources
        print(f"wrote {path} ({len(text.splitlines())} lines)")


if __name__ == "__main__":
    main()
