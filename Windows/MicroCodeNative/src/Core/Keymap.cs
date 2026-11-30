// User-editable keymap (README §1.9): one table of commands and their default chords, mirrored from the macOS menu
// commands (MicroCodeApp.swift) with ⌘ → Ctrl, ⌥ → Alt and ⌃ → Ctrl+Alt. %APPDATA%\MicroCode\keymap.json overrides it:
//   { "version": 1, "bindings": { "code.run": "F5", "tab.next": ["Ctrl+Tab", "Ctrl+PageDown"], "git.pull": "" } }
// An empty string or [] unbinds a command. The file is watched and re-applied when saved.
// Mac collisions resolved here instead of copied: ⌘⌃R (Git refresh) vs ⌘⌥R (Refactor) → Git refresh is Ctrl+Alt+F5;
// ⌘⌥P (Pull) vs Device Dock → Pull is Ctrl+Alt+L; ⌃E (Extension Studio) vs ⌘⌥E (Explain) → Extension Studio is Ctrl+Shift+X.
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;
using System.Windows.Input;

namespace MicroCode.Core
{
    public class KeyChord
    {
        public Key Key;
        public ModifierKeys Mods;
        public bool SameAs(KeyChord o) { return o != null && o.Key == Key && o.Mods == Mods; }
        public override string ToString() { return Keymap.Format(this); }
    }

    public class KeymapCommand
    {
        public string Id, Title, Category;
        public string[] Defaults;
        /// <summary>Only bound in the full IDE (hidden in the MicroCode AI edition).</summary>
        public bool IdeOnly;
    }

    public static class Keymap
    {
        public static readonly List<KeymapCommand> Commands = new List<KeymapCommand>();
        static Dictionary<string, List<KeyChord>> _effective;
        static FileSystemWatcher _watcher;
        public static readonly List<string> LoadErrors = new List<string>();
        /// <summary>Raised (on a worker thread) after the keymap file changed and was reloaded.</summary>
        public static event Action Changed;

        static void C(string cat, string id, string title, bool ideOnly, params string[] chords)
        {
            Commands.Add(new KeymapCommand { Id = id, Title = title, Category = cat, Defaults = chords, IdeOnly = ideOnly });
        }

