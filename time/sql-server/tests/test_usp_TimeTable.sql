/*
=====================================================================
    test_usp_TimeTable.sql
    Regression tests for dbo.usp_TimeTable.

    HOW TO RUN
        Needs SQL Server 2016 SP1 or later, like the procedure (so no
        STRING_AGG or CONCAT_WS here).
        1. Deploy ..\usp_TimeTable.sql first.
        2. Run this file in SSMS or:  sqlcmd -b -i test_usp_TimeTable.sql
           (-b makes sqlcmd return a non-zero exit code on failure, so CI
            fails the build.)

    OUTPUT
        On success: prints 'ALL TESTS PASSED'.
        On failure: returns a result set of the failed assertions and THROWs.

    SECTIONS
        A  Second grain: shape, keys, golden rows, primary key, column order
        B  Minute grain: shape, no Second column, golden row, invariants
        C  Spaced names without labels: column names/order, primary key
        V  Validation: @Grain and @OutputTable are rejected when invalid
        G  Output robustness: caller #TimeTable, long names, atomic replace
=====================================================================
*/
SET NOCOUNT ON;

IF OBJECT_ID('tempdb..#Fail') IS NOT NULL DROP TABLE #Fail;
CREATE TABLE #Fail (TestName nvarchar(200), Detail nvarchar(400));

-- Start clean even if a previous run aborted before its own cleanup. This
-- runs as its own batch (GO): the rest of the file is one batch compiled up
-- front, so a stale table with a different column set would otherwise fail
-- compilation before anything runs.
IF OBJECT_ID('dbo.DimTime_Test')   IS NOT NULL DROP TABLE dbo.DimTime_Test;
IF OBJECT_ID('dbo.DimTime_Min')    IS NOT NULL DROP TABLE dbo.DimTime_Min;
IF OBJECT_ID('dbo.DimTime_Spaced') IS NOT NULL DROP TABLE dbo.DimTime_Spaced;
IF OBJECT_ID('dbo.DimTime_Victim') IS NOT NULL DROP TABLE dbo.DimTime_Victim;
IF OBJECT_ID('dbo.DimTime_Pad')    IS NOT NULL DROP TABLE dbo.DimTime_Pad;
IF OBJECT_ID('dbo.DimTime_Tx')     IS NOT NULL DROP TABLE dbo.DimTime_Tx;
IF OBJECT_ID('dbo.PK_DimTime_Tx_TimeKey') IS NOT NULL DROP TABLE dbo.PK_DimTime_Tx_TimeKey;
IF OBJECT_ID('tempdb..#TimeTable') IS NOT NULL DROP TABLE #TimeTable;
GO
SET NOCOUNT ON;

/*  Each assertion INSERTs a row into #Fail ONLY when it fails, so a clean run
    leaves #Fail empty.                                                       */

DECLARE @expected nvarchar(max), @actual nvarchar(max);
DECLARE @obj sysname, @colId int, @colName sysname;  -- column-list builder

---------------------------------------------------------------------
-- A: second grain, PascalCase, labels included
---------------------------------------------------------------------
EXEC dbo.usp_TimeTable @Grain = 'Second', @ColumnNamingStyle = 'PascalCase',
    @OutputTable = 'dbo.DimTime_Test';

-- A.I1  One row per second, unique keys, full range.
INSERT INTO #Fail
SELECT 'A.I1: 86,400 unique seconds 00:00:00..23:59:59',
       CONCAT('rows=', COUNT(*), ' keys=', COUNT(DISTINCT TimeKey),
              ' min=', MIN([Time]), ' max=', MAX([Time]))
FROM dbo.DimTime_Test
HAVING COUNT(*) <> 86400 OR COUNT(DISTINCT TimeKey) <> 86400
    OR MIN([Time]) <> '00:00:00' OR MAX([Time]) <> '23:59:59';

-- A.I2  Keys and parts agree with the time on every row.
INSERT INTO #Fail
SELECT 'A.I2: keys and parts derive from Time',
       CONCAT(COUNT(*), ' rows, e.g. ', MIN(CONVERT(char(8), [Time])))
