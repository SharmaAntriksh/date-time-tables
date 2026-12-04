/*
=====================================================================
    test_usp_DateTable.sql
    Regression tests for dbo.usp_DateTable (weekly-fiscal boundary fix
    + hardening guards).

    HOW TO RUN
        1. Deploy ..\usp_DateTable.sql first.
        2. Run this file in SSMS or:  sqlcmd -b -i test_usp_DateTable.sql
           (-b makes sqlcmd return a non-zero exit code on failure, so CI
            fails the build.)

    OUTPUT
        On success: prints 'ALL TESTS PASSED'.
        On failure: returns a result set of the failed assertions and THROWs.

    DESIGN
        - GOLDEN checks (section A) pin the exact values that were verified
          against the Python reference implementation and a live server,
          including the leading/trailing partial fiscal periods that the
          original groupby/window logic clipped.
        - INVARIANT checks are config-agnostic identities of a 4-4-5 calendar
          (day-of-period in range, start+length-1=end, contiguity, valid
          period lengths). They catch a broad class of regressions on ANY
          configuration, which is why section B reuses them on a different
          quarter pattern and a span that includes 53-week fiscal years.
        - NEGATIVE checks (section V) assert the validation guards raise.
=====================================================================
*/
SET NOCOUNT ON;

IF OBJECT_ID('tempdb..#Fail') IS NOT NULL DROP TABLE #Fail;
CREATE TABLE #Fail (TestName nvarchar(200), Detail nvarchar(400));

-- Start clean even if a previous run aborted before its own cleanup. This
-- runs as its own batch (GO): the rest of the file is one batch compiled up
-- front, so a stale dbo.DimDate_Test with a different column set (e.g. spaced
-- names) would otherwise fail compilation before anything runs.
IF OBJECT_ID('dbo.DimDate_Test')   IS NOT NULL DROP TABLE dbo.DimDate_Test;
IF OBJECT_ID('dbo.DimDate_Test2')  IS NOT NULL DROP TABLE dbo.DimDate_Test2;
IF OBJECT_ID('dbo.DimDate_Victim') IS NOT NULL DROP TABLE dbo.DimDate_Victim;
IF OBJECT_ID('dbo.DimDate_Pad')    IS NOT NULL DROP TABLE dbo.DimDate_Pad;
IF OBJECT_ID('dbo.DimDate_Tx')     IS NOT NULL DROP TABLE dbo.DimDate_Tx;
IF OBJECT_ID('dbo.PK_DimDate_Tx_Date') IS NOT NULL DROP TABLE dbo.PK_DimDate_Tx_Date;
IF OBJECT_ID('tempdb..#DateTable') IS NOT NULL DROP TABLE #DateTable;
GO
SET NOCOUNT ON;

/*  Each assertion below INSERTs a row into #Fail ONLY when it fails, so a
    clean run leaves #Fail empty. Single-row golden checks filter to the probe
    date; whole-table invariants aggregate and use HAVING COUNT(*) > 0 to emit
    at most one summary row per invariant.                                    */

---------------------------------------------------------------------
-- CONFIG A: 445 / Last / Sunday weeks / FY=Jan, starting AND ending
--           mid-fiscal-month (the case the bug clipped).
---------------------------------------------------------------------
EXEC dbo.usp_DateTable
    @StartDate           = '2021-03-10',
    @EndDate             = '2024-12-31',
    @AsOfDate            = '2024-12-31',
    @FiscalStartMonth    = 1,
    @IncludeWeeklyFiscal = 1,
    @FirstDayOfWeek      = 0,
    @WeeklyType          = 'Last',
    @QuarterWeekType     = '445',
    @ColumnNamingStyle   = 'PascalCase',
    @OutputTable         = 'dbo.DimDate_Test';

-- Probe dates must exist (golden checks below filter on them, so a missing
-- row would otherwise pass silently).
INSERT INTO #Fail
SELECT 'A: probe dates present', CONCAT('found ', COUNT(*), ' of 6 expected')
FROM dbo.DimDate_Test
WHERE [Date] IN ('2021-03-10','2021-03-28','2024-12-28','2024-12-29','2024-12-31','2023-01-29')
HAVING COUNT(*) <> 6;

-- A.G1  Leading partial month/quarter are NOT clipped to the table start.
INSERT INTO #Fail
SELECT 'A.G1: leading partial period (2021-03-10)',
       CONCAT('SoM=', CONVERT(char(10),FWStartOfMonth,23),
              ' EoM=', CONVERT(char(10),FWEndOfMonth,23),
              ' DoM=', FWDayOfMonth,
              ' SoQ=', CONVERT(char(10),FWStartOfQuarter,23),
              ' DoQ=', FWDayOfQuarter,
              ' Lbl=', FWMonthLabel)
FROM dbo.DimDate_Test
WHERE [Date] = '2021-03-10'
  AND NOT ( FWStartOfMonth   = '2021-02-21'
        AND FWEndOfMonth     = '2021-03-27'
        AND FWDayOfMonth     = 18
        AND FWStartOfQuarter = '2020-12-27'
        AND FWDayOfQuarter   = 74
        AND FWMonthLabel     = 'FM Mar - 2021' );

