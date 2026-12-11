// Bottom panel PROBLEMS and ANALYSIS tabs (WorkspaceEditorAndDebugViews.swift problemsTabView / CodeAnalysisPanel.swift).
// PROBLEMS lists LSP diagnostics (every running language server) plus compiler errors and warnings found in the build / run
// output, errors first, then by file and line; a click opens the file at that line. ANALYSIS runs the CodeAnalyzer static
// metrics on the current file (quality score, strengths, weaknesses, recommendations).
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public class Problem
    {
        public string FilePath = "", Message = "", Severity = "error", Source = "", Code = "";
        /// <summary>1-based.</summary>
        public int Line = 1, Column = 1;
        public string FileName { get { int i = Math.Max(FilePath.LastIndexOf('\\'), FilePath.LastIndexOf('/')); return i >= 0 ? FilePath.Substring(i + 1) : FilePath; } }
        public bool IsError { get { return Severity == "error"; } }
    }

    /// <summary>Compiler / linter lines in build output: MSBuild & csc & tsc "file(line,col): error CODE: msg" and GCC / Clang / Go /
    /// ESLint-unix / Swift "file:line:col: error: msg".</summary>
    public static class BuildProblems
    {
        static readonly Regex MsBuild = new Regex(@"^\s*(?<file>[^\r\n:(][^\r\n(]*?|[A-Za-z]:[^\r\n(]*?)\((?<line>\d+)(?:,(?<col>\d+))?(?:,\d+,\d+)?\)\s*:\s*(?<sev>error|warning|info)\s*(?<code>[A-Za-z]+\d+)?\s*:\s*(?<msg>.+?)\s*(?:\[[^\]]*\])?\s*$", RegexOptions.IgnoreCase | RegexOptions.Multiline);
        static readonly Regex Gnu = new Regex(@"^\s*(?<file>(?:[A-Za-z]:)?[^\r\n:]+?):(?<line>\d+):(?:(?<col>\d+):)?\s*(?:fatal\s+)?(?<sev>error|warning|note|info)\s*(?:\[(?<code>[^\]]+)\])?\s*:\s*(?<msg>.+?)\s*$", RegexOptions.IgnoreCase | RegexOptions.Multiline);

        public static List<Problem> Parse(string output)
        {
            var list = new List<Problem>();
            if (string.IsNullOrEmpty(output)) return list;
            var seen = new HashSet<string>();
            foreach (var re in new[] { MsBuild, Gnu })
                foreach (Match m in re.Matches(output))
                {
                    string sev = m.Groups["sev"].Value.ToLowerInvariant();
                    var p = new Problem
                    {
                        FilePath = m.Groups["file"].Value.Trim(),
                        Line = Math.Max(1, ParseInt(m.Groups["line"].Value, 1)),
                        Column = Math.Max(1, ParseInt(m.Groups["col"].Value, 1)),
                        Severity = sev == "error" ? "error" : sev == "warning" ? "warning" : "info",
                        Code = m.Groups["code"].Value,
                        Message = m.Groups["msg"].Value.Trim(),
                        Source = "build"
                    };
                    if (p.FilePath.Length == 0 || p.Message.Length == 0) continue;
                    string key = p.FilePath.ToLowerInvariant() + ":" + p.Line + ":" + p.Column + ":" + p.Message;
                    if (seen.Add(key)) list.Add(p);
                }
            return list;
        }

        static int ParseInt(string s, int fallback) { int v; return int.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out v) ? v : fallback; }

        static int Rank(string severity) { return severity == "error" ? 1 : severity == "warning" ? 2 : 3; }

        /// <summary>allDiagnostics ordering: severity, then file name, then line.</summary>
        public static List<Problem> Sorted(IEnumerable<Problem> items)
        {
            return items.OrderBy(p => Rank(p.Severity)).ThenBy(p => p.FileName, StringComparer.Ordinal).ThenBy(p => p.Line).ToList();
        }
    }

    /// <summary>PROBLEMS data: LSP diagnostics + build output (until the output is cleared or PROBLEMS ▸ Clear).</summary>
    public static class ProblemStore
    {
        static string _clearedOutput;

        public static List<Problem> All(AppState app)
        {
            var items = new List<Problem>();
            try
            {
                foreach (var d in LspManager.Shared.AllDiagnostics())
                    items.Add(new Problem { FilePath = d.FilePath ?? "", Message = d.Message ?? "", Severity = d.Severity ?? "error", Source = d.Source ?? "", Code = d.Code ?? "", Line = d.StartLine + 1, Column = d.StartColumn + 1 });
            }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine("problems: lsp " + ex.Message); }
            string output = app != null ? app.ConsoleOutput ?? "" : "";
            if (output != _clearedOutput)
            {
                if (output.Length > 200000) output = output.Substring(output.Length - 200000); // the recent build is what matters
                string ws = app != null ? app.WorkspaceFolder : null;
                foreach (var p in BuildProblems.Parse(output))
                {
                    if (ws != null && !System.IO.Path.IsPathRooted(p.FilePath)) { try { p.FilePath = System.IO.Path.GetFullPath(System.IO.Path.Combine(ws, p.FilePath)); } catch (Exception) { } }
                    items.Add(p);
                }
            }
            return BuildProblems.Sorted(items);
        }

        public static void Clear(AppState app)
        {
            _clearedOutput = app != null ? app.ConsoleOutput ?? "" : "";
            try { LspManager.Shared.ClearDiagnostics(); } catch (Exception ex) { System.Diagnostics.Debug.WriteLine("problems: clear " + ex.Message); }
        }
    }

    public class ProblemsView : Border
    {
        readonly AppState _app;
        public ProblemsView(AppState app) { _app = app; Render(); }

        public void Render()
        {
            var t = Theme.Current;
            var items = ProblemStore.All(_app);
            if (items.Count == 0)
            {
                Child = V.Vs(8, V.Sp(), Sym.Icon("checkmark.seal.fill", 22, t.Op(t.SysGreen, 0.75)), V.T("No problems detected in workspace", 12, FontWeights.Medium, t.Secondary), V.Sp());
                return;
            }
            // ScrollView + LazyVStack: an ItemsControl on a virtualizing panel lays out only the visible rows
            var list = new ItemsControl { Focusable = false };
            var sv = new FrameworkElementFactory(typeof(ScrollViewer));
            sv.SetValue(ScrollViewer.CanContentScrollProperty, true);
            sv.SetValue(ScrollViewer.HorizontalScrollBarVisibilityProperty, ScrollBarVisibility.Disabled);
            sv.SetValue(ScrollViewer.VerticalScrollBarVisibilityProperty, ScrollBarVisibility.Auto);
            sv.AppendChild(new FrameworkElementFactory(typeof(ItemsPresenter)));
            list.Template = new ControlTemplate(typeof(ItemsControl)) { VisualTree = sv };
            list.ItemsPanel = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(VirtualizingStackPanel)));
            VirtualizingPanel.SetIsVirtualizing(list, true);
            VirtualizingPanel.SetScrollUnit(list, ScrollUnit.Pixel);
            foreach (var p in items)
            {
                var item = p;
                var msg = V.T(p.Message.Replace("\r", "").Replace("\n", " "), 11.5, FontWeights.Normal, t.Primary);
                msg.TextTrimming = TextTrimming.CharacterEllipsis;
                var where = V.Mono(p.FileName + ":" + p.Line + ":" + p.Column, 10.5, FontWeights.Normal, t.Secondary);
                var row = V.H(8, Sym.Icon(p.IsError ? "xmark.octagon.fill" : "exclamationmark.triangle.fill", 11, p.IsError ? t.SysRed : t.SysOrange), V.Shrink(msg), V.Sp(), where);
                var b = V.Button(V.Box(row, V.P(12, 6), Brushes.Transparent, 0), () => Open(item));
                b.ToolTip = p.FilePath + (p.Source.Length > 0 ? "  (" + p.Source + (p.Code.Length > 0 ? " " + p.Code : "") + ")" : "");
                b.OnState = x => ((Border)x.Child).Background = x.IsHover ? t.P(0.05) : Brushes.Transparent;
                var cell = new Border { Child = b, BorderBrush = t.P(0.06), BorderThickness = new Thickness(0, 0, 0, 1) };
                list.Items.Add(cell);
            }
            Child = list;
        }

        void Open(Problem p)
        {
            if (string.IsNullOrEmpty(p.FilePath) || !File.Exists(p.FilePath)) return;
            _app.LoadFile(p.FilePath);
            var line = p.Line;
            Dispatcher.BeginInvoke(new Action(() =>
            {
                var main = Application.Current != null ? Application.Current.MainWindow : null;
                var area = main != null ? FindArea(main) : null;
                if (area != null && area.ActiveEditor != null) area.ActiveEditor.GoToLine(line - 1);
            }), System.Windows.Threading.DispatcherPriority.Background);
        }

        static EditorArea FindArea(DependencyObject root)
        {
            var a = root as EditorArea;
            if (a != null) return a;
            int n = VisualTreeHelper.GetChildrenCount(root);
            for (int i = 0; i < n; i++) { var f = FindArea(VisualTreeHelper.GetChild(root, i)); if (f != null) return f; }
            return null;
        }
    }

    // ── ANALYSIS (CodeAnalysisPanel + CodeAnalyzer) ─────────────────────────────

    public class CodeSmell { public string Type, Message, Severity; public int Line; }

    public class CodeMetrics
    {
        public int Complexity, LinesOfCode, Functions, Classes;
        public List<CodeSmell> CodeSmells = new List<CodeSmell>();
    }

    public class AnalysisItem { public string Title, Description; }

    public class AnalysisReport
    {
        public int QualityScore;
        public string Summary = "";
        public List<AnalysisItem> Strengths = new List<AnalysisItem>(), Weaknesses = new List<AnalysisItem>(), Recommendations = new List<AnalysisItem>();
        public string QualityGrade
        {
            get { int s = QualityScore; return s >= 90 ? "A+" : s >= 80 ? "A" : s >= 70 ? "B" : s >= 60 ? "C" : s >= 50 ? "D" : "F"; }
        }
    }

    /// <summary>CodeAnalyzer.analyzeComplexity (keyword / line heuristics, same rules as macOS).</summary>
    public static class CodeAnalyzer
    {
        static readonly Regex MagicNumber = new Regex(@"\b\d{3,}\b");

        static string[] Lines(string code) { return (code ?? "").Replace("\r\n", "\n").Replace('\r', '\n').Split('\n'); }

        public static CodeMetrics Analyze(string code, string language)
        {
            var lines = Lines(code);
            string lang = (language ?? "").ToLowerInvariant();
            var m = new CodeMetrics { LinesOfCode = lines.Count(l => l.Trim(' ', '\t').Length > 0) };
            string[] keywords;
            switch (lang)
            {
                case "swift": case "objc": keywords = new[] { "if", "else", "for", "while", "case", "catch", "guard", "??" }; break;
                case "python": keywords = new[] { "if", "elif", "else", "for", "while", "except", "and", "or" }; break;
                case "javascript": case "typescript": keywords = new[] { "if", "else", "for", "while", "case", "catch", "&&", "||", "?" }; break;
                default: keywords = new[] { "if", "else", "for", "while", "case", "catch" }; break;
            }
            m.Complexity = 1;
            foreach (var line in lines) foreach (var k in keywords) if (line.Contains(k)) m.Complexity++;
            foreach (var line in lines)
            {
                bool fn;
                switch (lang)
                {
                    case "swift": fn = line.Contains("func "); break;
                    case "python": fn = line.Contains("def "); break;
                    case "javascript": case "typescript": fn = line.Contains("function ") || line.Contains("const ") && line.Contains("=>"); break;
                    default: fn = line.Contains("function") || line.Contains("def") || line.Contains("func"); break;
                }
                if (fn) m.Functions++;
                if (line.Contains("class ") || line.Contains("struct ")) m.Classes++;
            }
            for (int i = 0; i < lines.Length; i++)
            {
                string line = lines[i], trimmed = line.Trim(' ', '\t');
                int n = i + 1;
                if (line.Length > 120) m.CodeSmells.Add(new CodeSmell { Type = "Long Line", Line = n, Message = "Line exceeds 120 characters", Severity = "warning" });
                if (trimmed.Contains("TODO") || trimmed.Contains("FIXME")) m.CodeSmells.Add(new CodeSmell { Type = "TODO/FIXME", Line = n, Message = "Unresolved TODO or FIXME comment", Severity = "info" });
                if (MagicNumber.IsMatch(trimmed)) m.CodeSmells.Add(new CodeSmell { Type = "Magic Number", Line = n, Message = "Consider extracting magic number to constant", Severity = "warning" });
                int indent = 0; while (indent < line.Length && (line[indent] == ' ' || line[indent] == '\t')) indent++;
                if (indent > 16) m.CodeSmells.Add(new CodeSmell { Type = "Deep Nesting", Line = n, Message = "Deep nesting detected - consider refactoring", Severity = "warning" });
            }
            return m;
        }

        /// <summary>CodeAnalysisPanel.analyzeCode: score and findings from the metrics.</summary>
        public static AnalysisReport Report(string fileName, CodeMetrics r)
        {
            int smellPenalty = Math.Min(45, r.CodeSmells.Count * 5);
            int complexityPenalty = Math.Max(0, (r.Complexity - 15) * 2);
            var rep = new AnalysisReport { QualityScore = Math.Max(20, Math.Min(100, 100 - smellPenalty - complexityPenalty)) };
            if (r.Complexity <= 15) rep.Strengths.Add(new AnalysisItem { Title = "Low Cyclomatic Complexity", Description = "Control flow complexity (" + r.Complexity + ") is clean and maintainable." });
            if (r.CodeSmells.Count == 0) rep.Strengths.Add(new AnalysisItem { Title = "Clean Code Structure", Description = "No code smells or structural warnings detected across " + r.LinesOfCode + " LOC." });
            if (r.Functions > 0) rep.Strengths.Add(new AnalysisItem { Title = "Modular Decomposition", Description = "Organized into " + r.Functions + " function(s) and " + r.Classes + " type(s)." });
            foreach (var s in r.CodeSmells) rep.Weaknesses.Add(new AnalysisItem { Title = s.Type + " (Line " + s.Line + ")", Description = s.Message });
            if (r.Complexity > 20) rep.Recommendations.Add(new AnalysisItem { Title = "Reduce Cyclomatic Complexity", Description = "Extract deeply nested branches or switch statements into helper functions." });
            if (r.CodeSmells.Count > 0) rep.Recommendations.Add(new AnalysisItem { Title = "Resolve Static Code Smells", Description = "Address " + r.CodeSmells.Count + " flagged line(s) to improve readability and maintainability." });
            rep.Summary = "Static analysis of " + fileName + " (" + r.LinesOfCode + " LOC, complexity " + r.Complexity + ", " + r.Functions + " functions, " + r.CodeSmells.Count + " findings).";
            return rep;
        }
    }

    public class AnalysisView : Border
    {
        readonly AppState _app;
        int _tab; // 0 Overview, 1 Details
        CodeMetrics _metrics;
        AnalysisReport _report;
        bool _analyzing;

        public AnalysisView(AppState app) { _app = app; Render(); }

        static Color ScoreColor(int s) { return s >= 80 ? Color.FromRgb(52, 199, 89) : s >= 60 ? Color.FromRgb(255, 214, 10) : s >= 40 ? Color.FromRgb(255, 159, 10) : Color.FromRgb(255, 69, 58); }

        public void Render()
        {
            var t = Theme.Current;
            var tabs = V.H(0);
            string[] names = { "Overview", "Details" };
            string[] icons = { "chart.bar", "list.bullet" };
            for (int i = 0; i < names.Length; i++)
            {
                int idx = i;
                bool sel = _tab == i;
                tabs.Children.Add(V.Button(V.Box(V.H(6, Sym.Icon(icons[i], 10, sel ? t.Accent : t.Secondary), V.T(names[i], 11, sel ? FontWeights.SemiBold : FontWeights.Medium, sel ? t.Primary : t.Secondary)), V.P(12, 6), sel ? t.A(0.12) : Brushes.Transparent, 0), () => { _tab = idx; Render(); }));
            }
            var right = V.H(8);
            if (_analyzing) right.Children.Add(V.H(6, new Spinner(11, t.Secondary), V.T("Analyzing...", 11, FontWeights.Normal, t.Secondary)));
            bool canRun = _app.CurrentFile != null && !_analyzing;
            var run = V.Button(V.Box(V.T("Analyze", 11, FontWeights.SemiBold, Brushes.White), V.P(10, 3), canRun ? t.Accent : t.A(0.4), 5), () => { if (canRun) Analyze(); });
            right.Children.Add(run);
            var bar = V.H(6, tabs, V.Sp(), V.Box(right, V.P(0, 0, 10, 0), null, 0));
            var content = V.VLead(16); content.Align = Cross.Stretch;
            if (_report == null)
                content.Children.Add(V.Vs(12, Sym.Icon("checkmark.shield", 26, t.Secondary), V.T("Ready to analyze code", 12, FontWeights.Medium, t.Secondary)));
            else if (_tab == 0) Overview(content);
            else Details(content);
            var scroller = new ScrollViewer { Content = V.Box(content, V.P(16), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            var root = new DockPanel();
            var top = V.Box(bar, V.P(0), null, 0);
            DockPanel.SetDock(top, Dock.Top);
            root.Children.Add(top);
            root.Children.Add(scroller);
            Child = root;
        }

        void Overview(Stack content)
        {
            var t = Theme.Current;
            var r = _report;
            Color c = ScoreColor(r.QualityScore);
            double size = 64, stroke = 8, radius = (size - stroke) / 2;
            var ring = new Grid { Width = size, Height = size };
            ring.Children.Add(new Ellipse { Stroke = Theme.B(Theme.WithAlpha(c, 0.2)), StrokeThickness = stroke, Margin = new Thickness(0) });
            double frac = Math.Max(0.001, Math.Min(0.999, r.QualityScore / 100.0)), angle = frac * 2 * Math.PI;
            var end = new Point(size / 2 + radius * Math.Sin(angle), size / 2 - radius * Math.Cos(angle));
            var fig = new PathFigure { StartPoint = new Point(size / 2, stroke / 2) };
            fig.Segments.Add(new ArcSegment(end, new Size(radius, radius), 0, frac > 0.5, SweepDirection.Clockwise, true));
            var geo = new PathGeometry(); geo.Figures.Add(fig);
            ring.Children.Add(new System.Windows.Shapes.Path { Data = geo, Stroke = Theme.B(c), StrokeThickness = stroke, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round });
            var score = V.T(r.QualityScore.ToString(CultureInfo.InvariantCulture), 18, FontWeights.Bold, Theme.B(c));
            score.HorizontalAlignment = HorizontalAlignment.Center; score.VerticalAlignment = VerticalAlignment.Center;
            ring.Children.Add(score);
            var summary = V.Wrap(V.T(r.Summary, 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left);
            summary.MaxHeight = 52;
            content.Children.Add(V.H(20, ring, V.Flex(V.VLead(4, V.T(r.QualityGrade, 20, FontWeights.Bold, t.Primary), summary))));
            Func<string, int, Color, UIElement> stat = (title, count, col) => V.Flex(V.Box(V.Vs(4, V.T(count.ToString(CultureInfo.InvariantCulture), 18, FontWeights.Bold, Theme.B(col)), V.T(title, 10.5, FontWeights.Medium, t.Secondary)), V.P(10, 8), Theme.B(Theme.WithAlpha(col, 0.1)), 8));
            content.Children.Add(V.Self(V.H(12, stat("Strengths", r.Strengths.Count, Color.FromRgb(52, 199, 89)), stat("Weaknesses", r.Weaknesses.Count, Color.FromRgb(255, 159, 10)), stat("Security", 0, Color.FromRgb(52, 199, 89))), Cross.Stretch));
            if (_metrics != null)
                content.Children.Add(V.Self(V.H(12, stat("LOC", _metrics.LinesOfCode, Color.FromRgb(10, 132, 255)), stat("Complexity", _metrics.Complexity, Color.FromRgb(255, 159, 10))), Cross.Stretch));
        }

        void Details(Stack content)
        {
            var t = Theme.Current;
            Action<string, List<AnalysisItem>> section = (title, items) =>
            {
                if (items.Count == 0) return;
                content.Children.Add(V.T(title, 13, FontWeights.SemiBold, t.Primary));
                foreach (var it in items)
                    content.Children.Add(V.Self(V.H(8, V.Self(V.Dot(5, t.Accent), Cross.Start), V.Flex(V.VLead(2, V.T(it.Title, 11, FontWeights.Bold, t.Primary), V.Wrap(V.T(it.Description, 11, FontWeights.Normal, t.Secondary), TextAlignment.Left)))), Cross.Stretch));
            };
            section("Strengths", _report.Strengths);
            section("Weaknesses", _report.Weaknesses);
            section("Recommendations", _report.Recommendations);
        }

        void Analyze()
        {
            var file = _app.CurrentFile;
            if (file == null || _analyzing) return;
            _analyzing = true;
            Render();
            string code = file.Content ?? "", lang = file.Language ?? "", name = file.Name ?? "";
            Task.Run(() => { var m = CodeAnalyzer.Analyze(code, lang); return Tuple.Create(m, CodeAnalyzer.Report(name, m)); }).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
            {
                _analyzing = false;
                if (!tk.IsFaulted) { _metrics = tk.Result.Item1; _report = tk.Result.Item2; }
                Render();
            })));
        }
    }
}
