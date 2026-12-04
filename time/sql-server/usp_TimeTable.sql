/*
    usp_TimeTable
    Generates a complete time dimension table at second or minute grain.

    T-SQL equivalent of the Power Query time.pq table.

    Parameters:
        @Grain              nvarchar(50) - 'Second' (86,400 rows) or 'Minute' (1,440 rows);
                                           any other value is rejected (NULL = 'Second')
        @IncludeLabels      bit          - 1 (default) to include bin label columns
        @ColumnNamingStyle  nvarchar(50) - 'Spaced' (default) or 'PascalCase'
        @OutputTable        nvarchar(256)- NULL (default) returns result set;
                                           if set, creates a persistent table (e.g. 'dbo.TimeTable')
                                           with a primary key on TimeKey. Drops and recreates
                                           it if it already exists (in one transaction).
                                           Use 'Table' or 'Schema.Table'; database-qualified
                                           names are rejected.

    Usage:
        -- Return as result set (second grain):
        EXEC dbo.usp_TimeTable;

        -- Minute grain:
        EXEC dbo.usp_TimeTable @Grain = 'Minute';

        -- Persist to a table:
        EXEC dbo.usp_TimeTable
            @Grain       = 'Second',
            @OutputTable = 'dbo.DimTime';
*/
CREATE OR ALTER PROCEDURE dbo.usp_TimeTable
    -- Wide enough that a mistyped value reaches validation whole instead of
    -- being silently cut to a valid prefix ('Second    typo' -> 'Second').
    @Grain              nvarchar(50)  = N'Second',
    @IncludeLabels      bit           = 1,
    @ColumnNamingStyle  nvarchar(50)  = N'Spaced',
    @OutputTable        nvarchar(256) = NULL,
    @Help               bit           = 0
AS
BEGIN
    SET NOCOUNT ON;

    ---------------------------------------------------------------------------
    -- Help
    ---------------------------------------------------------------------------
    IF @Help = 1
    BEGIN
        PRINT '
usp_TimeTable - Generates a complete time dimension table.

USAGE:
    -- Return as result set (second grain, 86,400 rows):
    EXEC dbo.usp_TimeTable;

    -- Minute grain (1,440 rows):
    EXEC dbo.usp_TimeTable @Grain = ''Minute'';

    -- Without bin labels:
    EXEC dbo.usp_TimeTable @IncludeLabels = 0;

    -- PascalCase column names:
    EXEC dbo.usp_TimeTable @ColumnNamingStyle = ''PascalCase'';

    -- Persist to a table:
    EXEC dbo.usp_TimeTable
        @Grain       = ''Second'',
        @OutputTable = ''dbo.DimTime'';

PARAMETERS:
    @Grain              nvarchar = Second   ''Second'' (86,400 rows) or ''Minute'' (1,440 rows)
    @IncludeLabels      bit = 1             1 to include bin label columns
    @ColumnNamingStyle  nvarchar = Spaced   ''Spaced'' or ''PascalCase''
    @OutputTable        nvarchar = NULL     NULL returns result set; set to create
                                            a persistent table (e.g. ''dbo.DimTime'')
                                            with a primary key on TimeKey. Drops and
                                            recreates it if it exists (in one transaction).
                                            Use ''Table'' or ''Schema.Table'' (no database part).
    @Help               bit = 0             1 to show this help text
