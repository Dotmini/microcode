// Port of RuntimeManagerView.swift + Services/RuntimeManager.swift (screenshots 40-41): detect the language runtimes on this PC
// and install missing ones. Windows equivalent of the Mac's portable downloads: the Windows Package Manager (winget), run in a
// visible console so the user sees the package and its license prompt; a download page when winget or a package id is missing.
// Not ported: the Arc toolchain card (macOS-only self-updater for the Arc compiler source tree).
// Version strings are normalized once ("v22.23.2" → "22.23.2") and shown with a single "v" — the Mac shows "vv22.23.2".
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public class RuntimeSpec
    {
        public string Name, Glyph, VersionArgs = "--version", WingetId, DownloadUrl, Tint;
        /// <summary>Executable names tried in order (PATH, then the usual install folders).</summary>
        public string[] Binaries;
        /// <summary>Extra folders (environment variables expanded, "*" = newest matching child) searched after PATH.</summary>
        public string[] Folders = new string[0];
        public bool CorePack;
    }

    public class RuntimeStatus
    {
        public RuntimeSpec Spec;
        public bool Installed, Installing;
        public string Version, Path, Message = "";
    }

    public static class RuntimeManagerService
    {
        public static readonly List<RuntimeSpec> Specs = new List<RuntimeSpec>();
        public static readonly List<RuntimeStatus> Statuses = new List<RuntimeStatus>();
        public static bool Detecting;
        public static DateTime? LastScan;
        public static string ErrorMessage;
        /// <summary>Raised on any thread when a status changes.</summary>
        public static event Action Changed;
        static readonly object Gate = new object();

        static void S(string name, string glyph, string tint, string winget, string url, bool core, string versionArgs, string[] bins, params string[] folders)
        {
            var s = new RuntimeSpec { Name = name, Glyph = glyph, Tint = tint, WingetId = winget, DownloadUrl = url, CorePack = core, Binaries = bins, Folders = folders };
            if (versionArgs != null) s.VersionArgs = versionArgs;
            Specs.Add(s);
            Statuses.Add(new RuntimeStatus { Spec = s });
        }

        static RuntimeManagerService()
        {
            // same order and set as RuntimeType.allCases on the Mac
            S("Python", "🐍", "yellow", "Python.Python.3.12", "https://www.python.org/downloads/windows/", true, null, new[] { "python", "py" }, @"%LOCALAPPDATA%\Programs\Python\Python3*", @"%ProgramFiles%\Python3*");
            S("Node.js", "⬢", "green", "OpenJS.NodeJS.LTS", "https://nodejs.org/en/download", true, null, new[] { "node" }, @"%ProgramFiles%\nodejs", @"%APPDATA%\nvm\v*");
            S("Bun", "🥟", "green", "Oven-sh.Bun", "https://bun.sh/docs/installation", true, null, new[] { "bun" }, @"%USERPROFILE%\.bun\bin");
            S("Deno", "🦕", "green", "DenoLand.Deno", "https://docs.deno.com/runtime/getting_started/installation/", false, null, new[] { "deno" }, @"%USERPROFILE%\.deno\bin");
            S("R", "Ⓡ", "yellow", "RProject.R", "https://cran.r-project.org/bin/windows/base/", false, null, new[] { "Rscript" }, @"%ProgramFiles%\R\R-*\bin");
            S("Julia", "●", "yellow", "Julialang.Julia", "https://julialang.org/downloads/", false, null, new[] { "julia" }, @"%LOCALAPPDATA%\Programs\Julia*\bin");
            S("Java", "☕", "red", "EclipseAdoptium.Temurin.21.JDK", "https://adoptium.net/temurin/releases/", true, "-version", new[] { "java" }, @"%JAVA_HOME%\bin", @"%ProgramFiles%\Eclipse Adoptium\jdk-*\bin", @"%ProgramFiles%\Java\jdk-*\bin");
            S("Kotlin", "◆", "red", null, "https://kotlinlang.org/docs/command-line.html", false, "-version", new[] { "kotlinc" });
            S("C", "C", "blue", "LLVM.LLVM", "https://github.com/llvm/llvm-project/releases", true, null, new[] { "clang", "gcc" }, @"%ProgramFiles%\LLVM\bin", @"C:\msys64\ucrt64\bin", @"C:\msys64\mingw64\bin");
            S("C++", "C++", "blue", "LLVM.LLVM", "https://github.com/llvm/llvm-project/releases", true, null, new[] { "clang++", "g++" }, @"%ProgramFiles%\LLVM\bin", @"C:\msys64\ucrt64\bin", @"C:\msys64\mingw64\bin");
            S("Go", "🐹", "cyan", "GoLang.Go", "https://go.dev/dl/", true, "version", new[] { "go" }, @"%ProgramFiles%\Go\bin");
            S("Rust", "🦀", "orange", "Rustlang.Rustup", "https://rustup.rs/", false, null, new[] { "rustc" }, @"%USERPROFILE%\.cargo\bin");
            S("Swift", "🐦", "orange", "Swift.Toolchain", "https://www.swift.org/install/windows/", false, null, new[] { "swift" }, @"%LOCALAPPDATA%\Programs\Swift\Toolchains\*\usr\bin");
            S(".NET", "🔷", "purple", "Microsoft.DotNet.SDK.8", "https://dotnet.microsoft.com/download", false, null, new[] { "dotnet" }, @"%ProgramFiles%\dotnet");
            S("Ruby", "💎", "purple", "RubyInstallerTeam.Ruby.3.3", "https://rubyinstaller.org/downloads/", false, null, new[] { "ruby" }, @"C:\Ruby3*\bin");
            S("PHP", "🐘", "purple", null, "https://windows.php.net/download/", false, null, new[] { "php" }, @"C:\php", @"C:\tools\php*");
            S("Lua", "🌙", "purple", null, "https://luabinaries.sourceforge.net/download.html", false, "-v", new[] { "lua", "lua54", "lua5.4" });
        }

        public static RuntimeStatus Find(string name) { lock (Gate) return Statuses.FirstOrDefault(s => s.Spec.Name == name); }

        static void Raise() { var c = Changed; if (c != null) { try { c(); } catch (Exception ex) { Debug.WriteLine("runtime observer: " + ex.Message); } } }

        // ── version parsing ────────────────────────────────────────────
        static readonly Regex VersionRx = new Regex(@"(?:^|[^\w.])(?:v|go)?(\d+\.\d+(?:\.\d+)*(?:[-+][0-9A-Za-z.]+)?)", RegexOptions.Compiled);

        /// <summary>The bare version from a runtime's banner: "v22.23.2" → "22.23.2", "go version go1.23.4 windows/amd64" →
        /// "1.23.4", "openjdk version \"21.0.5\" 2024-10-15" → "21.0.5", "Python 3.12.7" → "3.12.7". Null when none is found.</summary>
        public static string ParseVersion(string output)
        {
            if (string.IsNullOrEmpty(output)) return null;
            foreach (var raw in output.Replace("\r", "").Split('\n'))
            {
                string line = raw.Trim().Replace("\"", " ");
                if (line.Length == 0) continue;
                var m = VersionRx.Match(line);
                if (m.Success) return m.Groups[1].Value;
            }
            return null;
        }

        /// <summary>Strips any leading "v"/"V" so a display "v" is never doubled.</summary>
        public static string NormalizeVersion(string v)
        {
            if (string.IsNullOrWhiteSpace(v)) return null;
            string s = v.Trim();
            while (s.Length > 1 && (s[0] == 'v' || s[0] == 'V')) s = s.Substring(1);
            return s;
        }

        public static string DisplayVersion(string v)
        {
            string n = NormalizeVersion(v);
            return n == null ? null : "v" + n;
        }

        // ── detection ──────────────────────────────────────────────────
        /// <summary>Picks up PATH entries added by installers since the app started (winget writes the registry, not our process).</summary>
        public static void RefreshProcessPath()
        {
            try
            {
                string machine = Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.Machine) ?? "";
                string user = Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.User) ?? "";
                string current = Environment.GetEnvironmentVariable("PATH") ?? "";
                var parts = new List<string>();
                foreach (var p in (current + ";" + machine + ";" + user).Split(';'))
                {
                    string e = Environment.ExpandEnvironmentVariables(p.Trim());
                    if (e.Length > 0 && !parts.Any(x => string.Equals(x.TrimEnd('\\'), e.TrimEnd('\\'), StringComparison.OrdinalIgnoreCase))) parts.Add(e);
                }
                Environment.SetEnvironmentVariable("PATH", string.Join(";", parts));
            }
            catch (Exception ex) { Debug.WriteLine("PATH refresh: " + ex.Message); }
        }

        static readonly string[] ExeExts = { ".exe", ".cmd", ".bat" };

        /// <summary>Folders for a spec with environment variables expanded and "*" resolved to the newest matching child.</summary>
        public static List<string> ExpandFolders(string[] patterns)
        {
            var list = new List<string>();
            foreach (var pat in patterns)
            {
                string p = Environment.ExpandEnvironmentVariables(pat);
                if (p.Contains("%")) continue; // unset variable
                int star = p.IndexOf('*');
                if (star < 0) { if (Directory.Exists(p)) list.Add(p); continue; }
                int sep = p.LastIndexOf('\\', star);
                if (sep < 0) continue;
                string parent = p.Substring(0, sep), pattern = p.Substring(sep + 1), rest = "";
                int next = pattern.IndexOf('\\');
                if (next >= 0) { rest = pattern.Substring(next + 1); pattern = pattern.Substring(0, next); }
                try
                {
                    if (!Directory.Exists(parent)) continue;
                    foreach (var d in Directory.GetDirectories(parent, pattern).OrderByDescending(x => x, StringComparer.OrdinalIgnoreCase))
                    {
                        string full = rest.Length > 0 ? Path.Combine(d, rest) : d;
                        if (full.Contains("*")) list.AddRange(ExpandFolders(new[] { full }));
                        else if (Directory.Exists(full)) list.Add(full);
                    }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
            return list;
        }

        static string Resolve(RuntimeSpec spec)
        {
            string pathEnv = Environment.GetEnvironmentVariable("PATH") ?? "";
            var dirs = pathEnv.Split(';').Select(d => d.Trim()).Where(d => d.Length > 0).ToList();
            dirs.AddRange(ExpandFolders(spec.Folders));
            foreach (var bin in spec.Binaries)
                foreach (var d in dirs)
                    foreach (var ext in ExeExts)
                    {
                        string full;
                        try { full = Path.Combine(d, bin + ext); } catch (ArgumentException) { continue; }
                        if (!File.Exists(full)) continue;
                        // the Microsoft Store "python.exe" alias in WindowsApps only opens the Store
                        if (full.IndexOf(@"\Microsoft\WindowsApps\", StringComparison.OrdinalIgnoreCase) >= 0 && (bin == "python" || bin == "py")) continue;
                        return full;
                    }
            return null;
        }

        static string VersionOf(RuntimeSpec spec, string exe)
        {
            bool script = exe.EndsWith(".cmd", StringComparison.OrdinalIgnoreCase) || exe.EndsWith(".bat", StringComparison.OrdinalIgnoreCase);
            var r = script ? StudioProcess.Run("cmd.exe", "/d /c \"\"" + exe + "\" " + spec.VersionArgs + "\"", null, 8000, null) : StudioProcess.Run(exe, spec.VersionArgs, null, 8000, null);
            if (r.TimedOut) return null;
            return ParseVersion((r.StdOut ?? "") + "\n" + (r.StdErr ?? ""));
        }

        public static void Detect(RuntimeStatus st)
        {
            string exe = Resolve(st.Spec);
            string ver = exe != null ? VersionOf(st.Spec, exe) : null;
            lock (Gate)
            {
                st.Path = exe;
                st.Installed = exe != null && ver != null;
                st.Version = NormalizeVersion(ver);
                if (st.Installed) st.Message = "";
            }
        }

        public static void DetectAll(bool force)
        {
            lock (Gate) { if (Detecting) return; if (!force && LastScan.HasValue) return; Detecting = true; }
            Raise();
            Task.Run(() =>
            {
                try
                {
                    RefreshProcessPath();
                    var snapshot = Statuses.ToList();
                    Parallel.ForEach(snapshot, new ParallelOptions { MaxDegreeOfParallelism = 4 }, st => { try { Detect(st); } catch (Exception ex) { Debug.WriteLine("detect " + st.Spec.Name + ": " + ex.Message); } });
                }
                finally
                {
                    lock (Gate) { Detecting = false; LastScan = DateTime.Now; }
                    Raise();
                }
            });
        }

        public static bool WingetAvailable { get { return StudioProcess.FindExecutable("winget") != null; } }

        /// <summary>Install through winget in a console window the user can watch (and answer license prompts in), then re-detect.
        /// Without winget or a package id the runtime's download page opens instead.</summary>
        public static void Install(RuntimeStatus st)
        {
            if (st == null || st.Installing) return;
            if (string.IsNullOrEmpty(st.Spec.WingetId) || !WingetAvailable)
            {
                ErrorMessage = st.Spec.Name + " has no Windows Package Manager install here — opening its download page.";
                Raise();
                try { Process.Start(new ProcessStartInfo(st.Spec.DownloadUrl) { UseShellExecute = true }); } catch (Exception ex) { Debug.WriteLine("open url: " + ex.Message); }
                return;
            }
            lock (Gate) { st.Installing = true; st.Message = "Installing with winget (" + st.Spec.WingetId + ")…"; }
            Raise();
            Task.Run(() =>
            {
                int code = -1;
                try
                {
                    var psi = new ProcessStartInfo("winget", "install --id " + st.Spec.WingetId + " --exact --source winget") { UseShellExecute = true };
                    using (var p = Process.Start(psi)) { if (p != null) { p.WaitForExit(); code = p.ExitCode; } }
                }
                catch (Exception ex) { lock (Gate) st.Message = "winget failed: " + ex.Message; }
                RefreshProcessPath();
                Detect(st);
                lock (Gate)
                {
                    st.Installing = false;
                    if (!st.Installed) st.Message = code == 0 ? "Installed — restart MicroCode if it is not on PATH yet." : (st.Message.StartsWith("winget failed") ? st.Message : "winget exited with code " + code + ".");
                }
                Raise();
            });
        }

        public static string Architecture
        {
            get
            {
                string a = Environment.GetEnvironmentVariable("PROCESSOR_ARCHITEW6432") ?? Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") ?? "";
                return a.Equals("AMD64", StringComparison.OrdinalIgnoreCase) ? "x64" : a.Equals("ARM64", StringComparison.OrdinalIgnoreCase) ? "ARM64" : a.Length > 0 ? a : (Environment.Is64BitOperatingSystem ? "x64" : "x86");
            }
        }
    }

    /// <summary>RuntimeManagerView: header (Install Core Pack, Refresh), runtime cards, footer (architecture, last scan).</summary>
    public class RuntimeManagerWindow : SheetWindow
    {
        readonly StackPanel _list = new StackPanel();
        readonly Border _footer = new Border();
        Btn _core, _refresh;
        string _lastError;

        public new static void Show()
        {
            if (Reactivate<RuntimeManagerWindow>()) return;
            var w = new RuntimeManagerWindow();
            ((Window)w).Show();
        }

        RuntimeManagerWindow() : base("Runtime Manager", 600, 560)
        {
            var t = Theme.Current;
            _core = Pill("Install Core Pack", "shippingbox", t.Accent, Brushes.White, () =>
            {
                foreach (var st in RuntimeManagerService.Statuses.Where(s => s.Spec.CorePack && !s.Installed && !s.Installing).ToList())
                    RuntimeManagerService.Install(st);
            });
            _refresh = Pill("Refresh", "arrow.clockwise", t.P(0.08), t.Primary, () => RuntimeManagerService.DetectAll(true));
            SetHeader("shippingbox", "Runtime Manager", "Install language runtimes for code execution", _core, _refresh);
            SetBody(new ScrollViewer { Content = V.Box(_list, V.P(14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            SetFooter(_footer);
            Action changed = () => Dispatcher.BeginInvoke(new Action(Render));
            RuntimeManagerService.Changed += changed;
            Closed += delegate { RuntimeManagerService.Changed -= changed; };
            Render();
            RuntimeManagerService.DetectAll(false);
        }

        static SolidColorBrush Tint(string name)
        {
            var t = Theme.Current;
            switch (name)
            {
                case "yellow": return t.SysYellow; case "green": return t.SysGreen; case "red": return t.SysRed; case "blue": return t.SysBlue;
                case "cyan": return t.SysCyan; case "orange": return t.SysOrange; default: return t.SysPurple;
            }
        }

        void Render()
        {
            var t = Theme.Current;
            bool busy = RuntimeManagerService.Detecting;
            _core.Opacity = busy ? 0.5 : 1; _core.IsHitTestVisible = !busy;
            _refresh.Opacity = busy ? 0.5 : 1; _refresh.IsHitTestVisible = !busy;
            _list.Children.Clear();
            foreach (var st in RuntimeManagerService.Statuses.ToList())
            {
                var s = st.Spec;
                var glyph = new Border { Width = 50, Height = 50, CornerRadius = new CornerRadius(12), Background = t.Op(Tint(s.Tint), 0.2) };
                var g = new TextBlock { Text = s.Glyph, FontSize = s.Glyph.Length > 2 ? 16 : 24, FontWeight = FontWeights.SemiBold, Foreground = t.Primary, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, FontFamily = new FontFamily("Segoe UI Emoji, Segoe UI") };
                glyph.Child = g;
                var title = V.H(6, V.T(s.Name, 13.5, FontWeights.SemiBold, t.Primary));
                if (st.Installed) title.Children.Add(Sym.Icon("checkmark.circle.fill", 11, t.SysGreen));
                var info = V.VLead(3, title);
                if (st.Installed)
                {
                    info.Children.Add(V.T(RuntimeManagerService.DisplayVersion(st.Version), 11, FontWeights.Normal, t.Secondary));
                    if (st.Path != null) { var p = V.T(st.Path, 10, FontWeights.Normal, t.Secondary); p.TextTrimming = TextTrimming.CharacterEllipsis; p.MaxWidth = 340; p.ToolTip = st.Path; info.Children.Add(p); }
                }
                else if (st.Installing) info.Children.Add(V.T(st.Message, 11, FontWeights.Normal, t.SysBlue));
                else if (busy && !RuntimeManagerService.LastScan.HasValue) info.Children.Add(V.T("Detecting…", 11, FontWeights.Normal, t.Secondary));
                else
                {
                    string how = !string.IsNullOrEmpty(s.WingetId) ? "winget " + s.WingetId : "download page";
                    info.Children.Add(V.T(st.Message.Length > 0 ? st.Message : "Not installed • " + how, 11, FontWeights.Normal, t.SysOrange));
                }
                UIElement action;
                if (st.Installing) action = new ProgressBar { IsIndeterminate = true, Width = 80, Height = 4 };
                else if (st.Installed) action = Sym.Icon("checkmark.circle.fill", 18, t.SysGreen);
                else { var rs = st; action = Pill("Install", "arrow.down.circle.fill", t.Accent, Brushes.White, () => RuntimeManagerService.Install(rs)); }
                var row = V.H(16, glyph, V.Flex(info), action);
                _list.Children.Add(new Border { Child = row, Padding = new Thickness(14), Margin = new Thickness(0, 0, 0, 12), CornerRadius = new CornerRadius(12), Background = t.ControlBackground });
            }
            var last = RuntimeManagerService.LastScan;
            var left = V.VLead(2,
                V.T("Architecture: " + RuntimeManagerService.Architecture, 11, FontWeights.Normal, t.Secondary),
                last.HasValue ? V.T("Last scan: " + last.Value.ToShortTimeString(), 10, FontWeights.Normal, t.Secondary) : (busy ? V.T("Scanning…", 10, FontWeights.Normal, t.Secondary) : null),
                V.T(RuntimeManagerService.WingetAvailable ? "Installs with the Windows Package Manager (winget)" : "winget not found — Install opens each runtime's download page", 10, FontWeights.Normal, t.S(0.7)));
            _footer.Child = V.H(8, left, V.Sp());
            string err = RuntimeManagerService.ErrorMessage;
            if (err != null && err != _lastError)
            {
                _lastError = err;
                RuntimeManagerService.ErrorMessage = null;
                MessageBox.Show(this, err, "Installation Note");
                _lastError = null;
            }
        }
    }
}
