/*
    usp_DateTable
    Generates a complete date dimension table.

    T-SQL equivalent of the Power Query fn_DateTable / fn_Orchestrate functions.
    Phases: base calendar, ISO weeks, monthly fiscal, and optional weekly fiscal (4-4-5).

    Parameters:
        @StartDate            date        - First date in the table
        @EndDate              date        - Last date in the table
        @AsOfDate             date        - Reference date for all relative offsets
        @IncludeISO           bit         - 1 (default) to include ISO week columns
        @IncludeFiscal        bit         - 1 (default) to include monthly fiscal columns
        @FiscalStartMonth     int         - First month of fiscal year (1-12)
        @IncludeWeeklyFiscal  bit         - 1 to include 4-4-5 weekly fiscal columns
        @FirstDayOfWeek       int         - 0=Sunday .. 6=Saturday (weekly fiscal)
        @WeeklyType           nvarchar(10)- 'Last' or 'Nearest' (weekly fiscal)
        @QuarterWeekType      nvarchar(3) - '445', '454', or '544' (weekly fiscal)
        @TypeStartFiscalYear  int         - 0=start-year, 1=end-year labeling (weekly fiscal)
        @ColumnNamingStyle    nvarchar(20)- 'Spaced' (default) or 'PascalCase'
        @OutputTable          nvarchar(256)- NULL (default) returns result set;
                                             if set, creates a persistent table (e.g. 'dbo.DateTable').
                                             Drops and recreates if the table already exists
                                             (in one transaction). Use 'Table' or 'Schema.Table';
                                             database-qualified names are rejected.

    Usage:
        -- Return as result set:
        EXEC dbo.usp_DateTable
            @StartDate           = '2021-01-01',
            @EndDate             = '2026-12-31',
            @AsOfDate            = '2025-03-31',
            @FiscalStartMonth    = 5,
            @IncludeWeeklyFiscal = 1,
            @FirstDayOfWeek      = 0,
            @WeeklyType          = 'Last',
            @QuarterWeekType     = '445',
            @TypeStartFiscalYear = 1;

        -- Persist to a table:
        EXEC dbo.usp_DateTable
            @StartDate           = '2021-01-01',
            @EndDate             = '2026-12-31',
            @AsOfDate            = '2025-03-31',
            @FiscalStartMonth    = 5,
            @IncludeWeeklyFiscal = 0,
            @OutputTable         = 'dbo.DimDate';
*/
CREATE OR ALTER PROCEDURE dbo.usp_DateTable
    @StartDate            date         = NULL,
    @EndDate              date         = NULL,
    @AsOfDate             date         = NULL,
    @IncludeISO           bit          = 1,
    @IncludeFiscal        bit          = 1,
    @FiscalStartMonth     int          = 1,
    @IncludeWeeklyFiscal  bit          = 0,
    @FirstDayOfWeek       int          = 0,
    @WeeklyType           nvarchar(10) = N'Last',
    @QuarterWeekType      nvarchar(3)  = N'445',
    @TypeStartFiscalYear  int          = 0,
    @ColumnNamingStyle    nvarchar(20)  = N'Spaced',
    @OutputTable          nvarchar(256) = NULL,
    @Help                 bit           = 0
AS
BEGIN
    SET NOCOUNT ON;

    -- Force deterministic English month/weekday names regardless of the caller's
    -- session language (DATENAME(MONTH/WEEKDAY) is language-dependent). SET options
    -- changed inside a procedure are restored when it returns, so the caller's
    -- session language is not affected.
    SET LANGUAGE N'us_english';

    ---------------------------------------------------------------------------
    -- Help
    ---------------------------------------------------------------------------
    IF @Help = 1
    BEGIN
        PRINT '
usp_DateTable - Generates a complete date dimension table.

USAGE:
    -- Return as result set (minimal):
    EXEC dbo.usp_DateTable
        @StartDate = ''2021-01-01'',
        @EndDate   = ''2026-12-31'',
        @AsOfDate  = ''2025-03-31'';

    -- With fiscal year starting in May:
    EXEC dbo.usp_DateTable
        @StartDate        = ''2021-01-01'',
        @EndDate          = ''2026-12-31'',
        @AsOfDate         = ''2025-03-31'',
        @FiscalStartMonth = 5;

    -- Full weekly fiscal (4-4-5):
    EXEC dbo.usp_DateTable
        @StartDate           = ''2021-01-01'',
        @EndDate             = ''2026-12-31'',
        @AsOfDate            = ''2025-03-31'',
        @FiscalStartMonth    = 5,
        @IncludeWeeklyFiscal = 1,
        @FirstDayOfWeek      = 0,
        @WeeklyType          = ''Last'',
        @QuarterWeekType     = ''445'',
        @TypeStartFiscalYear = 1;

    -- Persist to a table:
    EXEC dbo.usp_DateTable
        @StartDate        = ''2021-01-01'',
        @EndDate          = ''2026-12-31'',
        @AsOfDate         = ''2025-03-31'',
        @FiscalStartMonth = 5,
        @OutputTable      = ''dbo.DimDate'';

PARAMETERS:
    @StartDate            date          First date in the table (required)
    @EndDate              date          Last date in the table (required)
    @AsOfDate             date          Reference date for relative offsets (required)
    @IncludeISO           bit = 1       1 to include ISO week columns
    @IncludeFiscal        bit = 1       1 to include monthly fiscal columns
    @FiscalStartMonth     int = 1       First month of fiscal year (1-12)
    @IncludeWeeklyFiscal  bit = 0       1 to include 4-4-5 weekly fiscal columns
    @FirstDayOfWeek       int = 0       0=Sunday .. 6=Saturday (weekly fiscal)
    @WeeklyType           nvarchar = Last    ''Last'' or ''Nearest'' (weekly fiscal)
    @QuarterWeekType      nvarchar = 445     ''445'', ''454'', or ''544'' (weekly fiscal)
    @TypeStartFiscalYear  int = 0       0=start-year, 1=end-year labeling (weekly fiscal)
    @ColumnNamingStyle    nvarchar = Spaced  ''Spaced'' or ''PascalCase''
    @OutputTable          nvarchar = NULL    NULL returns result set; set to create
                                             a persistent table (e.g. ''dbo.DimDate'').
                                             Drops and recreates if the table already exists.
                                             Use ''Table'' or ''Schema.Table'' (no database part).
    @Help                 bit = 0       1 to show this help text