-- A.G2  Month boundary flips cleanly: 2021-03-28 is day 1 of the next FM.
INSERT INTO #Fail
SELECT 'A.G2: month rolls over (2021-03-28)',
       CONCAT('SoM=', CONVERT(char(10),FWStartOfMonth,23), ' DoM=', FWDayOfMonth)
FROM dbo.DimDate_Test
WHERE [Date] = '2021-03-28'
  AND NOT (FWStartOfMonth = '2021-03-28' AND FWDayOfMonth = 1);

-- A.G3  Trailing partial month reports its TRUE end past @EndDate.
INSERT INTO #Fail
SELECT 'A.G3: trailing partial month (2024-12-29..31)',
       CONCAT('29:SoM=', CONVERT(char(10),MAX(CASE WHEN [Date]='2024-12-29' THEN FWStartOfMonth END),23),
              ' EoM=', CONVERT(char(10),MAX(CASE WHEN [Date]='2024-12-29' THEN FWEndOfMonth END),23),
              ' 31:DoM=', MAX(CASE WHEN [Date]='2024-12-31' THEN FWDayOfMonth END))
FROM dbo.DimDate_Test
WHERE [Date] IN ('2024-12-29','2024-12-31')
HAVING NOT ( MAX(CASE WHEN [Date]='2024-12-29' THEN FWDayOfMonth END) = 1
         AND MAX(CASE WHEN [Date]='2024-12-29' THEN FWStartOfMonth END) = '2024-12-29'
         AND MAX(CASE WHEN [Date]='2024-12-29' THEN FWEndOfMonth END) = '2025-01-25'
         AND MAX(CASE WHEN [Date]='2024-12-31' THEN FWDayOfMonth END) = 3 );

-- A.G4  Interior month is unchanged (golden 4-week month: Jan 2023).
INSERT INTO #Fail
SELECT 'A.G4: interior month (2023-01-28 / 29)',
       CONCAT('28:SoM=', CONVERT(char(10),MAX(CASE WHEN [Date]='2023-01-28' THEN FWStartOfMonth END),23),
              ' DoM=', MAX(CASE WHEN [Date]='2023-01-28' THEN FWDayOfMonth END),
              ' 29:DoM=', MAX(CASE WHEN [Date]='2023-01-29' THEN FWDayOfMonth END))
FROM dbo.DimDate_Test
WHERE [Date] IN ('2023-01-28','2023-01-29')
HAVING NOT ( MAX(CASE WHEN [Date]='2023-01-28' THEN FWStartOfMonth END) = '2023-01-01'
         AND MAX(CASE WHEN [Date]='2023-01-28' THEN FWEndOfMonth END) = '2023-01-28'
         AND MAX(CASE WHEN [Date]='2023-01-28' THEN FWDayOfMonth END) = 28
         AND MAX(CASE WHEN [Date]='2023-01-29' THEN FWDayOfMonth END) = 1 );

-- A.I1  Row count = day span.
INSERT INTO #Fail
SELECT 'A.I1: row count = DATEDIFF+1', CONCAT('rows=', COUNT(*))
FROM dbo.DimDate_Test
HAVING COUNT(*) <> DATEDIFF(DAY, '2021-03-10', '2024-12-31') + 1;

-- A.I2  No duplicate or missing days; range endpoints correct.
INSERT INTO #Fail
SELECT 'A.I2: dates unique and span exact', 'min/max/distinct mismatch'
FROM dbo.DimDate_Test
HAVING MIN([Date]) <> '2021-03-10'
    OR MAX([Date]) <> '2024-12-31'
    OR COUNT(DISTINCT [Date]) <> COUNT(*);

-- A.I3  Day-of-month within the real period length (core clipping guard).
INSERT INTO #Fail
SELECT 'A.I3: FWDayOfMonth in [1,FWMonthDays]',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE FWDayOfMonth NOT BETWEEN 1 AND FWMonthDays
HAVING COUNT(*) > 0;

-- A.I4  Day-of-quarter within the real period length.
INSERT INTO #Fail
SELECT 'A.I4: FWDayOfQuarter in [1,FWQuarterDays]',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE FWDayOfQuarter NOT BETWEEN 1 AND FWQuarterDays
HAVING COUNT(*) > 0;

-- A.I5  Boundaries self-consistent: end = start + length - 1.
INSERT INTO #Fail
SELECT 'A.I5: FWEndOfMonth = start + FWMonthDays - 1',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE DATEADD(DAY, FWMonthDays - 1, FWStartOfMonth) <> FWEndOfMonth
   OR DATEADD(DAY, FWQuarterDays - 1, FWStartOfQuarter) <> FWEndOfQuarter
HAVING COUNT(*) > 0;

