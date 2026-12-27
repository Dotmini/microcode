// Native Windows Studios: Science, RemoteX, Scenario, Embedded & IoT, Extension Marketplace,
// Database, Containers, CI/CD Pipelines, and Cloud GPU Hub.
// Strict C# 5 (.NET Framework 4.8, zero NuGet dependencies).
using System;
using System.Collections;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.IO.Compression;
using System.IO.Ports;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public static class AppStateStudioExtensions
    {
        public static void OpenFile(this AppState app, string path)
        {
            if (app != null && !string.IsNullOrEmpty(path)) app.LoadFile(path);
        }
    }

    public class StudioExecResult
    {
        public int ExitCode;
        public string StdOut = "";
        public string StdErr = "";
        public long ElapsedMs;
        public bool TimedOut;
        public bool Ok { get { return !TimedOut && ExitCode == 0; } }
        public string Combined
        {
            get
            {
                if (string.IsNullOrEmpty(StdErr)) return StdOut ?? "";
                if (string.IsNullOrEmpty(StdOut)) return StdErr;
                return StdOut.TrimEnd() + "\n" + StdErr;
            }
        }
    }

    public static class StudioProcess
    {
        public static bool IsWindows
        {
            get
            {
                PlatformID p = Environment.OSVersion.Platform;
                return p == PlatformID.Win32NT || p == PlatformID.Win32Windows || p == PlatformID.Win32S || p == PlatformID.WinCE;
            }
        }

        public static string QuoteArg(string s)
        {
            if (s == null) return "\"\"";
            return "\"" + s.Replace("\"", "\\\"") + "\"";
        }

        public static string PosixSingleQuote(string s)
        {
            return "'" + (s ?? "").Replace("'", "'\\''") + "'";
        }

        public static StudioExecResult RunArgs(string exe, IEnumerable<string> argList, string workDir, int timeoutMs, Action<string> onLine)
        {
            var res = new StudioExecResult();
            var sw = Stopwatch.StartNew();
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = exe,
                    WorkingDirectory = (!string.IsNullOrEmpty(workDir) && Directory.Exists(workDir)) ? workDir : Environment.CurrentDirectory,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };
                if (argList != null)
                {
#if NET8_0_OR_GREATER
                    foreach (var a in argList) psi.ArgumentList.Add(a ?? "");
#else
                    psi.Arguments = string.Join(" ", argList.Select(a => McpConnection.Quote(a ?? "")));
#endif
                }
                using (var proc = new Process { StartInfo = psi })
                {
                    var outSb = new StringBuilder();
                    var errSb = new StringBuilder();
                    var gate = new object();
                    proc.OutputDataReceived += delegate(object s, DataReceivedEventArgs e)
                    {
                        if (e.Data == null) return;
                        lock (gate) { outSb.AppendLine(e.Data); }
                        if (onLine != null) onLine(e.Data);
                    };
                    proc.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e)
                    {
                        if (e.Data == null) return;
                        lock (gate) { errSb.AppendLine(e.Data); }
                        if (onLine != null) onLine(e.Data);
                    };
                    proc.Start();
                    proc.BeginOutputReadLine();
                    proc.BeginErrorReadLine();
                    int wait = timeoutMs > 0 ? timeoutMs : 30000;
                    if (!proc.WaitForExit(wait))
                    {
                        res.TimedOut = true;
                        try { proc.Kill(); } catch { }
                        res.ExitCode = -1;
                    }
                    else
                    {
                        proc.WaitForExit();
                        res.ExitCode = proc.ExitCode;
                    }
                    lock (gate)
                    {
                        res.StdOut = outSb.ToString();
                        res.StdErr = errSb.ToString();
                    }
                }
            }
            catch (Exception ex)
            {
                res.ExitCode = -1;
                res.StdErr = ex.Message;
            }
            sw.Stop();
            res.ElapsedMs = sw.ElapsedMilliseconds;
            return res;
        }

        public static StudioExecResult Run(string exe, string args, string workDir, int timeoutMs, Action<string> onLine)
        {
            var res = new StudioExecResult();
            var sw = Stopwatch.StartNew();
            try
            {
                var psi = new ProcessStartInfo
                {
                    FileName = exe,
                    Arguments = args ?? "",
                    WorkingDirectory = (!string.IsNullOrEmpty(workDir) && Directory.Exists(workDir)) ? workDir : Environment.CurrentDirectory,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };
                using (var proc = new Process { StartInfo = psi })
                {
                    var outSb = new StringBuilder();
                    var errSb = new StringBuilder();
                    var gate = new object();
                    proc.OutputDataReceived += delegate(object s, DataReceivedEventArgs e)
                    {
                        if (e.Data == null) return;
                        lock (gate) { outSb.AppendLine(e.Data); }
                        if (onLine != null) onLine(e.Data);
                    };
                    proc.ErrorDataReceived += delegate(object s, DataReceivedEventArgs e)
                    {
                        if (e.Data == null) return;
                        lock (gate) { errSb.AppendLine(e.Data); }
                        if (onLine != null) onLine(e.Data);
                    };
                    proc.Start();
                    proc.BeginOutputReadLine();
                    proc.BeginErrorReadLine();
                    int wait = timeoutMs > 0 ? timeoutMs : 30000;
                    if (!proc.WaitForExit(wait))
                    {
                        res.TimedOut = true;
                        try { proc.Kill(); } catch { }
                        res.ExitCode = -1;
                    }
                    else
                    {
                        proc.WaitForExit();
                        res.ExitCode = proc.ExitCode;
                    }
                    lock (gate)
                    {
                        res.StdOut = outSb.ToString();
                        res.StdErr = errSb.ToString();
                    }
                }
            }
            catch (Exception ex)
            {
                res.ExitCode = -1;
                res.StdErr = ex.Message;
            }
            sw.Stop();
            res.ElapsedMs = sw.ElapsedMilliseconds;
            return res;
        }

        public static StudioExecResult RunShell(string command, string workDir, int timeoutMs, Action<string> onLine)
        {
            string cmd = command ?? "";
            if (IsWindows)
            {
                if (cmd.IndexOf('\n') >= 0 || cmd.IndexOf('\r') >= 0)
                {
                    string tmpCmd = Path.Combine(Path.GetTempPath(), "mc-step-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".cmd");
                    try
                    {
                        string normalized = cmd.Replace("\r\n", "\n").Replace("\r", "\n").Replace("\n", "\r\n");
                        File.WriteAllText(tmpCmd, "@echo off\r\n" + normalized + "\r\n", new UTF8Encoding(false));
                        return Run("cmd.exe", "/d /c " + QuoteArg(tmpCmd), workDir, timeoutMs, onLine);
                    }
                    finally { try { File.Delete(tmpCmd); } catch { } }
                }
                return Run("cmd.exe", "/d /c " + cmd, workDir, timeoutMs, onLine);
            }
            return Run("/bin/sh", "-c " + QuoteArg(cmd), workDir, timeoutMs, onLine);
        }

        public static string FindExecutable(params string[] candidates)
        {
            if (candidates == null) return null;
            for (int i = 0; i < candidates.Length; i++)
            {
                string c = candidates[i];
                if (string.IsNullOrEmpty(c)) continue;
                if (Path.IsPathRooted(c))
                {
                    if (File.Exists(c)) return c;
                    continue;
                }
                string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
                string[] dirs = pathEnv.Split(Path.PathSeparator);
                for (int d = 0; d < dirs.Length; d++)
                {
                    if (string.IsNullOrWhiteSpace(dirs[d])) continue;
                    string full = Path.Combine(dirs[d].Trim(), c);
                    if (File.Exists(full)) return full;
                    if (IsWindows && !c.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) && File.Exists(full + ".exe"))
                        return full + ".exe";
                }
            }
            return null;
        }
    }

    internal static class StudioUi
    {
        public static UIElement Header(string icon, string title, string subtitle, params UIElement[] rightControls)
        {
            var t = Theme.Current;
            var row = V.H(8,
                Sym.Icon(icon, 15, t.Accent),
                V.VLead(1,
                    V.T(title, 13.5, FontWeights.SemiBold, t.Primary),
                    string.IsNullOrEmpty(subtitle) ? null : V.T(subtitle, 10.5, FontWeights.Normal, t.Secondary)),
                V.Sp());
            if (rightControls != null)
            {
                for (int i = 0; i < rightControls.Length; i++)
                    if (rightControls[i] != null) row.Children.Add(rightControls[i]);
            }
            return V.Box(row, V.P(14, 10), t.PanelBackground, 0, t.Separator, 0);
        }

        public static Btn PillButton(string label, string icon, bool accent, Action onClick)
        {
            var t = Theme.Current;
            Brush bg = accent ? t.Accent : t.P(0.08);
            Brush fg = accent ? Brushes.White : t.Primary;
            var content = string.IsNullOrEmpty(icon)
                ? (UIElement)V.T(label, 11.5, FontWeights.SemiBold, fg)
                : V.H(5, Sym.Icon(icon, 11, fg), V.T(label, 11.5, FontWeights.SemiBold, fg));
            var b = V.Button(V.Box(content, V.P(10, 5), bg, 6), onClick);
            b.Cursor = Cursors.Hand;
            return b;
        }

        public static UIElement TabBar(string[] labels, int activeIdx, Action<int> onSelect)
        {
            var t = Theme.Current;
            var row = V.H(4);
            for (int i = 0; i < labels.Length; i++)
            {
                int idx = i;
                bool active = idx == activeIdx;
                var tab = V.Button(
                    V.Box(V.T(labels[i], 11.5, active ? FontWeights.SemiBold : FontWeights.Normal, active ? t.Primary : t.Secondary),
                        V.P(10, 4), active ? t.P(0.14) : Brushes.Transparent, 5),
                    delegate { onSelect(idx); });
                tab.Cursor = Cursors.Hand;
                row.Children.Add(tab);
            }
            return V.Box(row, V.P(3), t.P(0.05), 7);
        }

        public static Grid SafeField(string placeholder, string initial, double fontSize, out TextBox box)
        {
            var t = Theme.Current;
            var g = new Grid();
            var ph = V.T(placeholder, fontSize, FontWeights.Normal, t.Tertiary);
            ph.IsHitTestVisible = false;
            ph.Margin = new Thickness(4, 0, 0, 0);
            TextBox tb;
            if (Application.Current != null && Application.Current.TryFindResource("PlainTextBox") != null)
            {
                tb = Styles.PlainField(placeholder, fontSize, t.Primary);
            }
            else
            {
                tb = new TextBox
                {
                    Background = Brushes.Transparent,
                    BorderThickness = new Thickness(0),
                    FontFamily = UIFonts.UI,
                    FontSize = fontSize,
                    Foreground = t.Primary,
                    VerticalContentAlignment = VerticalAlignment.Center
                };
            }
            tb.Text = initial ?? "";
            ph.Visibility = tb.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed;
            tb.TextChanged += delegate { ph.Visibility = tb.Text.Length == 0 ? Visibility.Visible : Visibility.Collapsed; };
            g.Children.Add(ph);
            g.Children.Add(tb);
            box = tb;
            return g;
        }

        public static Border InputBox(string placeholder, string initial, double minWidth, out TextBox box)
        {
            var t = Theme.Current;
            var g = SafeField(placeholder, initial, 12, out box);
            if (minWidth > 0) g.MinWidth = minWidth;
            return V.Box(g, V.P(8, 5), t.ControlBackground, 6, t.Separator, 1);
        }

        public static TextBox MultiLineEditor(string initial, bool readOnly, bool mono)
        {
            var t = Theme.Current;
            return new TextBox
            {
                Text = initial ?? "",
                IsReadOnly = readOnly,
                AcceptsReturn = true,
                AcceptsTab = true,
                TextWrapping = TextWrapping.Wrap,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                FontFamily = mono ? UIFonts.Mono : UIFonts.UI,
                FontSize = 12,
                Foreground = t.EditorText,
                Background = t.EditorBackground,
                BorderBrush = t.Separator,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(8),
                CaretBrush = t.Primary
            };
        }

        public static UIElement MetricCard(string label, string value, Brush accent)
        {
            var t = Theme.Current;
            return V.Box(
                V.VLead(2,
                    V.T(label, 10, FontWeights.Medium, t.Secondary),
                    V.T(value, 14, FontWeights.SemiBold, accent ?? t.Primary)),
                V.P(12, 8), t.ElevatedBackground, 8, t.Separator, 1);
        }

        public static ScrollViewer Scroller(UIElement child)
        {
            return new ScrollViewer
            {
                Content = child,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled
            };
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 1. SCIENCE STUDIO (Bioinformatics, PubChem/PDB/UniProt/AlphaFold, AF3 JSON)
    // ═════════════════════════════════════════════════════════════════════════════

    public class FastaRecord
    {
        public string Header = "";
        public string Id = "";
        public string Description = "";
        public string Sequence = "";
    }

    public class ProteinAnalysis
    {
        public string Id = "";
        public int Length;
        public double MolecularWeightDa;
        public double MolecularWeightKDa;
        public double TheoreticalPI;
        public double NetChargeAtPh74;
        public double Gravy;
        public Dictionary<char, int> Composition = new Dictionary<char, int>();
        public Dictionary<char, double> CompositionPct = new Dictionary<char, double>();
        public List<char> InvalidCharacters = new List<char>();
    }

    public class MoleculeLookupResult
    {
        public bool Ok;
        public string Error = "";
        public string Query = "";
        public string Cid = "";
        public string Formula = "";
        public string MolecularWeight = "";
        public string CanonicalSmiles = "";
        public string IupacName = "";
        public string XLogP = "";
        public string Tpsa = "";
        public string RawJson = "";
    }

    public class BioEntryResult
    {
        public bool Ok;
        public string Source = "";
        public string Id = "";
        public string Title = "";
        public string Organism = "";
        public string Details = "";
        public string Sequence = "";
        public string ModelUrl = "";
        public string Error = "";
        public string RawJson = "";
    }

    public static class ScienceService
    {
        static readonly Dictionary<char, double> ResidueMass = new Dictionary<char, double>
        {
            {'A', 71.0788}, {'R', 156.1875}, {'N', 114.1038}, {'D', 115.0886}, {'C', 103.1388},
            {'E', 129.1155}, {'Q', 128.1307}, {'G', 57.0519},  {'H', 137.1411}, {'I', 113.1594},
            {'L', 113.1594}, {'K', 128.1741}, {'M', 131.1926}, {'F', 147.1766}, {'P', 97.1167},
            {'S', 87.0782},  {'T', 101.1051}, {'W', 186.2132}, {'Y', 163.1760}, {'V', 99.1326},
            {'U', 150.0388}, {'O', 237.3018}, {'X', 110.0}
        };

        static readonly Dictionary<char, double> Hydropathy = new Dictionary<char, double>
        {
            {'A', 1.8},  {'R', -4.5}, {'N', -3.5}, {'D', -3.5}, {'C', 2.5},
            {'Q', -3.5}, {'E', -3.5}, {'G', -0.4}, {'H', -3.2}, {'I', 4.5},
            {'L', 3.8},  {'K', -3.9}, {'M', 1.9},  {'F', 2.8},  {'P', -1.6},
            {'S', -0.8}, {'T', -0.7}, {'W', -0.9}, {'Y', -1.3}, {'V', 4.2}
        };

        const double H2OMass = 18.01528;

        public static List<FastaRecord> ParseFasta(string text)
        {
            var list = new List<FastaRecord>();
            if (string.IsNullOrWhiteSpace(text)) return list;
            string[] lines = text.Replace("\r\n", "\n").Split('\n');
            FastaRecord cur = null;
            var seq = new StringBuilder();
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i].Trim();
                if (line.Length == 0) continue;
                if (line.StartsWith(">"))
                {
                    if (cur != null)
                    {
                        cur.Sequence = seq.ToString();
                        list.Add(cur);
                    }
                    string hdr = line.Substring(1).Trim();
                    int sp = hdr.IndexOf(' ');
                    string id = sp > 0 ? hdr.Substring(0, sp) : hdr;
                    string desc = sp > 0 ? hdr.Substring(sp + 1).Trim() : "";
                    cur = new FastaRecord { Header = hdr, Id = id, Description = desc };
                    seq.Clear();
                }
                else
                {
                    if (cur == null) cur = new FastaRecord { Header = "seq_1", Id = "seq_1", Description = "" };
                    for (int k = 0; k < line.Length; k++)
                    {
                        char ch = char.ToUpperInvariant(line[k]);
                        if (ch >= 'A' && ch <= 'Z') seq.Append(ch);
                    }
                }
            }
            if (cur != null)
            {
                cur.Sequence = seq.ToString();
                if (cur.Sequence.Length > 0 || !string.IsNullOrEmpty(cur.Header)) list.Add(cur);
            }
            return list;
        }

        public static double NetChargeAtPh(string sequence, double ph)
        {
            if (string.IsNullOrEmpty(sequence)) return 0.0;
            int nD = 0, nE = 0, nC = 0, nY = 0, nH = 0, nK = 0, nR = 0;
            for (int i = 0; i < sequence.Length; i++)
            {
                switch (char.ToUpperInvariant(sequence[i]))
                {
                    case 'D': nD++; break;
                    case 'E': nE++; break;
                    case 'C': nC++; break;
                    case 'Y': nY++; break;
                    case 'H': nH++; break;
                    case 'K': nK++; break;
                    case 'R': nR++; break;
                }
            }
            double pos =
                1.0 / (1.0 + Math.Pow(10.0, ph - 8.6)) +
                nH / (1.0 + Math.Pow(10.0, ph - 6.5)) +
                nK / (1.0 + Math.Pow(10.0, ph - 10.8)) +
                nR / (1.0 + Math.Pow(10.0, ph - 12.5));
            double neg =
                1.0 / (1.0 + Math.Pow(10.0, 3.6 - ph)) +
                nD / (1.0 + Math.Pow(10.0, 3.9 - ph)) +
                nE / (1.0 + Math.Pow(10.0, 4.1 - ph)) +
                nC / (1.0 + Math.Pow(10.0, 8.5 - ph)) +
                nY / (1.0 + Math.Pow(10.0, 10.1 - ph));
            return pos - neg;
        }

        public static double ComputeTheoreticalPI(string sequence)
        {
            if (string.IsNullOrEmpty(sequence)) return 0.0;
            double lo = 0.0, hi = 14.0;
            for (int iter = 0; iter < 50; iter++)
            {
                double mid = 0.5 * (lo + hi);
                double q = NetChargeAtPh(sequence, mid);
                if (q > 0.0) lo = mid; else hi = mid;
            }
            return Math.Round(0.5 * (lo + hi), 2);
        }

        public static ProteinAnalysis AnalyzeProtein(string sequenceOrFasta)
        {
            var records = ParseFasta(sequenceOrFasta);
            string id = records.Count > 0 ? records[0].Id : "seq_1";
            string seq = records.Count > 0 ? records[0].Sequence : "";
            var a = new ProteinAnalysis { Id = id, Length = seq.Length };
            if (seq.Length == 0) return a;

            double mw = H2OMass;
            double gravySum = 0.0;
            int gravyCount = 0;

            for (int i = 0; i < seq.Length; i++)
            {
                char aa = seq[i];
                int cnt;
                a.Composition.TryGetValue(aa, out cnt);
                a.Composition[aa] = cnt + 1;

                double mass;
                if (ResidueMass.TryGetValue(aa, out mass))
                {
                    mw += mass;
                }
                else
                {
                    mw += 110.0;
                    if (!a.InvalidCharacters.Contains(aa)) a.InvalidCharacters.Add(aa);
                }

                double hp;
                if (Hydropathy.TryGetValue(aa, out hp))
                {
                    gravySum += hp;
                    gravyCount++;
                }
            }

            foreach (var kv in a.Composition)
            {
                a.CompositionPct[kv.Key] = Math.Round(100.0 * kv.Value / seq.Length, 2);
            }

            a.MolecularWeightDa = Math.Round(mw, 2);
            a.MolecularWeightKDa = Math.Round(mw / 1000.0, 4);
            a.TheoreticalPI = ComputeTheoreticalPI(seq);
            a.NetChargeAtPh74 = Math.Round(NetChargeAtPh(seq, 7.4), 2);
            a.Gravy = gravyCount > 0 ? Math.Round(gravySum / gravyCount, 3) : 0.0;
            return a;
        }

        public static async Task<MoleculeLookupResult> LookupPubChemAsync(string query)
        {
            var res = new MoleculeLookupResult { Query = query ?? "" };
            string q = (query ?? "").Trim();
            if (q.Length == 0) { res.Error = "Enter a compound name, CID, or SMILES."; return res; }
            try
            {
                string mode = "name";
                int cidNum;
                if (int.TryParse(q, out cidNum)) mode = "cid";
                else if (q.Contains("=") || q.Contains("(") || q.Contains("#") || q.Contains("[")) mode = "smiles";

                string enc = Uri.EscapeDataString(q);
                string url = "https://pubchem.ncbi.nlm.nih.gov/rest/pug/compound/" + mode + "/" + enc +
                    "/property/MolecularFormula,MolecularWeight,CanonicalSMILES,IUPACName,XLogP,TPSA/JSON";
                string body = await DotminiNet.Http.GetStringAsync(url);
                res.RawJson = body;
                var root = DJ.Obj(body);
                var pt = DJ.Child(root, "PropertyTable");
                var props = DJ.Arr(pt, "Properties");
                if (props == null || props.Count == 0)
                {
                    res.Error = "No compound found in PubChem.";
                    return res;
                }
                var p = props[0] as Dictionary<string, object>;
                res.Cid = DJ.Str(p, "CID") ?? "";
                res.Formula = DJ.Str(p, "MolecularFormula") ?? "";
                res.MolecularWeight = DJ.Str(p, "MolecularWeight") ?? "";
                res.CanonicalSmiles = DJ.Str(p, "CanonicalSMILES") ?? DJ.Str(p, "ConnectivitySMILES") ?? "";
                res.IupacName = DJ.Str(p, "IUPACName") ?? "";
                res.XLogP = DJ.Str(p, "XLogP") ?? "";
                res.Tpsa = DJ.Str(p, "TPSA") ?? "";
                res.Ok = true;
            }
            catch (Exception ex)
            {
                res.Error = ex.Message;
            }
            return res;
        }

        public static async Task<BioEntryResult> LookupUniProtAsync(string accession)
        {
            var res = new BioEntryResult { Source = "UniProt", Id = (accession ?? "").Trim() };
            if (res.Id.Length == 0) { res.Error = "Enter a UniProt accession (e.g. P01308)."; return res; }
            try
            {
                string url = "https://rest.uniprot.org/uniprotkb/" + Uri.EscapeDataString(res.Id) + ".json";
                string body = await DotminiNet.Http.GetStringAsync(url);
                res.RawJson = body;
                var o = DJ.Obj(body);
                if (o == null) { res.Error = "Invalid UniProt JSON."; return res; }
                var pd = DJ.Child(o, "proteinDescription");
                var rec = DJ.Child(pd, "recommendedName");
                var fn = DJ.Child(rec, "fullName");
                res.Title = DJ.Str(fn, "value") ?? DJ.Str(o, "uniProtkbId") ?? res.Id;
                var org = DJ.Child(o, "organism");
                res.Organism = DJ.Str(org, "scientificName") ?? "";
                var seqObj = DJ.Child(o, "sequence");
                res.Sequence = DJ.Str(seqObj, "value") ?? "";
                res.Details = "Length: " + (DJ.Str(seqObj, "length") ?? res.Sequence.Length.ToString()) + " aa";
                res.Ok = true;
            }
            catch (Exception ex) { res.Error = ex.Message; }
            return res;
        }

        public static async Task<BioEntryResult> LookupPdbAsync(string pdbId)
        {
            var res = new BioEntryResult { Source = "RCSB PDB", Id = (pdbId ?? "").Trim().ToUpperInvariant() };
            if (res.Id.Length == 0) { res.Error = "Enter a PDB ID (e.g. 4HHB)."; return res; }
            try
            {
                string url = "https://data.rcsb.org/rest/v1/core/entry/" + Uri.EscapeDataString(res.Id);
                string body = await DotminiNet.Http.GetStringAsync(url);
                res.RawJson = body;
                var o = DJ.Obj(body);
                if (o == null) { res.Error = "Invalid RCSB PDB response."; return res; }
                var st = DJ.Child(o, "struct");
                res.Title = DJ.Str(st, "title") ?? res.Id;
                var exptl = DJ.Arr(o, "exptl");
                string method = "";
                if (exptl != null && exptl.Count > 0)
                    method = DJ.Str(exptl[0] as Dictionary<string, object>, "method") ?? "";
                var info = DJ.Child(o, "rcsb_entry_info");
                var resArr = DJ.Arr(info, "resolution_combined");
                string resol = (resArr != null && resArr.Count > 0) ? Convert.ToString(resArr[0], CultureInfo.InvariantCulture) + " A" : "";
                res.Details = (method + (string.IsNullOrEmpty(resol) ? "" : " | " + resol)).Trim();
                res.ModelUrl = "https://files.rcsb.org/download/" + res.Id + ".cif";
                res.Ok = true;
            }
            catch (Exception ex) { res.Error = ex.Message; }
            return res;
        }

        public static async Task<BioEntryResult> LookupAlphaFoldAsync(string uniprotId)
        {
            var res = new BioEntryResult { Source = "AlphaFold DB", Id = (uniprotId ?? "").Trim().ToUpperInvariant() };
            if (res.Id.Length == 0) { res.Error = "Enter a UniProt ID (e.g. P01308)."; return res; }
            try
            {
                string url = "https://alphafold.ebi.ac.uk/api/prediction/" + Uri.EscapeDataString(res.Id);
                string body = await DotminiNet.Http.GetStringAsync(url);
                res.RawJson = body;
                var arr = DJ.S.DeserializeObject(body) as object[];
                if (arr == null || arr.Length == 0) { res.Error = "No AlphaFold prediction found."; return res; }
                var o = arr[0] as Dictionary<string, object>;
                res.Title = DJ.Str(o, "gene") ?? DJ.Str(o, "uniprotDescription") ?? res.Id;
                res.Organism = DJ.Str(o, "organismScientificName") ?? "";
                res.Sequence = DJ.Str(o, "uniprotSequence") ?? "";
                res.ModelUrl = DJ.Str(o, "cifUrl") ?? DJ.Str(o, "pdbUrl") ?? "";
                res.Details = "Entry: " + (DJ.Str(o, "entryId") ?? "") + " | pLDDT: " + (DJ.Str(o, "globalMetricValue") ?? "n/a");
                res.Ok = true;
            }
            catch (Exception ex) { res.Error = ex.Message; }
            return res;
        }

        public static string GenerateAlphaFold3Json(string jobName, string proteinSequence, string ligandSmiles, int copies)
        {
            var recs = ParseFasta(proteinSequence);
            string seq = recs.Count > 0 ? recs[0].Sequence : (proteinSequence ?? "").Trim().ToUpperInvariant();
            if (copies < 1) copies = 1;
            var sequences = new List<object>();
            if (!string.IsNullOrEmpty(seq))
            {
                var ids = new List<string>();
                for (int i = 0; i < copies; i++) ids.Add(((char)('A' + (i % 26))).ToString());
                sequences.Add(new Dictionary<string, object>
                {
                    { "protein", new Dictionary<string, object> { { "id", ids.Count == 1 ? (object)ids[0] : ids.ToArray() }, { "sequence", seq } } }
                });
            }
            if (!string.IsNullOrWhiteSpace(ligandSmiles))
            {
                sequences.Add(new Dictionary<string, object>
                {
                    { "ligand", new Dictionary<string, object> { { "id", "L" }, { "smiles", ligandSmiles.Trim() } } }
                });
            }
            var job = new Dictionary<string, object>
            {
                { "name", string.IsNullOrWhiteSpace(jobName) ? "microcode_af3_job" : jobName.Trim() },
                { "modelSeeds", new int[] { 1 } },
                { "sequences", sequences.ToArray() },
                { "dialect", "alphafold3" },
                { "version", 1 }
            };
            return PrettyJson(DJ.Ser(job));
        }

        public static bool ValidateAlphaFold3Json(string json, out List<string> errors)
        {
            errors = new List<string>();
            var root = DJ.Obj(json);
            if (root == null) { errors.Add("Invalid JSON object."); return false; }

            if (string.IsNullOrWhiteSpace(DJ.Str(root, "name")))
                errors.Add("Missing required 'name' field.");

            var seeds = DJ.Arr(root, "modelSeeds");
            if (seeds == null || seeds.Count == 0)
                errors.Add("Missing or empty 'modelSeeds' array.");

            var seqs = DJ.Arr(root, "sequences");
            if (seqs == null || seqs.Count == 0)
            {
                errors.Add("Missing or empty 'sequences' array.");
            }
            else
            {
                for (int i = 0; i < seqs.Count; i++)
                {
                    var item = seqs[i] as Dictionary<string, object>;
                    if (item == null) { errors.Add("sequences[" + i + "] must be an object."); continue; }
                    var prot = DJ.Child(item, "protein");
                    var dna = DJ.Child(item, "dna");
                    var rna = DJ.Child(item, "rna");
                    var lig = DJ.Child(item, "ligand");
                    if (prot == null && dna == null && rna == null && lig == null)
                    {
                        errors.Add("sequences[" + i + "] must specify protein, dna, rna, or ligand.");
                        continue;
                    }
                    if (prot != null)
                    {
                        string s = DJ.Str(prot, "sequence") ?? "";
                        if (s.Length == 0) errors.Add("sequences[" + i + "].protein.sequence is empty.");
                        for (int k = 0; k < s.Length; k++)
                        {
                            char c = char.ToUpperInvariant(s[k]);
                            if (!ResidueMass.ContainsKey(c))
                            {
                                errors.Add("sequences[" + i + "].protein.sequence has invalid amino acid '" + s[k] + "'.");
                                break;
                            }
                        }
                    }
                    if (lig != null && string.IsNullOrWhiteSpace(DJ.Str(lig, "smiles")) && DJ.Arr(lig, "ccdCodes") == null)
                        errors.Add("sequences[" + i + "].ligand requires 'smiles' or 'ccdCodes'.");
                }
            }
            return errors.Count == 0;
        }

        public static string PrettyJson(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return "";
            var sb = new StringBuilder();
            bool inStr = false, esc = false;
            int indent = 0;
            for (int i = 0; i < raw.Length; i++)
            {
                char c = raw[i];
                if (esc) { sb.Append(c); esc = false; continue; }
                if (c == '\\' && inStr) { sb.Append(c); esc = true; continue; }
                if (c == '"') { inStr = !inStr; sb.Append(c); continue; }
                if (inStr) { sb.Append(c); continue; }
                if (c == '{' || c == '[')
                {
                    sb.Append(c);
                    indent++;
                    sb.Append('\n');
                    sb.Append(' ', indent * 2);
                }
                else if (c == '}' || c == ']')
                {
                    indent = Math.Max(0, indent - 1);
                    sb.Append('\n');
                    sb.Append(' ', indent * 2);
                    sb.Append(c);
                }
                else if (c == ',')
                {
                    sb.Append(c);
                    sb.Append('\n');
                    sb.Append(' ', indent * 2);
                }
                else if (c == ':')
                {
                    sb.Append(": ");
                }
                else if (!char.IsWhiteSpace(c))
                {
                    sb.Append(c);
                }
            }
            return sb.ToString();
        }
    }

    /// <summary>ProteinStructureDocument (ScienceService.loadStructure): atoms of a PDB or PDBx/mmCIF file and the counts
    /// shown under the structure preview.</summary>
    public class ProteinStructure
    {
        public class Atom { public double X, Y, Z, B; public string Chain = "", Name = "", Res = ""; public int Seq; public bool Het; }
        public string Name = "", Format = "";
        public readonly List<Atom> Atoms = new List<Atom>();
        public int SourceAtomCount, ResidueCount, LigandCount;
        public List<string> Chains = new List<string>();
        public double? MeanConfidence;
        public bool WasDownsampled;
        /// <summary>CA atoms per chain in file order (the backbone trace that is drawn).</summary>
        public Dictionary<string, List<Atom>> Backbone = new Dictionary<string, List<Atom>>();
    }

    public static class ProteinStructureParser
    {
        public const int MaxRenderedAtoms = 6000;

        public static ProteinStructure Load(string path)
        {
            string ext = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
            var s = Parse(File.ReadAllText(path), ext == "cif" || ext == "mmcif" ? "mmcif" : "pdb");
            s.Name = Path.GetFileName(path);
            return s;
        }

        static double D(string v) { double d; return double.TryParse((v ?? "").Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out d) ? d : double.NaN; }
        static string Col(string line, int start, int len) { if (line.Length <= start) return ""; return line.Substring(start, Math.Min(len, line.Length - start)).Trim(); }

        public static ProteinStructure Parse(string text, string format)
        {
            var s = new ProteinStructure { Format = format == "mmcif" ? "PDBx/mmCIF" : "PDB" };
            var atoms = new List<ProteinStructure.Atom>();
            if (format == "mmcif") ParseCif(text ?? "", atoms); else ParsePdb(text ?? "", atoms);
            s.SourceAtomCount = atoms.Count;
            var residues = new HashSet<string>(); var ligands = new HashSet<string>();
            double bSum = 0; int bN = 0;
            foreach (var a in atoms)
            {
                if (!s.Chains.Contains(a.Chain)) s.Chains.Add(a.Chain);
                if (!a.Het) residues.Add(a.Chain + ":" + a.Seq);
                else if (a.Res != "HOH" && a.Res != "WAT") ligands.Add(a.Chain + ":" + a.Seq + ":" + a.Res);
                if (!double.IsNaN(a.B)) { bSum += a.B; bN++; }
                if (!a.Het && a.Name == "CA")
                {
                    List<ProteinStructure.Atom> trace;
                    if (!s.Backbone.TryGetValue(a.Chain, out trace)) { trace = new List<ProteinStructure.Atom>(); s.Backbone[a.Chain] = trace; }
                    trace.Add(a);
                }
            }
            s.ResidueCount = residues.Count;
            s.LigandCount = ligands.Count;
            if (bN > 0) s.MeanConfidence = bSum / bN;
            int step = atoms.Count > MaxRenderedAtoms ? (int)Math.Ceiling(atoms.Count / (double)MaxRenderedAtoms) : 1;
            s.WasDownsampled = step > 1;
            for (int i = 0; i < atoms.Count; i += step) s.Atoms.Add(atoms[i]);
            return s;
        }

        static void ParsePdb(string text, List<ProteinStructure.Atom> atoms)
        {
            foreach (var line in text.Replace("\r", "").Split('\n'))
            {
                bool atom = line.StartsWith("ATOM  ") || line.StartsWith("ATOM "), het = line.StartsWith("HETATM");
                if (line.StartsWith("ENDMDL")) break; // first model only
                if (!atom && !het) continue;
                int seq; int.TryParse(Col(line, 22, 4), out seq);
                var a = new ProteinStructure.Atom { Name = Col(line, 12, 4), Res = Col(line, 17, 3), Chain = Col(line, 21, 1), Seq = seq, X = D(Col(line, 30, 8)), Y = D(Col(line, 38, 8)), Z = D(Col(line, 46, 8)), B = D(Col(line, 60, 6)), Het = het };
                if (double.IsNaN(a.X) || double.IsNaN(a.Y) || double.IsNaN(a.Z)) continue;
                atoms.Add(a);
            }
        }

        static List<string> CifTokens(string line)
        {
            var list = new List<string>();
            int i = 0;
            while (i < line.Length)
            {
                if (char.IsWhiteSpace(line[i])) { i++; continue; }
                if (line[i] == '\'' || line[i] == '"')
                {
                    char q = line[i]; int end = line.IndexOf(q, i + 1);
                    if (end < 0) end = line.Length;
                    list.Add(line.Substring(i + 1, end - i - 1)); i = end + 1; continue;
                }
                int j = i; while (j < line.Length && !char.IsWhiteSpace(line[j])) j++;
                list.Add(line.Substring(i, j - i)); i = j;
            }
            return list;
        }

        static void ParseCif(string text, List<ProteinStructure.Atom> atoms)
        {
            var lines = text.Replace("\r", "").Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                if (lines[i].Trim() != "loop_") continue;
                var cols = new List<string>();
                int k = i + 1;
                while (k < lines.Length && lines[k].StartsWith("_atom_site.")) { cols.Add(lines[k].Trim().Substring(11)); k++; }
                if (cols.Count == 0) continue;
                Func<string, int> idx = n => cols.IndexOf(n);
                int cGroup = idx("group_PDB"), cX = idx("Cartn_x"), cY = idx("Cartn_y"), cZ = idx("Cartn_z"), cB = idx("B_iso_or_equiv"),
                    cName = idx("label_atom_id"), cRes = idx("label_comp_id"), cChain = idx("auth_asym_id") >= 0 ? idx("auth_asym_id") : idx("label_asym_id"),
                    cSeq = idx("auth_seq_id") >= 0 ? idx("auth_seq_id") : idx("label_seq_id"), cModel = idx("pdbx_PDB_model_num");
                string firstModel = null;
                for (; k < lines.Length; k++)
                {
                    string l = lines[k];
                    if (l.StartsWith("#") || l.StartsWith("loop_") || l.StartsWith("_")) break;
                    var tk = CifTokens(l);
                    if (tk.Count < cols.Count) continue;
                    if (cModel >= 0) { if (firstModel == null) firstModel = tk[cModel]; else if (tk[cModel] != firstModel) break; }
                    int seq; int.TryParse(cSeq >= 0 ? tk[cSeq] : "0", out seq);
                    var a = new ProteinStructure.Atom
                    {
                        Het = cGroup >= 0 && tk[cGroup] == "HETATM", X = D(tk[cX]), Y = D(tk[cY]), Z = D(tk[cZ]), B = cB >= 0 ? D(tk[cB]) : double.NaN,
                        Name = cName >= 0 ? tk[cName].Trim('"') : "", Res = cRes >= 0 ? tk[cRes] : "", Chain = cChain >= 0 ? tk[cChain] : "", Seq = seq
                    };
                    if (cX < 0 || double.IsNaN(a.X) || double.IsNaN(a.Y) || double.IsNaN(a.Z)) continue;
                    atoms.Add(a);
                }
                return;
            }
        }

        /// <summary>Science project index (ScienceProjectContext): artifact files by kind, skipping build / VCS folders.</summary>
        public static Dictionary<string, List<string>> IndexArtifacts(string root, int maxFiles)
        {
            var d = new Dictionary<string, List<string>> { { "Structures", new List<string>() }, { "Sequences", new List<string>() }, { "Results", new List<string>() }, { "Papers", new List<string>() } };
            if (string.IsNullOrEmpty(root) || !Directory.Exists(root)) return d;
            var skip = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".git", "node_modules", ".venv", "venv", "__pycache__", "build", "dist", ".microcode" };
            var stack = new Stack<string>();
            stack.Push(root);
            int seen = 0;
            while (stack.Count > 0 && seen < maxFiles)
            {
                string dir = stack.Pop();
                string[] files, dirs;
                try { files = Directory.GetFiles(dir); dirs = Directory.GetDirectories(dir); }
                catch (IOException) { continue; }
                catch (UnauthorizedAccessException) { continue; }
                foreach (var f in files.OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
                {
                    if (++seen > maxFiles) break;
                    string k = KindOf(f);
                    if (k != null) d[k].Add(f);
                }
                foreach (var sub in dirs) if (!skip.Contains(Path.GetFileName(sub))) stack.Push(sub);
            }
            return d;
        }

        public static string KindOf(string path)
        {
            switch (Path.GetExtension(path).TrimStart('.').ToLowerInvariant())
            {
                case "pdb": case "ent": case "cif": case "mmcif": return "Structures";
                case "fasta": case "fa": case "faa": case "fna": case "a3m": return "Sequences";
                case "png": case "jpg": case "jpeg": case "gif": case "webp": case "bmp": case "tiff": case "svg": case "html": case "htm": case "csv": case "tsv": return "Results";
                case "tex": case "bib": case "pdf": return "Papers";
                default: return null;
            }
        }
    }

    /// <summary>Protein preview (the Mac renders SceneKit): an orthographic CA trace / atom cloud, drag to rotate.</summary>
    public class StructureCanvas : FrameworkElement
    {
        readonly ProteinStructure _s;
        double _yaw = 0.6, _pitch = -0.3;
        Point? _drag;
        public bool ShowBackbone = true;
        static readonly Color[] Palette = { Color.FromRgb(10, 132, 255), Color.FromRgb(255, 159, 10), Color.FromRgb(50, 215, 75), Color.FromRgb(191, 90, 242), Color.FromRgb(255, 69, 58), Color.FromRgb(100, 210, 255), Color.FromRgb(255, 214, 10) };

        public StructureCanvas(ProteinStructure s)
        {
            _s = s;
            ClipToBounds = true;
            Cursor = Cursors.SizeAll;
            MouseLeftButtonDown += (o, e) => { _drag = e.GetPosition(this); CaptureMouse(); };
            MouseMove += (o, e) =>
            {
                if (_drag == null) return;
                var p = e.GetPosition(this);
                _yaw += (p.X - _drag.Value.X) * 0.01; _pitch += (p.Y - _drag.Value.Y) * 0.01;
                _drag = p; InvalidateVisual();
            };
            MouseLeftButtonUp += (o, e) => { _drag = null; ReleaseMouseCapture(); };
        }

        protected override void OnRender(DrawingContext dc)
        {
            dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, ActualWidth, ActualHeight));
            if (_s.Atoms.Count == 0) return;
            double cx = _s.Atoms.Average(a => a.X), cy = _s.Atoms.Average(a => a.Y), cz = _s.Atoms.Average(a => a.Z);
            double r = Math.Max(1, _s.Atoms.Max(a => Math.Sqrt((a.X - cx) * (a.X - cx) + (a.Y - cy) * (a.Y - cy) + (a.Z - cz) * (a.Z - cz))));
            double scale = Math.Min(ActualWidth, ActualHeight) * 0.45 / r;
            double cyw = Math.Cos(_yaw), syw = Math.Sin(_yaw), cp = Math.Cos(_pitch), sp = Math.Sin(_pitch);
            Func<ProteinStructure.Atom, Point> proj = a =>
            {
                double x = a.X - cx, y = a.Y - cy, z = a.Z - cz;
                double x1 = x * cyw + z * syw, z1 = -x * syw + z * cyw;
                double y1 = y * cp - z1 * sp;
                return new Point(ActualWidth / 2 + x1 * scale, ActualHeight / 2 - y1 * scale);
            };
            int ci = 0;
            foreach (var chain in _s.Chains)
            {
                var c = Palette[ci++ % Palette.Length];
                List<ProteinStructure.Atom> trace;
                if (ShowBackbone && _s.Backbone.TryGetValue(chain, out trace) && trace.Count > 1)
                {
                    var geo = new StreamGeometry();
                    using (var g = geo.Open())
                    {
                        g.BeginFigure(proj(trace[0]), false, false);
                        for (int i = 1; i < trace.Count; i++)
                        {
                            bool gap = Math.Abs(trace[i].Seq - trace[i - 1].Seq) > 1;
                            if (gap) g.BeginFigure(proj(trace[i]), false, false);
                            else g.LineTo(proj(trace[i]), true, true);
                        }
                    }
                    geo.Freeze();
                    var pen = new Pen(new SolidColorBrush(c), 2.2) { LineJoin = PenLineJoin.Round, StartLineCap = PenLineCap.Round, EndLineCap = PenLineCap.Round };
                    pen.Freeze();
                    dc.DrawGeometry(null, pen, geo);
                }
                else
                {
                    var b = new SolidColorBrush(Color.FromArgb(170, c.R, c.G, c.B)); b.Freeze();
                    foreach (var a in _s.Atoms) if (a.Chain == chain && !a.Het) dc.DrawEllipse(b, null, proj(a), 1.6, 1.6);
                }
            }
            var het = new SolidColorBrush(Color.FromRgb(255, 55, 95)); het.Freeze();
            foreach (var a in _s.Atoms) if (a.Het && a.Res != "HOH" && a.Res != "WAT") dc.DrawEllipse(het, null, proj(a), 2.6, 2.6);
        }
    }

    /// <summary>Port of ScienceModeView: "Science · Research workspace" toolbar (workspace picker, Project / Structure /
    /// Results / Paper, AlphaFold, MedGemma, Analyze in Cells, Research use, Open Artifact); the left column keeps the Windows
    /// science tools (sequence analysis, PubChem / UniProt / PDB / AlphaFold DB lookups, AlphaFold 3 JSON) where the Mac embeds a
    /// science-scoped agent chat; workflows are sent to the workspace agent.</summary>
    public class ScienceStudioView : Grid
    {
        static readonly string[] Panels = { "Project", "Structure", "Results", "Paper" };
        const string PaperPrompt = "Draft a publication-quality LaTeX paper grounded only in this project's indexed context, memory and artifacts. Inspect the relevant wild-type/mutant structures, sequences, figures, data and methods first. Explain the proposed protein malfunction by separating observations, quantitative results, inferences and hypotheses. Include methods, uncertainty, limitations, reproducibility details and only verified citations/identifiers. Write the result to a .tex file in the workspace and ensure it can be previewed in Science Mode.";
        readonly AppState _app;
        int _tab, _panel;
        string _root = Defaults.Str("scienceWorkspaceRoot", ""), _artifact, _loadError;
        Dictionary<string, List<string>> _index;
        bool _indexing, _showBackbone = true;
        ProteinStructure _structure;
        readonly Border _body = new Border(), _toolbar = new Border(), _toolsTabs = new Border(), _panelHost = new Border();
        TextBox _fastaBox, _lookupQuery, _afJobName, _afSeq, _afLigand, _afJsonBox, _lookupOut;
        string _lookupProvider = "PubChem";
        UIElement _proteinResultsPanel;

        public ScienceStudioView() : this(AppState.Shared) { }
        public ScienceStudioView(AppState app)
        {
            _app = app;
            var t = Theme.Current;
            Background = t.EditorBackground;
            if (_root.Length > 0 && !Directory.Exists(_root)) _root = "";
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Children.Add(_toolbar);
            var div = V.Line(t.Separator, true); SetRow(div, 1); Children.Add(div);
            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 420 });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(4) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 360 });
            var left = new DockPanel();
            DockPanel.SetDock(_toolsTabs, Dock.Top);
            left.Children.Add(_toolsTabs);
            left.Children.Add(_body);
            split.Children.Add(left);
            var gs = new GridSplitter { Width = 4, HorizontalAlignment = HorizontalAlignment.Stretch, Background = t.P(0.06) };
            Grid.SetColumn(gs, 1); split.Children.Add(gs);
            Grid.SetColumn(_panelHost, 2); split.Children.Add(_panelHost);
            SetRow(split, 2); Children.Add(split);
            RenderToolbar();
            RenderToolsTabs();
            RenderTab();
            RefreshIndex();
        }

        void Send(string prompt)
        {
            _app.SwitchToMode(EditorMode.AIAgent);
            _app.Notify("agent:send:" + prompt);
        }

        void RenderToolbar()
        {
            var t = Theme.Current;
            Func<string, Action, UIElement> btn = (label, act) => V.Button(V.Box(V.T(label, 11, FontWeights.Medium, t.Primary), V.P(9, 4), t.P(0.07), 5, t.P(0.1), 1), act);
            var seg = StudioUi.TabBar(Panels, _panel, i => { _panel = i; RenderToolbar(); RenderPanel(); });
            var ws = V.Button(V.Box(V.H(5, Sym.Icon("folder", 11, t.Secondary), V.T(_root.Length > 0 ? Path.GetFileName(_root.TrimEnd('\\')) : "Choose research workspace", 11.5, FontWeights.Medium, t.Primary)), V.P(8, 4), t.P(0.05), 5), ChooseWorkspace);
            ws.ToolTip = _root.Length > 0 ? _root : "Scientific artifacts are kept separate from the Editor workspace.";
            var row = V.H(12,
                V.H(6, Sym.Icon("atom", 15, t.Accent), V.T("Science", 14, FontWeights.Bold, t.Primary), V.T("Research workspace", 11, FontWeights.Normal, t.Secondary)),
                V.Size(V.Line(t.Separator, false), 1, 16), ws, seg, V.Sp(),
                btn("AlphaFold", () => { _panel = 0; RenderToolbar(); RenderPanel(); Send("Inspect this scientific project's FASTA/A3M, AlphaFold inputs and existing prediction outputs. Validate the input locally, identify the exact configured pipeline, evaluate pLDDT/PAE/pTM/ipTM where available, and propose or run only a reproducible locally supported next step. Do not treat predictions as experimental evidence."); }),
                btn("MedGemma", () => Send("Prepare a MedGemma research workflow for this project. First inspect the available evidence and current model catalog, then state clearly that MedGemma is not currently exposed by the configured provider if unavailable. Specify the inputs, validation protocol and safety limits; do not substitute an unnamed model silently.")),
                btn("Analyze in Cells", OpenInCells),
                V.Box(V.T("Research use", 10, FontWeights.SemiBold, t.SysOrange), V.P(6, 2), t.Op(t.SysOrange, 0.12), 4),
                btn("Open Artifact", OpenArtifact));
            _toolbar.Child = V.Box(row, V.P(14, 8), t.PanelBackground, 0);
        }

        void RenderToolsTabs()
        {
            var t = Theme.Current;
            _toolsTabs.Child = V.Box(StudioUi.TabBar(new[] { "Protein & FASTA", "PubChem / Bio DB", "AlphaFold 3" }, _tab, idx => { _tab = idx; RenderToolsTabs(); RenderTab(); }), V.P(12, 8), null, 0);
        }

        void ChooseWorkspace()
        {
            var p = Native.PickFolder("Choose Research Workspace", _root.Length > 0 ? _root : _app.WorkspaceFolder);
            if (p == null) return;
            _root = p; Defaults.Set("scienceWorkspaceRoot", p);
            _artifact = null; _structure = null;
            RenderToolbar(); RefreshIndex();
        }

        void RefreshIndex()
        {
            if (_root.Length == 0) { _index = null; RenderPanel(); return; }
            _indexing = true; RenderPanel();
            string root = _root;
            Task.Run(() => ProteinStructureParser.IndexArtifacts(root, 5000)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() => { _indexing = false; _index = tk.Result; RenderPanel(); })));
        }

        void OpenArtifact()
        {
            if (_root.Length == 0) { _loadError = "Choose a Science workspace first. Scientific artifacts are kept separate from the Editor workspace."; _panel = 0; RenderToolbar(); RenderPanel(); ChooseWorkspace(); return; }
            var dlg = new Microsoft.Win32.OpenFileDialog { Title = "Open Scientific Artifact", InitialDirectory = _root };
            if (dlg.ShowDialog() == true) SelectArtifact(dlg.FileName);
        }

        /// <summary>routeActiveArtifact: structures open the Structure panel, papers the Paper panel, everything else Results.</summary>
        void SelectArtifact(string path)
        {
            _artifact = path;
            _structure = null; _loadError = null;
            string kind = ProteinStructureParser.KindOf(path);
            string ext = Path.GetExtension(path).TrimStart('.').ToLowerInvariant();
            _panel = kind == "Structures" ? 1 : (ext == "tex" || ext == "bib" || (kind == "Papers" && ext != "pdf")) ? 3 : (ext == "pdf" && path.IndexOf("paper", StringComparison.OrdinalIgnoreCase) >= 0 ? 3 : 2);
            RenderToolbar(); RenderPanel();
            if (kind == "Structures")
            {
                Task.Run(() => ProteinStructureParser.Load(path)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
                {
                    if (_artifact != path) return;
                    if (tk.IsFaulted) _loadError = tk.Exception.GetBaseException().Message; else _structure = tk.Result;
                    RenderPanel();
                })));
            }
        }

        void OpenInCells()
        {
            string path = _artifact ?? _root;
            string code = "# Science Mode → local Cell analysis\nfrom pathlib import Path\n\nartifact = Path(r\"" + path + "\")\nprint(f\"Artifact: {artifact}\")\nprint(f\"Exists: {artifact.exists()}\")\n\n# Add a reproducible local analysis below. Record package versions,\n# random seeds, units, sample size, and output artifact paths.\n";
            if (NbStore.Docs.Count == 0) NbStore.Load();
            var doc = NbStore.NewDoc("Science · " + (path.Length > 0 ? Path.GetFileName(path.TrimEnd('\\')) : "analysis"));
            doc.Cells.Clear();
            doc.Cells.Add(NbCell.Create("Code", "Python", code));
            NbStore.Docs.Insert(0, doc);
            NbStore.ActiveId = doc.Id;
            NbStore.Save();
            _app.SwitchToMode(EditorMode.Notebook);
            if (NotebookView.Current != null) NotebookView.Current.RenderAll();
        }

        // ── artifact panel ──
        void RenderPanel()
        {
            var t = Theme.Current;
            var head = V.H(8, V.T(Panels[_panel].ToUpperInvariant(), 10, FontWeights.Bold, t.Secondary), V.Sp());
            if (_panel == 1 && _structure != null)
                head.Children.Add(V.H(6, V.T("Backbone", 10.5, FontWeights.Medium, t.Secondary), StudioUi.PillButton(_showBackbone ? "On" : "Off", null, _showBackbone, () => { _showBackbone = !_showBackbone; RenderPanel(); })));
            UIElement body;
            switch (_panel)
            {
                case 0: body = ProjectPanel(); break;
                case 1: body = StructurePanel(); break;
                case 2: body = ResultsPanel(); break;
                default: body = PaperPanel(); break;
            }
            var g = new Grid();
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.Children.Add(V.Box(head, V.P(14, 8), t.PanelBackground, 0));
            Grid.SetRow(body, 1); g.Children.Add(body);
            _panelHost.Child = g;
        }

        static UIElement Section(string title, string body)
        {
            var t = Theme.Current;
            var s = V.VLead(4, V.T(title, 11.5, FontWeights.SemiBold, t.Primary), V.Wrap(V.T(body, 11, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            return V.Self(s, Cross.Stretch);
        }

        static UIElement Empty(string title, string text, UIElement extra)
        {
            var t = Theme.Current;
            var s = V.VLead(10, V.T(title, 15, FontWeights.SemiBold, t.Primary), V.Self(V.Wrap(V.T(text, 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left), Cross.Stretch), extra);
            s.Align = Cross.Stretch;
            return V.Box(s, V.P(20), null, 0);
        }

        UIElement ProjectPanel()
        {
            var t = Theme.Current;
            var col = V.VLead(14);
            col.Align = Cross.Stretch;
            string name = _root.Length > 0 ? Path.GetFileName(_root.TrimEnd('\\')) : "Choose a research workspace";
            col.Children.Add(V.Self(V.H(8, V.VLead(3, V.T(name, 14, FontWeights.SemiBold, t.Primary), V.T(_indexing ? "Indexing scientific artifacts…" : _root.Length > 0 ? "Project-aware scientific context is ready" : "Scientific artifacts are kept separate from the Editor workspace.", 11, FontWeights.Normal, t.Secondary)), V.Sp(),
                _root.Length > 0 ? StudioUi.PillButton("Refresh Context", "arrow.clockwise", false, RefreshIndex) : StudioUi.PillButton("Choose Workspace…", "folder", true, ChooseWorkspace)), Cross.Stretch));
            if (_loadError != null) col.Children.Add(V.Self(V.Wrap(V.T(_loadError, 11, FontWeights.Normal, t.SysOrange), TextAlignment.Left), Cross.Stretch));
            var metrics = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 };
            foreach (var k in new[] { "Structures", "Sequences", "Results", "Papers" })
            {
                int n = _index != null ? _index[k].Count : 0;
                var tile = V.Box(V.VLead(2, V.T(n.ToString(), 17, FontWeights.SemiBold, t.Primary), V.T(k, 10, FontWeights.Medium, t.Secondary)), V.P(10, 8), t.P(0.035), 6, t.P(0.08), 1);
                tile.Margin = new Thickness(0, 0, 8, 0);
                metrics.Children.Add(tile);
            }
            col.Children.Add(V.Self(metrics, Cross.Stretch));
            if (_index != null)
                foreach (var kv in _index.Where(x => x.Value.Count > 0))
                {
                    var wrap = new WrapPanel();
                    foreach (var f in kv.Value.Take(30))
                    {
                        string file = f;
                        bool sel = file == _artifact;
                        var chip = V.Button(V.Box(V.H(4, Sym.Icon(kv.Key == "Structures" ? "atom" : kv.Key == "Sequences" ? "text.alignleft" : kv.Key == "Papers" ? "doc.richtext" : "chart.bar", 10, t.Secondary), V.T(Path.GetFileName(f), 10.5, FontWeights.Medium, t.Primary)), V.P(7, 3), sel ? t.A(0.15) : t.P(0.05), 5), () => SelectArtifact(file));
                        chip.ToolTip = f; chip.Margin = new Thickness(0, 0, 5, 5);
                        wrap.Children.Add(chip);
                    }
                    col.Children.Add(V.Self(V.VLead(5, V.T(kv.Key, 10.5, FontWeights.Bold, t.Secondary), V.Self(wrap, Cross.Stretch)), Cross.Stretch));
                }
            col.Children.Add(V.Self(V.Line(t.Separator, true), Cross.Stretch));
            col.Children.Add(V.T("Scientific workflows", 12, FontWeights.SemiBold, t.Primary));
            Action<string, string> wf = (title, prompt) => col.Children.Add(V.Self(V.Button(V.Box(V.H(6, V.T(title, 11, FontWeights.Medium, t.Primary), V.Sp(), Sym.Icon("arrow.right", 9, t.Secondary)), V.P(12, 11), t.P(0.035), 5, t.S(0.14), 1), () => Send(prompt)), Cross.Stretch));
            wf("Analyze project evidence", "Inspect this scientific workspace and build an evidence map. Identify structures, sequences, datasets, figures, scripts and papers; separate observations from hypotheses and recommend the next reproducible analyses.");
            wf("Compare wild type and mutation", "Find the wild-type and mutant structures or sequences in this project. Compare them using appropriate structural and sequence metrics, inspect confidence, and explain plausible functional consequences without overstating causality.");
            wf("AlphaFold prediction workflow", "Inspect this project's sequence/MSA and AlphaFold-related files. Validate inputs, assess existing confidence outputs, and propose or execute only the locally configured reproducible next step.");
            wf("Draft evidence-grounded paper", PaperPrompt);
            col.Children.Add(V.Self(V.Line(t.Separator, true), Cross.Stretch));
            col.Children.Add(Section("Context + Memory + local RAG", "The Agent receives a compact index of this project on every Science request, retrieves relevant memory, then reads the exact artifacts it needs. Coordinates and large arrays stay local until explicitly used."));
            col.Children.Add(Section("Scientific reasoning", "Responses must separate observations, inferences and hypotheses; retain provenance, units, uncertainty, controls, software/model versions and identifiers."));
            return StudioUi.Scroller(V.Box(col, V.P(16), null, 0));
        }

        UIElement StructurePanel()
        {
            var t = Theme.Current;
            if (_artifact != null && _structure == null && _loadError == null && ProteinStructureParser.KindOf(_artifact) == "Structures")
                return V.Vs(10, V.Sp(), new ProgressBar { IsIndeterminate = true, Width = 120, Height = 4 }, V.T("Parsing structure off the main thread…", 11.5, FontWeights.Normal, t.Secondary), V.Sp());
            if (_structure == null)
            {
                var chips = V.H(8);
                foreach (var c in new[] { "PDB", "mmCIF", "AlphaFold" }) chips.Children.Add(V.Box(V.T(c, 10.5, FontWeights.Medium, t.Secondary), V.P(8, 3), t.P(0.06), 5));
                return Empty("Protein Structure Preview", _loadError ?? "Open a PDB or PDBx/mmCIF structure. AlphaFold 3 model outputs can be previewed directly.",
                    V.VLead(10, chips, StudioUi.PillButton("Choose Structure…", "folder", false, OpenArtifact)));
            }
            var s = _structure;
            var g = new Grid();
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.Children.Add(new StructureCanvas(s) { ShowBackbone = _showBackbone, Margin = new Thickness(8) });
            Func<string, string, UIElement> metric = (l, v) => V.VLead(1, V.T(v, 13, FontWeights.SemiBold, t.Primary), V.T(l, 9.5, FontWeights.Medium, t.Secondary));
            var meta = V.VLead(8,
                V.Self(V.H(6, V.T(s.Name, 11, FontWeights.SemiBold, t.Primary), V.Sp(), V.T(s.Format, 9, FontWeights.Normal, t.Secondary)), Cross.Stretch),
                V.H(18, metric("Atoms", s.SourceAtomCount.ToString()), metric("Residues", s.ResidueCount.ToString()), metric("Chains", s.Chains.Count.ToString()), metric("Ligands", s.LigandCount.ToString()),
                    s.MeanConfidence.HasValue ? metric("Mean B / confidence", s.MeanConfidence.Value.ToString("0.0", CultureInfo.InvariantCulture)) : null));
            meta.Align = Cross.Stretch;
            if (s.WasDownsampled) meta.Children.Add(V.T("Rendering is sampled to protect UI performance; analysis uses the complete parsed structure.", 10, FontWeights.Normal, t.Secondary));
            var mb = V.Box(meta, V.P(14, 10), t.PanelBackground, 0, t.Separator, 0);
            mb.BorderThickness = new Thickness(0, 1, 0, 0);
            Grid.SetRow(mb, 1); g.Children.Add(mb);
            return g;
        }

        UIElement ResultsPanel()
        {
            if (_artifact == null || ProteinStructureParser.KindOf(_artifact) == "Structures")
                return Empty("Results preview", "Select a figure, PDF, HTML result, table, or sequence from the project tree. It opens here without leaving Science Mode.", null);
            return FilePreview.ForItem(new PreviewItem { Id = "science:" + _artifact, Path = _artifact, Title = Path.GetFileName(_artifact), Kind = FileKinds.Detect(_artifact) }, _app);
        }

        UIElement PaperPanel()
        {
            var t = Theme.Current;
            string ext = _artifact != null ? Path.GetExtension(_artifact).TrimStart('.').ToLowerInvariant() : "";
            if (ext == "tex" || ext == "pdf")
            {
                var g = new Grid();
                g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
                g.Children.Add(V.Box(V.H(8, V.T(Path.GetFileName(_artifact), 11, FontWeights.SemiBold, t.Primary), V.Sp(), StudioUi.PillButton("Revise with Science Agent", "pencil.line", false, () => Send(PaperPrompt))), V.P(12, 6), null, 0));
                var prev = FilePreview.ForItem(new PreviewItem { Id = "science:" + _artifact, Path = _artifact, Title = Path.GetFileName(_artifact), Kind = FileKinds.Detect(_artifact) }, _app);
                Grid.SetRow(prev, 1); g.Children.Add(prev);
                return g;
            }
            return Empty("Scientific paper workspace", "Select a .tex or PDF paper to preview it here, or ask the Science Agent to draft a reproducible LaTeX paper from project evidence, context and memory.",
                StudioUi.PillButton("Draft LaTeX Paper", "doc.richtext", true, () => Send(PaperPrompt)));
        }

        void RenderTab()
        {
            if (_tab == 0) RenderProteinTab();
            else if (_tab == 1) RenderLookupTab();
            else RenderAlphaFoldTab();
        }

        void RenderProteinTab()
        {
            var t = Theme.Current;
            if (_fastaBox == null)
            {
                _fastaBox = StudioUi.MultiLineEditor(
                    ">sp|P01308|INS_HUMAN Insulin OS=Homo sapiens\nMALWMRLLPLLALLALWGPDPAAAFVNQHLCGSHLVEALYLVCGERGFFYTPKTRREAED\nLQVGQVELGGGPGAGSLQPLALEGSLQKRGIVEQCCTSICSLYQLENYCN",
                    false, true);
                _fastaBox.Height = 140;
            }
            var outHost = new Border();
            Action runAnalyze = delegate
            {
                var a = ScienceService.AnalyzeProtein(_fastaBox.Text);
                var cards = V.H(8,
                    StudioUi.MetricCard("Length", a.Length + " aa", t.Primary),
                    StudioUi.MetricCard("MW", string.Format(CultureInfo.InvariantCulture, "{0:0.0} Da ({1:0.00} kDa)", a.MolecularWeightDa, a.MolecularWeightKDa), t.SysCyan),
                    StudioUi.MetricCard("Theoretical pI", a.TheoreticalPI.ToString("0.00", CultureInfo.InvariantCulture), t.SysPurple),
                    StudioUi.MetricCard("Charge (pH 7.4)", a.NetChargeAtPh74.ToString("+0.00;-0.00;0.00", CultureInfo.InvariantCulture), a.NetChargeAtPh74 >= 0 ? t.SysGreen : t.SysOrange),
                    StudioUi.MetricCard("GRAVY", a.Gravy.ToString("0.000", CultureInfo.InvariantCulture), t.SysBlue));

                var compWrap = new WrapPanel();
                foreach (var kv in a.Composition.OrderByDescending(x => x.Value))
                {
                    double pct;
                    a.CompositionPct.TryGetValue(kv.Key, out pct);
                    var chip = V.Box(
                        V.H(5,
                            V.Mono(kv.Key.ToString(), 12, FontWeights.Bold, t.Accent),
                            V.T(kv.Value + " (" + pct.ToString("0.0", CultureInfo.InvariantCulture) + "%)", 11, FontWeights.Normal, t.Secondary)),
                        V.P(8, 4), t.ElevatedBackground, 5, t.Separator, 1);
                    chip.Margin = new Thickness(0, 0, 6, 6);
                    compWrap.Children.Add(chip);
                }

                var panel = V.VLead(10,
                    V.T("Entry: " + a.Id, 12, FontWeights.SemiBold, t.Primary),
                    cards,
                    V.T("Amino Acid Composition", 11.5, FontWeights.SemiBold, t.Secondary),
                    compWrap);
                if (a.InvalidCharacters.Count > 0)
                    panel.Children.Add(V.T("Non-standard residues: " + string.Join(", ", a.InvalidCharacters), 11, FontWeights.Normal, t.SysYellow));
                _proteinResultsPanel = panel;
                outHost.Child = panel;
            };
            if (_proteinResultsPanel != null) outHost.Child = _proteinResultsPanel;
            else runAnalyze();

            var body = V.VLead(10,
                V.H(8,
                    V.T("FASTA or Protein Sequence", 12, FontWeights.SemiBold, t.Primary),
                    V.Sp(),
                    StudioUi.PillButton("Analyze Sequence", "play.fill", true, runAnalyze)),
                _fastaBox,
                outHost);
            body.Margin = V.P(14);
            _body.Child = StudioUi.Scroller(body);
        }

        void RenderLookupTab()
        {
            var t = Theme.Current;
            if (_lookupOut == null) { _lookupOut = StudioUi.MultiLineEditor("", true, true); _lookupOut.MinHeight = 280; }
            var providers = new[] { "PubChem", "UniProt", "RCSB PDB", "AlphaFold DB" };
            var provRow = V.H(4);
            for (int i = 0; i < providers.Length; i++)
            {
                string p = providers[i];
                bool act = p == _lookupProvider;
                var b = V.Button(V.Box(V.T(p, 11.5, act ? FontWeights.SemiBold : FontWeights.Normal, act ? Brushes.White : t.Secondary), V.P(9, 4), act ? t.Accent : t.P(0.08), 5),
                    delegate { _lookupProvider = p; RenderLookupTab(); });
                b.Cursor = Cursors.Hand;
                provRow.Children.Add(b);
            }
            string prevQ = _lookupQuery != null ? _lookupQuery.Text : "aspirin";
            var qBorder = StudioUi.InputBox("Name / SMILES / CID / UniProt ID / PDB ID...", prevQ, 280, out _lookupQuery);

            Action runLookup = async delegate
            {
                try
                {
                    string q = _lookupQuery.Text.Trim();
                    _lookupOut.Text = "Querying " + _lookupProvider + " for \"" + q + "\"...";
                    if (_lookupProvider == "PubChem")
                    {
                        var r = await ScienceService.LookupPubChemAsync(q);
                        if (!r.Ok) { _lookupOut.Text = "Error: " + r.Error; return; }
                        _lookupOut.Text = "CID: " + r.Cid + "\nFormula: " + r.Formula + "\nMolecular Weight: " + r.MolecularWeight +
                            "\nCanonical SMILES: " + r.CanonicalSmiles + "\nIUPAC: " + r.IupacName + "\nXLogP: " + r.XLogP + " | TPSA: " + r.Tpsa;
                    }
                    else
                    {
                        BioEntryResult r;
                        if (_lookupProvider == "UniProt") r = await ScienceService.LookupUniProtAsync(q);
                        else if (_lookupProvider == "RCSB PDB") r = await ScienceService.LookupPdbAsync(q);
                        else r = await ScienceService.LookupAlphaFoldAsync(q);
                        if (!r.Ok) { _lookupOut.Text = "Error: " + r.Error; return; }
                        _lookupOut.Text = r.Source + " [" + r.Id + "]\nTitle: " + r.Title +
                            (string.IsNullOrEmpty(r.Organism) ? "" : "\nOrganism: " + r.Organism) +
                            (string.IsNullOrEmpty(r.Details) ? "" : "\nDetails: " + r.Details) +
                            (string.IsNullOrEmpty(r.ModelUrl) ? "" : "\nModel URL: " + r.ModelUrl) +
                            (string.IsNullOrEmpty(r.Sequence) ? "" : "\nSequence (" + r.Sequence.Length + " aa):\n" + r.Sequence);
                    }
                }
                catch (Exception ex) { _lookupOut.Text = "Lookup error: " + ex.Message; }
            };

            var col = V.VLead(10,
                provRow,
                V.H(8, V.Flex(qBorder), StudioUi.PillButton("Lookup", "magnifyingglass", true, runLookup)),
                _lookupOut);
            col.Margin = V.P(14);
            _body.Child = StudioUi.Scroller(col);
        }

        void RenderAlphaFoldTab()
        {
            var t = Theme.Current;
            var jBorder = StudioUi.InputBox("Job Name", _afJobName != null ? _afJobName.Text : "insulin_ligand_complex", 180, out _afJobName);
            var lBorder = StudioUi.InputBox("Optional Ligand SMILES (e.g. CC(=O)OC1=CC=CC=C1C(=O)O)", _afLigand != null ? _afLigand.Text : "", 260, out _afLigand);
            if (_afSeq == null) { _afSeq = StudioUi.MultiLineEditor("GIVEQCCTSICSLYQLENYCN", false, true); _afSeq.Height = 90; }
            if (_afJsonBox == null) { _afJsonBox = StudioUi.MultiLineEditor("", false, true); _afJsonBox.Height = 220; }
            var statusLbl = V.T("Ready", 11.5, FontWeights.Medium, t.Secondary);

            Action gen = delegate
            {
                _afJsonBox.Text = ScienceService.GenerateAlphaFold3Json(_afJobName.Text, _afSeq.Text, _afLigand.Text, 1);
                statusLbl.Text = "Generated AlphaFold 3 JSON input.";
                statusLbl.Foreground = t.SysCyan;
            };
            Action val = delegate
            {
                List<string> errs;
                bool ok = ScienceService.ValidateAlphaFold3Json(_afJsonBox.Text, out errs);
                statusLbl.Text = ok ? "Valid AlphaFold 3 JSON." : ("Invalid: " + string.Join("; ", errs));
                statusLbl.Foreground = ok ? t.SysGreen : t.SysRed;
            };

            Action openAf3 = delegate
            {
                if (string.IsNullOrWhiteSpace(_afJsonBox.Text)) gen();
                string dir = !string.IsNullOrEmpty(_app.WorkspaceFolder) ? _app.WorkspaceFolder : Path.GetTempPath();
                string fname = (string.IsNullOrWhiteSpace(_afJobName.Text) ? "af3_job" : _afJobName.Text.Trim()) + ".json";
                string p = Path.Combine(dir, fname);
                File.WriteAllText(p, _afJsonBox.Text, Encoding.UTF8);
                _app.OpenFile(p);
            };

            var col = V.VLead(10,
                V.H(8, V.Flex(jBorder), V.Flex(lBorder)),
                V.T("Protein Sequence / FASTA", 11.5, FontWeights.SemiBold, t.Secondary),
                _afSeq,
                V.H(8, StudioUi.PillButton("Generate AF3 JSON", "atom", true, gen),
                    StudioUi.PillButton("Validate JSON", "checkmark.circle", false, val),
                    StudioUi.PillButton("Open in Editor", "doc.text", false, openAf3),
                    statusLbl),
                _afJsonBox);
            col.Margin = V.P(14);
            _body.Child = StudioUi.Scroller(col);
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 2. REMOTEX STUDIO (SSH Config Parser + OpenSSH / SCP Remote Explorer)
    // ═════════════════════════════════════════════════════════════════════════════

    public class SSHConfigProfile
    {
        public string Id = Guid.NewGuid().ToString("N").Substring(0, 8);
        public string Name = "";
        public string HostName = "";
        public string User = "";
        public int Port = 22;
        public string IdentityFile = "";
        public string ProxyJump = "";
        public string Protocol = "ssh";
        public string RemotePath = ".";
        /// <summary>Cloud preset id (aws, gcp, digitalocean, runpod, azure) or empty for a custom VPS.</summary>
        public string Provider = "";
        public DateTime? LastConnected;
        public bool IsCustom;
    }

    public class RemoteEntry
    {
        public string Name = "";
        public string FullPath = "";
        public bool IsDirectory;
        public long SizeBytes;
        public string Permissions = "";
        public string Modified = "";
    }

    public static class SSHConfigParser
    {
        public static List<SSHConfigProfile> ParseDefaultConfig()
        {
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string cfg = Path.Combine(Path.Combine(home, ".ssh"), "config");
            if (!File.Exists(cfg)) return new List<SSHConfigProfile>();
            try { return ParseText(File.ReadAllText(cfg)); }
            catch { return new List<SSHConfigProfile>(); }
        }

        public static List<SSHConfigProfile> ParseText(string configText)
        {
            var result = new List<SSHConfigProfile>();
            if (string.IsNullOrWhiteSpace(configText)) return result;
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            List<SSHConfigProfile> current = null;
            string[] lines = configText.Replace("\r\n", "\n").Split('\n');

            for (int i = 0; i < lines.Length; i++)
            {
                string raw = lines[i].Trim();
                if (raw.Length == 0 || raw.StartsWith("#")) continue;
                int hash = raw.IndexOf('#');
                if (hash > 0) raw = raw.Substring(0, hash).Trim();

                string key, val;
                SplitDirective(raw, out key, out val);
                if (string.IsNullOrEmpty(key)) continue;

                if (key.Equals("Host", StringComparison.OrdinalIgnoreCase))
                {
                    current = new List<SSHConfigProfile>();
                    string[] patterns = val.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                    for (int p = 0; p < patterns.Length; p++)
                    {
                        string pat = patterns[p].Trim();
                        if (pat == "*" || pat.Contains("*") || pat.Contains("?")) continue;
                        var prof = new SSHConfigProfile { Name = pat, HostName = pat, Port = 22 };
                        current.Add(prof);
                        result.Add(prof);
                    }
                    continue;
                }
                if (current == null || current.Count == 0) continue;

                for (int c = 0; c < current.Count; c++)
                {
                    var pr = current[c];
                    if (key.Equals("HostName", StringComparison.OrdinalIgnoreCase)) pr.HostName = val;
                    else if (key.Equals("User", StringComparison.OrdinalIgnoreCase)) pr.User = val;
                    else if (key.Equals("Port", StringComparison.OrdinalIgnoreCase))
                    {
                        int pt;
                        if (int.TryParse(val, out pt) && pt > 0) pr.Port = pt;
                    }
                    else if (key.Equals("IdentityFile", StringComparison.OrdinalIgnoreCase))
                    {
                        if (val.StartsWith("~/") || val.StartsWith("~\\"))
                            val = Path.Combine(home, val.Substring(2));
                        pr.IdentityFile = val;
                    }
                    else if (key.Equals("ProxyJump", StringComparison.OrdinalIgnoreCase)) pr.ProxyJump = val;
                }
            }
            return result;
        }

        static void SplitDirective(string line, out string key, out string val)
        {
            key = ""; val = "";
            int eq = line.IndexOf('=');
            int sp = line.IndexOfAny(new[] { ' ', '\t' });
            int idx = (eq > 0 && (sp < 0 || eq < sp)) ? eq : sp;
            if (idx <= 0) return;
            key = line.Substring(0, idx).Trim();
            val = line.Substring(idx + 1).Trim().Trim('"');
        }
    }

    public static class RemoteProfileStore
    {
        const string Key = "remotex_custom_profiles_v1";

        public static List<SSHConfigProfile> LoadCustomProfiles()
        {
            var list = new List<SSHConfigProfile>();
            string raw = Defaults.Str(Key, "[]");
            var arr = DJ.S.DeserializeObject(raw) as object[];
            if (arr == null) return list;
            for (int i = 0; i < arr.Length; i++)
            {
                var d = arr[i] as Dictionary<string, object>;
                if (d == null) continue;
                int pt = 22;
                double? pNum = DJ.Num(d, "port");
                if (pNum.HasValue && pNum.Value > 0) pt = (int)pNum.Value;
                list.Add(new SSHConfigProfile
                {
                    Id = DJ.Str(d, "id") ?? Guid.NewGuid().ToString("N").Substring(0, 8),
                    Name = DJ.Str(d, "name") ?? "",
                    HostName = DJ.Str(d, "hostName") ?? "",
                    User = DJ.Str(d, "user") ?? "",
                    Port = pt,
                    IdentityFile = DJ.Str(d, "identityFile") ?? "",
                    ProxyJump = DJ.Str(d, "proxyJump") ?? "",
                    Protocol = DJ.Str(d, "protocol") ?? "ssh",
                    RemotePath = DJ.Str(d, "remotePath") ?? ".",
                    Provider = DJ.Str(d, "provider") ?? "",
                    IsCustom = true
                });
            }
            return list;
        }

        public static void SaveCustomProfiles(List<SSHConfigProfile> profiles)
        {
            var outList = new List<Dictionary<string, object>>();
            if (profiles != null)
            {
                for (int i = 0; i < profiles.Count; i++)
                {
                    var p = profiles[i];
                    outList.Add(new Dictionary<string, object>
                    {
                        { "id", p.Id }, { "name", p.Name }, { "hostName", p.HostName },
                        { "user", p.User }, { "port", p.Port }, { "identityFile", p.IdentityFile },
                        { "proxyJump", p.ProxyJump }, { "protocol", p.Protocol }, { "remotePath", p.RemotePath }, { "provider", p.Provider ?? "" }
                    });
                }
            }
            Defaults.Set(Key, DJ.Ser(outList));
            Defaults.Flush();
        }
    }

    public static class RemoteWorkspaceManager
    {
        public static string FindSshExe()
        {
            string sys = @"C:\Windows\System32\OpenSSH\ssh.exe";
            return StudioProcess.FindExecutable(sys, "ssh.exe", "ssh");
        }

        public static string FindScpExe()
        {
            string sys = @"C:\Windows\System32\OpenSSH\scp.exe";
            return StudioProcess.FindExecutable(sys, "scp.exe", "scp");
        }

        public static string BuildSshTarget(SSHConfigProfile p)
        {
            string host = !string.IsNullOrWhiteSpace(p.HostName) ? p.HostName : p.Name;
            return string.IsNullOrWhiteSpace(p.User) ? host : (p.User + "@" + host);
        }

        public static string BuildSshArgs(SSHConfigProfile p, string remoteCommand)
        {
            var sb = new StringBuilder();
            sb.Append("-o BatchMode=yes -o ConnectTimeout=10 ");
            if (p.Port > 0 && p.Port != 22) sb.Append("-p ").Append(p.Port).Append(" ");
            if (!string.IsNullOrWhiteSpace(p.IdentityFile)) sb.Append("-i ").Append(StudioProcess.QuoteArg(p.IdentityFile)).Append(" ");
            if (!string.IsNullOrWhiteSpace(p.ProxyJump)) sb.Append("-J ").Append(StudioProcess.QuoteArg(p.ProxyJump)).Append(" ");
            sb.Append("-- ").Append(StudioProcess.QuoteArg(BuildSshTarget(p)));
            if (!string.IsNullOrWhiteSpace(remoteCommand)) sb.Append(" ").Append(StudioProcess.QuoteArg(remoteCommand));
            return sb.ToString();
        }

        public static List<string> BuildSshArgList(SSHConfigProfile p, string remoteCommand)
        {
            var args = new List<string> { "-o", "BatchMode=yes", "-o", "ConnectTimeout=10" };
            if (p.Port > 0 && p.Port != 22) { args.Add("-p"); args.Add(p.Port.ToString(CultureInfo.InvariantCulture)); }
            if (!string.IsNullOrWhiteSpace(p.IdentityFile)) { args.Add("-i"); args.Add(p.IdentityFile); }
            if (!string.IsNullOrWhiteSpace(p.ProxyJump)) { args.Add("-J"); args.Add(p.ProxyJump); }
            args.Add("--");
            args.Add(BuildSshTarget(p));
            if (!string.IsNullOrWhiteSpace(remoteCommand)) args.Add(remoteCommand);
            return args;
        }

        public static StudioExecResult RunCommand(SSHConfigProfile p, string command, int timeoutMs)
        {
            string ssh = FindSshExe();
            if (ssh == null) return new StudioExecResult { ExitCode = -1, StdErr = "OpenSSH ssh.exe not found on PATH." };
            return StudioProcess.RunArgs(ssh, BuildSshArgList(p, command), null, timeoutMs, null);
        }

        public static List<RemoteEntry> ParseLsOutput(string output, string baseDir)
        {
            var entries = new List<RemoteEntry>();
            if (string.IsNullOrWhiteSpace(output)) return entries;
            string dir = string.IsNullOrWhiteSpace(baseDir) ? "." : baseDir.TrimEnd('/');
            string[] lines = output.Replace("\r\n", "\n").Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i].Trim();
                if (line.Length == 0 || line.StartsWith("total ")) continue;
                var m = Regex.Match(line, @"^([d\-lcbps][rwxstST\-]{9}[@+\.]?)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+((?:[A-Za-z]{3}\s+\d+\s+[\d:]+|\d{4}-\d{2}-\d{2}\s+[\d:]+))\s+(.+)$");
                if (!m.Success) continue;
                string perm = m.Groups[1].Value;
                long size = 0;
                long.TryParse(m.Groups[2].Value, out size);
                string mod = m.Groups[3].Value.Trim();
                string name = m.Groups[4].Value.Trim();
                int arrow = name.IndexOf(" -> ");
                if (arrow > 0 && perm.StartsWith("l")) name = name.Substring(0, arrow);
                if (name == "." || name == "..") continue;
                entries.Add(new RemoteEntry
                {
                    Permissions = perm,
                    SizeBytes = size,
                    Modified = mod,
                    Name = name,
                    IsDirectory = perm.StartsWith("d"),
                    FullPath = dir == "." ? name : (dir + "/" + name)
                });
            }
            return entries.OrderByDescending(e => e.IsDirectory).ThenBy(e => e.Name).ToList();
        }

        public static List<RemoteEntry> ListDirectory(SSHConfigProfile p, string remoteDir, out string error)
        {
            error = "";
            string dir = string.IsNullOrWhiteSpace(remoteDir) ? "." : remoteDir;
            var res = RunCommand(p, "ls -la -- " + StudioProcess.PosixSingleQuote(dir), 15000);
            if (!res.Ok) { error = res.Combined; return new List<RemoteEntry>(); }
            return ParseLsOutput(res.StdOut, dir);
        }

        public static string FetchFile(SSHConfigProfile p, string remotePath, string localDir, out string error)
        {
            error = "";
            string scp = FindScpExe();
            if (scp == null) { error = "OpenSSH scp.exe not found."; return null; }
            Directory.CreateDirectory(localDir);
            string localPath = Path.Combine(localDir, Path.GetFileName(remotePath.Replace('\\', '/')));
            var args = new List<string> { "-o", "BatchMode=yes", "-o", "ConnectTimeout=10" };
            if (p.Port > 0 && p.Port != 22) { args.Add("-P"); args.Add(p.Port.ToString(CultureInfo.InvariantCulture)); }
            if (!string.IsNullOrWhiteSpace(p.IdentityFile)) { args.Add("-i"); args.Add(p.IdentityFile); }
            args.Add("--");
            args.Add(BuildSshTarget(p) + ":" + remotePath);
            args.Add(localPath);
            var res = StudioProcess.RunArgs(scp, args, null, 30000, null);
            if (!res.Ok) { error = res.Combined; return null; }
            return localPath;
        }

        public static bool SaveFile(SSHConfigProfile p, string localPath, string remotePath, out string error)
        {
            error = "";
            string scp = FindScpExe();
            if (scp == null) { error = "OpenSSH scp.exe not found."; return false; }
            var args = new List<string> { "-o", "BatchMode=yes", "-o", "ConnectTimeout=10" };
            if (p.Port > 0 && p.Port != 22) { args.Add("-P"); args.Add(p.Port.ToString(CultureInfo.InvariantCulture)); }
            if (!string.IsNullOrWhiteSpace(p.IdentityFile)) { args.Add("-i"); args.Add(p.IdentityFile); }
            args.Add("--");
            args.Add(localPath);
            args.Add(BuildSshTarget(p) + ":" + remotePath);
            var res = StudioProcess.RunArgs(scp, args, null, 30000, null);
            if (!res.Ok) { error = res.Combined; return false; }
            return true;
        }
    }

    /// <summary>known_hosts handling for the host-key prompt: BatchMode SSH refuses unknown hosts, so before the first
    /// connection the key is fetched (ssh-keyscan), its fingerprint shown, and appended to ~/.ssh/known_hosts on Trust.</summary>
    public static class SshHostKeys
    {
        public class Fingerprint { public int Bits; public string Hash = "", Type = ""; }

        public static string KnownHostsPath { get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".ssh", "known_hosts"); } }

        /// <summary>The name OpenSSH files a host under: "host", or "[host]:port" off port 22.</summary>
        public static string HostPattern(string host, int port) { return port > 0 && port != 22 ? "[" + host + "]:" + port : host; }

        static string Tool(string name) { return StudioProcess.FindExecutable(@"C:\Windows\System32\OpenSSH\" + name + ".exe", name + ".exe", name); }

        public static bool IsKnown(string host, int port)
        {
            string keygen = Tool("ssh-keygen");
            if (keygen == null || !File.Exists(KnownHostsPath)) return false;
            var r = StudioProcess.Run(keygen, "-F " + StudioProcess.QuoteArg(HostPattern(host, port)) + " -f " + StudioProcess.QuoteArg(KnownHostsPath), null, 8000, null);
            return r.ExitCode == 0 && r.StdOut.Trim().Length > 0;
        }

        /// <summary>ssh-keyscan output lines ("host keytype base64"), comments dropped.</summary>
        public static List<string> Scan(string host, int port, out string error)
        {
            error = "";
            var lines = new List<string>();
            string scan = Tool("ssh-keyscan");
            if (scan == null) { error = "ssh-keyscan.exe not found (install the Windows OpenSSH Client feature)."; return lines; }
            var r = StudioProcess.Run(scan, "-T 6 -p " + (port > 0 ? port : 22) + " " + StudioProcess.QuoteArg(host), null, 15000, null);
            foreach (var l in (r.StdOut ?? "").Replace("\r", "").Split('\n')) if (l.Trim().Length > 0 && !l.StartsWith("#")) lines.Add(l.Trim());
            if (lines.Count == 0) error = r.Combined.Trim().Length > 0 ? r.Combined.Trim() : "No host key received from " + host + ".";
            return lines;
        }

        /// <summary>Parses `ssh-keygen -lf` output: "256 SHA256:abc… host (ED25519)".</summary>
        public static List<Fingerprint> ParseFingerprints(string output)
        {
            var list = new List<Fingerprint>();
            foreach (var raw in (output ?? "").Replace("\r", "").Split('\n'))
            {
                var m = Regex.Match(raw.Trim(), @"^(\d+)\s+(\S+)\s+.*\(([^)]+)\)\s*$");
                if (!m.Success) continue;
                int bits; int.TryParse(m.Groups[1].Value, out bits);
                list.Add(new Fingerprint { Bits = bits, Hash = m.Groups[2].Value, Type = m.Groups[3].Value });
            }
            return list;
        }

        public static List<Fingerprint> Fingerprints(List<string> keyLines)
        {
            string keygen = Tool("ssh-keygen");
            if (keygen == null || keyLines.Count == 0) return new List<Fingerprint>();
            string tmp = Path.Combine(Path.GetTempPath(), "mc-hostkey-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".pub");
            try
            {
                File.WriteAllText(tmp, string.Join("\n", keyLines) + "\n");
                return ParseFingerprints(StudioProcess.Run(keygen, "-lf " + StudioProcess.QuoteArg(tmp), null, 8000, null).StdOut);
            }
            finally { try { File.Delete(tmp); } catch { } }
        }

        public static void Trust(List<string> keyLines)
        {
            Directory.CreateDirectory(Path.GetDirectoryName(KnownHostsPath));
            string existing = File.Exists(KnownHostsPath) ? File.ReadAllText(KnownHostsPath) : "";
            var sb = new StringBuilder();
            if (existing.Length > 0 && !existing.EndsWith("\n")) sb.Append('\n');
            foreach (var l in keyLines) if (existing.IndexOf(l, StringComparison.Ordinal) < 0) sb.Append(l).Append('\n');
            File.AppendAllText(KnownHostsPath, sb.ToString());
        }

        /// <summary>UI thread: true when the host is already known or the user trusts the scanned key; false when declined
        /// or unreachable (the reason goes to error).</summary>
        public static bool EnsureTrusted(Window owner, SSHConfigProfile p, out string error)
        {
            error = "";
            string host = !string.IsNullOrWhiteSpace(p.HostName) ? p.HostName : p.Name;
            int port = p.Port > 0 ? p.Port : 22;
            if (IsKnown(host, port)) return true;
            var keys = Scan(host, port, out error);
            if (keys.Count == 0) return false;
            var fps = Fingerprints(keys);
            string list = fps.Count > 0 ? string.Join("\n", fps.Select(f => f.Type + "  " + f.Hash)) : string.Join("\n", keys);
            var r = MessageBox.Show(owner,
                "The authenticity of host '" + HostPattern(host, port) + "' can't be established.\n\n" + list +
                "\n\nCompare the fingerprint with the one your server provider shows before trusting it. Add this host to ~/.ssh/known_hosts and connect?",
                "Unknown SSH Host Key", MessageBoxButton.YesNo, MessageBoxImage.Warning, MessageBoxResult.No);
            if (r != MessageBoxResult.Yes) { error = "Host key not trusted."; return false; }
            try { Trust(keys); return true; }
            catch (IOException ex) { error = ex.Message; return false; }
            catch (UnauthorizedAccessException ex) { error = ex.Message; return false; }
        }
    }

    /// <summary>RemoteXView quick cloud presets: default user and key path per provider.</summary>
    public static class RemoteCloudPresets
    {
        public static readonly string[][] All =
        {
            // id, display name, icon, default user, key path
            new[] { "aws", "AWS EC2", "cloud.fill", "ec2-user", "" },
            new[] { "gcp", "Google Cloud", "network", "google_compute_engine", @"~\.ssh\google_compute_engine" },
            new[] { "digitalocean", "DigitalOcean", "water.waves", "root", "" },
            new[] { "runpod", "RunPod GPU", "bolt.horizontal.fill", "root", @"~\.ssh\id_ed25519" },
            new[] { "azure", "Azure VPS", "square.stack.3d.up.fill", "azureuser", "" }
        };

        public static string ExpandHome(string path)
        {
            if (string.IsNullOrEmpty(path) || !path.StartsWith("~")) return path ?? "";
            return Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) + path.Substring(1);
        }
    }

    /// <summary>Port of RemoteXView: server list + add form (with cloud presets), and per server a dashboard or, once
    /// connected, Terminal (interactive ssh in ConPTY) · Files (ls / scp) · Info tabs.</summary>
    public class RemoteXStudioView : Grid, IDisposable
    {
        readonly AppState _app;
        List<SSHConfigProfile> _profiles = new List<SSHConfigProfile>();
        SSHConfigProfile _selected, _connected;
        int _tab; // 0 Terminal, 1 Files, 2 Info
        string _remoteDir = ".";
        List<RemoteEntry> _entries = new List<RemoteEntry>();
        readonly StackPanel _profileList = new StackPanel();
        readonly StackPanel _fileList = new StackPanel();
        readonly Border _detail = new Border();
        TextBox _pathBox, _cmdBox, _cmdOut, _newName, _newHost, _newUser, _newPort, _newKey;
        string _newProto = "ssh", _newProvider = "";
        readonly TextBlock _statusText;
        TerminalSession _term;
        TextBox _termOut, _termIn;
        readonly StringBuilder _termBuf = new StringBuilder();
        UIElement _terminalPane, _filesPane;

        public RemoteXStudioView() : this(AppState.Shared) { }
        public RemoteXStudioView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            _statusText = V.T("Select a host from ~/.ssh/config or add a custom profile.", 11, FontWeights.Normal, t.Secondary);

            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            Children.Add(StudioUi.Header("server.rack", "Remote Explorer", "OpenSSH / SFTP / FTP Workspace Browser",
                StudioUi.PillButton("Import ~/.ssh/config", "arrow.clockwise", false, ReloadProfiles)));

            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(280) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetRow(split, 1);
            Children.Add(split);
            split.Children.Add(BuildLeftPane());
            var sep = V.Line(t.Separator, false);
            Grid.SetColumn(sep, 1);
            split.Children.Add(sep);
            Grid.SetColumn(_detail, 2);
            split.Children.Add(_detail);
            _filesPane = BuildFilesPane();
            _terminalPane = BuildTerminalPane();
            Unloaded += delegate { };
            ReloadProfiles();
            RenderDetail();
        }

        UIElement BuildLeftPane()
        {
            var t = Theme.Current;
            var nb = StudioUi.InputBox("Profile Name", "", 0, out _newName);
            var hb = StudioUi.InputBox("Host / IP", "", 0, out _newHost);
            var ub = StudioUi.InputBox("User", "root", 0, out _newUser);
            var pb = StudioUi.InputBox("Port", "22", 0, out _newPort);
            var kb = StudioUi.InputBox("Key path (optional)", "", 0, out _newKey);

            var protoRow = V.H(4);
            foreach (var pr in new[] { "ssh", "sftp", "ftp" })
            {
                string proto = pr;
                protoRow.Children.Add(StudioUi.PillButton(pr.ToUpperInvariant(), null, pr == _newProto, delegate { _newProto = proto; if (proto == "ftp" && _newPort.Text == "22") _newPort.Text = "21"; else if (proto != "ftp" && _newPort.Text == "21") _newPort.Text = "22"; }));
            }

            var addForm = V.VLead(6,
                V.T("Add Custom Profile", 11.5, FontWeights.SemiBold, t.Secondary),
                nb, hb, V.H(6, V.Flex(ub), V.Size(pb, 64, double.NaN)), kb,
                protoRow,
                StudioUi.PillButton("Save Profile", "plus", true, delegate
                {
                    if (string.IsNullOrWhiteSpace(_newHost.Text)) return;
                    int pt = 22;
                    int.TryParse(_newPort.Text, out pt);
                    var custom = RemoteProfileStore.LoadCustomProfiles();
                    var prof = new SSHConfigProfile
                    {
                        Name = string.IsNullOrWhiteSpace(_newName.Text) ? _newHost.Text.Trim() : _newName.Text.Trim(),
                        HostName = _newHost.Text.Trim(),
                        User = _newUser.Text.Trim(),
                        Port = pt > 0 ? pt : 22,
                        IdentityFile = RemoteCloudPresets.ExpandHome(_newKey.Text.Trim()),
                        Protocol = _newProto,
                        Provider = _newProvider,
                        IsCustom = true
                    };
                    custom.Add(prof);
                    RemoteProfileStore.SaveCustomProfiles(custom);
                    _newName.Text = ""; _newHost.Text = ""; _newKey.Text = ""; _newProvider = "";
                    ReloadProfiles();
                    _selected = _profiles.FirstOrDefault(x => x.Id == prof.Id);
                    RenderProfiles(); RenderDetail();
                }));

            var leftGrid = new Grid { Background = t.PanelBackground };
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            leftGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            leftGrid.Children.Add(V.Box(V.T("REMOTE SERVERS", 10, FontWeights.Bold, t.Secondary), V.P(12, 10, 12, 4), null, 0));
            var sc = StudioUi.Scroller(V.Box(_profileList, V.P(10), Brushes.Transparent, 0));
            Grid.SetRow(sc, 1); leftGrid.Children.Add(sc);
            var formBox = V.Box(addForm, V.P(10), t.ElevatedBackground, 0, t.Separator, 1);
            Grid.SetRow(formBox, 2);
            leftGrid.Children.Add(formBox);
            return leftGrid;
        }

        void ApplyPreset(string[] preset)
        {
            _newProvider = preset[0];
            _newProto = "ssh";
            _newName.Text = "New " + preset[1];
            _newUser.Text = preset[3];
            _newPort.Text = "22";
            _newKey.Text = preset[4];
            _newHost.Focus();
        }

        UIElement BuildFilesPane()
        {
            var t = Theme.Current;
            var pathInput = StudioUi.InputBox("Remote directory (e.g. /home/user)", ".", 220, out _pathBox);
            var cmdInput = StudioUi.InputBox("Remote command (e.g. uname -a && nvidia-smi)", "pwd && ls -1", 220, out _cmdBox);
            _cmdOut = StudioUi.MultiLineEditor("", true, true);
            _cmdOut.Height = 140;
            var right = new Grid();
            right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var topBar = V.VLead(6,
                V.H(6,
                    StudioUi.PillButton("Up", "arrow.up", false, delegate
                    {
                        int slash = _remoteDir.TrimEnd('/').LastIndexOf('/');
                        _remoteDir = slash > 0 ? _remoteDir.Substring(0, slash) : (slash == 0 ? "/" : ".");
                        _pathBox.Text = _remoteDir;
                        BrowseRemote();
                    }),
                    V.Flex(pathInput),
                    StudioUi.PillButton("List Dir", "folder", true, delegate
                    {
                        _remoteDir = string.IsNullOrWhiteSpace(_pathBox.Text) ? "." : _pathBox.Text.Trim();
                        BrowseRemote();
                    })),
                _statusText);
            right.Children.Add(V.Box(topBar, V.P(12, 8), t.PanelBackground, 0));
            var filesScroll = StudioUi.Scroller(V.Box(_fileList, V.P(12), Brushes.Transparent, 0));
            Grid.SetRow(filesScroll, 1);
            right.Children.Add(filesScroll);
            var cmdPanel = V.VLead(6, V.H(6, V.Flex(cmdInput), StudioUi.PillButton("Run SSH Cmd", "terminal", true, RunRemoteCmd)), _cmdOut);
            var cmdWrap = V.Box(cmdPanel, V.P(12, 8), t.PanelBackground, 0, t.Separator, 1);
            Grid.SetRow(cmdWrap, 2);
            right.Children.Add(cmdWrap);
            return right;
        }

        UIElement BuildTerminalPane()
        {
            var t = Theme.Current;
            var g = new Grid { Background = t.EditorBackground };
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            _termOut = new TextBox { IsReadOnly = true, FontFamily = UIFonts.Mono, FontSize = 13, Padding = new Thickness(10, 8, 10, 0), BorderThickness = new Thickness(0), Background = Brushes.Transparent, Foreground = t.EditorText, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, TextWrapping = TextWrapping.Wrap, CaretBrush = Brushes.Transparent };
            g.Children.Add(_termOut);
            var field = Styles.Field("Type a command and press Enter (Ctrl+C interrupts)", 13, t.EditorText, t.Secondary, out _termIn);
            _termIn.FontFamily = UIFonts.Mono;
            var prompt = V.Box(V.H(6, V.Mono("❯", 13, FontWeights.Bold, t.SysGreen), V.Flex(field)), V.P(10, 6), t.PanelBackground, 0);
            Grid.SetRow(prompt, 1); g.Children.Add(prompt);
            _termIn.KeyDown += delegate(object s, KeyEventArgs e)
            {
                if (_term == null || !_term.IsRunning) return;
                if (e.Key == Key.C && (Keyboard.Modifiers & ModifierKeys.Control) != 0 && string.IsNullOrEmpty(_termIn.SelectedText)) { _term.WriteInput("\x03"); e.Handled = true; return; }
                if (e.Key == Key.Enter)
                {
                    string cmd = _termIn.Text; _termIn.Text = "";
                    if (!_term.UsingConPty) TermAppend(cmd + "\n");
                    _term.WriteInput(cmd + "\r\n");
                    e.Handled = true;
                }
            };
            return g;
        }

        void TermAppend(string s)
        {
            _termBuf.Append(s);
            if (_termBuf.Length > 400000) _termBuf.Remove(0, 100000);
            _termOut.Text = _termBuf.ToString();
            _termOut.ScrollToEnd();
        }

        /// <summary>Interactive ssh in ConPTY: password / OTP / passphrase prompts are answered in the terminal itself.</summary>
        void StartTerminal(SSHConfigProfile p)
        {
            StopTerminal();
            string ssh = RemoteWorkspaceManager.FindSshExe();
            _termBuf.Clear();
            if (ssh == null) { TermAppend("OpenSSH ssh.exe not found — enable Settings ▸ Apps ▸ Optional features ▸ OpenSSH Client.\n"); return; }
            var sb = new StringBuilder();
            sb.Append(StudioProcess.QuoteArg(ssh)).Append(" -tt ");
            if (p.Port > 0 && p.Port != 22) sb.Append("-p ").Append(p.Port).Append(" ");
            if (!string.IsNullOrWhiteSpace(p.IdentityFile)) sb.Append("-i ").Append(StudioProcess.QuoteArg(p.IdentityFile)).Append(" ");
            if (!string.IsNullOrWhiteSpace(p.ProxyJump)) sb.Append("-J ").Append(StudioProcess.QuoteArg(p.ProxyJump)).Append(" ");
            sb.Append("-- ").Append(StudioProcess.QuoteArg(RemoteWorkspaceManager.BuildSshTarget(p)));
            _term = new TerminalSession();
            var session = _term;
            _term.OutputReceived += raw => { string clean = ConPty.StripAnsi(raw); if (!string.IsNullOrEmpty(clean)) Dispatcher.BeginInvoke(new Action(() => { if (_term == session) TermAppend(clean); })); };
            _term.Exited += code => Dispatcher.BeginInvoke(new Action(() => { if (_term == session) TermAppend("\n[ssh exited with code " + code + "]\n"); }));
            TermAppend("$ ssh " + RemoteWorkspaceManager.BuildSshTarget(p) + (p.Port != 22 ? " -p " + p.Port : "") + "\n");
            if (!_term.Start(sb.ToString(), Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), 120, 34)) TermAppend("Could not start ssh.\n");
        }

        void StopTerminal()
        {
            if (_term == null) return;
            try { _term.Dispose(); } catch { }
            _term = null;
        }

        public void Dispose() { StopTerminal(); }

        void Connect(SSHConfigProfile p, int tab)
        {
            string err;
            if (p.Protocol != "ftp" && !SshHostKeys.EnsureTrusted(Window.GetWindow(this), p, out err))
            {
                _statusText.Text = "Not connected: " + err;
                MessageBox.Show(Window.GetWindow(this), "Could not verify " + p.Name + ": " + err, "Remote Explorer");
                return;
            }
            _connected = p;
            p.LastConnected = DateTime.Now;
            _tab = p.Protocol == "ssh" ? tab : 1;
            if (p.Protocol == "ssh") StartTerminal(p);
            _remoteDir = string.IsNullOrEmpty(p.RemotePath) ? "." : p.RemotePath;
            _pathBox.Text = _remoteDir;
            RenderProfiles();
            RenderDetail();
            if (_tab == 1) BrowseRemote();
        }

        void Disconnect()
        {
            StopTerminal();
            _connected = null;
            _entries.Clear();
            RenderProfiles();
            RenderDetail();
        }

        void ReloadProfiles()
        {
            _profiles = new List<SSHConfigProfile>();
            _profiles.AddRange(SSHConfigParser.ParseDefaultConfig());
            _profiles.AddRange(RemoteProfileStore.LoadCustomProfiles());
            if (_selected != null) _selected = _profiles.FirstOrDefault(x => x.Id == _selected.Id || (x.Name == _selected.Name && x.HostName == _selected.HostName));
            RenderProfiles();
            RenderDetail();
        }

        void RenderProfiles()
        {
            var t = Theme.Current;
            _profileList.Children.Clear();
            if (_profiles.Count == 0)
            {
                _profileList.Children.Add(V.Wrap(V.T("No Servers Added. Add your remote Linux servers, Cloud GPUs, or VPS instances to start developing.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));
                return;
            }
            foreach (var p in _profiles)
            {
                var prof = p;
                bool sel = _selected != null && _selected.Id == p.Id;
                bool online = _connected != null && _connected.Id == p.Id;
                var row = V.H(6,
                    Sym.Icon(p.IsCustom ? "link" : "server.rack", 12, sel ? Brushes.White : t.Accent),
                    V.Flex(V.VLead(1,
                        V.T(p.Name, 12, FontWeights.SemiBold, sel ? Brushes.White : t.Primary),
                        V.T(p.Protocol.ToUpperInvariant() + " · " + RemoteWorkspaceManager.BuildSshTarget(p) + ":" + p.Port, 10, FontWeights.Normal, sel ? Brushes.White : t.Secondary))));
                if (online) row.Children.Add(V.Box(V.T("ONLINE", 8.5, FontWeights.Bold, sel ? Brushes.White : t.SysGreen), V.P(5, 1), sel ? Theme.B(Theme.WithAlpha(Colors.White, 0.2)) : t.Op(t.SysGreen, 0.14), 4));
                if (p.IsCustom)
                {
                    row.Children.Add(V.Button(Sym.Icon("trash", 11, sel ? Brushes.White : t.SysRed), delegate
                    {
                        if (MessageBox.Show(Window.GetWindow(this), "Delete the server profile \"" + prof.Name + "\"?", "Remote Explorer", MessageBoxButton.YesNo) != MessageBoxResult.Yes) return;
                        RemoteProfileStore.SaveCustomProfiles(RemoteProfileStore.LoadCustomProfiles().Where(x => x.Id != prof.Id).ToList());
                        if (_selected != null && _selected.Id == prof.Id) _selected = null;
                        if (_connected != null && _connected.Id == prof.Id) Disconnect();
                        ReloadProfiles();
                    }));
                }
                var card = V.Button(V.Box(row, V.P(8, 6), sel ? t.Accent : t.ElevatedBackground, 6), delegate { _selected = prof; RenderProfiles(); RenderDetail(); });
                card.Margin = new Thickness(0, 0, 0, 6);
                _profileList.Children.Add(card);
            }
        }

        static string SshCommand(SSHConfigProfile p) { return "ssh " + RemoteWorkspaceManager.BuildSshTarget(p) + " -p " + p.Port; }

        void RenderDetail()
        {
            var t = Theme.Current;
            if (_selected == null) { _detail.Child = Welcome(); return; }
            var p = _selected;
            bool connected = _connected != null && _connected.Id == p.Id;
            var head = V.H(8, Sym.Icon("server.rack", 14, t.Accent), V.T(p.Name, 13.5, FontWeights.SemiBold, t.Primary), V.Sp());
            if (connected)
            {
                var labels = p.Protocol == "ssh" ? new[] { "Terminal", "Files", "Info" } : new[] { "Files", "Info" };
                int active = p.Protocol == "ssh" ? _tab : _tab - 1;
                head.Children.Add(StudioUi.TabBar(labels, active, i => { _tab = p.Protocol == "ssh" ? i : i + 1; RenderDetail(); if (_tab == 1 && _entries.Count == 0) BrowseRemote(); }));
            }
            var copy = V.Button(Sym.Icon("doc.on.doc", 10, t.Secondary), () => { try { Clipboard.SetText(SshCommand(p)); } catch (Exception ex) { Debug.WriteLine("clipboard: " + ex.Message); } });
            copy.ToolTip = "Copy SSH Command";
            head.Children.Add(V.Box(V.H(5, V.Mono(RemoteWorkspaceManager.BuildSshTarget(p) + ":" + p.Port, 10.5, FontWeights.Medium, t.Secondary), copy), V.P(8, 3), t.P(0.06), 6));
            if (connected) head.Children.Add(StudioUi.PillButton("Disconnect", null, false, Disconnect));
            else head.Children.Add(StudioUi.PillButton("Connect", "bolt.fill", true, () => Connect(p, p.Protocol == "ssh" ? 0 : 1)));
            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.Children.Add(V.Box(head, V.P(14, 8), t.PanelBackground, 0, t.Separator, 0));
            UIElement body;
            if (!connected) body = Dashboard(p);
            else if (_tab == 0) body = _terminalPane;
            else if (_tab == 1) body = _filesPane;
            else body = InfoTab(p);
            var fe = body as FrameworkElement;
            if (fe != null && fe.Parent is Panel) ((Panel)fe.Parent).Children.Remove(fe);
            Grid.SetRow(body, 1);
            root.Children.Add(body);
            _detail.Child = root;
            if (connected && _tab == 0) Dispatcher.BeginInvoke(new Action(() => _termIn.Focus()), System.Windows.Threading.DispatcherPriority.Input);
        }

        UIElement Dashboard(SSHConfigProfile p)
        {
            var t = Theme.Current;
            Func<string, string, string, UIElement> tile = (title, value, icon) => V.Box(V.VLead(4, V.H(5, Sym.Icon(icon, 10, t.Secondary), V.T(title, 9.5, FontWeights.Bold, t.Secondary)), V.T(value, 12.5, FontWeights.SemiBold, t.Primary)), V.P(14, 10), t.P(0.04), 10, t.P(0.08), 1);
            var avatar = new Border { Width = 64, Height = 64, CornerRadius = new CornerRadius(32), Background = t.P(0.05), BorderBrush = t.P(0.12), BorderThickness = new Thickness(1), Child = Sym.Icon("terminal", 24, t.Primary) };
            ((FrameworkElement)avatar.Child).HorizontalAlignment = HorizontalAlignment.Center; ((FrameworkElement)avatar.Child).VerticalAlignment = VerticalAlignment.Center;
            var col = V.Vs(16, V.Sp(), avatar, V.T(p.Name, 16, FontWeights.Bold, t.Primary), V.Mono(SshCommand(p), 11.5, FontWeights.Normal, t.Secondary),
                V.H(14, tile("PROTOCOL", p.Protocol.ToUpperInvariant(), "network"), tile("HOST", string.IsNullOrEmpty(p.HostName) ? p.Name : p.HostName, "server.rack"), tile("PORT", p.Port.ToString(), "number"), tile("AUTH", string.IsNullOrWhiteSpace(p.IdentityFile) ? "Key / Password" : "SSH Key", "key.fill")),
                V.H(14,
                    p.Protocol == "ssh" ? StudioUi.PillButton("Connect Terminal (SSH)", "terminal", true, () => Connect(p, 0)) : null,
                    StudioUi.PillButton("Browse Files (SFTP)", "folder", p.Protocol != "ssh", () => Connect(p, 1))),
                V.Sp());
            return col;
        }

        UIElement InfoTab(SSHConfigProfile p)
        {
            var t = Theme.Current;
            Func<string, string, UIElement> row = (l, v) => { var lab = V.T(l, 12, FontWeights.Medium, t.Secondary); lab.Width = 130; return V.H(8, lab, V.Mono(v, 12, FontWeights.Normal, t.Primary)); };
            var rows = V.VLead(12, V.T("Connection Details", 12.5, FontWeights.SemiBold, t.Primary), row("Name", p.Name), row("Type", p.Protocol.ToUpperInvariant()),
                row("Host", string.IsNullOrEmpty(p.HostName) ? p.Name : p.HostName), row("Port", p.Port.ToString()), row("Username", p.User));
            if (!string.IsNullOrEmpty(p.Provider))
            {
                var preset = RemoteCloudPresets.All.FirstOrDefault(x => x[0] == p.Provider);
                rows.Children.Add(row("Cloud Provider", preset != null ? preset[1] : p.Provider));
            }
            if (!string.IsNullOrWhiteSpace(p.IdentityFile)) rows.Children.Add(row("Key Path", p.IdentityFile));
            if (!string.IsNullOrWhiteSpace(p.ProxyJump)) rows.Children.Add(row("Proxy Jump", p.ProxyJump));
            if (p.LastConnected.HasValue) rows.Children.Add(row("Last Connected", p.LastConnected.Value.ToString("g")));
            rows.Children.Add(row("Known Host", SshHostKeys.HostPattern(string.IsNullOrEmpty(p.HostName) ? p.Name : p.HostName, p.Port)));
            return StudioUi.Scroller(V.Box(V.Box(rows, V.P(16), t.P(0.03), 10, t.P(0.08), 1), V.P(20), null, 0));
        }

        UIElement Welcome()
        {
            var t = Theme.Current;
            var presets = new System.Windows.Controls.Primitives.UniformGrid { Columns = 5 };
            foreach (var pr in RemoteCloudPresets.All)
            {
                var preset = pr;
                var b = V.Button(V.Box(V.Vs(6, Sym.Icon(pr[2], 16, t.Accent), V.T(pr[1], 11, FontWeights.Medium, t.Primary)), V.P(8, 12), t.P(0.04), 10, t.P(0.08), 1), () => ApplyPreset(preset));
                b.Margin = new Thickness(0, 0, 8, 0);
                presets.Children.Add(b);
            }
            return V.Vs(14, V.Sp(),
                Sym.Icon("server.rack", 34, t.P(0.85)),
                V.T("Remote Explorer", 18, FontWeights.Bold, t.Primary),
                V.T("Select an existing server from the left sidebar or create a new remote session.", 12, FontWeights.Normal, t.Secondary),
                V.H(10, StudioUi.PillButton("Add Remote Server", "plus", true, () => _newHost.Focus()), StudioUi.PillButton("Import ~/.ssh/config", "square.and.arrow.down", false, ReloadProfiles)),
                new Border { Height = 10 },
                V.T("Quick Cloud Presets", 11, FontWeights.Bold, t.Secondary),
                V.Size(presets, 560, double.NaN),
                V.Sp());
        }

        void BrowseRemote()
        {
            var prof = _connected ?? _selected;
            if (prof == null) { _statusText.Text = "Select a profile first."; return; }
            _statusText.Text = "Listing " + _remoteDir + " on " + prof.Name + "...";
            string dir = _remoteDir;
            Task.Run(delegate
            {
                string err;
                var entries = RemoteWorkspaceManager.ListDirectory(prof, dir, out err);
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    _entries = entries;
                    _statusText.Text = string.IsNullOrEmpty(err) ? ("Listed " + entries.Count + " items in " + dir) : ("SSH error: " + err.Trim());
                    RenderEntries();
                }));
            });
        }

        void RenderEntries()
        {
            var t = Theme.Current;
            _fileList.Children.Clear();
            foreach (var e in _entries)
            {
                var entry = e;
                var row = V.H(8,
                    Sym.Icon(e.IsDirectory ? "folder.fill" : "doc.text", 13, e.IsDirectory ? t.SysBlue : t.Secondary),
                    V.Flex(V.T(e.Name, 12, FontWeights.Medium, t.Primary)),
                    V.Mono(e.Modified, 10.5, FontWeights.Normal, t.Tertiary),
                    V.Mono(e.IsDirectory ? "<DIR>" : (e.SizeBytes + " B"), 10.5, FontWeights.Normal, t.Secondary),
                    V.Mono(e.Permissions, 10.5, FontWeights.Normal, t.Tertiary));
                var btn = V.Button(V.Box(row, V.P(8, 5), t.ElevatedBackground, 5), delegate
                {
                    if (entry.IsDirectory) { _remoteDir = entry.FullPath; _pathBox.Text = _remoteDir; BrowseRemote(); }
                    else PullAndOpen(entry);
                });
                btn.Margin = new Thickness(0, 0, 0, 4);
                _fileList.Children.Add(btn);
            }
        }

        void PullAndOpen(RemoteEntry entry)
        {
            var prof = _connected ?? _selected;
            if (prof == null) return;
            string cacheDir = Path.Combine(Path.Combine(Defaults.Dir, "RemoteCache"), prof.Name);
            _statusText.Text = "Pulling " + entry.FullPath + "...";
            Task.Run(delegate
            {
                string err;
                string local = RemoteWorkspaceManager.FetchFile(prof, entry.FullPath, cacheDir, out err);
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    if (local != null) { _statusText.Text = "Opened " + local; (_app ?? AppState.Shared).OpenFile(local); }
                    else _statusText.Text = "Fetch failed: " + err;
                }));
            });
        }

        void RunRemoteCmd()
        {
            var prof = _connected ?? _selected;
            if (prof == null) { _cmdOut.Text = "Select a host first."; return; }
            string cmd = _cmdBox.Text;
            _cmdOut.Text = "Running on " + prof.Name + "...";
            Task.Run(delegate
            {
                var r = RemoteWorkspaceManager.RunCommand(prof, cmd, 20000);
                Dispatcher.BeginInvoke(new Action(delegate { _cmdOut.Text = "Exit " + r.ExitCode + " (" + r.ElapsedMs + " ms)\n" + r.Combined; }));
            });
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 3. SCENARIO STUDIO (Persistent Test/Workflow Scenarios + JSON Report)
    // ═════════════════════════════════════════════════════════════════════════════

    public class ScenarioStep
    {
        public string Id = Guid.NewGuid().ToString("N").Substring(0, 8);
        public string Name = "Step";
        public string Kind = "shell"; // http | shell | file_exists | file_contains
        public string Target = "";
        public string Method = "GET";
        public string Body = "";
        public int ExpectedStatus = 200;
        public string ExpectedText = "";
        public int TimeoutMs = 15000;
    }

    public class ScenarioSuite
    {
        public string Id = Guid.NewGuid().ToString("N").Substring(0, 8);
        public string Name = "Default Suite";
        public List<ScenarioStep> Steps = new List<ScenarioStep>();
    }

    public class ScenarioStepResult
    {
        public string StepId = "";
        public string StepName = "";
        public string Kind = "";
        public bool Passed;
        public long ElapsedMs;
        public string Details = "";
        public string OutputPreview = "";
    }

    public class ScenarioRunReport
    {
        public string SuiteName = "";
        public string TimestampUtc = "";
        public int TotalSteps;
        public int PassedSteps;
        public int FailedSteps;
        public long TotalElapsedMs;
        public List<ScenarioStepResult> Results = new List<ScenarioStepResult>();
    }

    public static class ScenarioService
    {
        public static string DefaultSuitePath(string workspaceDir)
        {
            string root = !string.IsNullOrEmpty(workspaceDir) ? workspaceDir : Defaults.Dir;
            return Path.Combine(Path.Combine(root, ".microcode"), "scenarios.json");
        }

        public static ScenarioSuite LoadSuite(string path)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path))
                return new ScenarioSuite { Name = "Workspace Scenarios" };
            try
            {
                var o = DJ.Obj(File.ReadAllText(path, Encoding.UTF8));
                if (o == null) return new ScenarioSuite();
                var suite = new ScenarioSuite
                {
                    Id = DJ.Str(o, "id") ?? Guid.NewGuid().ToString("N").Substring(0, 8),
                    Name = DJ.Str(o, "name") ?? "Workspace Scenarios"
                };
                var arr = DJ.Arr(o, "steps");
                if (arr != null)
                {
                    for (int i = 0; i < arr.Count; i++)
                    {
                        var s = arr[i] as Dictionary<string, object>;
                        if (s == null) continue;
                        double? expSt = DJ.Num(s, "expectedStatus");
                        double? tmo = DJ.Num(s, "timeoutMs");
                        suite.Steps.Add(new ScenarioStep
                        {
                            Id = DJ.Str(s, "id") ?? Guid.NewGuid().ToString("N").Substring(0, 8),
                            Name = DJ.Str(s, "name") ?? ("Step " + (i + 1)),
                            Kind = DJ.Str(s, "kind") ?? "shell",
                            Target = DJ.Str(s, "target") ?? "",
                            Method = DJ.Str(s, "method") ?? "GET",
                            Body = DJ.Str(s, "body") ?? "",
                            ExpectedStatus = expSt.HasValue ? (int)expSt.Value : 200,
                            ExpectedText = DJ.Str(s, "expectedText") ?? "",
                            TimeoutMs = tmo.HasValue && tmo.Value > 0 ? (int)tmo.Value : 15000
                        });
                    }
                }
                return suite;
            }
            catch
            {
                return new ScenarioSuite();
            }
        }

        public static void SaveSuite(string path, ScenarioSuite suite)
        {
            if (string.IsNullOrEmpty(path) || suite == null) return;
            var steps = new List<Dictionary<string, object>>();
            for (int i = 0; i < suite.Steps.Count; i++)
            {
                var st = suite.Steps[i];
                steps.Add(new Dictionary<string, object>
                {
                    { "id", st.Id }, { "name", st.Name }, { "kind", st.Kind }, { "target", st.Target },
                    { "method", st.Method }, { "body", st.Body }, { "expectedStatus", st.ExpectedStatus },
                    { "expectedText", st.ExpectedText }, { "timeoutMs", st.TimeoutMs }
                });
            }
            var payload = new Dictionary<string, object>
            {
                { "id", suite.Id },
                { "name", suite.Name },
                { "steps", steps.ToArray() }
            };
            Defaults.WriteAtomic(path, ScienceService.PrettyJson(DJ.Ser(payload)));
        }

        public static ScenarioStepResult RunStep(ScenarioStep step, string workingDir)
        {
            var res = new ScenarioStepResult
            {
                StepId = step.Id,
                StepName = step.Name,
                Kind = step.Kind
            };
            var sw = Stopwatch.StartNew();
            try
            {
                if (step.Kind == "http")
                {
                    var req = new HttpRequestMessage(new HttpMethod(string.IsNullOrEmpty(step.Method) ? "GET" : step.Method.ToUpperInvariant()), step.Target);
                    if (!string.IsNullOrEmpty(step.Body) && req.Method != HttpMethod.Get && req.Method != HttpMethod.Head)
                        req.Content = new StringContent(step.Body, Encoding.UTF8, "application/json");
                    var resp = DotminiNet.Http.SendAsync(req).Result;
                    int code = (int)resp.StatusCode;
                    string body = resp.Content.ReadAsStringAsync().Result ?? "";
                    res.OutputPreview = body.Length > 800 ? body.Substring(0, 800) + "..." : body;
                    bool statusOk = step.ExpectedStatus <= 0 ? (code >= 200 && code < 300) : (code == step.ExpectedStatus);
                    bool textOk = string.IsNullOrEmpty(step.ExpectedText) || body.Contains(step.ExpectedText);
                    res.Passed = statusOk && textOk;
                    res.Details = "HTTP " + code + (textOk ? "" : (" (missing \"" + step.ExpectedText + "\")"));
                }
                else if (step.Kind == "file_exists" || step.Kind == "file_contains")
                {
                    string p = Path.IsPathRooted(step.Target) ? step.Target : Path.Combine(workingDir ?? Environment.CurrentDirectory, step.Target ?? "");
                    bool exists = File.Exists(p) || Directory.Exists(p);
                    if (!exists)
                    {
                        res.Passed = false;
                        res.Details = "Missing path: " + p;
                    }
                    else if (step.Kind == "file_exists")
                    {
                        res.Passed = true;
                        res.Details = "Found: " + p;
                    }
                    else
                    {
                        string content = File.ReadAllText(p, Encoding.UTF8);
                        res.OutputPreview = content.Length > 800 ? content.Substring(0, 800) + "..." : content;
                        bool has = string.IsNullOrEmpty(step.ExpectedText) || content.Contains(step.ExpectedText);
                        res.Passed = has;
                        res.Details = has ? "Matched expected text." : ("Missing text: " + step.ExpectedText);
                    }
                }
                else
                {
                    var exec = StudioProcess.RunShell(step.Target, workingDir, step.TimeoutMs, null);
                    string combined = exec.Combined;
                    res.OutputPreview = combined.Length > 800 ? combined.Substring(0, 800) + "..." : combined;
                    bool textOk = string.IsNullOrEmpty(step.ExpectedText) || combined.Contains(step.ExpectedText);
                    res.Passed = exec.Ok && textOk;
                    res.Details = "Exit " + exec.ExitCode + (textOk ? "" : (" (missing \"" + step.ExpectedText + "\")"));
                }
            }
            catch (Exception ex)
            {
                res.Passed = false;
                res.Details = ex.Message;
            }
            sw.Stop();
            res.ElapsedMs = sw.ElapsedMilliseconds;
            return res;
        }

        public static ScenarioRunReport RunSuite(ScenarioSuite suite, string workingDir)
        {
            var report = new ScenarioRunReport
            {
                SuiteName = suite != null ? suite.Name : "",
                TimestampUtc = DateTime.UtcNow.ToString("o", CultureInfo.InvariantCulture)
            };
            if (suite == null) return report;
            var sw = Stopwatch.StartNew();
            for (int i = 0; i < suite.Steps.Count; i++)
            {
                var r = RunStep(suite.Steps[i], workingDir);
                report.Results.Add(r);
                report.TotalSteps++;
                if (r.Passed) report.PassedSteps++; else report.FailedSteps++;
            }
            sw.Stop();
            report.TotalElapsedMs = sw.ElapsedMilliseconds;
            return report;
        }

        public static string ExportReportJson(ScenarioRunReport report)
        {
            var items = new List<Dictionary<string, object>>();
            for (int i = 0; i < report.Results.Count; i++)
            {
                var r = report.Results[i];
                items.Add(new Dictionary<string, object>
                {
                    { "stepId", r.StepId }, { "stepName", r.StepName }, { "kind", r.Kind },
                    { "passed", r.Passed }, { "elapsedMs", r.ElapsedMs },
                    { "details", r.Details }, { "outputPreview", r.OutputPreview }
                });
            }
            var obj = new Dictionary<string, object>
            {
                { "suiteName", report.SuiteName },
                { "timestampUtc", report.TimestampUtc },
                { "totalSteps", report.TotalSteps },
                { "passedSteps", report.PassedSteps },
                { "failedSteps", report.FailedSteps },
                { "totalElapsedMs", report.TotalElapsedMs },
                { "results", items.ToArray() }
            };
            return ScienceService.PrettyJson(DJ.Ser(obj));
        }
    }

    public class ScenarioStudioView : Grid
    {
        readonly AppState _app;
        ScenarioSuite _suite;
        ScenarioRunReport _lastReport;
        readonly StackPanel _stepsPanel = new StackPanel();
        TextBox _stepName, _stepTarget, _stepExpect, _previewBox;
        string _newKind = "shell";
        readonly TextBlock _summaryLbl;

        public ScenarioStudioView() : this(AppState.Shared) { }
        public ScenarioStudioView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            _suite = ScenarioService.LoadSuite(SuitePath);
            _summaryLbl = V.T("Loaded " + _suite.Steps.Count + " steps", 11.5, FontWeights.Medium, t.Secondary);

            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            Children.Add(StudioUi.Header("flowchart", "Scenario Studio", "Sequential HTTP, Shell & File Assertion Suites (.microcode/scenarios.json)",
                _summaryLbl,
                StudioUi.PillButton("Save", "square.and.arrow.down", false, delegate
                {
                    ScenarioService.SaveSuite(SuitePath, _suite);
                    _summaryLbl.Text = "Saved " + SuitePath;
                }),
                StudioUi.PillButton("Export Report", "doc.text", false, ExportReport),
                StudioUi.PillButton("Run Suite", "play.fill", true, RunAll)));

            var addBar = BuildAddBar();
            Grid.SetRow(addBar, 1);
            Children.Add(addBar);

            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.55, GridUnitType.Star) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.45, GridUnitType.Star) });
            Grid.SetRow(split, 2);
            Children.Add(split);

            split.Children.Add(StudioUi.Scroller(V.Box(_stepsPanel, V.P(12), Brushes.Transparent, 0)));
            var sep = V.Line(t.Separator, false);
            Grid.SetColumn(sep, 1);
            split.Children.Add(sep);
            _previewBox = StudioUi.MultiLineEditor("Run a scenario suite to inspect step output and JSON report previews.", true, true);
            Grid.SetColumn(_previewBox, 2);
            split.Children.Add(_previewBox);

            RenderSteps();
        }

        string SuitePath { get { return ScenarioService.DefaultSuitePath(_app.WorkspaceFolder); } }

        UIElement BuildAddBar()
        {
            var t = Theme.Current;
            var kinds = new[] { "shell", "http", "file_exists", "file_contains" };
            var kindRow = V.H(4);
            for (int i = 0; i < kinds.Length; i++)
            {
                string k = kinds[i];
                kindRow.Children.Add(StudioUi.PillButton(k, null, k == _newKind, delegate { _newKind = k; }));
            }
            var nBox = StudioUi.InputBox("Step Name", "Check Build", 140, out _stepName);
            var tBox = StudioUi.InputBox("Target (URL / command / file path)", "echo ok", 220, out _stepTarget);
            var eBox = StudioUi.InputBox("Expected substring", "", 150, out _stepExpect);
            return V.Box(V.VLead(6, kindRow, V.H(6, nBox, V.Flex(tBox), eBox,
                StudioUi.PillButton("Add Step", "plus", true, delegate
                {
                    _suite.Steps.Add(new ScenarioStep
                    {
                        Name = string.IsNullOrWhiteSpace(_stepName.Text) ? "Step" : _stepName.Text.Trim(),
                        Kind = _newKind,
                        Target = _stepTarget.Text.Trim(),
                        ExpectedText = _stepExpect.Text
                    });
                    RenderSteps();
                }))), V.P(12, 8), t.PanelBackground, 0, t.Separator, 1);
        }

        void RenderSteps()
        {
            var t = Theme.Current;
            _stepsPanel.Children.Clear();
            for (int i = 0; i < _suite.Steps.Count; i++)
            {
                int idx = i;
                var st = _suite.Steps[i];
                ScenarioStepResult res = null;
                if (_lastReport != null)
                    res = _lastReport.Results.FirstOrDefault(r => r.StepId == st.Id);
                Brush badgeBg = res == null ? t.P(0.08) : (res.Passed ? t.Op(t.SysGreen, 0.22) : t.Op(t.SysRed, 0.22));
                Brush badgeFg = res == null ? t.Secondary : (res.Passed ? t.SysGreen : t.SysRed);
                string badgeTxt = res == null ? st.Kind : ((res.Passed ? "PASS " : "FAIL ") + res.ElapsedMs + "ms");

                var row = V.H(8,
                    V.Box(V.T(badgeTxt, 10.5, FontWeights.SemiBold, badgeFg), V.P(8, 3), badgeBg, 5),
                    V.Flex(V.VLead(2,
                        V.T((i + 1) + ". " + st.Name, 12, FontWeights.SemiBold, t.Primary),
                        V.Mono(st.Kind + ": " + st.Target, 10.5, FontWeights.Normal, t.Secondary))),
                    V.Button(Sym.Icon("trash", 11, t.SysRed), delegate { _suite.Steps.RemoveAt(idx); RenderSteps(); }));
                var card = V.Button(V.Box(row, V.P(10, 7), t.ElevatedBackground, 6, t.Separator, 1), delegate
                {
                    if (res != null) _previewBox.Text = res.Details + "\n\n" + res.OutputPreview;
                });
                card.Margin = new Thickness(0, 0, 0, 6);
                _stepsPanel.Children.Add(card);
            }
        }

        void RunAll()
        {
            var suite = _suite;
            string wd = _app.WorkspaceFolder ?? Environment.CurrentDirectory;
            _summaryLbl.Text = "Running " + suite.Steps.Count + " steps...";
            Task.Run(delegate
            {
                var report = ScenarioService.RunSuite(suite, wd);
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    _lastReport = report;
                    _summaryLbl.Text = report.PassedSteps + "/" + report.TotalSteps + " passed (" + report.TotalElapsedMs + " ms)";
                    _summaryLbl.Foreground = report.FailedSteps == 0 ? Theme.Current.SysGreen : Theme.Current.SysRed;
                    _previewBox.Text = ScenarioService.ExportReportJson(report);
                    RenderSteps();
                }));
            });
        }

        void ExportReport()
        {
            if (_lastReport == null) { _summaryLbl.Text = "Run suite first to export report."; return; }
            string dir = Path.GetDirectoryName(SuitePath);
            Directory.CreateDirectory(dir);
            string outPath = Path.Combine(dir, "scenario-report.json");
            Defaults.WriteAtomic(outPath, ScenarioService.ExportReportJson(_lastReport));
            _summaryLbl.Text = "Exported " + outPath;
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 4. EMBEDDED & IOT STUDIO (Serial Monitor + Toolchain + Backtrace Decoder)
    // ═════════════════════════════════════════════════════════════════════════════

    public class BacktraceFrame
    {
        public string PcHex = "";
        public string SpHex = "";
        public string Symbol = "";
        public string FileLine = "";
    }

    public class BacktraceDecodeResult
    {
        public string Architecture = "Unknown";
        public string PanicReason = "";
        public string FaultAddress = "";
        public List<BacktraceFrame> Frames = new List<BacktraceFrame>();
        public string Summary = "";
    }

    public class EmbeddedHardwareService : IDisposable
    {
        public static readonly int[] SupportedBaudRates = new[] { 9600, 19200, 38400, 57600, 115200, 230400, 460800, 921600 };
        SerialPort _port;
        public event Action<string> DataReceived;
        public bool IsConnected { get { return _port != null && _port.IsOpen; } }

        public static string[] ListSerialPorts()
        {
            try { return SerialPort.GetPortNames().OrderBy(x => x).ToArray(); }
            catch { return new string[0]; }
        }

        public string Connect(string portName, int baudRate)
        {
            Disconnect();
            if (string.IsNullOrWhiteSpace(portName)) return "No serial port selected.";
            try
            {
                _port = new SerialPort(portName.Trim(), baudRate, Parity.None, 8, StopBits.One);
                _port.Encoding = Encoding.UTF8;
                _port.ReadTimeout = 500;
                _port.WriteTimeout = 500;
                _port.DataReceived += delegate
                {
                    try
                    {
                        if (_port != null && _port.IsOpen)
                        {
                            string chunk = _port.ReadExisting();
                            if (!string.IsNullOrEmpty(chunk) && DataReceived != null) DataReceived(chunk);
                        }
                    }
                    catch { }
                };
                _port.Open();
                return null;
            }
            catch (Exception ex)
            {
                Disconnect();
                return ex.Message;
            }
        }

        public void Disconnect()
        {
            if (_port != null)
            {
                try { if (_port.IsOpen) _port.Close(); } catch { }
                try { _port.Dispose(); } catch { }
                _port = null;
            }
        }

        public bool SendLine(string text)
        {
            if (!IsConnected) return false;
            try { _port.WriteLine(text ?? ""); return true; }
            catch { return false; }
        }

        public static void BuildToolchainCommand(string tool, string action, string port, string target, out string exe, out string args)
        {
            string p = string.IsNullOrWhiteSpace(port) ? "COM3" : port.Trim();
            string tgt = string.IsNullOrWhiteSpace(target) ? "esp32:esp32:esp32" : target.Trim();
            switch ((tool ?? "arduino-cli").ToLowerInvariant())
            {
                case "pio":
                    exe = "pio";
                    args = action == "flash" ? ("run -t upload --upload-port " + p) : (action == "erase" ? "run -t erase" : "run");
                    break;
                case "esptool":
                    exe = "esptool.py";
                    args = action == "erase" ? ("--port " + p + " erase_flash") : ("--port " + p + " chip_id");
                    break;
                case "idf.py":
                    exe = "idf.py";
                    args = action == "flash" ? ("-p " + p + " flash") : (action == "erase" ? ("-p " + p + " erase-flash") : "build");
                    break;
                case "avrdude":
                    exe = "avrdude";
                    args = "-p " + tgt + " -c arduino -P " + p + " -b 115200";
                    break;
                default:
                    exe = "arduino-cli";
                    args = action == "flash"
                        ? ("upload -p " + p + " --fqbn " + tgt)
                        : ("compile --fqbn " + tgt);
                    break;
            }
        }

        public static StudioExecResult RunToolchain(string tool, string action, string port, string target, string workDir, Action<string> onLine)
        {
            string exe, args;
            BuildToolchainCommand(tool, action, port, target, out exe, out args);
            string resolved = StudioProcess.FindExecutable(exe);
            if (resolved == null)
                return new StudioExecResult { ExitCode = -1, StdErr = exe + " not found on PATH." };
            return StudioProcess.Run(resolved, args, workDir, 60000, onLine);
        }

        public static BacktraceDecodeResult DecodeBacktrace(string crashLog, string elfPath)
        {
            var res = new BacktraceDecodeResult();
            if (string.IsNullOrWhiteSpace(crashLog))
            {
                res.Summary = "Paste a serial crash / Guru Meditation / HardFault log.";
                return res;
            }

            var panicM = Regex.Match(crashLog, @"Guru Meditation Error:\s*([^\r\n]+)", RegexOptions.IgnoreCase);
            if (panicM.Success)
            {
                res.Architecture = "Xtensa / ESP32";
                res.PanicReason = panicM.Groups[1].Value.Trim();
            }
            var exvM = Regex.Match(crashLog, @"EXCVADDR\s*:\s*(0x[0-9a-fA-F]+)", RegexOptions.IgnoreCase);
            if (exvM.Success) res.FaultAddress = exvM.Groups[1].Value;

            var btPairs = Regex.Matches(crashLog, @"(0x4[0-9a-fA-F]{7}):(0x3[0-9a-fA-F]{7})");
            if (btPairs.Count > 0)
            {
                res.Architecture = "Xtensa / ESP32";
                for (int i = 0; i < btPairs.Count; i++)
                {
                    res.Frames.Add(new BacktraceFrame
                    {
                        PcHex = btPairs[i].Groups[1].Value,
                        SpHex = btPairs[i].Groups[2].Value
                    });
                }
            }
            else
            {
                var armM = Regex.Matches(crashLog, @"(?:PC|LR|BFAR|MMFAR)\s*[:=]\s*(0x[0-9a-fA-F]{7,8})", RegexOptions.IgnoreCase);
                if (armM.Count > 0) res.Architecture = "ARM Cortex-M";
                for (int i = 0; i < armM.Count; i++)
                    res.Frames.Add(new BacktraceFrame { PcHex = armM[i].Groups[1].Value });
            }

            if (res.Frames.Count == 0)
            {
                var hexes = Regex.Matches(crashLog, @"0x[0-9a-fA-F]{8}");
                for (int i = 0; i < hexes.Count; i++)
                    res.Frames.Add(new BacktraceFrame { PcHex = hexes[i].Value });
            }

            if (!string.IsNullOrEmpty(elfPath) && File.Exists(elfPath) && res.Frames.Count > 0)
            {
                string addr2line = StudioProcess.FindExecutable("xtensa-esp32-elf-addr2line", "arm-none-eabi-addr2line", "addr2line");
                if (addr2line != null)
                {
                    string pcs = string.Join(" ", res.Frames.Select(f => f.PcHex).ToArray());
                    var run = StudioProcess.Run(addr2line, "-pfiaC -e " + StudioProcess.QuoteArg(elfPath) + " " + pcs, null, 10000, null);
                    if (run.Ok)
                    {
                        string[] lines = run.StdOut.Replace("\r\n", "\n").Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
                        for (int i = 0; i < Math.Min(lines.Length, res.Frames.Count); i++)
                            res.Frames[i].FileLine = lines[i].Trim();
                    }
                }
            }

            string hint = "";
            if (crashLog.IndexOf("LoadProhibited", StringComparison.OrdinalIgnoreCase) >= 0)
                hint = "Null/invalid pointer dereference (LoadProhibited).";
            else if (crashLog.IndexOf("StoreProhibited", StringComparison.OrdinalIgnoreCase) >= 0)
                hint = "Write to invalid/read-only memory address (StoreProhibited).";
            else if (crashLog.IndexOf("InstrFetchProhibited", StringComparison.OrdinalIgnoreCase) >= 0)
                hint = "Corrupted function pointer or stack return address.";
            else if (crashLog.IndexOf("HardFault", StringComparison.OrdinalIgnoreCase) >= 0)
                hint = "ARM HardFault: check stack overflow, unaligned access, or null pointer.";

            res.Summary = res.Architecture + " | " + res.Frames.Count + " frame(s)" +
                (string.IsNullOrEmpty(res.PanicReason) ? "" : (" | " + res.PanicReason)) +
                (string.IsNullOrEmpty(hint) ? "" : ("\nHint: " + hint));
            return res;
        }

        public void Dispose() { Disconnect(); }
    }

    /// <summary>Non-UI parts of the Embed &amp; IoT tools: plotter line parsing, ELF size/nm reports, ESP partition tables,
    /// board pinouts and sketch templates.</summary>
    public static class EmbeddedTools
    {
        public class ElfSection { public string Name = ""; public long Size, Addr; public string Region = ""; }
        public class ElfSymbol { public string Name = "", Type = ""; public long Size; }
        public class Partition { public string Name = "", Type = "", SubType = ""; public long Offset, Size; }
        public class Board { public string Id, Name, Fqbn, Chip; public long FlashBytes, SramBytes; public string[][] Pins; }

        public static readonly List<Board> Boards = new List<Board>
        {
            new Board { Id = "esp32", Name = "ESP32 DevKitC", Fqbn = "esp32:esp32:esp32", Chip = "esp32", FlashBytes = 4L << 20, SramBytes = 520L << 10, Pins = new[] {
                new[] { "GPIO0", "Boot strap, ADC2_CH1, TOUCH1" }, new[] { "GPIO2", "On-board LED, ADC2_CH2, TOUCH2" }, new[] { "GPIO4", "ADC2_CH0, TOUCH0" },
                new[] { "GPIO5", "VSPI CS0" }, new[] { "GPIO12", "Strap (flash voltage), ADC2_CH5, HSPI MISO" }, new[] { "GPIO13", "ADC2_CH4, HSPI MOSI" },
                new[] { "GPIO14", "ADC2_CH6, HSPI CLK" }, new[] { "GPIO15", "Strap, ADC2_CH3, HSPI CS0" }, new[] { "GPIO16", "UART2 RX" }, new[] { "GPIO17", "UART2 TX" },
                new[] { "GPIO18", "VSPI CLK" }, new[] { "GPIO19", "VSPI MISO" }, new[] { "GPIO21", "I2C SDA" }, new[] { "GPIO22", "I2C SCL" }, new[] { "GPIO23", "VSPI MOSI" },
                new[] { "GPIO25", "DAC1, ADC2_CH8" }, new[] { "GPIO26", "DAC2, ADC2_CH9" }, new[] { "GPIO27", "ADC2_CH7, TOUCH7" }, new[] { "GPIO32", "ADC1_CH4, TOUCH9" },
                new[] { "GPIO33", "ADC1_CH5, TOUCH8" }, new[] { "GPIO34", "Input only, ADC1_CH6" }, new[] { "GPIO35", "Input only, ADC1_CH7" }, new[] { "GPIO36 (VP)", "Input only, ADC1_CH0" },
                new[] { "GPIO39 (VN)", "Input only, ADC1_CH3" }, new[] { "GPIO1 / GPIO3", "UART0 TX / RX (USB serial)" }, new[] { "GPIO6–11", "Internal SPI flash — do not use" } } },
            new Board { Id = "esp32s3", Name = "ESP32-S3 DevKitC", Fqbn = "esp32:esp32:esp32s3", Chip = "esp32s3", FlashBytes = 8L << 20, SramBytes = 512L << 10, Pins = new[] {
                new[] { "GPIO0", "Boot strap" }, new[] { "GPIO1–10", "ADC1, TOUCH1–10" }, new[] { "GPIO19 / GPIO20", "USB D- / D+" }, new[] { "GPIO43 / GPIO44", "UART0 TX / RX" },
                new[] { "GPIO48", "RGB LED (WS2812)" }, new[] { "GPIO8 / GPIO9", "Default I2C SDA / SCL" }, new[] { "GPIO26–32", "Internal flash / PSRAM — do not use" } } },
            new Board { Id = "uno", Name = "Arduino Uno R3", Fqbn = "arduino:avr:uno", Chip = "atmega328p", FlashBytes = 32L << 10, SramBytes = 2L << 10, Pins = new[] {
                new[] { "D0 / D1", "UART RX / TX (USB serial)" }, new[] { "D2 / D3", "External interrupts INT0 / INT1 (D3 PWM)" }, new[] { "D5, D6, D9, D10, D11", "PWM" },
                new[] { "D10–D13", "SPI SS / MOSI / MISO / SCK" }, new[] { "D13", "On-board LED" }, new[] { "A0–A5", "Analog in (10-bit)" }, new[] { "A4 / A5", "I2C SDA / SCL" } } },
            new Board { Id = "pico", Name = "Raspberry Pi Pico", Fqbn = "rp2040:rp2040:rpipico", Chip = "rp2040", FlashBytes = 2L << 20, SramBytes = 264L << 10, Pins = new[] {
                new[] { "GP0 / GP1", "UART0 TX / RX" }, new[] { "GP4 / GP5", "I2C0 SDA / SCL" }, new[] { "GP16–19", "SPI0 RX / CS / SCK / TX" }, new[] { "GP25", "On-board LED" },
                new[] { "GP26–28", "ADC0–ADC2" }, new[] { "All GP pins", "PWM capable, 3.3 V logic" } } },
            new Board { Id = "nucleo", Name = "STM32 Nucleo-F401RE", Fqbn = "STMicroelectronics:stm32:Nucleo_64", Chip = "stm32f401", FlashBytes = 512L << 10, SramBytes = 96L << 10, Pins = new[] {
                new[] { "PA2 / PA3", "USART2 TX / RX (ST-LINK VCP)" }, new[] { "PA5", "LD2 user LED, SPI1 SCK" }, new[] { "PC13", "B1 user button" },
                new[] { "PB8 / PB9", "I2C1 SCL / SDA" }, new[] { "PA0–PA7", "ADC1 channels" } } }
        };

        public static Board FindBoard(string id) { return Boards.FirstOrDefault(b => b.Id == id) ?? Boards[0]; }

        public static string SketchTemplate(Board b)
        {
            string led = b.Id == "uno" ? "13" : b.Id == "pico" ? "25" : b.Id == "nucleo" ? "PA5" : "2";
            return "// " + b.Name + " — MicroCode Embed & IoT\nconst int LED_PIN = " + led + ";\n\nvoid setup() {\n  Serial.begin(115200);\n  pinMode(LED_PIN, OUTPUT);\n}\n\nvoid loop() {\n  digitalWrite(LED_PIN, HIGH);\n  delay(500);\n  digitalWrite(LED_PIN, LOW);\n  delay(500);\n  Serial.print(\"uptime:\");\n  Serial.println(millis() / 1000.0);\n}\n";
        }

        /// <summary>Sensor Plotter: "temp:23.5,hum:40", "temp=23.5 hum=40" or plain "1.0 2.0 3.0" (named v1, v2, …).</summary>
        public static Dictionary<string, double> ParsePlotLine(string line)
        {
            var d = new Dictionary<string, double>();
            if (string.IsNullOrWhiteSpace(line)) return d;
            var parts = line.Trim().Split(new[] { ',', ' ', '\t', ';' }, StringSplitOptions.RemoveEmptyEntries);
            int n = 0;
            foreach (var p in parts)
            {
                int sep = p.IndexOfAny(new[] { ':', '=' });
                string name = sep > 0 ? p.Substring(0, sep).Trim() : null, val = sep > 0 ? p.Substring(sep + 1).Trim() : p.Trim();
                double v;
                if (!double.TryParse(val, NumberStyles.Float, CultureInfo.InvariantCulture, out v)) continue;
                n++;
                d[name ?? ("v" + n)] = v;
            }
            return d;
        }

        /// <summary>`size -A` (GNU binutils SysV format): section, size, addr.</summary>
        public static List<ElfSection> ParseSizeA(string output)
        {
            var list = new List<ElfSection>();
            foreach (var raw in (output ?? "").Replace("\r", "").Split('\n'))
            {
                var m = Regex.Match(raw.Trim(), @"^(\.\S+)\s+(\d+)\s+(\d+)$");
                if (!m.Success) continue;
                var s = new ElfSection { Name = m.Groups[1].Value, Size = long.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture), Addr = long.Parse(m.Groups[3].Value, CultureInfo.InvariantCulture) };
                if (s.Size == 0) continue;
                s.Region = RegionOf(s.Name);
                list.Add(s);
            }
            return list;
        }

        public static string RegionOf(string section)
        {
            string n = section.ToLowerInvariant();
            if (n.Contains("iram")) return "IRAM";
            if (n.StartsWith(".text") || n.StartsWith(".rodata") || n.StartsWith(".flash") || n.Contains("irom") || n.Contains("drom") || n == ".init" || n == ".fini" || n.StartsWith(".isr_vector") || n.StartsWith(".arm")) return "Flash";
            if (n.StartsWith(".data") || n.StartsWith(".bss") || n.Contains("dram") || n.StartsWith(".noinit") || n.StartsWith(".heap") || n.StartsWith(".stack")) return "SRAM";
            return "Other";
        }

        /// <summary>`nm --size-sort -S -C` lines "addr size type name", largest first.</summary>
        public static List<ElfSymbol> ParseNm(string output)
        {
            var list = new List<ElfSymbol>();
            foreach (var raw in (output ?? "").Replace("\r", "").Split('\n'))
            {
                var m = Regex.Match(raw.Trim(), @"^[0-9a-fA-F]+\s+([0-9a-fA-F]+)\s+(\w)\s+(.+)$");
                if (!m.Success) continue;
                list.Add(new ElfSymbol { Size = Convert.ToInt64(m.Groups[1].Value, 16), Type = m.Groups[2].Value, Name = m.Groups[3].Value.Trim() });
            }
            return list.OrderByDescending(s => s.Size).ToList();
        }

        public static long ParseSize(string s)
        {
            s = (s ?? "").Trim();
            if (s.Length == 0) return 0;
            long mul = 1;
            char last = char.ToUpperInvariant(s[s.Length - 1]);
            if (last == 'K') { mul = 1024; s = s.Substring(0, s.Length - 1); }
            else if (last == 'M') { mul = 1024 * 1024; s = s.Substring(0, s.Length - 1); }
            long v;
            if (s.StartsWith("0x", StringComparison.OrdinalIgnoreCase)) v = Convert.ToInt64(s.Substring(2), 16);
            else v = long.Parse(s, CultureInfo.InvariantCulture);
            return v * mul;
        }

        /// <summary>ESP-IDF partitions.csv: blank offsets follow the previous partition (app partitions 64 KB aligned, data 4 KB),
        /// the table starts at 0x9000.</summary>
        public static List<Partition> ParsePartitionsCsv(string csv)
        {
            var list = new List<Partition>();
            long next = 0x9000;
            foreach (var raw in (csv ?? "").Replace("\r", "").Split('\n'))
            {
                string line = raw.Trim();
                if (line.Length == 0 || line.StartsWith("#")) continue;
                var c = line.Split(',').Select(x => x.Trim()).ToArray();
                if (c.Length < 5) continue;
                var p = new Partition { Name = c[0], Type = c[1], SubType = c[2] };
                long align = p.Type == "app" ? 0x10000 : 0x1000;
                try
                {
                    p.Offset = c[3].Length > 0 ? ParseSize(c[3]) : ((next + align - 1) / align) * align;
                    p.Size = ParseSize(c[4]);
                }
                catch (FormatException) { continue; }
                catch (OverflowException) { continue; }
                next = p.Offset + p.Size;
                list.Add(p);
            }
            return list;
        }

        public static string FormatBytes(long b)
        {
            if (b >= 1 << 20) return (b / 1048576.0).ToString("0.00", CultureInfo.InvariantCulture) + " MB";
            if (b >= 1 << 10) return (b / 1024.0).ToString("0.0", CultureInfo.InvariantCulture) + " KB";
            return b + " B";
        }

        public static string FindTool(string chip, string tool)
        {
            string prefix = chip.StartsWith("esp32s3") ? "xtensa-esp32s3-elf-" : chip.StartsWith("esp32") ? "xtensa-esp32-elf-" : chip.StartsWith("stm32") ? "arm-none-eabi-" : chip == "rp2040" ? "arm-none-eabi-" : chip.StartsWith("atmega") ? "avr-" : "";
            return StudioProcess.FindExecutable(prefix + tool, "arm-none-eabi-" + tool, tool);
        }
    }

    /// <summary>Port of EmbeddedStudioView: board picker, the ten-tool sidebar (DEVELOP · HARDWARE) and the AI panel.</summary>
    public class EmbeddedStudioView : Grid, IDisposable
    {
        public void Dispose() { try { _svc.Dispose(); } catch { } }
        static readonly string[][] Tools =
        {
            new[] { "Sketch IDE", "chevron.left.forwardslash.chevron.right", "DEVELOP" }, new[] { "Terminal", "terminal", "DEVELOP" }, new[] { "Plotter", "waveform.path.ecg", "DEVELOP" },
            new[] { "Pinout", "cpu", "HARDWARE" }, new[] { "ELF Memory", "memorychip", "HARDWARE" }, new[] { "Partitions", "square.split.3x1", "HARDWARE" },
            new[] { "Flasher", "bolt", "HARDWARE" }, new[] { "Crash Decoder", "ladybug", "HARDWARE" }, new[] { "Wireless OTA", "antenna.radiowaves.left.and.right", "HARDWARE" },
            new[] { "BLE & NUS", "dot.radiowaves.left.and.right", "HARDWARE" }
        };
        readonly AppState _app;
        readonly EmbeddedHardwareService _svc = new EmbeddedHardwareService();
        int _tool;
        string _selectedPort = "", _toolchain = "arduino-cli", _boardId = Defaults.Str("embeddedBoard", "esp32"), _sketchPath;
        int _baud = 115200;
        bool _showAI = true, _aiBusy;
        readonly Border _header = new Border(), _sidebar = new Border(), _body = new Border(), _ai = new Border();
        TextBox _monitorOut, _txBox, _crashBox, _elfBox, _decodeOut, _flashLog, _partBox, _otaIp, _otaPort, _otaBin, _elfPath, _aiInput, _aiOut;
        MicroCode.Editor.CodeEditorView _sketch;
        readonly StringBuilder _lineBuf = new StringBuilder();
        readonly Dictionary<string, List<double>> _series = new Dictionary<string, List<double>>();
        PlotCanvas _plot;
        string _elfReport;

        EmbeddedTools.Board Board { get { return EmbeddedTools.FindBoard(_boardId); } }

        public EmbeddedStudioView() : this(AppState.Shared) { }
        public EmbeddedStudioView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Children.Add(_header);
            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(200) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 360 });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            split.Children.Add(_sidebar);
            Grid.SetColumn(_body, 1); split.Children.Add(_body);
            Grid.SetColumn(_ai, 2); split.Children.Add(_ai);
            Grid.SetRow(split, 1); Children.Add(split);
            _monitorOut = StudioUi.MultiLineEditor("", true, true);
            _plot = new PlotCanvas(_series);
            _svc.DataReceived += delegate(string chunk)
            {
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    _monitorOut.AppendText(chunk); _monitorOut.ScrollToEnd();
                    FeedPlotter(chunk);
                }));
            };
            Unloaded += delegate { _svc.Dispose(); };
            Render();
        }

        void Render()
        {
            BuildHeader();
            RenderSidebar();
            RenderTool();
            RenderAI();
        }

        void BuildHeader()
        {
            var t = Theme.Current;
            var boardBtn = V.Button(V.Box(V.H(5, Sym.Icon("cpu.fill", 11, t.Accent), V.T(Board.Name, 11.5, FontWeights.SemiBold, t.Primary), Sym.Icon("chevron.down", 9, t.Secondary)), V.P(9, 4), t.ControlBackground, 5, t.Separator, 1), null);
            boardBtn.MenuItems = () => EmbeddedTools.Boards.Select(b => new MenuItemSpec { Title = b.Name, Checked = b.Id == _boardId, Action = () => { _boardId = b.Id; Defaults.Set("embeddedBoard", b.Id); Render(); } }).ToList();
            var portBtn = V.Button(V.Box(V.H(5, Sym.Icon("cable.connector", 11, _svc.IsConnected ? t.SysGreen : t.Secondary), V.T(string.IsNullOrEmpty(_selectedPort) ? "No COM Ports" : _selectedPort, 11.5, FontWeights.Medium, t.Primary), Sym.Icon("chevron.down", 9, t.Secondary)), V.P(9, 4), t.ControlBackground, 5, t.Separator, 1), null);
            portBtn.MenuItems = () =>
            {
                var ps = EmbeddedHardwareService.ListSerialPorts();
                if (ps.Length == 0) return new List<MenuItemSpec> { new MenuItemSpec { Title = "No COM ports detected", Disabled = true } };
                return ps.Select(p => new MenuItemSpec { Title = p, Checked = p == _selectedPort, Action = () => { _selectedPort = p; BuildHeader(); } }).ToList();
            };
            if (string.IsNullOrEmpty(_selectedPort)) { var ps = EmbeddedHardwareService.ListSerialPorts(); if (ps.Length > 0) _selectedPort = ps[0]; }
            var aiBtn = StudioUi.PillButton("AI", "cpu", _showAI, () => { _showAI = !_showAI; RenderAI(); BuildHeader(); });
            _header.Child = StudioUi.Header("cpu.fill", "Embed & IoT Studio", "Sketch IDE, serial telemetry, ELF / partition inspectors, flashing and crash decoding",
                boardBtn, portBtn, aiBtn);
        }

        void RenderSidebar()
        {
            var t = Theme.Current;
            var col = V.VLead(2);
            col.Align = Cross.Stretch;
            string section = null;
            int sec = 0;
            for (int i = 0; i < Tools.Length; i++)
            {
                if (Tools[i][2] != section)
                {
                    section = Tools[i][2]; sec++;
                    col.Children.Add(V.Box(V.H(6, V.Mono("0" + sec, 9.5, FontWeights.Bold, t.Tertiary), V.T(section, 9.5, FontWeights.Bold, t.Secondary)), V.P(8, i == 0 ? 4 : 12, 8, 4), null, 0));
                }
                int idx = i;
                bool on = i == _tool;
                var row = V.Button(V.Box(V.H(8, Sym.Icon(Tools[i][1], 11, on ? t.Accent : t.Secondary), V.T(Tools[i][0], 12, on ? FontWeights.SemiBold : FontWeights.Normal, on ? t.Primary : t.Secondary)), V.P(10, 6), on ? t.P(0.09) : Brushes.Transparent, 6), () => { _tool = idx; RenderSidebar(); RenderTool(); });
                col.Children.Add(V.Self(row, Cross.Stretch));
            }
            _sidebar.Child = new Border { Child = StudioUi.Scroller(V.Box(col, V.P(8), null, 0)), Background = t.PanelBackground, BorderBrush = t.Separator, BorderThickness = new Thickness(0, 0, 1, 0) };
        }

        void RenderTool()
        {
            switch (_tool)
            {
                case 0: _body.Child = SketchTool(); break;
                case 1: _body.Child = TerminalTool(); break;
                case 2: _body.Child = PlotterTool(); break;
                case 3: _body.Child = PinoutTool(); break;
                case 4: _body.Child = ElfTool(); break;
                case 5: _body.Child = PartitionsTool(); break;
                case 6: _body.Child = FlasherTool(); break;
                case 7: _body.Child = DecoderTool(); break;
                case 8: _body.Child = OtaTool(); break;
                default: _body.Child = BleTool(); break;
            }
        }

        static UIElement Title(string title, string sub)
        {
            var t = Theme.Current;
            return V.VLead(2, V.T(title, 13, FontWeights.SemiBold, t.Primary), sub == null ? null : V.T(sub, 10.5, FontWeights.Normal, t.Secondary));
        }

        static void Detach(FrameworkElement fe)
        {
            if (fe == null) return;
            var p = fe.Parent;
            if (p is Panel) ((Panel)p).Children.Remove(fe);
            else if (p is Decorator) ((Decorator)p).Child = null;
        }

        // ── 01 Sketch IDE ──
        UIElement SketchTool()
        {
            var t = Theme.Current;
            if (_sketch == null)
            {
                _sketch = new MicroCode.Editor.CodeEditorView(Defaults.Str("embeddedSketch_" + _boardId, EmbeddedTools.SketchTemplate(Board)), "cpp", 13);
                _sketch.TextEdited += text => Defaults.Set("embeddedSketch_" + _boardId, text);
            }
            Detach(_sketch);
            var bar = V.H(6, Title("Embedded Sketch & IDE", _sketchPath ?? "Unsaved sketch · " + Board.Fqbn), V.Sp(),
                StudioUi.PillButton("Open", "folder", false, () =>
                {
                    var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Sketches (*.ino;*.cpp;*.c;*.h;*.py)|*.ino;*.cpp;*.c;*.h;*.py|All files|*.*" };
                    if (dlg.ShowDialog() == true) { _sketchPath = dlg.FileName; _sketch.Box.Text = File.ReadAllText(dlg.FileName); RenderTool(); }
                }),
                StudioUi.PillButton("Save", "square.and.arrow.down", false, () => SaveSketch()),
                StudioUi.PillButton("Compile", "hammer.fill", false, () => { if (SaveSketch()) RunTool("compile"); }),
                StudioUi.PillButton("Upload", "bolt.fill", true, () => { if (SaveSketch()) RunTool("flash"); }));
            var g = new Grid();
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(150) });
            g.Children.Add(V.Box(bar, V.P(12, 8), t.PanelBackground, 0));
            Grid.SetRow(_sketch, 1); g.Children.Add(_sketch);
            Detach(_monitorOut);
            Grid.SetRow(_monitorOut, 2); g.Children.Add(_monitorOut);
            return g;
        }

        /// <summary>arduino-cli compiles a sketch folder named like its .ino; an unsaved sketch goes to Documents\MicroCode Sketches.</summary>
        bool SaveSketch()
        {
            try
            {
                if (_sketchPath == null)
                {
                    string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "MicroCode Sketches", "sketch_" + _boardId);
                    Directory.CreateDirectory(dir);
                    _sketchPath = Path.Combine(dir, "sketch_" + _boardId + ".ino");
                }
                File.WriteAllText(_sketchPath, _sketch.Box.Text);
                return true;
            }
            catch (IOException ex) { _monitorOut.AppendText("[Save failed] " + ex.Message + "\n"); return false; }
            catch (UnauthorizedAccessException ex) { _monitorOut.AppendText("[Save failed] " + ex.Message + "\n"); return false; }
        }

        void RunTool(string action)
        {
            string tool = _toolchain, port = _selectedPort, target = Board.Fqbn;
            string wd = _sketchPath != null ? Path.GetDirectoryName(_sketchPath) : (_app.WorkspaceFolder ?? Environment.CurrentDirectory);
            var log = _tool == 6 && _flashLog != null ? _flashLog : _monitorOut;
            log.AppendText("\n[" + tool + " " + action + " · " + target + "]\n");
            if (action == "flash" && _svc.IsConnected) { _svc.Disconnect(); log.AppendText("[Serial port released for upload]\n"); BuildHeader(); }
            Task.Run(delegate
            {
                var r = EmbeddedHardwareService.RunToolchain(tool, action, port, target, wd, delegate(string line)
                {
                    Dispatcher.BeginInvoke(new Action(delegate { log.AppendText(line + "\n"); log.ScrollToEnd(); }));
                });
                Dispatcher.BeginInvoke(new Action(delegate { log.AppendText((r.ExitCode == -1 && r.StdErr.Length > 0 ? r.StdErr + "\n" : "") + "[Done exit=" + r.ExitCode + " in " + r.ElapsedMs + "ms]\n"); log.ScrollToEnd(); }));
            });
        }

        // ── 02 Serial Terminal ──
        UIElement TerminalTool()
        {
            var t = Theme.Current;
            var baudBtn = V.Button(V.Box(V.H(5, V.T(_baud + " baud", 11.5, FontWeights.Medium, t.Primary), Sym.Icon("chevron.down", 9, t.Secondary)), V.P(9, 4), t.ControlBackground, 5, t.Separator, 1), null);
            baudBtn.MenuItems = () => EmbeddedHardwareService.SupportedBaudRates.Select(b => new MenuItemSpec { Title = b + " baud", Checked = b == _baud, Action = () => { _baud = b; RenderTool(); } }).ToList();
            string prevTx = _txBox != null ? _txBox.Text : "";
            var txInput = StudioUi.InputBox("TX serial command...", prevTx, 220, out _txBox);
            Action send = () =>
            {
                if (_svc.SendLine(_txBox.Text)) { _monitorOut.AppendText("> " + _txBox.Text + "\n"); _txBox.Text = ""; }
                else _monitorOut.AppendText("[Not connected]\n");
            };
            _txBox.KeyDown += (s, e) => { if (e.Key == Key.Enter) { send(); e.Handled = true; } };
            var top = V.H(6, Title("Serial Terminal & Raw Hex", _svc.IsConnected ? "Connected · " + _selectedPort + " @ " + _baud : "Not connected"), V.Sp(), baudBtn,
                StudioUi.PillButton(_svc.IsConnected ? "Disconnect" : "Connect", _svc.IsConnected ? "stop.fill" : "play.fill", true, ToggleSerial),
                StudioUi.PillButton("Hex", "number", false, () =>
                {
                    var bytes = Encoding.UTF8.GetBytes(_monitorOut.Text.Length > 4096 ? _monitorOut.Text.Substring(_monitorOut.Text.Length - 4096) : _monitorOut.Text);
                    var sb = new StringBuilder();
                    for (int i = 0; i < bytes.Length; i += 16)
                    {
                        sb.Append(i.ToString("X6")).Append("  ");
                        for (int j = i; j < Math.Min(i + 16, bytes.Length); j++) sb.Append(bytes[j].ToString("X2")).Append(' ');
                        sb.Append('\n');
                    }
                    MessageBox.Show(Window.GetWindow(this), sb.Length > 0 ? sb.ToString() : "(no data)", "Raw Hex (last 4 KB)");
                }),
                StudioUi.PillButton("Clear", "trash", false, () => _monitorOut.Text = ""));
            var g = new Grid { Margin = V.P(12) };
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.Children.Add(top);
            Detach(_monitorOut);
            _monitorOut.Margin = V.P(0, 8, 0, 8);
            Grid.SetRow(_monitorOut, 1); g.Children.Add(_monitorOut);
            var tx = V.H(6, V.Flex(txInput), StudioUi.PillButton("Send", "paperplane.fill", true, send));
            Grid.SetRow(tx, 2); g.Children.Add(tx);
            return g;
        }

        void ToggleSerial()
        {
            if (_svc.IsConnected) { _svc.Disconnect(); _monitorOut.AppendText("\n[Disconnected]\n"); }
            else
            {
                string err = _svc.Connect(_selectedPort, _baud);
                _monitorOut.AppendText(err != null ? "\n[Serial Error] " + err + "\n" : "\n[Connected " + _selectedPort + " @ " + _baud + "]\n");
            }
            BuildHeader(); RenderTool();
        }

        // ── 03 Sensor Plotter ──
        void FeedPlotter(string chunk)
        {
            _lineBuf.Append(chunk);
            string all = _lineBuf.ToString();
            int nl = all.LastIndexOf('\n');
            if (nl < 0) return;
            _lineBuf.Clear(); _lineBuf.Append(all.Substring(nl + 1));
            foreach (var line in all.Substring(0, nl).Split('\n'))
                foreach (var kv in EmbeddedTools.ParsePlotLine(line))
                {
                    List<double> s;
                    if (!_series.TryGetValue(kv.Key, out s)) { if (_series.Count >= 8) continue; s = new List<double>(); _series[kv.Key] = s; }
                    s.Add(kv.Value);
                    if (s.Count > 600) s.RemoveAt(0);
                }
            if (_tool == 2) _plot.InvalidateVisual();
        }

        UIElement PlotterTool()
        {
            var t = Theme.Current;
            var top = V.H(6, Title("High-Speed Sensor Plotter", "Plots numbers from serial lines: \"temp:23.5,hum:40\", \"a=1 b=2\" or \"1.0 2.0\""), V.Sp(),
                StudioUi.PillButton(_svc.IsConnected ? "Disconnect" : "Connect", _svc.IsConnected ? "stop.fill" : "play.fill", true, ToggleSerial),
                StudioUi.PillButton("Clear", "trash", false, () => { _series.Clear(); _plot.InvalidateVisual(); }));
            var g = new Grid { Margin = V.P(12) };
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.Children.Add(top);
            Detach(_plot);
            var frame = new Border { Child = _plot, Margin = V.P(0, 10, 0, 0), CornerRadius = new CornerRadius(8), BorderBrush = t.Separator, BorderThickness = new Thickness(1), Background = t.P(0.02) };
            Grid.SetRow(frame, 1); g.Children.Add(frame);
            return g;
        }

        // ── 04 Pinout ──
        UIElement PinoutTool()
        {
            var t = Theme.Current;
            var b = Board;
            var col = V.VLead(4, Title("Interactive GPIO Pinout", b.Name + " · " + b.Chip.ToUpperInvariant() + " · Flash " + EmbeddedTools.FormatBytes(b.FlashBytes) + " · SRAM " + EmbeddedTools.FormatBytes(b.SramBytes)), new Border { Height = 8 });
            col.Align = Cross.Stretch;
            for (int i = 0; i < b.Pins.Length; i++)
            {
                var pin = V.Mono(b.Pins[i][0], 12, FontWeights.SemiBold, t.Accent); pin.Width = 150;
                bool warn = b.Pins[i][1].Contains("do not use") || b.Pins[i][1].Contains("Strap");
                col.Children.Add(V.Self(V.Box(V.H(10, pin, V.Flex(V.Wrap(V.T(b.Pins[i][1], 11.5, FontWeights.Normal, warn ? t.SysOrange : t.Primary), TextAlignment.Left))), V.P(10, 6), i % 2 == 0 ? t.P(0.03) : Brushes.Transparent, 5), Cross.Stretch));
            }
            col.Children.Add(V.Box(V.T("Orange rows are strapping or reserved pins — check them before wiring.", 10.5, FontWeights.Normal, t.Secondary), V.P(0, 10, 0, 0), null, 0));
            return StudioUi.Scroller(V.Box(col, V.P(14), null, 0));
        }

        // ── 05 ELF Memory ──
        UIElement ElfTool()
        {
            var t = Theme.Current;
            var input = StudioUi.InputBox("Path to the compiled .elf", _elfPath != null ? _elfPath.Text : "", 260, out _elfPath);
            var report = new Border();
            var col = V.VLead(10,
                V.Self(V.H(6, Title("ELF Memory & Symbol Map", "size -A and nm --size-sort for " + Board.Name), V.Sp()), Cross.Stretch),
                V.Self(V.H(6, V.Flex(input), StudioUi.PillButton("Browse…", "folder", false, () =>
                {
                    var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "ELF (*.elf)|*.elf|All files|*.*" };
                    if (dlg.ShowDialog() == true) _elfPath.Text = dlg.FileName;
                }), StudioUi.PillButton("Profile ELF", "memorychip", true, () => ProfileElf(report))), Cross.Stretch),
                V.Self(report, Cross.Stretch));
            col.Align = Cross.Stretch;
            if (_elfReport != null) report.Child = V.Wrap(V.Mono(_elfReport, 11, FontWeights.Normal, t.P(0.9)), TextAlignment.Left);
            else report.Child = V.T("NO COMPILED .ELF ARTIFACT LOADED — compile the sketch, then pick its .elf (arduino-cli: build folder, PlatformIO: .pio\\build).", 11, FontWeights.Normal, t.Secondary);
            return StudioUi.Scroller(V.Box(col, V.P(14), null, 0));
        }

        void ProfileElf(Border target)
        {
            var t = Theme.Current;
            string elf = _elfPath.Text.Trim();
            if (!File.Exists(elf)) { target.Child = V.T("File not found: " + elf, 11, FontWeights.Normal, t.SysOrange); return; }
            var b = Board;
            target.Child = V.T("Profiling…", 11, FontWeights.Normal, t.Secondary);
            Task.Run(() =>
            {
                string size = EmbeddedTools.FindTool(b.Chip, "size"), nm = EmbeddedTools.FindTool(b.Chip, "nm");
                if (size == null) return "No binutils 'size' found on PATH (install the board's toolchain, e.g. xtensa-esp32-elf or arm-none-eabi).";
                var secs = EmbeddedTools.ParseSizeA(StudioProcess.Run(size, "-A " + StudioProcess.QuoteArg(elf), null, 20000, null).StdOut);
                var sb = new StringBuilder();
                long flash = secs.Where(s => s.Region == "Flash").Sum(s => s.Size), sram = secs.Where(s => s.Region == "SRAM").Sum(s => s.Size), iram = secs.Where(s => s.Region == "IRAM").Sum(s => s.Size);
                sb.AppendLine("FLASH  " + EmbeddedTools.FormatBytes(flash) + " / " + EmbeddedTools.FormatBytes(b.FlashBytes) + "  (" + (b.FlashBytes > 0 ? (100.0 * flash / b.FlashBytes).ToString("0.0", CultureInfo.InvariantCulture) : "?") + "%)");
                sb.AppendLine("SRAM   " + EmbeddedTools.FormatBytes(sram) + " / " + EmbeddedTools.FormatBytes(b.SramBytes) + "  (" + (b.SramBytes > 0 ? (100.0 * sram / b.SramBytes).ToString("0.0", CultureInfo.InvariantCulture) : "?") + "%)");
                if (iram > 0) sb.AppendLine("IRAM   " + iram + " exact bytes (ISR / fast exec)");
                sb.AppendLine().AppendLine("ELF LINKER SECTIONS (" + secs.Count + ")");
                foreach (var s in secs) sb.AppendLine("  " + s.Name.PadRight(24) + s.Size.ToString().PadLeft(10) + " B   " + s.Region);
                if (nm != null)
                {
                    var syms = EmbeddedTools.ParseNm(StudioProcess.Run(nm, "--size-sort -S -C " + StudioProcess.QuoteArg(elf), null, 30000, null).StdOut);
                    sb.AppendLine().AppendLine("TOP SYMBOL MEMORY CONSUMERS");
                    foreach (var s in syms.Take(40)) sb.AppendLine("  " + s.Size.ToString().PadLeft(8) + " B  " + s.Type + "  " + s.Name);
                }
                return sb.ToString();
            }).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() => { _elfReport = tk.IsFaulted ? tk.Exception.GetBaseException().Message : tk.Result; target.Child = V.Wrap(V.Mono(_elfReport, 11, FontWeights.Normal, t.P(0.9)), TextAlignment.Left); })));
        }

        // ── 06 Partitions ──
        UIElement PartitionsTool()
        {
            var t = Theme.Current;
            if (_partBox == null)
            {
                _partBox = StudioUi.MultiLineEditor("# Name,   Type, SubType, Offset,  Size\nnvs,      data, nvs,     0x9000,  0x5000\notadata,  data, ota,     0xe000,  0x2000\napp0,     app,  ota_0,   0x10000, 0x140000\napp1,     app,  ota_1,   0x150000,0x140000\nspiffs,   data, spiffs,  0x290000,0x160000\n", false, true);
                _partBox.Height = 150;
            }
            Detach(_partBox);
            var table = new Border();
            Action render = () =>
            {
                var parts = EmbeddedTools.ParsePartitionsCsv(_partBox.Text);
                var col = V.VLead(4);
                col.Align = Cross.Stretch;
                long flash = Board.FlashBytes, end = 0;
                foreach (var p in parts)
                {
                    end = Math.Max(end, p.Offset + p.Size);
                    var bar = new Border { Height = 6, CornerRadius = new CornerRadius(3), Background = p.Type == "app" ? t.Accent : t.SysPurple, HorizontalAlignment = HorizontalAlignment.Left, Width = Math.Max(4, 260.0 * p.Size / Math.Max(1, flash)) };
                    col.Children.Add(V.Self(V.H(10, V.Mono(p.Name, 11.5, FontWeights.SemiBold, t.Primary), V.Mono(p.Type + "/" + p.SubType, 10.5, FontWeights.Normal, t.Secondary), V.Sp(),
                        V.Mono("0x" + p.Offset.ToString("X"), 10.5, FontWeights.Normal, t.Secondary), V.Mono(EmbeddedTools.FormatBytes(p.Size), 10.5, FontWeights.Medium, t.Primary), bar), Cross.Stretch));
                }
                col.Children.Add(V.T(end > flash ? "Table ends at 0x" + end.ToString("X") + " — beyond the " + EmbeddedTools.FormatBytes(flash) + " flash of " + Board.Name + "." : "Uses " + EmbeddedTools.FormatBytes(end) + " of " + EmbeddedTools.FormatBytes(flash) + " flash.", 11, FontWeights.Medium, end > flash ? t.SysRed : t.SysGreen));
                table.Child = col;
            };
            _partBox.TextChanged += delegate { render(); };
            render();
            var col2 = V.VLead(10, V.Self(V.H(6, Title("Flash Memory & Partitions", "ESP-IDF partitions.csv (blank offsets are computed)"), V.Sp(), StudioUi.PillButton("Open CSV…", "folder", false, () =>
            {
                var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Partition table (*.csv)|*.csv" };
                if (dlg.ShowDialog() == true) _partBox.Text = File.ReadAllText(dlg.FileName);
            })), Cross.Stretch), V.Self(_partBox, Cross.Stretch), V.Self(table, Cross.Stretch));
            col2.Align = Cross.Stretch;
            return StudioUi.Scroller(V.Box(col2, V.P(14), null, 0));
        }

        // ── 07 Flasher ──
        UIElement FlasherTool()
        {
            var t = Theme.Current;
            if (_flashLog == null) _flashLog = StudioUi.MultiLineEditor("", true, true);
            Detach(_flashLog);
            var toolBtn = V.Button(V.Box(V.H(5, V.T(_toolchain, 11.5, FontWeights.Medium, t.Primary), Sym.Icon("chevron.down", 9, t.Secondary)), V.P(9, 4), t.ControlBackground, 5, t.Separator, 1), null);
            toolBtn.MenuItems = () => new[] { "arduino-cli", "pio", "esptool", "idf.py", "avrdude" }.Select(tl => new MenuItemSpec { Title = tl, Checked = tl == _toolchain, Action = () => { _toolchain = tl; RenderTool(); } }).ToList();
            var top = V.H(6, Title("Hardware Flasher (Smart Arbiter)", Board.Fqbn + " on " + (string.IsNullOrEmpty(_selectedPort) ? "no port" : _selectedPort) + " — the serial monitor is released during upload"), V.Sp(), toolBtn,
                StudioUi.PillButton("Compile", "hammer.fill", false, () => RunTool("compile")),
                StudioUi.PillButton("Flash", "bolt.fill", true, () => RunTool("flash")),
                StudioUi.PillButton("Erase", "trash", false, () => { if (MessageBox.Show(Window.GetWindow(this), "Erase the whole flash of the board on " + _selectedPort + "?", "Flasher", MessageBoxButton.YesNo, MessageBoxImage.Warning) == MessageBoxResult.Yes) RunTool("erase"); }));
            var g = new Grid { Margin = V.P(12) };
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.Children.Add(top);
            _flashLog.Margin = V.P(0, 8, 0, 0);
            Grid.SetRow(_flashLog, 1); g.Children.Add(_flashLog);
            return g;
        }

        // ── 08 Crash Decoder ──
        UIElement DecoderTool()
        {
            if (_crashBox == null)
            {
                _crashBox = StudioUi.MultiLineEditor("Guru Meditation Error: Core  1 panic'ed (LoadProhibited). Exception was unhandled.\nEXCVADDR: 0x00000000\nBacktrace: 0x400d12a4:0x3ffb1f10 0x400d1580:0x3ffb1f40", false, true);
                _crashBox.Height = 140;
            }
            if (_decodeOut == null) _decodeOut = StudioUi.MultiLineEditor("", true, true);
            Detach(_crashBox); Detach(_decodeOut);
            var elfInput = StudioUi.InputBox("Optional .elf path for addr2line symbol resolution", _elfBox != null ? _elfBox.Text : "", 300, out _elfBox);
            var col = V.VLead(8,
                Title("Crash & Panic Decoder", "ESP32 Guru Meditation, ARM HardFault — paste the serial log"),
                V.H(8, V.Flex(elfInput), StudioUi.PillButton("Decode Backtrace", "ladybug", true, delegate
                {
                    var d = EmbeddedHardwareService.DecodeBacktrace(_crashBox.Text, _elfBox.Text);
                    var sb = new StringBuilder();
                    sb.AppendLine(d.Summary);
                    if (!string.IsNullOrEmpty(d.FaultAddress)) sb.AppendLine("Fault Address: " + d.FaultAddress);
                    for (int i = 0; i < d.Frames.Count; i++)
                    {
                        var f = d.Frames[i];
                        sb.AppendLine("  #" + i + "  PC=" + f.PcHex + (string.IsNullOrEmpty(f.SpHex) ? "" : ("  SP=" + f.SpHex)) + (string.IsNullOrEmpty(f.FileLine) ? "" : ("  -> " + f.FileLine)));
                    }
                    _decodeOut.Text = sb.ToString();
                })),
                _crashBox,
                _decodeOut);
            col.Margin = V.P(12);
            return StudioUi.Scroller(col);
        }

        // ── 09 Wireless OTA ──
        UIElement OtaTool()
        {
            var t = Theme.Current;
            var ip = StudioUi.InputBox("Device IP (e.g. 192.168.1.42)", _otaIp != null ? _otaIp.Text : "", 160, out _otaIp);
            var port = StudioUi.InputBox("Port", _otaPort != null ? _otaPort.Text : "3232", 60, out _otaPort);
            var bin = StudioUi.InputBox("Firmware .bin", _otaBin != null ? _otaBin.Text : "", 260, out _otaBin);
            if (_flashLog == null) _flashLog = StudioUi.MultiLineEditor("", true, true);
            Detach(_flashLog);
            _flashLog.Height = 220;
            var col = V.VLead(10,
                Title("Wireless OTA & IoT Discovery", "ArduinoOTA / ESPOTA upload over Wi-Fi (espota.py from the ESP32 core). mDNS discovery is not available in the Windows build — enter the device IP."),
                V.Self(V.H(6, V.Flex(ip), port), Cross.Stretch),
                V.Self(V.H(6, V.Flex(bin), StudioUi.PillButton("Browse…", "folder", false, () =>
                {
                    var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Firmware (*.bin)|*.bin" };
                    if (dlg.ShowDialog() == true) _otaBin.Text = dlg.FileName;
                }), StudioUi.PillButton("Upload OTA", "antenna.radiowaves.left.and.right", true, UploadOta)), Cross.Stretch),
                V.Self(_flashLog, Cross.Stretch));
            col.Align = Cross.Stretch;
            return StudioUi.Scroller(V.Box(col, V.P(14), null, 0));
        }

        void UploadOta()
        {
            string ip = _otaIp.Text.Trim(), bin = _otaBin.Text.Trim(), port = _otaPort.Text.Trim();
            if (ip.Length == 0 || !File.Exists(bin)) { _flashLog.AppendText("Enter the device IP and pick a firmware .bin.\n"); return; }
            string espota = StudioProcess.FindExecutable("espota.exe", "espota");
            string exe, args = "-i " + StudioProcess.QuoteArg(ip) + " -p " + (port.Length > 0 ? port : "3232") + " -f " + StudioProcess.QuoteArg(bin) + " -d -r";
            if (espota != null) exe = espota;
            else
            {
                string py = StudioProcess.FindExecutable("python", "py");
                string script = null;
                string arduino15 = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Arduino15", "packages", "esp32", "hardware", "esp32");
                if (Directory.Exists(arduino15)) script = Directory.GetFiles(arduino15, "espota.py", SearchOption.AllDirectories).OrderByDescending(x => x).FirstOrDefault();
                if (py == null || script == null) { _flashLog.AppendText("espota.py not found (install the ESP32 Arduino core) or Python is missing.\n"); return; }
                exe = py; args = StudioProcess.QuoteArg(script) + " " + args;
            }
            _flashLog.AppendText("[OTA → " + ip + "]\n");
            Task.Run(() => StudioProcess.Run(exe, args, null, 180000, line => Dispatcher.BeginInvoke(new Action(() => { _flashLog.AppendText(line + "\n"); _flashLog.ScrollToEnd(); }))))
                .ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() => _flashLog.AppendText("[Done exit=" + tk.Result.ExitCode + "]\n"))));
        }

        // ── 10 BLE & NUS ──
        UIElement BleTool()
        {
            var t = Theme.Current;
            return V.Box(V.VLead(10, Title("BLE GATT & Wireless NUS", null),
                V.Wrap(V.T("The macOS build scans BLE peripherals with CoreBluetooth and bridges Nordic UART (NUS) into the serial terminal and plotter. The Windows build has no Bluetooth LE access yet (it needs the WinRT Windows.Devices.Bluetooth APIs). Use a USB serial connection or Wireless OTA meanwhile.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left)), V.P(16), null, 0);
        }

        // ── AI panel ──
        void RenderAI()
        {
            var t = Theme.Current;
            if (!_showAI) { _ai.Child = null; return; }
            if (_aiOut == null) { _aiOut = StudioUi.MultiLineEditor("Ask about your sketch, wiring, a compile error or a crash log. The current sketch, board and the last serial output are sent along.", true, false); }
            string prev = _aiInput != null ? _aiInput.Text : "";
            Detach(_aiOut);
            var input = StudioUi.InputBox("Ask the Embedded AI…", prev, 0, out _aiInput);
            _aiInput.KeyDown += (s, e) => { if (e.Key == Key.Enter) { AskAI(_aiInput.Text); e.Handled = true; } };
            var quick = new WrapPanel();
            foreach (var q in new[] { "Explain this sketch", "Fix the compile error", "Decode the last crash", "Suggest pin wiring" })
            {
                string prompt = q;
                var b = StudioUi.PillButton(q, null, false, () => AskAI(prompt));
                b.Margin = new Thickness(0, 0, 4, 4);
                quick.Children.Add(b);
            }
            var g = new Grid { Width = 320, Background = t.PanelBackground };
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            g.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            g.Children.Add(V.Box(V.H(6, Sym.Icon("cpu", 12, t.Accent), V.T("Embedded AI", 12, FontWeights.SemiBold, t.Primary), V.Sp(), _aiBusy ? V.T("Thinking…", 10.5, FontWeights.Normal, t.Secondary) : null), V.P(12, 8), null, 0));
            var qb = V.Box(quick, V.P(10, 0, 10, 6), null, 0); Grid.SetRow(qb, 1); g.Children.Add(qb);
            _aiOut.Margin = V.P(10, 0, 10, 6);
            Grid.SetRow(_aiOut, 2); g.Children.Add(_aiOut);
            var ib = V.Box(V.H(6, V.Flex(input), StudioUi.PillButton("Ask", "paperplane.fill", true, () => AskAI(_aiInput.Text))), V.P(10, 6, 10, 10), null, 0);
            Grid.SetRow(ib, 3); g.Children.Add(ib);
            _ai.Child = new Border { Child = g, BorderBrush = t.Separator, BorderThickness = new Thickness(1, 0, 0, 0) };
        }

        void AskAI(string question)
        {
            if (_aiBusy || string.IsNullOrWhiteSpace(question)) return;
            string sketch = _sketch != null ? _sketch.Box.Text : Defaults.Str("embeddedSketch_" + _boardId, EmbeddedTools.SketchTemplate(Board));
            string serial = _monitorOut.Text.Length > 3000 ? _monitorOut.Text.Substring(_monitorOut.Text.Length - 3000) : _monitorOut.Text;
            string crash = _crashBox != null ? _crashBox.Text : "";
            string prompt = question.Trim() + "\n\nBoard: " + Board.Name + " (" + Board.Fqbn + ")\n\nSketch:\n```cpp\n" + sketch + "\n```\n" +
                (serial.Trim().Length > 0 ? "\nLast serial / build output:\n```\n" + serial + "\n```\n" : "") + (crash.Trim().Length > 0 && question.Contains("crash") ? "\nCrash log:\n```\n" + crash + "\n```\n" : "");
            const string system = "You are the MicroCode Embedded & IoT assistant. Answer for the given board and toolchain; cite pin numbers and register names exactly, mark assumptions, and keep code changes minimal and complete.";
            _aiBusy = true; _aiOut.Text = "…"; RenderAI();
            _aiInput.Text = "";
            Task.Run(() => AgentRunner.Run(new List<ChatMessage> { new ChatMessage { Role = "user", Content = prompt } }, system, false, true, null, new AgentCallbacks(), CancellationToken.None).GetAwaiter().GetResult())
                .ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
                {
                    _aiBusy = false;
                    _aiOut.Text = tk.IsFaulted ? "AI request failed: " + tk.Exception.GetBaseException().Message + "\nConfigure a provider in Settings ▸ AI & Agent." : (tk.Result.Text ?? "").Trim();
                    RenderAI();
                })));
        }
    }

    /// <summary>Line chart of the plotter series (last 600 samples each, auto-scaled).</summary>
    public class PlotCanvas : FrameworkElement
    {
        readonly Dictionary<string, List<double>> _series;
        static readonly Color[] Palette = { Color.FromRgb(10, 132, 255), Color.FromRgb(50, 215, 75), Color.FromRgb(255, 159, 10), Color.FromRgb(191, 90, 242), Color.FromRgb(255, 69, 58), Color.FromRgb(100, 210, 255), Color.FromRgb(255, 214, 10), Color.FromRgb(255, 55, 95) };
        public PlotCanvas(Dictionary<string, List<double>> series) { _series = series; ClipToBounds = true; }

        protected override void OnRender(DrawingContext dc)
        {
            var t = Theme.Current;
            double w = ActualWidth, h = ActualHeight;
            dc.DrawRectangle(Brushes.Transparent, null, new Rect(0, 0, w, h));
            var all = _series.Values.SelectMany(v => v).ToList();
            if (all.Count == 0 || w < 20 || h < 20)
            {
#pragma warning disable 618
                var ft = new FormattedText("Waiting for numeric serial data…", CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface("Segoe UI"), 12, t.Secondary);
#pragma warning restore 618
                dc.DrawText(ft, new Point((w - ft.Width) / 2, (h - ft.Height) / 2));
                return;
            }
            double min = all.Min(), max = all.Max();
            if (Math.Abs(max - min) < 1e-9) { max += 1; min -= 1; }
            var grid = new Pen(t.P(0.08), 1);
            for (int i = 0; i <= 4; i++) dc.DrawLine(grid, new Point(0, h * i / 4), new Point(w, h * i / 4));
            int ci = 0;
            double legendX = 8;
            foreach (var kv in _series)
            {
                var c = Palette[ci++ % Palette.Length];
                var pts = kv.Value;
                if (pts.Count > 1)
                {
                    var geo = new StreamGeometry();
                    using (var g = geo.Open())
                    {
                        Func<int, Point> P = i => new Point(w * i / Math.Max(1, pts.Count - 1), h - 6 - (h - 12) * (pts[i] - min) / (max - min));
                        g.BeginFigure(P(0), false, false);
                        for (int i = 1; i < pts.Count; i++) g.LineTo(P(i), true, false);
                    }
                    geo.Freeze();
                    dc.DrawGeometry(null, new Pen(new SolidColorBrush(c), 1.6), geo);
                }
#pragma warning disable 618
                var label = new FormattedText(kv.Key + " " + (pts.Count > 0 ? pts[pts.Count - 1].ToString("0.###", CultureInfo.InvariantCulture) : ""), CultureInfo.InvariantCulture, FlowDirection.LeftToRight, new Typeface("Consolas"), 11, new SolidColorBrush(c));
#pragma warning restore 618
                dc.DrawText(label, new Point(legendX, 6));
                legendX += label.Width + 14;
            }
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 5. EXTENSION STUDIO (Open VSX Marketplace + Local VSIX Unpacker & Manager)
    // ═════════════════════════════════════════════════════════════════════════════

    public class VsxExtension
    {
        public string Name = "";
        public string Namespace = "";
        public string DisplayName = "";
        public string Version = "";
        public string Description = "";
        public string DownloadUrl = "";
        public string IconUrl = "";
        public long DownloadCount;
        public bool Enabled = true;
        public string InstallPath = "";
        public string Id
        {
            get { return string.IsNullOrEmpty(Namespace) ? Name : (Namespace + "." + Name); }
        }
    }

    public static class OpenVsxService
    {
        public static string ExtensionsDir
        {
            get { return Path.Combine(Defaults.Dir, "Extensions"); }
        }

        public static List<VsxExtension> ParseSearchJson(string json)
        {
            var list = new List<VsxExtension>();
            var root = DJ.Obj(json);
            var exts = DJ.Arr(root, "extensions");
            if (exts == null) return list;
            for (int i = 0; i < exts.Count; i++)
            {
                var o = exts[i] as Dictionary<string, object>;
                if (o == null) continue;
                var files = DJ.Child(o, "files");
                double? dlCount = DJ.Num(o, "downloadCount");
                string ns = DJ.Str(o, "namespace") ?? "";
                string name = DJ.Str(o, "name") ?? "";
                list.Add(new VsxExtension
                {
                    Namespace = ns,
                    Name = name,
                    DisplayName = DJ.Str(o, "displayName") ?? name,
                    Version = DJ.Str(o, "version") ?? "",
                    Description = DJ.Str(o, "description") ?? "",
                    DownloadCount = dlCount.HasValue ? (long)dlCount.Value : 0,
                    DownloadUrl = DJ.Str(files, "download") ?? "",
                    IconUrl = DJ.Str(files, "icon") ?? ""
                });
            }
            return list;
        }

        public static async Task<List<VsxExtension>> SearchAsync(string query, int size)
        {
            string q = Uri.EscapeDataString((query ?? "").Trim());
            int lim = size > 0 ? size : 20;
            string url = "https://open-vsx.org/api/-/search?query=" + q + "&size=" + lim;
            string json = await DotminiNet.Http.GetStringAsync(url);
            return ParseSearchJson(json);
        }

        public static void UnpackVsix(string vsixPath, string targetDir)
        {
            if (string.IsNullOrEmpty(vsixPath) || !File.Exists(vsixPath))
                throw new FileNotFoundException("VSIX package not found.", vsixPath);
            Directory.CreateDirectory(targetDir);
            string fullRoot = Path.GetFullPath(targetDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;

            // 1. Safe extraction via System.IO.Compression.ZipFile (with ZipSlip canonical root verification; never spawns PowerShell).
            try
            {
                using (var archive = ZipFile.OpenRead(vsixPath))
                {
                    foreach (var entry in archive.Entries)
                    {
                        string rel = (entry.FullName ?? "").Replace('/', Path.DirectorySeparatorChar);
                        if (string.IsNullOrEmpty(rel)) continue;
                        string dest = Path.GetFullPath(Path.Combine(targetDir, rel));
                        if (!dest.StartsWith(fullRoot, StringComparison.OrdinalIgnoreCase)) continue;
                        if (entry.FullName.EndsWith("/") || entry.FullName.EndsWith("\\"))
                        {
                            Directory.CreateDirectory(dest);
                            continue;
                        }
                        string parent = Path.GetDirectoryName(dest);
                        if (!string.IsNullOrEmpty(parent)) Directory.CreateDirectory(parent);
                        entry.ExtractToFile(dest, true);
                    }
                }
                return;
            }
            catch { }

            // 2. Pure-C# ZIP extractor using System.IO.Compression.DeflateStream fallback.
            if (TryExtractZipWithDeflateStream(vsixPath, targetDir)) return;

            throw new InvalidOperationException("Unable to unpack VSIX archive.");
        }

        static bool TryExtractZipWithDeflateStream(string zipPath, string targetDir)
        {
            try
            {
                string fullRoot = Path.GetFullPath(targetDir).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar) + Path.DirectorySeparatorChar;
                using (var fs = new FileStream(zipPath, FileMode.Open, FileAccess.Read, FileShare.Read))
                using (var br = new BinaryReader(fs))
                {
                    while (fs.Position + 30 <= fs.Length)
                    {
                        uint sig = br.ReadUInt32();
                        if (sig != 0x04034b50) break;
                        br.ReadUInt16(); // version
                        ushort flags = br.ReadUInt16();
                        ushort method = br.ReadUInt16();
                        br.ReadUInt16(); // mtime
                        br.ReadUInt16(); // mdate
                        br.ReadUInt32(); // crc32
                        uint compSize = br.ReadUInt32();
                        br.ReadUInt32(); // uncompSize
                        ushort nameLen = br.ReadUInt16();
                        ushort extraLen = br.ReadUInt16();
                        byte[] nameBytes = br.ReadBytes(nameLen);
                        if (extraLen > 0) br.ReadBytes(extraLen);
                        string rel = Encoding.UTF8.GetString(nameBytes).Replace('/', Path.DirectorySeparatorChar);
                        if ((flags & 0x08) != 0 && compSize == 0) return false; // data descriptor streaming not handled here
                        byte[] payload = compSize > 0 ? br.ReadBytes((int)compSize) : new byte[0];

                        string dest = Path.GetFullPath(Path.Combine(targetDir, rel));
                        if (!dest.StartsWith(fullRoot, StringComparison.OrdinalIgnoreCase) &&
                            !string.Equals(dest + Path.DirectorySeparatorChar, fullRoot, StringComparison.OrdinalIgnoreCase))
                            continue;
                        if (rel.EndsWith(Path.DirectorySeparatorChar.ToString()))
                        {
                            Directory.CreateDirectory(dest);
                            continue;
                        }
                        Directory.CreateDirectory(Path.GetDirectoryName(dest));
                        if (method == 0)
                        {
                            File.WriteAllBytes(dest, payload);
                        }
                        else if (method == 8)
                        {
                            using (var ms = new MemoryStream(payload))
                            using (var ds = new DeflateStream(ms, CompressionMode.Decompress))
                            using (var outFs = new FileStream(dest, FileMode.Create, FileAccess.Write))
                            {
                                ds.CopyTo(outFs);
                            }
                        }
                        else
                        {
                            return false;
                        }
                    }
                }
                return true;
            }
            catch
            {
                return false;
            }
        }

        public static async Task<VsxExtension> DownloadAndInstallAsync(VsxExtension ext)
        {
            if (ext == null || string.IsNullOrEmpty(ext.DownloadUrl))
                throw new InvalidOperationException("Extension has no download URL.");
            string id = ext.Id;
            string target = Path.Combine(ExtensionsDir, id);
            if (Directory.Exists(target)) Directory.Delete(target, true);
            Directory.CreateDirectory(ExtensionsDir);
            string tmpVsix = Path.Combine(Path.GetTempPath(), "mc_vsix_" + Guid.NewGuid().ToString("N") + ".vsix");
            try
            {
                byte[] bytes = await DotminiNet.Http.GetByteArrayAsync(ext.DownloadUrl);
                File.WriteAllBytes(tmpVsix, bytes);
                UnpackVsix(tmpVsix, target);
                var meta = new Dictionary<string, object>
                {
                    { "id", id }, { "namespace", ext.Namespace }, { "name", ext.Name },
                    { "displayName", ext.DisplayName }, { "version", ext.Version },
                    { "description", ext.Description }, { "downloadUrl", ext.DownloadUrl }
                };
                File.WriteAllText(Path.Combine(target, "microcode-vsix.json"), DJ.Ser(meta), Encoding.UTF8);
                ext.InstallPath = target;
                ext.Enabled = true;
                return ext;
            }
            finally
            {
                try { if (File.Exists(tmpVsix)) File.Delete(tmpVsix); } catch { }
            }
        }

        /// <summary>Install .VSIX: unpacks a local package, names it publisher.name from extension/package.json and mounts it
        /// in the extensions folder (replacing an older copy).</summary>
        public static VsxExtension InstallFromVsix(string vsixPath)
        {
            string tmp = Path.Combine(Path.GetTempPath(), "mc_vsix_unpack_" + Guid.NewGuid().ToString("N").Substring(0, 8));
            try
            {
                UnpackVsix(vsixPath, tmp);
                string pkg = Path.Combine(tmp, "extension", "package.json");
                if (!File.Exists(pkg)) throw new InvalidOperationException("Not a VS Code extension package: extension/package.json is missing.");
                var o = DJ.Obj(File.ReadAllText(pkg, Encoding.UTF8));
                if (o == null) throw new InvalidOperationException("extension/package.json is not valid JSON.");
                var ext = new VsxExtension
                {
                    Namespace = DJ.Str(o, "publisher") ?? "local",
                    Name = DJ.Str(o, "name") ?? Path.GetFileNameWithoutExtension(vsixPath),
                    Version = DJ.Str(o, "version") ?? "",
                    Description = DJ.Str(o, "description") ?? ""
                };
                ext.DisplayName = DJ.Str(o, "displayName") ?? ext.Name;
                string safeId = Regex.Replace(ext.Id, @"[^A-Za-z0-9._-]", "_");
                string target = Path.Combine(ExtensionsDir, safeId);
                Directory.CreateDirectory(ExtensionsDir);
                if (Directory.Exists(target)) Directory.Delete(target, true);
                try { Directory.Move(tmp, target); }
                catch (IOException) { UnpackVsix(vsixPath, target); } // the temp folder is on another volume
                var meta = new Dictionary<string, object>
                {
                    { "id", ext.Id }, { "namespace", ext.Namespace }, { "name", ext.Name }, { "displayName", ext.DisplayName },
                    { "version", ext.Version }, { "description", ext.Description }, { "source", Path.GetFileName(vsixPath) }
                };
                File.WriteAllText(Path.Combine(target, "microcode-vsix.json"), DJ.Ser(meta), Encoding.UTF8);
                ext.InstallPath = target;
                ext.Enabled = true;
                return ext;
            }
            finally { try { if (Directory.Exists(tmp)) Directory.Delete(tmp, true); } catch { } }
        }

        /// <summary>README.md (any case) of an installed extension, or null.</summary>
        public static string FindReadme(string installPath)
        {
            foreach (var dir in new[] { Path.Combine(installPath ?? "", "extension"), installPath ?? "" })
            {
                if (!Directory.Exists(dir)) continue;
                var f = Directory.GetFiles(dir).FirstOrDefault(x => Path.GetFileName(x).StartsWith("readme", StringComparison.OrdinalIgnoreCase) && (x.EndsWith(".md", StringComparison.OrdinalIgnoreCase) || Path.GetExtension(x).Length == 0));
                if (f != null) return f;
            }
            return null;
        }

        /// <summary>The Contributions tab: what package.json "contributes" (commands, languages, themes, …) with counts.</summary>
        public static List<string> Contributions(string packageJson)
        {
            var list = new List<string>();
            var o = DJ.Obj(packageJson ?? "");
            if (o == null) return list;
            object c;
            if (!o.TryGetValue("contributes", out c)) return list;
            var d = c as Dictionary<string, object>;
            if (d == null) return list;
            foreach (var kv in d.OrderBy(k => k.Key))
            {
                int n = kv.Value is string ? 1 : kv.Value is ICollection ? ((ICollection)kv.Value).Count : 1;
                list.Add(kv.Key + " (" + n + ")");
            }
            return list;
        }

        public static List<VsxExtension> ListInstalled()
        {
            var list = new List<VsxExtension>();
            if (!Directory.Exists(ExtensionsDir)) return list;
            string[] dirs = Directory.GetDirectories(ExtensionsDir);
            for (int i = 0; i < dirs.Length; i++)
            {
                string dir = dirs[i];
                string folderName = Path.GetFileName(dir);
                string metaPath = Path.Combine(dir, "microcode-vsix.json");
                string pkgPath = Path.Combine(dir, "extension", "package.json");
                var ext = new VsxExtension
                {
                    Name = folderName,
                    DisplayName = folderName,
                    InstallPath = dir,
                    Enabled = !File.Exists(Path.Combine(dir, ".disabled"))
                };
                if (File.Exists(metaPath))
                {
                    var o = DJ.Obj(File.ReadAllText(metaPath, Encoding.UTF8));
                    if (o != null)
                    {
                        ext.Namespace = DJ.Str(o, "namespace") ?? "";
                        ext.Name = DJ.Str(o, "name") ?? folderName;
                        ext.DisplayName = DJ.Str(o, "displayName") ?? ext.Name;
                        ext.Version = DJ.Str(o, "version") ?? "";
                        ext.Description = DJ.Str(o, "description") ?? "";
                    }
                }
                else if (File.Exists(pkgPath))
                {
                    var o = DJ.Obj(File.ReadAllText(pkgPath, Encoding.UTF8));
                    if (o != null)
                    {
                        ext.Namespace = DJ.Str(o, "publisher") ?? "";
                        ext.Name = DJ.Str(o, "name") ?? folderName;
                        ext.DisplayName = DJ.Str(o, "displayName") ?? ext.Name;
                        ext.Version = DJ.Str(o, "version") ?? "";
                        ext.Description = DJ.Str(o, "description") ?? "";
                    }
                }
                list.Add(ext);
            }
            return list.OrderBy(e => e.Id).ToList();
        }

        public static void SetEnabled(string id, bool enabled)
        {
            string dir = Path.Combine(ExtensionsDir, id);
            if (!Directory.Exists(dir)) return;
            string marker = Path.Combine(dir, ".disabled");
            if (enabled) { if (File.Exists(marker)) File.Delete(marker); }
            else File.WriteAllText(marker, "disabled");
        }

        public static void RemoveInstalled(string id)
        {
            string dir = Path.Combine(ExtensionsDir, id);
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    public class ExtensionStudioView : Grid
    {
        readonly AppState _app;
        int _tab, _detailTab;
        string _selectedId;
        List<VsxExtension> _results = new List<VsxExtension>();
        readonly Border _header = new Border(), _detail = new Border();
        readonly StackPanel _listPanel = new StackPanel();
        TextBox _searchBox;
        readonly TextBlock _statusLbl;

        public ExtensionStudioView() : this(AppState.Shared) { }
        public ExtensionStudioView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            _statusLbl = V.T("Open VSX Marketplace ready", 11, FontWeights.Normal, t.Secondary);
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            Children.Add(_header);
            var qBox = StudioUi.InputBox("Search Open VSX extensions (e.g. python, rust, theme)...", "python", 260, out _searchBox);
            var bar = V.Box(V.H(8, V.Flex(qBox), StudioUi.PillButton("Search", "magnifyingglass", true, DoSearch), _statusLbl),
                V.P(12, 8), t.PanelBackground, 0, t.Separator, 1);
            Grid.SetRow(bar, 1);
            Children.Add(bar);

            var sc = StudioUi.Scroller(V.Box(_listPanel, V.P(12), Brushes.Transparent, 0));
            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 300 });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            split.Children.Add(sc);
            Grid.SetColumn(_detail, 1);
            split.Children.Add(_detail);
            Grid.SetRow(split, 2);
            Children.Add(split);

            // drop a .vsix anywhere on the studio to install it
            AllowDrop = true;
            Drop += (s, e) =>
            {
                if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
                foreach (var f in (string[])e.Data.GetData(DataFormats.FileDrop))
                    if (f.EndsWith(".vsix", StringComparison.OrdinalIgnoreCase)) InstallVsix(f);
            };

            BuildHeader();
            RenderList();
        }

        void PickVsix()
        {
            var dlg = new Microsoft.Win32.OpenFileDialog { Title = "Install from VSIX", Filter = "VS Code extension (*.vsix)|*.vsix" };
            if (dlg.ShowDialog() == true) InstallVsix(dlg.FileName);
        }

        void InstallVsix(string path)
        {
            _statusLbl.Text = "Installing " + Path.GetFileName(path) + "...";
            Task.Run(() => OpenVsxService.InstallFromVsix(path)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
            {
                if (tk.IsFaulted) { _statusLbl.Text = "Install failed: " + tk.Exception.GetBaseException().Message; return; }
                _statusLbl.Text = "Installed " + tk.Result.Id;
                _tab = 1; _selectedId = tk.Result.Id; _detailTab = 0;
                BuildHeader(); RenderList();
            })));
        }

        void RenderDetail(VsxExtension ext)
        {
            var t = Theme.Current;
            if (ext == null) { _detail.Child = null; return; }
            string pkgPath = Path.Combine(Path.Combine(ext.InstallPath ?? "", "extension"), "package.json");
            string readme = OpenVsxService.FindReadme(ext.InstallPath);
            var head = V.VLead(4,
                V.Self(V.H(8, Sym.Icon("puzzlepiece.extension.fill", 16, t.Accent), V.T(ext.DisplayName, 13.5, FontWeights.SemiBold, t.Primary), V.Sp(),
                    V.Button(Sym.Icon("xmark", 10, t.Secondary), () => { _selectedId = null; RenderList(); })), Cross.Stretch),
                V.Mono(ext.Id + (string.IsNullOrEmpty(ext.Version) ? "" : " · v" + ext.Version), 10.5, FontWeights.Normal, t.Secondary),
                StudioUi.TabBar(new[] { "README" + (readme != null ? " ✓" : ""), "Details", "Contributions" }, _detailTab, i => { _detailTab = i; RenderDetail(ext); }));
            head.Align = Cross.Stretch;
            UIElement body;
            if (_detailTab == 0)
            {
                string md = null;
                try { if (readme != null) md = File.ReadAllText(readme, Encoding.UTF8); } catch (IOException) { }
                body = md != null ? MarkdownView.Render(md, 13, Path.GetDirectoryName(readme)) : (UIElement)V.T("This extension has no README.", 11.5, FontWeights.Normal, t.Secondary);
            }
            else if (_detailTab == 1)
            {
                Func<string, string, UIElement> row = (l, v) => { var lab = V.T(l, 11.5, FontWeights.Medium, t.Secondary); lab.Width = 90; return V.H(8, lab, V.Wrap(V.T(v ?? "", 11.5, FontWeights.Normal, t.Primary), TextAlignment.Left)); };
                body = V.VLead(10, row("Identifier:", ext.Id), row("Publisher:", ext.Namespace), row("Version:", ext.Version), row("Description:", ext.Description), row("Location:", ext.InstallPath),
                    File.Exists(pkgPath) ? StudioUi.PillButton("Open package.json", "doc.text", false, () => (_app ?? AppState.Shared).OpenFile(pkgPath)) : null);
            }
            else
            {
                List<string> contrib = new List<string>();
                try { if (File.Exists(pkgPath)) contrib = OpenVsxService.Contributions(File.ReadAllText(pkgPath, Encoding.UTF8)); } catch (IOException) { }
                var col = V.VLead(6);
                if (contrib.Count == 0) col.Children.Add(V.T("No contributions declared.", 11.5, FontWeights.Normal, t.Secondary));
                foreach (var c in contrib) col.Children.Add(V.H(6, Sym.Icon("square.stack.3d.up", 10, t.Accent), V.Mono(c, 11.5, FontWeights.Normal, t.Primary)));
                body = col;
            }
            var all = V.VLead(12, V.Self(head, Cross.Stretch), V.Self(body, Cross.Stretch));
            all.Align = Cross.Stretch;
            _detail.Child = new Border
            {
                Width = 420, BorderBrush = t.Separator, BorderThickness = new Thickness(1, 0, 0, 0), Background = t.PanelBackground,
                Child = StudioUi.Scroller(V.Box(all, V.P(14), null, 0))
            };
        }

        void BuildHeader()
        {
            _header.Child = StudioUi.Header("puzzlepiece.extension", "Extension Studio", "Open VSX Marketplace & Local VSIX Manager",
                StudioUi.TabBar(new[] { "Open VSX Marketplace", "Installed (" + OpenVsxService.ListInstalled().Count + ")" }, _tab, delegate(int idx)
                {
                    _tab = idx;
                    BuildHeader();
                    RenderList();
                }),
                StudioUi.PillButton("Install .VSIX", "square.and.arrow.down", false, PickVsix));
        }

        async void DoSearch()
        {
            try
            {
                _tab = 0;
                BuildHeader();
                string q = _searchBox.Text.Trim();
                _statusLbl.Text = "Searching Open VSX...";
                _results = await OpenVsxService.SearchAsync(q, 25);
                _statusLbl.Text = _results.Count + " extensions found";
                RenderList();
            }
            catch (Exception ex)
            {
                _statusLbl.Text = "Search error: " + ex.Message;
            }
        }

        void RenderList()
        {
            var t = Theme.Current;
            _listPanel.Children.Clear();
            var items = _tab == 0 ? _results : OpenVsxService.ListInstalled();
            RenderDetail(_tab == 1 && _selectedId != null ? items.FirstOrDefault(x => x.Id == _selectedId) : null);
            if (items.Count == 0)
            {
                _listPanel.Children.Add(V.T(_tab == 0 ? "Search Open VSX above to browse extensions." : "No VSIX extensions installed in " + OpenVsxService.ExtensionsDir,
                    12, FontWeights.Normal, t.Secondary));
                return;
            }
            for (int i = 0; i < items.Count; i++)
            {
                var ext = items[i];
                var rightBtns = V.H(6);
                if (_tab == 0)
                {
                    rightBtns.Children.Add(StudioUi.PillButton("Install", "arrow.down.circle", true, async delegate
                    {
                        try
                        {
                            _statusLbl.Text = "Downloading " + ext.Id + "...";
                            await OpenVsxService.DownloadAndInstallAsync(ext);
                            _statusLbl.Text = "Installed " + ext.Id;
                        }
                        catch (Exception ex) { _statusLbl.Text = "Install failed: " + ex.Message; }
                    }));
                }
                else
                {
                    string manifestPath = Path.Combine(Path.Combine(ext.InstallPath, "extension"), "package.json");
                    if (File.Exists(manifestPath))
                    {
                        rightBtns.Children.Add(StudioUi.PillButton("Manifest", "doc.text", false, delegate
                        {
                            (_app ?? AppState.Shared).OpenFile(manifestPath);
                        }));
                    }
                    rightBtns.Children.Add(StudioUi.PillButton(ext.Enabled ? "Disable" : "Enable", null, false, delegate
                    {
                        OpenVsxService.SetEnabled(ext.Id, !ext.Enabled);
                        RenderList();
                    }));
                    rightBtns.Children.Add(StudioUi.PillButton("README", "doc.richtext", ext.Id == _selectedId, delegate
                    {
                        _selectedId = _selectedId == ext.Id ? null : ext.Id; _detailTab = 0;
                        RenderList();
                    }));
                    rightBtns.Children.Add(StudioUi.PillButton("Remove", "trash", false, delegate
                    {
                        if (MessageBox.Show(Window.GetWindow(this), "Uninstall " + ext.DisplayName + "? Its folder is deleted.", "Extension Studio", MessageBoxButton.YesNo, MessageBoxImage.Warning) != MessageBoxResult.Yes) return;
                        OpenVsxService.RemoveInstalled(ext.Id);
                        if (_selectedId == ext.Id) _selectedId = null;
                        BuildHeader();
                        RenderList();
                    }));
                }

                var card = V.Box(
                    V.H(10,
                        Sym.Icon("puzzlepiece.extension.fill", 18, ext.Enabled ? t.Accent : t.Secondary),
                        V.Flex(V.VLead(2,
                            V.H(6,
                                V.T(ext.DisplayName, 12.5, FontWeights.SemiBold, t.Primary),
                                V.Mono(ext.Id + (string.IsNullOrEmpty(ext.Version) ? "" : (" v" + ext.Version)), 10.5, FontWeights.Normal, t.Secondary)),
                            V.T(ext.Description, 11.5, FontWeights.Normal, t.Secondary))),
                        rightBtns),
                    V.P(10, 8), t.ElevatedBackground, 7, t.Separator, 1);
                card.Margin = new Thickness(0, 0, 0, 6);
                _listPanel.Children.Add(card);
            }
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 6. DATABASE STUDIO (SQLite / PostgreSQL / MySQL / SQL Server)
    // ═════════════════════════════════════════════════════════════════════════════

    public class DbQueryResult
    {
        public bool Ok;
        public string Error = "";
        public List<string> Columns = new List<string>();
        public List<List<string>> Rows = new List<List<string>>();
        public string RawOutput = "";
        public long ElapsedMs;
    }

    public static class DatabaseStudioService
    {
        public static string SchemaQueryFor(string engine)
        {
            switch ((engine ?? "SQLite").ToLowerInvariant())
            {
                case "postgresql": return "SELECT tablename AS table_name FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename;";
                case "mysql": return "SHOW TABLES;";
                case "sql server": return "SELECT TABLE_NAME FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_NAME;";
                default: return "SELECT name AS table_name FROM sqlite_master WHERE type='table' ORDER BY name;";
            }
        }

        public static DbQueryResult ParseDelimitedTable(string raw, char sep)
        {
            var res = new DbQueryResult { Ok = true, RawOutput = raw ?? "" };
            if (string.IsNullOrWhiteSpace(raw)) return res;
            string[] lines = raw.Replace("\r\n", "\n").Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
            if (lines.Length == 0) return res;
            res.Columns = lines[0].Split(sep).Select(c => c.Trim()).ToList();
            for (int i = 1; i < lines.Length; i++)
            {
                res.Rows.Add(lines[i].Split(sep).Select(c => c.Trim()).ToList());
            }
            return res;
        }

        public static void BuildCommand(string engine, string conn, string query, out string exe, out string args)
        {
            string c = (conn ?? "").Trim();
            string q = (query ?? "").Trim();
            switch ((engine ?? "SQLite").ToLowerInvariant())
            {
                case "postgresql":
                    exe = "psql";
                    args = StudioProcess.QuoteArg(c) + " -A -F " + StudioProcess.QuoteArg("\t") + " -c " + StudioProcess.QuoteArg(q);
                    break;
                case "mysql":
                    exe = "mysql";
                    args = c + " --batch -e " + StudioProcess.QuoteArg(q);
                    break;
                case "sql server":
                    exe = "sqlcmd";
                    args = c + " -s " + StudioProcess.QuoteArg("\t") + " -W -Q " + StudioProcess.QuoteArg(q);
                    break;
                default:
                    exe = "sqlite3";
                    args = "-header -separator " + StudioProcess.QuoteArg("\t") + " " + StudioProcess.QuoteArg(c) + " " + StudioProcess.QuoteArg(q);
                    break;
            }
        }

        public static DbQueryResult ExecuteQuery(string engine, string conn, string query)
        {
            if (string.IsNullOrWhiteSpace(conn))
                return new DbQueryResult { Error = "Provide a database path or connection string." };
            if (string.IsNullOrWhiteSpace(query))
                return new DbQueryResult { Error = "SQL query is empty." };

            string exe, args;
            BuildCommand(engine, conn, query, out exe, out args);
            string resolved = StudioProcess.FindExecutable(exe);

            // Python sqlite3 fallback when sqlite3 CLI is missing on Windows/macOS.
            if (resolved == null && (engine ?? "SQLite").Equals("SQLite", StringComparison.OrdinalIgnoreCase))
            {
                string py = StudioProcess.FindExecutable("python3", "python");
                if (py != null)
                {
                    string script = "import sqlite3,sys;con=sqlite3.connect(sys.argv[1]);cur=con.cursor();cur.execute(sys.argv[2]);" +
                        "cols=[d[0] for d in cur.description] if cur.description else [];" +
                        "print('\\t'.join(cols)) if cols else None;" +
                        "[print('\\t'.join('' if v is None else str(v) for v in r)) for r in cur.fetchall()];con.commit()";
                    var pr = StudioProcess.Run(py, "-c " + StudioProcess.QuoteArg(script) + " " + StudioProcess.QuoteArg(conn.Trim()) + " " + StudioProcess.QuoteArg(query.Trim()), null, 20000, null);
                    if (!pr.Ok) return new DbQueryResult { Error = pr.Combined, RawOutput = pr.Combined, ElapsedMs = pr.ElapsedMs };
                    var parsed = ParseDelimitedTable(pr.StdOut, '\t');
                    parsed.ElapsedMs = pr.ElapsedMs;
                    return parsed;
                }
            }

            if (resolved == null)
                return new DbQueryResult { Error = exe + " CLI not found on PATH." };

            var run = StudioProcess.Run(resolved, args, null, 30000, null);
            if (!run.Ok) return new DbQueryResult { Error = run.Combined, RawOutput = run.Combined, ElapsedMs = run.ElapsedMs };
            var tbl = ParseDelimitedTable(run.StdOut, '\t');
            tbl.ElapsedMs = run.ElapsedMs;
            return tbl;
        }
    }

    public class DbSavedConnection
    {
        public string Id = Guid.NewGuid().ToString("N").Substring(0, 8), Name = "", Engine = "SQLite", Connection = "";
        public DateTime LastUsed = DateTime.Now;
    }

    /// <summary>DatabaseStudioView's Connections sidebar ("Recent"): saved engine + connection string pairs, newest first.</summary>
    public static class DbConnectionStore
    {
        const string Key = "db_saved_connections_v1";

        public static List<DbSavedConnection> Load()
        {
            var list = new List<DbSavedConnection>();
            var arr = DJ.S.DeserializeObject(Defaults.Str(Key, "[]")) as object[];
            if (arr == null) return list;
            foreach (var o in arr)
            {
                var d = o as Dictionary<string, object>;
                if (d == null) continue;
                DateTime used;
                DateTime.TryParse(DJ.Str(d, "lastUsed") ?? "", CultureInfo.InvariantCulture, DateTimeStyles.RoundtripKind, out used);
                list.Add(new DbSavedConnection { Id = DJ.Str(d, "id") ?? Guid.NewGuid().ToString("N").Substring(0, 8), Name = DJ.Str(d, "name") ?? "", Engine = DJ.Str(d, "engine") ?? "SQLite", Connection = DJ.Str(d, "connection") ?? "", LastUsed = used });
            }
            return list.OrderByDescending(c => c.LastUsed).ToList();
        }

        public static void Save(List<DbSavedConnection> list)
        {
            Defaults.Set(Key, DJ.Ser(list.Select(c => new Dictionary<string, object> { { "id", c.Id }, { "name", c.Name }, { "engine", c.Engine }, { "connection", c.Connection }, { "lastUsed", c.LastUsed.ToString("o", CultureInfo.InvariantCulture) } }).ToList()));
            Defaults.Flush();
        }

        /// <summary>Adds or refreshes the entry for engine + connection (same pair = same entry) and returns it.</summary>
        public static DbSavedConnection Upsert(string name, string engine, string connection)
        {
            var list = Load();
            var c = list.FirstOrDefault(x => x.Engine == engine && x.Connection == connection);
            if (c == null) { c = new DbSavedConnection { Engine = engine, Connection = connection }; list.Add(c); }
            if (!string.IsNullOrWhiteSpace(name)) c.Name = name.Trim();
            if (c.Name.Length == 0) c.Name = DefaultName(engine, connection);
            c.LastUsed = DateTime.Now;
            Save(list);
            return c;
        }

        public static void Remove(string id) { Save(Load().Where(c => c.Id != id).ToList()); }

        public static string DefaultName(string engine, string connection)
        {
            string conn = (connection ?? "").Trim();
            if (engine == "SQLite" && conn.Length > 0) return Path.GetFileName(conn.Replace("sqlite:", ""));
            var m = Regex.Match(conn, @"(?:@|host=|Server=|-h\s*)([A-Za-z0-9._-]+)", RegexOptions.IgnoreCase);
            return engine + (m.Success ? " · " + m.Groups[1].Value : "");
        }

        public static string Icon(string engine) { return engine == "SQLite" ? "cylinder.split.1x2" : "server.rack"; }
    }

    public class DatabaseStudioView : Grid
    {
        readonly AppState _app;
        string _engine = "SQLite";
        TextBox _connBox, _sqlBox;
        TextBlock _engLbl;
        readonly StackPanel _connList = new StackPanel();
        readonly StackPanel _tablesPanel = new StackPanel();
        readonly Border _resultHost = new Border();
        readonly TextBlock _statusLbl;

        public DatabaseStudioView() : this(AppState.Shared) { }
        public DatabaseStudioView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            _statusLbl = V.T("Ready", 11, FontWeights.Normal, t.Secondary);

            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

            Children.Add(StudioUi.Header("cylinder.fill", "Database Studio", "SQLite, PostgreSQL (psql), MySQL (mysql) & SQL Server (sqlcmd)", _statusLbl));

            var engLbl = V.T(_engine, 11.5, FontWeights.SemiBold, t.Primary);
            _engLbl = engLbl;
            var engBtn = V.Button(V.Box(V.H(5, engLbl, Sym.Icon("chevron.down", 9, t.Secondary)),
                V.P(10, 5), t.ControlBackground, 5, t.Separator, 1), null);
            engBtn.MenuItems = delegate
            {
                return new[] { "SQLite", "PostgreSQL", "MySQL", "SQL Server" }.Select(e =>
                    new MenuItemSpec { Title = e, Checked = e == _engine, Action = delegate { _engine = e; engLbl.Text = e; _connBox.Text = ""; } }).ToList();
            };

            string defaultDb = !string.IsNullOrEmpty(_app.WorkspaceFolder) ? Path.Combine(_app.WorkspaceFolder, "app.db") : "app.db";
            var connBorder = StudioUi.InputBox("Database file path or connection string / flags...", defaultDb, 280, out _connBox);
            var connBar = V.Box(V.H(8, engBtn, V.Flex(connBorder),
                StudioUi.PillButton("Load Tables", "arrow.clockwise", false, LoadTables),
                StudioUi.PillButton("Run (Ctrl+Enter)", "play.fill", true, RunQuery)),
                V.P(12, 8), t.PanelBackground, 0, t.Separator, 1);
            Grid.SetRow(connBar, 1);
            Children.Add(connBar);

            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(220) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetRow(split, 2);
            Children.Add(split);

            var leftCol = V.VLead(6,
                V.Self(V.H(6, Sym.Icon("server.rack", 11, t.Secondary), V.T("Connections", 11.5, FontWeights.SemiBold, t.Primary), V.Sp(),
                    V.Tip(StudioUi.PillButton("Save", "plus", false, SaveConnection), "Save the current engine + connection")), Cross.Stretch),
                V.T("RECENT", 9.5, FontWeights.Bold, t.Secondary),
                V.Self(_connList, Cross.Stretch),
                new Border { Height = 6 },
                V.T("TABLES", 9.5, FontWeights.Bold, t.Secondary),
                V.Self(_tablesPanel, Cross.Stretch));
            leftCol.Align = Cross.Stretch;
            split.Children.Add(StudioUi.Scroller(V.Box(leftCol, V.P(10), t.PanelBackground, 0)));
            RenderConnections();
            var sep = V.Line(t.Separator, false);
            Grid.SetColumn(sep, 1);
            split.Children.Add(sep);

            var right = new Grid();
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(150) });
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            _sqlBox = StudioUi.MultiLineEditor("SELECT 1 AS ok;", false, true);
            _sqlBox.PreviewKeyDown += delegate(object s, KeyEventArgs e)
            {
                if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Control) == ModifierKeys.Control)
                {
                    e.Handled = true;
                    RunQuery();
                }
            };
            right.Children.Add(_sqlBox);
            var rSep = V.Line(t.Separator, true);
            Grid.SetRow(rSep, 1);
            right.Children.Add(rSep);
            Grid.SetRow(_resultHost, 2);
            right.Children.Add(_resultHost);

            Grid.SetColumn(right, 2);
            split.Children.Add(right);
        }

        void SaveConnection()
        {
            if (string.IsNullOrWhiteSpace(_connBox.Text)) return;
            string name = Prompt.Ask("Save Connection", "Name:", DbConnectionStore.DefaultName(_engine, _connBox.Text));
            if (name == null) return;
            DbConnectionStore.Upsert(name, _engine, _connBox.Text.Trim());
            RenderConnections();
        }

        void RenderConnections()
        {
            var t = Theme.Current;
            _connList.Children.Clear();
            var list = DbConnectionStore.Load();
            if (list.Count == 0) _connList.Children.Add(V.Wrap(V.T("No saved connections yet. Load tables or run a query to remember one.", 10.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            foreach (var c in list)
            {
                var conn = c;
                bool active = c.Engine == _engine && c.Connection == _connBox.Text.Trim();
                var del = V.Button(Sym.Icon("xmark", 9, t.Secondary), () => { DbConnectionStore.Remove(conn.Id); RenderConnections(); });
                del.ToolTip = "Forget connection";
                var row = V.Button(V.Box(V.H(6, Sym.Icon(DbConnectionStore.Icon(c.Engine), 11, active ? t.Accent : t.Secondary),
                    V.Flex(V.VLead(1, V.T(c.Name, 11.5, FontWeights.Medium, t.Primary), V.T(c.Engine, 9.5, FontWeights.Normal, t.Secondary))), del), V.P(8, 5), active ? t.A(0.12) : Brushes.Transparent, 5), () =>
                {
                    _engine = conn.Engine; _engLbl.Text = conn.Engine; _connBox.Text = conn.Connection;
                    LoadTables();
                });
                row.ToolTip = c.Connection;
                row.Margin = new Thickness(0, 0, 0, 3);
                _connList.Children.Add(row);
            }
        }

        void LoadTables()
        {
            string eng = _engine, conn = _connBox.Text;
            string sql = DatabaseStudioService.SchemaQueryFor(eng);
            _statusLbl.Text = "Loading schema...";
            Task.Run(delegate
            {
                var r = DatabaseStudioService.ExecuteQuery(eng, conn, sql);
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    var t = Theme.Current;
                    _tablesPanel.Children.Clear();
                    if (!r.Ok)
                    {
                        _statusLbl.Text = r.Error;
                        return;
                    }
                    _statusLbl.Text = r.Rows.Count + " table(s)";
                    if (!string.IsNullOrWhiteSpace(conn)) { DbConnectionStore.Upsert(null, eng, conn.Trim()); RenderConnections(); }
                    for (int i = 0; i < r.Rows.Count; i++)
                    {
                        if (r.Rows[i].Count == 0) continue;
                        string tblName = r.Rows[i][0];
                        var tb = V.Button(V.Box(V.H(6, Sym.Icon("tablecells", 11, t.Accent), V.T(tblName, 11.5, FontWeights.Medium, t.Primary)),
                            V.P(8, 5), t.ElevatedBackground, 5), delegate
                        {
                            _sqlBox.Text = "SELECT * FROM " + tblName + " LIMIT 100;";
                            RunQuery();
                        });
                        tb.Margin = new Thickness(0, 0, 0, 4);
                        _tablesPanel.Children.Add(tb);
                    }
                }));
            });
        }

        void RunQuery()
        {
            string eng = _engine, conn = _connBox.Text, sql = _sqlBox.Text;
            _statusLbl.Text = "Executing query...";
            Task.Run(delegate
            {
                var r = DatabaseStudioService.ExecuteQuery(eng, conn, sql);
                Dispatcher.BeginInvoke(new Action(delegate { RenderResult(r); }));
            });
        }

        void RenderResult(DbQueryResult r)
        {
            var t = Theme.Current;
            if (!r.Ok)
            {
                _statusLbl.Text = "Query failed";
                _resultHost.Child = StudioUi.MultiLineEditor(r.Error, true, true);
                return;
            }
            _statusLbl.Text = r.Rows.Count + " row(s) in " + r.ElapsedMs + " ms";
            if (r.Columns.Count == 0)
            {
                _resultHost.Child = StudioUi.MultiLineEditor(string.IsNullOrEmpty(r.RawOutput) ? "Query executed successfully (0 rows returned)." : r.RawOutput, true, true);
                return;
            }
            var grid = new Grid { Margin = V.P(8) };
            for (int c = 0; c < r.Columns.Count; c++)
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 90 });

            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            for (int c = 0; c < r.Columns.Count; c++)
            {
                var hdr = V.Box(V.T(r.Columns[c], 11.5, FontWeights.SemiBold, t.Primary), V.P(8, 5), t.PanelBackground, 0, t.Separator, 1);
                Grid.SetColumn(hdr, c);
                grid.Children.Add(hdr);
            }

            int maxRows = Math.Min(r.Rows.Count, 250);
            for (int rowIdx = 0; rowIdx < maxRows; rowIdx++)
            {
                grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                var row = r.Rows[rowIdx];
                Brush bg = (rowIdx % 2 == 0) ? t.EditorBackground : t.P(0.03);
                for (int c = 0; c < r.Columns.Count; c++)
                {
                    string val = c < row.Count ? row[c] : "";
                    var cell = V.Box(V.Mono(val, 11, FontWeights.Normal, t.Primary), V.P(8, 4), bg, 0, t.Separator, 0.5);
                    Grid.SetRow(cell, rowIdx + 1);
                    Grid.SetColumn(cell, c);
                    grid.Children.Add(cell);
                }
            }
            _resultHost.Child = new ScrollViewer
            {
                Content = grid,
                HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto
            };
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 7. CONTAINER STUDIO (Docker CLI Controller)
    // ═════════════════════════════════════════════════════════════════════════════

    public class DockerContainerInfo
    {
        public string Id = "";
        public string Name = "";
        public string Image = "";
        public string Status = "";
        public string Ports = "";
        public bool IsRunning { get { return Status.StartsWith("Up", StringComparison.OrdinalIgnoreCase); } }
    }

    public class DockerImageInfo
    {
        public string Repository = "";
        public string Tag = "";
        public string Id = "";
        public string Size = "";
    }

    public static class ContainerService
    {
        public static List<DockerContainerInfo> ParseContainersOutput(string raw)
        {
            var list = new List<DockerContainerInfo>();
            if (string.IsNullOrWhiteSpace(raw)) return list;
            string[] lines = raw.Replace("\r\n", "\n").Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < lines.Length; i++)
            {
                string[] parts = lines[i].Split('\t');
                if (parts.Length < 4) continue;
                list.Add(new DockerContainerInfo
                {
                    Id = parts[0].Trim(),
                    Name = parts[1].Trim(),
                    Image = parts[2].Trim(),
                    Status = parts[3].Trim(),
                    Ports = parts.Length > 4 ? parts[4].Trim() : ""
                });
            }
            return list;
        }

        public static List<DockerImageInfo> ParseImagesOutput(string raw)
        {
            var list = new List<DockerImageInfo>();
            if (string.IsNullOrWhiteSpace(raw)) return list;
            string[] lines = raw.Replace("\r\n", "\n").Split(new[] { '\n' }, StringSplitOptions.RemoveEmptyEntries);
            for (int i = 0; i < lines.Length; i++)
            {
                string[] parts = lines[i].Split('\t');
                if (parts.Length < 4) continue;
                list.Add(new DockerImageInfo
                {
                    Repository = parts[0].Trim(),
                    Tag = parts[1].Trim(),
                    Id = parts[2].Trim(),
                    Size = parts[3].Trim()
                });
            }
            return list;
        }

        public static List<DockerContainerInfo> ListContainers(out string error)
        {
            error = "";
            string docker = StudioProcess.FindExecutable("docker");
            if (docker == null) { error = "docker CLI not found on PATH."; return new List<DockerContainerInfo>(); }
            var r = StudioProcess.Run(docker, "ps -a --format \"{{.ID}}\\t{{.Names}}\\t{{.Image}}\\t{{.Status}}\\t{{.Ports}}\"", null, 12000, null);
            if (!r.Ok) { error = r.Combined; return new List<DockerContainerInfo>(); }
            return ParseContainersOutput(r.StdOut);
        }

        public static List<DockerImageInfo> ListImages(out string error)
        {
            error = "";
            string docker = StudioProcess.FindExecutable("docker");
            if (docker == null) { error = "docker CLI not found on PATH."; return new List<DockerImageInfo>(); }
            var r = StudioProcess.Run(docker, "images --format \"{{.Repository}}\\t{{.Tag}}\\t{{.ID}}\\t{{.Size}}\"", null, 12000, null);
            if (!r.Ok) { error = r.Combined; return new List<DockerImageInfo>(); }
            return ParseImagesOutput(r.StdOut);
        }

        public static StudioExecResult ContainerAction(string action, string id)
        {
            string docker = StudioProcess.FindExecutable("docker");
            if (docker == null) return new StudioExecResult { ExitCode = -1, StdErr = "docker CLI not found." };
            string cmd = action == "rm" ? ("rm -f " + id) : (action + " " + id);
            return StudioProcess.Run(docker, cmd, null, 20000, null);
        }

        public static StudioExecResult GetLogs(string id, int tail)
        {
            string docker = StudioProcess.FindExecutable("docker");
            if (docker == null) return new StudioExecResult { ExitCode = -1, StdErr = "docker CLI not found." };
            return StudioProcess.Run(docker, "logs --tail " + (tail > 0 ? tail : 200) + " " + id, null, 12000, null);
        }
    }

    public class ContainerStudioView : Grid
    {
        readonly AppState _app;
        int _tab;
        readonly Border _header = new Border();
        readonly StackPanel _listPanel = new StackPanel();
        TextBox _logsBox;
        readonly TextBlock _statusLbl;

        public ContainerStudioView() : this(AppState.Shared) { }
        public ContainerStudioView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            _statusLbl = V.T(string.IsNullOrEmpty(_app.WorkspaceFolder) ? "Docker CLI" : ("Docker CLI (" + Path.GetFileName(_app.WorkspaceFolder) + ")"), 11, FontWeights.Normal, t.Secondary);

            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Children.Add(_header);

            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.58, GridUnitType.Star) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.42, GridUnitType.Star) });
            Grid.SetRow(split, 1);
            Children.Add(split);

            split.Children.Add(StudioUi.Scroller(V.Box(_listPanel, V.P(12), Brushes.Transparent, 0)));
            var sep = V.Line(t.Separator, false);
            Grid.SetColumn(sep, 1);
            split.Children.Add(sep);
            _logsBox = StudioUi.MultiLineEditor("Select a container and click Logs to inspect stdout/stderr.", true, true);
            Grid.SetColumn(_logsBox, 2);
            split.Children.Add(_logsBox);

            BuildHeader();
            Refresh();
        }

        void BuildHeader()
        {
            _header.Child = StudioUi.Header("shippingbox.fill", "Container Studio", "Docker Containers, Images & Live Logs",
                _statusLbl,
                StudioUi.TabBar(new[] { "Containers", "Images" }, _tab, delegate(int idx)
                {
                    _tab = idx;
                    BuildHeader();
                    Refresh();
                }),
                StudioUi.PillButton("Refresh", "arrow.clockwise", true, Refresh));
        }

        void Refresh()
        {
            _statusLbl.Text = "Querying docker...";
            int tab = _tab;
            Task.Run(delegate
            {
                string err;
                if (tab == 0)
                {
                    var items = ContainerService.ListContainers(out err);
                    Dispatcher.BeginInvoke(new Action(delegate { RenderContainers(items, err); }));
                }
                else
                {
                    var imgs = ContainerService.ListImages(out err);
                    Dispatcher.BeginInvoke(new Action(delegate { RenderImages(imgs, err); }));
                }
            });
        }

        void RenderContainers(List<DockerContainerInfo> items, string err)
        {
            var t = Theme.Current;
            _listPanel.Children.Clear();
            _statusLbl.Text = string.IsNullOrEmpty(err) ? (items.Count + " container(s)") : err;
            for (int i = 0; i < items.Count; i++)
            {
                var c = items[i];
                var btns = V.H(4,
                    StudioUi.PillButton(c.IsRunning ? "Stop" : "Start", c.IsRunning ? "stop.fill" : "play.fill", true, delegate { RunAction(c.IsRunning ? "stop" : "start", c.Id); }),
                    StudioUi.PillButton("Restart", "arrow.clockwise", false, delegate { RunAction("restart", c.Id); }),
                    StudioUi.PillButton("Logs", "terminal", false, delegate { ShowLogs(c.Id, c.Name); }),
                    StudioUi.PillButton("Rm", "trash", false, delegate { RunAction("rm", c.Id); }));
                var card = V.Box(
                    V.H(8,
                        V.Dot(9, c.IsRunning ? t.SysGreen : t.SysGray),
                        V.Flex(V.VLead(2,
                            V.T(c.Name + " (" + c.Id + ")", 12, FontWeights.SemiBold, t.Primary),
                            V.Mono(c.Image + " · " + c.Status, 10.5, FontWeights.Normal, t.Secondary))),
                        btns),
                    V.P(10, 7), t.ElevatedBackground, 6, t.Separator, 1);
                card.Margin = new Thickness(0, 0, 0, 6);
                _listPanel.Children.Add(card);
            }
        }

        void RenderImages(List<DockerImageInfo> imgs, string err)
        {
            var t = Theme.Current;
            _listPanel.Children.Clear();
            _statusLbl.Text = string.IsNullOrEmpty(err) ? (imgs.Count + " image(s)") : err;
            for (int i = 0; i < imgs.Count; i++)
            {
                var im = imgs[i];
                var card = V.Box(
                    V.H(8,
                        Sym.Icon("cube.fill", 14, t.Accent),
                        V.Flex(V.VLead(2,
                            V.T(im.Repository + ":" + im.Tag, 12, FontWeights.SemiBold, t.Primary),
                            V.Mono(im.Id + " · " + im.Size, 10.5, FontWeights.Normal, t.Secondary)))),
                    V.P(10, 7), t.ElevatedBackground, 6, t.Separator, 1);
                card.Margin = new Thickness(0, 0, 0, 6);
                _listPanel.Children.Add(card);
            }
        }

        void RunAction(string act, string id)
        {
            _statusLbl.Text = "docker " + act + " " + id + "...";
            Task.Run(delegate
            {
                var r = ContainerService.ContainerAction(act, id);
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    _logsBox.Text = r.Combined;
                    Refresh();
                }));
            });
        }

        void ShowLogs(string id, string name)
        {
            _logsBox.Text = "Fetching logs for " + name + "...";
            Task.Run(delegate
            {
                var r = ContainerService.GetLogs(id, 200);
                Dispatcher.BeginInvoke(new Action(delegate { _logsBox.Text = r.Combined; }));
            });
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 8. CI/CD PIPELINES VIEW (.github/workflows/*.yml + Local Runner + gh run list)
    // ═════════════════════════════════════════════════════════════════════════════

    public class CiStep
    {
        public string Name = "";
        public string Uses = "";
        public string Run = "";
        public string Shell = "";
    }

    public class CiJob
    {
        public string Id = "";
        public string Name = "";
        public string RunsOn = "";
        public List<CiStep> Steps = new List<CiStep>();
    }

    public class CiWorkflow
    {
        public string FilePath = "";
        public string FileName = "";
        public string Name = "";
        public string Triggers = "";
        public List<CiJob> Jobs = new List<CiJob>();
    }

    public class GhRunInfo
    {
        public string DatabaseId = "";
        public string Title = "";
        public string Status = "";
        public string Conclusion = "";
        public string Branch = "";
        public string CreatedAt = "";
    }

    public static class CiCdService
    {
        public static List<CiWorkflow> ScanWorkspace(string workspaceDir)
        {
            var list = new List<CiWorkflow>();
            if (string.IsNullOrEmpty(workspaceDir)) return list;
            string wfDir = Path.Combine(Path.Combine(workspaceDir, ".github"), "workflows");
            if (!Directory.Exists(wfDir)) return list;
            var files = Directory.GetFiles(wfDir, "*.yml").Concat(Directory.GetFiles(wfDir, "*.yaml")).OrderBy(f => f).ToArray();
            for (int i = 0; i < files.Length; i++)
            {
                try { list.Add(ParseWorkflowYaml(files[i], File.ReadAllText(files[i], Encoding.UTF8))); }
                catch { }
            }
            return list;
        }

        public static CiWorkflow ParseWorkflowYaml(string filePath, string yaml)
        {
            var wf = new CiWorkflow
            {
                FilePath = filePath ?? "",
                FileName = string.IsNullOrEmpty(filePath) ? "workflow.yml" : Path.GetFileName(filePath),
                Name = string.IsNullOrEmpty(filePath) ? "Workflow" : Path.GetFileNameWithoutExtension(filePath)
            };
            if (string.IsNullOrWhiteSpace(yaml)) return wf;
            string[] lines = yaml.Replace("\r\n", "\n").Split('\n');
            bool inJobs = false, inSteps = false, inRunBlock = false;
            int jobsIndent = -1, jobIndent = -1, stepIndent = -1, runBlockIndent = -1;
            CiJob curJob = null;
            CiStep curStep = null;
            var runSb = new StringBuilder();

            Action flushRun = delegate
            {
                if (inRunBlock && curStep != null)
                {
                    curStep.Run = runSb.ToString().TrimEnd('\r', '\n');
                }
                inRunBlock = false;
                runBlockIndent = -1;
                runSb.Clear();
            };

            for (int i = 0; i < lines.Length; i++)
            {
                string raw = lines[i];
                string trimmed = raw.Trim();
                int indent = 0;
                while (indent < raw.Length && raw[indent] == ' ') indent++;

                if (inRunBlock)
                {
                    if (trimmed.Length == 0) { runSb.AppendLine(""); continue; }
                    if (runBlockIndent < 0) runBlockIndent = indent;
                    if (indent >= runBlockIndent)
                    {
                        runSb.AppendLine(raw.Length >= runBlockIndent ? raw.Substring(runBlockIndent) : trimmed);
                        continue;
                    }
                    flushRun();
                }

                if (trimmed.Length == 0 || trimmed.StartsWith("#")) continue;

                if (indent == 0)
                {
                    inJobs = false; inSteps = false; curJob = null; curStep = null;
                    if (trimmed.StartsWith("name:"))
                    {
                        wf.Name = StripQuotes(trimmed.Substring(5).Trim());
                    }
                    else if (trimmed.StartsWith("on:"))
                    {
                        string onVal = trimmed.Substring(3).Trim();
                        if (!string.IsNullOrEmpty(onVal)) wf.Triggers = onVal;
                    }
                    else if (trimmed.StartsWith("jobs:"))
                    {
                        inJobs = true;
                        jobsIndent = indent;
                    }
                    continue;
                }

                if (!inJobs) continue;

                if (!inSteps && indent > jobsIndent && trimmed.EndsWith(":") && !trimmed.StartsWith("-"))
                {
                    if (jobIndent < 0 || indent <= jobIndent)
                    {
                        jobIndent = indent;
                        string jid = trimmed.Substring(0, trimmed.Length - 1).Trim();
                        curJob = new CiJob { Id = jid, Name = jid };
                        wf.Jobs.Add(curJob);
                        curStep = null;
                        inSteps = false;
                        continue;
                    }
                }

                if (curJob != null && indent > jobIndent)
                {
                    if (inSteps && indent <= stepIndent && !trimmed.StartsWith("-"))
                    {
                        // Left steps block back into job properties or next job
                        if (indent == jobIndent && trimmed.EndsWith(":"))
                        {
                            inSteps = false;
                            string jid = trimmed.Substring(0, trimmed.Length - 1).Trim();
                            curJob = new CiJob { Id = jid, Name = jid };
                            wf.Jobs.Add(curJob);
                            curStep = null;
                            continue;
                        }
                        inSteps = false;
                    }

                    if (!inSteps)
                    {
                        if (trimmed.StartsWith("name:")) curJob.Name = StripQuotes(trimmed.Substring(5).Trim());
                        else if (trimmed.StartsWith("runs-on:")) curJob.RunsOn = StripQuotes(trimmed.Substring(8).Trim());
                        else if (trimmed.StartsWith("steps:")) { inSteps = true; stepIndent = indent; }
                        continue;
                    }

                    if (trimmed.StartsWith("-"))
                    {
                        curStep = new CiStep();
                        curJob.Steps.Add(curStep);
                        string afterDash = trimmed.Substring(1).Trim();
                        if (afterDash.Length > 0) ParseStepField(afterDash, curStep, ref inRunBlock, runSb);
                    }
                    else if (curStep != null)
                    {
                        ParseStepField(trimmed, curStep, ref inRunBlock, runSb);
                    }
                }
            }
            flushRun();
            return wf;
        }

        static void ParseStepField(string kv, CiStep step, ref bool inRunBlock, StringBuilder runSb)
        {
            if (kv.StartsWith("name:")) step.Name = StripQuotes(kv.Substring(5).Trim());
            else if (kv.StartsWith("uses:")) step.Uses = StripQuotes(kv.Substring(5).Trim());
            else if (kv.StartsWith("shell:")) step.Shell = StripQuotes(kv.Substring(6).Trim());
            else if (kv.StartsWith("run:"))
            {
                string val = kv.Substring(4).Trim();
                if (val == "|" || val == "|-" || val == ">" || val == ">-")
                {
                    inRunBlock = true;
                    runSb.Clear();
                }
                else
                {
                    step.Run = StripQuotes(val);
                }
            }
        }

        static string StripQuotes(string s)
        {
            if (s.Length >= 2 && ((s[0] == '"' && s[s.Length - 1] == '"') || (s[0] == '\'' && s[s.Length - 1] == '\'')))
                return s.Substring(1, s.Length - 2);
            return s;
        }

        public static StudioExecResult ExecuteStep(CiStep step, string workDir, Action<string> onLine)
        {
            if (step == null || string.IsNullOrWhiteSpace(step.Run))
                return new StudioExecResult { ExitCode = 0, StdOut = "(Skipped uses/no-run step: " + (step != null ? step.Uses : "") + ")" };
            if (StudioProcess.IsWindows && (step.Shell == "pwsh" || step.Shell == "powershell"))
                return StudioProcess.Run("powershell.exe", "-NoProfile -ExecutionPolicy Bypass -Command " + StudioProcess.QuoteArg(step.Run), workDir, 60000, onLine);
            return StudioProcess.RunShell(step.Run, workDir, 60000, onLine);
        }

        public static List<GhRunInfo> ParseGhRunListJson(string json)
        {
            var list = new List<GhRunInfo>();
            var arr = DJ.S.DeserializeObject(json) as object[];
            if (arr == null) return list;
            for (int i = 0; i < arr.Length; i++)
            {
                var o = arr[i] as Dictionary<string, object>;
                if (o == null) continue;
                list.Add(new GhRunInfo
                {
                    DatabaseId = DJ.Str(o, "databaseId") ?? "",
                    Title = DJ.Str(o, "displayTitle") ?? "",
                    Status = DJ.Str(o, "status") ?? "",
                    Conclusion = DJ.Str(o, "conclusion") ?? "",
                    Branch = DJ.Str(o, "headBranch") ?? "",
                    CreatedAt = DJ.Str(o, "createdAt") ?? ""
                });
            }
            return list;
        }

        public static List<GhRunInfo> FetchGhRuns(string workDir, out string error)
        {
            error = "";
            string gh = StudioProcess.FindExecutable("gh");
            if (gh == null) { error = "GitHub CLI (gh) not found on PATH."; return new List<GhRunInfo>(); }
            var r = StudioProcess.Run(gh, "run list --limit 15 --json databaseId,displayTitle,status,conclusion,headBranch,createdAt", workDir, 15000, null);
            if (!r.Ok) { error = r.Combined; return new List<GhRunInfo>(); }
            return ParseGhRunListJson(r.StdOut);
        }
    }

    public class CiCdPipelineView : Grid
    {
        readonly AppState _app;
        int _tab;
        List<CiWorkflow> _workflows = new List<CiWorkflow>();
        CiJob _selectedJob;
        readonly Border _header = new Border();
        readonly StackPanel _leftPanel = new StackPanel(), _stepsPanel = new StackPanel();
        TextBox _consoleBox;

        public CiCdPipelineView() : this(AppState.Shared) { }
        public CiCdPipelineView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Children.Add(_header);

            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(280) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            Grid.SetRow(split, 1);
            Children.Add(split);

            split.Children.Add(StudioUi.Scroller(V.Box(_leftPanel, V.P(10), t.PanelBackground, 0)));
            var sep = V.Line(t.Separator, false);
            Grid.SetColumn(sep, 1);
            split.Children.Add(sep);

            var right = new Grid();
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(0.5, GridUnitType.Star) });
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(0.5, GridUnitType.Star) });
            right.Children.Add(StudioUi.Scroller(V.Box(_stepsPanel, V.P(12), Brushes.Transparent, 0)));
            var rSep = V.Line(t.Separator, true);
            Grid.SetRow(rSep, 1);
            right.Children.Add(rSep);
            _consoleBox = StudioUi.MultiLineEditor("", true, true);
            Grid.SetRow(_consoleBox, 2);
            right.Children.Add(_consoleBox);
            Grid.SetColumn(right, 2);
            split.Children.Add(right);

            BuildHeader();
            Rescan();
        }

        void BuildHeader()
        {
            _header.Child = StudioUi.Header("checklist", "CI/CD Pipelines", ".github/workflows Local Runner & GitHub Actions Runs",
                StudioUi.TabBar(new[] { "Workflows", "gh run list" }, _tab, delegate(int idx)
                {
                    _tab = idx;
                    BuildHeader();
                    if (_tab == 1) LoadGhRuns(); else RenderLeft();
                }),
                StudioUi.PillButton("Scan", "arrow.clockwise", false, Rescan));
        }

        void Rescan()
        {
            _workflows = CiCdService.ScanWorkspace(_app.WorkspaceFolder);
            if (_workflows.Count > 0 && _workflows[0].Jobs.Count > 0 && _selectedJob == null)
                _selectedJob = _workflows[0].Jobs[0];
            RenderLeft();
            RenderJobSteps();
        }

        void RenderLeft()
        {
            var t = Theme.Current;
            _leftPanel.Children.Clear();
            if (_workflows.Count == 0)
            {
                _leftPanel.Children.Add(V.T("No .github/workflows/*.yml files found in workspace.", 11.5, FontWeights.Normal, t.Secondary));
                return;
            }
            for (int w = 0; w < _workflows.Count; w++)
            {
                var wf = _workflows[w];
                _leftPanel.Children.Add(V.T(wf.Name + " (" + wf.FileName + ")", 11.5, FontWeights.SemiBold, t.Secondary));
                for (int j = 0; j < wf.Jobs.Count; j++)
                {
                    var job = wf.Jobs[j];
                    bool sel = _selectedJob == job;
                    var btn = V.Button(V.Box(
                        V.VLead(1,
                            V.T(job.Name, 12, FontWeights.SemiBold, sel ? Brushes.White : t.Primary),
                            V.T(job.Steps.Count + " steps · " + (string.IsNullOrEmpty(job.RunsOn) ? "local" : job.RunsOn), 10, FontWeights.Normal, sel ? Brushes.White : t.Secondary)),
                        V.P(8, 6), sel ? t.Accent : t.ElevatedBackground, 6), delegate
                    {
                        _selectedJob = job;
                        RenderLeft();
                        RenderJobSteps();
                    });
                    btn.Margin = new Thickness(0, 4, 0, 4);
                    _leftPanel.Children.Add(btn);
                }
            }
        }

        void RenderJobSteps()
        {
            var t = Theme.Current;
            _stepsPanel.Children.Clear();
            if (_selectedJob == null) return;
            var job = _selectedJob;
            _stepsPanel.Children.Add(V.H(8,
                V.T("Job: " + job.Name, 13, FontWeights.SemiBold, t.Primary),
                V.Sp(),
                StudioUi.PillButton("Run Job Locally", "play.fill", true, delegate { RunJob(job); })));
            for (int i = 0; i < job.Steps.Count; i++)
            {
                var st = job.Steps[i];
                var card = V.Box(
                    V.H(8,
                        V.Flex(V.VLead(2,
                            V.T((i + 1) + ". " + (string.IsNullOrEmpty(st.Name) ? (string.IsNullOrEmpty(st.Uses) ? "Run script" : st.Uses) : st.Name), 12, FontWeights.SemiBold, t.Primary),
                            V.Mono(string.IsNullOrEmpty(st.Run) ? ("uses: " + st.Uses) : st.Run, 10.5, FontWeights.Normal, t.Secondary))),
                        string.IsNullOrEmpty(st.Run) ? null : StudioUi.PillButton("Run Step", "play", false, delegate { RunSingleStep(st); })),
                    V.P(9, 6), t.ElevatedBackground, 6, t.Separator, 1);
                card.Margin = new Thickness(0, 6, 0, 0);
                _stepsPanel.Children.Add(card);
            }
        }

        void RunSingleStep(CiStep st)
        {
            string wd = _app.WorkspaceFolder ?? Environment.CurrentDirectory;
            _consoleBox.AppendText("\n=== Step: " + st.Name + " ===\n");
            Task.Run(delegate
            {
                var r = CiCdService.ExecuteStep(st, wd, delegate(string l)
                {
                    Dispatcher.BeginInvoke(new Action(delegate { _consoleBox.AppendText(l + "\n"); _consoleBox.ScrollToEnd(); }));
                });
                Dispatcher.BeginInvoke(new Action(delegate { _consoleBox.AppendText("[Exit " + r.ExitCode + " in " + r.ElapsedMs + " ms]\n"); }));
            });
        }

        void RunJob(CiJob job)
        {
            string wd = _app.WorkspaceFolder ?? Environment.CurrentDirectory;
            _consoleBox.Text = "=== Running Job: " + job.Name + " ===\n";
            Task.Run(delegate
            {
                for (int i = 0; i < job.Steps.Count; i++)
                {
                    var st = job.Steps[i];
                    Dispatcher.BeginInvoke(new Action(delegate { _consoleBox.AppendText("\n-- Step " + (i + 1) + ": " + st.Name + " --\n"); }));
                    var r = CiCdService.ExecuteStep(st, wd, delegate(string l)
                    {
                        Dispatcher.BeginInvoke(new Action(delegate { _consoleBox.AppendText(l + "\n"); _consoleBox.ScrollToEnd(); }));
                    });
                    if (!r.Ok)
                    {
                        Dispatcher.BeginInvoke(new Action(delegate { _consoleBox.AppendText("[Step failed exit=" + r.ExitCode + "]\n"); }));
                        break;
                    }
                }
            });
        }

        void LoadGhRuns()
        {
            string wd = _app.WorkspaceFolder ?? Environment.CurrentDirectory;
            _stepsPanel.Children.Clear();
            _stepsPanel.Children.Add(V.T("Loading GitHub Actions runs via gh CLI...", 12, FontWeights.Normal, Theme.Current.Secondary));
            Task.Run(delegate
            {
                string err;
                var runs = CiCdService.FetchGhRuns(wd, out err);
                Dispatcher.BeginInvoke(new Action(delegate
                {
                    var t = Theme.Current;
                    _stepsPanel.Children.Clear();
                    if (!string.IsNullOrEmpty(err))
                    {
                        _stepsPanel.Children.Add(V.T(err, 12, FontWeights.Normal, t.SysRed));
                        return;
                    }
                    for (int i = 0; i < runs.Count; i++)
                    {
                        var r = runs[i];
                        bool ok = string.Equals(r.Conclusion, "success", StringComparison.OrdinalIgnoreCase);
                        var card = V.Box(
                            V.H(8,
                                V.Dot(8, ok ? t.SysGreen : (string.IsNullOrEmpty(r.Conclusion) ? t.SysYellow : t.SysRed)),
                                V.Flex(V.VLead(2,
                                    V.T(r.Title, 12, FontWeights.SemiBold, t.Primary),
                                    V.Mono("#" + r.DatabaseId + " · " + r.Branch + " · " + r.Status + "/" + r.Conclusion, 10.5, FontWeights.Normal, t.Secondary)))),
                            V.P(9, 6), t.ElevatedBackground, 6, t.Separator, 1);
                        card.Margin = new Thickness(0, 0, 0, 6);
                        _stepsPanel.Children.Add(card);
                    }
                }));
            });
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 9. CLOUD GPU HUB (Dotmini Cloud GPU + RunPod/Vast.ai + Git Ingest + SSH)
    // ═════════════════════════════════════════════════════════════════════════════

    public class CloudGpuType
    {
        public string Id = "";
        public string Label = "";
        public int VramGB;
        public int PricePerMinute; // minor units (satang)
        public bool Available = true;
        public string PricePerHourText
        {
            get { return "฿" + (PricePerMinute * 60.0 / 100.0).ToString("0.00", CultureInfo.InvariantCulture) + "/hr"; }
        }
        public string PricePerMinText
        {
            get { return "฿" + (PricePerMinute / 100.0).ToString("0.00", CultureInfo.InvariantCulture) + "/min"; }
        }
    }

    public class CloudGpuSession
    {
        public string SessionId = "";
        public string WssUrl = "";
        public string JupyterToken = "";
        public string GpuLabel = "";
        public int PricePerMinute;
        public string Status = "idle";
        public int ElapsedSeconds;
        public int CostSoFar;
    }

    public class ByoGpuInstance
    {
        public string Provider = "";
        public string Id = "";
        public string Label = "";
        public string GpuName = "";
        public string Status = "";
        public string SshHost = "";
        public int SshPort = 22;
        public string User = "root";
        public double CostPerHourUsd;
        public bool Running;
    }

    public static class CloudGpuService
    {
        public const string DefaultCatalogEndpoint = "https://microcode.dotmini.net/v1/gpu/catalog";

        public static List<CloudGpuType> DefaultCatalog
        {
            get
            {
                return new List<CloudGpuType>
                {
                    new CloudGpuType { Id = "rtx4090", Label = "NVIDIA RTX 4090 24GB", VramGB = 24, PricePerMinute = 48, Available = true },
                    new CloudGpuType { Id = "l40s", Label = "NVIDIA L40S 48GB", VramGB = 48, PricePerMinute = 98, Available = true },
                    new CloudGpuType { Id = "a100", Label = "NVIDIA A100 SXM4 80GB", VramGB = 80, PricePerMinute = 152, Available = true },
                    new CloudGpuType { Id = "h100", Label = "NVIDIA H100 SXM 80GB", VramGB = 80, PricePerMinute = 263, Available = true }
                };
            }
        }

        public static string BaseUrl
        {
            get
            {
                string cfg = (Defaults.Str("cloudGPUBaseURL", "") ?? "").Trim().TrimEnd('/');
                return string.IsNullOrEmpty(cfg) ? "https://microcode.dotmini.net/v1/gpu" : cfg;
            }
        }

        public static string FormatMoney(int minorUnits, string currency)
        {
            string sym = string.Equals(currency, "USD", StringComparison.OrdinalIgnoreCase) ? "$" : "฿";
            return sym + (minorUnits / 100.0).ToString("0.00", CultureInfo.InvariantCulture);
        }

        public static int EstimateSessionMinutes(int balanceSatang, int pricePerMinute)
        {
            if (balanceSatang <= 0 || pricePerMinute <= 0) return 0;
            return balanceSatang / pricePerMinute;
        }

        public static int EstimateCostSatang(int elapsedSeconds, int pricePerMinute)
        {
            if (elapsedSeconds <= 0 || pricePerMinute <= 0) return 0;
            return (int)Math.Ceiling((elapsedSeconds / 60.0) * pricePerMinute);
        }

        public static bool ExceedsBudget(int costSatang, int maxBudgetThb)
        {
            if (maxBudgetThb <= 0) return false;
            return costSatang >= maxBudgetThb * 100;
        }

        public static List<CloudGpuType> ParseCatalogJson(string json)
        {
            var list = new List<CloudGpuType>();
            var o = DJ.Obj(json);
            var arr = DJ.Arr(o, "gpus");
            if (arr == null) return list;
            for (int i = 0; i < arr.Count; i++)
            {
                var g = arr[i] as Dictionary<string, object>;
                if (g == null) continue;
                double? vram = DJ.Num(g, "vramGB");
                double? ppm = DJ.Num(g, "pricePerMinute");
                object availObj;
                bool avail = !g.TryGetValue("available", out availObj) || !(availObj is bool) || (bool)availObj;
                list.Add(new CloudGpuType
                {
                    Id = DJ.Str(g, "id") ?? "",
                    Label = DJ.Str(g, "label") ?? DJ.Str(g, "id") ?? "GPU",
                    VramGB = vram.HasValue ? (int)vram.Value : 0,
                    PricePerMinute = ppm.HasValue ? (int)ppm.Value : 0,
                    Available = avail
                });
            }
            return list;
        }

        static async Task<HttpRequestMessage> AuthReqAsync(HttpMethod m, string url, object body)
        {
            var r = new HttpRequestMessage(m, url);
            string tok = null;
            try { tok = await DotminiAuth.AccessToken(false); } catch { }
            if (string.IsNullOrEmpty(tok))
            {
                string pk = DotminiPlatformKey.Key;
                if (!string.IsNullOrEmpty(pk) && (pk.StartsWith("mci-live-") || pk.StartsWith("sk-dotmini-live-") || pk.StartsWith("sk-dotmini-ent-")))
                    tok = pk;
            }
            if (!string.IsNullOrEmpty(tok))
                r.Headers.TryAddWithoutValidation("Authorization", "Bearer " + tok);
            if (body != null) r.Content = DJ.Body(body);
            return r;
        }

        public static async Task<List<CloudGpuType>> FetchCatalogAsync()
        {
            try
            {
                var req = await AuthReqAsync(HttpMethod.Get, BaseUrl + "/catalog", null);
                var resp = await DotminiNet.Http.SendAsync(req);
                if (resp.IsSuccessStatusCode)
                {
                    string json = await resp.Content.ReadAsStringAsync();
                    var parsed = ParseCatalogJson(json);
                    if (parsed.Count > 0) return parsed;
                }
            }
            catch { }
            return DefaultCatalog;
        }

        public static async Task<Tuple<int, string>> FetchWalletAsync()
        {
            try
            {
                var req = await AuthReqAsync(HttpMethod.Get, BaseUrl + "/wallet", null);
                var resp = await DotminiNet.Http.SendAsync(req);
                if (resp.IsSuccessStatusCode)
                {
                    var o = DJ.Obj(await resp.Content.ReadAsStringAsync());
                    double? bal = DJ.Num(o, "balance");
                    string cur = DJ.Str(o, "currency") ?? "THB";
                    int minor = bal.HasValue ? (int)bal.Value : 0;
                    Defaults.Set("gpuWalletBalanceSatang", minor);
                    return Tuple.Create(minor, cur);
                }
            }
            catch { }
            return Tuple.Create((int)Defaults.Num("gpuWalletBalanceSatang", 0), "THB");
        }

        // ── wallet top-up & cost guardrails (CloudGPUService.swift) ──
        /// <summary>id, name, amount (THB), badge.</summary>
        public static readonly string[][] TopUpPackages =
        {
            new[] { "gpu_150", "Starter", "150", "" }, new[] { "gpu_500", "Data Scientist", "500", "Popular" },
            new[] { "gpu_1500", "AI Pro Researcher", "1500", "" }, new[] { "gpu_5000", "Enterprise Cluster", "5000", "Team" }
        };
        public static readonly int[] BudgetCaps = { 0, 100, 300, 500, 1000 };
        public static readonly int[] IdleTimeouts = { 0, 15, 30, 60, 120 };
        public static int MaxSessionBudgetThb { get { return (int)Defaults.Num("cloudGPU.maxSessionBudgetTHB", 0); } set { Defaults.Set("cloudGPU.maxSessionBudgetTHB", value); } }
        public static int IdleTimeoutMinutes { get { return (int)Defaults.Num("cloudGPU.idleTimeoutMinutes", 60); } set { Defaults.Set("cloudGPU.idleTimeoutMinutes", value); } }

        /// <summary>Why a running managed session must stop now (budget cap reached / idle timeout), or null.</summary>
        public static string AutoStopReason(int costSatang, int capThb, int idleSeconds, int idleMinutes)
        {
            if (ExceedsBudget(costSatang, capThb)) return "Auto-stopped by Cost Guardrail (reached ฿" + capThb + " session budget cap).";
            if (idleMinutes > 0 && idleSeconds >= idleMinutes * 60) return "Auto-stopped after " + idleMinutes + " min of inactivity.";
            return null;
        }

        /// <summary>POST /wallet/topup with a package id or a custom baht amount (minimum ฿100); returns (checkout URL, error).</summary>
        public static async Task<Tuple<string, string>> TopUpAsync(string packageId, int amountBaht)
        {
            if (packageId == null && amountBaht < 100) return Tuple.Create((string)null, "Minimum top-up is ฿100.");
            try
            {
                var body = packageId != null ? new Dictionary<string, object> { { "packageId", packageId } } : new Dictionary<string, object> { { "amountBaht", amountBaht } };
                var req = await AuthReqAsync(HttpMethod.Post, BaseUrl + "/wallet/topup", body);
                var resp = await DotminiNet.Http.SendAsync(req);
                string text = await resp.Content.ReadAsStringAsync();
                var o = DJ.Obj(text);
                string url = DJ.Str(o, "checkoutURL");
                Uri u;
                if (resp.IsSuccessStatusCode && url != null && Uri.TryCreate(url, UriKind.Absolute, out u) && u.Scheme == Uri.UriSchemeHttps) return Tuple.Create(url, (string)null);
                if ((int)resp.StatusCode == 401) return Tuple.Create((string)null, "Sign in to MicroCode first (Settings → Account & License), then try again.");
                return Tuple.Create((string)null, DJ.Str(o, "error") ?? ("Top-up unavailable (HTTP " + (int)resp.StatusCode + ")."));
            }
            catch (Exception ex) { return Tuple.Create((string)null, "Can't reach the Cloud GPU service: " + ex.Message); }
        }

        public static async Task<Tuple<CloudGpuSession, string>> StartSessionAsync(string gpuId)
        {
            try
            {
                var req = await AuthReqAsync(HttpMethod.Post, BaseUrl + "/sessions", new Dictionary<string, object> { { "gpuId", gpuId } });
                var resp = await DotminiNet.Http.SendAsync(req);
                string body = await resp.Content.ReadAsStringAsync();
                if (!resp.IsSuccessStatusCode)
                    return Tuple.Create((CloudGpuSession)null, DJ.ErrorText(body));
                var o = DJ.Obj(body);
                var s = new CloudGpuSession
                {
                    SessionId = DJ.Str(o, "sessionId") ?? DJ.Str(o, "session_id") ?? "",
                    WssUrl = DJ.Str(o, "wssURL") ?? DJ.Str(o, "wssUrl") ?? DJ.Str(o, "endpoint") ?? "",
                    JupyterToken = DJ.Str(o, "jupyterToken") ?? DJ.Str(o, "jupyter_token") ?? DJ.Str(o, "token") ?? "",
                    GpuLabel = DJ.Str(o, "gpuLabel") ?? DJ.Str(o, "gpu_label") ?? gpuId,
                    PricePerMinute = (int)(DJ.Num(o, "pricePerMinute") ?? DJ.Num(o, "price_per_minute") ?? 0),
                    Status = "running"
                };
                return Tuple.Create(s, "");
            }
            catch (Exception ex) { return Tuple.Create((CloudGpuSession)null, ex.Message); }
        }

        public static async Task<bool> StopSessionAsync(string sessionId)
        {
            if (string.IsNullOrEmpty(sessionId)) return false;
            try
            {
                var req = await AuthReqAsync(HttpMethod.Delete, BaseUrl + "/sessions/" + Uri.EscapeDataString(sessionId), null);
                var resp = await DotminiNet.Http.SendAsync(req);
                return resp.IsSuccessStatusCode;
            }
            catch { return false; }
        }

        public static List<ByoGpuInstance> ParseRunPodJson(string json)
        {
            var list = new List<ByoGpuInstance>();
            var root = DJ.Obj(json);
            var data = DJ.Child(root, "data");
            var myself = DJ.Child(data, "myself");
            var pods = DJ.Arr(myself, "pods");
            if (pods == null) return list;
            for (int i = 0; i < pods.Count; i++)
            {
                var p = pods[i] as Dictionary<string, object>;
                if (p == null) continue;
                string id = DJ.Str(p, "id") ?? "";
                string name = DJ.Str(p, "name") ?? "pod";
                string status = (DJ.Str(p, "desiredStatus") ?? "UNKNOWN").ToUpperInvariant();
                var machine = DJ.Child(p, "machine");
                string gpu = DJ.Str(machine, "gpuDisplayName") ?? "GPU";
                double cost = DJ.Num(p, "costPerHr") ?? 0.0;
                string sshHost = "";
                int sshPort = 22;
                var rt = DJ.Child(p, "runtime");
                var ports = DJ.Arr(rt, "ports");
                if (ports != null)
                {
                    for (int k = 0; k < ports.Count; k++)
                    {
                        var po = ports[k] as Dictionary<string, object>;
                        if (po == null) continue;
                        if ((int)(DJ.Num(po, "privatePort") ?? 0) == 22 && string.Equals(DJ.Str(po, "type"), "tcp", StringComparison.OrdinalIgnoreCase))
                        {
                            sshHost = DJ.Str(po, "ip") ?? "";
                            sshPort = (int)(DJ.Num(po, "publicPort") ?? 22);
                            break;
                        }
                    }
                }
                list.Add(new ByoGpuInstance
                {
                    Provider = "RunPod",
                    Id = id,
                    Label = gpu + " · " + name + " · " + status,
                    GpuName = gpu,
                    Status = status,
                    SshHost = sshHost,
                    SshPort = sshPort,
                    User = "root",
                    CostPerHourUsd = cost,
                    Running = status == "RUNNING"
                });
            }
            return list;
        }

        public static async Task<Tuple<List<ByoGpuInstance>, string>> FetchRunPodAsync(string apiKey)
        {
            if (string.IsNullOrWhiteSpace(apiKey))
                return Tuple.Create(new List<ByoGpuInstance>(), "Enter RunPod API key.");
            try
            {
                var req = new HttpRequestMessage(HttpMethod.Post, "https://api.runpod.io/graphql");
                req.Headers.TryAddWithoutValidation("Authorization", "Bearer " + apiKey.Trim());
                req.Content = DJ.Body(new Dictionary<string, object>
                {
                    { "query", "query{myself{pods{id name desiredStatus costPerHr machine{gpuDisplayName} runtime{ports{ip isIpPublic privatePort publicPort type}}}}}" }
                });
                var resp = await DotminiNet.Http.SendAsync(req);
                string body = await resp.Content.ReadAsStringAsync();
                if (!resp.IsSuccessStatusCode) return Tuple.Create(new List<ByoGpuInstance>(), "HTTP " + (int)resp.StatusCode + ": " + DJ.ErrorText(body));
                return Tuple.Create(ParseRunPodJson(body), "");
            }
            catch (Exception ex) { return Tuple.Create(new List<ByoGpuInstance>(), ex.Message); }
        }

        public static List<ByoGpuInstance> ParseVastJson(string json)
        {
            var list = new List<ByoGpuInstance>();
            var root = DJ.Obj(json);
            var arr = DJ.Arr(root, "instances");
            if (arr == null) return list;
            for (int i = 0; i < arr.Count; i++)
            {
                var inst = arr[i] as Dictionary<string, object>;
                if (inst == null) continue;
                string id = DJ.Str(inst, "id") ?? "";
                string gpu = DJ.Str(inst, "gpu_name") ?? "GPU";
                string status = (DJ.Str(inst, "actual_status") ?? DJ.Str(inst, "cur_state") ?? "unknown").ToUpperInvariant();
                string host = DJ.Str(inst, "ssh_host") ?? "";
                int port = (int)(DJ.Num(inst, "ssh_port") ?? 22);
                double dph = DJ.Num(inst, "dph_total") ?? 0.0;
                list.Add(new ByoGpuInstance
                {
                    Provider = "Vast.ai",
                    Id = id,
                    Label = gpu + " · #" + id + " · " + status,
                    GpuName = gpu,
                    Status = status,
                    SshHost = host,
                    SshPort = port,
                    User = "root",
                    CostPerHourUsd = dph,
                    Running = status == "RUNNING"
                });
            }
            return list;
        }

        public static async Task<Tuple<List<ByoGpuInstance>, string>> FetchVastAsync(string apiKey)
        {
            if (string.IsNullOrWhiteSpace(apiKey))
                return Tuple.Create(new List<ByoGpuInstance>(), "Enter Vast.ai API key.");
            try
            {
                var req = new HttpRequestMessage(HttpMethod.Get, "https://console.vast.ai/api/v0/instances/?owner=me");
                req.Headers.TryAddWithoutValidation("Authorization", "Bearer " + apiKey.Trim());
                var resp = await DotminiNet.Http.SendAsync(req);
                string body = await resp.Content.ReadAsStringAsync();
                if (!resp.IsSuccessStatusCode) return Tuple.Create(new List<ByoGpuInstance>(), "HTTP " + (int)resp.StatusCode + ": " + DJ.ErrorText(body));
                return Tuple.Create(ParseVastJson(body), "");
            }
            catch (Exception ex) { return Tuple.Create(new List<ByoGpuInstance>(), ex.Message); }
        }

        public static string BuildGpuSshCommand(string user, string host, int port, int localJupyterPort, int remoteJupyterPort)
        {
            string u = string.IsNullOrWhiteSpace(user) ? "root" : user.Trim();
            string h = (host ?? "").Trim();
            int p = port > 0 ? port : 22;
            string tunnel = (localJupyterPort > 0 && remoteJupyterPort > 0)
                ? (" -L " + localJupyterPort + ":localhost:" + remoteJupyterPort)
                : "";
            return "ssh " + u + "@" + h + " -p " + p + tunnel;
        }
    }

    public class CloudGpuHubView : Grid, IDisposable
    {
        public void Dispose() { try { if (_meter != null) _meter.Stop(); } catch { } }
        readonly AppState _app;
        int _tab;
        List<CloudGpuType> _catalog = CloudGpuService.DefaultCatalog;
        int _walletSatang;
        string _currency = "THB";
        CloudGpuSession _session;
        string _byoProvider = "RunPod";
        List<ByoGpuInstance> _byoInstances = new List<ByoGpuInstance>();
        readonly Border _header = new Border(), _body = new Border();
        readonly TextBlock _walletLbl;
        TextBox _byoKeyBox, _gitUrlBox, _gitOutBox, _sshHostBox, _sshUserBox, _sshPortBox, _sshOutBox, _topUpBox;
        DateTime _sessionStart;
        string _gpuMessage = "", _topUpMsg = "";
        System.Windows.Threading.DispatcherTimer _meter;

        public CloudGpuHubView() : this(AppState.Shared) { }
        public CloudGpuHubView(AppState app)
        {
            _app = app ?? AppState.Shared;
            var t = Theme.Current;
            Background = t.EditorBackground;
            _walletSatang = (int)Defaults.Num("gpuWalletBalanceSatang", 0);
            _walletLbl = V.T("Wallet: " + CloudGpuService.FormatMoney(_walletSatang, _currency), 12, FontWeights.SemiBold, t.SysGreen);

            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            Children.Add(_header);
            Grid.SetRow(_body, 1);
            Children.Add(_body);

            BuildHeader();
            RenderTab();
            RefreshCloud();
        }

        void BuildHeader()
        {
            _header.Child = StudioUi.Header("bolt.fill", "Cloud GPU Hub", "Dotmini Managed GPUs, RunPod / Vast.ai BYO, Git Ingest & SSH",
                _walletLbl,
                StudioUi.TabBar(new[] { "Dotmini Cloud", "BYO GPU", "Git Ingest", "SSH Custom" }, _tab, delegate(int idx)
                {
                    _tab = idx;
                    BuildHeader();
                    RenderTab();
                }),
                StudioUi.PillButton("Refresh", "arrow.clockwise", false, RefreshCloud));
        }

        async void RefreshCloud()
        {
            try
            {
                _catalog = await CloudGpuService.FetchCatalogAsync();
                var w = await CloudGpuService.FetchWalletAsync();
                _walletSatang = w.Item1;
                _currency = w.Item2;
                _walletLbl.Text = "Wallet: " + CloudGpuService.FormatMoney(_walletSatang, _currency);
                if (_tab == 0) RenderTab();
            }
            catch (Exception ex)
            {
                _walletLbl.Text = "Refresh error: " + ex.Message;
            }
        }

        void RenderTab()
        {
            if (_tab == 0) RenderDotminiTab();
            else if (_tab == 1) RenderByoTab();
            else if (_tab == 2) RenderGitIngestTab();
            else RenderSshCustomTab();
        }

        /// <summary>Per-second session meter: running cost from the per-minute price, budget cap and idle (no input) auto-stop.</summary>
        void StartMeter()
        {
            if (_meter == null)
            {
                _meter = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
                _meter.Tick += async delegate
                {
                    try
                    {
                        var sess = _session;
                        if (sess == null) { _meter.Stop(); return; }
                        int elapsed = (int)(DateTime.Now - _sessionStart).TotalSeconds;
                        int cost = CloudGpuService.EstimateCostSatang(elapsed, sess.PricePerMinute);
                        string reason = CloudGpuService.AutoStopReason(cost, CloudGpuService.MaxSessionBudgetThb, Native.IdleSeconds, CloudGpuService.IdleTimeoutMinutes);
                        if (reason != null)
                        {
                            _meter.Stop();
                            bool ok = await CloudGpuService.StopSessionAsync(sess.SessionId);
                            _gpuMessage = ok ? reason : "GPU stop is not confirmed — retry Stop Session; charges may continue.";
                            if (ok && _session == sess) _session = null;
                            RefreshCloud();
                        }
                        if (_tab == 0) RenderDotminiTab();
                    }
                    catch (Exception ex) { _gpuMessage = "Meter error: " + ex.Message; }
                };
            }
            Unloaded -= StopMeterOnUnload; Unloaded += StopMeterOnUnload;
            _meter.Start();
        }

        void StopMeterOnUnload(object s, RoutedEventArgs e) { if (_meter != null && _session == null) _meter.Stop(); }

        UIElement GuardrailsCard()
        {
            var t = Theme.Current;
            var cap = V.Button(V.Box(V.H(5, V.T("Budget Cap: " + (CloudGpuService.MaxSessionBudgetThb == 0 ? "No Cap" : "฿" + CloudGpuService.MaxSessionBudgetThb.ToString("N0", CultureInfo.InvariantCulture)), 11, FontWeights.Medium, t.Primary), Sym.Icon("chevron.down", 8, t.Secondary)), V.P(8, 4), t.ControlBackground, 5, t.Separator, 1), null);
            cap.MenuItems = () => CloudGpuService.BudgetCaps.Select(c => new MenuItemSpec { Title = c == 0 ? "No Cap" : "฿" + c.ToString("N0", CultureInfo.InvariantCulture), Checked = c == CloudGpuService.MaxSessionBudgetThb, Action = () => { CloudGpuService.MaxSessionBudgetThb = c; RenderDotminiTab(); } }).ToList();
            var idle = V.Button(V.Box(V.H(5, V.T("Idle Stop: " + (CloudGpuService.IdleTimeoutMinutes == 0 ? "Off" : CloudGpuService.IdleTimeoutMinutes + " min"), 11, FontWeights.Medium, t.Primary), Sym.Icon("chevron.down", 8, t.Secondary)), V.P(8, 4), t.ControlBackground, 5, t.Separator, 1), null);
            idle.MenuItems = () => CloudGpuService.IdleTimeouts.Select(m => new MenuItemSpec { Title = m == 0 ? "Off" : m + " min", Checked = m == CloudGpuService.IdleTimeoutMinutes, Action = () => { CloudGpuService.IdleTimeoutMinutes = m; RenderDotminiTab(); } }).ToList();
            var card = V.Box(V.H(12, Sym.Icon("shield.lefthalf.filled", 14, t.SysGreen),
                V.Flex(V.VLead(2, V.T("Cost Guardrails & Auto-Stop", 11.5, FontWeights.SemiBold, t.Primary), V.Wrap(V.T("Automatically terminates managed GPU sessions when the budget cap or idle timeout (no keyboard / mouse input) is reached.", 10.5, FontWeights.Normal, t.Secondary), TextAlignment.Left))),
                cap, idle), V.P(10), t.P(0.03), 8, t.P(0.08), 1);
            card.Margin = new Thickness(0, 0, 0, 12);
            return card;
        }

        UIElement TopUpCard()
        {
            var t = Theme.Current;
            Action<string, int> topUp = async (pkg, amount) =>
            {
                try
                {
                    _topUpMsg = "Opening checkout…"; RenderDotminiTab();
                    var r = await CloudGpuService.TopUpAsync(pkg, amount);
                    if (r.Item1 != null)
                    {
                        string openErr;
                        if (DotminiNet.TryOpenExternalUrl(r.Item1, out openErr)) _topUpMsg = "Opened secure checkout in your browser…";
                        else _topUpMsg = "Could not open the browser: " + openErr;
                    }
                    else _topUpMsg = r.Item2 ?? "Top-up failed.";
                }
                catch (Exception ex) { _topUpMsg = "Top-up error: " + ex.Message; }
                RenderDotminiTab();
            };
            var pkgs = new System.Windows.Controls.Primitives.UniformGrid { Rows = 1 };
            foreach (var p in CloudGpuService.TopUpPackages)
            {
                var pk = p;
                var inner = V.VLead(3, V.H(5, V.T(p[1], 11, FontWeights.SemiBold, t.Primary), p[3].Length > 0 ? V.Box(V.T(p[3], 8.5, FontWeights.Bold, t.Accent), V.P(5, 1), t.A(0.12), 6) : null), V.T("฿" + int.Parse(p[2]).ToString("N0", CultureInfo.InvariantCulture), 15, FontWeights.Bold, t.Primary));
                var b = V.Button(V.Box(inner, V.P(10, 8), t.P(0.04), 8, t.P(0.08), 1), () => topUp(pk[0], 0));
                b.Margin = new Thickness(0, 0, 8, 0);
                pkgs.Children.Add(b);
            }
            string prev = _topUpBox != null ? _topUpBox.Text : "";
            var amountField = StudioUi.InputBox("Amount (e.g. 500)", prev, 120, out _topUpBox);
            var col = V.VLead(8, V.T("Top up GPU wallet", 12, FontWeights.SemiBold, t.Primary), V.Self(pkgs, Cross.Stretch),
                V.T("Custom Top-up (minimum ฿100)", 10.5, FontWeights.Medium, t.Secondary),
                V.H(8, V.T("฿", 12, FontWeights.SemiBold, t.Secondary), amountField, StudioUi.PillButton("Top Up", "creditcard", true, () =>
                {
                    int amt;
                    if (!int.TryParse(_topUpBox.Text.Trim(), out amt) || amt < 100) { _topUpMsg = "Minimum top-up is ฿100."; RenderDotminiTab(); return; }
                    topUp(null, amt);
                })));
            col.Align = Cross.Stretch;
            if (_topUpMsg.Length > 0) col.Children.Add(V.T(_topUpMsg, 10.5, FontWeights.Medium, _topUpMsg.StartsWith("Opened") ? t.SysGreen : t.SysOrange));
            var card = V.Box(col, V.P(12), t.P(0.03), 8, t.P(0.08), 1);
            card.Margin = new Thickness(0, 12, 0, 0);
            return card;
        }

        void RenderDotminiTab()
        {
            var t = Theme.Current;
            var col = new StackPanel { Margin = V.P(14) };
            col.Children.Add(GuardrailsCard());
            if (_gpuMessage.Length > 0) col.Children.Add(V.Box(V.T(_gpuMessage, 11, FontWeights.Medium, t.SysOrange), V.P(0, 0, 0, 10), null, 0));

            if (_session != null)
            {
                int elapsed = (int)(DateTime.Now - _sessionStart).TotalSeconds;
                int cost = CloudGpuService.EstimateCostSatang(elapsed, _session.PricePerMinute);
                col.Children.Add(V.Box(V.T(string.Format(CultureInfo.InvariantCulture, "Running {0}:{1:00}:{2:00} · {3} so far", elapsed / 3600, elapsed / 60 % 60, elapsed % 60, CloudGpuService.FormatMoney(cost, _currency)), 11.5, FontWeights.SemiBold, t.SysGreen), V.P(0, 0, 0, 6), null, 0));
                var sessCard = V.Box(
                    V.H(8,
                        V.Dot(10, t.SysGreen),
                        V.Flex(V.VLead(2,
                            V.T("Active Session: " + _session.GpuLabel + " (" + _session.SessionId + ")", 12.5, FontWeights.SemiBold, t.Primary),
                            V.Mono("Endpoint: " + _session.WssUrl, 10.5, FontWeights.Normal, t.Secondary))),
                        StudioUi.PillButton("Stop Session", "stop.fill", true, async delegate
                        {
                            try
                            {
                                var sess = _session;
                                if (sess == null) return;
                                await CloudGpuService.StopSessionAsync(sess.SessionId);
                                if (_session == sess) _session = null;
                                RenderDotminiTab();
                            }
                            catch (Exception ex) { _gpuMessage = "Stop failed: " + ex.Message; RenderDotminiTab(); }
                        })),
                    V.P(12, 10), t.Op(t.SysGreen, 0.12), 8, t.SysGreen, 1);
                sessCard.Margin = new Thickness(0, 0, 0, 12);
                col.Children.Add(sessCard);
            }

            for (int i = 0; i < _catalog.Count; i++)
            {
                var gpu = _catalog[i];
                int estMins = CloudGpuService.EstimateSessionMinutes(_walletSatang, gpu.PricePerMinute);
                var card = V.Box(
                    V.H(10,
                        Sym.Icon("memorychip", 18, t.Accent),
                        V.Flex(V.VLead(2,
                            V.T(gpu.Label, 13, FontWeights.SemiBold, t.Primary),
                            V.T(gpu.VramGB + " GB VRAM · " + gpu.PricePerHourText + " (" + gpu.PricePerMinText + ")" +
                                (estMins > 0 ? (" · ~" + estMins + " min with current wallet") : ""), 11, FontWeights.Normal, t.Secondary))),
                        StudioUi.PillButton(gpu.Available ? "Launch GPU" : "Unavailable", "play.fill", gpu.Available, async delegate
                        {
                            try
                            {
                                if (!gpu.Available) return;
                                var started = await CloudGpuService.StartSessionAsync(gpu.Id);
                                if (started.Item1 != null)
                                {
                                    _session = started.Item1;
                                    if (_session.PricePerMinute <= 0) _session.PricePerMinute = gpu.PricePerMinute;
                                    _sessionStart = DateTime.Now; _gpuMessage = "";
                                    StartMeter();
                                    RenderDotminiTab();
                                }
                                else
                                {
                                    _walletLbl.Text = "Launch: " + (string.IsNullOrEmpty(started.Item2) ? "Sign in & top up GPU wallet" : started.Item2);
                                }
                            }
                            catch (Exception ex) { _walletLbl.Text = "Launch error: " + ex.Message; }
                        })),
                    V.P(12, 10), t.ElevatedBackground, 8, t.Separator, 1);
                card.Margin = new Thickness(0, 0, 0, 8);
                col.Children.Add(card);
            }
            col.Children.Add(TopUpCard());
            _body.Child = StudioUi.Scroller(col);
        }

        void RenderByoTab()
        {
            var t = Theme.Current;
            string savedKey = Dpapi.Unprotect(Defaults.Str("byo_gpu_key_" + _byoProvider, null)) ?? "";
            var keyBorder = StudioUi.InputBox(_byoProvider + " API Key...", _byoKeyBox != null ? _byoKeyBox.Text : savedKey, 260, out _byoKeyBox);
            var listPanel = new StackPanel();
            for (int i = 0; i < _byoInstances.Count; i++)
            {
                var inst = _byoInstances[i];
                var card = V.Box(
                    V.H(8,
                        V.Dot(9, inst.Running ? t.SysGreen : t.SysGray),
                        V.Flex(V.VLead(2,
                            V.T(inst.Label, 12, FontWeights.SemiBold, t.Primary),
                            V.Mono(CloudGpuService.BuildGpuSshCommand(inst.User, inst.SshHost, inst.SshPort, 8888, 8888), 10.5, FontWeights.Normal, t.Secondary)))),
                    V.P(10, 7), t.ElevatedBackground, 6, t.Separator, 1);
                card.Margin = new Thickness(0, 0, 0, 6);
                listPanel.Children.Add(card);
            }

            var col = V.VLead(10,
                V.H(6,
                    StudioUi.PillButton("RunPod", null, _byoProvider == "RunPod", delegate { _byoProvider = "RunPod"; RenderByoTab(); }),
                    StudioUi.PillButton("Vast.ai", null, _byoProvider == "Vast.ai", delegate { _byoProvider = "Vast.ai"; RenderByoTab(); }),
                    V.Flex(keyBorder),
                    StudioUi.PillButton("Fetch Instances", "arrow.clockwise", true, async delegate
                    {
                        try
                        {
                            string k = _byoKeyBox.Text.Trim();
                            if (!string.IsNullOrEmpty(k)) Defaults.Set("byo_gpu_key_" + _byoProvider, Dpapi.Protect(k));
                            var r = _byoProvider == "RunPod"
                                ? await CloudGpuService.FetchRunPodAsync(k)
                                : await CloudGpuService.FetchVastAsync(k);
                            _byoInstances = r.Item1;
                            if (!string.IsNullOrEmpty(r.Item2)) _walletLbl.Text = r.Item2;
                            RenderByoTab();
                        }
                        catch (Exception ex) { _walletLbl.Text = "Fetch error: " + ex.Message; }
                    })),
                listPanel);
            col.Margin = V.P(14);
            _body.Child = StudioUi.Scroller(col);
        }

        void RenderGitIngestTab()
        {
            var urlBorder = StudioUi.InputBox("Git repository URL (https://github.com/owner/repo.git)", _gitUrlBox != null ? _gitUrlBox.Text : "", 300, out _gitUrlBox);
            if (_gitOutBox == null) { _gitOutBox = StudioUi.MultiLineEditor("", true, true); _gitOutBox.Height = 280; }

            var col = V.VLead(10,
                V.H(8, V.Flex(urlBorder),
                    StudioUi.PillButton("Inspect Refs", "magnifyingglass", false, delegate
                    {
                        string u = _gitUrlBox.Text.Trim();
                        if (string.IsNullOrEmpty(u) || u.StartsWith("-")) { _gitOutBox.Text = "Invalid Git repository URL."; return; }
                        _gitOutBox.Text = "Running git ls-remote " + u + "...";
                        Task.Run(delegate
                        {
                            var r = StudioProcess.RunArgs("git", new[] { "ls-remote", "--heads", "--", u }, null, 20000, null);
                            Dispatcher.BeginInvoke(new Action(delegate { _gitOutBox.Text = r.Combined; }));
                        });
                    }),
                    StudioUi.PillButton("Clone to Workspace", "arrow.down.circle", true, delegate
                    {
                        string u = _gitUrlBox.Text.Trim();
                        if (string.IsNullOrEmpty(u) || u.StartsWith("-")) { _gitOutBox.Text = "Invalid Git repository URL."; return; }
                        string ws = _app.WorkspaceFolder ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
                        _gitOutBox.Text = "Cloning " + u + " into " + ws + "...";
                        Task.Run(delegate
                        {
                            var r = StudioProcess.RunArgs("git", new[] { "clone", "--depth", "1", "--", u }, ws, 60000, null);
                            Dispatcher.BeginInvoke(new Action(delegate { _gitOutBox.Text = r.Combined; }));
                        });
                    })),
                _gitOutBox);
            col.Margin = V.P(14);
            _body.Child = StudioUi.Scroller(col);
        }

        void RenderSshCustomTab()
        {
            var hb = StudioUi.InputBox("GPU Host / IP", _sshHostBox != null ? _sshHostBox.Text : "", 200, out _sshHostBox);
            var ub = StudioUi.InputBox("User", _sshUserBox != null ? _sshUserBox.Text : "root", 100, out _sshUserBox);
            var pb = StudioUi.InputBox("Port", _sshPortBox != null ? _sshPortBox.Text : "22", 70, out _sshPortBox);
            if (_sshOutBox == null) { _sshOutBox = StudioUi.MultiLineEditor("", true, true); _sshOutBox.Height = 240; }

            var col = V.VLead(10,
                V.H(8, V.Flex(hb), ub, pb,
                    StudioUi.PillButton("Test nvidia-smi", "play.fill", true, delegate
                    {
                        int pt = 22;
                        int.TryParse(_sshPortBox.Text, out pt);
                        var prof = new SSHConfigProfile { Name = _sshHostBox.Text.Trim(), HostName = _sshHostBox.Text.Trim(), User = _sshUserBox.Text.Trim(), Port = pt > 0 ? pt : 22 };
                        _sshOutBox.Text = "$ " + CloudGpuService.BuildGpuSshCommand(prof.User, prof.HostName, prof.Port, 8888, 8888) + "\nRunning nvidia-smi...\n";
                        Task.Run(delegate
                        {
                            var r = RemoteWorkspaceManager.RunCommand(prof, "nvidia-smi || uname -a", 15000);
                            Dispatcher.BeginInvoke(new Action(delegate { _sshOutBox.AppendText(r.Combined); }));
                        });
                    })),
                _sshOutBox);
            col.Margin = V.P(14);
            _body.Child = StudioUi.Scroller(col);
        }
    }

    // ═════════════════════════════════════════════════════════════════════════════
    // 10. STUDIO DISPATCH FACTORY
    // ═════════════════════════════════════════════════════════════════════════════

    public static class StudioFactory
    {
        public static UIElement Create(EditorMode mode, AppState app)
        {
            switch (mode)
            {
                case EditorMode.Science: return new ScienceStudioView(app);
                case EditorMode.RemoteX: return new RemoteXStudioView(app);
                case EditorMode.Scenario: return new ScenarioStudioView(app);
                case EditorMode.Embedded: return new EmbeddedStudioView(app);
                case EditorMode.Extensions: return new ExtensionStudioView(app);
                default: return null;
            }
        }

        public static UIElement CreateByName(string name, AppState app)
        {
            switch ((name ?? "").Trim())
            {
                case "Science Mode": return new ScienceStudioView(app);
                case "Remote Explorer": return new RemoteXStudioView(app);
                case "Scenario": return new ScenarioStudioView(app);
                case "Embed & IoT Studio": return new EmbeddedStudioView(app);
                case "Extension Studio": return new ExtensionStudioView(app);
                case "Database Studio": return new DatabaseStudioView(app);
                case "Container Studio": return new ContainerStudioView(app);
                case "CI/CD Pipelines": return new CiCdPipelineView(app);
                case "Cloud GPU Hub": return new CloudGpuHubView(app);
                default: return null;
            }
        }

        public static void ShowWindow(string name, AppState app)
        {
            var t = Theme.Current;
            var view = CreateByName(name, app ?? AppState.Shared) ?? new StudioPlaceholder(name, "square.grid.2x2");
            var w = new Window
            {
                Title = name,
                Width = 1020,
                Height = 680,
                Owner = Application.Current != null ? Application.Current.MainWindow : null,
                WindowStartupLocation = WindowStartupLocation.CenterOwner,
                Background = t.WorkspaceBackground,
                FontFamily = UIFonts.UI,
                Content = view
            };
            w.SourceInitialized += delegate { Native.StyleWindow(w, t.IsDark); };
            w.Show();
        }
    }
}

