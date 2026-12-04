# Date Dimension Table - DAX

`DateTable.dax` builds the date dimension as a DAX calculated table, with no Power Query step. It returns the same 131 columns, in the same order and with the same values, as `usp_DateTable` with every column group on (calendar, ISO weeks, monthly fiscal, weekly fiscal).

`DateTable.udf.dax` packages the same logic as DAX user-defined functions (UDFs) that take the settings as parameters: see [User-defined functions](#user-defined-functions).

`date/tests/test_dax.py` checks every value of both against the Python generator (and, through it, `usp_DateTable`) across the same configurations as the Power Query tests, plus dates before 1900. It needs Power BI Desktop running on Windows (see [Tests](#tests)) and is skipped elsewhere, including CI.

## Setup

1. In Power BI Desktop: **Modeling > New table**
2. Paste the whole of `DateTable.dax` into the formula bar
3. Edit the settings at the top (see below) and commit the formula
4. **Table tools > Mark as date table**, on the `Date` column

## Settings

The settings are the `VAR`s at the top of the file, between the `SETTINGS` markers.

| Setting | Default | Description |
|---|---|---|
| StartDate | `DATE ( 2020, 1, 1 )` | First date in the table |
| EndDate | `DATE ( 2030, 12, 31 )` | Last date (inclusive). Before `StartDate` raises an error |
| AsOfDate | `TODAY ()` | Reference date for the `Is*` and `*Offset` columns; may lie outside the date range |
| FiscalStartMonth | `1` | First month of the fiscal year (1-12; out-of-range values are clamped) |
| FirstDayOfWeek | `0` | First day of the weekly fiscal week: 0 = Sunday ... 6 = Saturday (taken modulo 7) |
| WeeklyType | `"Last"` | `"Last"` or `"Nearest"`: how a weekly fiscal year's first day relates to the 1st of the fiscal start month |
| QuarterWeekType | `"445"` | `"445"`, `"454"` or `"544"` |
| TypeStartFiscalYear | `0` | 0 = label weekly fiscal years by their start year, 1 = by their end year |

`TODAY ()` is evaluated when the table is calculated (on refresh), not when a report is viewed. Use a fixed date instead to pin the offsets.

Month and day names and the week range labels are always English, whatever the report's locale.

### What a setting cannot do

A calculated table's columns are fixed, so two choices that are parameters elsewhere are edits here:

- **Column names**: the last line returns `SpacedNames` (default, e.g. `Day of Week`) or `PascalCaseNames` (e.g. `DayOfWeek`).
  ```dax
  RETURN
      PascalCaseNames
  ```
- **Column groups**: every group is included. To leave one out, delete its lines from the list you return (each group starts with a comment: `-- Calendar`, `-- ISO weeks`, `-- Monthly fiscal`, `-- Weekly fiscal`). Columns you do not return are not calculated.

### Dates before 1900

DAX's `DATE()` reads years 0-1899 as 1900-3799 (`DATE ( 1899, 12, 1 )` is 3799-12-01), so give an earlier `StartDate` by arithmetic:

```dax
VAR StartDate = DATE ( 1900, 1, 1 ) - 31     -- 1899-12-01
```

The table itself handles such dates, from 0100-01-01, the earliest date DAX supports (it silently turns earlier ones into 0100-01-01). `EndDate` can be at most 9998-12-31: later dates overflow columns such as `NextBusinessDay`, as in `usp_DateTable`.

Weekly fiscal columns cover fiscal years 101-9997 (3-9997 in the other implementations, which have earlier dates to work with). A date range past them raises an error unless you delete those columns, and an `AsOfDate` past them leaves `FWMonthOffset` and `FWQuarterOffset` blank, as in `usp_DateTable`.

## User-defined functions

`DateTable.udf.dax` defines the same table as functions, so the settings become parameters and the model keeps one copy of the logic for any number of date tables. It needs a Power BI version with DAX user-defined functions (a preview feature at first: turn it on under **File > Options and settings > Options > Preview features** if your version lists it).

| Function | Returns |
|---|---|
| `DateTable.PascalCase ( StartDate, EndDate, AsOfDate, FiscalStartMonth, FirstDayOfWeek, WeeklyType, QuarterWeekType, TypeStartFiscalYear )` | The table with PascalCase names (`DayOfWeek`) |
| `DateTable.Spaced ( ... same parameters ... )` | The table with spaced names (`Day of Week`) |
| `DateTable.MonthStart ( K )`, `DateTable.FWYearStart ( ... )`, `DateTable.WeekRange ( ... )` | Helpers the two above use |

The parameters mean the same as the [settings](#settings) and have no defaults. Every column group is included; to keep fewer columns, wrap the call in `SELECTCOLUMNS`.

1. Open **DAX query view**, paste the whole file and run it: the `EVALUATE` at the end previews a table.
2. Click **Update model with changes** to save the functions in the model.
3. **Modeling > New table**:
   ```dax
   Date =
   DateTable.Spaced ( DATE ( 2020, 1, 1 ), DATE ( 2030, 12, 31 ), TODAY (), 7, 0, "Last", "445", 0 )
   ```
4. **Table tools > Mark as date table**, on the `Date` column.

The range limits under [Dates before 1900](#dates-before-1900) apply to the functions too, with one difference: a function always computes its weekly fiscal columns, even when `SELECTCOLUMNS` around the call drops them. So every date must lie in weekly fiscal years 101-9997 (roughly 0101-01-01 to 9997-12-31, depending on the settings); a date past that raises an error even if you select only calendar columns.

`DateTable.udf.dax` is generated from `DateTable.dax` by `tools/dax_udf/build_udf.py`: make changes in `DateTable.dax` and rerun the script (`python tools/dax_udf/build_udf.py`). `date/tests/test_dax_udf_sync.py` fails, also in CI, when the two disagree.

## Columns

The columns, their names in both styles, and their meaning are those of `usp_DateTable`: see the [SQL Server column reference](../sql-server/USAGE.md#column-reference). Dates are DAX date/time values at midnight; flags are TRUE/FALSE.

## Tests

`date/tests/test_dax.py` evaluates the file with the Analysis Services engine inside Power BI Desktop, through `tools/dax_runner` (it compiles a small read-only query runner with the .NET Framework C# compiler). To run it:

1. Open Power BI Desktop with a report that has at least one table (the engine only answers queries in such a model; the tests change nothing in it)
2. `pytest -q date/tests/test_dax.py`

The runner connects to the most recently started Power BI Desktop that answers a test query; if none does, the tests are skipped and the skip reason says why. Set `DAX_CONNECTION` to a connection string to use another engine instead, and `PBI_DESKTOP_BIN` if Power BI Desktop is not in the default folder.