-- A.I6  Start derives from the date and day-of-period.
INSERT INTO #Fail
SELECT 'A.I6: FWStartOfMonth = Date - (FWDayOfMonth-1)',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE DATEADD(DAY, -(FWDayOfMonth - 1), [Date]) <> FWStartOfMonth
   OR DATEADD(DAY, -(FWDayOfQuarter - 1), [Date]) <> FWStartOfQuarter
HAVING COUNT(*) > 0;

-- A.I7  Day-of-month = 1 exactly when the row is the month's start.
INSERT INTO #Fail
SELECT 'A.I7: FWDayOfMonth=1 iff Date=FWStartOfMonth', CONCAT(COUNT(*), ' mismatch')
FROM dbo.DimDate_Test
WHERE CASE WHEN [Date] = FWStartOfMonth THEN 1 ELSE 0 END
   <> CASE WHEN FWDayOfMonth = 1 THEN 1 ELSE 0 END
HAVING COUNT(*) > 0;

-- A.I8  Day-of-month increments by 1 between consecutive days of the same month.
INSERT INTO #Fail
SELECT 'A.I8: FWDayOfMonth contiguous within month',
       CONCAT(COUNT(*), ' break(s), first=', CONVERT(char(10),MIN(b.[Date]),23))
FROM dbo.DimDate_Test a
JOIN dbo.DimDate_Test b ON b.[Date] = DATEADD(DAY, 1, a.[Date])
WHERE b.FWMonthIndex = a.FWMonthIndex AND b.FWDayOfMonth <> a.FWDayOfMonth + 1
HAVING COUNT(*) > 0;

-- A.I9  Valid 4-4-5 period lengths; the 53rd week only extends Q4.
INSERT INTO #Fail
SELECT 'A.I9: period lengths valid (28/35/42, 91/98, 364/371)',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE FWMonthDays % 7 <> 0 OR FWMonthDays NOT BETWEEN 28 AND 42
   OR FWQuarterDays NOT IN (91, 98)
   OR FWYearDays    NOT IN (364, 371)
   OR (FWQuarterDays = 98 AND FWQuarterNumber <> 4)
HAVING COUNT(*) > 0;

---------------------------------------------------------------------
-- CONFIG B: 544 / Last / Sunday weeks, long span including 53-week
--           years. Invariants only (no hand-typed values needed).
---------------------------------------------------------------------
EXEC dbo.usp_DateTable
    @StartDate           = '2010-06-15',
    @EndDate             = '2035-07-20',
    @AsOfDate            = '2025-01-01',
    @FiscalStartMonth    = 1,
    @IncludeWeeklyFiscal = 1,
    @FirstDayOfWeek      = 0,
    @WeeklyType          = 'Last',
    @QuarterWeekType     = '544',
    @ColumnNamingStyle   = 'PascalCase',
    @OutputTable         = 'dbo.DimDate_Test';

INSERT INTO #Fail
SELECT 'B.I3: FWDayOfMonth in [1,FWMonthDays]',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE FWDayOfMonth NOT BETWEEN 1 AND FWMonthDays HAVING COUNT(*) > 0;

INSERT INTO #Fail
SELECT 'B.I5: FWEndOfMonth/Quarter = start + length - 1',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE DATEADD(DAY, FWMonthDays - 1, FWStartOfMonth) <> FWEndOfMonth
   OR DATEADD(DAY, FWQuarterDays - 1, FWStartOfQuarter) <> FWEndOfQuarter
HAVING COUNT(*) > 0;

INSERT INTO #Fail
SELECT 'B.I8: FWDayOfMonth contiguous within month',
       CONCAT(COUNT(*), ' break(s), first=', CONVERT(char(10),MIN(b.[Date]),23))
FROM dbo.DimDate_Test a
JOIN dbo.DimDate_Test b ON b.[Date] = DATEADD(DAY, 1, a.[Date])
WHERE b.FWMonthIndex = a.FWMonthIndex AND b.FWDayOfMonth <> a.FWDayOfMonth + 1
HAVING COUNT(*) > 0;

INSERT INTO #Fail
SELECT 'B.I9: period lengths valid + 53rd week only in Q4',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE FWMonthDays % 7 <> 0 OR FWMonthDays NOT BETWEEN 28 AND 42
   OR FWQuarterDays NOT IN (91, 98)
   OR FWYearDays    NOT IN (364, 371)
   OR (FWQuarterDays = 98 AND FWQuarterNumber <> 4)
HAVING COUNT(*) > 0;

-- B.53  At least one 53-week fiscal year must appear in this 25-year span,
--       otherwise the long-year branch is never exercised by the suite.
INSERT INTO #Fail
SELECT 'B.53: span exercises a 53-week year', 'no FWYearDays=371 found'
FROM dbo.DimDate_Test
HAVING SUM(CASE WHEN FWYearDays = 371 THEN 1 ELSE 0 END) = 0;

