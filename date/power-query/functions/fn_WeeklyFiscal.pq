/* 
    fn_WeeklyFiscal - Weekly fiscal (4-4-5 / 4-5-4 / 5-4-4) calendar columns and offsets.

    Parameters:
    InputTable          : table  — table with Date, Year, Month columns
    FiscalStartMonth    : number — first month of fiscal year (1-12)
    FirstDayOfWeek      : number — 0=Sunday, 1=Monday, ... 6=Saturday
    WeeklyType          : text   — "Last" or "Nearest"
    QuarterWeekType     : text   — "445", "454", or "544"
    TypeStartFiscalYear : number — 0=start-year labeling, 1=end-year labeling
    AsOfDate            : date   — reference date for offsets

    Returns: table with weekly fiscal columns appended
*/
(
    InputTable as table,
    FiscalStartMonth as number,
    FirstDayOfWeek as number,
    WeeklyType as text,
    QuarterWeekType as text,
    TypeStartFiscalYear as number,
    AsOfDate as date
) as table =>
    let
        // --- Parameter normalization ---
        // Names (day/month labels) and labels are always English ("en-US"), as in the SQL and Python
        // versions; without a culture they would follow the report's locale.
        FYStartMonth = List.Max ( { 1, List.Min ( { 12, FiscalStartMonth } ) } ),
        FDOW = Number.Mod ( Number.Mod ( FirstDayOfWeek, 7 ) + 7, 7 ),   // 0..6 even for negative input
        WType = if Text.Upper ( Text.Trim ( WeeklyType ) ) = "NEAREST" then "Nearest" else "Last",
        QWT =
            if List.Contains ( { "445", "454", "544" }, Text.Trim ( QuarterWeekType ) ) then
                Text.Trim ( QuarterWeekType )
            else
                "445",
        TSY = if TypeStartFiscalYear = 0 then 0 else 1,

        // Weeks per period in each quarter (e.g. 4-4-5)
        W1 = Number.FromText ( Text.At ( QWT, 0 ) ),
        W2 = Number.FromText ( Text.At ( QWT, 1 ) ),
        W3 = 13 - W1 - W2,

        // --- Helper: weekday number (1..7) relative to FirstDayOfWeek ---
        // Input: a date. Output: 1 = FirstDayOfWeek, 7 = day before FirstDayOfWeek
        // Date.DayOfWeek with Day.Sunday returns 0=Sun..6=Sat
        WeekdayNum = ( d as date ) as number =>
            let
                sun0 = Date.DayOfWeek ( d, Day.Sunday ),
                pos0 = Number.Mod ( sun0 - FDOW + 7, 7 )
            in
                pos0 + 1,

        // --- Helper: 53-week ("long") fiscal year test (371 days vs 364) ---
        // Single home for the 53-week threshold; used by the length helpers below.
        FWIsLongYear = ( fwStartOfYear as date, fwEndOfYear as date ) as logical =>
            Duration.Days ( fwEndOfYear - fwStartOfYear ) >= 370,

        // --- Helper: days in a fiscal month from the 4-4-5 pattern ---
        // base weeks per month-in-quarter (W1/W2/W3) plus one extra week for
        // month 3 of Q4 in a 53-week year. Single source of truth shared by the
        // month boundaries, FWMonthDays, and the month labels. Mirrors
        // usp_DateTable Pass 6.
        FWMonthLengthDays = ( fwMonthNumber as number, fwQuarterNumber as number, is53 as logical ) as number =>
            let
                r     = Number.Mod ( fwMonthNumber, 3 ),
                base  = if r = 1 then W1 else if r = 2 then W2 else W3,
                extra = if r = 0 and fwQuarterNumber = 4 and is53 then 1 else 0
            in
                ( base + extra ) * 7,

        // --- Helper: days in a fiscal quarter (13 weeks, +1 for Q4 of 53-week year) ---
        FWQuarterLengthDays = ( fwQuarterNumber as number, is53 as logical ) as number =>
            ( 13 + ( if fwQuarterNumber = 4 and is53 then 1 else 0 ) ) * 7,

        // --- Helper: compute fiscal year start date for a given FW year number ---
        FYBoundaryStart = ( fwYearNumber as number ) as date =>
            let
                offsetFY = if FYStartMonth > 1 then 1 else 0,
                startCalYear = fwYearNumber - ( offsetFY * TSY ),
                firstDayOfMonth = #date ( startCalYear, FYStartMonth, 1 ),
                dow = WeekdayNum ( firstDayOfMonth ),
                offset = if WType = "Last" then 1 - dow else if dow >= 5 then 8 - dow else 1 - dow
            in
                Date.AddDays ( firstDayOfMonth, offset ),

        // --- Build bounds table: FW year -> (start, end) ---
        // Must cover every table date, the FW year BEFORE the first one in the
        // table (Q1 rows read its 52/53-week length for FWDatePreviousMonth/
        // Quarter; with a Nov/Dec start and start-year labels, January rows are
        // already in FW year Year(first date) - 1), and the as-of date's FW year
        // (offsets are measured from it even when it is outside the table).
        // Limited to FW years 3..9997 like usp_DateTable and the Python generator.
        TableStart = List.Min ( Table.Column ( InputTable, "Date" ) ),
        TableEnd = List.Max ( Table.Column ( InputTable, "Date" ) ),
        StartYear = List.Max ( { 3, List.Min ( { Date.Year ( TableStart ), Date.Year ( AsOfDate ) } ) - 2 } ),
        EndYear = List.Min ( { 9997, List.Max ( { Date.Year ( TableEnd ), Date.Year ( AsOfDate ) } ) + 1 } ),
        YearList = { StartYear .. EndYear },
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
            if List.IsEmpty ( BoundsTable ) or TableStart < BoundsTable{0}[FWStart] then
                TableStart
            else if TableEnd > List.Last ( BoundsTable )[FWEnd] then
                List.Max ( { TableStart, Date.AddDays ( List.Last ( BoundsTable )[FWEnd], 1 ) } )
            else
                null,
        CheckedInput =
            if FirstUncoveredDate = null then
                InputTable
            else
                error Error.Record (
                    "Expression.Error",
                    "Weekly fiscal columns cover fiscal years 3-9997 only; "
                        & Date.ToText ( FirstUncoveredDate, [ Format = "yyyy-MM-dd" ] )
                        & " is outside them. Narrow the date range or disable weekly fiscal."
                ),
        // Expand bounds into a date-to-FWYear lookup: one row per date with FWYear, FWStart, FWEnd.
        // This replaces the per-row List.Select scan with an O(n) hash join.
        DateToFWYear = Table.Buffer (
            let
                Expanded = List.Transform (
                    // only the years that overlap the table
                    List.Select ( BoundsTable, each [FWEnd] >= TableStart and [FWStart] <= TableEnd ),
                    each
                        let
                            b     = _,
                            days  = Duration.Days ( b[FWEnd] - b[FWStart] ) + 1,
                            dates = List.Dates ( b[FWStart], days, #duration ( 1, 0, 0, 0 ) )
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
                    type table [ Date = date, FWYear = Int32.Type, FWStart = date, FWEnd = date ]
                )
        ),

        // --- Assign FWYearNumber, FWStartOfYear, FWEndOfYear via join ---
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

        // --- Day/week within fiscal year ---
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

        // --- Period (13 x 4-week periods, week 53+ -> period 13) ---
        AddFWPeriodNumber = Table.AddColumn (
            AddFWWeekNumber,
            "FWPeriodNumber",
            each if [FWWeekNumber] > 52 then 13 else Number.IntegerDivide ( [FWWeekNumber] + 3, 4 ),
            Int32.Type
        ),

        // --- Quarter (4 x 13-week quarters, week 53+ -> Q4) ---
        AddFWQuarterNumber = Table.AddColumn (
            AddFWPeriodNumber,
            "FWQuarterNumber",
            each if [FWWeekNumber] > 52 then 4 else Number.IntegerDivide ( [FWWeekNumber] + 12, 13 ),
            Int32.Type
        ),

        // --- Week in quarter ---
        AddFWWeekInQuarterNumber = Table.AddColumn (
            AddFWQuarterNumber,
            "FWWeekInQuarterNumber",
            each if [FWWeekNumber] > 52 then 14 else [FWWeekNumber] - 13 * ( [FWQuarterNumber] - 1 ),
            Int32.Type
        ),

        // --- Month within fiscal year (based on 4-4-5 pattern) ---
        AddFWMonthNumber = Table.AddColumn (
            AddFWWeekInQuarterNumber,
            "FWMonthNumber",
            each
                let
                    wiq      = [FWWeekInQuarterNumber],
                    monthInQ = if wiq <= W1 then 1 else if wiq <= ( W1 + W2 ) then 2 else 3
                in
                    ( [FWQuarterNumber] - 1 ) * 3 + monthInQ,
            Int32.Type
        ),

        // --- Contiguous indexes ---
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

        // --- Weekday relative to first_day_of_week (1..7) ---
        AddFWWeekDayNumber = Table.AddColumn (
            AddFWMonthIndex,
            "FWWeekDayNumber",
            each WeekdayNum ( [Date] ),
            Int32.Type
        ),
        AddFWWeekDayNameShort = Table.AddColumn (
            AddFWWeekDayNumber,
            "FWWeekDayNameShort",
            each Text.Start ( Date.DayOfWeekName ( [Date], "en-US" ), 3 ),
            type text
        ),

        // --- Week start/end (relative to first_day_of_week) ---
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

        // --- Working day (Mon-Fri) ---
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

        // --- FW Month / Quarter day-of-period + boundaries (arithmetic) ---
        // Derived from the 4-4-5 week pattern, NOT a MIN/MAX over the dates
        // present in the table. A group MIN/MAX clips the leading and trailing
        // (partial) fiscal period to the table edge - the leading partial month
        // would report FWStartOfMonth = the table's first date and undercount
        // FWDayOfMonth. The arithmetic form is correct for any range and equals
        // the group result for fully-present interior periods. Mirrors
        // usp_DateTable Pass 4 (start) and Pass 6b (end).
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

        // Global week index anchor: 1900-12-30 is the Excel epoch (day 0);
        // offset by FDOW so week boundaries align with the chosen first day of week.
        // Floor division: Number.IntegerDivide truncates toward zero, which
        // mis-numbers weeks before FirstWeekReference (pre-1901 dates).
        FirstWeekReference = Date.AddDays ( #date ( 1900, 12, 30 ), FDOW ),
        AddFWWeekIndex = Table.AddColumn (
            AddFWEndOfQuarter,
            "FWWeekIndex",
            each Number.RoundDown ( Duration.Days ( [Date] - FirstWeekReference ) / 7 ) + 1,
            Int32.Type
        ),

        // --- Labels ---
        AddFWQuarterLabel = Table.AddColumn (
            AddFWWeekIndex,
            "FWQuarterLabel",
            each "FQ" & Text.From ( [FWQuarterNumber] ) & " - " & Text.From ( [FWYearNumber] ),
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

        // FWMonthLabel: name the calendar month containing the fiscal month's
        // true midpoint (length / 2), not a fixed +14 days. A +14 offset lands
        // in the first third of a 5-week month and can mislabel it.
        AddFWMonthLabel = Table.AddColumn (
            AddFWPeriodLabel,
            "FWMonthLabel",
            each
                let
                    is53 = FWIsLongYear ( [FWStartOfYear], [FWEndOfYear] ),
                    mid  = Date.AddDays ( [FWStartOfMonth], Number.IntegerDivide ( FWMonthLengthDays ( [FWMonthNumber], [FWQuarterNumber], is53 ), 2 ) )
                in
                    "FM " & Text.Start ( Date.MonthName ( mid, "en-US" ), 3 ) & " - " & Text.From ( [FWYearNumber] ),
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
                        & Text.Start ( Date.MonthName ( mid, "en-US" ), 3 )
                        & " "
                        & Text.From ( Date.Year ( mid ) ),
            type text
        ),

        // FWWeekDateRange: "Mon DD - Mon DD, YYYY"
        AddFWWeekDateRange = Table.AddColumn (
            AddFWYearMonthLabel,
            "FWWeekDateRange",
            each
                Date.ToText ( [FWStartOfWeek], [ Format = "MMM dd", Culture = "en-US" ] )
                    & " - "
                    & Date.ToText ( [FWEndOfWeek], [ Format = "MMM dd, yyyy", Culture = "en-US" ] ),
            type text
        ),

        // --- Offsets relative to as-of ---
        AsOfFWYearWeekIndex =
            let
                ref = FirstWeekReference
            in
                Number.RoundDown ( Duration.Days ( AsOfDate - ref ) / 7 ) + 1,
        AsOfFWYearNumber =
            let
                match = List.Select (
                    BoundsTable,
                    each AsOfDate >= [FWStart] and AsOfDate <= [FWEnd]
                )
            in
                // null past the supported FW years (e.g. AsOfDate = 9999-12-31):
                // FWMonthOffset/FWQuarterOffset are then null, as in usp_DateTable,
                // instead of measured from the wrong (calendar) year's start.
                if List.Count ( match ) > 0 then match{0}[FWYear] else null,

        AsOfFWStartOfYear = if AsOfFWYearNumber = null then null else BoundsOf ( AsOfFWYearNumber )[FWStart],
        AsOfDayOfYear = Duration.Days ( AsOfDate - AsOfFWStartOfYear ) + 1,
        AsOfWeek = Number.IntegerDivide ( AsOfDayOfYear - 1, 7 ) + 1,
        AsOfFWQuarter = if AsOfWeek > 52 then 4 else Number.IntegerDivide ( AsOfWeek + 12, 13 ),
        AsOfWeekInQ = if AsOfWeek > 52 then 14 else AsOfWeek - 13 * ( AsOfFWQuarter - 1 ),
        AsOfMonthInQ = if AsOfWeekInQ <= W1 then 1 else if AsOfWeekInQ <= ( W1 + W2 ) then 2 else 3,
        AsOfFWMonth = ( AsOfFWQuarter - 1 ) * 3 + AsOfMonthInQ,
        // (lazy: the as-of week/month helpers above are only evaluated when the
        // as-of FW year exists)
        AsOfFWYearMonthIndex = if AsOfFWYearNumber = null then null else AsOfFWYearNumber * 12 - 1 + AsOfFWMonth,
        AsOfFWYearQuarterIndex = if AsOfFWYearNumber = null then null else AsOfFWYearNumber * 4 - 1 + AsOfFWQuarter,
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
        // Use BoundsTable to check 53-week years for previous periods
        AddFWDatePreviousMonth = Table.AddColumn (
            AddFWYearDays,
            "FWDatePreviousMonth",
            each
                let
                    mInQ = if [FWWeekInQuarterNumber] <= W1 then 1
                           else if [FWWeekInQuarterNumber] <= ( W1 + W2 ) then 2
                           else 3,
                    // Previous month's position in its quarter
                    prevMInQ = if mInQ = 1 then 3 else mInQ - 1,
                    prevBaseWeeks = if prevMInQ = 1 then W1 else if prevMInQ = 2 then W2 else W3,
                    // Check if prev month is Q4 of a 53-week year
                    prevIsQ4 = ( mInQ = 1 and [FWQuarterNumber] = 1 ),
                    prevFWYear = if prevIsQ4 then [FWYearNumber] - 1 else [FWYearNumber],
                    prevYearRow = BoundsOf ( prevFWYear ),
                    prevIs53 = if prevYearRow <> null then FWIsLongYear ( prevYearRow[FWStart], prevYearRow[FWEnd] ) else false,
                    prevExtra = if prevMInQ = 3 and ( if prevIsQ4 then true else [FWQuarterNumber] = 1 ) and prevIs53 then 1 else 0,
                    prevMonthLen = ( prevBaseWeeks + prevExtra ) * 7,
                    // Clamp: last day of month or day exceeds previous month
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
                    // Check if previous quarter is Q4 of a 53-week year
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