        static Keymap()
        {
            C("File", "app.settings", "Settings…", false, "Ctrl+,");
            C("File", "file.new", "New File…", true, "Ctrl+N");
            C("File", "agent.new", "New AI Conversation", false, "Ctrl+Shift+N");
            C("File", "file.open", "Open File…", false, "Ctrl+O");
            C("File", "folder.open", "Open Folder…", false, "Ctrl+Shift+O");
            C("File", "tab.close", "Close Tab", true, "Ctrl+W");
            C("File", "tab.closeOthers", "Close Other Tabs", true, "Ctrl+Alt+W");
            C("File", "workspace.close", "Close Workspace", false, "Ctrl+Shift+W");
            C("File", "tab.next", "Next Tab", true, "Ctrl+Tab", "Ctrl+PageDown", "Ctrl+]");
            C("File", "tab.previous", "Previous Tab", true, "Ctrl+Shift+Tab", "Ctrl+PageUp", "Ctrl+[");
            C("File", "file.save", "Save", true, "Ctrl+S");
            C("File", "file.saveAs", "Save As…", true, "Ctrl+Shift+S");
            C("Code", "code.run", "Run Code", true, "Ctrl+R");
            C("Code", "code.build", "Build Project", true, "Ctrl+Shift+B");
            C("Code", "code.stop", "Stop Execution", true, "Ctrl+.", "Shift+F5");
            C("Code", "search.find", "Find in Workspace…", true, "Ctrl+Shift+F");
            C("Code", "search.replace", "Replace in Workspace…", true, "Ctrl+Shift+H");
            C("Code", "ai.refactor", "Refactor with AI", true, "Ctrl+Alt+R");
            C("Code", "ai.explain", "Explain Code", true, "Ctrl+Alt+E");
            C("Code", "ai.analysis", "Code Analysis", true, "Ctrl+Alt+A");
            C("View", "view.sidebar", "Toggle Sidebar", false, "Ctrl+B");
            C("View", "view.inspector", "Toggle Preview & Inspector", false, "Ctrl+I");
            C("View", "view.context", "Toggle Context Inspector", false, "Ctrl+L");
            C("View", "view.console", "Toggle Terminal / Console", true, "Ctrl+J");
            C("View", "view.terminal", "Terminal", true, "Ctrl+Alt+T");
            C("View", "view.git", "Show Source Control", true, "Ctrl+Alt+G");
            C("View", "view.deviceDock", "Toggle Device Preview Dock", false, "Ctrl+Alt+P");
            C("View", "help.shortcuts", "Keyboard Shortcuts…", false, "Ctrl+/");
            C("View", "font.increase", "Increase Font Size", false, "Ctrl+=", "Ctrl+NumPlus");
            C("View", "font.decrease", "Decrease Font Size", false, "Ctrl+-", "Ctrl+NumMinus");
            C("View", "font.reset", "Reset Font Size", false, "Ctrl+0");
            C("Modes", "mode.welcome", "Welcome Dashboard", true, "Ctrl+Alt+0");
            C("Modes", "mode.code", "Code Editor", true, "Ctrl+Alt+1");
            C("Modes", "mode.agent", "AI Agent Workspace", true, "Ctrl+Alt+2");
            C("Modes", "mode.notebook", "Cell Mode (Notebook)", true, "Ctrl+Alt+3");
            C("Modes", "mode.playground", "Playground Mode", true, "Ctrl+Alt+4");
            C("Modes", "mode.science", "Science Mode", true, "Ctrl+Alt+5");
            C("Modes", "mode.browser", "IDE Web Browser", true, "Ctrl+Alt+6");
            C("Modes", "mode.remote", "Remote Explorer (SSH)", true, "Ctrl+Alt+7");
            C("Modes", "mode.embedded", "Embed & IoT Studio", true, "Ctrl+Alt+8");
            C("Modes", "mode.api", "API Studio", true, "Ctrl+Alt+9");
            C("Modes", "mode.extensions", "Extension Studio", true, "Ctrl+Shift+X");
            C("Git", "git.refresh", "Refresh Status", true, "Ctrl+Alt+F5");
            C("Git", "git.commit", "Commit Changes…", true);
            C("Git", "git.push", "Push", true, "Ctrl+Shift+P");
            C("Git", "git.pull", "Pull", true, "Ctrl+Alt+L");
            C("Tools", "tools.runtimes", "Runtime Manager…", true);
            C("Tools", "tools.subagents", "SubAgent Monitor…", false);
            C("Tools", "tools.ecosystem", "Agent & Ecosystem Settings…", false);
            C("Tools", "tools.connections", "Connect External Agents…", false);
            C("Tools", "tools.keymap", "Open Keymap File", false);
        }

        public static string FilePath { get { return Path.Combine(Defaults.Dir, "keymap.json"); } }

        public static KeymapCommand Find(string id) { return Commands.FirstOrDefault(c => c.Id == id); }

        // ── chord parsing ──────────────────────────────────────────────
        static readonly Dictionary<string, Key> Named = new Dictionary<string, Key>(StringComparer.OrdinalIgnoreCase)
        {
            {",", Key.OemComma}, {".", Key.OemPeriod}, {"/", Key.OemQuestion}, {"[", Key.OemOpenBrackets}, {"]", Key.OemCloseBrackets},
            {"-", Key.OemMinus}, {"=", Key.OemPlus}, {"+", Key.OemPlus}, {"`", Key.OemTilde}, {";", Key.OemSemicolon}, {"'", Key.OemQuotes}, {"\\", Key.OemPipe},
            {"Tab", Key.Tab}, {"Enter", Key.Return}, {"Return", Key.Return}, {"Esc", Key.Escape}, {"Escape", Key.Escape}, {"Space", Key.Space},
            {"PageUp", Key.PageUp}, {"PgUp", Key.PageUp}, {"PageDown", Key.PageDown}, {"PgDn", Key.PageDown}, {"Home", Key.Home}, {"End", Key.End},
            {"Delete", Key.Delete}, {"Del", Key.Delete}, {"Backspace", Key.Back}, {"Insert", Key.Insert}, {"Ins", Key.Insert},
            {"Up", Key.Up}, {"Down", Key.Down}, {"Left", Key.Left}, {"Right", Key.Right},
            {"NumPlus", Key.Add}, {"NumMinus", Key.Subtract}, {"NumMultiply", Key.Multiply}, {"NumDivide", Key.Divide}
        };