FROM dbo.DimTime_Test
WHERE Hour24 <> DATEPART(HOUR, [Time])
   OR Minute <> DATEPART(MINUTE, [Time])
   OR Second <> DATEPART(SECOND, [Time])
   OR TimeKey <> Hour24 * 10000 + Minute * 100 + Second
   OR TimeSeconds <> DATEDIFF(SECOND, '00:00:00', [Time])
   OR TimeOfDay <> CONVERT(char(8), [Time], 108)
   OR TimeText <> LEFT(TimeOfDay, 5)
   OR Bin15mKey <> (Hour24 * 60 + Minute) / 15
   OR Bin30mKey <> (Hour24 * 60 + Minute) / 30
   OR Bin1hKey <> Hour24
   OR Bin6hKey <> Hour24 / 6
   OR Bin12hKey <> Hour24 / 12
HAVING COUNT(*) > 0;

-- A.G1  Golden row 13:05:07.
IF NOT EXISTS (SELECT 1 FROM dbo.DimTime_Test WHERE TimeKey = 130507)
    INSERT INTO #Fail VALUES ('A.G1: golden row 13:05:07', 'row missing');
INSERT INTO #Fail
SELECT 'A.G1: golden row 13:05:07',
       g.Actual
FROM dbo.DimTime_Test
CROSS APPLY (SELECT CONCAT(
    Hour12, N'|', AmPm, N'|', Hour12Text, N'|', TimeText, N'|', TimeSeconds, N'|', TimeOfDay, N'|',
    Bin15mLabel, N'|', Bin30mLabel, N'|', Bin1hLabel, N'|', Bin6hLabel, N'|', Bin12hLabel, N'|', Bin12hName, N'|',
    PeriodOfDayName, N'|', PeriodOfDayNameSort, N'|',
    TwelveHourPeriodName, N'|', TwelveHourBin, N'|', TwelveHourBinSort, N'|',
    SixHourPeriodName, N'|', SixHourBin, N'|', SixHourBinSort, N'|',
    ThirtyMinutePeriodName, N'|', ThirtyMinuteBin, N'|', ThirtyMinuteBinSort, N'|',
    FifteenMinutePeriodName, N'|', FifteenMinuteBin, N'|', FifteenMinuteBinSort) AS Actual) g
WHERE TimeKey = 130507
  AND g.Actual
      <> N'1|PM|1 PM|13:05|47107|13:05:07|13:00-13:15|13:00-13:30|13:00-13:59|12:00-17:59|12:00-23:59|After Noon|'
       + N'Afternoon|4|After Noon|12-23|2|Meetings|12-17|3|Description|0-29|1|Description|0-14|1';

-- A.G2  Midnight is 12 AM; the last second of the day closes every bin.
INSERT INTO #Fail
SELECT 'A.G2: midnight and 23:59:59 edges',
       CONCAT(TimeKey, N'|', Hour12, N'|', Hour12Text, N'|', PeriodOfDayName, N'|', Bin15mLabel, N'|', Bin1hLabel, N'|', Bin12hLabel, N'|', SixHourPeriodName)
FROM dbo.DimTime_Test
WHERE (TimeKey = 0
       AND CONCAT(Hour12, N'|', Hour12Text, N'|', PeriodOfDayName, N'|', Bin15mLabel, N'|', Bin1hLabel, N'|', Bin12hLabel, N'|', SixHourPeriodName)
           <> N'12|12 AM|Midnight|00:00-00:15|00:00-00:59|00:00-11:59|Down Time')
   OR (TimeKey = 235959
       AND CONCAT(Hour12, N'|', Hour12Text, N'|', PeriodOfDayName, N'|', Bin15mLabel, N'|', Bin1hLabel, N'|', Bin12hLabel, N'|', SixHourPeriodName)
           <> N'11|11 PM|Night|23:45-24:00|23:00-23:59|12:00-23:59|Logout');

-- A.G3  Every hour maps to exactly one period of day, with the documented
--       boundaries (Morning covers 9-12).
-- '?' marks an hour with more than one (or no) period.
DECLARE @h int = 0, @piece nvarchar(10);
SET @actual = N'';
WHILE @h < 24
BEGIN
    SELECT @piece = CASE WHEN COUNT(DISTINCT PeriodOfDayNameSort) = 1
                         THEN CONVERT(nvarchar(10), MIN(PeriodOfDayNameSort)) ELSE N'?' END
    FROM dbo.DimTime_Test WHERE Hour24 = @h;
    SET @actual += CONCAT(CASE WHEN @h > 0 THEN N',' END, @h, N'=', @piece);
    SET @h += 1;
