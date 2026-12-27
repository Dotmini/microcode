// Mode surfaces reachable from "More Mode": routes Playground, Cell Mode, API Studio, Web Browser, Science, Scenario, RemoteX, Embedded, Extension Studio, Database, Container, and CI/CD via Studios.cs.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using MicroCode.Core;
using MicroCode.Editor;
using MicroCode.UI;

namespace MicroCode.Views
{
    public static class ModeViews
    {
        public static UIElement Create(EditorMode mode, AppState app)
        {
            if (mode == EditorMode.Playground) return new PlaygroundView(app);
            if (mode == EditorMode.Notebook) return new NotebookView(app);
            if (mode == EditorMode.ApiClient) return new ApiStudioView(app);
            if (mode == EditorMode.Browser) return new IdeBrowserView(app);
            var studio = StudioFactory.Create(mode, app);
            if (studio != null) return studio;
            return new StudioPlaceholder(EditorModeInfo.DisplayName(mode), EditorModeInfo.Icon(mode));
        }

        public static void ShowStudio(string name)
        {
            StudioFactory.ShowWindow(name, AppState.Shared);
        }
    }

    public class StudioPlaceholder : Grid
    {
        public StudioPlaceholder(string name, string icon)
        {
            var t = Theme.Current;
            Background = t.EditorBackground;
            Children.Add(V.Vs(10, V.Sp(), Sym.Icon(icon, 34, t.P(0.85)), V.T(name, 20, FontWeights.SemiBold, t.Primary),
                V.T("This studio is being ported to the Windows build.", 12.5, FontWeights.Normal, t.Secondary), V.Sp()));
        }
    }

    /// <summary>PlaygroundDataFile + insertFilePath (PlaygroundView.swift): data files copied next to the playground and the
    /// per-language line that binds their path to a variable.</summary>
    public static class PlaygroundData
    {
        public static string VariableName(string fileName)
        {
            return (fileName ?? "").Replace(".", "_").Replace(" ", "_").Replace("-", "_");
        }

        public static string PathCode(string language, string fileName, string path)
        {
            string v = VariableName(fileName);
            string fwd = path.Replace("\\", "/");
            switch (language)
            {
                case "python": return v + " = r'" + path + "'\n";
                case "javascript": case "typescript": return "const " + v + " = '" + fwd + "';\n";
                case "swift": return "let " + v + " = URL(fileURLWithPath: \"" + fwd + "\")\n";
                case "rust": return "let " + v + " = std::path::Path::new(\"" + fwd + "\");\n";
                case "go": return v + " := \"" + fwd + "\"\n";
                case "r": return v + " <- \"" + fwd + "\"\n";
                case "julia": return v + " = \"" + fwd + "\"\n";
                case "ruby": return v + " = '" + path + "'\n";
                case "powershell": return "$" + v + " = '" + path + "'\n";
                case "c": case "c++": return "const char *" + v + " = \"" + fwd + "\";\n";
                case "java": case "kotlin": return (language == "java" ? "String " : "val ") + v + " = \"" + fwd + "\";\n";
                default: return "# " + v + ": " + path + "\n";
            }
        }

        public static string Icon(string fileName)
        {
            switch (Path.GetExtension(fileName ?? "").TrimStart('.').ToLowerInvariant())
            {
                case "csv": return "tablecells"; case "json": return "curlybraces"; case "txt": case "text": return "doc.text";
                case "png": case "jpg": case "jpeg": case "gif": case "heic": return "photo"; case "pdf": return "doc.richtext";
                case "xlsx": case "xls": return "tablecells.fill"; case "py": return "chevron.left.forwardslash.chevron.right"; default: return "doc";
            }
        }

        /// <summary>Languages the GUI preview renders on Windows (the Mac's live SwiftUI preview has no Windows equivalent).</summary>
        public static bool Previewable(string language) { return language == "html" || language == "markdown"; }
    }

    /// <summary>Port of PlaygroundView: toolbar (language, Editor / Cell Mode with n cells · Run All · Add, Open/Save .microplay,
    /// Data / Output / Preview toggles, Auto-run, Hot Reload), Data Files over the editor, GUI preview (device frames) over Output.</summary>
    public class PlaygroundView : Grid, IDisposable
    {
        class Cell { public string Code = ""; public string Output = ""; public bool Running; public double Seconds; public CodeEditorView Editor; }