        /// <summary>Parses "Ctrl+Shift+B", "Ctrl++", "Shift+F5", "Ctrl+Alt+0". Modifier names: Ctrl/Control, Shift, Alt/Option, Win/Meta.</summary>
        public static bool TryParse(string text, out KeyChord chord)
        {
            chord = null;
            if (string.IsNullOrWhiteSpace(text)) return false;
            string s = text.Trim();
            var parts = new List<string>();
            // a trailing "++" means the "+" key itself
            bool plusKey = s.EndsWith("++") || s == "+";
            if (plusKey) s = s.Substring(0, s.Length - (s == "+" ? 1 : 2));
            foreach (var p in s.Split('+')) if (p.Trim().Length > 0) parts.Add(p.Trim());
            if (plusKey) parts.Add("+");
            if (parts.Count == 0) return false;
            var mods = ModifierKeys.None;
            for (int i = 0; i < parts.Count - 1; i++)
            {
                string m = parts[i].ToLowerInvariant();
                if (m == "ctrl" || m == "control" || m == "cmd") mods |= ModifierKeys.Control;
                else if (m == "shift") mods |= ModifierKeys.Shift;
                else if (m == "alt" || m == "option" || m == "opt") mods |= ModifierKeys.Alt;
                else if (m == "win" || m == "meta" || m == "super") mods |= ModifierKeys.Windows;
                else return false;
            }
            Key key;
            if (!TryParseKey(parts[parts.Count - 1], out key)) return false;
            chord = new KeyChord { Key = key, Mods = mods };
            return true;
        }

        static bool TryParseKey(string k, out Key key)
        {
            key = Key.None;
            if (Named.TryGetValue(k, out key)) return true;
            if (k.Length == 1 && char.IsLetter(k[0]) && k[0] < 128) { key = (Key)Enum.Parse(typeof(Key), k.ToUpperInvariant()); return true; }
            if (k.Length == 1 && char.IsDigit(k[0])) { key = (Key)((int)Key.D0 + (k[0] - '0')); return true; }
            if (k.Length >= 2 && (k[0] == 'F' || k[0] == 'f'))
            {
                int n;
                if (int.TryParse(k.Substring(1), out n) && n >= 1 && n <= 24) { key = (Key)((int)Key.F1 + n - 1); return true; }
            }
            if (k.StartsWith("Num", StringComparison.OrdinalIgnoreCase) && k.Length == 4 && char.IsDigit(k[3])) { key = (Key)((int)Key.NumPad0 + (k[3] - '0')); return true; }
            return false;
        }

        public static string Format(KeyChord c)
        {
            if (c == null) return "";
            var sb = new StringBuilder();
            if ((c.Mods & ModifierKeys.Control) != 0) sb.Append("Ctrl+");
            if ((c.Mods & ModifierKeys.Alt) != 0) sb.Append("Alt+");
            if ((c.Mods & ModifierKeys.Shift) != 0) sb.Append("Shift+");
            if ((c.Mods & ModifierKeys.Windows) != 0) sb.Append("Win+");
            sb.Append(KeyName(c.Key));
            return sb.ToString();
        }