---------------------------------------------------------------------
-- NEGATIVE: the validation guards must raise (each EXEC should error).
---------------------------------------------------------------------
-- Each guard must raise AND raise for the right reason: the CATCH asserts the
-- specific guard message, so a regression that removes a guard but errors
-- elsewhere does not pass silently.
BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-12-31', @EndDate='2025-01-01', @AsOfDate='2025-06-01';
    INSERT INTO #Fail VALUES ('V1: reversed range rejected', 'no error raised');
END TRY BEGIN CATCH
    IF ERROR_MESSAGE() NOT LIKE '%must be on or after%'
        INSERT INTO #Fail VALUES ('V1: reversed range rejected', 'wrong error: ' + ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='0001-01-01', @EndDate='9999-12-31', @AsOfDate='2025-06-01';
    INSERT INTO #Fail VALUES ('V2: over-capacity range rejected', 'no error raised');
END TRY BEGIN CATCH
    IF ERROR_MESSAGE() NOT LIKE '%capacity%'
        INSERT INTO #Fail VALUES ('V2: over-capacity range rejected', 'wrong error: ' + ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-12-31'; -- @AsOfDate omitted
    INSERT INTO #Fail VALUES ('V3: missing @AsOfDate rejected', 'no error raised');
END TRY BEGIN CATCH
    IF ERROR_MESSAGE() NOT LIKE '%required%'
        INSERT INTO #Fail VALUES ('V3: missing @AsOfDate rejected', 'wrong error: ' + ERROR_MESSAGE());
END CATCH;

BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-12-31', @AsOfDate='2025-06-01',
        @OutputTable='a.b.c.d.e';
    INSERT INTO #Fail VALUES ('V4: malformed @OutputTable rejected', 'no error raised');
END TRY BEGIN CATCH
    IF ERROR_MESSAGE() NOT LIKE '%Invalid @OutputTable%'
        INSERT INTO #Fail VALUES ('V4: malformed @OutputTable rejected', 'wrong error: ' + ERROR_MESSAGE());
END CATCH;

-- V5: an empty schema part ('.DimDate') must be rejected up front. Without the
-- pattern check it resolves to dbo.DimDate and the proc would drop/overwrite a
-- real table of that name, so this must raise 'Invalid @OutputTable name' and
-- must NOT create any table.
BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-12-31', @AsOfDate='2025-06-01',
        @OutputTable='.DimDate'; -- empty schema part
    INSERT INTO #Fail VALUES ('V5: empty-part @OutputTable rejected', 'no error raised');
END TRY BEGIN CATCH
    IF ERROR_MESSAGE() NOT LIKE '%Invalid @OutputTable%'
        INSERT INTO #Fail VALUES ('V5: empty-part @OutputTable rejected', 'wrong error: ' + ERROR_MESSAGE());
END CATCH;

-- V6: a database-qualified name must be rejected. It used to be accepted with
-- the database part ignored, so 'OtherDb.dbo.DimDate_Victim' dropped and
-- replaced dbo.DimDate_Victim in the CURRENT database.
IF OBJECT_ID('dbo.DimDate_Victim') IS NOT NULL DROP TABLE dbo.DimDate_Victim;
CREATE TABLE dbo.DimDate_Victim (Sentinel int); INSERT dbo.DimDate_Victim VALUES (42);
BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-01-03', @AsOfDate='2025-01-01',
        @OutputTable='SomeOtherDb.dbo.DimDate_Victim';
    INSERT INTO #Fail VALUES ('V6: database-qualified @OutputTable rejected', 'no error raised');
END TRY BEGIN CATCH
    IF ERROR_MESSAGE() NOT LIKE '%Invalid @OutputTable%'
        INSERT INTO #Fail VALUES ('V6: database-qualified @OutputTable rejected', 'wrong error: ' + ERROR_MESSAGE());
END CATCH;
IF COL_LENGTH('dbo.DimDate_Victim', 'Sentinel') IS NULL
    INSERT INTO #Fail VALUES ('V6: local same-named table untouched', 'dbo.DimDate_Victim was replaced');

-- V7: surrounding spaces are ignored. PARSENAME keeps them, so
-- '  dbo.DimDate_Pad  ' used to create a separate table named [DimDate_Pad  ].
BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-01-03', @AsOfDate='2025-01-01',
        @OutputTable=N'  dbo.DimDate_Pad  ';
END TRY BEGIN CATCH
    INSERT INTO #Fail VALUES ('V7: space-padded @OutputTable', 'error: ' + ERROR_MESSAGE());
END CATCH;
IF OBJECT_ID('dbo.DimDate_Pad') IS NULL
    INSERT INTO #Fail VALUES ('V7: space-padded @OutputTable creates dbo.DimDate_Pad', 'table missing');
IF EXISTS (SELECT 1 FROM sys.tables WHERE name LIKE N'% DimDate_Pad%' OR name LIKE N'%DimDate_Pad %')
    INSERT INTO #Fail VALUES ('V7: no table name keeps the spaces', 'space-named table created');
IF OBJECT_ID('dbo.DimDate_Pad') IS NOT NULL DROP TABLE dbo.DimDate_Pad;

