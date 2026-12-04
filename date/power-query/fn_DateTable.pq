/*
    fn_DateTable - Self-contained date dimension table. Combines base calendar, ISO weeks,
        monthly fiscal, and optional weekly fiscal (4-4-5 / 4-5-4 / 5-4-4).

    Single-file alternative to the modular fn_Orchestrate setup.

    Parameters:
    StartDate            : date    — first date in the table
    EndDate              : date    — last date in the table
    AsOfDate             : date    — reference date for all relative offsets
    FiscalStartMonth     : number  — first month of the fiscal year (1-12)
    IncludeWeeklyFiscal  : logical — true to include 4-4-5 weekly fiscal columns
    FirstDayOfWeek       : number  — 0=Sunday .. 6=Saturday (weekly fiscal)
    WeeklyType           : text    — "Last" or "Nearest" (weekly fiscal)
    QuarterWeekType      : text    — "445", "454", or "544" (weekly fiscal)
    TypeStartFiscalYear  : number  — 0=start-year, 1=end-year labeling (weekly fiscal)
    ColumnNamingStyle    : text    — "Spaced" (default) or "PascalCase"

    Returns: complete date dimension table
*/
(
    StartDate as date,
    EndDate as date,
    AsOfDate as date,
    FiscalStartMonth as number,
    IncludeWeeklyFiscal as logical,
    FirstDayOfWeek as number,
    WeeklyType as text,
    QuarterWeekType as text,
    TypeStartFiscalYear as number,
    optional ColumnNamingStyle as text
) as table =>
    let
        // Names and labels are always English (the SQL and Python versions are
        // too); without a culture they would follow the report's locale.
        Culture = "en-US",
        // Shared parameter normalization
        FYStartMonth = List.Max ( { 1, List.Min ( { 12, FiscalStartMonth } ) } ),
        NormWeeklyType =
            if Text.Upper ( Text.Trim ( WeeklyType ) ) = "NEAREST" then
                "Nearest"
            else
                "Last",
        NormQuarterWeekType =
            if List.Contains ( { "445", "454", "544" }, Text.Trim ( QuarterWeekType ) ) then
                Text.Trim ( QuarterWeekType )
            else
                "445",
        // ═══════════════════════════════════════════════════════════════
        // PHASE 1 — BASE CALENDAR
        // ═══════════════════════════════════════════════════════════════
        ExcelEpoch = #date ( 1899, 12, 30 ),
        DayCount =
            if EndDate < StartDate then
                error Error.Record (
                    "Expression.Error",
                    "EndDate (" & Date.ToText ( EndDate, [ Format = "yyyy-MM-dd" ] )
                        & ") must be on or after StartDate ("
                        & Date.ToText ( StartDate, [ Format = "yyyy-MM-dd" ] ) & ")."
                )
            else
                Duration.Days ( EndDate - StartDate ) + 1,
        DateList = List.Dates ( StartDate, DayCount, #duration ( 1, 0, 0, 0 ) ),
        Source = Table.FromColumns ( { DateList }, type table [ Date = date ] ),
        // Core date parts
        AddYear = Table.AddColumn ( Source, "Year", each Date.Year ( [Date] ), Int32.Type ),
        AddMonth = Table.AddColumn ( AddYear, "Month", each Date.Month ( [Date] ), Int32.Type ),
        AddDay = Table.AddColumn ( AddMonth, "Day", each Date.Day ( [Date] ), Int32.Type ),
        AddQuarter = Table.AddColumn (
            AddDay,
            "Quarter",
            each Date.QuarterOfYear ( [Date] ),
            Int32.Type
        ),
        AddDateKey = Table.AddColumn (
            AddQuarter,
            "DateKey",
            each [Year] * 10000 + [Month] * 100 + [Day],
            Int64.Type
        ),
        AddSeqDay = Table.AddColumn (
            AddDateKey,
            "DateSerialNumber",
            each Duration.Days ( [Date] - ExcelEpoch ),
            Int32.Type
        ),
        // Name columns
        AddMonthName = Table.AddColumn (
            AddSeqDay,
            "MonthName",
            each Date.MonthName ( [Date], Culture ),
            type text
        ),
        AddMonthShort = Table.AddColumn (
            AddMonthName,
            "MonthShort",
            each Text.Start ( [MonthName], 3 ),
            type text
        ),
        AddDayName = Table.AddColumn (
            AddMonthShort,
            "DayName",
            each Date.DayOfWeekName ( [Date], Culture ),
            type text
        ),
        AddDayShort = Table.AddColumn (
            AddDayName,
            "DayShort",
            each Text.Start ( [DayName], 3 ),
            type text
        ),
        AddDayOfYear = Table.AddColumn (
            AddDayShort,
            "DayOfYear",
            each Date.DayOfYear ( [Date] ),
            Int32.Type
        ),
        // Composite labels
        AddMonthYear = Table.AddColumn (
            AddDayOfYear,
            "MonthYear",
            each [MonthShort] & " " & Text.From ( [Year] ),
            type text
        ),
        AddMonthYearKey = Table.AddColumn (
            AddMonthYear,
            "MonthYearKey",
            each [Year] * 100 + [Month],
            Int32.Type
        ),
        // BI convenience keys
        AddYearQuarterKey = Table.AddColumn (
            AddMonthYearKey,
            "YearQuarterKey",
            each [Year] * 10 + [Quarter],
            Int32.Type
        ),
        AddQuarterYear = Table.AddColumn (
            AddYearQuarterKey,
            "QuarterYear",
            each "Q" & Text.From ( [Quarter] ) & " " & Text.From ( [Year] ),
            type text
        ),
        // Contiguous indexes
        AddCalMonthIndex = Table.AddColumn (
            AddQuarterYear,
            "CalendarMonthIndex",
            each [Year] * 12 + [Month],
            Int32.Type
        ),
        AddCalQuarterIndex = Table.AddColumn (
            AddCalMonthIndex,
            "CalendarQuarterIndex",
            each [Year] * 4 + [Quarter],
            Int32.Type
        ),
        // DayOfWeek: 0=Sunday .. 6=Saturday
        AddDayOfWeek = Table.AddColumn (
            AddCalQuarterIndex,
            "DayOfWeek",
            each Date.DayOfWeek ( [Date], Day.Sunday ),
            Int32.Type
        ),
        AddIsWeekend = Table.AddColumn (
            AddDayOfWeek,
            "IsWeekend",
            each [DayOfWeek] = 0 or [DayOfWeek] = 6,
            type logical
        ),
        AddIsBusinessDay = Table.AddColumn (
            AddIsWeekend,
            "IsBusinessDay",
            each not [IsWeekend],
            type logical
        ),
        // Month start/end
        AddMonthStartDate = Table.AddColumn (
            AddIsBusinessDay,
            "MonthStartDate",
            each Date.StartOfMonth ( [Date] ),
            type date
        ),
        AddMonthEndDate = Table.AddColumn (
            AddMonthStartDate,
            "MonthEndDate",
            each Date.EndOfMonth ( [Date] ),
            type date
        ),
        // Quarter start/end
        AddQuarterStartDate = Table.AddColumn (
            AddMonthEndDate,
            "QuarterStartDate",
            each Date.StartOfQuarter ( [Date] ),
            type date
        ),
        AddQuarterEndDate = Table.AddColumn (
            AddQuarterStartDate,
            "QuarterEndDate",
            each Date.EndOfQuarter ( [Date] ),
            type date
        ),
        // Boolean flags
        AddIsMonthStart = Table.AddColumn (
            AddQuarterEndDate,
            "IsMonthStart",
            each [Day] = 1,
            type logical
        ),
        AddIsMonthEnd = Table.AddColumn (
            AddIsMonthStart,
            "IsMonthEnd",
            each [Date] = [MonthEndDate],
            type logical
        ),
        AddIsQuarterStart = Table.AddColumn (
            AddIsMonthEnd,
            "IsQuarterStart",
            each [Date] = [QuarterStartDate],
            type logical
        ),
        AddIsQuarterEnd = Table.AddColumn (
            AddIsQuarterStart,
            "IsQuarterEnd",
            each [Date] = [QuarterEndDate],
            type logical
        ),
        AddIsYearStart = Table.AddColumn (
            AddIsQuarterEnd,
            "IsYearStart",
            each [Month] = 1 and [Day] = 1,
            type logical
        ),
        AddIsYearEnd = Table.AddColumn (
            AddIsYearStart,
            "IsYearEnd",
            each [Month] = 12 and [Day] = 31,
            type logical
        ),
        // WeekOfMonth (day-based: days 1-7 = week 1, 8-14 = week 2, ...)
        AddWeekOfMonth = Table.AddColumn (
            AddIsYearEnd,
            "WeekOfMonth",
            each Number.IntegerDivide ( [Day] - 1, 7 ) + 1,
            Int32.Type
        ),
        // --- Calendar week (Sunday-based) ---
        CalWeekRef = #date ( 2000, 1, 2 ),
        AddCalWeekStartDate = Table.AddColumn (
            AddWeekOfMonth,
            "CalendarWeekStartDate",
            each Date.AddDays ( [Date], - [DayOfWeek] ),
            type date
        ),
        AddCalWeekEndDate = Table.AddColumn (
            AddCalWeekStartDate,
            "CalendarWeekEndDate",
            each Date.AddDays ( [CalendarWeekStartDate], 6 ),
            type date
        ),
        AddCalWeekNumber = Table.AddColumn (
            AddCalWeekEndDate,
            "CalendarWeekNumber",
            each
                let
                    jan1 = #date ( [Year], 1, 1 ),
                    jan1DayOfWeek = Date.DayOfWeek ( jan1, Day.Sunday )
                in
                    Number.IntegerDivide ( [DayOfYear] + jan1DayOfWeek - 1, 7 ) + 1,
            Int32.Type
        ),
        AddCalWeekIndex = Table.AddColumn (
            AddCalWeekNumber,
            "CalendarWeekIndex",
            each Number.IntegerDivide (
                Duration.Days ( [CalendarWeekStartDate] - CalWeekRef ), 7
            ),
            Int32.Type
        ),
        AddCalWeekDateRange = Table.AddColumn (
            AddCalWeekIndex,
            "CalendarWeekDateRange",
            each
                Date.ToText ( [CalendarWeekStartDate], [ Format = "MMM dd", Culture = Culture ] )
                    & " - "
                    & Date.ToText ( [CalendarWeekEndDate], [ Format = "MMM dd, yyyy", Culture = Culture ] ),
            type text
        ),
        AsOfDayOfWeek = Date.DayOfWeek ( AsOfDate, Day.Sunday ),
        AsOfCalWeekStart = Date.AddDays ( AsOfDate, - AsOfDayOfWeek ),
        AsOfCalWeekIndex = Number.IntegerDivide (
            Duration.Days ( AsOfCalWeekStart - CalWeekRef ), 7
        ),
        AddCalWeekOffset = Table.AddColumn (
            AddCalWeekDateRange,
            "CalendarWeekOffset",
            each [CalendarWeekIndex] - AsOfCalWeekIndex,
            Int32.Type
        ),
        // Next/Previous Business Day via lookup join
        BizDayLookup =
            let
                Lookup = List.Transform (
                    DateList,
                    each
                        let
                            d = _,
                            dow = Date.DayOfWeek ( d, Day.Sunday ),
                            nextOff =
                                if dow = 5 then
                                    3                                                              // Friday -> Monday
                                else if dow = 6 then
                                    2                                                              // Saturday -> Monday
                                else
                                    1,                                                             // Sun-Thu -> next day
                            prevOff =
                                if dow = 0 then
                                    2                                                              // Sunday -> Friday
                                else if dow = 1 then
                                    3                                                              // Monday -> Friday
                                else
                                    1                                                              // Tue-Sat -> prev day
                        in
                            [
                                Date   = d,
                                NextBD = Date.AddDays ( d, nextOff ),
                                PrevBD = Date.AddDays ( d, - prevOff )
                            ]
                ),
                Tbl = Table.FromRecords (
                    Lookup,
                    type table [ Date = date, NextBD = date, PrevBD = date ]
                )
            in
                Table.Buffer ( Tbl ),
        AddNextBizDay = Table.NestedJoin (
            AddCalWeekOffset,
            { "Date" },
            BizDayLookup,
            { "Date" },
            "_BD",
            JoinKind.LeftOuter
        ),
        ExpandBizDay = Table.ExpandTableColumn ( AddNextBizDay, "_BD", { "NextBD", "PrevBD" } ),
        RenameBizDay = Table.RenameColumns (
            ExpandBizDay,
            { { "NextBD", "NextBusinessDay" }, { "PrevBD", "PreviousBusinessDay" } }
        ),
        // As-of relative columns
        AsOfQuarter = Date.QuarterOfYear ( AsOfDate ),
        AsOfCalMonthIndex = Date.Year ( AsOfDate ) * 12 + Date.Month ( AsOfDate ),
        AsOfCalQuarterIndex = Date.Year ( AsOfDate ) * 4 + AsOfQuarter,
        AddIsToday = Table.AddColumn (
            RenameBizDay,
            "IsToday",
            each [Date] = AsOfDate,
            type logical
        ),
        AddIsCurrentYear = Table.AddColumn (
            AddIsToday,
            "IsCurrentYear",
            each [Year] = Date.Year ( AsOfDate ),
            type logical
        ),
        AddIsCurrentMonth = Table.AddColumn (
            AddIsCurrentYear,
            "IsCurrentMonth",
            each [Year] = Date.Year ( AsOfDate ) and [Month] = Date.Month ( AsOfDate ),
            type logical
        ),
        AddIsCurrentQuarter = Table.AddColumn (
            AddIsCurrentMonth,
            "IsCurrentQuarter",
            each [Year] = Date.Year ( AsOfDate ) and [Quarter] = AsOfQuarter,
            type logical
        ),
        AddCurrentDayOffset = Table.AddColumn (
            AddIsCurrentQuarter,
            "CurrentDayOffset",
            each Duration.Days ( [Date] - AsOfDate ),
            Int32.Type
        ),
        AddYearOffset = Table.AddColumn (
            AddCurrentDayOffset,
            "YearOffset",
            each [Year] - Date.Year ( AsOfDate ),
            Int32.Type
        ),
        AddCalMonthOffset = Table.AddColumn (
            AddYearOffset,
            "CalendarMonthOffset",
            each [CalendarMonthIndex] - AsOfCalMonthIndex,
            Int32.Type
        ),
        AddCalQuarterOffset = Table.AddColumn (
            AddCalMonthOffset,
            "CalendarQuarterOffset",
            each [CalendarQuarterIndex] - AsOfCalQuarterIndex,
            Int32.Type
        ),
        // --- Year boundary dates ---
        AddYearStartDate = Table.AddColumn (
            AddCalQuarterOffset, "YearStartDate",
            each #date ( [Year], 1, 1 ), type date
        ),
        AddYearEndDate = Table.AddColumn (
            AddYearStartDate, "YearEndDate",
            each #date ( [Year], 12, 31 ), type date
        ),
        // --- Period duration ---
        AddMonthDays = Table.AddColumn (
            AddYearEndDate, "MonthDays",
            each Duration.Days ( [MonthEndDate] - [MonthStartDate] ) + 1, Int32.Type
        ),
        AddQuarterDays = Table.AddColumn (
            AddMonthDays, "QuarterDays",
            each Duration.Days ( [QuarterEndDate] - [QuarterStartDate] ) + 1, Int32.Type
        ),
        AddYearDays = Table.AddColumn (
            AddQuarterDays, "YearDays",
            each Duration.Days ( [YearEndDate] - [YearStartDate] ) + 1, Int32.Type
        ),
        AddDayOfQuarter = Table.AddColumn (
            AddYearDays, "DayOfQuarter",
            each Duration.Days ( [Date] - [QuarterStartDate] ) + 1, Int32.Type
        ),
        // --- DatePrevious ---
        AddDatePreviousWeek = Table.AddColumn (
            AddDayOfQuarter, "DatePreviousWeek",
            each Date.AddDays ( [Date], -7 ), type date
        ),
        AddDatePreviousMonth = Table.AddColumn (
            AddDatePreviousWeek, "DatePreviousMonth",
            each if [Date] = [MonthEndDate] then Date.EndOfMonth ( Date.AddMonths ( [Date], -1 ) )
                 else let p = Date.AddMonths ( [Date], -1 ), pe = Date.EndOfMonth ( p )
                      in if [Day] > Date.Day ( pe ) then pe else p,
            type date
        ),
        AddDatePreviousQuarter = Table.AddColumn (
            AddDatePreviousMonth, "DatePreviousQuarter",
            each if [Date] = [MonthEndDate] then Date.EndOfMonth ( Date.AddMonths ( [Date], -3 ) )
                 else let p = Date.AddMonths ( [Date], -3 ), pe = Date.EndOfMonth ( p )
                      in if [Day] > Date.Day ( pe ) then pe else p,
            type date
        ),
        AddDatePreviousYear = Table.AddColumn (
            AddDatePreviousQuarter, "DatePreviousYear",
            each if [Date] = [MonthEndDate] then Date.EndOfMonth ( Date.AddMonths ( [Date], -12 ) )
                 else let p = Date.AddMonths ( [Date], -12 ), pe = Date.EndOfMonth ( p )
                      in if [Day] > Date.Day ( pe ) then pe else p,
            type date
        ),
        T_Calendar = AddDatePreviousYear,
        // ═══════════════════════════════════════════════════════════════
        // PHASE 2 — ISO WEEKS
        // ═══════════════════════════════════════════════════════════════
        // Monday of ISO week 1 in year 2000; any Monday works as an anchor
        ISOWeekRef = #date ( 2000, 1, 3 ),
        AsOfWeekday = Date.DayOfWeek ( AsOfDate, Day.Monday ),
        AsOfWeekStart = Date.AddDays ( AsOfDate, - AsOfWeekday ),
        AsOfISOYearWeekIndex = Number.IntegerDivide (
            Duration.Days ( AsOfWeekStart - ISOWeekRef ),
            7
        ),
        AddISOWeekNumber = Table.AddColumn (
            T_Calendar,
            "ISOWeekNumber",
            each
                let
                    thursday = Date.AddDays ( [Date], 3 - Date.DayOfWeek ( [Date], Day.Monday ) ),
                    jan4 = #date ( Date.Year ( thursday ), 1, 4 ),
                    jan4Monday = Date.AddDays ( jan4, - Date.DayOfWeek ( jan4, Day.Monday ) ),
                    weekNum = Number.IntegerDivide ( Duration.Days ( [Date] - jan4Monday ), 7 ) + 1
                in
                    weekNum,
            Int32.Type
        ),
        AddISOYear = Table.AddColumn (
            AddISOWeekNumber,
            "ISOYear",
            each
                let
                    thursday = Date.AddDays ( [Date], 3 - Date.DayOfWeek ( [Date], Day.Monday ) )
                in
                    Date.Year ( thursday ),
            Int32.Type
        ),
        AddISOWeekStartDate = Table.AddColumn (
            AddISOYear,
            "ISOWeekStartDate",
            each Date.AddDays ( [Date], - Date.DayOfWeek ( [Date], Day.Monday ) ),
            type date
        ),
        AddISOWeekEndDate = Table.AddColumn (
            AddISOWeekStartDate,
            "ISOWeekEndDate",
            each Date.AddDays ( [ISOWeekStartDate], 6 ),
            type date
        ),
        AddISOYearWeekIndex = Table.AddColumn (
            AddISOWeekEndDate,
            "ISOYearWeekIndex",
            each Number.IntegerDivide ( Duration.Days ( [ISOWeekStartDate] - ISOWeekRef ), 7 ),
            Int32.Type
        ),
        AddISOWeekOffset = Table.AddColumn (
            AddISOYearWeekIndex,
            "ISOWeekOffset",
            each [ISOYearWeekIndex] - AsOfISOYearWeekIndex,
            Int32.Type
        ),
        AddISOWeekDateRange = Table.AddColumn (
            AddISOWeekOffset,
            "ISOWeekDateRange",
            each
                Date.ToText ( [ISOWeekStartDate], [ Format = "MMM dd", Culture = Culture ] )
                    & " - "
                    & Date.ToText ( [ISOWeekEndDate], [ Format = "MMM dd, yyyy", Culture = Culture ] ),
            type text
        ),
        // ═══════════════════════════════════════════════════════════════
        // PHASE 3 — MONTHLY FISCAL
        // ═══════════════════════════════════════════════════════════════
        FYEndAdd = if FYStartMonth = 1 then 0 else 1,
        AddFiscalYearStartYear = Table.AddColumn (
            AddISOWeekDateRange,
            "FiscalYearStartYear",
            each if [Month] >= FYStartMonth then [Year] else [Year] - 1,
            Int32.Type
        ),
        AddFiscalMonthNumber = Table.AddColumn (
            AddFiscalYearStartYear,
            "FiscalMonthNumber",
            each Number.Mod ( [Month] - FYStartMonth + 12, 12 ) + 1,
            Int32.Type
        ),
        AddFiscalQuarterNumber = Table.AddColumn (
            AddFiscalMonthNumber,
            "FiscalQuarterNumber",
            each Number.IntegerDivide ( [FiscalMonthNumber] - 1, 3 ) + 1,
            Int32.Type
        ),
        AddFiscalYear = Table.AddColumn (
            AddFiscalQuarterNumber,
            "FiscalYear",
            each [FiscalYearStartYear] + FYEndAdd,
            Int32.Type
        ),
        AddFiscalYearRange = Table.AddColumn (
            AddFiscalYear,
            "FiscalYearRange",
            each
                if FYStartMonth = 1 then
                    Text.From ( [FiscalYearStartYear] )
                else
                    Text.From ( [FiscalYearStartYear] ) & "-" & Text.From ( [FiscalYear] ),
            type text
        ),
        AddFiscalYearLabel = Table.AddColumn (
            AddFiscalYearRange,
            "FiscalYearLabel",
            each "FY " & Text.From ( [FiscalYear] ),
            type text
        ),
        AddFiscalQuarterLabel = Table.AddColumn (
            AddFiscalYearLabel,
            "FiscalQuarterLabel",
            each "Q" & Text.From ( [FiscalQuarterNumber] ) & " FY" & Text.From ( [FiscalYear] ),
            type text
        ),
        AddFiscalMonthName = Table.AddColumn (
            AddFiscalQuarterLabel,
            "FiscalMonthName",
            each Date.MonthName ( [Date], Culture ),
            type text
        ),
        AddFiscalMonthShort = Table.AddColumn (
            AddFiscalMonthName,
            "FiscalMonthShort",
            each Text.Start ( [FiscalMonthName], 3 ),
            type text
        ),
        AddFiscalMonthIndex = Table.AddColumn (
            AddFiscalMonthShort,
            "FiscalMonthIndex",
            each [FiscalYearStartYear] * 12 + [FiscalMonthNumber],
            Int32.Type
        ),
        AddFiscalQuarterIndex = Table.AddColumn (
            AddFiscalMonthIndex,
            "FiscalQuarterIndex",
            each [FiscalYearStartYear] * 4 + [FiscalQuarterNumber],
            Int32.Type
        ),
        AddFiscalYearStartDate = Table.AddColumn (
            AddFiscalQuarterIndex,
            "FiscalYearStartDate",
            each #date ( [FiscalYearStartYear], FYStartMonth, 1 ),
            type date
        ),
        AddFiscalYearEndDate = Table.AddColumn (
            AddFiscalYearStartDate,
            "FiscalYearEndDate",
            each Date.AddDays ( Date.AddYears ( [FiscalYearStartDate], 1 ), - 1 ),
            type date
        ),
        AddFiscalQuarterStartDate = Table.AddColumn (
            AddFiscalYearEndDate,
            "FiscalQuarterStartDate",
            each
                let
                    monthsToAdd = ( [FiscalQuarterNumber] - 1 ) * 3,
                    rawMonth    = FYStartMonth + monthsToAdd,
                    qYear       = [FiscalYearStartYear] + Number.IntegerDivide ( rawMonth - 1, 12 ),
                    qMonth      = Number.Mod ( rawMonth - 1, 12 ) + 1
                in
                    #date ( qYear, qMonth, 1 ),
            type date
        ),
        AddFiscalQuarterEndDate = Table.AddColumn (
            AddFiscalQuarterStartDate,
            "FiscalQuarterEndDate",
            each Date.AddDays ( Date.AddMonths ( [FiscalQuarterStartDate], 3 ), - 1 ),
            type date
        ),
        AddIsFiscalYearStart = Table.AddColumn (
            AddFiscalQuarterEndDate,
            "IsFiscalYearStart",
            each [Date] = [FiscalYearStartDate],
            type logical
        ),
        AddIsFiscalYearEnd = Table.AddColumn (
            AddIsFiscalYearStart,
            "IsFiscalYearEnd",
            each [Date] = [FiscalYearEndDate],
            type logical
        ),
        AddIsFiscalQuarterStart = Table.AddColumn (
            AddIsFiscalYearEnd,
            "IsFiscalQuarterStart",
            each [Date] = [FiscalQuarterStartDate],
            type logical
        ),
        AddIsFiscalQuarterEnd = Table.AddColumn (
            AddIsFiscalQuarterStart,
            "IsFiscalQuarterEnd",
            each [Date] = [FiscalQuarterEndDate],
            type logical
        ),
        AsOfFiscalYearStartYear =
            if Date.Month ( AsOfDate ) >= FYStartMonth then
                Date.Year ( AsOfDate )
            else
                Date.Year ( AsOfDate ) - 1,
        AsOfFiscalMonthNumber = Number.Mod ( Date.Month ( AsOfDate ) - FYStartMonth + 12, 12 ) + 1,
        AsOfFiscalQuarterNumber = Number.IntegerDivide ( AsOfFiscalMonthNumber - 1, 3 ) + 1,
        AsOfFiscalMonthIndex = AsOfFiscalYearStartYear * 12 + AsOfFiscalMonthNumber,
        AsOfFiscalQuarterIndex = AsOfFiscalYearStartYear * 4 + AsOfFiscalQuarterNumber,
        AddFiscalMonthOffset = Table.AddColumn (
            AddIsFiscalQuarterEnd,
            "FiscalMonthOffset",
            each [FiscalMonthIndex] - AsOfFiscalMonthIndex,
            Int32.Type
        ),
        AddFiscalQuarterOffset = Table.AddColumn (
            AddFiscalMonthOffset,
            "FiscalQuarterOffset",
            each [FiscalQuarterIndex] - AsOfFiscalQuarterIndex,
            Int32.Type
        ),
        AddFiscalQuarterDays = Table.AddColumn (
            AddFiscalQuarterOffset, "FiscalQuarterDays",
            each Duration.Days ( [FiscalQuarterEndDate] - [FiscalQuarterStartDate] ) + 1, Int32.Type
        ),
        AddFiscalYearDays = Table.AddColumn (
            AddFiscalQuarterDays, "FiscalYearDays",
            each Duration.Days ( [FiscalYearEndDate] - [FiscalYearStartDate] ) + 1, Int32.Type
        ),
        AddFiscalDayOfQuarter = Table.AddColumn (
            AddFiscalYearDays, "FiscalDayOfQuarter",
            each Duration.Days ( [Date] - [FiscalQuarterStartDate] ) + 1, Int32.Type
        ),
        AddFiscalDayOfYear = Table.AddColumn (
            AddFiscalDayOfQuarter, "FiscalDayOfYear",
            each Duration.Days ( [Date] - [FiscalYearStartDate] ) + 1, Int32.Type
        ),
        AsOfFiscalYear = AsOfFiscalYearStartYear + FYEndAdd,
        AddFiscalYearOffset = Table.AddColumn (
            AddFiscalDayOfYear, "FiscalYearOffset",
            each [FiscalYear] - AsOfFiscalYear, Int32.Type
        ),
        // ═══════════════════════════════════════════════════════════════
        // PHASE 4 — WEEKLY FISCAL (conditional)
        // ═══════════════════════════════════════════════════════════════
        T4 =
            if IncludeWeeklyFiscal then
                let
                    FDOW = Number.Mod ( Number.Mod ( FirstDayOfWeek, 7 ) + 7, 7 ),   // 0..6 even for negative input
                    WType = NormWeeklyType,
                    QWT = NormQuarterWeekType,
                    TSY = if TypeStartFiscalYear = 0 then 0 else 1,
                    W1 = Number.FromText ( Text.At ( QWT, 0 ) ),
                    W2 = Number.FromText ( Text.At ( QWT, 1 ) ),
                    W3 = 13 - W1 - W2,
                    // Weekday number (1..7) relative to FirstDayOfWeek
                    WeekdayNum = ( d as date ) as number =>
                        let
                            sun0 = Date.DayOfWeek ( d, Day.Sunday ),
                            pos0 = Number.Mod ( sun0 - FDOW + 7, 7 )
                        in
                            pos0 + 1,
                    // 53-week ("long") fiscal year test (371 days vs 364). Single
                    // home for the 53-week threshold; used by the length helpers below.
                    FWIsLongYear = ( fwStartOfYear as date, fwEndOfYear as date ) as logical =>
                        Duration.Days ( fwEndOfYear - fwStartOfYear ) >= 370,
                    // Days in a fiscal month from the 4-4-5 pattern (base weeks per
                    // month-in-quarter plus one extra week for month 3 of Q4 in a
                    // 53-week year). Single source of truth shared by the boundaries,
                    // FWMonthDays, and the labels. Mirrors usp_DateTable Pass 6.
                    FWMonthLengthDays = ( fwMonthNumber as number, fwQuarterNumber as number, is53 as logical ) as number =>
                        let
                            r     = Number.Mod ( fwMonthNumber, 3 ),
                            base  = if r = 1 then W1 else if r = 2 then W2 else W3,
                            extra = if r = 0 and fwQuarterNumber = 4 and is53 then 1 else 0
                        in
                            ( base + extra ) * 7,
                    // Days in a fiscal quarter (13 weeks, +1 for Q4 of a 53-week year)
                    FWQuarterLengthDays = ( fwQuarterNumber as number, is53 as logical ) as number =>
                        ( 13 + ( if fwQuarterNumber = 4 and is53 then 1 else 0 ) ) * 7,
                    // Fiscal year start date for a given FW year number
                    FYBoundaryStart = ( fwYearNumber as number ) as date =>
                        let
                            offsetFY = if FYStartMonth > 1 then 1 else 0,
                            startCalYear = fwYearNumber - ( offsetFY * TSY ),
                            firstDayOfMonth = #date ( startCalYear, FYStartMonth, 1 ),
                            dow = WeekdayNum ( firstDayOfMonth ),
                            offset =
                                if WType = "Last" then
                                    1 - dow
                                else if dow >= 5 then
                                    8 - dow
                                else
                                    1 - dow
                        in
                            Date.AddDays ( firstDayOfMonth, offset ),
                    // Build bounds table: FW year -> (start, end). Must cover every
                    // table date, the FW year BEFORE the first one in the table
                    // (Q1 rows read its 52/53-week length for FWDatePreviousMonth/
                    // Quarter; with a Nov/Dec start and start-year labels, January
                    // rows are already in FW year Year(StartDate) - 1), and the
                    // as-of date's FW year (offsets are measured from it even when
                    // it is outside the table). Limited to FW years 3..9997 like
                    // usp_DateTable and the Python generator.
                    FWStartYear = List.Max ( { 3, List.Min ( { Date.Year ( StartDate ), Date.Year ( AsOfDate ) } ) - 2 } ),
                    FWEndYear = List.Min ( { 9997, List.Max ( { Date.Year ( EndDate ), Date.Year ( AsOfDate ) } ) + 1 } ),
                    YearList = { FWStartYear .. FWEndYear },
                    BoundsTable = List.Transform (
                        YearList,
                        each
                            let
                                y     = _,
                                s     = FYBoundaryStart ( y ),
                                nextS = FYBoundaryStart ( y + 1 ),
                                e     = Date.AddDays ( nextS, - 1 )
                            in
                                [ FWYear = y, FWStart = s, FWEnd = e ]
                    ),
                    // FW year number (as text) -> bounds record, for O(1) lookups
                    BoundsByYear = Record.FromList ( BoundsTable, List.Transform ( YearList, Text.From ) ),
                    BoundsOf = ( fwYear as number ) as nullable record =>
                        Record.FieldOrDefault ( BoundsByYear, Text.From ( fwYear ), null ),
                    // Every table date must fall in a computed FW year (3..9997). Raise one
                    // clear error otherwise (as the Python generator does), instead of null FW
                    // years and a cell error in every weekly fiscal column.
                    FirstUncoveredDate =
                        if List.IsEmpty ( BoundsTable ) or StartDate < BoundsTable{0}[FWStart] then
                            StartDate
                        else if EndDate > List.Last ( BoundsTable )[FWEnd] then
                            List.Max ( { StartDate, Date.AddDays ( List.Last ( BoundsTable )[FWEnd], 1 ) } )
                        else
                            null,
                    CheckedInput =
                        if FirstUncoveredDate = null then
                            AddFiscalYearOffset
                        else
                            error Error.Record (
                                "Expression.Error",
                                "Weekly fiscal columns cover fiscal years 3-9997 only; "
                                    & Date.ToText ( FirstUncoveredDate, [ Format = "yyyy-MM-dd" ] )
                                    & " is outside them. Narrow the date range or disable weekly fiscal."
                            ),
                    // Date-to-FWYear lookup via hash join
                    DateToFWYear = Table.Buffer (
                        let
                            Expanded = List.Transform (
                                List.Select ( BoundsTable, each [FWEnd] >= StartDate and [FWStart] <= EndDate ),
                                each
                                    let
                                        b = _,
                                        days = Duration.Days ( b[FWEnd] - b[FWStart] ) + 1,
                                        dates = List.Dates (
                                            b[FWStart],
                                            days,
                                            #duration ( 1, 0, 0, 0 )
                                        )
                                    in
                                        List.Transform (
                                            dates,
                                            each [
                                                Date    = _,
                                                FWYear  = b[FWYear],
                                                FWStart = b[FWStart],
                                                FWEnd   = b[FWEnd]
                                            ]
                                        )
                            ),
                            Flat = List.Combine ( Expanded )
                        in
                            Table.FromRecords (
                                Flat,
                                type table [
                                    Date    = date,
                                    FWYear  = Int32.Type,
                                    FWStart = date,
                                    FWEnd   = date
                                ]
                            )
                    ),
                    JoinFWYear = Table.NestedJoin (
                        CheckedInput,
                        { "Date" },
                        DateToFWYear,
                        { "Date" },
                        "_FW",
                        JoinKind.LeftOuter
                    ),
                    ExpandFWYear = Table.ExpandTableColumn (
                        JoinFWYear,
                        "_FW",
                        { "FWYear", "FWStart", "FWEnd" }
                    ),
                    AddFWYearNumber = Table.RenameColumns (
                        ExpandFWYear,
                        {
                            { "FWYear", "FWYearNumber" },
                            { "FWStart", "FWStartOfYear" },
                            { "FWEnd", "FWEndOfYear" }
                        }
                    ),
                    AddFWYearLabel = Table.AddColumn (
                        AddFWYearNumber,
                        "FWYearLabel",
                        each "FY " & Text.From ( [FWYearNumber] ),
                        type text
                    ),
                    // Day/week within fiscal year
                    AddFWDayOfYear = Table.AddColumn (
                        AddFWYearLabel,
                        "FWDayOfYear",
                        each Duration.Days ( [Date] - [FWStartOfYear] ) + 1,
                        Int32.Type
                    ),
                    AddFWWeekNumber = Table.AddColumn (
                        AddFWDayOfYear,
                        "FWWeekNumber",
                        each Number.IntegerDivide ( [FWDayOfYear] - 1, 7 ) + 1,
                        Int32.Type
                    ),
                    // Period (13 x 4-week periods, week 53+ -> period 13)
                    AddFWPeriodNumber = Table.AddColumn (
                        AddFWWeekNumber,
                        "FWPeriodNumber",
                        each
                            if [FWWeekNumber] > 52 then
                                13
                            else
                                Number.IntegerDivide ( [FWWeekNumber] + 3, 4 ),
                        Int32.Type
                    ),
                    // Quarter (4 x 13-week quarters, week 53+ -> Q4)
                    AddFWQuarterNumber = Table.AddColumn (
                        AddFWPeriodNumber,
                        "FWQuarterNumber",
                        each
                            if [FWWeekNumber] > 52 then
                                4
                            else
                                Number.IntegerDivide ( [FWWeekNumber] + 12, 13 ),
                        Int32.Type
                    ),
                    // Week in quarter
                    AddFWWeekInQuarterNumber = Table.AddColumn (
                        AddFWQuarterNumber,
                        "FWWeekInQuarterNumber",
                        each
                            if [FWWeekNumber] > 52 then
                                14
                            else
                                [FWWeekNumber] - 13 * ( [FWQuarterNumber] - 1 ),
                        Int32.Type
                    ),
                    // Month within fiscal year (based on 4-4-5 pattern)
                    AddFWMonthNumber = Table.AddColumn (
                        AddFWWeekInQuarterNumber,
                        "FWMonthNumber",
                        each
                            let
                                wiq = [FWWeekInQuarterNumber],
                                monthInQ =
                                    if wiq <= W1 then
                                        1
                                    else if wiq <= ( W1 + W2 ) then
                                        2
                                    else
                                        3
                            in
                                ( [FWQuarterNumber] - 1 ) * 3 + monthInQ,
                        Int32.Type
                    ),
                    // Contiguous indexes
                    AddFWQuarterIndex = Table.AddColumn (
                        AddFWMonthNumber,
                        "FWQuarterIndex",
                        each [FWYearNumber] * 4 - 1 + [FWQuarterNumber],
                        Int32.Type
                    ),
                    AddFWMonthIndex = Table.AddColumn (
                        AddFWQuarterIndex,
                        "FWMonthIndex",
                        each [FWYearNumber] * 12 - 1 + [FWMonthNumber],
                        Int32.Type
                    ),
                    // Weekday relative to first_day_of_week (1..7)
                    AddFWWeekDayNumber = Table.AddColumn (
                        AddFWMonthIndex,
                        "FWWeekDayNumber",
                        each WeekdayNum ( [Date] ),
                        Int32.Type
                    ),
                    AddFWWeekDayNameShort = Table.AddColumn (
                        AddFWWeekDayNumber,
                        "FWWeekDayNameShort",
                        each Text.Start ( Date.DayOfWeekName ( [Date], Culture ), 3 ),
                        type text
                    ),
                    // Week start/end (relative to first_day_of_week)
                    AddFWStartOfWeek = Table.AddColumn (
                        AddFWWeekDayNameShort,
                        "FWStartOfWeek",
                        each Date.AddDays ( [Date], - ( [FWWeekDayNumber] - 1 ) ),
                        type date
                    ),
                    AddFWEndOfWeek = Table.AddColumn (
                        AddFWStartOfWeek,
                        "FWEndOfWeek",
                        each Date.AddDays ( [FWStartOfWeek], 6 ),
                        type date
                    ),
                    // Working day (Mon-Fri)
                    AddFWIsWorkingDay = Table.AddColumn (
                        AddFWEndOfWeek,
                        "FWIsWorkingDay",
                        each
                            let
                                dow = Date.DayOfWeek ( [Date], Day.Monday )
                            in
                                dow >= 0 and dow <= 4,
                        type logical
                    ),
                    AddFWDayType = Table.AddColumn (
                        AddFWIsWorkingDay,
                        "FWDayType",
                        each if [FWIsWorkingDay] then "Working Day" else "Non-Working Day",
                        type text
                    ),
                    // FW Month / Quarter day-of-period + boundaries (arithmetic).
                    // Derived from the 4-4-5 week pattern, NOT a MIN/MAX over the
                    // dates present in the table - a group MIN/MAX clips the leading
                    // and trailing partial fiscal period to the table edge. The
                    // arithmetic form is correct for any range and equals the group
                    // result for fully-present interior periods. Mirrors usp_DateTable
                    // Pass 4 (start) and Pass 6b (end).
                    AddFWDayOfMonth = Table.AddColumn (
                        AddFWDayType,
                        "FWDayOfMonth",
                        each
                            let
                                wiq         = [FWWeekInQuarterNumber],
                                weeksBefore = if wiq <= W1 then 0 else if wiq <= ( W1 + W2 ) then W1 else W1 + W2
                            in
                                ( ( wiq - weeksBefore ) - 1 ) * 7 + [FWWeekDayNumber],
                        Int32.Type
                    ),
                    AddFWStartOfMonth = Table.AddColumn (
                        AddFWDayOfMonth,
                        "FWStartOfMonth",
                        each Date.AddDays ( [Date], - ( [FWDayOfMonth] - 1 ) ),
                        type date
                    ),
                    AddFWEndOfMonth = Table.AddColumn (
                        AddFWStartOfMonth,
                        "FWEndOfMonth",
                        each Date.AddDays (
                            [FWStartOfMonth],
                            FWMonthLengthDays (
                                [FWMonthNumber],
                                [FWQuarterNumber],
                                FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] )
                            ) - 1
                        ),
                        type date
                    ),
                    AddFWDayOfQuarter = Table.AddColumn (
                        AddFWEndOfMonth,
                        "FWDayOfQuarter",
                        each ( [FWWeekInQuarterNumber] - 1 ) * 7 + [FWWeekDayNumber],
                        Int32.Type
                    ),
                    AddFWStartOfQuarter = Table.AddColumn (
                        AddFWDayOfQuarter,
                        "FWStartOfQuarter",
                        each Date.AddDays ( [Date], - ( [FWDayOfQuarter] - 1 ) ),
                        type date
                    ),
                    AddFWEndOfQuarter = Table.AddColumn (
                        AddFWStartOfQuarter,
                        "FWEndOfQuarter",
                        each Date.AddDays (
                            [FWStartOfQuarter],
                            FWQuarterLengthDays (
                                [FWQuarterNumber],
                                FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] )
                            ) - 1
                        ),
                        type date
                    ),
                    // Global week index anchor: Excel epoch + FDOW for week boundary alignment
                    FirstWeekReference = Date.AddDays ( #date ( 1900, 12, 30 ), FDOW ),
                    // Floor division: Number.IntegerDivide truncates toward zero, which
                    // mis-numbers weeks before FirstWeekReference (pre-1901 dates).
                    AddFWWeekIndex = Table.AddColumn (
                        AddFWEndOfQuarter,
                        "FWWeekIndex",
                        each Number.RoundDown ( Duration.Days ( [Date] - FirstWeekReference ) / 7 ) + 1,
                        Int32.Type
                    ),
                    // Labels
                    AddFWQuarterLabel = Table.AddColumn (
                        AddFWWeekIndex,
                        "FWQuarterLabel",
                        each "FQ"
                            & Text.From ( [FWQuarterNumber] )
                            & " - "
                            & Text.From ( [FWYearNumber] ),
                        type text
                    ),
                    AddFWWeekLabel = Table.AddColumn (
                        AddFWQuarterLabel,
                        "FWWeekLabel",
                        each "FW"
                            & Text.PadStart ( Text.From ( [FWWeekNumber] ), 2, "0" )
                            & " - "
                            & Text.From ( [FWYearNumber] ),
                        type text
                    ),
                    AddFWPeriodLabel = Table.AddColumn (
                        AddFWWeekLabel,
                        "FWPeriodLabel",
                        each "P"
                            & Text.PadStart ( Text.From ( [FWPeriodNumber] ), 2, "0" )
                            & " - "
                            & Text.From ( [FWYearNumber] ),
                        type text
                    ),
                    // FWMonthLabel: name the calendar month containing the fiscal
                    // month's true midpoint (length / 2), not a fixed +14 days. A +14
                    // offset lands in the first third of a 5-week month and can
                    // mislabel it.
                    AddFWMonthLabel = Table.AddColumn (
                        AddFWPeriodLabel,
                        "FWMonthLabel",
                        each
                            let
                                is53 = FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] ),
                                mid  = Date.AddDays ( [FWStartOfMonth], Number.IntegerDivide ( FWMonthLengthDays ( [FWMonthNumber], [FWQuarterNumber], is53 ), 2 ) )
                            in
                                "FM " & Text.Start ( Date.MonthName ( mid, Culture ), 3 ) & " - " & Text.From ( [FWYearNumber] ),
                        type text
                    ),
                    AddFWYearMonthLabel = Table.AddColumn (
                        AddFWMonthLabel,
                        "FWYearMonthLabel",
                        each
                            let
                                is53 = FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] ),
                                mid  = Date.AddDays ( [FWStartOfMonth], Number.IntegerDivide ( FWMonthLengthDays ( [FWMonthNumber], [FWQuarterNumber], is53 ), 2 ) )
                            in
                                "FM "
                                    & Text.Start ( Date.MonthName ( mid, Culture ), 3 )
                                    & " "
                                    & Text.From ( Date.Year ( mid ) ),
                        type text
                    ),
                    // Offsets relative to as-of
                    AsOfFWYearWeekIndex =
                        let
                            ref = FirstWeekReference
                        in
                            Number.RoundDown ( Duration.Days ( AsOfDate - ref ) / 7 ) + 1,
                    // The bounds include the as-of date's FW year, except past the
                    // supported range (e.g. AsOfDate = 9999-12-31): then it is null
                    // and FWMonthOffset/FWQuarterOffset are null, as in usp_DateTable
                    // (a calendar-year fallback measured from the wrong year's start).
                    AsOfFWYearNumber =
                        let
                            match = List.Select (
                                BoundsTable,
                                each AsOfDate >= [FWStart] and AsOfDate <= [FWEnd]
                            )
                        in
                            if List.Count ( match ) > 0 then match{0}[FWYear] else null,
                    AsOfFWStartOfYear =
                        if AsOfFWYearNumber = null then null else BoundsOf ( AsOfFWYearNumber )[FWStart],
                    AsOfDayOfYear = Duration.Days ( AsOfDate - AsOfFWStartOfYear ) + 1,
                    AsOfWeek = Number.IntegerDivide ( AsOfDayOfYear - 1, 7 ) + 1,
                    AsOfFWQuarter =
                        if AsOfWeek > 52 then
                            4
                        else
                            Number.IntegerDivide ( AsOfWeek + 12, 13 ),
                    AsOfWeekInQ =
                        if AsOfWeek > 52 then
                            14
                        else
                            AsOfWeek - 13 * ( AsOfFWQuarter - 1 ),
                    AsOfMonthInQ =
                        if AsOfWeekInQ <= W1 then
                            1
                        else if AsOfWeekInQ <= ( W1 + W2 ) then
                            2
                        else
                            3,
                    AsOfFWMonth = ( AsOfFWQuarter - 1 ) * 3 + AsOfMonthInQ,
                    // (lazy: the as-of week/month helpers above are only evaluated when
                    // the as-of FW year exists)
                    AsOfFWYearMonthIndex =
                        if AsOfFWYearNumber = null then null else AsOfFWYearNumber * 12 - 1 + AsOfFWMonth,
                    AsOfFWYearQuarterIndex =
                        if AsOfFWYearNumber = null then null else AsOfFWYearNumber * 4 - 1 + AsOfFWQuarter,
                    AddFWWeekDateRange = Table.AddColumn (
                        AddFWYearMonthLabel,
                        "FWWeekDateRange",
                        each
                            Date.ToText ( [FWStartOfWeek], [ Format = "MMM dd", Culture = Culture ] )
                                & " - "
                                & Date.ToText ( [FWEndOfWeek], [ Format = "MMM dd, yyyy", Culture = Culture ] ),
                        type text
                    ),
                    AddFWWeekOffset = Table.AddColumn (
                        AddFWWeekDateRange,
                        "FWWeekOffset",
                        each [FWWeekIndex] - AsOfFWYearWeekIndex,
                        Int32.Type
                    ),
                    AddFWMonthOffset = Table.AddColumn (
                        AddFWWeekOffset,
                        "FWMonthOffset",
                        each [FWMonthIndex] - AsOfFWYearMonthIndex,
                        type nullable Int32.Type
                    ),
                    AddFWQuarterOffset = Table.AddColumn (
                        AddFWMonthOffset,
                        "FWQuarterOffset",
                        each [FWQuarterIndex] - AsOfFWYearQuarterIndex,
                        type nullable Int32.Type
                    ),
                    // --- FW period duration columns (shared length helpers) ---
                    AddFWMonthDays = Table.AddColumn (
                        AddFWQuarterOffset,
                        "FWMonthDays",
                        each FWMonthLengthDays (
                            [FWMonthNumber],
                            [FWQuarterNumber],
                            FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] )
                        ),
                        Int32.Type
                    ),
                    AddFWQuarterDays = Table.AddColumn (
                        AddFWMonthDays,
                        "FWQuarterDays",
                        each FWQuarterLengthDays (
                            [FWQuarterNumber],
                            FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] )
                        ),
                        Int32.Type
                    ),
                    AddFWYearDays = Table.AddColumn (
                        AddFWQuarterDays,
                        "FWYearDays",
                        each Duration.Days ( [FWEndOfYear] - [FWStartOfYear] ) + 1,
                        Int32.Type
                    ),
                    // --- FW DatePrevious columns ---
                    AddFWDatePreviousMonth = Table.AddColumn (
                        AddFWYearDays,
                        "FWDatePreviousMonth",
                        each
                            let
                                mInQ = if [FWWeekInQuarterNumber] <= W1 then 1
                                       else if [FWWeekInQuarterNumber] <= ( W1 + W2 ) then 2
                                       else 3,
                                prevMInQ = if mInQ = 1 then 3 else mInQ - 1,
                                prevBaseWeeks = if prevMInQ = 1 then W1 else if prevMInQ = 2 then W2 else W3,
                                prevIsQ4 = ( mInQ = 1 and [FWQuarterNumber] = 1 ),
                                prevFWYear = if prevIsQ4 then [FWYearNumber] - 1 else [FWYearNumber],
                                prevYearRow = BoundsOf ( prevFWYear ),
                                prevIs53 = if prevYearRow <> null then FWIsLongYear ( prevYearRow[FWStart], prevYearRow[FWEnd] ) else false,
                                prevExtra = if prevMInQ = 3 and ( if prevIsQ4 then true else [FWQuarterNumber] = 1 ) and prevIs53 then 1 else 0,
                                prevMonthLen = ( prevBaseWeeks + prevExtra ) * 7,
                                isLastDay = [FWDayOfMonth] = [FWMonthDays],
                                clamp = isLastDay or [FWDayOfMonth] > prevMonthLen
                            in
                                if clamp then
                                    Date.AddDays ( [Date], - [FWDayOfMonth] )
                                else
                                    Date.AddDays ( [Date], - prevMonthLen ),
                        type date
                    ),
                    AddFWDatePreviousQuarter = Table.AddColumn (
                        AddFWDatePreviousMonth,
                        "FWDatePreviousQuarter",
                        each
                            let
                                prevIsQ4 = [FWQuarterNumber] = 1,
                                prevFWYear = if prevIsQ4 then [FWYearNumber] - 1 else [FWYearNumber],
                                prevYearRow = BoundsOf ( prevFWYear ),
                                prevIs53 = if prevYearRow <> null then FWIsLongYear ( prevYearRow[FWStart], prevYearRow[FWEnd] ) else false,
                                prevQtrLen = if prevIsQ4 and prevIs53 then 98 else 91,
                                is53Week = FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] ),
                                currentQtrDays = if [FWQuarterNumber] = 4 and is53Week then 98 else 91,
                                isLastDay = [FWDayOfQuarter] = currentQtrDays,
                                clamp = isLastDay or [FWDayOfQuarter] > prevQtrLen
                            in
                                if clamp then
                                    Date.AddDays ( [Date], - [FWDayOfQuarter] )
                                else
                                    Date.AddDays ( [Date], - prevQtrLen ),
                        type date
                    )
                in
                    AddFWDatePreviousQuarter
            else
                AddFiscalYearOffset,
        // ═══════════════════════════════════════════════════════════════
        // PHASE 5 — SYSTEM LABELS & COLUMN RENAME
        // ═══════════════════════════════════════════════════════════════
        WFLabel =
            if IncludeWeeklyFiscal then
                "Weekly (" & NormQuarterWeekType & " " & NormWeeklyType & ")"
            else
                "",
        AddWeeklyFiscalSystem =
            if IncludeWeeklyFiscal then
                Table.AddColumn ( T4, "WeeklyFiscalSystem", each WFLabel, type text )
            else
                T4,
        UseSpacedNames = Text.Upper ( Text.Trim ( ColumnNamingStyle ?? "Spaced" ) ) <> "PASCALCASE",
        SpacedNameMap = {

            // Base calendar
            { "DateKey", "Date Key" },
            { "DateSerialNumber", "Date Serial Number" },
            { "MonthName", "Month Name" },
            { "MonthShort", "Month Short" },
            { "DayName", "Day Name" },
            { "DayShort", "Day Short" },
            { "DayOfYear", "Day of Year" },
            { "MonthYear", "Month Year" },
            { "MonthYearKey", "Month Year Key" },
            { "YearQuarterKey", "Year Quarter Key" },
            { "QuarterYear", "Quarter Year" },
            { "CalendarMonthIndex", "Calendar Month Index" },
            { "CalendarQuarterIndex", "Calendar Quarter Index" },
            { "DayOfWeek", "Day of Week" },
            { "IsWeekend", "Is Weekend" },
            { "IsBusinessDay", "Is Business Day" },
            { "MonthStartDate", "Month Start Date" },
            { "MonthEndDate", "Month End Date" },
            { "QuarterStartDate", "Quarter Start Date" },
            { "QuarterEndDate", "Quarter End Date" },
            { "IsMonthStart", "Is Month Start" },
            { "IsMonthEnd", "Is Month End" },
            { "IsQuarterStart", "Is Quarter Start" },
            { "IsQuarterEnd", "Is Quarter End" },
            { "IsYearStart", "Is Year Start" },
            { "IsYearEnd", "Is Year End" },
            { "WeekOfMonth", "Week of Month" },
            { "NextBusinessDay", "Next Business Day" },
            { "PreviousBusinessDay", "Previous Business Day" },
            { "IsToday", "Is Today" },
            { "IsCurrentYear", "Is Current Year" },
            { "IsCurrentMonth", "Is Current Month" },
            { "IsCurrentQuarter", "Is Current Quarter" },
            { "CurrentDayOffset", "Current Day Offset" },
            { "YearOffset", "Year Offset" },
            { "CalendarWeekStartDate", "Calendar Week Start Date" },
            { "CalendarWeekEndDate", "Calendar Week End Date" },
            { "CalendarWeekNumber", "Calendar Week Number" },
            { "CalendarWeekIndex", "Calendar Week Index" },
            { "CalendarWeekDateRange", "Calendar Week Date Range" },
            { "CalendarWeekOffset", "Calendar Week Offset" },
            { "CalendarMonthOffset", "Calendar Month Offset" },
            { "CalendarQuarterOffset", "Calendar Quarter Offset" },
            { "YearStartDate", "Year Start Date" },
            { "YearEndDate", "Year End Date" },
            { "MonthDays", "Month Days" },
            { "QuarterDays", "Quarter Days" },
            { "YearDays", "Year Days" },
            { "DayOfQuarter", "Day of Quarter" },
            { "DatePreviousWeek", "Date Previous Week" },
            { "DatePreviousMonth", "Date Previous Month" },
            { "DatePreviousQuarter", "Date Previous Quarter" },
            { "DatePreviousYear", "Date Previous Year" },
            // ISO weeks
            { "ISOWeekNumber", "ISO Week Number" },
            { "ISOYear", "ISO Year" },
            { "ISOWeekStartDate", "ISO Week Start Date" },
            { "ISOWeekEndDate", "ISO Week End Date" },
            { "ISOYearWeekIndex", "ISO Year Week Index" },
            { "ISOWeekOffset", "ISO Week Offset" },
            { "ISOWeekDateRange", "ISO Week Date Range" },
            // Monthly fiscal
            { "FiscalYearStartYear", "Fiscal Year Start Year" },
            { "FiscalMonthNumber", "Fiscal Month Number" },
            { "FiscalQuarterNumber", "Fiscal Quarter Number" },
            { "FiscalYear", "Fiscal Year" },
            { "FiscalYearRange", "Fiscal Year Range" },
            { "FiscalYearLabel", "Fiscal Year Label" },
            { "FiscalQuarterLabel", "Fiscal Quarter Label" },
            { "FiscalMonthName", "Fiscal Month Name" },
            { "FiscalMonthShort", "Fiscal Month Short" },
            { "FiscalMonthIndex", "Fiscal Month Index" },
            { "FiscalQuarterIndex", "Fiscal Quarter Index" },
            { "FiscalYearStartDate", "Fiscal Year Start Date" },
            { "FiscalYearEndDate", "Fiscal Year End Date" },
            { "FiscalQuarterStartDate", "Fiscal Quarter Start Date" },
            { "FiscalQuarterEndDate", "Fiscal Quarter End Date" },
            { "IsFiscalYearStart", "Is Fiscal Year Start" },
            { "IsFiscalYearEnd", "Is Fiscal Year End" },
            { "IsFiscalQuarterStart", "Is Fiscal Quarter Start" },
            { "IsFiscalQuarterEnd", "Is Fiscal Quarter End" },
            { "FiscalMonthOffset", "Fiscal Month Offset" },
            { "FiscalQuarterOffset", "Fiscal Quarter Offset" },
            { "FiscalQuarterDays", "Fiscal Quarter Days" },
            { "FiscalYearDays", "Fiscal Year Days" },
            { "FiscalDayOfQuarter", "Fiscal Day of Quarter" },
            { "FiscalDayOfYear", "Fiscal Day of Year" },
            { "FiscalYearOffset", "Fiscal Year Offset" },
            // Weekly fiscal
            { "FWYearNumber", "FW Year Number" },
            { "FWStartOfYear", "FW Start of Year" },
            { "FWEndOfYear", "FW End of Year" },
            { "FWYearLabel", "FW Year Label" },
            { "FWDayOfYear", "FW Day of Year" },
            { "FWWeekNumber", "FW Week Number" },
            { "FWPeriodNumber", "FW Period Number" },
            { "FWQuarterNumber", "FW Quarter Number" },
            { "FWWeekInQuarterNumber", "FW Week in Quarter Number" },
            { "FWMonthNumber", "FW Month Number" },
            { "FWQuarterIndex", "FW Quarter Index" },
            { "FWMonthIndex", "FW Month Index" },
            { "FWWeekDayNumber", "FW Week Day Number" },
            { "FWWeekDayNameShort", "FW Week Day Name Short" },
            { "FWStartOfWeek", "FW Start of Week" },
            { "FWEndOfWeek", "FW End of Week" },
            { "FWIsWorkingDay", "FW Is Working Day" },
            { "FWDayType", "FW Day Type" },
            { "FWStartOfMonth", "FW Start of Month" },
            { "FWEndOfMonth", "FW End of Month" },
            { "FWDayOfMonth", "FW Day of Month" },
            { "FWStartOfQuarter", "FW Start of Quarter" },
            { "FWEndOfQuarter", "FW End of Quarter" },
            { "FWDayOfQuarter", "FW Day of Quarter" },
            { "FWWeekIndex", "FW Week Index" },
            { "FWQuarterLabel", "FW Quarter Label" },
            { "FWWeekLabel", "FW Week Label" },
            { "FWWeekDateRange", "FW Week Date Range" },
            { "FWPeriodLabel", "FW Period Label" },
            { "FWMonthLabel", "FW Month Label" },
            { "FWYearMonthLabel", "FW Year Month Label" },
            { "FWWeekOffset", "FW Week Offset" },
            { "FWMonthOffset", "FW Month Offset" },
            { "FWQuarterOffset", "FW Quarter Offset" },
            { "FWMonthDays", "FW Month Days" },
            { "FWQuarterDays", "FW Quarter Days" },
            { "FWYearDays", "FW Year Days" },
            { "FWDatePreviousMonth", "FW Date Previous Month" },
            { "FWDatePreviousQuarter", "FW Date Previous Quarter" },
            // Weekly fiscal system label
            { "WeeklyFiscalSystem", "Weekly Fiscal System" }
        },
        Result =
            if UseSpacedNames then
                Table.RenameColumns ( AddWeeklyFiscalSystem, SpacedNameMap, MissingField.Ignore )
            else
                AddWeeklyFiscalSystem
    in
        Result