END;
IF @actual <> N'0=1,1=1,2=1,3=1,4=1,5=2,6=2,7=2,8=2,9=3,10=3,11=3,12=3,13=4,14=4,15=4,16=4,17=5,18=5,19=5,20=5,21=6,22=6,23=6'
    INSERT INTO #Fail VALUES ('A.G3: period of day boundaries', @actual);

-- A.K1  Clustered primary key on TimeKey, with the documented name.
IF NOT EXISTS (
    SELECT 1
    FROM sys.key_constraints kc
    JOIN sys.index_columns ic ON ic.object_id = kc.parent_object_id AND ic.index_id = kc.unique_index_id
    JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
    WHERE kc.parent_object_id = OBJECT_ID('dbo.DimTime_Test') AND kc.type = 'PK'
      AND kc.name = 'PK_DimTime_Test_TimeKey' AND c.name = 'TimeKey')
    INSERT INTO #Fail VALUES ('A.K1: primary key PK_DimTime_Test_TimeKey on TimeKey', 'missing');

-- A.C1  Column names and order (the Power Query version uses the same order).
SET @expected = N'Time,Hour24,Hour12,Minute,Second,AmPm,Hour12Text,TimeKey,TimeText,TimeSeconds,TimeOfDay,'
    + N'Bin15mKey,Bin30mKey,Bin1hKey,Bin6hKey,Bin12hKey,'
    + N'Bin15mLabel,Bin30mLabel,Bin1hLabel,Bin6hLabel,Bin12hLabel,Bin12hName,'
    + N'PeriodOfDayName,PeriodOfDayNameSort,TwelveHourPeriodName,TwelveHourBin,TwelveHourBinSort,'
    + N'SixHourPeriodName,SixHourBin,SixHourBinSort,ThirtyMinutePeriodName,ThirtyMinuteBin,ThirtyMinuteBinSort,'
    + N'FifteenMinutePeriodName,FifteenMinuteBin,FifteenMinuteBinSort';
SET @obj = N'dbo.DimTime_Test';
SELECT @actual = N'', @colId = 0;
WHILE 1 = 1
BEGIN
    SELECT TOP (1) @colId = column_id, @colName = name
    FROM sys.columns WHERE object_id = OBJECT_ID(@obj) AND column_id > @colId ORDER BY column_id;
    IF @@ROWCOUNT = 0 BREAK;
    SET @actual += CASE WHEN @actual = N'' THEN N'' ELSE N',' END + @colName;
END;
IF ISNULL(@actual, N'') <> @expected
    INSERT INTO #Fail VALUES ('A.C1: PascalCase column order (second grain)', LEFT(@actual, 400));

---------------------------------------------------------------------
-- B: minute grain (case-insensitive, trimmed)
---------------------------------------------------------------------
EXEC dbo.usp_TimeTable @Grain = ' minute ', @ColumnNamingStyle = 'PascalCase',
    @OutputTable = 'DimTime_Min';

INSERT INTO #Fail
SELECT 'B.I1: 1,440 unique minutes',
       CONCAT('rows=', COUNT(*), ' keys=', COUNT(DISTINCT TimeKey), ' max=', MAX(TimeKey))
FROM dbo.DimTime_Min
HAVING COUNT(*) <> 1440 OR COUNT(DISTINCT TimeKey) <> 1440 OR MAX(TimeKey) <> 2359;

IF COL_LENGTH('dbo.DimTime_Min', 'Second') IS NOT NULL
    INSERT INTO #Fail VALUES ('B.C1: no Second column at minute grain', 'Second column present');

SET @obj = N'dbo.DimTime_Min';
SELECT @actual = N'', @colId = 0;
WHILE 1 = 1
BEGIN
    SELECT TOP (1) @colId = column_id, @colName = name
    FROM sys.columns WHERE object_id = OBJECT_ID(@obj) AND column_id > @colId ORDER BY column_id;
    IF @@ROWCOUNT = 0 BREAK;
    SET @actual += CASE WHEN @actual = N'' THEN N'' ELSE N',' END + @colName;
END;
IF ISNULL(@actual, N'') <> REPLACE(@expected, N'Minute,Second,', N'Minute,')
    INSERT INTO #Fail VALUES ('B.C2: PascalCase column order (minute grain)', LEFT(@actual, 400));