---------------------------------------------------------------------
-- CONFIG C: dates before 1900-01-07. T-SQL % is negative for negative
--           dividends; weekday math must be normalized. The range also
--           crosses the FW week-index anchor (1900-12-30).
---------------------------------------------------------------------
EXEC dbo.usp_DateTable
    @StartDate           = '1899-12-20',
    @EndDate             = '1901-01-10',
    @AsOfDate            = '1900-06-01',
    @IncludeWeeklyFiscal = 1,
    @ColumnNamingStyle   = 'PascalCase',
    @OutputTable         = 'dbo.DimDate_Test';

-- C.I1  DayOfWeek agrees with the weekday name, and weekend/business flags
--       follow from it, on every row.
INSERT INTO #Fail
SELECT 'C.I1: DayOfWeek/IsWeekend/FWIsWorkingDay consistent with DayName',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE DayOfWeek <> (CHARINDEX(LEFT(DayName, 3), 'SunMonTueWedThuFriSat') - 1) / 3
   OR IsWeekend <> CASE WHEN LEFT(DayName, 3) IN ('Sat','Sun') THEN 1 ELSE 0 END
   OR IsBusinessDay = IsWeekend
   OR FWIsWorkingDay <> IsBusinessDay
HAVING COUNT(*) > 0;

-- C.I2  Week starts are on/before the date and on the right weekday.
INSERT INTO #Fail
SELECT 'C.I2: Calendar/ISO/FW week starts precede the date',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN([Date]),23))
FROM dbo.DimDate_Test
WHERE DATEDIFF(DAY, CalendarWeekStartDate, [Date]) <> DayOfWeek
   OR DATEDIFF(DAY, ISOWeekStartDate, [Date]) <> (DayOfWeek + 6) % 7
   OR DATEDIFF(DAY, FWStartOfWeek, [Date]) <> FWWeekDayNumber - 1
HAVING COUNT(*) > 0;

-- C.I3  FWWeekIndex steps by exactly 1 at each week start and is constant
--       within a week (truncating division broke this before 1900-12-30).
INSERT INTO #Fail
SELECT 'C.I3: FWWeekIndex contiguous',
       CONCAT(COUNT(*), ' break(s), first=', CONVERT(char(10),MIN(b.[Date]),23))
FROM dbo.DimDate_Test a
JOIN dbo.DimDate_Test b ON b.[Date] = DATEADD(DAY, 1, a.[Date])
WHERE b.FWWeekIndex - a.FWWeekIndex <> CASE WHEN b.FWWeekDayNumber = 1 THEN 1 ELSE 0 END
HAVING COUNT(*) > 0;

-- C.G1  Golden: Saturday 1899-12-30.
INSERT INTO #Fail
SELECT 'C.G1: 1899-12-30 is a Saturday weekend day',
       CONCAT('DoW=', DayOfWeek, ' Wknd=', IsWeekend, ' CalWk=', CONVERT(char(10),CalendarWeekStartDate,23),
              ' ISOWk=', CONVERT(char(10),ISOWeekStartDate,23))
FROM dbo.DimDate_Test
WHERE [Date] = '1899-12-30'
  AND NOT (DayOfWeek = 6 AND IsWeekend = 1
       AND CalendarWeekStartDate = '1899-12-24' AND ISOWeekStartDate = '1899-12-25');

---------------------------------------------------------------------
-- CONFIG D: FY starts in December, start-year labels. January rows sit in
--           Q1 of FW year (MinYear - 1), whose previous year (FW 2001, a
--           53-week year) must be in the boundary table.
---------------------------------------------------------------------
EXEC dbo.usp_DateTable
    @StartDate           = '2003-01-01',
    @EndDate             = '2003-12-31',
    @AsOfDate            = '2003-01-01',
    @FiscalStartMonth    = 12,
    @IncludeWeeklyFiscal = 1,
    @WeeklyType          = 'Last',
    @TypeStartFiscalYear = 0,
    @ColumnNamingStyle   = 'PascalCase',
    @OutputTable         = 'dbo.DimDate_Test';

INSERT INTO #Fail
SELECT 'D.G1: FWDatePreviousQuarter across a prior 53-week year (2003-01-01)',
       CONCAT('FWYear=', FWYearNumber, ' Q=', FWQuarterNumber,
              ' PrevQ=', CONVERT(char(10),FWDatePreviousQuarter,23))
FROM dbo.DimDate_Test
WHERE [Date] = '2003-01-01'
  AND NOT (FWYearNumber = 2002 AND FWQuarterNumber = 1 AND FWDatePreviousQuarter = '2002-09-25');

---------------------------------------------------------------------
-- CONFIG E: @AsOfDate years outside the table. FW month/quarter offsets
--           were NULL because the as-of FW year was not in the boundary
--           table. Compare against the as-of date's own FW indexes.
---------------------------------------------------------------------
EXEC dbo.usp_DateTable
    @StartDate='2026-12-04', @EndDate='2026-12-04', @AsOfDate='2026-12-04',
    @IncludeWeeklyFiscal=1, @ColumnNamingStyle='PascalCase', @OutputTable='dbo.DimDate_Test2';