';
        RETURN;
    END;

    ---------------------------------------------------------------------------
    -- Parameter validation and normalization
    ---------------------------------------------------------------------------
    -- @Grain: 'Second' or 'Minute' (case-insensitive; NULL = the default
    -- 'Second'). Anything else is rejected rather than silently treated as one
    -- of them (a typo such as 'Minutes' used to return 86,400 second rows).
    DECLARE @NormGrain nvarchar(50) = UPPER(LTRIM(RTRIM(ISNULL(@Grain, N'Second'))));
    IF @NormGrain NOT IN (N'SECOND', N'MINUTE')
    BEGIN
        RAISERROR(N'Invalid @Grain: %s. Use ''Second'' or ''Minute''.', 16, 1, @Grain);
        RETURN;
    END;
    DECLARE @IsSecond bit = CASE WHEN @NormGrain = N'MINUTE' THEN 0 ELSE 1 END;

    -- Validate @OutputTable up front (same rules as usp_DateTable). Reject > 4
    -- parts (PARSENAME returns NULL) or an empty part ('.Tbl', 'Tbl.', 'a..b'):
    -- PARSENAME returns NULL for an empty part and the schema would default to
    -- dbo, silently replacing dbo.<name>.
    -- Leading/trailing spaces are dropped first: PARSENAME keeps them, so
    -- ' DimTime' would otherwise create a separate table named [ DimTime].
    SET @OutputTable = LTRIM(RTRIM(@OutputTable));
    IF @OutputTable IS NOT NULL
        AND (PARSENAME(@OutputTable, 1) IS NULL
            OR @OutputTable LIKE N'.%'
            OR @OutputTable LIKE N'%.'
            OR @OutputTable LIKE N'%..%')
    BEGIN
        RAISERROR(N'Invalid @OutputTable name: %s', 16, 1, @OutputTable);
        RETURN;
    END;

    -- Only 'Table' or 'Schema.Table' are supported. A database or server part
    -- ('Db.dbo.Tbl') would otherwise be ignored and the same-named table in the
    -- CURRENT database dropped and replaced, so reject it rather than guess.
    IF PARSENAME(@OutputTable, 3) IS NOT NULL
    BEGIN
        RAISERROR(N'Invalid @OutputTable name: %s. Use ''Table'' or ''Schema.Table'' and run the procedure in the target database.', 16, 1, @OutputTable);
        RETURN;
    END;

    DECLARE @RowCount int = CASE WHEN @IsSecond = 1 THEN 86400 ELSE 1440 END;
    DECLARE @rowCountMsg nvarchar(10);
    DECLARE @OwnTran bit = NULL;

    BEGIN TRY

    ---------------------------------------------------------------------------
    -- Build time spine (procedure-specific temp table name, so a caller's own
    -- #TimeTable is neither used nor dropped)
    ---------------------------------------------------------------------------
    CREATE TABLE #usp_TimeTable_Rows (
        [Time]                  time(0)      NOT NULL,
        [Hour24]                int          NOT NULL,
        [Hour12]                int          NOT NULL,
        [Minute]                int          NOT NULL,
        [Second]                int          NULL,
        [AmPm]                  nvarchar(2)  NOT NULL,
        [Hour12Text]            nvarchar(5)  NOT NULL,
        [TimeKey]               int          NOT NULL,
        [TimeText]              nvarchar(5)  NOT NULL,
        [TimeSeconds]           int          NOT NULL,
        [TimeOfDay]             nvarchar(8)  NOT NULL,
        -- Bin keys (always present)
        [Bin15mKey]             int          NOT NULL,
        [Bin30mKey]             int          NOT NULL,
        [Bin1hKey]              int          NOT NULL,
        [Bin6hKey]              int          NOT NULL,
        [Bin12hKey]             int          NOT NULL,
        -- Bin labels (NULL when @IncludeLabels = 0)
        [Bin15mLabel]           nvarchar(11) NULL,
        [Bin30mLabel]           nvarchar(11) NULL,
        [Bin1hLabel]            nvarchar(11) NULL,
        [Bin6hLabel]            nvarchar(11) NULL,
        [Bin12hLabel]           nvarchar(11) NULL,
        [Bin12hName]            nvarchar(12) NULL,
        -- Period of Day
        [PeriodOfDayName]       nvarchar(15) NOT NULL,
        [PeriodOfDayNameSort]   int          NOT NULL,
        -- 12-hour period
        [TwelveHourPeriodName]  nvarchar(12) NOT NULL,
        [TwelveHourBin]         nvarchar(5)  NOT NULL,
        [TwelveHourBinSort]     int          NOT NULL,
        -- 6-hour period
        [SixHourPeriodName]     nvarchar(10) NOT NULL,
        [SixHourBin]            nvarchar(5)  NOT NULL,
        [SixHourBinSort]        int          NOT NULL,
        -- 30-minute period
        [ThirtyMinutePeriodName]  nvarchar(15) NOT NULL,
        [ThirtyMinuteBin]         nvarchar(5)  NOT NULL,
        [ThirtyMinuteBinSort]     int          NOT NULL,
        -- 15-minute period
        [FifteenMinutePeriodName] nvarchar(15) NOT NULL,
        [FifteenMinuteBin]        nvarchar(5)  NOT NULL,
        [FifteenMinuteBinSort]    int          NOT NULL
    );

    ---------------------------------------------------------------------------
    -- Period lookup tables
    ---------------------------------------------------------------------------
    -- Period of Day (6 segments)
    DECLARE @PeriodOfDay TABLE (
        HourMin int, HourMax int, PeriodName nvarchar(15), PeriodSort int
    );
    INSERT INTO @PeriodOfDay VALUES
        (0,  4,  N'Midnight',      1),
        (5,  8,  N'Early Morning', 2),
        (9,  12, N'Morning',       3),
        (13, 16, N'Afternoon',     4),
        (17, 20, N'Evening',       5),
        (21, 23, N'Night',         6);

    -- 12-hour period
    DECLARE @TwelveHour TABLE (
        HourMin int, HourMax int, PeriodName nvarchar(12), Bin nvarchar(5), BinSort int
    );
    INSERT INTO @TwelveHour VALUES
        (0,  11, N'Before Noon', N'0-11',  1),
        (12, 23, N'After Noon',  N'12-23', 2);

    -- 6-hour period
    DECLARE @SixHour TABLE (
        HourMin int, HourMax int, PeriodName nvarchar(10), Bin nvarchar(5), BinSort int
    );
    INSERT INTO @SixHour VALUES
        (0,  5,  N'Down Time', N'0-5',   1),
        (6,  11, N'Login',     N'6-11',  2),
        (12, 17, N'Meetings',  N'12-17', 3),
        (18, 23, N'Logout',    N'18-23', 4);

    -- 30-minute period
    DECLARE @ThirtyMin TABLE (
        MinMin int, MinMax int, PeriodName nvarchar(15), Bin nvarchar(5), BinSort int
    );
    INSERT INTO @ThirtyMin VALUES
        (0,  29, N'Description', N'0-29',  1),
        (30, 59, N'Description', N'30-59', 2);

    -- 15-minute period
    DECLARE @FifteenMin TABLE (
        MinMin int, MinMax int, PeriodName nvarchar(15), Bin nvarchar(5), BinSort int
    );
    INSERT INTO @FifteenMin VALUES
        (0,  14, N'Description', N'0-14',  1),
        (15, 29, N'Description', N'15-29', 2),
        (30, 44, N'Description', N'30-44', 3),
        (45, 59, N'Description', N'45-59', 4);

    ---------------------------------------------------------------------------
    -- Generate rows and insert
    ---------------------------------------------------------------------------
    ;WITH
    -- Number generator (100,000 rows; covers the fixed max of 86,400 seconds per day)
    E1(N) AS (SELECT 1 FROM (VALUES(1),(1),(1),(1),(1),(1),(1),(1),(1),(1)) v(n)),
    E2(N) AS (SELECT 1 FROM E1 a CROSS JOIN E1 b),
    E4(N) AS (SELECT 1 FROM E2 a CROSS JOIN E2 b),
    E5(N) AS (SELECT 1 FROM E4 a CROSS JOIN E1 b),
    Nums AS (
        SELECT TOP (@RowCount)
            ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n
        FROM E5
    ),
    Spine AS (
        SELECT
            n,
            n / CASE WHEN @IsSecond = 1 THEN 3600 ELSE 60 END AS h24,
            (n / CASE WHEN @IsSecond = 1 THEN 60 ELSE 1 END) % 60 AS m,
            CASE WHEN @IsSecond = 1 THEN n % 60 ELSE 0 END AS s
        FROM Nums
    ),
    Core AS (
        SELECT
            n,
            h24,
            m,
            s,
            -- Hour12: 1-12 (noon/midnight = 12)
            CASE WHEN h24 % 12 = 0 THEN 12 ELSE h24 % 12 END AS h12,
            CASE WHEN h24 < 12 THEN N'AM' ELSE N'PM' END AS ampm,
            -- MinuteOfDay for bin calculations
            h24 * 60 + m AS mod
        FROM Spine
    )
    INSERT INTO #usp_TimeTable_Rows (
        [Time], [Hour24], [Hour12], [Minute], [Second],
        [AmPm], [Hour12Text], [TimeKey],
        [TimeText], [TimeSeconds], [TimeOfDay],
        [Bin15mKey], [Bin30mKey], [Bin1hKey], [Bin6hKey], [Bin12hKey],
        [Bin15mLabel], [Bin30mLabel], [Bin1hLabel], [Bin6hLabel], [Bin12hLabel], [Bin12hName],
        [PeriodOfDayName], [PeriodOfDayNameSort],
        [TwelveHourPeriodName], [TwelveHourBin], [TwelveHourBinSort],
        [SixHourPeriodName], [SixHourBin], [SixHourBinSort],
        [ThirtyMinutePeriodName], [ThirtyMinuteBin], [ThirtyMinuteBinSort],
        [FifteenMinutePeriodName], [FifteenMinuteBin], [FifteenMinuteBinSort]
    )
    SELECT
        -- Time
        TIMEFROMPARTS(c.h24, c.m, c.s, 0, 0),
        c.h24,
        c.h12,
        c.m,
        CASE WHEN @IsSecond = 1 THEN c.s ELSE NULL END,
        c.ampm,
        CAST(c.h12 AS varchar(2)) + N' ' + c.ampm,
        CASE WHEN @IsSecond = 1
            THEN c.h24 * 10000 + c.m * 100 + c.s
            ELSE c.h24 * 100 + c.m END,
        -- TimeText: HH:MM
        RIGHT('0' + CAST(c.h24 AS varchar(2)), 2) + N':'
            + RIGHT('0' + CAST(c.m AS varchar(2)), 2),
        -- TimeSeconds
        c.h24 * 3600 + c.m * 60 + c.s,
        -- TimeOfDay: HH:MM:SS
        RIGHT('0' + CAST(c.h24 AS varchar(2)), 2) + N':'
            + RIGHT('0' + CAST(c.m AS varchar(2)), 2) + N':'
            + RIGHT('0' + CAST(c.s AS varchar(2)), 2),

        -- Bin keys
        c.mod / 15,
        c.mod / 30,
        c.mod / 60,
        c.mod / 360,
        c.mod / 720,

        -- Bin labels (NULL when @IncludeLabels = 0)
        CASE WHEN @IncludeLabels = 1 THEN bl.Bin15mLabel  ELSE NULL END,
        CASE WHEN @IncludeLabels = 1 THEN bl.Bin30mLabel  ELSE NULL END,
        CASE WHEN @IncludeLabels = 1 THEN bl.Bin1hLabel   ELSE NULL END,
        CASE WHEN @IncludeLabels = 1 THEN bl.Bin6hLabel   ELSE NULL END,
        CASE WHEN @IncludeLabels = 1 THEN bl.Bin12hLabel  ELSE NULL END,
        CASE WHEN @IncludeLabels = 1
            THEN CASE WHEN c.h24 < 12 THEN N'Before Noon' ELSE N'After Noon' END
            ELSE NULL END,

        -- Period of Day
        pod.PeriodName,
        pod.PeriodSort,

        -- 12-hour period
        p12.PeriodName, p12.Bin, p12.BinSort,
        -- 6-hour period
        p6.PeriodName, p6.Bin, p6.BinSort,
        -- 30-minute period
        m30.PeriodName, m30.Bin, m30.BinSort,
        -- 15-minute period
        m15.PeriodName, m15.Bin, m15.BinSort

    FROM Core c
    -- Bin labels: precompute via CROSS APPLY to avoid repeating format logic
    CROSS APPLY (
        SELECT
            -- Half-open range labels (15m, 30m)
            bl15.lbl AS Bin15mLabel,
            bl30.lbl AS Bin30mLabel,
            -- Inclusive labels (1h, 6h, 12h)
            bl1h.lbl AS Bin1hLabel,
            bl6h.lbl AS Bin6hLabel,
            bl12h.lbl AS Bin12hLabel
        FROM (VALUES (
            -- Helper: format HH:MM from minute-of-day
            c.mod / 15 * 15,
            c.mod / 30 * 30,
            c.mod / 60 * 60,
            c.mod / 360 * 360,
            c.mod / 720 * 720
        )) bins(b15, b30, b1h, b6h, b12h)
        CROSS APPLY (VALUES (
            RIGHT('0' + CAST(bins.b15 / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(bins.b15 % 60 AS varchar(2)), 2)
                + N'-'
                + RIGHT('0' + CAST((bins.b15 + 15) / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST((bins.b15 + 15) % 60 AS varchar(2)), 2)
        )) bl15(lbl)
        CROSS APPLY (VALUES (
            RIGHT('0' + CAST(bins.b30 / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(bins.b30 % 60 AS varchar(2)), 2)
                + N'-'
                + RIGHT('0' + CAST((bins.b30 + 30) / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST((bins.b30 + 30) % 60 AS varchar(2)), 2)
        )) bl30(lbl)
        CROSS APPLY (VALUES (
            RIGHT('0' + CAST(bins.b1h / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(bins.b1h % 60 AS varchar(2)), 2)
                + N'-'
                + RIGHT('0' + CAST(IIF(bins.b1h + 59 > 1439, 1439, bins.b1h + 59) / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(IIF(bins.b1h + 59 > 1439, 1439, bins.b1h + 59) % 60 AS varchar(2)), 2)
        )) bl1h(lbl)
        CROSS APPLY (VALUES (
            RIGHT('0' + CAST(bins.b6h / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(bins.b6h % 60 AS varchar(2)), 2)
                + N'-'
                + RIGHT('0' + CAST(IIF(bins.b6h + 359 > 1439, 1439, bins.b6h + 359) / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(IIF(bins.b6h + 359 > 1439, 1439, bins.b6h + 359) % 60 AS varchar(2)), 2)
        )) bl6h(lbl)
        CROSS APPLY (VALUES (
            RIGHT('0' + CAST(bins.b12h / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(bins.b12h % 60 AS varchar(2)), 2)
                + N'-'
                + RIGHT('0' + CAST(IIF(bins.b12h + 719 > 1439, 1439, bins.b12h + 719) / 60 AS varchar(2)), 2) + ':'
                + RIGHT('0' + CAST(IIF(bins.b12h + 719 > 1439, 1439, bins.b12h + 719) % 60 AS varchar(2)), 2)
        )) bl12h(lbl)
    ) bl
    -- Period joins (hour-based)
    JOIN @PeriodOfDay pod ON c.h24 BETWEEN pod.HourMin AND pod.HourMax
    JOIN @TwelveHour  p12 ON c.h24 BETWEEN p12.HourMin AND p12.HourMax
    JOIN @SixHour     p6  ON c.h24 BETWEEN p6.HourMin  AND p6.HourMax
    -- Period joins (minute-based)
    JOIN @ThirtyMin   m30 ON c.m BETWEEN m30.MinMin AND m30.MinMax
    JOIN @FifteenMin  m15 ON c.m BETWEEN m15.MinMin AND m15.MinMax
    ORDER BY c.n;

    ---------------------------------------------------------------------------
    -- Final output with column naming
    ---------------------------------------------------------------------------
    DECLARE @NormStyle nvarchar(50) = UPPER(LTRIM(RTRIM(ISNULL(@ColumnNamingStyle, 'Spaced'))));
    DECLARE @UseSpacedNames bit = CASE
        WHEN @NormStyle LIKE 'PASCAL%' THEN 0
        ELSE 1 END;

    DECLARE @Cols TABLE (
        Ordinal    int IDENTITY(1,1),
        PascalName nvarchar(50),
        SpacedName nvarchar(50),
        IncludeAlways bit
    );

    INSERT INTO @Cols (PascalName, SpacedName, IncludeAlways) VALUES
    -- Core
    (N'Time',                   N'Time',                     1),
    (N'Hour24',                 N'Hour 24',                  1),
    (N'Hour12',                 N'Hour 12',                  1),
    (N'Minute',                 N'Minute',                   1),
    (N'Second',                 N'Second',                   1),
    (N'AmPm',                   N'AM PM',                    1),
    (N'Hour12Text',             N'Hour 12 Text',             1),
    (N'TimeKey',                N'Time Key',                 1),
    (N'TimeText',               N'Time Text',                1),
    (N'TimeSeconds',            N'Time Seconds',             1),
    (N'TimeOfDay',              N'Time of Day',              1),
    -- Bin keys
    (N'Bin15mKey',              N'Bin 15m Key',              1),
    (N'Bin30mKey',              N'Bin 30m Key',              1),
    (N'Bin1hKey',               N'Bin 1h Key',               1),
    (N'Bin6hKey',               N'Bin 6h Key',               1),
    (N'Bin12hKey',              N'Bin 12h Key',              1),
    -- Bin labels
    (N'Bin15mLabel',            N'Bin 15m Label',            0),
    (N'Bin30mLabel',            N'Bin 30m Label',            0),
    (N'Bin1hLabel',             N'Bin 1h Label',             0),
    (N'Bin6hLabel',             N'Bin 6h Label',             0),
    (N'Bin12hLabel',            N'Bin 12h Label',            0),
    (N'Bin12hName',             N'Bin 12h Name',             0),
    -- Period of Day
    (N'PeriodOfDayName',        N'Period of Day Name',       1),
    (N'PeriodOfDayNameSort',    N'Period of Day Name Sort',  1),
    -- 12-hour
    (N'TwelveHourPeriodName',   N'12 Hour Period Name',      1),
    (N'TwelveHourBin',          N'12 Hour Bin',              1),
    (N'TwelveHourBinSort',      N'12 Hour Bin Sort',         1),
    -- 6-hour
    (N'SixHourPeriodName',      N'6 Hour Period Name',       1),
    (N'SixHourBin',             N'6 Hour Bin',               1),
    (N'SixHourBinSort',         N'6 Hour Bin Sort',          1),
    -- 30-minute
    (N'ThirtyMinutePeriodName', N'30 Minute Period Name',    1),
    (N'ThirtyMinuteBin',        N'30 Minute Bin',            1),
    (N'ThirtyMinuteBinSort',    N'30 Minute Bin Sort',       1),
    -- 15-minute
    (N'FifteenMinutePeriodName',N'15 Minute Period Name',    1),
    (N'FifteenMinuteBin',       N'15 Minute Bin',            1),
    (N'FifteenMinuteBinSort',   N'15 Minute Bin Sort',       1);

    -- Build dynamic column list one column at a time in Ordinal order.
    -- Variable concatenation in a single SELECT (SELECT @v = @v + ... ORDER BY)
    -- has no guaranteed order, and STRING_AGG / FOR XML ... .value() would
    -- raise the minimum version or require QUOTED_IDENTIFIER ON at deploy time.
    -- The Second column is skipped at minute grain.
    DECLARE @colList nvarchar(max) = N'';
    DECLARE @colOrd int = 0, @colPiece nvarchar(200);
    WHILE 1 = 1
    BEGIN
        SELECT TOP (1)
            @colOrd = Ordinal,
            @colPiece = CASE
                WHEN @UseSpacedNames = 1 AND PascalName <> SpacedName
                    THEN QUOTENAME(PascalName) + N' AS ' + QUOTENAME(SpacedName)
                ELSE QUOTENAME(PascalName)
            END
        FROM @Cols
        WHERE Ordinal > @colOrd
          AND (IncludeAlways = 1 OR @IncludeLabels = 1)
          AND NOT (PascalName = N'Second' AND @IsSecond = 0)
        ORDER BY Ordinal;

        IF @@ROWCOUNT = 0 BREAK;
        SET @colList += CASE WHEN @colList = N'' THEN N'' ELSE N', ' END + @colPiece;
    END;

    -- Build final SQL: SELECT INTO persistent table, or just return result set
    DECLARE @sql nvarchar(max);

    IF @OutputTable IS NOT NULL
    BEGIN
        -- Parse schema and table name (default schema = dbo). The name was
        -- validated up front, so both parts are guaranteed non-empty here.
        DECLARE @SchemaName sysname = ISNULL(PARSENAME(@OutputTable, 2), N'dbo');
        DECLARE @ObjName   sysname = PARSENAME(@OutputTable, 1);
        DECLARE @FullName nvarchar(300) = QUOTENAME(@SchemaName) + N'.' + QUOTENAME(@ObjName);

        -- Constraint names are limited to 128 characters. For table names that
        -- would not fit in 'PK_' + name + '_TimeKey', keep the first 100
        -- characters plus a hash of the full name, so two long names with the
        -- same prefix still get different constraint names.
        DECLARE @pkName sysname = CASE
            WHEN LEN(@ObjName) <= 117 THEN N'PK_' + @ObjName + N'_TimeKey'
            ELSE N'PK_' + LEFT(@ObjName, 100) + N'_'
                 + CONVERT(nvarchar(16), CONVERT(char(16), HASHBYTES('SHA2_256', @ObjName), 2))
                 + N'_TimeKey'
        END;

        -- The key column is [TimeKey] in PascalCase output, [Time Key] in Spaced
        DECLARE @keyCol sysname = CASE WHEN @UseSpacedNames = 1 THEN N'Time Key' ELSE N'TimeKey' END;

        -- Replace the table atomically: if the build fails, the existing table
        -- is left untouched. Nest inside a caller's transaction via a savepoint.
        SET @OwnTran = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        IF @OwnTran = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION usp_TimeTable_Output;

        IF OBJECT_ID(@FullName) IS NOT NULL
        BEGIN
            SET @sql = N'DROP TABLE ' + @FullName;
            EXEC sp_executesql @sql;
        END;

        SET @sql = N'SELECT ' + @colList + N' INTO ' + @FullName + N' FROM #usp_TimeTable_Rows ORDER BY [TimeKey]';
        EXEC sp_executesql @sql;
        SET @rowCountMsg = CAST(@@ROWCOUNT AS nvarchar(10));

        -- Add primary key on the time key column
        SET @sql = N'ALTER TABLE ' + @FullName
            + N' ADD CONSTRAINT ' + QUOTENAME(@pkName)
            + N' PRIMARY KEY CLUSTERED (' + QUOTENAME(@keyCol) + N')';
        EXEC sp_executesql @sql;

        IF @OwnTran = 1 COMMIT TRANSACTION;
        SET @OwnTran = NULL; -- output committed; nothing for CATCH to roll back

        PRINT N'Created table ' + @FullName + N' with ' + @rowCountMsg + N' rows.';
    END
    ELSE
    BEGIN
        SET @sql = N'SELECT ' + @colList + N' FROM #usp_TimeTable_Rows ORDER BY [TimeKey]';
        EXEC sp_executesql @sql;
    END;

    END TRY
    BEGIN CATCH
        -- Undo a half-finished table replacement (only this procedure's own
        -- work: the whole transaction if we opened it, else back to our savepoint
        -- when the caller's transaction is still committable), then re-raise the
        -- original error with its message, severity, and state intact. Temp
        -- tables created here are dropped automatically when the procedure ends.
        IF @OwnTran = 1 AND @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        ELSE IF @OwnTran = 0 AND XACT_STATE() = 1
            ROLLBACK TRANSACTION usp_TimeTable_Output;
        THROW;
    END CATCH;
END;