INSERT INTO #Fail
SELECT 'B.I2: minute keys and parts derive from Time',
       CONCAT(COUNT(*), ' rows, e.g. ', MIN(CONVERT(char(8), [Time])))
FROM dbo.DimTime_Min
WHERE DATEPART(SECOND, [Time]) <> 0
   OR TimeKey <> Hour24 * 100 + Minute
   OR TimeSeconds <> Hour24 * 3600 + Minute * 60
   OR TimeOfDay <> CONVERT(char(8), [Time], 108)
HAVING COUNT(*) > 0;

IF NOT EXISTS (SELECT 1 FROM dbo.DimTime_Min WHERE TimeKey = 1305 AND TimeText = '13:05'
               AND TimeOfDay = '13:05:00' AND TimeSeconds = 47100 AND Bin15mKey = 52)
    INSERT INTO #Fail VALUES ('B.G1: golden row 13:05', 'missing or wrong');

IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID('dbo.DimTime_Min') AND type = 'PK')
    INSERT INTO #Fail VALUES ('B.K1: primary key on minute table', 'missing');

---------------------------------------------------------------------
-- C: spaced names (default), labels excluded, NULL grain = Second
---------------------------------------------------------------------
EXEC dbo.usp_TimeTable @Grain = NULL, @IncludeLabels = 0, @OutputTable = 'dbo.DimTime_Spaced';

SET @expected = N'Time,Hour 24,Hour 12,Minute,Second,AM PM,Hour 12 Text,Time Key,Time Text,Time Seconds,Time of Day,'
    + N'Bin 15m Key,Bin 30m Key,Bin 1h Key,Bin 6h Key,Bin 12h Key,'
    + N'Period of Day Name,Period of Day Name Sort,12 Hour Period Name,12 Hour Bin,12 Hour Bin Sort,'
    + N'6 Hour Period Name,6 Hour Bin,6 Hour Bin Sort,30 Minute Period Name,30 Minute Bin,30 Minute Bin Sort,'
    + N'15 Minute Period Name,15 Minute Bin,15 Minute Bin Sort';
SET @obj = N'dbo.DimTime_Spaced';
SELECT @actual = N'', @colId = 0;
WHILE 1 = 1
BEGIN
    SELECT TOP (1) @colId = column_id, @colName = name
    FROM sys.columns WHERE object_id = OBJECT_ID(@obj) AND column_id > @colId ORDER BY column_id;
    IF @@ROWCOUNT = 0 BREAK;
    SET @actual += CASE WHEN @actual = N'' THEN N'' ELSE N',' END + @colName;
END;
IF ISNULL(@actual, N'') <> @expected
    INSERT INTO #Fail VALUES ('C.C1: spaced column order without labels', LEFT(@actual, 400));

IF NOT EXISTS (
    SELECT 1
    FROM sys.key_constraints kc
    JOIN sys.index_columns ic ON ic.object_id = kc.parent_object_id AND ic.index_id = kc.unique_index_id
    JOIN sys.columns c ON c.object_id = ic.object_id AND c.column_id = ic.column_id
    WHERE kc.parent_object_id = OBJECT_ID('dbo.DimTime_Spaced') AND kc.type = 'PK' AND c.name = 'Time Key')
    INSERT INTO #Fail VALUES ('C.K1: primary key on [Time Key]', 'missing');

IF (SELECT SUM(p.rows) FROM sys.partitions p
    WHERE p.object_id = OBJECT_ID('dbo.DimTime_Spaced') AND p.index_id IN (0, 1)) <> 86400
    INSERT INTO #Fail VALUES ('C.I1: NULL @Grain defaults to Second', 'wrong row count');

---------------------------------------------------------------------
-- V: validation
---------------------------------------------------------------------
-- V1: an unknown grain is rejected (it used to fall back to Second silently).
DECLARE @raised bit, @err nvarchar(4000);
SELECT @raised = 0, @err = NULL;
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = 'Minutes', @OutputTable = 'dbo.DimTime_Victim';
END TRY BEGIN CATCH
    SELECT @raised = 1, @err = ERROR_MESSAGE();
END CATCH;
IF @raised = 0 OR @err NOT LIKE N'Invalid @Grain: Minutes%'
    INSERT INTO #Fail VALUES ('V1: invalid @Grain raises', ISNULL(@err, 'no error raised'));