EXEC dbo.usp_DateTable
    @StartDate='2015-01-01', @EndDate='2016-12-31', @AsOfDate='2026-12-04',
    @IncludeWeeklyFiscal=1, @ColumnNamingStyle='PascalCase', @OutputTable='dbo.DimDate_Test';

INSERT INTO #Fail
SELECT 'E.I1: FW offsets measured from an out-of-range @AsOfDate',
       CONCAT(COUNT(*), ' bad, first=', CONVERT(char(10),MIN(t.[Date]),23))
FROM dbo.DimDate_Test t
CROSS JOIN dbo.DimDate_Test2 a
WHERE t.FWMonthOffset   IS NULL OR t.FWMonthOffset   <> t.FWMonthIndex   - a.FWMonthIndex
   OR t.FWQuarterOffset IS NULL OR t.FWQuarterOffset <> t.FWQuarterIndex - a.FWQuarterIndex
   OR t.FWWeekOffset    IS NULL OR t.FWWeekOffset    <> t.FWWeekIndex    - a.FWWeekIndex
HAVING COUNT(*) > 0;

-- E.I2: an @AsOfDate whose FW year is past the supported range (FW 9998 for
--       9997-12-31 with a July start and end-year labels) has no FW month or
--       quarter: those offsets must be NULL, not measured from FW 9997's start.
EXEC dbo.usp_DateTable
    @StartDate='2024-01-01', @EndDate='2024-01-07', @AsOfDate='9997-12-31',
    @FiscalStartMonth=7, @IncludeWeeklyFiscal=1, @TypeStartFiscalYear=1,
    @ColumnNamingStyle='PascalCase', @OutputTable='dbo.DimDate_Test';
INSERT INTO #Fail
SELECT 'E.I2: FW month/quarter offsets NULL for an as-of past the FW range',
       CONCAT('non-NULL month offsets=', SUM(CASE WHEN FWMonthOffset IS NOT NULL THEN 1 ELSE 0 END),
              ' non-NULL quarter offsets=', SUM(CASE WHEN FWQuarterOffset IS NOT NULL THEN 1 ELSE 0 END),
              ' NULL week offsets=', SUM(CASE WHEN FWWeekOffset IS NULL THEN 1 ELSE 0 END))
FROM dbo.DimDate_Test
HAVING SUM(CASE WHEN FWMonthOffset   IS NOT NULL THEN 1 ELSE 0 END) > 0
    OR SUM(CASE WHEN FWQuarterOffset IS NOT NULL THEN 1 ELSE 0 END) > 0
    OR SUM(CASE WHEN FWWeekOffset    IS NULL     THEN 1 ELSE 0 END) > 0;

-- E.L1: names are English whatever the caller's session language (the
--       procedure sets us_english internally) and that language is restored.
--       The script's own language is saved and restored even if the EXEC fails.
DECLARE @savedLanguage sysname = @@LANGUAGE;
SET LANGUAGE German;
BEGIN TRY
    EXEC dbo.usp_DateTable
        @StartDate='2024-05-01', @EndDate='2024-05-07', @AsOfDate='2024-05-01',
        @IncludeWeeklyFiscal=1, @ColumnNamingStyle='PascalCase', @OutputTable='dbo.DimDate_Test';
    IF @@LANGUAGE <> N'Deutsch'
        INSERT INTO #Fail VALUES ('E.L1: caller session language restored', @@LANGUAGE);
END TRY
BEGIN CATCH
    INSERT INTO #Fail VALUES ('E.L1: runs under a German session', 'error: ' + ERROR_MESSAGE());
END CATCH;
SET LANGUAGE @savedLanguage;
INSERT INTO #Fail
SELECT 'E.L1: English names under a German session',
       CONCAT(MonthName, ' / ', DayName, ' / ', CalendarWeekDateRange, ' / ', FWWeekDayNameShort)
FROM dbo.DimDate_Test
WHERE [Date] = '2024-05-01'
  AND NOT (MonthName = 'May' AND DayName = 'Wednesday' AND MonthYear = 'May 2024'
           AND CalendarWeekDateRange = 'Apr 28 - May 04, 2024' AND FWWeekDayNameShort = 'Wed');

---------------------------------------------------------------------
-- CONFIG F: weekly fiscal over > 200 years (a recursive CTE capped at
--           MAXRECURSION 200 used to fail here with error 530).
---------------------------------------------------------------------
BEGIN TRY
    EXEC dbo.usp_DateTable
        @StartDate='1800-01-01', @EndDate='2049-12-31', @AsOfDate='2025-01-01',
        @IncludeWeeklyFiscal=1, @IncludeISO=0, @IncludeFiscal=0,
        @ColumnNamingStyle='PascalCase', @OutputTable='dbo.DimDate_Test';
    INSERT INTO #Fail
    SELECT 'F.I1: 250-year weekly fiscal table complete',
           CONCAT('rows=', COUNT(*), ' nullFW=', SUM(CASE WHEN FWYearNumber IS NULL THEN 1 ELSE 0 END))
    FROM dbo.DimDate_Test
    HAVING COUNT(*) <> DATEDIFF(DAY, '1800-01-01', '2049-12-31') + 1
        OR SUM(CASE WHEN FWYearNumber IS NULL THEN 1 ELSE 0 END) > 0;