        static string KeyName(Key k)
        {
            if (k >= Key.D0 && k <= Key.D9) return ((char)('0' + (k - Key.D0))).ToString();
            if (k >= Key.NumPad0 && k <= Key.NumPad9) return "Num" + (k - Key.NumPad0);
            if (k >= Key.A && k <= Key.Z) return k.ToString();
            if (k >= Key.F1 && k <= Key.F24) return k.ToString();
            switch (k)
            {
                case Key.OemComma: return ","; case Key.OemPeriod: return "."; case Key.OemQuestion: return "/";
                case Key.OemOpenBrackets: return "["; case Key.OemCloseBrackets: return "]"; case Key.OemMinus: return "-";
                case Key.OemPlus: return "="; case Key.OemTilde: return "`"; case Key.OemSemicolon: return ";"; case Key.OemQuotes: return "'";
                case Key.OemPipe: return "\\"; case Key.Return: return "Enter"; case Key.Escape: return "Esc"; case Key.Back: return "Backspace";
                case Key.PageUp: return "PageUp"; case Key.PageDown: return "PageDown"; // Prior / Next share these values
                case Key.Add: return "NumPlus"; case Key.Subtract: return "NumMinus"; case Key.Multiply: return "NumMultiply"; case Key.Divide: return "NumDivide";
                default: return k.ToString();
            }
        }

        // ── defaults + user overrides ──────────────────────────────────
        public static Dictionary<string, List<KeyChord>> DefaultBindings()
        {
            var d = new Dictionary<string, List<KeyChord>>();
            foreach (var c in Commands)
            {
                var list = new List<KeyChord>();
                foreach (var s in c.Defaults) { KeyChord k; if (TryParse(s, out k)) list.Add(k); }
                d[c.Id] = list;
            }
            return d;
        }

        /// <summary>Applies the user's keymap.json text on top of the defaults. Unknown commands and unparsable chords are
        /// reported in errors and skipped; the rest of the file still applies.</summary>
        public static Dictionary<string, List<KeyChord>> Merge(string json, List<string> errors)
        {
            var d = DefaultBindings();
            if (string.IsNullOrWhiteSpace(json)) return d;
            object root;
            try { root = new JavaScriptSerializer().DeserializeObject(json); }
            catch (Exception ex) { if (errors != null) errors.Add("keymap.json is not valid JSON: " + ex.Message); return d; }
            var obj = root as Dictionary<string, object>;
            if (obj == null) { if (errors != null) errors.Add("keymap.json must be a JSON object."); return d; }
            object b;
            var bindings = obj.TryGetValue("bindings", out b) ? b as Dictionary<string, object> : obj;
            if (bindings == null) { if (errors != null) errors.Add("\"bindings\" must be an object of command → chord(s)."); return d; }
            foreach (var kv in bindings)
            {
                if (kv.Key == "version") continue;
                if (!d.ContainsKey(kv.Key)) { if (errors != null) errors.Add("Unknown command: " + kv.Key); continue; }
                var list = new List<KeyChord>();
                var chords = new List<string>();
                if (kv.Value is string) chords.Add((string)kv.Value);
                else if (kv.Value is IEnumerable) foreach (var o in (IEnumerable)kv.Value) if (o is string) chords.Add((string)o);
                foreach (var s in chords)
                {
                    if (s.Trim().Length == 0) continue;
                    KeyChord k;
                    if (TryParse(s, out k)) list.Add(k);
                    else if (errors != null) errors.Add(kv.Key + ": cannot parse \"" + s + "\"");
                }
                d[kv.Key] = list;
            }
            return d;
        }

        /// <summary>Chords bound to more than one command: "Ctrl+Alt+R → ai.refactor, git.refresh".</summary>
        public static List<string> Conflicts(Dictionary<string, List<KeyChord>> map)
        {
            var seen = new Dictionary<string, List<string>>();
            foreach (var kv in map)
                foreach (var k in kv.Value)
                {
                    string f = Format(k);
                    List<string> ids;
                    if (!seen.TryGetValue(f, out ids)) { ids = new List<string>(); seen[f] = ids; }
                    if (!ids.Contains(kv.Key)) ids.Add(kv.Key);
                }
            return seen.Where(kv => kv.Value.Count > 1).Select(kv => kv.Key + " → " + string.Join(", ", kv.Value)).OrderBy(s => s).ToList();
        }