IF OBJECT_ID('dbo.DimTime_Victim') IS NOT NULL
    INSERT INTO #Fail VALUES ('V1: invalid @Grain creates nothing', 'table created');

-- V1b: a long value is validated whole, not cut to a valid prefix first
--      (@Grain used to be nvarchar(10), so 'Second    typo' became 'Second').
SELECT @raised = 0, @err = NULL;
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = N'Second    typo', @OutputTable = 'dbo.DimTime_Victim';
END TRY BEGIN CATCH
    SELECT @raised = 1, @err = ERROR_MESSAGE();
END CATCH;
IF @raised = 0
    INSERT INTO #Fail VALUES ('V1b: long invalid @Grain raises', 'no error raised');
IF OBJECT_ID('dbo.DimTime_Victim') IS NOT NULL DROP TABLE dbo.DimTime_Victim;

-- V2: malformed output names are rejected before anything is dropped.
DECLARE @badNames TABLE (Name nvarchar(256));
INSERT @badNames VALUES (N'a..DimTime_Victim'), (N'.DimTime_Victim'), (N'DimTime_Victim.'), (N'a.b.c.d.e');
DECLARE @bad nvarchar(256) = N'';
WHILE 1 = 1
BEGIN
    SELECT TOP (1) @bad = Name FROM @badNames WHERE Name > @bad ORDER BY Name;
    IF @@ROWCOUNT = 0 BREAK;
    SET @raised = 0;
    BEGIN TRY
        EXEC dbo.usp_TimeTable @Grain = 'Minute', @OutputTable = @bad;
    END TRY BEGIN CATCH
        SET @raised = 1;
    END CATCH;
    IF @raised = 0
        INSERT INTO #Fail VALUES ('V2: malformed @OutputTable raises', @bad);
END;

-- V3: a database-qualified name is rejected and does NOT touch the same-named
--     table in the current database (the database part used to be ignored, so
--     'OtherDb.dbo.DimTime_Victim' dropped and replaced dbo.DimTime_Victim here).
IF OBJECT_ID('dbo.DimTime_Victim') IS NOT NULL DROP TABLE dbo.DimTime_Victim;
CREATE TABLE dbo.DimTime_Victim (Sentinel int); INSERT dbo.DimTime_Victim VALUES (42);
SELECT @raised = 0, @err = NULL;
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = 'Minute', @OutputTable = 'SomeOtherDb.dbo.DimTime_Victim';
END TRY BEGIN CATCH
    SELECT @raised = 1, @err = ERROR_MESSAGE();
END CATCH;
IF @raised = 0
    INSERT INTO #Fail VALUES ('V3: database-qualified @OutputTable raises', 'no error raised');
DECLARE @victim int = NULL;
IF COL_LENGTH('dbo.DimTime_Victim', 'Sentinel') IS NOT NULL
    EXEC sp_executesql N'SELECT @v = MAX(Sentinel) FROM dbo.DimTime_Victim', N'@v int OUTPUT', @victim OUTPUT;
IF ISNULL(@victim, -1) <> 42
    INSERT INTO #Fail VALUES ('V3: local table untouched by database-qualified name', 'table replaced');
IF OBJECT_ID('dbo.DimTime_Victim') IS NOT NULL DROP TABLE dbo.DimTime_Victim;

-- V4: surrounding spaces are ignored ('  dbo.DimTime_Pad  ' used to create a
--     separate table whose name kept the spaces).
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = 'Minute', @OutputTable = N'  dbo.DimTime_Pad  ';
END TRY BEGIN CATCH
    INSERT INTO #Fail VALUES ('V4: space-padded @OutputTable', 'error: ' + ERROR_MESSAGE());
END CATCH;
IF OBJECT_ID('dbo.DimTime_Pad') IS NULL
    INSERT INTO #Fail VALUES ('V4: space-padded @OutputTable creates dbo.DimTime_Pad', 'table missing');
IF EXISTS (SELECT 1 FROM sys.tables WHERE name LIKE N'% DimTime_Pad%' OR name LIKE N'%DimTime_Pad %'
           OR SCHEMA_NAME(schema_id) LIKE N' %')
    INSERT INTO #Fail VALUES ('V4: no table or schema name keeps the spaces', 'space-named object created');
