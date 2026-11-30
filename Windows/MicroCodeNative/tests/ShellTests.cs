// Self-checking tests for the window shell and the new screens' non-UI logic: keymap parsing / merging / conflicts,
// Runtime Manager version parsing (no "vv22" double v) and folder expansion, New File rules, commit-message quoting,
// sub-agent monitor helpers and inference-model discovery parsers. Strict C# 5.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows.Input;
using MicroCode.Core;
using MicroCode.Views;

static class ShellTests
{
    static int _pass, _fail;

    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
        if (ok) _pass++; else _fail++;
    }

    [STAThread]
    static int Main()
    {
        string root = Path.Combine(Path.GetTempPath(), "mc-shell-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(root);
        Defaults.UseDir(Path.Combine(root, "appdata"));
        try
        {
            TestKeymap(root);
            TestRuntimeVersions(root);
            TestNewFile(root);
            TestCommitQuote();
            TestSubAgents(root);
            TestInference();
            TestPlayground();
            TestSsh();
            TestScience(root);
            TestVsix(root);
            TestEmbedded();
            TestCloudGpu();
            TestNotebookRemote();
        }
        catch (Exception ex) { Check(false, "Unhandled exception: " + ex); }
        finally { try { Directory.Delete(root, true); } catch { } }
        Console.WriteLine();
        Console.WriteLine(_pass + " passed, " + _fail + " failed");
        return _fail == 0 ? 0 : 1;
    }

    static void TestKeymap(string root)
    {
        KeyChord c;
        Check(Keymap.TryParse("Ctrl+Shift+B", out c) && c.Key == Key.B && c.Mods == (ModifierKeys.Control | ModifierKeys.Shift), "Keymap.TryParse Ctrl+Shift+B");
        Check(Keymap.TryParse("Ctrl+Alt+0", out c) && c.Key == Key.D0 && c.Mods == (ModifierKeys.Control | ModifierKeys.Alt), "Keymap.TryParse Ctrl+Alt+0 → D0");
        Check(Keymap.TryParse("Ctrl++", out c) && c.Key == Key.OemPlus && c.Mods == ModifierKeys.Control, "Keymap.TryParse Ctrl++ is the plus key");
        Check(Keymap.TryParse("Shift+F5", out c) && c.Key == Key.F5, "Keymap.TryParse Shift+F5");
        Check(Keymap.TryParse("ctrl+.", out c) && c.Key == Key.OemPeriod, "Keymap.TryParse is case-insensitive and maps '.'");
        Check(Keymap.TryParse("Ctrl+PgDn", out c) && c.Key == Key.PageDown, "Keymap.TryParse PgDn alias");
        Check(!Keymap.TryParse("Hyper+K", out c) && !Keymap.TryParse("", out c) && !Keymap.TryParse("Ctrl+Nope", out c), "Keymap.TryParse rejects unknown modifiers / keys / empty");
        Keymap.TryParse("Ctrl+Alt+R", out c);
        Check(Keymap.Format(c) == "Ctrl+Alt+R", "Keymap.Format round-trips Ctrl+Alt+R");
        Keymap.TryParse("Ctrl+]", out c);
        Check(Keymap.Format(c) == "Ctrl+]", "Keymap.Format prints bracket keys");

        var defaults = Keymap.DefaultBindings();
        Check(Keymap.Conflicts(defaults).Count == 0, "Default keymap has no conflicting chords (" + string.Join("; ", Keymap.Conflicts(defaults)) + ")");
        Func<string, string> first = id => defaults[id].Count > 0 ? Keymap.Format(defaults[id][0]) : "";
        Check(first("ai.refactor") == "Ctrl+Alt+R" && first("git.refresh") == "Ctrl+Alt+F5", "Ctrl+Alt+R clash resolved: Refactor keeps it, Git refresh is Ctrl+Alt+F5");
        bool modesOk = true;
        string[] modes = { "mode.welcome", "mode.code", "mode.agent", "mode.notebook", "mode.playground", "mode.science", "mode.browser", "mode.remote", "mode.embedded", "mode.api" };
        for (int i = 0; i < modes.Length; i++) if (first(modes[i]) != "Ctrl+Alt+" + i) modesOk = false;
        Check(modesOk, "Mode shortcuts are Ctrl+Alt+0…9 (README §1.9)");
        Check(first("git.pull") == "Ctrl+Alt+L" && first("view.deviceDock") == "Ctrl+Alt+P", "Pull vs Device Dock collision resolved (Ctrl+Alt+L / Ctrl+Alt+P)");
        Check(defaults["tab.next"].Count == 3, "Next Tab has Ctrl+Tab, Ctrl+PageDown and Ctrl+] (README §1.9)");

        var errors = new List<string>();
        var merged = Keymap.Merge("{ \"version\": 1, \"bindings\": { \"code.run\": \"F5\", \"git.pull\": \"\", \"tab.next\": [\"Ctrl+Tab\"], \"nope.cmd\": \"Ctrl+Q\", \"code.build\": \"Ctrl+Bogus\" } }", errors);
        Check(Keymap.Format(merged["code.run"][0]) == "F5" && merged["code.run"].Count == 1, "Keymap.Merge overrides a chord");
        Check(merged["git.pull"].Count == 0, "Keymap.Merge: empty string unbinds");
        Check(merged["tab.next"].Count == 1, "Keymap.Merge: array replaces the defaults");
        Check(errors.Any(e => e.Contains("nope.cmd")) && errors.Any(e => e.Contains("Ctrl+Bogus")), "Keymap.Merge reports unknown commands and bad chords");
        Check(merged["code.build"].Count == 0 && merged["file.save"].Count == 1, "Keymap.Merge keeps other defaults");
        var bad = new List<string>();
        var fallback = Keymap.Merge("{ not json", bad);
        Check(bad.Count == 1 && fallback["code.run"].Count == 1, "Keymap.Merge falls back to defaults on invalid JSON");
        var flat = Keymap.Merge("{ \"code.run\": \"Ctrl+F5\" }", null);
        Check(Keymap.Format(flat["code.run"][0]) == "Ctrl+F5", "Keymap.Merge accepts a flat object without \"bindings\"");
        var dup = Keymap.Merge("{ \"bindings\": { \"code.run\": \"Ctrl+B\" } }", null);
        Check(Keymap.Conflicts(dup).Any(x => x.StartsWith("Ctrl+B") && x.Contains("code.run") && x.Contains("view.sidebar")), "Keymap.Conflicts finds a user-made clash");

        string text = Keymap.FileText(defaults);
        var re = Keymap.Merge(text, errors = new List<string>());
        bool same = errors.Count == 0 && defaults.All(kv => re[kv.Key].Count == kv.Value.Count && re[kv.Key].Zip(kv.Value, (a, b) => a.SameAs(b)).All(x => x));
        Check(same, "Keymap.FileText round-trips through Merge" + (errors.Count > 0 ? " (" + string.Join("; ", errors) + ")" : ""));
        string path = Keymap.EnsureFile();
        Check(File.Exists(path) && path.StartsWith(Defaults.Dir), "Keymap.EnsureFile writes keymap.json into the data folder");
        File.WriteAllText(path, "{ \"bindings\": { \"code.run\": \"Ctrl+F9\" } }");
        Keymap.Load();
        Check(Keymap.Display("code.run") == "Ctrl+F9" && Keymap.Display("git.commit") == null, "Keymap.Load applies the user's file; unbound commands display null");
        File.Delete(path);
        Keymap.Load();
        Check(Keymap.Display("code.run") == "Ctrl+R", "Keymap.Load returns to defaults without a file");
    }

    static void TestRuntimeVersions(string root)
    {
        Check(RuntimeManagerService.ParseVersion("v22.23.2\n") == "22.23.2", "ParseVersion strips node's leading v");
        Check(RuntimeManagerService.DisplayVersion(RuntimeManagerService.ParseVersion("v22.23.2")) == "v22.23.2", "Node.js shows v22.23.2, not vv22.23.2");
        Check(RuntimeManagerService.DisplayVersion("v22.23.2") == "v22.23.2" && RuntimeManagerService.DisplayVersion("vv1.2") == "v1.2", "DisplayVersion never doubles the v");
        Check(RuntimeManagerService.ParseVersion("Python 3.12.7") == "3.12.7", "ParseVersion Python");
        Check(RuntimeManagerService.ParseVersion("go version go1.23.4 windows/amd64") == "1.23.4", "ParseVersion Go");
        Check(RuntimeManagerService.ParseVersion("openjdk version \"21.0.5\" 2024-10-15\nOpenJDK Runtime Environment Temurin-21.0.5+11") == "21.0.5", "ParseVersion Java (-version on stderr)");
        Check(RuntimeManagerService.ParseVersion("rustc 1.83.0 (90b35a623 2024-11-26)") == "1.83.0", "ParseVersion rustc");
        Check(RuntimeManagerService.ParseVersion("gcc.exe (Rev2, Built by MSYS2 project) 14.2.0") == "14.2.0", "ParseVersion MSYS2 gcc");
        Check(RuntimeManagerService.ParseVersion("info: kotlinc-jvm 2.1.0 (JRE 21.0.5+11-LTS)") == "2.1.0", "ParseVersion kotlinc");
        Check(RuntimeManagerService.ParseVersion("\r\n8.0.404\r\n") == "8.0.404", "ParseVersion dotnet");
        Check(RuntimeManagerService.ParseVersion("Lua 5.4.6  Copyright (C) 1994-2023 Lua.org, PUC-Rio") == "5.4.6", "ParseVersion Lua");
        Check(RuntimeManagerService.ParseVersion("no version here") == null && RuntimeManagerService.ParseVersion(null) == null, "ParseVersion returns null without a version");
        Check(RuntimeManagerService.Specs.Count == 17 && RuntimeManagerService.Specs.Any(s => s.Name == ".NET") && RuntimeManagerService.Specs.Count(s => s.CorePack) == 7, "Runtime list mirrors the Mac (17 runtimes, 7 in the Core Pack)");

        string pyRoot = Path.Combine(root, "Programs", "Python");
        Directory.CreateDirectory(Path.Combine(pyRoot, "Python311"));
        Directory.CreateDirectory(Path.Combine(pyRoot, "Python312", "Scripts"));
        var dirs = RuntimeManagerService.ExpandFolders(new[] { Path.Combine(pyRoot, "Python3*"), Path.Combine(pyRoot, "Python3*", "Scripts"), Path.Combine(root, "missing") });
        Check(dirs.Count == 3 && dirs[0].EndsWith("Python312") && dirs[2].EndsWith("Scripts"), "ExpandFolders resolves '*' newest-first and skips missing folders");
    }

    static void TestNewFile(string root)
    {
        Check(NewFileCatalog.FileName("", "python", "py", false) == "Untitled.py", "New file: empty name → Untitled.ext");
        Check(NewFileCatalog.FileName("main", "python", "py", false) == "main.py", "New file: appends the extension");
        Check(NewFileCatalog.FileName("main.PY", "python", "py", false) == "main.PY", "New file: keeps a matching extension");
        Check(NewFileCatalog.FileName("notes.txt", "python", "py", false) == "notes.txt", "New file: keeps a typed different extension");
        Check(NewFileCatalog.FileName("Init", "roblox-local", "client.luau", false) == "Init.client.luau", "New file: Roblox scripts get the compound extension");
        Check(NewFileCatalog.FileName("lib.v2", "custom_foo", "foo", true) == "lib.v2.foo", "New file: custom extension is always appended");
        File.WriteAllText(Path.Combine(root, "a.py"), "");
        File.WriteAllText(Path.Combine(root, "a 1.py"), "");
        Check(NewFileCatalog.Unique(root, "a.py") == "a 2.py" && NewFileCatalog.Unique(root, "b.py") == "b.py", "New file: collisions become 'name N.ext'");
        var d = NewFileCatalog.Detect(new[] { "package.json", "tsconfig.json", "src" }, null);
        Check(d.Label == "TypeScript" && d.Language == "tsx" && d.QuickFolders.SequenceEqual(new[] { "src" }), "New file: detects a TypeScript workspace");
        d = NewFileCatalog.Detect(new[] { "Cargo.toml", "src", "tests" }, null);
        Check(d.Label == "Rust" && d.Recommended[0] == "rust" && d.QuickFolders.Count == 2, "New file: detects a Rust workspace");
        d = NewFileCatalog.Detect(new[] { "default.project.json", "ReplicatedStorage", "StarterPlayer" }, @"C:\game\ReplicatedStorage\Mod.luau");
        Check(d.Label == "Roblox · Luau" && d.Language == "roblox-module" && d.Subfolder == "ReplicatedStorage", "New file: Roblox workspace follows the current file's folder");
        d = NewFileCatalog.Detect(new[] { "App.sln" }, null);
        Check(d.Language == "csharp", "New file: detects a .NET solution");
        Check(NewFileCatalog.Detect(new[] { "readme.txt" }, null).Label == null, "New file: no detection for an unknown folder");
        Check(NewFileCatalog.Template("python", "Python").Contains("def main()") && NewFileCatalog.Template("zig", "Zig") == "// New Zig file", "New file: templates match the Mac's");
        Check(NewFileCatalog.Languages.Select(l => l.Id).Distinct().Count() == NewFileCatalog.Languages.Count, "New file: language ids are unique");
        Check(NewFileCatalog.Languages.All(l => NewFileCatalog.Categories.Contains(l.Category)), "New file: every language has a known category");
    }

    static void TestCommitQuote()
    {
        Check(CommitSheet.GitQuote("fix: x") == "\"fix: x\"", "GitQuote plain");
        Check(CommitSheet.GitQuote("say \"hi\"") == "\"say \\\"hi\\\"\"", "GitQuote escapes quotes");
        Check(CommitSheet.GitQuote(@"path\") == "\"path\\\\\"", "GitQuote doubles a trailing backslash");
        Check(CommitSheet.GitQuote("a\nb") == "\"a b\"", "GitQuote flattens newlines");
    }

    static void TestSubAgents(string root)
    {
        string ws = Path.Combine(root, "subagent-ws");
        Directory.CreateDirectory(ws);
        var t0 = new DateTime(2026, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        Check(SubAgentSources.Elapsed(t0, t0.AddSeconds(42), DateTime.UtcNow) == "42s" && SubAgentSources.Elapsed(t0, t0.AddSeconds(187), DateTime.UtcNow) == "3m 7s", "SubAgent elapsed formatting (SubAgentDetailSheet)");
        Check(SubAgentSources.DisplayState("killed") == "Terminated" && SubAgentSources.DisplayState("running") == "Running", "SubAgent state names");
        var inst = SubAgentHarness.InvokeSubagent("research", "Explorer", "List the files", "inherit", ws);
        SubAgentHarness.WaitSubagent(inst.Id, 10000);
        var snap = new HarnessSubAgentSource().List().FirstOrDefault(s => s.Id == inst.Id);
        Check(snap != null && snap.Role == "Explorer" && snap.Prompt == "List the files" && snap.State == "completed" && snap.Report != null && snap.FinishedAt.HasValue, "HarnessSubAgentSource adapts SubAgentHarness instances");
    }

    static void TestInference()
    {
        Check(InferenceEngineDiscovery.TomlModel("# c\nmodel = \"gpt-5-codex\"\n[profiles.x]\nmodel = \"other\"") == "gpt-5-codex", "Codex config.toml model");
        Check(InferenceEngineDiscovery.JsonModel("{\"model\":\"claude-opus-4\"}", "model") == "claude-opus-4" && InferenceEngineDiscovery.JsonModel("{\"model\":{\"name\":\"gemini-2.5-pro\"}}", "model") == "gemini-2.5-pro", "JSON settings model");
        var models = InferenceEngineDiscovery.ParseModelList("Available models:\n- gemini-3-pro (default)\n2. claude-sonnet-4.5\n\nfoo\n");
        Check(models.SequenceEqual(new[] { "gemini-3-pro", "claude-sonnet-4.5" }), "CLI model list parsing");
        Check(AgentConnectionCatalog.All.Count == 11 && AgentConnectionCatalog.Find("claude").Title == "Claude Code", "Agent connection catalog (11 CLI agents)");
    }

    static void TestPlayground()
    {
        Check(PlaygroundData.VariableName("sales data-2024.csv") == "sales_data_2024_csv", "Playground data file variable name");
        Check(PlaygroundData.PathCode("python", "a.csv", @"C:\tmp\a.csv") == "a_csv = r'C:\\tmp\\a.csv'\n", "Playground inserts a raw-string path for Python");
        Check(PlaygroundData.PathCode("javascript", "a.json", @"C:\tmp\a.json") == "const a_json = 'C:/tmp/a.json';\n", "Playground inserts a forward-slash path for JavaScript");
        Check(PlaygroundData.Icon("x.csv") == "tablecells" && PlaygroundData.Icon("x.bin") == "doc", "Playground data file icons");
        Check(PlaygroundData.Previewable("html") && PlaygroundData.Previewable("markdown") && !PlaygroundData.Previewable("python"), "Playground GUI preview covers HTML and Markdown");
    }

    static void TestSsh()
    {
        Check(SshHostKeys.HostPattern("example.com", 22) == "example.com" && SshHostKeys.HostPattern("10.0.0.5", 2222) == "[10.0.0.5]:2222", "known_hosts host pattern ([host]:port off 22)");
        var fps = SshHostKeys.ParseFingerprints("256 SHA256:AbCdEf0123456789+/xyz example.com (ED25519)\r\n3072 SHA256:Zz9 example.com (RSA)\nbogus\n");
        Check(fps.Count == 2 && fps[0].Bits == 256 && fps[0].Hash == "SHA256:AbCdEf0123456789+/xyz" && fps[0].Type == "ED25519" && fps[1].Type == "RSA", "ssh-keygen -lf fingerprint parsing");
        Check(RemoteCloudPresets.All.Length == 5 && RemoteCloudPresets.All.First(p => p[0] == "aws")[3] == "ec2-user" && RemoteCloudPresets.All.First(p => p[0] == "azure")[3] == "azureuser", "Cloud presets carry the Mac's default users");
        Check(RemoteCloudPresets.ExpandHome(@"~\.ssh\id_ed25519").StartsWith(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)) && RemoteCloudPresets.ExpandHome(@"C:\k") == @"C:\k", "Key path ~ expansion");
    }

    static void TestScience(string root)
    {
        string pdb =
            "HEADER    TEST\n" +
            "ATOM      1  N   MET A   1      11.104   6.134  -6.504  1.00 80.00           N\n" +
            "ATOM      2  CA  MET A   1      11.639   6.071  -5.147  1.00 90.00           C\n" +
            "ATOM      3  CA  ALA A   2      12.000   7.000  -4.000  1.00 70.00           C\n" +
            "ATOM      4  CA  GLY B   1       1.000   2.000   3.000  1.00 60.00           C\n" +
            "HETATM    5  C1  LIG A 101       5.000   5.000   5.000  1.00 50.00           C\n" +
            "HETATM    6  O   HOH A 201       9.000   9.000   9.000  1.00 30.00           O\n" +
            "ENDMDL\n" +
            "ATOM      7  CA  MET A   1      99.000  99.000  99.000  1.00 10.00           C\n";
        var s = ProteinStructureParser.Parse(pdb, "pdb");
        Check(s.SourceAtomCount == 6 && s.ResidueCount == 3 && s.Chains.Count == 2 && s.LigandCount == 1, "PDB parse: atoms, residues, chains, ligands (waters excluded, first model only)");
        Check(s.MeanConfidence.HasValue && Math.Abs(s.MeanConfidence.Value - 63.333) < 0.01 && s.Backbone["A"].Count == 2 && s.Backbone["B"].Count == 1, "PDB parse: mean B-factor and CA backbone per chain");
        string cif =
            "data_test\nloop_\n_atom_site.group_PDB\n_atom_site.id\n_atom_site.label_atom_id\n_atom_site.label_comp_id\n_atom_site.auth_asym_id\n_atom_site.auth_seq_id\n_atom_site.Cartn_x\n_atom_site.Cartn_y\n_atom_site.Cartn_z\n_atom_site.B_iso_or_equiv\n_atom_site.pdbx_PDB_model_num\n" +
            "ATOM 1 CA MET A 1 1.0 2.0 3.0 91.5 1\nATOM 2 CA ALA A 2 2.0 3.0 4.0 88.5 1\nHETATM 3 \"C1'\" NAG A 301 0.5 0.5 0.5 70.0 1\nATOM 4 CA MET A 1 9.0 9.0 9.0 10.0 2\n#\n";
        var c = ProteinStructureParser.Parse(cif, "mmcif");
        Check(c.Format == "PDBx/mmCIF" && c.SourceAtomCount == 3 && c.ResidueCount == 2 && c.LigandCount == 1 && c.Backbone["A"].Count == 2, "mmCIF parse: atom_site loop, quoted atom ids, first model only");
        Check(ProteinStructureParser.KindOf("x.cif") == "Structures" && ProteinStructureParser.KindOf("x.a3m") == "Sequences" && ProteinStructureParser.KindOf("fig.png") == "Results" && ProteinStructureParser.KindOf("paper.tex") == "Papers" && ProteinStructureParser.KindOf("x.py") == null, "Science artifact kinds");
        string ws = Path.Combine(root, "science-ws");
        Directory.CreateDirectory(Path.Combine(ws, "data"));
        Directory.CreateDirectory(Path.Combine(ws, "node_modules"));
        File.WriteAllText(Path.Combine(ws, "data", "wt.pdb"), pdb);
        File.WriteAllText(Path.Combine(ws, "seq.fasta"), ">a\nMA\n");
        File.WriteAllText(Path.Combine(ws, "node_modules", "skip.pdb"), pdb);
        File.WriteAllText(Path.Combine(ws, "paper.tex"), "\\documentclass{article}");
        var idx = ProteinStructureParser.IndexArtifacts(ws, 1000);
        Check(idx["Structures"].Count == 1 && idx["Sequences"].Count == 1 && idx["Papers"].Count == 1 && idx["Results"].Count == 0, "Science project index skips node_modules");
    }

    static void TestVsix(string root)
    {
        string src = Path.Combine(root, "vsix-src");
        Directory.CreateDirectory(Path.Combine(src, "extension"));
        File.WriteAllText(Path.Combine(src, "extension", "package.json"), "{\"name\":\"hello-ext\",\"publisher\":\"acme\",\"displayName\":\"Hello Ext\",\"version\":\"1.2.3\",\"contributes\":{\"commands\":[{\"command\":\"a\"},{\"command\":\"b\"}],\"languages\":[{\"id\":\"x\"}]}}");
        File.WriteAllText(Path.Combine(src, "extension", "README.md"), "# Hello Ext\n");
        string vsix = Path.Combine(root, "hello.vsix");
        var asm = System.Reflection.Assembly.Load("System.IO.Compression.FileSystem, Version=4.0.0.0, Culture=neutral, PublicKeyToken=b77a5c561934e089");
        asm.GetType("System.IO.Compression.ZipFile").GetMethod("CreateFromDirectory", new[] { typeof(string), typeof(string) }).Invoke(null, new object[] { src, vsix });
        var ext = OpenVsxService.InstallFromVsix(vsix);
        Check(ext.Id == "acme.hello-ext" && ext.Version == "1.2.3" && Directory.Exists(ext.InstallPath) && ext.InstallPath.StartsWith(OpenVsxService.ExtensionsDir), "Install .VSIX unpacks into the extensions folder as publisher.name");
        Check(OpenVsxService.ListInstalled().Any(x => x.Id == "acme.hello-ext" && x.DisplayName == "Hello Ext"), "Installed list shows the VSIX extension");
        string readme = OpenVsxService.FindReadme(ext.InstallPath);
        Check(readme != null && File.ReadAllText(readme).StartsWith("# Hello Ext"), "README pane finds extension/README.md");
        var contrib = OpenVsxService.Contributions(File.ReadAllText(Path.Combine(ext.InstallPath, "extension", "package.json")));
        Check(contrib.SequenceEqual(new[] { "commands (2)", "languages (1)" }), "Contributions summary from package.json");
        bool threw = false;
        string bad = Path.Combine(root, "bad.vsix");
        string badSrc = Path.Combine(root, "bad-src");
        Directory.CreateDirectory(badSrc);
        File.WriteAllText(Path.Combine(badSrc, "x.txt"), "x");
        asm.GetType("System.IO.Compression.ZipFile").GetMethod("CreateFromDirectory", new[] { typeof(string), typeof(string) }).Invoke(null, new object[] { badSrc, bad });
        try { OpenVsxService.InstallFromVsix(bad); } catch (InvalidOperationException) { threw = true; }
        Check(threw, "Install .VSIX rejects a package without extension/package.json");
        Check(DbConnectionStore.DefaultName("SQLite", @"C:\data\app.db") == "app.db" && DbConnectionStore.DefaultName("PostgreSQL", "postgres://u@db.example.com/x") == "PostgreSQL · db.example.com", "DB connection default names");
        DbConnectionStore.Upsert(null, "SQLite", @"C:\data\app.db");
        DbConnectionStore.Upsert("Prod", "PostgreSQL", "-h db.example.com -d app");
        DbConnectionStore.Upsert(null, "SQLite", @"C:\data\app.db");
        var conns = DbConnectionStore.Load();
        Check(conns.Count == 2 && conns[0].Engine == "SQLite" && conns.Any(c => c.Name == "Prod"), "DB connections list: same engine + connection is one entry, most recent first");
        DbConnectionStore.Remove(conns[0].Id);
        Check(DbConnectionStore.Load().Count == 1, "DB connections list: forget removes an entry");
    }

    static void TestEmbedded()
    {
        var a = EmbeddedTools.ParsePlotLine("temp:23.5,hum:40");
        var b = EmbeddedTools.ParsePlotLine("1.5 2 -3e1");
        var c = EmbeddedTools.ParsePlotLine("x=1 y=abc z=2");
        Check(a.Count == 2 && a["temp"] == 23.5 && a["hum"] == 40, "Plotter parses name:value pairs");
        Check(b.Count == 3 && b["v1"] == 1.5 && b["v3"] == -30, "Plotter parses bare numbers as v1, v2, …");
        Check(c.Count == 2 && c.ContainsKey("x") && c.ContainsKey("z") && EmbeddedTools.ParsePlotLine("hello world").Count == 0, "Plotter skips non-numeric fields");
        var secs = EmbeddedTools.ParseSizeA("sketch.elf  :\nsection                size         addr\n.iram0.text           59000   1074266112\n.dram0.data           12000   1073470304\n.flash.text          250000   1074593824\n.debug_info               0            0\nTotal                321000\n");
        Check(secs.Count == 3 && secs.First(s => s.Name == ".iram0.text").Region == "IRAM" && secs.First(s => s.Name == ".dram0.data").Region == "SRAM" && secs.First(s => s.Name == ".flash.text").Region == "Flash", "ELF size -A sections and regions");
        var syms = EmbeddedTools.ParseNm("3ffb0000 00000010 b small\n400d0000 00000400 T setup()\n400d1000 00001000 T loop()\n");
        Check(syms.Count == 3 && syms[0].Name == "loop()" && syms[0].Size == 4096 && syms[2].Type == "b", "nm --size-sort symbols, largest first (demangled names kept)");
        var parts = EmbeddedTools.ParsePartitionsCsv("# Name, Type, SubType, Offset, Size\nnvs, data, nvs, , 0x5000\nphy_init, data, phy, , 0x1000\nfactory, app, factory, , 1M\nstorage, data, spiffs, , 64K\n");
        Check(parts.Count == 4 && parts[0].Offset == 0x9000 && parts[1].Offset == 0xE000 && parts[2].Offset == 0x10000 && parts[2].Size == 0x100000 && parts[3].Offset == 0x110000 && parts[3].Size == 0x10000, "ESP-IDF partitions.csv with computed offsets (app 64 KB aligned)");
        Check(EmbeddedTools.ParseSize("0x6000") == 0x6000 && EmbeddedTools.ParseSize("4K") == 4096 && EmbeddedTools.FormatBytes(1536) == "1.5 KB", "Partition sizes and byte formatting");
        Check(EmbeddedTools.Boards.Count >= 5 && EmbeddedTools.FindBoard("uno").Fqbn == "arduino:avr:uno" && EmbeddedTools.FindBoard("nope").Id == "esp32" && EmbeddedTools.SketchTemplate(EmbeddedTools.FindBoard("uno")).Contains("LED_PIN = 13"), "Board catalog and sketch template");
    }

    static void TestCloudGpu()
    {
        Check(CloudGpuService.AutoStopReason(30000, 300, 0, 60) != null && CloudGpuService.AutoStopReason(29999, 300, 0, 60) == null, "Cloud GPU budget cap auto-stop at the cap");
        Check(CloudGpuService.AutoStopReason(0, 0, 3600, 60) != null && CloudGpuService.AutoStopReason(0, 0, 3599, 60) == null && CloudGpuService.AutoStopReason(0, 0, 99999, 0) == null, "Cloud GPU idle auto-stop (off at 0)");
        Check(CloudGpuService.IdleTimeoutMinutes == 60 && CloudGpuService.MaxSessionBudgetThb == 0, "Cloud GPU guardrail defaults match the Mac (no cap, 60 min idle)");
        Check(CloudGpuService.TopUpPackages.Length == 4 && CloudGpuService.TopUpPackages[1][0] == "gpu_500", "Cloud GPU top-up packages");
        Check(CloudGpuService.TopUpAsync(null, 50).Result.Item2 == "Minimum top-up is ฿100.", "Cloud GPU custom top-up minimum");
    }

    static void TestNotebookRemote()
    {
        Check(NbRemote.MissingPackage("Traceback ...\nModuleNotFoundError: No module named 'sklearn.linear_model'") == "scikit-learn" && NbRemote.MissingPackage("ModuleNotFoundError: No module named 'requests'") == "requests" && NbRemote.MissingPackage("ok") == null, "Auto ENV maps a missing module to its pip package");
        string cmd = NbRemote.BuildCommand("print(1)", "numpy");
        Check(cmd.Contains("$HOME/.microcode/venv") && cmd.Contains("-m pip install -q numpy") && cmd.Contains("print(1)"), "Auto ENV runs cells in ~/.microcode/venv and installs on demand");
        Check(!NbRemote.BuildCommand("x", "evil; rm -rf /").Contains("pip install"), "Auto ENV refuses an unsafe package name");
    }
}