END TRY BEGIN CATCH
    INSERT INTO #Fail VALUES ('F.I1: 250-year weekly fiscal table complete', 'error: ' + ERROR_MESSAGE());
END CATCH;

---------------------------------------------------------------------
-- G: robustness of the output step.
---------------------------------------------------------------------
-- G1: a caller-owned #DateTable must not break the procedure (its statements
--     used to bind to the caller's table and fail with "Invalid column name").
CREATE TABLE #DateTable (CallerCol int); INSERT #DateTable VALUES (7);
BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-01-31', @AsOfDate='2025-01-15',
        @ColumnNamingStyle='PascalCase', @OutputTable='dbo.DimDate_Test2';
    IF (SELECT COUNT(*) FROM dbo.DimDate_Test2) <> 31
        INSERT INTO #Fail VALUES ('G1: runs with a caller-owned #DateTable', 'wrong row count');
END TRY BEGIN CATCH
    INSERT INTO #Fail VALUES ('G1: runs with a caller-owned #DateTable', 'error: ' + ERROR_MESSAGE());
END CATCH;
-- Read the caller table through dynamic SQL: if the procedure dropped it, a
-- static reference would fail to compile and abort the whole test batch.
IF OBJECT_ID('tempdb..#DateTable') IS NULL
    INSERT INTO #Fail VALUES ('G1: caller #DateTable left intact', 'caller table dropped');
ELSE
BEGIN
    DECLARE @callerVal int;
    EXEC sp_executesql N'SELECT @v = MAX(CallerCol) FROM #DateTable', N'@v int OUTPUT', @callerVal OUTPUT;
    IF ISNULL(@callerVal, -1) <> 7
        INSERT INTO #Fail VALUES ('G1: caller #DateTable left intact', 'caller table changed');
    DROP TABLE #DateTable;
END;

-- G2: long table names still get their primary key (the generated constraint
--     name used to overflow 128 characters, so QUOTENAME returned NULL and the
--     ALTER TABLE silently did nothing). A second long name sharing the same
--     first 120 characters must get a different constraint name, not collide.
DECLARE @longName  nvarchar(200) = N'dbo.' + REPLICATE(N'L', 124);
DECLARE @longName2 nvarchar(200) = N'dbo.' + REPLICATE(N'L', 123) + N'M';
IF OBJECT_ID(@longName)  IS NOT NULL EXEC (N'DROP TABLE ' + @longName);
IF OBJECT_ID(@longName2) IS NOT NULL EXEC (N'DROP TABLE ' + @longName2);
EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-01-03', @AsOfDate='2025-01-01',
    @OutputTable=@longName;
IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID(@longName) AND type = 'PK')
    INSERT INTO #Fail VALUES ('G2: long @OutputTable name gets a primary key', 'no PK created');
BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-01-03', @AsOfDate='2025-01-01',
        @OutputTable=@longName2;
    IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID(@longName2) AND type = 'PK')
        INSERT INTO #Fail VALUES ('G2: second long name with same prefix gets its own PK', 'no PK created');
END TRY
BEGIN CATCH
    INSERT INTO #Fail VALUES ('G2: second long name with same prefix gets its own PK', 'error: ' + ERROR_MESSAGE());
END CATCH;
IF OBJECT_ID(@longName)  IS NOT NULL EXEC (N'DROP TABLE ' + @longName);
IF OBJECT_ID(@longName2) IS NOT NULL EXEC (N'DROP TABLE ' + @longName2);

-- G3: a failed rebuild must leave the existing table untouched. An object
--     already named like the PK constraint makes the final ALTER fail AFTER the
--     old table was dropped and the new one built; the transaction must undo
--     both. Run standalone, then nested in a caller transaction (savepoint).
IF OBJECT_ID('dbo.DimDate_Tx') IS NOT NULL DROP TABLE dbo.DimDate_Tx;
IF OBJECT_ID('dbo.PK_DimDate_Tx_Date') IS NOT NULL DROP TABLE dbo.PK_DimDate_Tx_Date;
CREATE TABLE dbo.DimDate_Tx (Sentinel int); INSERT dbo.DimDate_Tx VALUES (7);
CREATE TABLE dbo.PK_DimDate_Tx_Date (Blocker int);

BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-01-03', @AsOfDate='2025-01-01',
        @OutputTable='dbo.DimDate_Tx';
    INSERT INTO #Fail VALUES ('G3a: failed rebuild raises', 'no error raised');