        readonly AppState _app;
        string _language = Defaults.Str("playground_language", "python");
        bool _showOutput = true, _showPreview, _showData, _autoRun, _hotReload, _cellMode, _executing;
        double _execTime;
        readonly StringBuilder _output = new StringBuilder();
        CodeEditorView _editor;
        TextBox _outBox;
        readonly Border _toolbar = new Border(), _main = new Border();
        Process _proc;
        System.Windows.Threading.DispatcherTimer _autoTimer, _previewTimer;
        readonly List<string> _dataFiles = new List<string>();
        readonly List<Cell> _cells = new List<Cell>();
        string _device = Defaults.Str("playgroundPreviewDevice", "responsive");
        WebView2Host _web;
        DeviceFrameView _frame;
        readonly Border _previewHost = new Border();

        public void Dispose()
        {
            try { if (_autoTimer != null) _autoTimer.Stop(); } catch { }
            try { if (_previewTimer != null) _previewTimer.Stop(); } catch { }
            try { if (_proc != null && !_proc.HasExited) _proc.Kill(); } catch { }
            try { if (_proc != null) _proc.Dispose(); } catch { }
            _proc = null;
            if (_web != null) { try { _web.Dispose(); } catch { } _web = null; }
            _previewHost.Child = null;
        }

        static readonly string[] Languages = { "python", "r", "julia", "ruby", "swift", "rust", "go", "c", "c++", "javascript", "typescript", "java", "kotlin", "php", "perl", "lua", "dart", "shell", "powershell", "sql", "markdown", "html" };

        static string PlaygroundDir { get { string d = Path.Combine(Path.GetTempPath(), "MicroCodePlayground"); Directory.CreateDirectory(d); return d; } }

        public PlaygroundView(AppState app)
        {
            _app = app;
            RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            SetRow(_toolbar, 0); Children.Add(_toolbar);
            var div = V.Line(Theme.Current.Separator, true); SetRow(div, 1); Children.Add(div);
            SetRow(_main, 2); Children.Add(_main);
            _editor = new CodeEditorView(Defaults.Str("playground_code_" + _language, DefaultCode(_language)), LangKey(_language), Defaults.Num("playgroundFontSize", 13), UIFonts.Code("playgroundFontName", "SF Mono"));
            _editor.TextEdited += text =>
            {
                Defaults.Set("playground_code_" + _language, text);
                if (_showPreview) SchedulePreview();
                if (_autoRun)
                {
                    if (_autoTimer == null) { _autoTimer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(900) }; _autoTimer.Tick += delegate { _autoTimer.Stop(); Run(); }; }
                    _autoTimer.Stop(); _autoTimer.Start();
                }
            };
            _cells.Add(new Cell { Code = CellSeed(_language, 1) });
            if (PlaygroundData.Previewable(_language)) { _showPreview = true; _showOutput = false; }
            // Ctrl+R inside the playground runs the playground (the window-level Run Code targets the editor tab)
            PreviewKeyDown += delegate(object s, System.Windows.Input.KeyEventArgs e)
            {
                if (e.Key == System.Windows.Input.Key.R && System.Windows.Input.Keyboard.Modifiers == System.Windows.Input.ModifierKeys.Control) { if (_cellMode) RunAllCells(); else if (_executing) Stop(); else Run(); e.Handled = true; }
            };
            AllowDrop = true;
            Drop += (s, e) =>
            {
                if (!e.Data.GetDataPresent(DataFormats.FileDrop)) return;
                foreach (var f in (string[])e.Data.GetData(DataFormats.FileDrop)) if (File.Exists(f)) AddDataFile(f);
                if (!_showData) { _showData = true; }
                Render();
            };
            Render();
        }

        static string LangKey(string l) { return l == "c++" ? "cpp" : l; }

        static string CellSeed(string lang, int n)
        {
            switch (lang)
            {
                case "python": case "r": case "julia": case "perl": return "# Cell " + n + "\nprint('Hello from Cell " + n + "')\n";
                case "ruby": return "# Cell " + n + "\nputs 'Hello from Cell " + n + "'\n";
                case "powershell": return "# Cell " + n + "\nWrite-Output 'Hello from Cell " + n + "'\n";
                case "shell": return "# Cell " + n + "\necho 'Hello from Cell " + n + "'\n";
                case "javascript": case "typescript": return "// Cell " + n + "\nconsole.log('Hello from Cell " + n + "');\n";
                default: return DefaultCode(lang);
            }
        }