        public static Dictionary<string, List<KeyChord>> Effective
        {
            get { if (_effective == null) Load(); return _effective; }
        }

        public static void Load()
        {
            var errors = new List<string>();
            string text = null;
            try { if (File.Exists(FilePath)) text = File.ReadAllText(FilePath); }
            catch (IOException ex) { errors.Add("Cannot read keymap.json: " + ex.Message); }
            catch (UnauthorizedAccessException ex) { errors.Add("Cannot read keymap.json: " + ex.Message); }
            var map = Merge(text, errors);
            foreach (var c in Conflicts(map)) errors.Add("Conflict: " + c);
            lock (LoadErrors) { LoadErrors.Clear(); LoadErrors.AddRange(errors); }
            _effective = map;
        }

        public static List<KeyChord> For(string id)
        {
            List<KeyChord> l;
            return Effective.TryGetValue(id, out l) ? l : new List<KeyChord>();
        }

        /// <summary>The first chord of a command for menus ("Ctrl+Shift+B"), or null when unbound.</summary>
        public static string Display(string id)
        {
            var l = For(id);
            return l.Count > 0 ? Format(l[0]) : null;
        }

        public static string DisplayAll(string id)
        {
            return string.Join(" / ", For(id).Select(k => Format(k)));
        }

        /// <summary>The keymap.json written on first "Open Keymap File": every command with its current chords.</summary>
        public static string FileText(Dictionary<string, List<KeyChord>> map)
        {
            var sb = new StringBuilder();
            sb.Append("{\r\n  \"version\": 1,\r\n  \"bindings\": {\r\n");
            for (int i = 0; i < Commands.Count; i++)
            {
                var c = Commands[i];
                List<KeyChord> l;
                if (!map.TryGetValue(c.Id, out l)) l = new List<KeyChord>();
                string val = l.Count == 1 ? Quote(Format(l[0])) : "[" + string.Join(", ", l.Select(k => Quote(Format(k)))) + "]";
                sb.Append("    ").Append(Quote(c.Id)).Append(": ").Append(val).Append(i < Commands.Count - 1 ? "," : "").Append("\r\n");
            }
            sb.Append("  }\r\n}\r\n");
            return sb.ToString();
        }

        static string Quote(string s) { return "\"" + s.Replace("\\", "\\\\").Replace("\"", "\\\"") + "\""; }

        /// <summary>Creates keymap.json with the current bindings if it does not exist yet; returns its path.</summary>
        public static string EnsureFile()
        {
            try
            {
                if (!File.Exists(FilePath))
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(FilePath));
                    File.WriteAllText(FilePath, FileText(Effective), new UTF8Encoding(false));
                }
            }
            catch (IOException ex) { System.Diagnostics.Debug.WriteLine("keymap write: " + ex.Message); }
            catch (UnauthorizedAccessException ex) { System.Diagnostics.Debug.WriteLine("keymap write: " + ex.Message); }
            return FilePath;
        }

        /// <summary>Reloads keymap.json whenever it is saved (debounced by the caller re-binding on the UI thread).</summary>
        public static void Watch()
        {
            if (_watcher != null) return;
            try
            {
                Directory.CreateDirectory(Defaults.Dir);
                _watcher = new FileSystemWatcher(Defaults.Dir, "keymap.json") { NotifyFilter = NotifyFilters.LastWrite | NotifyFilters.FileName | NotifyFilters.Size };
                FileSystemEventHandler h = delegate
                {
                    System.Threading.Thread.Sleep(150);
                    Load();
                    var ev = Changed;
                    if (ev != null) ev();
                };
                _watcher.Changed += h; _watcher.Created += h; _watcher.Deleted += h;
                _watcher.Renamed += delegate(object s, RenamedEventArgs e) { h(s, e); };
                _watcher.EnableRaisingEvents = true;
            }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine("keymap watch: " + ex.Message); }
        }
    }
}