END TRY BEGIN CATCH
END CATCH;
IF @@TRANCOUNT <> 0
BEGIN
    INSERT INTO #Fail VALUES ('G3a: failed rebuild leaves no open transaction', CONCAT('@@TRANCOUNT=', @@TRANCOUNT));
    WHILE @@TRANCOUNT > 0 ROLLBACK;
END;
-- Read Sentinel through dynamic SQL: if the old table was replaced, a static
-- reference to the missing column would fail to compile and abort the batch.
DECLARE @sentinel int = NULL;
IF COL_LENGTH('dbo.DimDate_Tx', 'Sentinel') IS NOT NULL
    EXEC sp_executesql N'SELECT @v = MAX(Sentinel) FROM dbo.DimDate_Tx', N'@v int OUTPUT', @sentinel OUTPUT;
IF ISNULL(@sentinel, -1) <> 7
    INSERT INTO #Fail VALUES ('G3a: failed rebuild keeps the old table', 'old table lost');

-- Reset the sentinel table so G3b starts from the same state even if G3a failed.
IF OBJECT_ID('dbo.DimDate_Tx') IS NOT NULL DROP TABLE dbo.DimDate_Tx;
CREATE TABLE dbo.DimDate_Tx (Sentinel int); INSERT dbo.DimDate_Tx VALUES (7);

-- Inside a caller's transaction the procedure must not commit or roll back the
-- caller's work (@@TRANCOUNT stays 1). If the error left the transaction
-- committable, the procedure rolls back to its savepoint and the old table is
-- still there inside the transaction; if the error doomed it (XACT_STATE = -1,
-- as this DDL failure does), only the caller can roll back, and that rollback
-- must restore the old table.
-- Results are held in variables and written to #Fail only after the caller
-- transaction is rolled back: #Fail rows inserted inside it would be undone.
DECLARE @g3bRaised bit = 0, @g3bTranCount int, @g3bXactState int;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.usp_DateTable @StartDate='2025-01-01', @EndDate='2025-01-03', @AsOfDate='2025-01-01',
        @OutputTable='dbo.DimDate_Tx';
END TRY BEGIN CATCH
    SET @g3bRaised = 1;
END CATCH;
SELECT @g3bTranCount = @@TRANCOUNT, @g3bXactState = XACT_STATE();
DECLARE @sentinelInTran int = NULL;
IF XACT_STATE() = 1 AND COL_LENGTH('dbo.DimDate_Tx', 'Sentinel') IS NOT NULL
    EXEC sp_executesql N'SELECT @v = MAX(Sentinel) FROM dbo.DimDate_Tx', N'@v int OUTPUT', @sentinelInTran OUTPUT;
WHILE @@TRANCOUNT > 0 ROLLBACK;
SET @sentinel = NULL;
IF COL_LENGTH('dbo.DimDate_Tx', 'Sentinel') IS NOT NULL
    EXEC sp_executesql N'SELECT @v = MAX(Sentinel) FROM dbo.DimDate_Tx', N'@v int OUTPUT', @sentinel OUTPUT;

IF @g3bRaised = 0
    INSERT INTO #Fail VALUES ('G3b: failed rebuild in caller tran raises', 'no error raised');
IF @g3bTranCount <> 1
    INSERT INTO #Fail VALUES ('G3b: caller transaction left open for the caller',
                              CONCAT('@@TRANCOUNT=', @g3bTranCount));
IF @g3bXactState = 1 AND ISNULL(@sentinelInTran, -1) <> 7
    INSERT INTO #Fail VALUES ('G3b: savepoint rollback keeps the old table', 'old table lost inside caller tran');
IF ISNULL(@sentinel, -1) <> 7
    INSERT INTO #Fail VALUES ('G3b: old table intact after caller rollback', 'old table lost');

IF OBJECT_ID('dbo.DimDate_Tx') IS NOT NULL DROP TABLE dbo.DimDate_Tx;
IF OBJECT_ID('dbo.PK_DimDate_Tx_Date') IS NOT NULL DROP TABLE dbo.PK_DimDate_Tx_Date;

---------------------------------------------------------------------
-- Cleanup + report
---------------------------------------------------------------------
IF OBJECT_ID('dbo.DimDate_Test') IS NOT NULL DROP TABLE dbo.DimDate_Test;
IF OBJECT_ID('dbo.DimDate_Test2') IS NOT NULL DROP TABLE dbo.DimDate_Test2;
IF OBJECT_ID('dbo.DimDate_Victim') IS NOT NULL DROP TABLE dbo.DimDate_Victim;

DECLARE @failCount int = (SELECT COUNT(*) FROM #Fail);
IF @failCount > 0
BEGIN
    SELECT TestName, Detail FROM #Fail ORDER BY TestName;
    DECLARE @msg nvarchar(200) = CONCAT(@failCount, ' usp_DateTable test(s) FAILED (see result set).');
    DROP TABLE #Fail;
    THROW 51000, @msg, 1;
END
ELSE
BEGIN
    DROP TABLE #Fail;
    PRINT 'ALL TESTS PASSED';
END