IF OBJECT_ID('dbo.DimTime_Pad') IS NOT NULL DROP TABLE dbo.DimTime_Pad;

---------------------------------------------------------------------
-- G: robustness of the output step
---------------------------------------------------------------------
-- G1: a caller-owned #TimeTable is neither used nor dropped.
CREATE TABLE #TimeTable (CallerCol int); INSERT #TimeTable VALUES (7);
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = 'Minute', @ColumnNamingStyle = 'PascalCase', @OutputTable = 'dbo.DimTime_Min';
    IF (SELECT COUNT(*) FROM dbo.DimTime_Min) <> 1440
        INSERT INTO #Fail VALUES ('G1: runs with a caller-owned #TimeTable', 'wrong row count');
END TRY BEGIN CATCH
    INSERT INTO #Fail VALUES ('G1: runs with a caller-owned #TimeTable', 'error: ' + ERROR_MESSAGE());
END CATCH;
IF OBJECT_ID('tempdb..#TimeTable') IS NULL
    INSERT INTO #Fail VALUES ('G1: caller #TimeTable left intact', 'caller table dropped');
ELSE
BEGIN
    DECLARE @callerVal int;
    EXEC sp_executesql N'SELECT @v = MAX(CallerCol) FROM #TimeTable', N'@v int OUTPUT', @callerVal OUTPUT;
    IF ISNULL(@callerVal, -1) <> 7
        INSERT INTO #Fail VALUES ('G1: caller #TimeTable left intact', 'caller table changed');
    DROP TABLE #TimeTable;
END;

-- G2: long table names still get a primary key, and two long names sharing a
--     prefix get different constraint names.
DECLARE @longName  nvarchar(200) = N'dbo.' + REPLICATE(N'L', 124);
DECLARE @longName2 nvarchar(200) = N'dbo.' + REPLICATE(N'L', 123) + N'M';
IF OBJECT_ID(@longName)  IS NOT NULL EXEC (N'DROP TABLE ' + @longName);
IF OBJECT_ID(@longName2) IS NOT NULL EXEC (N'DROP TABLE ' + @longName2);
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = 'Minute', @OutputTable = @longName;
    EXEC dbo.usp_TimeTable @Grain = 'Minute', @OutputTable = @longName2;
END TRY BEGIN CATCH
    INSERT INTO #Fail VALUES ('G2: long @OutputTable names', 'error: ' + ERROR_MESSAGE());
END CATCH;
IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID(@longName) AND type = 'PK')
   OR NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE parent_object_id = OBJECT_ID(@longName2) AND type = 'PK')
    INSERT INTO #Fail VALUES ('G2: long @OutputTable names get a primary key', 'no PK created');
IF OBJECT_ID(@longName)  IS NOT NULL EXEC (N'DROP TABLE ' + @longName);
IF OBJECT_ID(@longName2) IS NOT NULL EXEC (N'DROP TABLE ' + @longName2);

-- G3: a failed rebuild leaves the existing table untouched. An object already
--     named like the PK constraint makes the final ALTER fail AFTER the old
--     table was dropped and the new one built; the transaction must undo both.
--     Run standalone, then nested in a caller transaction (savepoint).
IF OBJECT_ID('dbo.DimTime_Tx') IS NOT NULL DROP TABLE dbo.DimTime_Tx;
IF OBJECT_ID('dbo.PK_DimTime_Tx_TimeKey') IS NOT NULL DROP TABLE dbo.PK_DimTime_Tx_TimeKey;
CREATE TABLE dbo.DimTime_Tx (Sentinel int); INSERT dbo.DimTime_Tx VALUES (7);
CREATE TABLE dbo.PK_DimTime_Tx_TimeKey (Blocker int);

SET @raised = 0;
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = 'Minute', @OutputTable = 'dbo.DimTime_Tx';
END TRY BEGIN CATCH
    SET @raised = 1;
END CATCH;
IF @raised = 0
    INSERT INTO #Fail VALUES ('G3a: failed rebuild raises', 'no error raised');
IF @@TRANCOUNT <> 0
BEGIN
    INSERT INTO #Fail VALUES ('G3a: failed rebuild leaves no open transaction', CONCAT('@@TRANCOUNT=', @@TRANCOUNT));
    WHILE @@TRANCOUNT > 0 ROLLBACK;
