// Ports of CommitSheet and NewFileSheet (Views/Workspace/WorkspaceWelcomeAndSheets.swift, screenshot 74) plus
// AppState.createNewFileWithLanguage. NewFileCatalog holds the non-UI rules (language list, workspace detection, file name,
// collision handling, templates) so they are unit-tested.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    // ═══ Commit sheet ═══════════════════════════════════════════════════════════
    public static class CommitSheet
    {
        /// <summary>"Commit Changes": message field, Cancel / Commit (disabled while empty), Ctrl+Enter or Enter commits.</summary>
        public static void Show(AppState app)
        {
            if (app.WorkspaceFolder == null) { MessageBox.Show("Open a folder with a Git repository first.", "Commit Changes"); return; }
            var t = Theme.Current;
            var w = new Window
            {
                Title = "Commit Changes", Width = 380, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize, ShowInTaskbar = false,
                Background = t.ElevatedBackground, FontFamily = UIFonts.UI, WindowStartupLocation = WindowStartupLocation.CenterOwner
            };
            if (Application.Current.MainWindow != null && Application.Current.MainWindow.IsVisible) w.Owner = Application.Current.MainWindow;
            TextBox box;
            var field = Styles.Field("Commit message", 13, t.Primary, t.Secondary, out box);
            Btn commit = null;
            Action doCommit = () =>
            {
                string msg = box.Text.Trim();
                if (msg.Length == 0) return;
                w.DialogResult = true;
                GitPanel.Git(app.WorkspaceFolder, "add -A");
                GitActions.Run(app, "commit -m " + GitQuote(msg));
                app.Notify("tree");
            };
            commit = V.Button(V.Box(V.T("Commit", 13, FontWeights.SemiBold, Brushes.White), V.P(16, 5), t.Accent, 6), doCommit);
            var cancel = V.Button(V.Box(V.T("Cancel", 13, FontWeights.Normal, t.Primary), V.P(14, 5), t.P(0.1), 6), () => w.DialogResult = false);
            Action sync = () => { bool ok = box.Text.Trim().Length > 0; commit.Opacity = ok ? 1 : 0.45; commit.IsHitTestVisible = ok; };
            box.TextChanged += delegate { sync(); };
            box.KeyDown += delegate(object s, KeyEventArgs e) { if (e.Key == Key.Enter) { doCommit(); e.Handled = true; } else if (e.Key == Key.Escape) w.DialogResult = false; };
            sync();
            var body = V.VLead(16,
                V.Self(V.T("Commit Changes", 14, FontWeights.SemiBold, t.Primary), Cross.Center),
                V.Self(V.Box(field, V.P(8, 6), t.P(0.06), 6, t.P(0.15), 1), Cross.Stretch),
                V.Self(V.H(8, cancel, V.Sp(), commit), Cross.Stretch));
            body.Align = Cross.Stretch;
            w.Content = V.Box(body, V.P(20), null, 0);
            w.Loaded += delegate { Native.StyleWindow(w, t.IsDark); box.Focus(); };
            w.ShowDialog();
        }

        /// <summary>Quotes a commit message for git's Windows command line (embedded quotes and trailing backslashes escaped).</summary>
        public static string GitQuote(string s)
        {
            var sb = new StringBuilder("\"");
            int slashes = 0;
            foreach (char c in s ?? "")
            {
                if (c == '\\') { slashes++; continue; }
                if (c == '"') { sb.Append('\\', slashes * 2 + 1); sb.Append('"'); slashes = 0; continue; }
                if (slashes > 0) { sb.Append('\\', slashes); slashes = 0; }
                sb.Append(c == '\r' || c == '\n' ? ' ' : c);
            }
            if (slashes > 0) sb.Append('\\', slashes * 2);
            sb.Append('"');
            return sb.ToString();
        }
    }

    // ═══ New File sheet ═════════════════════════════════════════════════════════
    public class NewFileLanguage
    {
        public string Id, Name, Icon, Ext, Category, Subtitle;
    }

    public static class NewFileCatalog
    {
        public static readonly string[] Categories = { "For Workspace", "Popular", "Web", "Systems", "Data & Script", "Other" };
        public static string ShortLabel(string c)
        {
            switch (c) { case "For Workspace": return "Workspace"; case "Data & Script": return "Script"; case "Other": return "More"; default: return c; }
        }

        public static readonly List<NewFileLanguage> Languages = new List<NewFileLanguage>();

        static void L(string id, string name, string icon, string ext, string cat) { L(id, name, icon, ext, cat, null); }
        static void L(string id, string name, string icon, string ext, string cat, string sub) { Languages.Add(new NewFileLanguage { Id = id, Name = name, Icon = icon, Ext = ext, Category = cat, Subtitle = sub }); }

        static NewFileCatalog()
        {
            L("roblox-server", "Luau Server Script", "chevron.left.forwardslash.chevron.right", "server.luau", "Popular", "Roblox Server");
            L("roblox-local", "Luau LocalScript", "chevron.left.forwardslash.chevron.right", "client.luau", "Popular", "Roblox Client");
            L("roblox-module", "Luau ModuleScript", "chevron.left.forwardslash.chevron.right", "luau", "Popular", "Roblox Module");
            L("swift", "Swift", "swift", "swift", "Popular"); L("python", "Python", "text.word.spacing", "py", "Popular");
            L("javascript", "JavaScript", "j.square.fill", "js", "Popular"); L("typescript", "TypeScript", "t.square.fill", "ts", "Popular");
            L("rust", "Rust", "gearshape.2.fill", "rs", "Popular"); L("go", "Go", "g.square.fill", "go", "Popular");
            L("java", "Java", "cup.and.saucer.fill", "java", "Popular"); L("kotlin", "Kotlin", "k.square.fill", "kt", "Popular");
            L("csharp", "C#", "number.square.fill", "cs", "Popular"); L("dart", "Dart", "d.square.fill", "dart", "Popular"); L("ardium", "Ardium", "a.square.fill", "ar", "Popular");
            L("html", "HTML", "chevron.left.forwardslash.chevron.right", "html", "Web"); L("css", "CSS", "paintbrush.fill", "css", "Web");
            L("jsx", "React JSX", "atom", "jsx", "Web"); L("tsx", "React TSX", "atom", "tsx", "Web"); L("vue", "Vue", "v.square.fill", "vue", "Web");
            L("svelte", "Svelte", "s.square.fill", "svelte", "Web"); L("php", "PHP", "p.square.fill", "php", "Web"); L("sass", "SASS / SCSS", "paintbrush.pointed.fill", "scss", "Web");
            L("solidity", "Solidity", "cube.fill", "sol", "Web");
            L("c", "C", "c.square.fill", "c", "Systems"); L("cpp", "C++", "plus.square.fill", "cpp", "Systems"); L("objective-c", "Objective-C", "m.square.fill", "m", "Systems");
            L("zig", "Zig", "z.square.fill", "zig", "Systems"); L("assembly", "Assembly", "memorychip.fill", "s", "Systems"); L("metal", "Metal", "cube.transparent.fill", "metal", "Systems");
            L("nim", "Nim", "n.square.fill", "nim", "Systems"); L("haskell", "Haskell", "h.square.fill", "hs", "Systems");
            L("luau", "Luau", "moon.fill", "luau", "Data & Script"); L("lua", "Lua", "moon.fill", "lua", "Data & Script"); L("r", "R", "r.square.fill", "r", "Data & Script");
            L("julia", "Julia", "j.circle.fill", "jl", "Data & Script"); L("ruby", "Ruby", "diamond.fill", "rb", "Data & Script"); L("elixir", "Elixir", "drop.fill", "ex", "Data & Script");
            L("sql", "SQL", "cylinder.fill", "sql", "Data & Script"); L("json", "JSON", "curlybraces", "json", "Data & Script"); L("yaml", "YAML", "list.bullet.indent", "yaml", "Data & Script");
            L("xml", "XML", "chevron.left.forwardslash.chevron.right", "xml", "Data & Script"); L("toml", "TOML", "doc.plaintext.fill", "toml", "Data & Script");
            L("graphql", "GraphQL", "point.3.connected.trianglepath.dotted", "graphql", "Data & Script");
            L("scala", "Scala", "s.circle.fill", "scala", "Other"); L("fsharp", "F#", "f.square.fill", "fs", "Other"); L("markdown", "Markdown", "doc.richtext.fill", "md", "Other");
            L("text", "Plain Text", "doc.text.fill", "txt", "Other"); L("shell", "Shell Script", "terminal.fill", "sh", "Other"); L("powershell", "PowerShell", "terminal.fill", "ps1", "Other");
            L("dockerfile", "Dockerfile", "shippingbox.fill", "dockerfile", "Other"); L("latex", "LaTeX", "textformat", "tex", "Other"); L("makefile", "Makefile", "wrench.and.screwdriver.fill", "makefile", "Other");
        }

        public static NewFileLanguage Find(string id) { return Languages.FirstOrDefault(l => l.Id == id); }

        public class Detection { public string Label, Language, Subfolder; public List<string> Recommended = new List<string>(), QuickFolders = new List<string>(); }

        /// <summary>configureForActiveWorkspace: the workspace kind from its top-level entries and the current file.</summary>
        public static Detection Detect(IEnumerable<string> topLevelNames, string currentFilePath)
        {
            var d = new Detection();
            var names = new HashSet<string>(topLevelNames ?? new string[0]);
            var lower = new HashSet<string>(names.Select(n => n.ToLowerInvariant()));
            Func<string, bool> has = n => names.Contains(n);
            Func<string, bool> anyExt = e => lower.Any(n => n.EndsWith(e));
            Action<string[]> quick = f => d.QuickFolders = f.Where(has).ToList();
            if (anyExt(".rbxlx") || anyExt(".rbxl") || anyExt(".luau") || has("ServerScriptService") || has("ReplicatedStorage") || has("StarterPlayer") || has("default.project.json"))
            {
                d.Label = "Roblox · Luau";
                d.Recommended = new List<string> { "roblox-server", "roblox-local", "roblox-module", "lua", "json", "markdown" };
                quick(new[] { "ServerScriptService", "ReplicatedStorage", "StarterPlayer" });
                string cur = (currentFilePath ?? "").ToLowerInvariant();
                if (cur.Contains("starterplayer") || cur.Contains(".client.")) { d.Language = "roblox-local"; if (has("StarterPlayer")) d.Subfolder = "StarterPlayer"; }
                else if (cur.Contains("replicatedstorage")) { d.Language = "roblox-module"; if (has("ReplicatedStorage")) d.Subfolder = "ReplicatedStorage"; }
                else { d.Language = "roblox-server"; if (has("ServerScriptService")) d.Subfolder = "ServerScriptService"; }
                return d;
            }
            if (has("Package.swift") || anyExt(".xcodeproj") || anyExt(".swift")) { d.Label = "Swift"; d.Recommended = new List<string> { "swift", "c", "cpp", "objective-c", "metal", "json", "markdown" }; d.Language = "swift"; quick(new[] { "Sources", "Tests" }); }
            else if (has("Cargo.toml")) { d.Label = "Rust"; d.Recommended = new List<string> { "rust", "toml", "shell", "markdown" }; d.Language = "rust"; quick(new[] { "src", "tests" }); }
            else if (has("go.mod")) { d.Label = "Go"; d.Recommended = new List<string> { "go", "sql", "yaml", "shell", "markdown" }; d.Language = "go"; }
            else if (has("pubspec.yaml")) { d.Label = "Flutter · Dart"; d.Recommended = new List<string> { "dart", "yaml", "json", "markdown" }; d.Language = "dart"; quick(new[] { "lib", "test" }); }
            else if (has("package.json"))
            {
                bool ts = has("tsconfig.json");
                d.Label = ts ? "TypeScript" : "JavaScript";
                d.Recommended = ts ? new List<string> { "tsx", "typescript", "css", "json", "html" } : new List<string> { "jsx", "javascript", "css", "json", "html" };
                d.Language = ts ? "tsx" : "javascript";
                quick(new[] { "src", "app", "components" });
            }
            else if (has("pyproject.toml") || has("requirements.txt") || anyExt(".py")) { d.Label = "Python"; d.Recommended = new List<string> { "python", "sql", "yaml", "json", "shell", "markdown" }; d.Language = "python"; }
            else if (anyExt(".sln") || anyExt(".csproj")) { d.Label = ".NET · C#"; d.Recommended = new List<string> { "csharp", "fsharp", "json", "xml", "markdown" }; d.Language = "csharp"; }
            else if (anyExt(".ar")) { d.Label = "Ardium"; d.Recommended = new List<string> { "ardium", "c", "markdown" }; d.Language = "ardium"; }
            return d;
        }

        /// <summary>createNewFileWithLanguage's file name: "Untitled.ext" when empty, keeps a typed extension, else appends one.</summary>
        public static string FileName(string typed, string languageId, string ext, bool customExt)
        {
            string e = (ext ?? "").Trim().Trim('.');
            string n = (typed ?? "").Trim();
            if (n.Length == 0) return "Untitled." + (e.Length > 0 ? e : "txt");
            if (e.Length == 0) return n;
            if (n.ToLowerInvariant().EndsWith("." + e.ToLowerInvariant())) return n;
            if (n.Contains(".") && !customExt && !(languageId ?? "").StartsWith("roblox-")) return n;
            return n + "." + e;
        }

        /// <summary>"name 1.ext", "name 2.ext", … when the file already exists.</summary>
        public static string Unique(string dir, string fileName)
        {
            if (!File.Exists(Path.Combine(dir, fileName))) return fileName;
            string ext = Path.GetExtension(fileName);
            string stem = ext.Length > 0 ? fileName.Substring(0, fileName.Length - ext.Length) : fileName;
            int i = 1;
            while (File.Exists(Path.Combine(dir, stem + " " + i + ext))) i++;
            return stem + " " + i + ext;
        }

        public static string Template(string id, string name)
        {
            switch (id)
            {
                case "roblox-server": return "--!strict\nlocal ReplicatedStorage = game:GetService(\"ReplicatedStorage\")\nlocal Players = game:GetService(\"Players\")\n\nPlayers.PlayerAdded:Connect(function(player: Player)\n\tprint(player.Name .. \" joined\")\nend)";
                case "roblox-local": return "--!strict\nlocal Players = game:GetService(\"Players\")\nlocal ReplicatedStorage = game:GetService(\"ReplicatedStorage\")\n\nlocal localPlayer = Players.LocalPlayer\nprint(\"Client initialized for \" .. localPlayer.Name)";
                case "roblox-module": case "luau": return "--!strict\nlocal Module = {}\n\nfunction Module.init()\n\tprint(\"Module initialized\")\nend\n\nreturn Module";
                case "lua": return "local function main()\n    print(\"Hello, World!\")\nend\n\nmain()";
                case "swift": return "import Foundation\n\n// MARK: - Main\n\nfunc main() {\n    print(\"Hello, World!\")\n}\n\nmain()";
                case "python": return "#!/usr/bin/env python3\n\"\"\"Module description.\"\"\"\n\ndef main():\n    \"\"\"Main entry point.\"\"\"\n    print(\"Hello, World!\")\n\nif __name__ == \"__main__\":\n    main()";
                case "javascript": return "// @ts-check\n\"use strict\";\n\nfunction main() {\n    console.log(\"Hello, World!\");\n}\n\nmain();";
                case "typescript": return "function main(): void {\n    console.log(\"Hello, World!\");\n}\n\nmain();";
                case "tsx": case "jsx": return "import React from \"react\";\n\nexport function Component() {\n    return <div>Hello, World!</div>;\n}";
                case "rust": return "fn main() {\n    println!(\"Hello, World!\");\n}";
                case "go": return "package main\n\nimport \"fmt\"\n\nfunc main() {\n    fmt.Println(\"Hello, World!\")\n}";
                case "dart": return "void main() {\n  print('Hello, World!');\n}";
                case "csharp": return "using System;\n\nclass Program\n{\n    static void Main()\n    {\n        Console.WriteLine(\"Hello, World!\");\n    }\n}";
                case "ardium": return "fn main() {\n    println(\"Hello, World!\")\n}";
                case "html": return "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n    <meta charset=\"UTF-8\">\n    <title>Document</title>\n</head>\n<body>\n    <h1>Hello, World!</h1>\n</body>\n</html>";
                case "css": return "body {\n    font-family: system-ui, sans-serif;\n    margin: 0;\n    padding: 0;\n}";
                case "json": return "{\n    \"name\": \"project\",\n    \"version\": \"1.0.0\"\n}";
                case "markdown": return "# Title\n\nDescription of the document.";
                case "shell": return "#!/usr/bin/env bash\nset -euo pipefail\n\necho \"Hello, World!\"";
                case "powershell": return "Set-StrictMode -Version Latest\n\nWrite-Output \"Hello, World!\"";
                case "c": return "#include <stdio.h>\n\nint main(void) {\n    printf(\"Hello, World!\\n\");\n    return 0;\n}";
                case "cpp": return "#include <iostream>\n\nint main() {\n    std::cout << \"Hello, World!\" << std::endl;\n    return 0;\n}";
                case "java": return "public class Main {\n    public static void main(String[] args) {\n        System.out.println(\"Hello, World!\");\n    }\n}";
                case "kotlin": return "fun main() {\n    println(\"Hello, World!\")\n}";
                case "sql": return "SELECT * FROM table_name;";
                case "yaml": return "name: project\nversion: 1.0.0";
                case "toml": return "[package]\nname = \"project\"\nversion = \"0.1.0\"";
                default: return "// New " + (name ?? "source") + " file";
            }
        }
    }

    public class NewFileSheet : Window
    {
        readonly AppState _app;
        string _lang = "python", _category = "Popular", _query = "", _subfolder = "", _location = "Workspace Root", _customDir, _customName = "", _customExt = "";
        NewFileCatalog.Detection _det;
        readonly Border _grid = new Border(), _right = new Border(), _footer = new Border(), _tabs = new Border();
        TextBox _nameBox;
        TextBlock _extLabel, _pathLabel;
        bool _showCustom;

        public static void Show(AppState app) { new NewFileSheet(app).ShowDialog(); }

        NewFileSheet(AppState app)
        {
            _app = app;
            var t = Theme.Current;
            Title = "New File"; Width = 820; Height = 560; ResizeMode = ResizeMode.NoResize; ShowInTaskbar = false; FontFamily = UIFonts.UI;
            Background = t.WorkspaceBackground; UseLayoutRounding = true;
            if (Application.Current.MainWindow != null && Application.Current.MainWindow.IsVisible) { Owner = Application.Current.MainWindow; WindowStartupLocation = WindowStartupLocation.CenterOwner; }
            else WindowStartupLocation = WindowStartupLocation.CenterScreen;
            SourceInitialized += delegate { Native.StyleWindow(this, t.IsDark); };
            PreviewKeyDown += delegate(object s, KeyEventArgs e)
            {
                if (e.Key == Key.Escape) { Close(); e.Handled = true; }
                else if (e.Key == Key.Enter && !(Keyboard.FocusedElement is TextBox && Keyboard.FocusedElement != _nameBox)) { Create(); e.Handled = true; }
            };
            Configure();
            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.Children.Add(Header());
            var mid = new Grid();
            mid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(382) });
            mid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            mid.Children.Add(Left());
            Grid.SetColumn(_right, 1); mid.Children.Add(_right);
            _right.BorderBrush = Subtle; _right.BorderThickness = new Thickness(1, 1, 0, 1);
            Grid.SetRow(mid, 1); root.Children.Add(mid);
            Grid.SetRow(_footer, 2); root.Children.Add(_footer);
            Content = root;
            BuildRight();
            RenderLeft();
            RenderFooter();
            Loaded += delegate { _nameBox.Focus(); };
        }

        static Brush Subtle { get { return Theme.Current.IsDark ? Theme.B(Theme.WithAlpha(Colors.White, 0.08)) : Theme.B(Theme.WithAlpha(Colors.Black, 0.09)); } }
        static Brush Strong { get { return Theme.Current.IsDark ? Theme.B(Theme.WithAlpha(Colors.White, 0.24)) : Theme.B(Theme.WithAlpha(Colors.Black, 0.24)); } }

        void Configure()
        {
            if (_app.WorkspaceFolder == null) return;
            List<string> names;
            try { names = Directory.EnumerateFileSystemEntries(_app.WorkspaceFolder).Select(p => Path.GetFileName(p)).Where(n => !n.StartsWith(".")).ToList(); }
            catch (IOException) { names = new List<string>(); }
            catch (UnauthorizedAccessException) { names = new List<string>(); }
            _det = NewFileCatalog.Detect(names, _app.CurrentFile != null ? _app.CurrentFile.Path : null);
            if (_det.Language != null) { _lang = _det.Language; _category = "For Workspace"; }
            if (_det.Subfolder != null) _subfolder = _det.Subfolder;
        }

        NewFileLanguage Selected { get { return NewFileCatalog.Find(_lang); } }
        bool IsCustom { get { return _lang.StartsWith("custom_"); } }
        string Ext { get { return IsCustom ? (_customExt.Trim('.').Length == 0 ? "txt" : _customExt.Trim('.')) : (Selected != null ? Selected.Ext : "txt"); } }
        string LangName { get { return IsCustom ? _customName : (Selected != null ? Selected.Name : "Plain Text"); } }

        string Directory_
        {
            get
            {
                if (_subfolder.Length > 0 && _app.WorkspaceFolder != null) return Path.Combine(_app.WorkspaceFolder, _subfolder);
                if (_location == "Current Folder" && _app.CurrentFile != null && Path.IsPathRooted(_app.CurrentFile.Path)) return Path.GetDirectoryName(_app.CurrentFile.Path);
                if (_location == "Choose Location..." && _customDir != null) return _customDir;
                return _app.WorkspaceFolder;
            }
        }

        string PreviewName { get { return NewFileCatalog.FileName(_nameBox != null ? _nameBox.Text : "", _lang, Ext, IsCustom); } }

        string PreviewPath
        {
            get
            {
                string dir = Directory_;
                if (dir == null) return PreviewName;
                string ws = _app.WorkspaceFolder;
                if (ws != null && dir.StartsWith(ws, StringComparison.OrdinalIgnoreCase))
                {
                    string rel = dir.Substring(ws.Length).Trim('\\', '/');
                    string wsName = Path.GetFileName(ws.TrimEnd('\\'));
                    return rel.Length == 0 ? wsName + "/" + PreviewName : wsName + "/" + rel.Replace('\\', '/') + "/" + PreviewName;
                }
                return Path.GetFileName(dir.TrimEnd('\\')) + "/" + PreviewName;
            }
        }

        UIElement Header()
        {
            var t = Theme.Current;
            var icon = V.Size(V.Box(Sym.Icon("doc.badge.plus", 14, t.Primary, FontWeights.Medium), V.P(0), t.ElevatedBackground, 8, Subtle, 1), 32, 32);
            ((FrameworkElement)((Border)icon).Child).HorizontalAlignment = HorizontalAlignment.Center;
            var title = V.H(8, V.T("New File", 14, FontWeights.SemiBold, t.Primary));
            if (_det != null && _det.Label != null) title.Children.Add(V.Box(V.Mono(_det.Label, 10, FontWeights.Medium, t.Secondary), V.P(7, 2), t.ElevatedBackground, 4, Subtle, 1));
            string sub = _app.WorkspaceFolder != null ? "Workspace · " + Path.GetFileName(_app.WorkspaceFolder.TrimEnd('\\')) : "Create a new source file";
            var close = V.Button(V.Size(V.Box(Sym.Icon("xmark", 11, t.Secondary, FontWeights.SemiBold), V.P(0), t.ElevatedBackground, 6, Subtle, 1), 24, 24), Close);
            return new Border { Child = V.H(12, icon, V.VLead(2, title, V.T(sub, 11, FontWeights.Normal, t.Secondary)), V.Sp(), close), Padding = new Thickness(18, 13, 18, 13), Background = t.PanelBackground };
        }

        UIElement Left()
        {
            var t = Theme.Current;
            TextBox q;
            var search = V.Box(V.H(7, Sym.Icon("magnifyingglass", 11, t.Secondary), V.Flex(StudioUi.SafeField("Filter language or extension…", "", 11.5, out q))), V.P(10, 7), t.ElevatedBackground, 7, Subtle, 1);
            q.TextChanged += delegate { _query = q.Text; RenderLeft(); };
            var col = new DockPanel { Background = t.PanelBackground, LastChildFill = true };
            var top = V.VLead(10, V.Self(search, Cross.Stretch), V.Self(_tabs, Cross.Stretch));
            top.Align = Cross.Stretch;
            var topBox = V.Box(top, V.P(14, 14, 14, 8), null, 0);
            DockPanel.SetDock(topBox, Dock.Top);
            col.Children.Add(topBox);
            col.Children.Add(new ScrollViewer { Content = V.Box(_grid, V.P(14, 4, 14, 14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            return col;
        }

        List<NewFileLanguage> Filtered()
        {
            string q = _query.Trim().ToLowerInvariant();
            if (q.Length > 0) return NewFileCatalog.Languages.Where(l => l.Name.ToLowerInvariant().Contains(q) || l.Ext.ToLowerInvariant().Contains(q) || l.Id.Contains(q) || (l.Subtitle ?? "").ToLowerInvariant().Contains(q)).ToList();
            if (_category == "For Workspace" && _det != null) return _det.Recommended.Select(id => NewFileCatalog.Find(id)).Where(l => l != null).ToList();
            return NewFileCatalog.Languages.Where(l => l.Category == _category).ToList();
        }

        void RenderLeft()
        {
            var t = Theme.Current;
            var tabs = new UniformGrid { Rows = 1 };
            foreach (var c in NewFileCatalog.Categories)
            {
                if (c == "For Workspace" && (_det == null || _det.Recommended.Count == 0)) continue;
                string cat = c;
                bool on = _category == c && _query.Trim().Length == 0;
                var b = V.Button(V.Box(V.T(NewFileCatalog.ShortLabel(c), 11, on ? FontWeights.SemiBold : FontWeights.Medium, on ? t.Primary : t.Secondary), V.P(4, 5), on ? t.ElevatedBackground : Brushes.Transparent, 6, on ? Strong : Brushes.Transparent, 1), () => { _category = cat; RenderLeft(); });
                ((TextBlock)((Border)b.Child).Child).HorizontalAlignment = HorizontalAlignment.Center;
                tabs.Children.Add(b);
            }
            _tabs.Child = V.Box(tabs, V.P(3), t.ElevatedBackground, 8, Subtle, 1);
            var grid = new UniformGrid { Columns = 3 };
            foreach (var l in Filtered())
            {
                var lang = l;
                bool on = l.Id == _lang;
                var card = V.VLead(4, Sym.Icon(l.Icon, 15, on ? t.Primary : t.Secondary), V.T(l.Name, 11.5, FontWeights.SemiBold, t.Primary), V.Mono(l.Subtitle ?? "." + l.Ext, 9.5, FontWeights.Normal, t.Secondary));
                var b = V.Button(V.Box(card, V.P(10, 9), on ? t.ElevatedBackground : Brushes.Transparent, 8, on ? Strong : Subtle, 1), () => { _lang = lang.Id; RenderLeft(); BuildRight(); RenderFooter(); });
                b.Margin = new Thickness(0, 0, 6, 6);
                b.AddHandler(UIElement.MouseLeftButtonDownEvent, new MouseButtonEventHandler(delegate(object s, MouseButtonEventArgs e) { if (e.ClickCount == 2) Create(); }), true);
                grid.Children.Add(b);
            }
            var col = V.VLead(10, V.Self(grid, Cross.Stretch));
            col.Align = Cross.Stretch;
            // Custom Language…
            if (_showCustom)
            {
                TextBox nameBox, extBox;
                var nameF = StudioUi.InputBox("Name", _customName, 0, out nameBox);
                var extF = StudioUi.InputBox("ext", _customExt, 50, out extBox);
                nameBox.TextChanged += delegate { _customName = nameBox.Text; };
                extBox.TextChanged += delegate { _customExt = extBox.Text; };
                var use = SheetWindow.Pill("Use", null, t.Accent, Brushes.White, () =>
                {
                    if (_customName.Trim().Length == 0 || _customExt.Trim().Length == 0) return;
                    _lang = "custom_" + _customName.Trim().ToLowerInvariant(); _showCustom = false; RenderLeft(); BuildRight(); RenderFooter();
                });
                col.Children.Add(V.Self(V.VLead(6, V.T("Custom Extension", 11, FontWeights.SemiBold, t.Secondary), V.Self(V.H(6, V.Flex(nameF), extF, use), Cross.Stretch)), Cross.Stretch));
            }
            else col.Children.Add(V.Button(V.H(5, Sym.Icon("plus.circle", 11, t.Secondary), V.T(IsCustom ? "Custom: " + _customName + " (." + Ext + ")" : "Custom Language…", 11, FontWeights.Medium, t.Secondary)), () => { _showCustom = true; RenderLeft(); }));
            _grid.Child = col;
        }

        void BuildRight()
        {
            var t = Theme.Current;
            string typed = _nameBox != null ? _nameBox.Text : "";
            var nameField = StudioUi.SafeField("Untitled", typed, 13, out _nameBox);
            _nameBox.TextChanged += delegate { if (_pathLabel != null) _pathLabel.Text = PreviewPath; };
            _extLabel = V.Mono("." + Ext, 12, FontWeights.Medium, t.Secondary);
            _pathLabel = V.Mono(PreviewPath, 10.5, FontWeights.Normal, t.Secondary);
            Func<string, UIElement> caption = s => V.T(s, 10, FontWeights.Bold, t.Secondary);
            var nameRow = V.Box(V.H(8, V.Flex(nameField), _extLabel), V.P(10, 7), t.ElevatedBackground, 7, Subtle, 1);

            var locBtn = V.Button(V.Box(V.H(6, Sym.Icon(_location == "Workspace Root" ? "folder" : _location == "Current Folder" ? "folder.fill" : "folder.badge.plus", 11, t.Primary), V.T(_location, 11.5, FontWeights.Medium, t.Primary), Sym.Icon("chevron.down", 8, t.Secondary, FontWeights.Bold)), V.P(10, 5), t.ElevatedBackground, 6, Subtle, 1), null);
            locBtn.MenuItems = () => new[] { "Workspace Root", "Current Folder", "Choose Location..." }.Select(l => new MenuItemSpec
            {
                Title = l, Checked = l == _location, Action = () => { _location = l; _subfolder = ""; if (l == "Choose Location...") PickDir(); BuildRight(); RenderFooter(); }
            }).ToList();
            var loc = V.H(8, locBtn);
            if (_location == "Choose Location...") loc.Children.Add(SheetWindow.Pill("Browse…", null, t.P(0.08), t.Primary, () => { PickDir(); BuildRight(); }));
            var locCol = V.VLead(7, caption("LOCATION"), loc);
            if (_det != null && _det.QuickFolders.Count > 0)
            {
                var chips = V.H(6);
                foreach (var f in _det.QuickFolders)
                {
                    string folder = f;
                    bool on = _subfolder == f;
                    chips.Children.Add(V.Button(V.Box(V.H(4, Sym.Icon("folder", 10, on ? t.Primary : t.Secondary), V.T(f, 11, FontWeights.Medium, on ? t.Primary : t.Secondary)), V.P(8, 4), on ? t.ElevatedBackground : Brushes.Transparent, 6, on ? Strong : Subtle, 1),
                        () => { _subfolder = _subfolder == folder ? "" : folder; BuildRight(); }));
                }
                locCol.Children.Add(chips);
            }
            if (_app.WorkspaceFolder == null && _location != "Choose Location...") locCol.Children.Add(V.T("No folder is open — the file opens unsaved.", 10.5, FontWeights.Normal, t.Secondary));

            var preview = new TextBox
            {
                Text = Template(), IsReadOnly = true, FontFamily = UIFonts.Code("editorFontName", "SF Mono"), FontSize = 12, Foreground = t.EditorText, Background = t.EditorBackground,
                BorderThickness = new Thickness(0), Padding = new Thickness(12), VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Auto
            };
            var previewHead = V.H(6, caption("TEMPLATE PREVIEW"), V.Sp(), Sym.Icon(Selected != null ? Selected.Icon : "doc.text", 11, t.Secondary), V.T(LangName, 11, FontWeights.Medium, t.Secondary));
            var previewBox = new Border { Child = preview, CornerRadius = new CornerRadius(8), BorderBrush = Subtle, BorderThickness = new Thickness(1), ClipToBounds = true };

            var grid = new Grid();
            for (int i = 0; i < 6; i++) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            grid.RowDefinitions[5].Height = new GridLength(1, GridUnitType.Star);
            var nameCol = V.VLead(7, caption("FILENAME"), V.Self(nameRow, Cross.Stretch), _pathLabel);
            nameCol.Align = Cross.Stretch;
            UIElement[] rows = { nameCol, V.Line(Subtle, true), locCol, V.Line(Subtle, true), previewHead, previewBox };
            for (int i = 0; i < rows.Length; i++)
            {
                var fe = (FrameworkElement)rows[i];
                fe.Margin = new Thickness(0, i == 0 ? 0 : (i == 5 ? 8 : 16), 0, 0);
                Grid.SetRow(fe, i);
                grid.Children.Add(fe);
            }
            _right.Child = V.Box(grid, V.P(18), t.WorkspaceBackground, 0);
            _nameBox.CaretIndex = _nameBox.Text.Length;
        }

        string Template()
        {
            return NewFileCatalog.Template(_lang, LangName);
        }

        void RenderFooter()
        {
            var t = Theme.Current;
            var cancel = V.Button(V.Box(V.T("Cancel", 12, FontWeights.Medium, t.Primary), V.P(14, 6), t.ElevatedBackground, 7, Subtle, 1), Close);
            var create = V.Button(V.Box(V.T("Create File", 12, FontWeights.SemiBold, t.IsDark ? Brushes.Black : Brushes.White), V.P(16, 6), t.Primary, 7), Create);
            _footer.Child = V.Box(V.H(8, Sym.Icon(Selected != null ? Selected.Icon : "doc.text", 13, t.Secondary), V.T(LangName + " · ." + Ext, 11.5, FontWeights.Medium, t.Secondary), V.Sp(), cancel, create), V.P(18, 12), t.PanelBackground, 0);
        }

        void PickDir()
        {
            var p = Native.PickFolder("Select Folder", _customDir ?? _app.WorkspaceFolder);
            if (p != null) _customDir = p;
        }

        void Create()
        {
            string content = Template();
            string dir = Directory_;
            string name = PreviewName;
            string lang = _lang.StartsWith("roblox-") || _lang == "luau" ? "lua" : _lang;
            if (dir != null)
            {
                try
                {
                    Directory.CreateDirectory(dir);
                    name = NewFileCatalog.Unique(dir, name);
                    string path = Path.Combine(dir, name);
                    File.WriteAllText(path, content.Replace("\n", "\r\n"), new UTF8Encoding(false));
                    CollabHooks.FileEvent("write", path, null, content);
                    Close();
                    _app.LoadFile(path);
                    _app.RefreshFileTree();
                    return;
                }
                catch (IOException ex) { MessageBox.Show(this, "Could not create the file: " + ex.Message, "New File"); return; }
                catch (UnauthorizedAccessException ex) { MessageBox.Show(this, "Could not create the file: " + ex.Message, "New File"); return; }
            }
            Close();
            _app.OpenFiles.Add(new CodeFile { Path = name, Name = name, Content = content, Language = IsCustom ? "text" : lang, IsUnsaved = true });
            _app.CurrentFileIndex = _app.OpenFiles.Count - 1;
            if (_app.Surface == Surface.Editor) _app.Mode = EditorMode.Code;
            _app.Notify("files");
        }
    }
}