';
        RETURN;
    END;

    ---------------------------------------------------------------------------
    -- Required parameter validation
    ---------------------------------------------------------------------------
    IF @StartDate IS NULL OR @EndDate IS NULL OR @AsOfDate IS NULL
    BEGIN
        RAISERROR(N'@StartDate, @EndDate, and @AsOfDate are required. Run with @Help = 1 for usage.', 16, 1);
        RETURN; -- no temp tables created yet, nothing to clean up
    END;

    IF @EndDate < @StartDate
    BEGIN
        DECLARE @msgRange nvarchar(200) =
            N'@EndDate (' + CONVERT(nvarchar(10), @EndDate, 23)
            + N') must be on or after @StartDate (' + CONVERT(nvarchar(10), @StartDate, 23) + N').';
        RAISERROR(@msgRange, 16, 1);
        RETURN;
    END;

    -- Guard the number-generator capacity so the date range is never silently
    -- truncated by the TOP clause (see the spine CTE below).
    IF DATEDIFF(DAY, @StartDate, @EndDate) + 1 > 1000000
    BEGIN
        RAISERROR(N'Requested range exceeds the 1,000,000-day (~2,739 year) generator capacity. Narrow @StartDate / @EndDate.', 16, 1);
        RETURN;
    END;

    -- Validate @OutputTable up front (fail fast before building the table).
    -- Reject > 4 parts (PARSENAME returns NULL) or an empty part - a leading dot
    -- ('.Tbl'), trailing dot ('Tbl.'), or doubled dot ('a..b'). PARSENAME returns
    -- NULL (not '') for an empty part and ISNULL would then backfill the schema, so
    -- '.DimDate' would otherwise resolve to dbo.DimDate and silently drop/overwrite
    -- a real table of that name; empty parts must be caught by pattern, not PARSENAME.
    -- Leading/trailing spaces are dropped first: PARSENAME keeps them, so
    -- ' DimDate' would otherwise create a separate table named [ DimDate].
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

    ---------------------------------------------------------------------------
    -- Parameter normalization
    ---------------------------------------------------------------------------
    DECLARE @FYStartMonth int = CASE
        WHEN @FiscalStartMonth < 1  THEN 1
        WHEN @FiscalStartMonth > 12 THEN 12
        ELSE @FiscalStartMonth END;

    DECLARE @FYEndAdd int = CASE WHEN @FYStartMonth = 1 THEN 0 ELSE 1 END;

    -- Weekly fiscal parameter normalization
    DECLARE @FDOW    int          = ((@FirstDayOfWeek % 7) + 7) % 7;  -- 0..6 even for negative input
    DECLARE @WType   nvarchar(10) = CASE WHEN UPPER(LTRIM(RTRIM(@WeeklyType))) = 'NEAREST' THEN N'Nearest' ELSE N'Last' END;
    DECLARE @QWT     nvarchar(3)  = CASE WHEN LTRIM(RTRIM(@QuarterWeekType)) IN ('445','454','544') THEN LTRIM(RTRIM(@QuarterWeekType)) ELSE '445' END;
    DECLARE @TSY     int          = CASE WHEN @TypeStartFiscalYear = 0 THEN 0 ELSE 1 END;
    DECLARE @W1      int          = CAST(SUBSTRING(@QWT, 1, 1) AS int);
    DECLARE @W2      int          = CAST(SUBSTRING(@QWT, 2, 1) AS int);

    DECLARE @WFLabel nvarchar(30) = CASE
        WHEN @IncludeWeeklyFiscal = 1
            THEN N'Weekly (' + LTRIM(RTRIM(@QWT)) + N' ' + @WType + N')'
        ELSE N'' END;

    ---------------------------------------------------------------------------
    -- As-of reference values
    ---------------------------------------------------------------------------
    -- Calendar
    DECLARE @AsOfCalMonthIndex   int = YEAR(@AsOfDate) * 12 + MONTH(@AsOfDate);
    DECLARE @AsOfCalQuarterIndex int = YEAR(@AsOfDate) * 4  + DATEPART(QUARTER, @AsOfDate);

    -- Weekday math: T-SQL % keeps the sign of the dividend, so a raw
    -- DATEDIFF(...) % 7 is negative for dates before the anchor (1900-01-07, a
    -- Sunday). Every weekday below is normalized with ((x % 7) + 7) % 7 so dates
    -- before 1900 get the same 0..6 values as later ones.

    -- Calendar week (Sunday-based): anchor is Sunday of calendar week 1 in year 2000
    DECLARE @CalWeekRef        date = '2000-01-02';
    DECLARE @AsOfDOW           int  = ((DATEDIFF(DAY, '19000107', @AsOfDate) % 7) + 7) % 7; -- 0=Sun..6=Sat
    DECLARE @AsOfCalWeekStart  date = DATEADD(DAY, -@AsOfDOW, @AsOfDate);
    DECLARE @AsOfCalWeekIndex  int  = DATEDIFF(DAY, @CalWeekRef, @AsOfCalWeekStart) / 7;

    -- ISO: anchor is Monday of ISO week 1 in year 2000 (any Monday works)
    DECLARE @ISOWeekRef       date = '2000-01-03';
    DECLARE @AsOfISOWeekStart date = DATEADD(DAY, -((@AsOfDOW + 6) % 7), @AsOfDate); -- Monday on/before
    DECLARE @AsOfISOWeekIndex int  = DATEDIFF(DAY, @ISOWeekRef, @AsOfISOWeekStart) / 7;

    -- Monthly fiscal
    DECLARE @AsOfFYStartYear   int = CASE WHEN MONTH(@AsOfDate) >= @FYStartMonth THEN YEAR(@AsOfDate) ELSE YEAR(@AsOfDate) - 1 END;
    DECLARE @AsOfFiscalMonth   int = ((MONTH(@AsOfDate) - @FYStartMonth + 12) % 12) + 1;
    DECLARE @AsOfFiscalQtr     int = (@AsOfFiscalMonth - 1) / 3 + 1;
    DECLARE @AsOfFiscalMoIdx   int = @AsOfFYStartYear * 12 + @AsOfFiscalMonth;
    DECLARE @AsOfFiscalQtrIdx  int = @AsOfFYStartYear * 4  + @AsOfFiscalQtr;
    DECLARE @AsOfFiscalYear    int = @AsOfFYStartYear + @FYEndAdd;

    ---------------------------------------------------------------------------
    -- Create result table
    ---------------------------------------------------------------------------
    -- Temp tables use procedure-specific names. A caller's session-level temp
    -- table with the same name would otherwise be bound to this procedure's
    -- statements at compile time (e.g. a caller-owned #DateTable made every
    -- INSERT fail with "Invalid column name"). Temp tables created inside a
    -- procedure are dropped automatically when it ends, including on error, so
    -- no pre-run cleanup is needed (or safe: a pre-run DROP would target the
    -- caller's table of the same name).

    -- 1 = this procedure opened the output transaction, 0 = it nested inside the
    -- caller's via a savepoint, NULL = no output transaction in progress.
    DECLARE @OwnTran bit = NULL;

    -- All table-building work runs inside TRY: on any failure the CATCH block
    -- rolls back a partial table replacement and re-raises the original error.
    BEGIN TRY

    CREATE TABLE #usp_DateTable_Dates (
        -- Phase 1: Base Calendar
        [Date]                  date        NOT NULL PRIMARY KEY,
        [Year]                  int         NOT NULL,
        [Month]                 int         NOT NULL,
        [Day]                   int         NOT NULL,
        [Quarter]               int         NOT NULL,
        [DateKey]               bigint      NOT NULL,
        [DateSerialNumber]      int         NOT NULL,
        [MonthName]             nvarchar(20) NOT NULL,
        [MonthShort]            nvarchar(3)  NOT NULL,
        [DayName]               nvarchar(20) NOT NULL,
        [DayShort]              nvarchar(3)  NOT NULL,
        [DayOfYear]             int         NOT NULL,
        [MonthYear]             nvarchar(10) NOT NULL,
        [MonthYearKey]          int         NOT NULL,
        [YearQuarterKey]        int         NOT NULL,
        [QuarterYear]           nvarchar(10) NOT NULL,
        [CalendarMonthIndex]    int         NOT NULL,
        [CalendarQuarterIndex]  int         NOT NULL,
        [DayOfWeek]             int         NOT NULL,
        [IsWeekend]             bit         NOT NULL,
        [IsBusinessDay]         bit         NOT NULL,
        [MonthStartDate]        date        NOT NULL,
        [MonthEndDate]          date        NOT NULL,
        [QuarterStartDate]      date        NOT NULL,
        [QuarterEndDate]        date        NOT NULL,
        [IsMonthStart]          bit         NOT NULL,
        [IsMonthEnd]            bit         NOT NULL,
        [IsQuarterStart]        bit         NOT NULL,
        [IsQuarterEnd]          bit         NOT NULL,
        [IsYearStart]           bit         NOT NULL,
        [IsYearEnd]             bit         NOT NULL,
        [WeekOfMonth]           int         NOT NULL,
        [CalendarWeekStartDate] date        NOT NULL,
        [CalendarWeekEndDate]   date        NOT NULL,
        [CalendarWeekNumber]    int         NOT NULL,
        [CalendarWeekIndex]     int         NOT NULL,
        [CalendarWeekDateRange] nvarchar(30) NOT NULL,
        [CalendarWeekOffset]    int         NOT NULL,
        [NextBusinessDay]       date        NOT NULL,
        [PreviousBusinessDay]   date        NOT NULL,
        [IsToday]               bit         NOT NULL,
        [IsCurrentYear]         bit         NOT NULL,
        [IsCurrentMonth]        bit         NOT NULL,
        [IsCurrentQuarter]      bit         NOT NULL,
        [CurrentDayOffset]      int         NOT NULL,
        [YearOffset]            int         NOT NULL,
        [CalendarMonthOffset]   int         NOT NULL,
        [CalendarQuarterOffset] int         NOT NULL,
        [YearStartDate]         date        NOT NULL,
        [YearEndDate]           date        NOT NULL,
        [MonthDays]             int         NOT NULL,
        [QuarterDays]           int         NOT NULL,
        [YearDays]              int         NOT NULL,
        [DayOfQuarter]          int         NOT NULL,
        [DatePreviousWeek]      date        NOT NULL,
        [DatePreviousMonth]     date        NOT NULL,
        [DatePreviousQuarter]   date        NOT NULL,
        [DatePreviousYear]      date        NOT NULL,
        -- Phase 2: ISO Weeks
        [ISOWeekNumber]         int         NOT NULL,
        [ISOYear]               int         NOT NULL,
        [ISOWeekStartDate]      date        NOT NULL,
        [ISOWeekEndDate]        date        NOT NULL,
        [ISOYearWeekIndex]      int         NOT NULL,
        [ISOWeekOffset]         int         NOT NULL,
        [ISOWeekDateRange]      nvarchar(30) NOT NULL,
        -- Phase 3: Monthly Fiscal
        [FiscalYearStartYear]   int         NOT NULL,
        [FiscalMonthNumber]     int         NOT NULL,
        [FiscalQuarterNumber]   int         NOT NULL,
        [FiscalYear]            int         NOT NULL,
        [FiscalYearRange]       nvarchar(10) NOT NULL,
        [FiscalYearLabel]       nvarchar(10) NOT NULL,
        [FiscalQuarterLabel]    nvarchar(20) NOT NULL,
        [FiscalMonthName]       nvarchar(20) NOT NULL,
        [FiscalMonthShort]      nvarchar(3)  NOT NULL,
        [FiscalMonthIndex]      int         NOT NULL,
        [FiscalQuarterIndex]    int         NOT NULL,
        [FiscalYearStartDate]   date        NOT NULL,
        [FiscalYearEndDate]     date        NOT NULL,
        [FiscalQuarterStartDate] date       NOT NULL,
        [FiscalQuarterEndDate]  date        NOT NULL,
        [IsFiscalYearStart]     bit         NOT NULL,
        [IsFiscalYearEnd]       bit         NOT NULL,
        [IsFiscalQuarterStart]  bit         NOT NULL,
        [IsFiscalQuarterEnd]    bit         NOT NULL,
        [FiscalMonthOffset]     int         NOT NULL,
        [FiscalQuarterOffset]   int         NOT NULL,
        [FiscalQuarterDays]     int         NOT NULL,
        [FiscalYearDays]        int         NOT NULL,
        [FiscalDayOfQuarter]    int         NOT NULL,
        [FiscalDayOfYear]       int         NOT NULL,
        [FiscalYearOffset]      int         NOT NULL,
        -- Phase 4: Weekly Fiscal (NULL when not enabled)
        [FWYearNumber]          int         NULL,
        [FWStartOfYear]         date        NULL,
        [FWEndOfYear]           date        NULL,
        [FWYearLabel]           nvarchar(10) NULL,
        [FWDayOfYear]           int         NULL,
        [FWWeekNumber]          int         NULL,
        [FWPeriodNumber]        int         NULL,
        [FWQuarterNumber]       int         NULL,
        [FWWeekInQuarterNumber] int         NULL,
        [FWMonthNumber]         int         NULL,
        [FWQuarterIndex]        int         NULL,
        [FWMonthIndex]          int         NULL,
        [FWWeekDayNumber]       int         NULL,
        [FWWeekDayNameShort]    nvarchar(3)  NULL,
        [FWStartOfWeek]         date        NULL,
        [FWEndOfWeek]           date        NULL,
        [FWIsWorkingDay]        bit         NULL,
        [FWDayType]             nvarchar(20) NULL,
        [FWStartOfMonth]        date        NULL,
        [FWEndOfMonth]          date        NULL,
        [FWDayOfMonth]          int         NULL,
        [FWStartOfQuarter]      date        NULL,
        [FWEndOfQuarter]        date        NULL,
        [FWDayOfQuarter]        int         NULL,
        [FWWeekIndex]           int         NULL,
        [FWQuarterLabel]        nvarchar(20) NULL,
        [FWWeekLabel]           nvarchar(20) NULL,
        [FWWeekDateRange]       nvarchar(30) NULL,
        [FWPeriodLabel]         nvarchar(20) NULL,
        [FWMonthLabel]          nvarchar(30) NULL,
        [FWYearMonthLabel]      nvarchar(30) NULL,
        [FWWeekOffset]          int         NULL,
        [FWMonthOffset]         int         NULL,
        [FWQuarterOffset]       int         NULL,
        [FWMonthDays]           int         NULL,
        [FWQuarterDays]         int         NULL,
        [FWYearDays]            int         NULL,
        [FWDatePreviousMonth]   date        NULL,
        [FWDatePreviousQuarter] date        NULL,
        -- Weekly fiscal system label
        [WeeklyFiscalSystem]    nvarchar(30) NULL
    );

    ---------------------------------------------------------------------------
    -- PHASE 1-3: Base Calendar + ISO Weeks + Monthly Fiscal
    ---------------------------------------------------------------------------
    ;WITH
    -- Number generator (supports up to 1,000,000 dates ~ 2,739 years; the range is
    -- validated against this capacity above, so TOP never silently truncates).
    E1(N) AS (SELECT 1 FROM (VALUES(1),(1),(1),(1),(1),(1),(1),(1),(1),(1)) v(n)),
    E2(N) AS (SELECT 1 FROM E1 a CROSS JOIN E1 b),
    E4(N) AS (SELECT 1 FROM E2 a CROSS JOIN E2 b),
    E6(N) AS (SELECT 1 FROM E4 a CROSS JOIN E2 b),
    Nums AS (
        SELECT TOP (DATEDIFF(DAY, @StartDate, @EndDate) + 1)
            ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) - 1 AS n
        FROM E6
    ),
    Spine AS (
        SELECT CAST(DATEADD(DAY, n, @StartDate) AS date) AS d
        FROM Nums
    ),
    Parts AS (
        SELECT
            d,
            YEAR(d)              AS yr,
            MONTH(d)             AS mo,
            DAY(d)               AS dy,
            DATEPART(QUARTER, d) AS qtr,
            -- DayOfWeek: 0=Sun..6=Sat (DATEFIRST-independent, normalized for pre-1900)
            w.dow,
            -- Calendar week boundaries (Sunday-based), materialised once
            CAST(DATEADD(DAY, -w.dow, d) AS date)    AS cal_wk_start,
            CAST(DATEADD(DAY, 6 - w.dow, d) AS date) AS cal_wk_end,
            -- ISO week boundaries (Monday-based): Monday = dow 1
            CAST(DATEADD(DAY, -((w.dow + 6) % 7), d) AS date)    AS iso_wk_start,
            CAST(DATEADD(DAY, 6 - ((w.dow + 6) % 7), d) AS date) AS iso_wk_end
        FROM Spine
        CROSS APPLY (VALUES (((DATEDIFF(DAY, '19000107', d) % 7) + 7) % 7)) w(dow)
    )
    INSERT INTO #usp_DateTable_Dates (
        [Date],[Year],[Month],[Day],[Quarter],
        [DateKey],[DateSerialNumber],
        [MonthName],[MonthShort],[DayName],[DayShort],
        [DayOfYear],[MonthYear],[MonthYearKey],
        [YearQuarterKey],[QuarterYear],
        [CalendarMonthIndex],[CalendarQuarterIndex],
        [DayOfWeek],[IsWeekend],[IsBusinessDay],
        [MonthStartDate],[MonthEndDate],
        [QuarterStartDate],[QuarterEndDate],
        [IsMonthStart],[IsMonthEnd],[IsQuarterStart],[IsQuarterEnd],
        [IsYearStart],[IsYearEnd],
        [WeekOfMonth],
        [CalendarWeekStartDate],[CalendarWeekEndDate],
        [CalendarWeekNumber],[CalendarWeekIndex],
        [CalendarWeekDateRange],[CalendarWeekOffset],
        [NextBusinessDay],[PreviousBusinessDay],
        [IsToday],[IsCurrentYear],[IsCurrentMonth],[IsCurrentQuarter],
        [CurrentDayOffset],[YearOffset],[CalendarMonthOffset],[CalendarQuarterOffset],
        [YearStartDate],[YearEndDate],
        [MonthDays],[QuarterDays],[YearDays],[DayOfQuarter],
        [DatePreviousWeek],[DatePreviousMonth],[DatePreviousQuarter],[DatePreviousYear],
        [ISOWeekNumber],[ISOYear],
        [ISOWeekStartDate],[ISOWeekEndDate],
        [ISOYearWeekIndex],[ISOWeekOffset],
        [ISOWeekDateRange],
        [FiscalYearStartYear],[FiscalMonthNumber],[FiscalQuarterNumber],
        [FiscalYear],[FiscalYearRange],[FiscalYearLabel],[FiscalQuarterLabel],
        [FiscalMonthName],[FiscalMonthShort],
        [FiscalMonthIndex],[FiscalQuarterIndex],
        [FiscalYearStartDate],[FiscalYearEndDate],
        [FiscalQuarterStartDate],[FiscalQuarterEndDate],
        [IsFiscalYearStart],[IsFiscalYearEnd],[IsFiscalQuarterStart],[IsFiscalQuarterEnd],
        [FiscalMonthOffset],[FiscalQuarterOffset],
        [FiscalQuarterDays],[FiscalYearDays],
        [FiscalDayOfQuarter],[FiscalDayOfYear],[FiscalYearOffset],
        [WeeklyFiscalSystem]
    )
    SELECT
        -- Base Calendar
        p.d,
        p.yr,
        p.mo,
        p.dy,
        p.qtr,
        CAST(p.yr AS bigint) * 10000 + p.mo * 100 + p.dy,
        DATEDIFF(DAY, '18991230', p.d),
        DATENAME(MONTH, p.d),
        LEFT(DATENAME(MONTH, p.d), 3),
        DATENAME(WEEKDAY, p.d),
        LEFT(DATENAME(WEEKDAY, p.d), 3),
        DATEPART(DAYOFYEAR, p.d),
        LEFT(DATENAME(MONTH, p.d), 3) + ' ' + CAST(p.yr AS varchar(4)),
        p.yr * 100 + p.mo,
        p.yr * 10 + p.qtr,
        'Q' + CAST(p.qtr AS varchar(1)) + ' ' + CAST(p.yr AS varchar(4)),
        p.yr * 12 + p.mo,
        p.yr * 4 + p.qtr,
        p.dow,
        CASE WHEN p.dow IN (0, 6) THEN 1 ELSE 0 END,
        CASE WHEN p.dow NOT IN (0, 6) THEN 1 ELSE 0 END,
        DATEADD(MONTH, DATEDIFF(MONTH, 0, p.d), 0),
        EOMONTH(p.d),
        DATEADD(QUARTER, DATEDIFF(QUARTER, 0, p.d), 0),
        DATEADD(DAY, -1, DATEADD(QUARTER, DATEDIFF(QUARTER, 0, p.d) + 1, 0)),
        CASE WHEN p.dy = 1 THEN 1 ELSE 0 END,
        CASE WHEN p.d = EOMONTH(p.d) THEN 1 ELSE 0 END,
        CASE WHEN p.d = DATEADD(QUARTER, DATEDIFF(QUARTER, 0, p.d), 0) THEN 1 ELSE 0 END,
        CASE WHEN p.d = DATEADD(DAY, -1, DATEADD(QUARTER, DATEDIFF(QUARTER, 0, p.d) + 1, 0)) THEN 1 ELSE 0 END,
        CASE WHEN p.mo = 1 AND p.dy = 1 THEN 1 ELSE 0 END,
        CASE WHEN p.mo = 12 AND p.dy = 31 THEN 1 ELSE 0 END,
        (p.dy - 1) / 7 + 1,
        -- CalendarWeek (Sunday-based) — uses p.cal_wk_start / p.cal_wk_end from Parts CTE
        p.cal_wk_start,
        p.cal_wk_end,
        (DATEPART(DAYOFYEAR, p.d)
            + (((DATEDIFF(DAY, '19000107', DATEFROMPARTS(p.yr, 1, 1)) % 7) + 7) % 7)
            - 1) / 7 + 1,
        DATEDIFF(DAY, @CalWeekRef, p.cal_wk_start) / 7,
        LEFT(DATENAME(MONTH, p.cal_wk_start), 3)
            + ' ' + RIGHT('0' + CAST(DAY(p.cal_wk_start) AS varchar(2)), 2)
            + ' - '
            + LEFT(DATENAME(MONTH, p.cal_wk_end), 3)
            + ' ' + RIGHT('0' + CAST(DAY(p.cal_wk_end) AS varchar(2)), 2)
            + ', ' + CAST(YEAR(p.cal_wk_end) AS varchar(4)),
        DATEDIFF(DAY, @CalWeekRef, p.cal_wk_start) / 7 - @AsOfCalWeekIndex,
        -- NextBusinessDay
        CASE p.dow
            WHEN 5 THEN DATEADD(DAY, 3, p.d)
            WHEN 6 THEN DATEADD(DAY, 2, p.d)
            ELSE        DATEADD(DAY, 1, p.d) END,
        -- PreviousBusinessDay
        CASE p.dow
            WHEN 0 THEN DATEADD(DAY, -2, p.d)
            WHEN 1 THEN DATEADD(DAY, -3, p.d)
            ELSE        DATEADD(DAY, -1, p.d) END,
        CASE WHEN p.d = @AsOfDate THEN 1 ELSE 0 END,
        CASE WHEN p.yr = YEAR(@AsOfDate) THEN 1 ELSE 0 END,
        CASE WHEN p.yr = YEAR(@AsOfDate) AND p.mo = MONTH(@AsOfDate) THEN 1 ELSE 0 END,
        CASE WHEN p.yr = YEAR(@AsOfDate) AND p.qtr = DATEPART(QUARTER, @AsOfDate) THEN 1 ELSE 0 END,
        DATEDIFF(DAY, @AsOfDate, p.d),
        p.yr - YEAR(@AsOfDate),
        (p.yr * 12 + p.mo) - @AsOfCalMonthIndex,
        (p.yr * 4 + p.qtr) - @AsOfCalQuarterIndex,

        -- Year boundaries
        DATEFROMPARTS(p.yr, 1, 1),
        DATEFROMPARTS(p.yr, 12, 31),

        -- Period duration
        DATEDIFF(DAY, DATEADD(MONTH, DATEDIFF(MONTH, 0, p.d), 0), EOMONTH(p.d)) + 1,
        DATEDIFF(DAY,
            DATEADD(QUARTER, DATEDIFF(QUARTER, 0, p.d), 0),
            DATEADD(DAY, -1, DATEADD(QUARTER, DATEDIFF(QUARTER, 0, p.d) + 1, 0))) + 1,
        DATEDIFF(DAY, DATEFROMPARTS(p.yr, 1, 1), DATEFROMPARTS(p.yr, 12, 31)) + 1,

        -- Day of quarter
        DATEDIFF(DAY, DATEADD(QUARTER, DATEDIFF(QUARTER, 0, p.d), 0), p.d) + 1,

        -- DatePrevious columns
        DATEADD(DAY, -7, p.d),
        -- DatePreviousMonth: same day N-1 months, clamped to end-of-month
        CASE WHEN p.d = EOMONTH(p.d)
            THEN EOMONTH(p.d, -1)
            ELSE CASE WHEN p.dy > DAY(EOMONTH(DATEADD(MONTH, -1, p.d)))
                THEN EOMONTH(DATEADD(MONTH, -1, p.d))
                ELSE DATEADD(MONTH, -1, p.d) END
        END,
        -- DatePreviousQuarter: same day N-3 months, clamped
        CASE WHEN p.d = EOMONTH(p.d)
            THEN EOMONTH(p.d, -3)
            ELSE CASE WHEN p.dy > DAY(EOMONTH(DATEADD(MONTH, -3, p.d)))
                THEN EOMONTH(DATEADD(MONTH, -3, p.d))
                ELSE DATEADD(MONTH, -3, p.d) END
        END,
        -- DatePreviousYear: same day N-12 months, clamped
        CASE WHEN p.d = EOMONTH(p.d)
            THEN EOMONTH(p.d, -12)
            ELSE CASE WHEN p.dy > DAY(EOMONTH(DATEADD(MONTH, -12, p.d)))
                THEN EOMONTH(DATEADD(MONTH, -12, p.d))
                ELSE DATEADD(MONTH, -12, p.d) END
        END,

        -- ISO Weeks
        DATEPART(ISO_WEEK, p.d),
        iso.ISOYear,
        iso.ISOWeekStart,
        iso.ISOWeekEnd,
        DATEDIFF(DAY, @ISOWeekRef, iso.ISOWeekStart) / 7,
        DATEDIFF(DAY, @ISOWeekRef, iso.ISOWeekStart) / 7 - @AsOfISOWeekIndex,
        LEFT(DATENAME(MONTH, iso.ISOWeekStart), 3)
            + ' ' + RIGHT('0' + CAST(DAY(iso.ISOWeekStart) AS varchar(2)), 2)
            + ' - '
            + LEFT(DATENAME(MONTH, iso.ISOWeekEnd), 3)
            + ' ' + RIGHT('0' + CAST(DAY(iso.ISOWeekEnd) AS varchar(2)), 2)
            + ', ' + CAST(YEAR(iso.ISOWeekEnd) AS varchar(4)),

        -- Monthly Fiscal
        f.FYStartYr,
        f.FMo,
        f.FQtr,
        f.FY,
        CASE WHEN @FYStartMonth = 1
            THEN CAST(f.FYStartYr AS varchar(4))
            ELSE CAST(f.FYStartYr AS varchar(4)) + '-' + CAST(f.FY AS varchar(4))
        END,
        'FY ' + CAST(f.FY AS varchar(4)),
        'Q' + CAST(f.FQtr AS varchar(1)) + ' FY' + CAST(f.FY AS varchar(4)),
        DATENAME(MONTH, p.d),
        LEFT(DATENAME(MONTH, p.d), 3),
        f.FMoIdx,
        f.FQtrIdx,
        fd.FYStartDate,
        fd.FYEndDate,
        fd.FQStartDate,
        fd.FQEndDate,
        CASE WHEN p.d = fd.FYStartDate  THEN 1 ELSE 0 END,
        CASE WHEN p.d = fd.FYEndDate    THEN 1 ELSE 0 END,
        CASE WHEN p.d = fd.FQStartDate  THEN 1 ELSE 0 END,
        CASE WHEN p.d = fd.FQEndDate    THEN 1 ELSE 0 END,
        f.FMoIdx  - @AsOfFiscalMoIdx,
        f.FQtrIdx - @AsOfFiscalQtrIdx,

        -- Fiscal period duration / day-of-period
        DATEDIFF(DAY, fd.FQStartDate, fd.FQEndDate) + 1,
        DATEDIFF(DAY, fd.FYStartDate, fd.FYEndDate) + 1,
        DATEDIFF(DAY, fd.FQStartDate, p.d) + 1,
        DATEDIFF(DAY, fd.FYStartDate, p.d) + 1,
        f.FY - @AsOfFiscalYear,

        -- Weekly fiscal system label
        @WFLabel

    FROM Parts p
    -- ISO helper: compute ISOWeekStart and ISOYear once
    CROSS APPLY (
        SELECT
            -- Monday..Sunday of the ISO week (from Parts, normalized for pre-1900)
            p.iso_wk_start AS ISOWeekStart,
            p.iso_wk_end   AS ISOWeekEnd,
            CASE
                WHEN p.mo = 1  AND DATEPART(ISO_WEEK, p.d) >= 52 THEN p.yr - 1
                WHEN p.mo = 12 AND DATEPART(ISO_WEEK, p.d) = 1   THEN p.yr + 1
                ELSE p.yr
            END AS ISOYear
    ) iso
    -- Fiscal helper: core fiscal values
    CROSS APPLY (
        SELECT
            CASE WHEN p.mo >= @FYStartMonth THEN p.yr ELSE p.yr - 1 END AS FYStartYr,
            ((p.mo - @FYStartMonth + 12) % 12) + 1                      AS FMo,
            (((p.mo - @FYStartMonth + 12) % 12)) / 3 + 1                AS FQtr,
            (CASE WHEN p.mo >= @FYStartMonth THEN p.yr ELSE p.yr - 1 END) + @FYEndAdd AS FY,
            (CASE WHEN p.mo >= @FYStartMonth THEN p.yr ELSE p.yr - 1 END) * 12
                + (((p.mo - @FYStartMonth + 12) % 12) + 1)              AS FMoIdx,
            (CASE WHEN p.mo >= @FYStartMonth THEN p.yr ELSE p.yr - 1 END) * 4
                + ((((p.mo - @FYStartMonth + 12) % 12)) / 3 + 1)        AS FQtrIdx
    ) f
    -- Fiscal helper: start/end dates
    CROSS APPLY (
        SELECT
            DATEFROMPARTS(f.FYStartYr, @FYStartMonth, 1) AS FYStartDate,
            DATEADD(DAY, -1, DATEADD(YEAR, 1, DATEFROMPARTS(f.FYStartYr, @FYStartMonth, 1))) AS FYEndDate,
            DATEFROMPARTS(
                f.FYStartYr + ((@FYStartMonth + (f.FQtr - 1) * 3 - 1) / 12),
                ((@FYStartMonth + (f.FQtr - 1) * 3 - 1) % 12) + 1,
                1
            ) AS FQStartDate,
            DATEADD(DAY, -1, DATEADD(MONTH, 3,
                DATEFROMPARTS(
                    f.FYStartYr + ((@FYStartMonth + (f.FQtr - 1) * 3 - 1) / 12),
                    ((@FYStartMonth + (f.FQtr - 1) * 3 - 1) % 12) + 1,
                    1
                )
            )) AS FQEndDate
    ) fd;

    ---------------------------------------------------------------------------
    -- PHASE 4: Weekly Fiscal (conditional)
    ---------------------------------------------------------------------------
    IF @IncludeWeeklyFiscal = 1
    BEGIN
        -- Build fiscal year boundary table
        CREATE TABLE #usp_DateTable_FWBounds (
            FWYear  int  NOT NULL PRIMARY KEY,
            FWStart date NOT NULL,
            FWEnd   date NULL
        );

        -- Fiscal-year range to compute. It must cover:
        --   * every table date (a date can sit in the FW year before or after
        --     its calendar year, depending on @FYStartMonth / @TSY),
        --   * the FW year BEFORE the first one in the table: Q1 rows read its
        --     length (52 vs 53 weeks) for FWDatePreviousMonth/Quarter. With a
        --     Nov/Dec fiscal start and @TSY = 0, January rows belong to FW year
        --     (MinYear - 1), so MinYear - 2 is needed,
        --   * the as-of date's FW year, which the as-of offsets are measured from
        --     even when @AsOfDate lies outside the table range,
        --   * one extra trailing year, used only to derive the last FWEnd.
        -- Clamped to 3..9998 so DATEFROMPARTS and the +/- week offsets stay
        -- within the date type's 0001-9999 range.
        DECLARE @FWMinYear int = (SELECT MIN([Year]) FROM #usp_DateTable_Dates);
        DECLARE @FWMaxYear int = (SELECT MAX([Year]) FROM #usp_DateTable_Dates);
        IF YEAR(@AsOfDate) < @FWMinYear SET @FWMinYear = YEAR(@AsOfDate);
        IF YEAR(@AsOfDate) > @FWMaxYear SET @FWMaxYear = YEAR(@AsOfDate);
        SET @FWMinYear = CASE WHEN @FWMinYear - 2 < 3    THEN 3    ELSE @FWMinYear - 2 END;
        SET @FWMaxYear = CASE WHEN @FWMaxYear + 2 > 9998 THEN 9998 ELSE @FWMaxYear + 2 END;

        -- Year list from a tally (up to 10,000 years) rather than a recursive
        -- CTE, whose MAXRECURSION cap failed ranges longer than ~196 years.
        ;WITH
        T1(N) AS (SELECT 1 FROM (VALUES(1),(1),(1),(1),(1),(1),(1),(1),(1),(1)) v(n)),
        T4(N) AS (SELECT 1 FROM T1 a CROSS JOIN T1 b CROSS JOIN T1 c CROSS JOIN T1 d),
        YearNums AS (
            SELECT TOP (@FWMaxYear - @FWMinYear + 1)
                @FWMinYear - 1 + ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) AS y
            FROM T4
        )
        INSERT INTO #usp_DateTable_FWBounds (FWYear, FWStart)
        SELECT y, calc.FWStart
        FROM YearNums
        CROSS APPLY (
            SELECT DATEADD(DAY, bnd.Offset, fdm.FirstDay) AS FWStart
            FROM (VALUES (
                DATEFROMPARTS(y - (CASE WHEN @FYStartMonth > 1 THEN @TSY ELSE 0 END), @FYStartMonth, 1)
            )) fdm(FirstDay)
            CROSS APPLY (VALUES (
                ((((DATEDIFF(DAY, '19000107', fdm.FirstDay) % 7) + 7) % 7) - @FDOW + 7) % 7 + 1
            )) wdn(WeekdayNum)
            CROSS APPLY (VALUES (
                CASE
                    WHEN @WType = 'Last' THEN 1 - wdn.WeekdayNum
                    WHEN wdn.WeekdayNum >= 5 THEN 8 - wdn.WeekdayNum
                    ELSE 1 - wdn.WeekdayNum
                END
            )) bnd(Offset)
        ) calc;

        -- FWEnd = day before next year's start
        UPDATE b
        SET FWEnd = DATEADD(DAY, -1, nxt.FWStart)
        FROM #usp_DateTable_FWBounds b
        JOIN #usp_DateTable_FWBounds nxt ON nxt.FWYear = b.FWYear + 1;

        -- Remove the extra trailing boundary row (it has no next year)
        DELETE FROM #usp_DateTable_FWBounds WHERE FWEnd IS NULL;

        -- Weekly fiscal as-of reference values
        DECLARE @FirstWeekRef date = DATEADD(DAY, @FDOW, '19001230');

        DECLARE @AsOfFWYearNumber int = (
            SELECT FWYear FROM #usp_DateTable_FWBounds WHERE @AsOfDate >= FWStart AND @AsOfDate <= FWEnd);
        -- The bounds always include the as-of date's FW year, except at the ends
        -- of the supported range (FW years 3..9997, e.g. @AsOfDate = 9999-12-31).
        -- There it stays NULL, so FWMonthOffset/FWQuarterOffset are NULL rather
        -- than measured from the wrong year's start. FWWeekOffset needs no year.

        DECLARE @AsOfFWStart date = (SELECT FWStart FROM #usp_DateTable_FWBounds WHERE FWYear = @AsOfFWYearNumber);
        DECLARE @AsOfFWDayOfYear int = DATEDIFF(DAY, @AsOfFWStart, @AsOfDate) + 1;
        DECLARE @AsOfFWWeek int = (@AsOfFWDayOfYear - 1) / 7 + 1;
        DECLARE @AsOfFWQtr  int = CASE WHEN @AsOfFWWeek > 52 THEN 4 ELSE (@AsOfFWWeek + 12) / 13 END;
        DECLARE @AsOfFWWiQ  int = CASE WHEN @AsOfFWWeek > 52 THEN 14 ELSE @AsOfFWWeek - 13 * (@AsOfFWQtr - 1) END;
        DECLARE @AsOfFWMiQ  int = CASE WHEN @AsOfFWWiQ <= @W1 THEN 1 WHEN @AsOfFWWiQ <= @W1 + @W2 THEN 2 ELSE 3 END;
        DECLARE @AsOfFWMo   int = (@AsOfFWQtr - 1) * 3 + @AsOfFWMiQ;
        DECLARE @AsOfFWMoIdx  int = @AsOfFWYearNumber * 12 - 1 + @AsOfFWMo;
        DECLARE @AsOfFWQtrIdx int = @AsOfFWYearNumber * 4  - 1 + @AsOfFWQtr;
        -- Week index uses floor division (T-SQL int division truncates toward
        -- zero, which would mis-number weeks before @FirstWeekRef).
        DECLARE @AsOfFWWkIdx  int = CAST(FLOOR(DATEDIFF(DAY, @FirstWeekRef, @AsOfDate) / 7.0) AS int) + 1;

        -----------------------------------------------------------------------
        -- Pass 1: Assign FW year + basic columns from bounds join
        -----------------------------------------------------------------------
        UPDATE dt
        SET
            FWYearNumber     = b.FWYear,
            FWStartOfYear    = b.FWStart,
            FWEndOfYear      = b.FWEnd,
            FWYearLabel      = N'FY ' + CAST(b.FWYear AS varchar(4)),
            FWDayOfYear      = DATEDIFF(DAY, b.FWStart, dt.[Date]) + 1,
            FWWeekNumber     = (DATEDIFF(DAY, b.FWStart, dt.[Date])) / 7 + 1,
            -- [DayOfWeek] is the normalized 0=Sun..6=Sat value from phase 1.
            FWWeekDayNumber  = (dt.[DayOfWeek] - @FDOW + 7) % 7 + 1,
            FWWeekDayNameShort = LEFT(DATENAME(WEEKDAY, dt.[Date]), 3),
            FWIsWorkingDay   = CASE WHEN dt.[DayOfWeek] BETWEEN 1 AND 5 THEN 1 ELSE 0 END,
            FWWeekIndex      = CAST(FLOOR(DATEDIFF(DAY, @FirstWeekRef, dt.[Date]) / 7.0) AS int) + 1
        FROM #usp_DateTable_Dates dt
        JOIN #usp_DateTable_FWBounds b ON dt.[Date] >= b.FWStart AND dt.[Date] <= b.FWEnd;

        -----------------------------------------------------------------------
        -- Pass 2: Derived from FWWeekNumber
        -----------------------------------------------------------------------
        UPDATE #usp_DateTable_Dates
        SET
            FWPeriodNumber  = CASE WHEN FWWeekNumber > 52 THEN 13 ELSE (FWWeekNumber + 3) / 4 END,
            FWQuarterNumber = CASE WHEN FWWeekNumber > 52 THEN 4  ELSE (FWWeekNumber + 12) / 13 END,
            FWWeekInQuarterNumber = CASE
                WHEN FWWeekNumber > 52 THEN 14
                ELSE FWWeekNumber - 13 * ((CASE WHEN FWWeekNumber > 52 THEN 4 ELSE (FWWeekNumber + 12) / 13 END) - 1)
            END,
            FWStartOfWeek = DATEADD(DAY, -(FWWeekDayNumber - 1), [Date]),
            FWEndOfWeek   = DATEADD(DAY, 6 - (FWWeekDayNumber - 1), [Date]),
            FWDayType     = CASE WHEN FWIsWorkingDay = 1 THEN N'Working Day' ELSE N'Non-Working Day' END
        WHERE FWYearNumber IS NOT NULL;

        -----------------------------------------------------------------------
        -- Pass 3: FWMonthNumber + contiguous indexes (depends on FWWeekInQuarterNumber)
        -----------------------------------------------------------------------
        UPDATE #usp_DateTable_Dates
        SET
            FWMonthNumber = (FWQuarterNumber - 1) * 3
                + CASE
                    WHEN FWWeekInQuarterNumber <= @W1 THEN 1
                    WHEN FWWeekInQuarterNumber <= @W1 + @W2 THEN 2
                    ELSE 3
                END,
            FWQuarterIndex = FWYearNumber * 4  - 1 + FWQuarterNumber,
            FWMonthIndex   = FWYearNumber * 12 - 1
                + ((FWQuarterNumber - 1) * 3
                    + CASE
                        WHEN FWWeekInQuarterNumber <= @W1 THEN 1
                        WHEN FWWeekInQuarterNumber <= @W1 + @W2 THEN 2
                        ELSE 3
                    END),
            -- Labels that don't need boundaries
            FWQuarterLabel = N'FQ' + CAST(FWQuarterNumber AS varchar(1))
                + N' - ' + CAST(FWYearNumber AS varchar(4)),
            FWWeekLabel    = N'FW' + RIGHT('0' + CAST(FWWeekNumber AS varchar(2)), 2)
                + N' - ' + CAST(FWYearNumber AS varchar(4)),
            FWPeriodLabel  = N'P' + RIGHT('0' + CAST(FWPeriodNumber AS varchar(2)), 2)
                + N' - ' + CAST(FWYearNumber AS varchar(4))
        WHERE FWYearNumber IS NOT NULL;

        -----------------------------------------------------------------------
        -- Pass 4: Month/quarter day-of-period + start boundaries, derived
        -- arithmetically from the 4-4-5 week pattern. A windowed MIN/MAX over
        -- the dates present in the table clips the first and last (partial)
        -- fiscal period to the table edge (the leading partial month would
        -- report FWStartOfMonth = the table's first date and undercount
        -- FWDayOfMonth); the arithmetic form is correct for any range and is
        -- identical to the window result for fully-present interior periods.
        -- End boundaries are derived from the period lengths in Pass 6b.
        -----------------------------------------------------------------------
        -- week-in-month = week-in-quarter minus the weeks consumed by earlier
        -- months of the quarter (0, W1, or W1+W2).
        UPDATE #usp_DateTable_Dates
        SET
            FWDayOfMonth = ((FWWeekInQuarterNumber
                - CASE
                    WHEN FWWeekInQuarterNumber <= @W1 THEN 0
                    WHEN FWWeekInQuarterNumber <= @W1 + @W2 THEN @W1
                    ELSE @W1 + @W2
                  END) - 1) * 7 + FWWeekDayNumber,
            FWDayOfQuarter = (FWWeekInQuarterNumber - 1) * 7 + FWWeekDayNumber
        WHERE FWYearNumber IS NOT NULL;

        UPDATE #usp_DateTable_Dates
        SET
            FWStartOfMonth   = DATEADD(DAY, -(FWDayOfMonth - 1), [Date]),
            FWStartOfQuarter = DATEADD(DAY, -(FWDayOfQuarter - 1), [Date])
        WHERE FWYearNumber IS NOT NULL;

        -----------------------------------------------------------------------
        -- Pass 5: Labels needing boundaries + offsets
        -----------------------------------------------------------------------
        -- FWMonthLabel / FWYearMonthLabel are set in Pass 6b, where the fiscal
        -- month length (FWMonthDays) is available to locate the month's true
        -- midpoint.
        UPDATE #usp_DateTable_Dates
        SET
            FWWeekDateRange = LEFT(DATENAME(MONTH, FWStartOfWeek), 3)
                + N' ' + RIGHT('0' + CAST(DAY(FWStartOfWeek) AS varchar(2)), 2)
                + N' - '
                + LEFT(DATENAME(MONTH, FWEndOfWeek), 3)
                + N' ' + RIGHT('0' + CAST(DAY(FWEndOfWeek) AS varchar(2)), 2)
                + N', ' + CAST(YEAR(FWEndOfWeek) AS varchar(4)),
            FWWeekOffset    = FWWeekIndex    - @AsOfFWWkIdx,
            FWMonthOffset   = FWMonthIndex   - @AsOfFWMoIdx,
            FWQuarterOffset = FWQuarterIndex - @AsOfFWQtrIdx
        WHERE FWYearNumber IS NOT NULL;

        -----------------------------------------------------------------------
        -- Pass 6: Period duration + DatePrevious
        -----------------------------------------------------------------------
        DECLARE @W3 int = 13 - @W1 - @W2;

        UPDATE #usp_DateTable_Dates
        SET
            -- FWMonthDays: from 4-4-5 pattern + extra week for Q4 of 53-week year
            FWMonthDays = (
                CASE
                    WHEN FWMonthNumber % 3 = 1 THEN @W1
                    WHEN FWMonthNumber % 3 = 2 THEN @W2
                    ELSE @W3
                        + CASE WHEN FWQuarterNumber = 4
                            AND DATEDIFF(DAY, FWStartOfYear, FWEndOfYear) >= 370
                            THEN 1 ELSE 0 END
                END
            ) * 7,
            -- FWQuarterDays: 13 weeks + extra for Q4 of 53-week year
            FWQuarterDays = (13
                + CASE WHEN FWQuarterNumber = 4
                    AND DATEDIFF(DAY, FWStartOfYear, FWEndOfYear) >= 370
                    THEN 1 ELSE 0 END
            ) * 7,
            FWYearDays = DATEDIFF(DAY, FWStartOfYear, FWEndOfYear) + 1,
            -- FWDatePreviousMonth: same day-of-month in previous FW month
            FWDatePreviousMonth = CASE
                -- Clamp: last day of current month -> last day of previous month
                WHEN FWDayOfMonth = (
                    CASE
                        WHEN FWMonthNumber % 3 = 1 THEN @W1
                        WHEN FWMonthNumber % 3 = 2 THEN @W2
                        ELSE @W3
                            + CASE WHEN FWQuarterNumber = 4
                                AND DATEDIFF(DAY, FWStartOfYear, FWEndOfYear) >= 370
                                THEN 1 ELSE 0 END
                    END * 7)
                THEN DATEADD(DAY, -FWDayOfMonth, [Date])
                -- Clamp: day exceeds previous month length
                WHEN FWDayOfMonth > (
                    CASE
                        WHEN (FWMonthNumber - 1) % 3 = 0 THEN @W3  -- prev is month 3 of prior quarter
                        WHEN FWMonthNumber % 3 = 0 THEN @W2
                        ELSE @W1
                    END
                    + CASE WHEN FWMonthNumber % 3 = 1 AND FWQuarterNumber = 1
                        AND (SELECT DATEDIFF(DAY, b2.FWStart, b2.FWEnd) FROM #usp_DateTable_FWBounds b2 WHERE b2.FWYear = FWYearNumber - 1) >= 370
                        THEN 1 ELSE 0 END
                ) * 7
                THEN DATEADD(DAY, -FWDayOfMonth, [Date])
                -- Normal: shift back by previous month length
                ELSE DATEADD(DAY, -(
                    CASE
                        WHEN (FWMonthNumber - 1) % 3 = 0 THEN @W3
                        WHEN FWMonthNumber % 3 = 0 THEN @W2
                        ELSE @W1
                    END
                    + CASE WHEN FWMonthNumber % 3 = 1 AND FWQuarterNumber = 1
                        AND (SELECT DATEDIFF(DAY, b2.FWStart, b2.FWEnd) FROM #usp_DateTable_FWBounds b2 WHERE b2.FWYear = FWYearNumber - 1) >= 370
                        THEN 1 ELSE 0 END
                ) * 7, [Date])
            END,
            -- FWDatePreviousQuarter: same day-of-quarter in previous FW quarter
            FWDatePreviousQuarter = CASE
                -- Clamp: last day of quarter -> last day of previous quarter
                WHEN FWDayOfQuarter = (13
                    + CASE WHEN FWQuarterNumber = 4
                        AND DATEDIFF(DAY, FWStartOfYear, FWEndOfYear) >= 370
                        THEN 1 ELSE 0 END) * 7
                THEN DATEADD(DAY, -FWDayOfQuarter, [Date])
                -- Clamp: day exceeds previous quarter length
                WHEN FWDayOfQuarter > (13
                    + CASE WHEN FWQuarterNumber = 1
                        AND (SELECT DATEDIFF(DAY, b2.FWStart, b2.FWEnd) FROM #usp_DateTable_FWBounds b2 WHERE b2.FWYear = FWYearNumber - 1) >= 370
                        THEN 1 ELSE 0 END) * 7
                THEN DATEADD(DAY, -FWDayOfQuarter, [Date])
                -- Normal: shift back by previous quarter length
                ELSE DATEADD(DAY, -(13
                    + CASE WHEN FWQuarterNumber = 1
                        AND (SELECT DATEDIFF(DAY, b2.FWStart, b2.FWEnd) FROM #usp_DateTable_FWBounds b2 WHERE b2.FWYear = FWYearNumber - 1) >= 370
                        THEN 1 ELSE 0 END) * 7, [Date])
            END
        WHERE FWYearNumber IS NOT NULL;

        -----------------------------------------------------------------------
        -- Pass 6b: End boundaries + month labels (need FWMonthDays /
        -- FWQuarterDays from Pass 6). End = start + (length - 1), derived from
        -- the arithmetic period lengths rather than a windowed MAX, so the
        -- trailing partial period reports its true end. FWMonthLabel names the
        -- calendar month containing the fiscal month's true midpoint
        -- (length / 2), not a fixed +14 days, which lands in the first third of
        -- 5-/6-week months and can mislabel them.
        -----------------------------------------------------------------------
        UPDATE #usp_DateTable_Dates
        SET
            FWEndOfMonth     = DATEADD(DAY, FWMonthDays - 1, FWStartOfMonth),
            FWEndOfQuarter   = DATEADD(DAY, FWQuarterDays - 1, FWStartOfQuarter),
            FWMonthLabel     = N'FM ' + LEFT(DATENAME(MONTH, DATEADD(DAY, FWMonthDays / 2, FWStartOfMonth)), 3)
                + N' - ' + CAST(FWYearNumber AS varchar(4)),
            FWYearMonthLabel = N'FM ' + LEFT(DATENAME(MONTH, DATEADD(DAY, FWMonthDays / 2, FWStartOfMonth)), 3)
                + N' ' + CAST(YEAR(DATEADD(DAY, FWMonthDays / 2, FWStartOfMonth)) AS varchar(4))
        WHERE FWYearNumber IS NOT NULL;

        DROP TABLE #usp_DateTable_FWBounds;
    END;

    ---------------------------------------------------------------------------
    -- PHASE 5: Final output with column naming
    ---------------------------------------------------------------------------
    DECLARE @NormStyle nvarchar(20) = UPPER(LTRIM(RTRIM(ISNULL(@ColumnNamingStyle, 'Spaced'))));
    DECLARE @UseSpacedNames bit = CASE
        WHEN @NormStyle LIKE 'PASCAL%' THEN 0
        ELSE 1 END;

    -- Column mapping: ordinal, PascalCase name, spaced name, phase (4 = weekly fiscal)
    DECLARE @Cols TABLE (
        Ordinal    int IDENTITY(1,1),
        PascalName nvarchar(50),
        SpacedName nvarchar(50),
        Phase      tinyint
    );

    INSERT INTO @Cols (PascalName, SpacedName, Phase) VALUES
    -- Phase 1: Base Calendar
    (N'Date',                 N'Date',                   1),
    (N'Year',                 N'Year',                   1),
    (N'Month',                N'Month',                  1),
    (N'Day',                  N'Day',                    1),
    (N'Quarter',              N'Quarter',                1),
    (N'DateKey',              N'Date Key',               1),
    (N'DateSerialNumber',     N'Date Serial Number',     1),
    (N'MonthName',            N'Month Name',             1),
    (N'MonthShort',           N'Month Short',            1),
    (N'DayName',              N'Day Name',               1),
    (N'DayShort',             N'Day Short',              1),
    (N'DayOfYear',            N'Day of Year',            1),
    (N'MonthYear',            N'Month Year',             1),
    (N'MonthYearKey',         N'Month Year Key',         1),
    (N'YearQuarterKey',       N'Year Quarter Key',       1),
    (N'QuarterYear',          N'Quarter Year',           1),
    (N'CalendarMonthIndex',   N'Calendar Month Index',   1),
    (N'CalendarQuarterIndex', N'Calendar Quarter Index',  1),
    (N'DayOfWeek',            N'Day of Week',            1),
    (N'IsWeekend',            N'Is Weekend',             1),
    (N'IsBusinessDay',        N'Is Business Day',        1),
    (N'MonthStartDate',       N'Month Start Date',       1),
    (N'MonthEndDate',         N'Month End Date',         1),
    (N'QuarterStartDate',     N'Quarter Start Date',     1),
    (N'QuarterEndDate',       N'Quarter End Date',       1),
    (N'IsMonthStart',         N'Is Month Start',         1),
    (N'IsMonthEnd',           N'Is Month End',           1),
    (N'IsQuarterStart',       N'Is Quarter Start',       1),
    (N'IsQuarterEnd',         N'Is Quarter End',         1),
    (N'IsYearStart',          N'Is Year Start',          1),
    (N'IsYearEnd',            N'Is Year End',            1),
    (N'WeekOfMonth',          N'Week of Month',          1),
    (N'CalendarWeekStartDate',N'Calendar Week Start Date',1),
    (N'CalendarWeekEndDate',  N'Calendar Week End Date', 1),
    (N'CalendarWeekNumber',   N'Calendar Week Number',   1),
    (N'CalendarWeekIndex',    N'Calendar Week Index',    1),
    (N'CalendarWeekDateRange',N'Calendar Week Date Range',1),
    (N'CalendarWeekOffset',   N'Calendar Week Offset',   1),
    (N'NextBusinessDay',      N'Next Business Day',      1),
    (N'PreviousBusinessDay',  N'Previous Business Day',  1),
    (N'IsToday',              N'Is Today',               1),
    (N'IsCurrentYear',        N'Is Current Year',        1),
    (N'IsCurrentMonth',       N'Is Current Month',       1),
    (N'IsCurrentQuarter',     N'Is Current Quarter',     1),
    (N'CurrentDayOffset',     N'Current Day Offset',     1),
    (N'YearOffset',           N'Year Offset',            1),
    (N'CalendarMonthOffset',  N'Calendar Month Offset',  1),
    (N'CalendarQuarterOffset',N'Calendar Quarter Offset', 1),
    (N'YearStartDate',        N'Year Start Date',        1),
    (N'YearEndDate',          N'Year End Date',          1),
    (N'MonthDays',            N'Month Days',             1),
    (N'QuarterDays',          N'Quarter Days',           1),
    (N'YearDays',             N'Year Days',              1),
    (N'DayOfQuarter',         N'Day of Quarter',         1),
    (N'DatePreviousWeek',     N'Date Previous Week',     1),
    (N'DatePreviousMonth',    N'Date Previous Month',    1),
    (N'DatePreviousQuarter',  N'Date Previous Quarter',  1),
    (N'DatePreviousYear',     N'Date Previous Year',     1),
    -- Phase 2: ISO Weeks
    (N'ISOWeekNumber',        N'ISO Week Number',        2),
    (N'ISOYear',              N'ISO Year',               2),
    (N'ISOWeekStartDate',     N'ISO Week Start Date',    2),
    (N'ISOWeekEndDate',       N'ISO Week End Date',      2),
    (N'ISOYearWeekIndex',     N'ISO Year Week Index',    2),
    (N'ISOWeekOffset',        N'ISO Week Offset',        2),
    (N'ISOWeekDateRange',     N'ISO Week Date Range',    2),
    -- Phase 3: Monthly Fiscal
    (N'FiscalYearStartYear',  N'Fiscal Year Start Year', 3),
    (N'FiscalMonthNumber',    N'Fiscal Month Number',    3),
    (N'FiscalQuarterNumber',  N'Fiscal Quarter Number',  3),
    (N'FiscalYear',           N'Fiscal Year',            3),
    (N'FiscalYearRange',      N'Fiscal Year Range',      3),
    (N'FiscalYearLabel',      N'Fiscal Year Label',      3),
    (N'FiscalQuarterLabel',   N'Fiscal Quarter Label',   3),
    (N'FiscalMonthName',      N'Fiscal Month Name',      3),
    (N'FiscalMonthShort',     N'Fiscal Month Short',     3),
    (N'FiscalMonthIndex',     N'Fiscal Month Index',     3),
    (N'FiscalQuarterIndex',   N'Fiscal Quarter Index',   3),
    (N'FiscalYearStartDate',  N'Fiscal Year Start Date', 3),
    (N'FiscalYearEndDate',    N'Fiscal Year End Date',   3),
    (N'FiscalQuarterStartDate',N'Fiscal Quarter Start Date',3),
    (N'FiscalQuarterEndDate', N'Fiscal Quarter End Date', 3),
    (N'IsFiscalYearStart',    N'Is Fiscal Year Start',   3),
    (N'IsFiscalYearEnd',      N'Is Fiscal Year End',     3),
    (N'IsFiscalQuarterStart', N'Is Fiscal Quarter Start', 3),
    (N'IsFiscalQuarterEnd',   N'Is Fiscal Quarter End',  3),
    (N'FiscalMonthOffset',    N'Fiscal Month Offset',    3),
    (N'FiscalQuarterOffset',  N'Fiscal Quarter Offset',  3),
    (N'FiscalQuarterDays',    N'Fiscal Quarter Days',    3),
    (N'FiscalYearDays',       N'Fiscal Year Days',       3),
    (N'FiscalDayOfQuarter',   N'Fiscal Day of Quarter',  3),
    (N'FiscalDayOfYear',      N'Fiscal Day of Year',     3),
    (N'FiscalYearOffset',     N'Fiscal Year Offset',     3),
    -- Phase 4: Weekly Fiscal
    (N'FWYearNumber',         N'FW Year Number',         4),
    (N'FWStartOfYear',        N'FW Start of Year',       4),
    (N'FWEndOfYear',          N'FW End of Year',         4),
    (N'FWYearLabel',          N'FW Year Label',          4),
    (N'FWDayOfYear',          N'FW Day of Year',         4),
    (N'FWWeekNumber',         N'FW Week Number',         4),
    (N'FWPeriodNumber',       N'FW Period Number',       4),
    (N'FWQuarterNumber',      N'FW Quarter Number',      4),
    (N'FWWeekInQuarterNumber',N'FW Week in Quarter Number',4),
    (N'FWMonthNumber',        N'FW Month Number',        4),
    (N'FWQuarterIndex',       N'FW Quarter Index',       4),
    (N'FWMonthIndex',         N'FW Month Index',         4),
    (N'FWWeekDayNumber',      N'FW Week Day Number',     4),
    (N'FWWeekDayNameShort',   N'FW Week Day Name Short', 4),
    (N'FWStartOfWeek',        N'FW Start of Week',       4),
    (N'FWEndOfWeek',          N'FW End of Week',         4),
    (N'FWIsWorkingDay',       N'FW Is Working Day',      4),
    (N'FWDayType',            N'FW Day Type',            4),
    (N'FWStartOfMonth',       N'FW Start of Month',      4),
    (N'FWEndOfMonth',         N'FW End of Month',        4),
    (N'FWDayOfMonth',         N'FW Day of Month',        4),
    (N'FWStartOfQuarter',     N'FW Start of Quarter',    4),
    (N'FWEndOfQuarter',       N'FW End of Quarter',      4),
    (N'FWDayOfQuarter',       N'FW Day of Quarter',      4),
    (N'FWWeekIndex',          N'FW Week Index',          4),
    (N'FWQuarterLabel',       N'FW Quarter Label',       4),
    (N'FWWeekLabel',          N'FW Week Label',          4),
    (N'FWWeekDateRange',      N'FW Week Date Range',     4),
    (N'FWPeriodLabel',        N'FW Period Label',        4),
    (N'FWMonthLabel',         N'FW Month Label',         4),
    (N'FWYearMonthLabel',     N'FW Year Month Label',    4),
    (N'FWWeekOffset',         N'FW Week Offset',         4),
    (N'FWMonthOffset',        N'FW Month Offset',        4),
    (N'FWQuarterOffset',      N'FW Quarter Offset',      4),
    (N'FWMonthDays',          N'FW Month Days',          4),
    (N'FWQuarterDays',        N'FW Quarter Days',        4),
    (N'FWYearDays',           N'FW Year Days',           4),
    (N'FWDatePreviousMonth',  N'FW Date Previous Month', 4),
    (N'FWDatePreviousQuarter',N'FW Date Previous Quarter',4),
    -- Weekly fiscal system label
    (N'WeeklyFiscalSystem',   N'Weekly Fiscal System',   4);

    -- Build dynamic column list one column at a time in Ordinal order.
    -- Variable concatenation in a single SELECT (SELECT @v = @v + ... ORDER BY)
    -- has no guaranteed order, and STRING_AGG / FOR XML ... .value() would
    -- raise the minimum version or require QUOTED_IDENTIFIER ON at deploy time.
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
          AND ((Phase = 1)
            OR (Phase = 2 AND @IncludeISO = 1)
            OR (Phase = 3 AND @IncludeFiscal = 1)
            OR (Phase = 4 AND @IncludeWeeklyFiscal = 1))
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

        -- Constraint names are limited to 128 characters ('PK_' + name + '_Date'
        -- would overflow for long table names and QUOTENAME would return NULL,
        -- silently skipping the key). For names that would not fit, keep the
        -- first 100 characters plus a hash of the full name, so two long names
        -- with the same prefix still get different constraint names.
        DECLARE @pkName sysname = CASE
            WHEN LEN(@ObjName) <= 120 THEN N'PK_' + @ObjName + N'_Date'
            ELSE N'PK_' + LEFT(@ObjName, 100) + N'_'
                 + CONVERT(nvarchar(16), CONVERT(char(16), HASHBYTES('SHA2_256', @ObjName), 2))
                 + N'_Date'
        END;

        -- Replace the table atomically: if the build fails, the existing table
        -- is left untouched. Nest inside a caller's transaction via a savepoint.
        SET @OwnTran = CASE WHEN @@TRANCOUNT = 0 THEN 1 ELSE 0 END;
        IF @OwnTran = 1 BEGIN TRANSACTION;
        ELSE SAVE TRANSACTION usp_DateTable_Output;

        IF OBJECT_ID(@FullName) IS NOT NULL
        BEGIN
            SET @sql = N'DROP TABLE ' + @FullName;
            EXEC sp_executesql @sql;
        END;

        SET @sql = N'SELECT ' + @colList + N' INTO ' + @FullName + N' FROM #usp_DateTable_Dates ORDER BY [Date]';
        EXEC sp_executesql @sql;

        DECLARE @rowCount nvarchar(10) = CAST(@@ROWCOUNT AS nvarchar(10));

        -- Add primary key on the Date column
        DECLARE @pkSQL nvarchar(max) = N'ALTER TABLE ' + @FullName
            + N' ADD CONSTRAINT ' + QUOTENAME(@pkName)
            + N' PRIMARY KEY CLUSTERED ([Date])';
        EXEC sp_executesql @pkSQL;

        IF @OwnTran = 1 COMMIT TRANSACTION;
        SET @OwnTran = NULL; -- output committed; nothing for CATCH to roll back

        PRINT N'Created table ' + @FullName + N' with ' + @rowCount + N' rows.';
    END
    ELSE
    BEGIN
        SET @sql = N'SELECT ' + @colList + N' FROM #usp_DateTable_Dates ORDER BY [Date]';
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
            ROLLBACK TRANSACTION usp_DateTable_Output;
        THROW;
    END CATCH;
END;