END;
DECLARE @sentinel int = NULL;
IF COL_LENGTH('dbo.DimTime_Tx', 'Sentinel') IS NOT NULL
    EXEC sp_executesql N'SELECT @v = MAX(Sentinel) FROM dbo.DimTime_Tx', N'@v int OUTPUT', @sentinel OUTPUT;
IF ISNULL(@sentinel, -1) <> 7
    INSERT INTO #Fail VALUES ('G3a: failed rebuild keeps the old table', 'old table lost');

-- Reset so G3b starts from the same state even if G3a failed.
IF OBJECT_ID('dbo.DimTime_Tx') IS NOT NULL DROP TABLE dbo.DimTime_Tx;
CREATE TABLE dbo.DimTime_Tx (Sentinel int); INSERT dbo.DimTime_Tx VALUES (7);

-- Inside a caller's transaction the procedure must not commit or roll back the
-- caller's work (@@TRANCOUNT stays 1); the caller's rollback must restore the
-- old table. Results are held in variables and written to #Fail only after the
-- caller transaction is rolled back (#Fail rows inserted inside it would be undone).
DECLARE @g3bRaised bit = 0, @g3bTranCount int, @g3bXactState int, @sentinelInTran int = NULL;
BEGIN TRANSACTION;
BEGIN TRY
    EXEC dbo.usp_TimeTable @Grain = 'Minute', @OutputTable = 'dbo.DimTime_Tx';
END TRY BEGIN CATCH
    SET @g3bRaised = 1;
END CATCH;
SELECT @g3bTranCount = @@TRANCOUNT, @g3bXactState = XACT_STATE();
IF XACT_STATE() = 1 AND COL_LENGTH('dbo.DimTime_Tx', 'Sentinel') IS NOT NULL
    EXEC sp_executesql N'SELECT @v = MAX(Sentinel) FROM dbo.DimTime_Tx', N'@v int OUTPUT', @sentinelInTran OUTPUT;
WHILE @@TRANCOUNT > 0 ROLLBACK;
SET @sentinel = NULL;
IF COL_LENGTH('dbo.DimTime_Tx', 'Sentinel') IS NOT NULL
    EXEC sp_executesql N'SELECT @v = MAX(Sentinel) FROM dbo.DimTime_Tx', N'@v int OUTPUT', @sentinel OUTPUT;

IF @g3bRaised = 0
    INSERT INTO #Fail VALUES ('G3b: failed rebuild in caller tran raises', 'no error raised');
IF @g3bTranCount <> 1
    INSERT INTO #Fail VALUES ('G3b: caller transaction left open for the caller', CONCAT('@@TRANCOUNT=', @g3bTranCount));
IF @g3bXactState = 1 AND ISNULL(@sentinelInTran, -1) <> 7
    INSERT INTO #Fail VALUES ('G3b: savepoint rollback keeps the old table', 'old table lost inside caller tran');
IF ISNULL(@sentinel, -1) <> 7
    INSERT INTO #Fail VALUES ('G3b: old table intact after caller rollback', 'old table lost');

IF OBJECT_ID('dbo.DimTime_Tx') IS NOT NULL DROP TABLE dbo.DimTime_Tx;
IF OBJECT_ID('dbo.PK_DimTime_Tx_TimeKey') IS NOT NULL DROP TABLE dbo.PK_DimTime_Tx_TimeKey;

---------------------------------------------------------------------
-- Cleanup + report
---------------------------------------------------------------------
IF OBJECT_ID('dbo.DimTime_Test')   IS NOT NULL DROP TABLE dbo.DimTime_Test;
IF OBJECT_ID('dbo.DimTime_Min')    IS NOT NULL DROP TABLE dbo.DimTime_Min;
IF OBJECT_ID('dbo.DimTime_Spaced') IS NOT NULL DROP TABLE dbo.DimTime_Spaced;

DECLARE @failCount int = (SELECT COUNT(*) FROM #Fail);
IF @failCount > 0
BEGIN
    SELECT TestName, Detail FROM #Fail ORDER BY TestName;
    DECLARE @msg nvarchar(200) = CONCAT(@failCount, ' usp_TimeTable test(s) FAILED (see result set).');
    DROP TABLE #Fail;
    THROW 51000, @msg, 1;
END
ELSE
BEGIN
    DROP TABLE #Fail;
    PRINT 'ALL TESTS PASSED';
END
