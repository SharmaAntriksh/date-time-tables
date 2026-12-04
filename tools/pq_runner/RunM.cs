// Evaluates Power Query (M) queries with the mashup engine that ships with
// Power BI Desktop, for the Power Query tests (date/tests/test_power_query.py,
// time/tests/test_time_parity.py). Compiled on the fly by mashup.py with the
// .NET Framework C# compiler (csc.exe); not used in CI.
//
//   RunM.exe <PowerBIDesktopBin> <sectionFile> <culture|-> <outDir> <query> [<query> ...]
//
// Each query is written to <outDir>\<query>.tsv (header row, tab separated;
// dates as yyyy-MM-dd, logicals as 0/1, null as empty). An evaluation error is
// written to <outDir>\<query>.error.txt instead.
using System;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Text;
using System.Threading;

static class RunM
{
    static string bin;

    static int Main(string[] args)
    {
        if (args.Length < 5)
        {
            Console.Error.WriteLine("usage: RunM.exe <bin> <sectionFile> <culture|-> <outDir> <query> [<query> ...]");
            return 2;
        }
        bin = args[0];
        AppDomain.CurrentDomain.AssemblyResolve += (s, e) =>
        {
            string p = Path.Combine(bin, new AssemblyName(e.Name).Name + ".dll");
            return File.Exists(p) ? Assembly.LoadFrom(p) : null;
        };
        if (args[2] != "-")
        {
            var ci = new CultureInfo(args[2]);
            Thread.CurrentThread.CurrentCulture = ci;
            Thread.CurrentThread.CurrentUICulture = ci;
            CultureInfo.DefaultThreadCurrentCulture = ci;
            CultureInfo.DefaultThreadCurrentUICulture = ci;
        }
        string section = File.ReadAllText(args[1]);
        for (int q = 4; q < args.Length; q++)
        {
            string name = args[q];
            try
            {
                File.WriteAllText(Path.Combine(args[3], name + ".tsv"), Evaluate(section, name), new UTF8Encoding(false));
            }
            catch (Exception ex)
            {
                File.WriteAllText(Path.Combine(args[3], name + ".error.txt"), ex.Message, new UTF8Encoding(false));
            }
        }
        return 0;
    }

    // Kept separate so the Microsoft.Data.Mashup types load only after the
    // AssemblyResolve handler above is installed.
    static string Evaluate(string section, string query)
    {
        var b = new Microsoft.Data.Mashup.MashupConnectionStringBuilder();
        b.Mashup = section;
        b.Location = query;
        using (var conn = new Microsoft.Data.Mashup.MashupConnection(b.ConnectionString))
        {
            conn.Open();
            var cmd = conn.CreateCommand();
            cmd.CommandText = query;
            cmd.CommandTimeout = 1200;
            using (var r = cmd.ExecuteReader())
            {
                var sb = new StringBuilder();
                for (int i = 0; i < r.FieldCount; i++) sb.Append(i > 0 ? "\t" : "").Append(r.GetName(i));
                sb.Append("\n");
                while (r.Read())
                {
                    for (int i = 0; i < r.FieldCount; i++)
                    {
                        object v = r.GetValue(i);
                        string t = v == null || v is DBNull ? ""
                                 : v is DateTime ? ((DateTime)v).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)
                                 : v is DateTimeOffset ? ((DateTimeOffset)v).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)
                                 : v is bool ? (((bool)v) ? "1" : "0")
                                 : Convert.ToString(v, CultureInfo.InvariantCulture);
                        sb.Append(i > 0 ? "\t" : "").Append(t);
                    }
                    sb.Append("\n");
                }
                return sb.ToString();
            }
        }
    }
}
