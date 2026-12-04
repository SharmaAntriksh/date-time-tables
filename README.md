# Date & Time Dimension Tables

Production-ready date and time dimension table generators for business intelligence, data warehousing, and analytics pipelines. Available in **SQL Server**, **Python**, **Power Query (M)**, and **DAX**.

## Features

- **Multi-platform** - the date table has the same logic and PascalCase column names in SQL Server, Python, Power Query, and DAX (the SQL/Python weekly fiscal columns are checked for parity in CI). The SQL Server, Power Query, and DAX time tables return the same columns in the same order (CI runs the T-SQL time tests; the Power Query and DAX checks need Power BI Desktop, so they run locally on Windows only); the Python time table has its own schema: see [Time tables](#time-tables)
- **Configurable** - toggle ISO-8601, fiscal, and weekly fiscal (4-4-5/4-5-4/5-4-4) column groups (which toggles exist varies by implementation; see [Parameters](#parameters))
- **Fiscal calendar support** - any fiscal start month, with dedicated fiscal year/quarter/month columns
- **Weekly fiscal calendars** - 4-4-5, 4-5-4, and 5-4-4 patterns used in retail and enterprise reporting
- **As-of relative columns** - IsToday, CurrentDayOffset, YearOffset, QuarterOffset, and more
- **Column naming styles** - choose between `PascalCase` and `Spaced` naming (SQL Server, Power Query, and DAX; Python outputs PascalCase)

## Structure

```
date-time-tables/
├── date/
│   ├── python/              # Standalone Python generator
│   ├── sql-server/          # T-SQL stored procedure
│   │   └── tests/           # T-SQL regression tests
│   ├── power-query/
│   │   ├── functions/       # Modular building blocks + orchestrator
│   │   └── fn_DateTable.pq  # Standalone (all logic in one file)
│   ├── dax/                 # DAX calculated table and user-defined functions
│   └── tests/               # Python generator, SQL vs Python parity, Power Query and DAX vs Python (pytest)
├── time/
│   ├── python/              # Standalone Python generator
│   ├── sql-server/          # T-SQL stored procedure
│   │   └── tests/           # T-SQL regression tests
│   ├── power-query/         # Power Query function
│   ├── dax/                 # DAX calculated table and user-defined functions
│   └── tests/               # Python generator, Python, Power Query and DAX vs SQL Server (pytest)
└── tools/
    ├── pq_runner/           # Runs Power Query (M) via Power BI Desktop's engine, for the Power Query tests
    ├── dax_runner/          # Runs read-only DAX queries against Power BI Desktop's engine, for the DAX tests
    └── dax_udf/             # Generates the DAX user-defined-function files from the calculated-table files
```

The Power Query tests need Windows with Power BI Desktop installed (set `PBI_DESKTOP_BIN` if it is not in the default folder) and skip elsewhere, including CI. The DAX tests also need Power BI Desktop running with a report that has at least one table (they only query it; nothing in it changes).

Running a Python generator as a script writes its output to an `output/` folder next to where you run it; that folder is git-ignored.

## Quick Start

### Python

```bash
pip install pandas numpy pyarrow
```

Each generator is a standalone script: edit the configuration block at the bottom of the file and run it (`python generate_date_table.py`), or import it. The folders are not Python packages, and a `time` package would clash with Python's built-in `time` module, so put the script folders on `sys.path` rather than importing `date.python...` / `time.python...`:

```python
import sys
sys.path[:0] = ["date/python", "time/python"]  # paths relative to the repo root

from generate_date_table import generate_date_table, WeeklyFiscalConfig
from generate_time_table import generate_time_table

dates = generate_date_table(
    start_date="2021-01-01",
    end_date="2026-12-31",
    fiscal_start_month=7,
    as_of_date="2025-03-31",   # defaults to end_date when omitted
    include_iso=True,          # ISO columns are off by default in Python
    weekly_fiscal_cfg=WeeklyFiscalConfig(enabled=True, quarter_week_type="445"),
)

times = generate_time_table()  # minute grain only (1,440 rows)
```

### SQL Server

```sql
-- Date dimension (@StartDate, @EndDate and @AsOfDate are required)
EXEC dbo.usp_DateTable
    @StartDate        = '2021-01-01',
    @EndDate          = '2026-12-31',
    @AsOfDate         = '2025-03-31',
    @FiscalStartMonth = 7;

-- Time dimension ('Second' is the default grain)
EXEC dbo.usp_TimeTable @Grain = 'Minute';
```

### Power Query

Import `fn_DateTable.pq` (standalone) or the modular functions in `functions/` (`fn_Calendar.pq`, `fn_ISOWeeks.pq`, `fn_Fiscal.pq`, `fn_WeeklyFiscal.pq`, `fn_Orchestrate.pq`) into Power BI or Excel. See the included `Date Table.pbix` for a working example. The `.pbix` keeps its own copy of the queries and may lag the `.pq` files; paste the current `.pq` code into its queries (Advanced Editor) before relying on it.

### DAX

In Power BI Desktop, **Modeling > New table**, and paste `date/dax/DateTable.dax` or `time/dax/TimeTable.dax`. Settings are the `VAR`s at the top of the date table; the last line picks the column names (and, for the time table, the grain).

Or, with DAX user-defined functions, run `DateTable.udf.dax` / `TimeTable.udf.dax` in DAX query view, save the functions to the model, and create tables from them:

```dax
Date = DateTable.Spaced ( DATE ( 2020, 1, 1 ), DATE ( 2030, 12, 31 ), TODAY (), 7, 0, "Last", "445", 0 )
Time = TimeTable.MinuteSpaced ( )
```

See their `USAGE.md` files.

## Parameters

Date table parameters and their defaults in each implementation. "Required" means the caller must supply a value; "always" means the columns are always included and there is no toggle.

| Parameter | Description | SQL Server | Python | Power Query | DAX |
|---|---|---|---|---|---|
| StartDate | Beginning of date range | required | required | required | 2020-01-01 |
| EndDate | End of date range | required | required | required | 2030-12-31 |
| AsOfDate | Reference date for relative columns | required | `end_date` | required | `TODAY ()` |
| FiscalStartMonth | Fiscal year start month (1-12) | 1 | 1 | required | 1 |
| IncludeCalendar | As-of flags and offsets (IsToday, YearOffset, ...) | always | `True` | always | always |
| IncludeISO | Include ISO-8601 week columns | 1 | `False` | always | on (delete lines to drop) |
| IncludeFiscal | Include monthly fiscal columns | 1 | `True` | always | on (delete lines to drop) |
| IncludeWeeklyFiscal | Include 4-4-5 weekly fiscal columns | 0 | `False` | required | on (delete lines to drop) |
| FirstDayOfWeek | 0 = Sunday … 6 = Saturday (weekly fiscal) | 0 | 0 | required | 0 |
| WeeklyType | `Last` or `Nearest` (weekly fiscal) | `Last` | `Last` | required | `Last` |
| QuarterWeekType | `445`, `454`, or `544` (weekly fiscal) | `445` | `445` | required | `445` |
| TypeStartFiscalYear | 0 = label by start year, 1 = by end year (weekly fiscal) | 0 | 1 | required | 0 |
| ColumnNamingStyle | `PascalCase` or `Spaced` | `Spaced` | PascalCase only | `Spaced` | `Spaced` (last line) |

In Python the weekly fiscal settings are fields of `WeeklyFiscalConfig` (`enabled`, `first_day_of_week`, `weekly_type`, `quarter_week_type`, `type_start_fiscal_year`), and the include flags are `include_calendar`, `include_iso` and `include_fiscal`.

Note that `TypeStartFiscalYear` defaults differ: with a non-January fiscal start, the same call labels weekly fiscal years differently in SQL Server and Python unless you set it explicitly.

### Time tables

| | SQL Server | Power Query | DAX | Python |
|---|---|---|---|---|
| Grain | `Second` (default) or `Minute`; anything else is an error | `Second` or `Minute`; anything else is an error | `Second` (default) or `Minute`, picked on the last line | minute only |
| Column set | Hour 24/12, AM/PM, 15m-12h bin keys and labels, six-part period of day | same columns, names and order as SQL Server (bin labels always included) | same as Power Query | `TimeKey`, `TimeKey15`-`TimeKey720` bin keys, `Bin15Label`-`Bin12hLabel`, four-part `TimeBucket4` |
| Naming style | `Spaced` (default) or `PascalCase` | `Spaced` (default) or `PascalCase` | `Spaced` (default) or `PascalCase`, picked on the last line | PascalCase only |

The Python time generator has its own, smaller schema; it is not a drop-in replacement for the SQL Server / Power Query time table.

## Documentation

Each implementation includes a detailed `USAGE.md` with setup instructions, parameter reference, usage examples, and a complete column dictionary:

- [Date - Python](date/python/USAGE.md)
- [Date - SQL Server](date/sql-server/USAGE.md)
- [Date - Power Query](date/power-query/USAGE.md)
- [Date - DAX](date/dax/USAGE.md)
- [Time - Python](time/python/USAGE.md)
- [Time - SQL Server](time/sql-server/USAGE.md)
- [Time - Power Query](time/power-query/USAGE.md)
- [Time - DAX](time/dax/USAGE.md)

## Attribution

The weekly fiscal calendar logic is based on [SQLBI's DAX date template](https://github.com/sql-bi/DaxDateTemplate) by Marco Russo and Alberto Ferrari.

## License

This project is licensed under the [MIT License](LICENSE).
