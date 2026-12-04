// Runs DAX queries against a Power BI Desktop (or Analysis Services) engine,
// for the DAX tests (date/tests/test_dax.py, time/tests/test_time_dax.py).
// Compiled on the fly by daxquery.py with the .NET Framework C# compiler
// (csc.exe); not used in CI. Queries are read-only (EVALUATE ...).
//
//   RunDax.exe <PowerBIDesktopBin> <connectionString> <outDir> <queryFile> [<queryFile> ...]
//
// Each <name>.dax query file is written to <outDir>\<name>.tsv (header row, tab
// separated, no quoting; dates as yyyy-MM-dd, times of day as HH:mm:ss,
// logicals as 0/1, blank as empty). An error is written to
// <outDir>\<name>.error.txt instead, including for a value with a tab or line
// break, which this format cannot hold.
using System;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;

static class RunDax
{
    static string bin;

    static int Main(string[] args)
    {
        if (args.Length < 4)
        {
            Console.Error.WriteLine("usage: RunDax.exe <bin> <connectionString> <outDir> <queryFile> [<queryFile> ...]");
            return 2;
        }
        bin = args[0];
        AppDomain.CurrentDomain.AssemblyResolve += (s, e) =>
        {
            string p = Path.Combine(bin, new AssemblyName(e.Name).Name + ".dll");
            return File.Exists(p) ? Assembly.LoadFrom(p) : null;
        };
        try
        {
            return Run(args);
        }
        catch (Exception ex)  // e.g. no engine on that port: report it, don't crash
        {
            Console.Error.WriteLine(ex.Message);
            return 1;
        }
    }

    // Kept separate so the ADOMD types load only after the AssemblyResolve
    // handler above is installed.
    static int Run(string[] args)
    {
        using (var conn = new Microsoft.AnalysisServices.AdomdClient.AdomdConnection(args[1]))
        {
            conn.Open();
            for (int q = 3; q < args.Length; q++)
            {
                string name = Path.GetFileNameWithoutExtension(args[q]);
                try
                {
                    File.WriteAllText(Path.Combine(args[2], name + ".tsv"),
                        Evaluate(conn, File.ReadAllText(args[q])), new UTF8Encoding(false));
                }
                catch (Exception ex)
                {
                    File.WriteAllText(Path.Combine(args[2], name + ".error.txt"), ex.Message, new UTF8Encoding(false));
                }
            }
        }
        return 0;
    }

    static string Name(string n)
    {
        // "Table[Column]" or "[Column]" -> "Column"
        int i = n.IndexOf('[');
        return i >= 0 && n.EndsWith("]") ? n.Substring(i + 1, n.Length - i - 2) : n;
    }

    static string Cell(string t)
    {
        if (t.IndexOfAny(new[] { '\t', '\n', '\r' }) >= 0)
            throw new InvalidDataException("A value contains a tab or line break, which the TSV output cannot hold: " + t);
        return t;
    }

    static string Evaluate(Microsoft.AnalysisServices.AdomdClient.AdomdConnection conn, string query)
    {
        var cmd = conn.CreateCommand();
        cmd.CommandText = query;
        cmd.CommandTimeout = 1200;
        using (var r = cmd.ExecuteReader())
        {
            var sb = new StringBuilder();
            for (int i = 0; i < r.FieldCount; i++) sb.Append(i > 0 ? "\t" : "").Append(Cell(Name(r.GetName(i))));
            sb.Append("\n");
            while (r.Read())
            {
                for (int i = 0; i < r.FieldCount; i++)
                {
                    object v = r.GetValue(i);
                    string t;
                    if (v == null || v is DBNull) t = "";
                    else if (v is DateTime)
                    {
                        var d = (DateTime)v;
                        t = d.Date == new DateTime(1899, 12, 30) && d.TimeOfDay != TimeSpan.Zero
                                ? d.ToString("HH:mm:ss", CultureInfo.InvariantCulture)
                            : d.TimeOfDay == TimeSpan.Zero ? d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)
                            : d.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
                    }
                    else if (v is bool) t = ((bool)v) ? "1" : "0";
                    else t = Convert.ToString(v, CultureInfo.InvariantCulture);
                    sb.Append(i > 0 ? "\t" : "").Append(Cell(t));
                }
                sb.Append("\n");
            }
            return sb.ToString();
        }
    }
}