        static string DefaultCode(string lang)
        {
            switch (lang)
            {
                case "python": return "print(\"Hello Thailand 1st IDE !\")\n\nsquares = [x**2 for x in range(10)]\n\nprint(f\"Squares: {squares}\")\n";
                case "javascript": return "console.log(\"Hello from MicroCode Playground\");\n";
                case "typescript": return "const greet = (name: string): string => `Hello, ${name}`;\nconsole.log(greet(\"MicroCode\"));\n";
                case "go": return "package main\n\nimport \"fmt\"\n\nfunc main() {\n    fmt.Println(\"Hello from MicroCode Playground\")\n}\n";
                case "rust": return "fn main() {\n    println!(\"Hello from MicroCode Playground\");\n}\n";
                case "c": return "#include <stdio.h>\n\nint main(void) {\n    printf(\"Hello from MicroCode Playground\\n\");\n    return 0;\n}\n";
                case "c++": return "#include <iostream>\n\nint main() {\n    std::cout << \"Hello from MicroCode Playground\" << std::endl;\n}\n";
                case "ruby": return "puts \"Hello from MicroCode Playground\"\n";
                case "powershell": return "Write-Output \"Hello from MicroCode Playground\"\n";
                case "html": return "<!DOCTYPE html>\n<html>\n<head>\n  <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n  <style>body { font-family: system-ui; display: grid; place-items: center; height: 100vh; margin: 0; }</style>\n</head>\n<body>\n  <h1>Hello from MicroCode Playground</h1>\n</body>\n</html>\n";
                case "markdown": return "# Hello from MicroCode Playground\n\n- Write **Markdown** on the left\n- See it rendered in the preview\n";
                default: return "";
            }
        }

        static string Icon(string lang)
        {
            switch (lang) { case "python": return "chevron.left.forwardslash.chevron.right"; case "javascript": case "typescript": return "curlybraces"; case "rust": return "gearshape.2"; case "markdown": return "doc.richtext"; case "html": return "globe"; default: return "doc.text"; }
        }

        UIElement Toggle(string icon, string label, bool on, Action act)
        {
            var t = Theme.Current;
            var ctrl = Theme.B(Theme.WithAlpha(t.Def.EditorBackground, 0.85));
            var b = V.Button(V.Box(V.H(4, Sym.Icon(icon, 11, on ? Brushes.White : t.Secondary), V.T(label, 11, FontWeights.Medium, on ? Brushes.White : t.Secondary)), V.P(5, 5), on ? Theme.B(Theme.WithAlpha(Colors.White, 0.16)) : ctrl, 6, on ? Theme.B(Theme.WithAlpha(Colors.White, 0.22)) : Brushes.Transparent, 1), act);
            return b;
        }

