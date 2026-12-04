# Time Dimension Table - DAX

`TimeTable.dax` builds the time dimension as a DAX calculated table, at second grain (86,400 rows) or minute grain (1,440 rows). It returns the same columns, in the same order and with the same values, as `usp_TimeTable` with labels included (and so as `time.pq`).

`TimeTable.udf.dax` packages the same table as DAX user-defined functions (UDFs): see [User-defined functions](#user-defined-functions).

`time/tests/test_time_dax.py` checks all four results of both against `usp_TimeTable`. It needs Power BI Desktop running on Windows (see [Tests](#tests)) and is skipped elsewhere, including CI.

## Setup

1. In Power BI Desktop: **Modeling > New table**
2. Paste the whole of `TimeTable.dax` into the formula bar
3. Pick the result on the last line (see below) and commit the formula
4. Set the `Time` column's data type to **Time**: DAX returns it as a date/time on 1899-12-30

## Grain and column names

A calculated table's columns are fixed, so the grain and the naming style are chosen by the result the last line returns:

| Result | Rows | Columns |
|---|---|---|
| `SecondSpaced` (default) | 86,400 | 36, names like `Hour 24` |
| `SecondPascalCase` | 86,400 | 36, names like `Hour24` |
| `MinuteSpaced` | 1,440 | 35 (no `Second`), `Time Key` as HHMM |
| `MinutePascalCase` | 1,440 | 35 (no `Second`), `TimeKey` as HHMM |

```dax
RETURN
    MinutePascalCase
```

To leave columns out, delete their lines from the list you return; columns you do not return are not calculated.

In the model, sort each label column by its key, e.g. `Period of Day Name` by `Period of Day Name Sort` and `Bin 15m Label` by `Bin 15m Key`.

## User-defined functions

`TimeTable.udf.dax` defines one function per grain and naming style, with no parameters. It needs a Power BI version with DAX user-defined functions (a preview feature at first: turn it on under **File > Options and settings > Options > Preview features** if your version lists it).

| Function | Rows | Columns |
|---|---|---|
| `TimeTable.SecondSpaced ( )` | 86,400 | 36, names like `Hour 24` |
| `TimeTable.SecondPascalCase ( )` | 86,400 | 36, names like `Hour24` |
| `TimeTable.MinuteSpaced ( )` | 1,440 | 35 (no `Second`), `Time Key` as HHMM |
| `TimeTable.MinutePascalCase ( )` | 1,440 | 35 (no `Second`), `TimeKey` as HHMM |

`TimeTable.AllSeconds ( )` and `TimeTable.HHMM ( MinuteOfDay )` are helpers the four use.

`TimeTable.udf.dax` is generated from `TimeTable.dax` by `tools/dax_udf/build_udf.py`: make changes in `TimeTable.dax` and rerun the script. `date/tests/test_dax_udf_sync.py` fails, also in CI, when the two disagree.

1. Open **DAX query view**, paste the whole file and run it: the `EVALUATE` at the end previews a table.
2. Click **Update model with changes** to save the functions in the model.
3. **Modeling > New table**, e.g. `Time = TimeTable.MinuteSpaced ( )`, then set the `Time` column's data type to **Time**.

## Columns

The columns, their names in both styles, and their meaning are those of `usp_TimeTable`: see the [SQL Server column reference](../sql-server/USAGE.md#column-reference). The 15- and 30-minute period names are the same `Description` placeholders as in `usp_TimeTable`; edit them in the file to suit.

## Tests

`time/tests/test_time_dax.py` evaluates the file with the Analysis Services engine inside Power BI Desktop, through `tools/dax_runner`, and compares each result with `usp_TimeTable` on a SQL Server from `PARITY_CONN` (as `date/tests/test_parity.py`). To run it:

1. Open Power BI Desktop with a report that has at least one table (the engine only answers queries in such a model; the tests change nothing in it)
2. `pytest -q time/tests/test_time_dax.py`

Without a reachable SQL Server the comparison skips (or fails when `PARITY_REQUIRED=1`); the checks between the four results still run. Set `DAX_CONNECTION` to use another engine, and `PBI_DESKTOP_BIN` if Power BI Desktop is not in the default folder.
