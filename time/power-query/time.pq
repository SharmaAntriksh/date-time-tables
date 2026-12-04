/*
    fn_TimeTable - Self-contained time dimension table at second or minute grain.

    Parameters:
    Grain              : text    — "Second" (86,400 rows) or "Minute" (1,440 rows),
                                   case-insensitive; null = "Second". Any other
                                   value raises an error.
    ColumnNamingStyle  : text    — "Spaced" (default) or "PascalCase"

    Returns: complete time dimension table, with the same columns in the same
    order as usp_TimeTable (all labels included)
*/
(
    Grain as nullable text,
    optional ColumnNamingStyle as text
) as table =>
    let
        // Parameter validation: "Second" or "Minute" only (a typo such as
        // "Minutes" used to fall back to minute grain silently)
        NormGrain = Text.Upper ( Text.Trim ( Grain ?? "Second" ) ),
        IsSecond =
            if NormGrain = "SECOND" then true
            else if NormGrain = "MINUTE" then false
            else error Error.Record (
                "Expression.Error",
                "Invalid Grain: " & Grain & ". Use ""Second"" or ""Minute""."
            ),
        MinutesInDay = 24 * 60,
        SecondsInDay = MinutesInDay * 60,
        RowCount = if IsSecond then SecondsInDay else MinutesInDay,
        StepDuration = if IsSecond then #duration ( 0, 0, 0, 1 ) else #duration ( 0, 0, 1, 0 ),
        TimeList = Table.FromColumns (
            { List.Times ( #time ( 0, 0, 0 ), RowCount, StepDuration ) },
            type table [ Time = time ]
        ),
        // ═══════════════════════════════════════════════════════════════
        // PERIOD LOOKUP TABLES
        // ═══════════════════════════════════════════════════════════════
        PeriodOfDay = Table.FromColumns (
            {
                { 0, 5, 9, 13, 17, 21 },
                { 4, 8, 12, 16, 20, 23 },
                { "Midnight", "Early Morning", "Morning", "Afternoon", "Evening", "Night" },
                { 1, 2, 3, 4, 5, 6 }
            },
            type table [
                HourMin = Int64.Type,
                HourMax = Int64.Type,
                PeriodOfDayName = text,
                PeriodOfDayNameSort = Int64.Type
            ]
        ),
        TwelveHourPeriod = Table.FromColumns (
            { { 0, 12 }, { 11, 23 }, { "Before Noon", "After Noon" }, { "0-11", "12-23" }, { 1, 2 } },
            type table [
                HourMin = Int64.Type,
                HourMax = Int64.Type,
                TwelveHourPeriodName = text,
                TwelveHourBin = text,
                TwelveHourBinSort = Int64.Type
            ]
        ),
        SixHourPeriod = Table.FromColumns (
            {
                { 0, 6, 12, 18 },
                { 5, 11, 17, 23 },
                { "Down Time", "Login", "Meetings", "Logout" },
                { "0-5", "6-11", "12-17", "18-23" },
                { 1, 2, 3, 4 }
            },
            type table [
                HourMin = Int64.Type,
                HourMax = Int64.Type,
                SixHourPeriodName = text,
                SixHourBin = text,
                SixHourBinSort = Int64.Type
            ]
        ),
        ThirtyMinutePeriod = Table.FromColumns (
            { { 0, 30 }, { 29, 59 }, { "Description", "Description" }, { "0-29", "30-59" }, { 1, 2 } },
            type table [
                MinuteMin = Int64.Type,
                MinuteMax = Int64.Type,
                ThirtyMinutePeriodName = text,
                ThirtyMinuteBin = text,
                ThirtyMinuteBinSort = Int64.Type
            ]
        ),
        FifteenMinutePeriod = Table.FromColumns (
            {
                { 0, 15, 30, 45 },
                { 14, 29, 44, 59 },
                { "Description", "Description", "Description", "Description" },
                { "0-14", "15-29", "30-44", "45-59" },
                { 1, 2, 3, 4 }
            },
            type table [
                MinuteMin = Int64.Type,
                MinuteMax = Int64.Type,
                FifteenMinutePeriodName = text,
                FifteenMinuteBin = text,
                FifteenMinuteBinSort = Int64.Type
            ]
        ),
        // ═══════════════════════════════════════════════════════════════
        // CORE COLUMNS
        // ═══════════════════════════════════════════════════════════════
        AddHour24 = Table.AddColumn ( TimeList, "Hour24", each Time.Hour ( [Time] ), Int64.Type ),
        AddMinute = Table.AddColumn ( AddHour24, "Minute", each Time.Minute ( [Time] ), Int64.Type ),
        AddSecondMaybe =
            if IsSecond
            then Table.AddColumn ( AddMinute, "Second", each Time.Second ( [Time] ), Int64.Type )
            else AddMinute,
        AddHour12 = Table.AddColumn (
            AddSecondMaybe, "Hour12",
            each let m = Number.Mod ( [Hour24], 12 ) in if m = 0 then 12 else m,
            Int64.Type
        ),
        AddAmPm = Table.AddColumn ( AddHour12, "AmPm", each if [Hour24] < 12 then "AM" else "PM", type text ),
        AddHour12Text = Table.AddColumn (
            AddAmPm, "Hour12Text",
            each Text.From ( [Hour12] ) & " " & [AmPm],
            type text
        ),
        AddTimeKey = Table.AddColumn (
            AddHour12Text, "TimeKey",
            each if IsSecond
                 then [Hour24] * 10000 + [Minute] * 100 + [Second]
                 else [Hour24] * 100 + [Minute],
            Int64.Type
        ),
        // ═══════════════════════════════════════════════════════════════
        // BIN COLUMNS
        // ═══════════════════════════════════════════════════════════════
        AddedBinCols = Table.AddColumn (
            AddTimeKey,
            "BinCols",
            (Row) =>
            let
                H = Row[Hour24],
                M = Row[Minute],
                S = if IsSecond then Row[Second] else 0,
                MinuteOfDay = H * 60 + M,

                FmtHHMM = (v) =>
                    Text.PadStart ( Text.From ( Number.IntegerDivide ( v, 60 ) ), 2, "0" )
                    & ":"
                    & Text.PadStart ( Text.From ( Number.Mod ( v, 60 ) ), 2, "0" ),

                TimeText = FmtHHMM ( MinuteOfDay ),
                TimeSeconds = H * 3600 + M * 60 + S,
                TimeOfDay = TimeText & ":" & Text.PadStart ( Text.From ( S ), 2, "0" ),

                Bin15mKey = Number.IntegerDivide ( MinuteOfDay, 15 ),
                Bin30mKey = Number.IntegerDivide ( MinuteOfDay, 30 ),
                Bin1hKey = Number.IntegerDivide ( MinuteOfDay, 60 ),
                Bin6hKey = Number.IntegerDivide ( MinuteOfDay, 360 ),
                Bin12hKey = Number.IntegerDivide ( MinuteOfDay, 720 ),

                Bin15mLabel = FmtHHMM ( Bin15mKey * 15 ) & "-" & FmtHHMM ( Bin15mKey * 15 + 15 ),
                Bin30mLabel = FmtHHMM ( Bin30mKey * 30 ) & "-" & FmtHHMM ( Bin30mKey * 30 + 30 ),
                Bin1hLabel = FmtHHMM ( Bin1hKey * 60 ) & "-" & FmtHHMM ( List.Min ( { 1439, Bin1hKey * 60 + 59 } ) ),
                Bin6hLabel = FmtHHMM ( Bin6hKey * 360 ) & "-" & FmtHHMM ( List.Min ( { 1439, Bin6hKey * 360 + 359 } ) ),
                Bin12hLabel = FmtHHMM ( Bin12hKey * 720 ) & "-" & FmtHHMM ( List.Min ( { 1439, Bin12hKey * 720 + 719 } ) ),
                Bin12hName = if H < 12 then "Before Noon" else "After Noon"
            in
                [
                    TimeText = TimeText,
                    TimeSeconds = TimeSeconds,
                    TimeOfDay = TimeOfDay,
                    Bin15mKey = Bin15mKey,
                    Bin15mLabel = Bin15mLabel,
                    Bin30mKey = Bin30mKey,
                    Bin30mLabel = Bin30mLabel,
                    Bin1hKey = Bin1hKey,
                    Bin1hLabel = Bin1hLabel,
                    Bin6hKey = Bin6hKey,
                    Bin6hLabel = Bin6hLabel,
                    Bin12hKey = Bin12hKey,
                    Bin12hLabel = Bin12hLabel,
                    Bin12hName = Bin12hName
                ]
        ),
        ExpandedBinCols = Table.ExpandRecordColumn (
            AddedBinCols,
            "BinCols",
            {
                "TimeText", "TimeSeconds", "TimeOfDay",
                "Bin15mKey", "Bin15mLabel",
                "Bin30mKey", "Bin30mLabel",
                "Bin1hKey", "Bin1hLabel",
                "Bin6hKey", "Bin6hLabel",
                "Bin12hKey", "Bin12hLabel", "Bin12hName"
            }
        ),
        // ═══════════════════════════════════════════════════════════════
        // PERIOD JOINS
        // ═══════════════════════════════════════════════════════════════
        AddedPeriodOfDay = Table.AddColumn (
            ExpandedBinCols,
            "PeriodOfDay",
            ( OuterHour ) =>
                Table.SelectRows (
                    PeriodOfDay,
                    ( InnerHour ) =>
                        OuterHour[Hour24] >= InnerHour[HourMin]
                            and OuterHour[Hour24] <= InnerHour[HourMax]
                ),
            type table [ PeriodOfDayName = text, PeriodOfDayNameSort = Int64.Type ]
        ),
        ExpandedPeriodOfDayName = Table.ExpandTableColumn (
            AddedPeriodOfDay,
            "PeriodOfDay",
            { "PeriodOfDayName", "PeriodOfDayNameSort" },
            { "PeriodOfDayName", "PeriodOfDayNameSort" }
        ),
        AddedTwelveHourPeriod = Table.AddColumn (
            ExpandedPeriodOfDayName,
            "TwelveHourPeriod",
            ( OuterHour ) =>
                Table.SelectRows (
                    TwelveHourPeriod,
                    ( InnerHour ) =>
                        OuterHour[Hour24] >= InnerHour[HourMin]
                            and OuterHour[Hour24] <= InnerHour[HourMax]
                ),
            type table [
                HourMin = Int64.Type,
                HourMax = Int64.Type,
                TwelveHourPeriodName = text,
                TwelveHourBin = text,
                TwelveHourBinSort = Int64.Type
            ]
        ),
        ExpandedTwelveHourPeriod = Table.ExpandTableColumn (
            AddedTwelveHourPeriod,
            "TwelveHourPeriod",
            { "TwelveHourPeriodName", "TwelveHourBin", "TwelveHourBinSort" },
            { "TwelveHourPeriodName", "TwelveHourBin", "TwelveHourBinSort" }
        ),
        AddedSixHourPeriod = Table.AddColumn (
            ExpandedTwelveHourPeriod,
            "SixHourPeriod",
            ( OuterHour ) =>
                Table.SelectRows (
                    SixHourPeriod,
                    ( InnerHour ) =>
                        OuterHour[Hour24] >= InnerHour[HourMin]
                            and OuterHour[Hour24] <= InnerHour[HourMax]
                ),
            type table [
                HourMin = Int64.Type,
                HourMax = Int64.Type,
                SixHourPeriodName = text,
                SixHourBin = text,
                SixHourBinSort = Int64.Type
            ]
        ),
        ExpandedSixHourPeriod = Table.ExpandTableColumn (
            AddedSixHourPeriod,
            "SixHourPeriod",
            { "SixHourPeriodName", "SixHourBin", "SixHourBinSort" },
            { "SixHourPeriodName", "SixHourBin", "SixHourBinSort" }
        ),
        AddedThirtyMinutePeriod = Table.AddColumn (
            ExpandedSixHourPeriod,
            "ThirtyMinutePeriod",
            ( OuterMinute ) =>
                Table.SelectRows (
                    ThirtyMinutePeriod,
                    ( InnerMinute ) =>
                        OuterMinute[Minute] >= InnerMinute[MinuteMin]
                            and OuterMinute[Minute] <= InnerMinute[MinuteMax]
                ),
            type table [
                MinuteMin = Int64.Type,
                MinuteMax = Int64.Type,
                ThirtyMinutePeriodName = text,
                ThirtyMinuteBin = text,
                ThirtyMinuteBinSort = Int64.Type
            ]
        ),
        ExpandedThirtyMinutePeriod = Table.ExpandTableColumn (
            AddedThirtyMinutePeriod,
            "ThirtyMinutePeriod",
            { "ThirtyMinutePeriodName", "ThirtyMinuteBin", "ThirtyMinuteBinSort" },
            { "ThirtyMinutePeriodName", "ThirtyMinuteBin", "ThirtyMinuteBinSort" }
        ),
        AddedFifteenMinutePeriod = Table.AddColumn (
            ExpandedThirtyMinutePeriod,
            "FifteenMinutePeriod",
            ( OuterMinute ) =>
                Table.SelectRows (
                    FifteenMinutePeriod,
                    ( InnerMinute ) =>
                        OuterMinute[Minute] >= InnerMinute[MinuteMin]
                            and OuterMinute[Minute] <= InnerMinute[MinuteMax]
                ),
            type table [
                MinuteMin = Int64.Type,
                MinuteMax = Int64.Type,
                FifteenMinutePeriodName = text,
                FifteenMinuteBin = text,
                FifteenMinuteBinSort = Int64.Type
            ]
        ),
        ExpandedFifteenMinutePeriod = Table.ExpandTableColumn (
            AddedFifteenMinutePeriod,
            "FifteenMinutePeriod",
            { "FifteenMinutePeriodName", "FifteenMinuteBin", "FifteenMinuteBinSort" },
            { "FifteenMinutePeriodName", "FifteenMinuteBin", "FifteenMinuteBinSort" }
        ),
        // ═══════════════════════════════════════════════════════════════
        // COLUMN RENAME
        // ═══════════════════════════════════════════════════════════════
        UseSpacedNames = Text.Upper ( Text.Trim ( ColumnNamingStyle ?? "Spaced" ) ) <> "PASCALCASE"
            and not Text.StartsWith ( Text.Upper ( Text.Trim ( ColumnNamingStyle ?? "Spaced" ) ), "PASCAL" ),
        SpacedNameMap = {
            { "Hour24", "Hour 24" },
            { "Hour12", "Hour 12" },
            { "Hour12Text", "Hour 12 Text" },
            { "TimeKey", "Time Key" },
            { "TimeText", "Time Text" },
            { "TimeSeconds", "Time Seconds" },
            { "TimeOfDay", "Time of Day" },
            { "AmPm", "AM PM" },
            { "Bin15mKey", "Bin 15m Key" },
            { "Bin15mLabel", "Bin 15m Label" },
            { "Bin30mKey", "Bin 30m Key" },
            { "Bin30mLabel", "Bin 30m Label" },
            { "Bin1hKey", "Bin 1h Key" },
            { "Bin1hLabel", "Bin 1h Label" },
            { "Bin6hKey", "Bin 6h Key" },
            { "Bin6hLabel", "Bin 6h Label" },
            { "Bin12hKey", "Bin 12h Key" },
            { "Bin12hLabel", "Bin 12h Label" },
            { "Bin12hName", "Bin 12h Name" },
            { "PeriodOfDayName", "Period of Day Name" },
            { "PeriodOfDayNameSort", "Period of Day Name Sort" },
            { "TwelveHourPeriodName", "12 Hour Period Name" },
            { "TwelveHourBin", "12 Hour Bin" },
            { "TwelveHourBinSort", "12 Hour Bin Sort" },
            { "SixHourPeriodName", "6 Hour Period Name" },
            { "SixHourBin", "6 Hour Bin" },
            { "SixHourBinSort", "6 Hour Bin Sort" },
            { "ThirtyMinutePeriodName", "30 Minute Period Name" },
            { "ThirtyMinuteBin", "30 Minute Bin" },
            { "ThirtyMinuteBinSort", "30 Minute Bin Sort" },
            { "FifteenMinutePeriodName", "15 Minute Period Name" },
            { "FifteenMinuteBin", "15 Minute Bin" },
            { "FifteenMinuteBinSort", "15 Minute Bin Sort" }
        },
        // Same column order as usp_TimeTable (Second only at second grain)
        ColumnOrder = List.Select (
            {
                "Time", "Hour24", "Hour12", "Minute", "Second", "AmPm", "Hour12Text", "TimeKey",
                "TimeText", "TimeSeconds", "TimeOfDay",
                "Bin15mKey", "Bin30mKey", "Bin1hKey", "Bin6hKey", "Bin12hKey",
                "Bin15mLabel", "Bin30mLabel", "Bin1hLabel", "Bin6hLabel", "Bin12hLabel", "Bin12hName",
                "PeriodOfDayName", "PeriodOfDayNameSort",
                "TwelveHourPeriodName", "TwelveHourBin", "TwelveHourBinSort",
                "SixHourPeriodName", "SixHourBin", "SixHourBinSort",
                "ThirtyMinutePeriodName", "ThirtyMinuteBin", "ThirtyMinuteBinSort",
                "FifteenMinutePeriodName", "FifteenMinuteBin", "FifteenMinuteBinSort"
            },
            each IsSecond or _ <> "Second"
        ),
        Ordered = Table.ReorderColumns ( ExpandedFifteenMinutePeriod, ColumnOrder ),
        Result =
            if UseSpacedNames then
                Table.RenameColumns ( Ordered, SpacedNameMap )
            else
                Ordered
    in
        Result