        void Render()
        {
            var t = Theme.Current;
            var ctrl = Theme.B(Theme.WithAlpha(t.Def.EditorBackground, 0.85));
            var lang = V.Button(V.Box(V.H(6, Sym.Icon(Icon(_language), 12, t.Accent), V.T(Cap(_language), 12, FontWeights.SemiBold, t.Primary), Sym.Icon("chevron.down", 9, t.Secondary, FontWeights.Bold)), V.P(10, 5), ctrl, 6), null);
            lang.MenuItems = () => Languages.Select(l => new MenuItemSpec { Title = Cap(l), Checked = l == _language, Action = () => SetLanguage(l) }).ToList();
            var gear = V.Button(V.Box(Sym.Icon("gearshape.fill", 12, t.Secondary), V.P(6), ctrl, 6), () => SettingsWindow.Show(_app, 1));
            var seg = V.Box(V.H(0,
                V.Button(V.Box(V.T("Editor", 11.5, FontWeights.Medium, !_cellMode ? t.Primary : t.Secondary), V.P(14, 3), !_cellMode ? t.P(0.16) : Brushes.Transparent, 5), () => { _cellMode = false; Render(); }),
                V.Button(V.Box(V.T("Cell Mode", 11.5, FontWeights.Medium, _cellMode ? t.Primary : t.Secondary), V.P(14, 3), _cellMode ? t.P(0.16) : Brushes.Transparent, 5), () => { _cellMode = true; Render(); })), V.P(2), t.P(0.06), 6);
            var runFg = _executing ? Theme.B(Theme.Rgb(255, 115, 115)) : Brushes.White;
            var run = V.Button(V.Box(V.H(5, Sym.Icon(_executing ? "stop.fill" : "play.fill", 10, runFg, FontWeights.Bold), V.T(_executing ? "Stop" : "Run", 12, FontWeights.SemiBold, runFg)), V.P(12, 5),
                _executing ? Theme.B(Theme.Rgb(89, 26, 26)) : Theme.B(Theme.Rgb(31, 31, 31)), 6, _executing ? t.Op(t.SysRed, 0.4) : Theme.B(Theme.WithAlpha(Colors.White, 0.22)), 1), () => { if (_executing) Stop(); else if (_cellMode) RunAllCells(); else Run(); });
            run.ToolTip = "Run (Ctrl+R)";
            var trash = V.Button(V.Box(Sym.Icon("trash", 11, t.Secondary), V.P(6), ctrl, 6), () => { _output.Clear(); _execTime = 0; foreach (var c in _cells) c.Output = ""; UpdateOutput(); Render(); });
            trash.ToolTip = "Clear Output";
            var autoRun = V.H(6, V.T("Auto-run", 11, FontWeights.Normal, t.Primary), MiniSwitch(_autoRun, v => { _autoRun = v; }));
            var bar = V.H(4, lang, gear, V.Size(V.Line(t.Separator, false), 1, 16), seg);
            if (_cellMode)
            {
                bar.Children.Add(V.T(_cells.Count + " cells", 11, FontWeights.Medium, t.Secondary));
                bar.Children.Add(V.Button(V.Box(V.H(3, Sym.Icon("play.fill", 9, Brushes.White), V.T("Run All", 11, FontWeights.SemiBold, Brushes.White)), V.P(8, 4), t.A(0.8), 4), RunAllCells));
                bar.Children.Add(V.Button(V.Box(V.H(3, Sym.Icon("plus", 9, t.Primary), V.T("Add", 11, FontWeights.Medium, t.Primary)), V.P(8, 4), t.P(0.1), 4), () => { _cells.Add(new Cell { Code = CellSeed(_language, _cells.Count + 1) }); Render(); }));
            }
            bar.Children.Add(Toggle("folder.badge.gearshape", "Open", false, OpenFile));
            bar.Children.Add(Toggle("square.and.arrow.down", "Save", false, SaveFile));
            bar.Children.Add(V.Sp());
            bar.Children.Add(Toggle("folder", "Data", _showData, () => { _showData = !_showData; Render(); }));
            bar.Children.Add(Toggle("terminal", "Output", _showOutput, () => { _showOutput = !_showOutput; Render(); }));
            bar.Children.Add(Toggle("macwindow", "Preview", _showPreview, () => { _showPreview = !_showPreview; Render(); }));
            bar.Children.Add(V.Size(V.Line(t.Separator, false), 1, 16));
            bar.Children.Add(autoRun);
            bar.Children.Add(Toggle("bolt.fill", "Hot Reload", _hotReload, () => { _hotReload = !_hotReload; _autoRun = _hotReload; Render(); }));
            if (_execTime > 0) bar.Children.Add(V.Box(V.H(4, Sym.Icon("clock", 10, t.Secondary), V.T(_execTime.ToString("0.00") + "s", 10, FontWeights.Medium, t.Secondary)), V.P(6, 5), ctrl, 4));
            bar.Children.Add(run); bar.Children.Add(trash);
            _toolbar.Child = V.Box(bar, V.P(12, 8), t.PanelBackground, 0);

            // center: Data Files over the editor (or the cells)
            var center = new Grid();
            center.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            center.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            if (_showData) { var data = DataPanel(); center.Children.Add(data); }
            UIElement codePane = _cellMode ? CellsPane() : EditorPane();
            Grid.SetRow(codePane, 1); center.Children.Add(codePane);
            if (!_showOutput && !_showPreview) { _main.Child = center; return; }

            // right: GUI preview over Output
            var right = new Grid { Background = t.EditorBackground };
            if (_showPreview) right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star), MinHeight = 200 });
            if (_showPreview && _showOutput) right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(4) });
            if (_showOutput) right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(_showPreview ? 0.6 : 1, GridUnitType.Star), MinHeight = 100 });
            int r = 0;
            if (_showPreview) { var p = PreviewPane(); Grid.SetRow(p, r++); right.Children.Add(p); }
            if (_showPreview && _showOutput) { var gs2 = new GridSplitter { Height = 4, HorizontalAlignment = HorizontalAlignment.Stretch, Background = t.P(0.08), ResizeDirection = GridResizeDirection.Rows }; Grid.SetRow(gs2, r++); right.Children.Add(gs2); }
            if (_showOutput) { var o = OutputPane(); Grid.SetRow(o, r); right.Children.Add(o); }
            var split = new Grid();
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.55, GridUnitType.Star), MinWidth = 200 });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(4) });
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.45, GridUnitType.Star), MinWidth = 200 });
            split.Children.Add(center);
            var gs = new GridSplitter { Width = 4, HorizontalAlignment = HorizontalAlignment.Stretch, Background = t.P(0.08) };
            Grid.SetColumn(gs, 1); split.Children.Add(gs);
            Grid.SetColumn(right, 2); split.Children.Add(right);
            _main.Child = split;
        }

        UIElement EditorPane()
        {
            var t = Theme.Current;
            var codeHeader = V.Box(V.H(6, Sym.Icon("chevron.left.forwardslash.chevron.right", 10, t.Accent), V.T("Code", 11, FontWeights.SemiBold, t.Primary), V.Sp()), V.P(10, 6), t.PanelBackground, 0);
            var codePane = new Grid();
            codePane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            codePane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            codePane.Children.Add(codeHeader);
            if (_editor.Parent is Panel) ((Panel)_editor.Parent).Children.Remove(_editor);
            Grid.SetRow(_editor, 1); codePane.Children.Add(_editor);
            return codePane;
        }

        UIElement DataPanel()
        {
            var t = Theme.Current;
            var head = V.H(6, Sym.Icon("folder.fill", 11, t.Accent), V.T("Data Files", 11, FontWeights.SemiBold, t.Primary), V.Sp(),
                V.Button(V.Box(V.H(4, Sym.Icon("plus", 10, t.Secondary), V.T("Add Files…", 10.5, FontWeights.Medium, t.Secondary)), V.P(6, 3), t.P(0.06), 5), () =>
                {
                    var dlg = new Microsoft.Win32.OpenFileDialog { Multiselect = true, Title = "Add Data Files" };
                    if (dlg.ShowDialog() == true) { foreach (var f in dlg.FileNames) AddDataFile(f); Render(); }
                }));
            if (_dataFiles.Count > 0)
            {
                var clear = V.Button(V.Box(Sym.Icon("trash", 10, t.Secondary), V.P(5), Brushes.Transparent, 5), () =>
                {
                    foreach (var f in _dataFiles) { try { File.Delete(f); } catch (IOException) { } catch (UnauthorizedAccessException) { } }
                    _dataFiles.Clear(); Render();
                });
                clear.ToolTip = "Clear all data files";
                head.Children.Add(clear);
            }
            var col = V.VLead(0, V.Self(V.Box(head, V.P(10, 6), t.PanelBackground, 0), Cross.Stretch), V.Self(V.Line(t.Separator, true), Cross.Stretch));
            col.Align = Cross.Stretch;
            if (_dataFiles.Count == 0)
            {
                var hint = V.Vs(6, Sym.Icon("arrow.down.doc.fill", 22, t.Secondary), V.T("Drop Files Here", 12, FontWeights.SemiBold, t.Primary), V.T("CSV, JSON, TXT, Images...", 10.5, FontWeights.Normal, t.Secondary));
                var zone = new Border { Child = hint, Padding = new Thickness(16), Margin = new Thickness(12), CornerRadius = new CornerRadius(12), BorderThickness = new Thickness(2), BorderBrush = t.P(0.15), Background = t.P(0.02) };
                col.Children.Add(V.Self(zone, Cross.Stretch));
            }
            else
            {
                var list = V.VLead(6);
                list.Align = Cross.Stretch;
                foreach (var f in _dataFiles.ToList())
                {
                    string file = f, name = Path.GetFileName(f);
                    var add = V.Button(Sym.Icon("plus.circle.fill", 13, t.Accent), () => InsertFilePath(file));
                    add.ToolTip = "Insert file path in code";
                    var rm = V.Button(Sym.Icon("xmark.circle.fill", 13, t.Secondary), () => { _dataFiles.Remove(file); try { File.Delete(file); } catch (IOException) { } catch (UnauthorizedAccessException) { } Render(); });
                    rm.ToolTip = "Remove file";
                    list.Children.Add(V.Self(V.H(8, Sym.Icon(PlaygroundData.Icon(name), 12, t.Secondary), V.VLead(1, V.T(name, 11.5, FontWeights.Medium, t.Primary), V.Mono(PlaygroundData.VariableName(name), 9.5, FontWeights.Normal, t.Secondary)), V.Sp(), add, rm), Cross.Stretch));
                }
                col.Children.Add(new ScrollViewer { Content = V.Box(list, V.P(10, 8), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, MaxHeight = 250 });
            }
            return new Border { Child = col, MinHeight = 150, MaxHeight = 300, BorderBrush = t.Separator, BorderThickness = new Thickness(0, 0, 0, 1) };
        }

        void AddDataFile(string source)
        {
            try
            {
                string dest = Path.Combine(PlaygroundDir, Path.GetFileName(source));
                if (!string.Equals(Path.GetFullPath(source), Path.GetFullPath(dest), StringComparison.OrdinalIgnoreCase)) File.Copy(source, dest, true);
                if (!_dataFiles.Contains(dest)) _dataFiles.Add(dest);
                InsertFilePath(dest);
                _output.Append("📁 Added: ").Append(Path.GetFileName(dest)).Append('\n');
            }
            catch (IOException ex) { _output.Append("❌ Failed to copy ").Append(Path.GetFileName(source)).Append(": ").Append(ex.Message).Append('\n'); }
            catch (UnauthorizedAccessException ex) { _output.Append("❌ Failed to copy ").Append(Path.GetFileName(source)).Append(": ").Append(ex.Message).Append('\n'); }
            UpdateOutput();
        }

        void InsertFilePath(string file)
        {
            string line = PlaygroundData.PathCode(_language, Path.GetFileName(file), file);
            _editor.Box.Text = line + _editor.Box.Text;
        }

        UIElement OutputPane()
        {
            var t = Theme.Current;
            var outPane = new Grid { Background = t.EditorBackground };
            outPane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            outPane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            outPane.Children.Add(V.Box(V.H(6, Sym.Icon("terminal", 10, t.SysGreen), V.T("Output", 11, FontWeights.SemiBold, t.Primary), V.Sp()), V.P(10, 6), t.PanelBackground, 0));
            if (_outBox == null)
                _outBox = new TextBox { IsReadOnly = true, FontFamily = UIFonts.Mono, FontSize = 13, BorderThickness = new Thickness(0), Background = Brushes.Transparent, Padding = new Thickness(4, 6, 4, 6), TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, CaretBrush = Brushes.Transparent };
            _outBox.Foreground = t.EditorText;
            if (_outBox.Parent is Panel) ((Panel)_outBox.Parent).Children.Remove(_outBox);
            Grid.SetRow(_outBox, 1); outPane.Children.Add(_outBox);
            UpdateOutput();
            return outPane;
        }

        // ── GUI preview: HTML in a device frame (WebView2), Markdown rendered natively ──
        UIElement PreviewPane()
        {
            var t = Theme.Current;
            var head = V.H(6, Sym.Icon("macwindow", 10, t.Accent), V.T("Preview", 11, FontWeights.SemiBold, t.Primary), V.Sp());
            if (_language == "html")
            {
                var seg = V.H(2);
                foreach (var id in new[] { "responsive", "iphone", "ipad" })
                {
                    string dev = id;
                    var vp = WebViewport.Find(id);
                    bool on = _device == id;
                    seg.Children.Add(V.Button(V.Box(V.H(4, Sym.Icon(vp.Icon, 10, on ? t.Primary : t.Secondary), V.T(vp.Name, 10.5, on ? FontWeights.SemiBold : FontWeights.Medium, on ? t.Primary : t.Secondary)), V.P(7, 3), on ? t.P(0.12) : Brushes.Transparent, 5),
                        () => { _device = dev; Defaults.Set("playgroundPreviewDevice", dev); if (_frame != null) { _frame.Viewport = WebViewport.Find(dev); _frame.InvalidateArrange(); } Render(); }));
                }
                head.Children.Add(V.Box(seg, V.P(2), t.P(0.05), 6));
                head.Children.Add(V.Button(V.Box(Sym.Icon("arrow.clockwise", 10, t.Secondary), V.P(5), Brushes.Transparent, 5), RefreshPreview));
            }
            var pane = new Grid();
            pane.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            pane.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            pane.Children.Add(V.Box(head, V.P(10, 5), t.PanelBackground, 0));
            if (_previewHost.Parent is Panel) ((Panel)_previewHost.Parent).Children.Remove(_previewHost);
            Grid.SetRow(_previewHost, 1); pane.Children.Add(_previewHost);
            RefreshPreview();
            return pane;
        }

        void SchedulePreview()
        {
            if (_previewTimer == null) { _previewTimer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromMilliseconds(600) }; _previewTimer.Tick += delegate { _previewTimer.Stop(); RefreshPreview(); }; }
            _previewTimer.Stop(); _previewTimer.Start();
        }

        void RefreshPreview()
        {
            var t = Theme.Current;
            string code = _editor.Box.Text;
            if (_language == "markdown")
            {
                _previewHost.Child = new ScrollViewer { Content = V.Box(MarkdownView.Render(code, 14, PlaygroundDir), V.P(18, 14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
                return;
            }
            if (_language == "html")
            {
                if (!WebView2Runtime.Available) { _previewHost.Child = Placeholder("The HTML preview needs the Microsoft Edge WebView2 Runtime."); return; }
                if (_web == null)
                {
                    var bg = t.EditorBackground as SolidColorBrush;
                    _web = new WebView2Host(bg != null ? bg.Color : Color.FromRgb(30, 30, 30));
                    _frame = new DeviceFrameView(_web);
                    _web.Ready += () => _web.NavigateToString(_editor.Box.Text);
                    _frame.SizeChanged += delegate { ApplyShape(); };
                }
                _frame.Viewport = WebViewport.Find(_device);
                if (_previewHost.Child != _frame) _previewHost.Child = _frame;
                if (_web.IsReady) _web.NavigateToString(code);
                Dispatcher.BeginInvoke(new Action(ApplyShape), System.Windows.Threading.DispatcherPriority.Loaded);
                return;
            }
            _previewHost.Child = Placeholder("The GUI preview renders HTML and Markdown on Windows. Switch the language to HTML or Markdown, or run the code to see its output.");
        }

        void ApplyShape()
        {
            if (_frame == null || _web == null) return;
            double radius, islandR; Rect island;
            _frame.ScreenShape(out radius, out island, out islandR);
            _web.SetScreenShape(radius, island, islandR);
        }

        static UIElement Placeholder(string text)
        {
            var t = Theme.Current;
            return V.Vs(8, V.Sp(), Sym.Icon("macwindow", 22, t.Secondary), V.Wrap(V.T(text, 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Center), V.Sp());
        }

        // ── Cell Mode: independent cells, each run on its own (Run / Run All) ──
        UIElement CellsPane()
        {
            var t = Theme.Current;
            var list = V.VLead(8);
            list.Align = Cross.Stretch;
            for (int i = 0; i < _cells.Count; i++)
            {
                var c = _cells[i];
                int n = i + 1;
                if (c.Editor == null)
                {
                    c.Editor = new CodeEditorView(c.Code, LangKey(_language), Defaults.Num("playgroundFontSize", 13), UIFonts.Code("playgroundFontName", "SF Mono"));
                    var cell = c;
                    c.Editor.TextEdited += text => cell.Code = text;
                }
                if (c.Editor.Parent is Decorator) ((Decorator)c.Editor.Parent).Child = null;
                var cc = c;
                var runBtn = V.Button(V.Box(Sym.Icon(c.Running ? "hourglass" : "play.fill", 10, c.Running ? t.Secondary : t.SysGreen, FontWeights.Bold), V.P(6, 4), t.P(0.06), 5), () => { if (!cc.Running) RunCell(cc, null); });
                runBtn.ToolTip = "Run Cell";
                var del = V.Button(V.Box(Sym.Icon("trash", 10, t.Secondary), V.P(6, 4), Brushes.Transparent, 5), () => { if (_cells.Count > 1) { _cells.Remove(cc); Render(); } });
                var head = V.H(6, V.Mono("[" + n + "]", 10.5, FontWeights.SemiBold, t.Secondary), V.T("Cell " + n, 11, FontWeights.SemiBold, t.Primary), V.Sp(),
                    c.Seconds > 0 ? V.T(c.Seconds.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) + "s", 10, FontWeights.Normal, t.Secondary) : null, runBtn, del);
                var editorHost = new Border { Child = c.Editor, Height = Math.Max(70, Math.Min(260, 22 + 18 * (c.Code.Split('\n').Length))) };
                var col = V.VLead(0, V.Self(V.Box(head, V.P(10, 5), t.PanelBackground, 0), Cross.Stretch), V.Self(editorHost, Cross.Stretch));
                col.Align = Cross.Stretch;
                if (c.Output.Length > 0 || c.Running)
                    col.Children.Add(V.Self(V.Box(V.Wrap(V.Mono(c.Running ? "Running…" : c.Output.TrimEnd(), 12, FontWeights.Normal, t.EditorText), TextAlignment.Left), V.P(10, 6), t.P(0.03), 0), Cross.Stretch));
                list.Children.Add(new Border { Child = col, CornerRadius = new CornerRadius(8), BorderBrush = t.P(0.1), BorderThickness = new Thickness(1), ClipToBounds = true });
            }
            return new ScrollViewer { Content = V.Box(list, V.P(10), t.EditorBackground, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        }

        void RunCell(Cell c, Action done)
        {
            string exe, args, file;
            if (!Prepare(c.Code, "cell", out file, out exe, out args)) { c.Output = "No runtime configured for " + Cap(_language) + " on Windows.\n"; Render(); if (done != null) done(); return; }
            c.Running = true; c.Output = ""; Render();
            string dir = PlaygroundDir;
            System.Threading.Tasks.Task.Run(() => StudioProcess.Run(exe, args, dir, 60000, null)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
            {
                var r = tk.Result;
                c.Running = false;
                c.Seconds = r.ElapsedMs / 1000.0;
                c.Output = r.StdOut + (string.IsNullOrEmpty(r.StdErr) ? "" : (r.StdOut.Length > 0 ? "\n" : "") + r.StdErr) + (r.TimedOut ? "\n(timed out after 60 s)" : "");
                Render();
                if (done != null) done();
            })));
        }

        /// <summary>runAllCells: one cell after another, each a fresh process (the Mac runs them through executeScript too).</summary>
        void RunAllCells()
        {
            int i = 0;
            Action next = null;
            next = () => { if (i < _cells.Count) RunCell(_cells[i++], next); };
            next();
        }

        static UIElement MiniSwitch(bool on, Action<bool> changed)
        {
            var t = Theme.Current;
            var knob = new System.Windows.Shapes.Ellipse { Width = 14, Height = 14, Fill = Brushes.White, HorizontalAlignment = on ? HorizontalAlignment.Right : HorizontalAlignment.Left, Margin = new Thickness(1.5) };
            var track = new Border { Width = 30, Height = 17, CornerRadius = new CornerRadius(8.5), Background = on ? t.Accent : t.P(0.2), Child = knob };
            var b = V.Button(track, null);
            b.Click += delegate { on = !on; knob.HorizontalAlignment = on ? HorizontalAlignment.Right : HorizontalAlignment.Left; track.Background = on ? t.Accent : t.P(0.2); changed(on); };
            return b;
        }

        static string Cap(string s) { return string.IsNullOrEmpty(s) ? s : char.ToUpper(s[0]) + s.Substring(1); }

        void SetLanguage(string l)
        {
            _language = l;
            Defaults.Set("playground_language", l);
            _editor.SetLanguage(LangKey(l));
            _editor.Box.Text = Defaults.Str("playground_code_" + l, DefaultCode(l));
            foreach (var c in _cells) c.Editor = null;
            // like the Mac: Markdown / HTML show the GUI preview instead of the output
            if (PlaygroundData.Previewable(l)) { _showPreview = true; _showOutput = false; }
            Render();
        }

        void UpdateOutput()
        {
            if (_outBox == null) return;
            _outBox.Text = _output.ToString();
            _outBox.ScrollToEnd();
        }

        string Ext
        {
            get
            {
                switch (_language)
                {
                    case "python": return "py"; case "javascript": return "js"; case "typescript": return "ts"; case "c++": return "cpp"; case "ruby": return "rb"; case "rust": return "rs";
                    case "powershell": return "ps1"; case "shell": return "sh"; case "kotlin": return "kt"; case "julia": return "jl"; case "perl": return "pl"; case "markdown": return "md";
                    default: return _language;
                }
            }
        }

        bool Prepare(string code, string stem, out string file, out string exe, out string args)
        {
            file = Path.Combine(PlaygroundDir, stem + "." + Ext);
            File.WriteAllText(file, code);
            return Runner.CommandFor(LangKey(_language), file, out exe, out args);
        }

        void Run()
        {
            Stop();
            if (PlaygroundData.Previewable(_language)) { _showPreview = true; Render(); RefreshPreview(); return; }
            string exe, args, file;
            _output.Clear();
            if (!Prepare(_editor.Text, "main", out file, out exe, out args)) { _output.Append("No runtime configured for " + Cap(_language) + " on Windows — see Tools ▸ Runtime Manager.\n"); UpdateOutput(); return; }
            string dir = PlaygroundDir;
            var sw = Stopwatch.StartNew();
            _executing = true; Render();
            var psi = new ProcessStartInfo(exe, args) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true, CreateNoWindow = true, WorkingDirectory = dir, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8 };
            psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8";
            var p = new Process { StartInfo = psi, EnableRaisingEvents = true };
            DataReceivedEventHandler h = (s, e) => { if (e.Data != null) Dispatcher.BeginInvoke(new Action(() => { _output.Append(e.Data).Append('\n'); UpdateOutput(); })); };
            p.OutputDataReceived += h; p.ErrorDataReceived += h;
            p.Exited += delegate
            {
                p.WaitForExit();
                int code = p.ExitCode;
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    _execTime = sw.Elapsed.TotalSeconds;
                    _output.Append("\nExited with code " + code + " in " + _execTime.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) + "s\n");
                    _executing = false; _proc = null; UpdateOutput(); Render();
                }));
            };
            try { p.Start(); p.BeginOutputReadLine(); p.BeginErrorReadLine(); _proc = p; }
            catch (Exception ex) { _output.Append("Failed to start '" + exe + "': " + ex.Message + "\n"); _executing = false; UpdateOutput(); Render(); }
        }

        void Stop()
        {
            try { if (_proc != null && !_proc.HasExited) _proc.Kill(); } catch { }
            _proc = null;
            if (_executing) { _executing = false; Render(); }
        }

        void OpenFile()
        {
            var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "MicroCode Playground (*.microplay)|*.microplay|All files|*.*" };
            if (dlg.ShowDialog() == true) _editor.Box.Text = File.ReadAllText(dlg.FileName);
        }

        void SaveFile()
        {
            var dlg = new Microsoft.Win32.SaveFileDialog { Filter = "MicroCode Playground (*.microplay)|*.microplay", FileName = "playground.microplay" };
            if (dlg.ShowDialog() == true) File.WriteAllText(dlg.FileName, _editor.Text);
        }
    }
}
