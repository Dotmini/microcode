// Ports of Views/AI/AgentConnectionsView.swift (screenshot 23, + AgentSetupWizardView) and AgentEcosystemConfigView.swift
// (screenshots 24-26c): connect a CLI coding agent installed on this PC, and the unified Agent & Ecosystem settings
// (External Agents · Platform Rules · MCP Servers · Context Bridge · Inference Models).
// Install and sign-in commands run in a visible console window: the agent's own CLI handles the login, MicroCode never sees
// the credentials. Not ported here: the Enterprise gateway and built-in subscription gateway cards (owned by the
// subscription / ACP work) and the Mac's 9Router toggle.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public class AgentConnectionType
    {
        public string Id, AcpId, Title, Subtitle, Badge, Command, InstallCommand, LoginCommand, ArgTemplate, InstallNote;
        public bool Recommended;
    }

    public static class AgentConnectionCatalog
    {
        public static readonly List<AgentConnectionType> All = new List<AgentConnectionType>();

        static void A(string id, string acp, string title, string sub, string badge, string cmd, string install, string login, string args, bool rec, string note)
        {
            All.Add(new AgentConnectionType { Id = id, AcpId = acp, Title = title, Subtitle = sub, Badge = badge, Command = cmd, InstallCommand = install, LoginCommand = login, ArgTemplate = args, Recommended = rec, InstallNote = note });
        }

        static AgentConnectionCatalog()
        {
            // AgentConnectionType (title, subtitle, requirementBadge, installCommand, loginCommand); Windows install commands where the
            // Mac uses brew / curl | bash
            A("claude_code", "claude", "Claude Code", "Anthropic CLI agent with hybrid reasoning", "Claude Pro / API", "claude", "npm install -g @anthropic-ai/claude-code", "claude auth login", "-p {prompt} --output-format text", true, null);
            A("agy", "agy", "Antigravity (AGY)", "Google Antigravity CLI (Live `agy models` discovery)", "Live AGY Models", "agy", "curl -fsSL https://antigravity.google/install.sh | bash", "agy acp --login", "chat -p {prompt}", false, "Runs in Git Bash or WSL on Windows.");
            A("codex", "codex", "OpenAI Codex", "OpenAI Codex CLI & flagship coding models", "ChatGPT Plus / API", "codex", "npm install -g @openai/codex", "codex login", "exec {prompt}", false, null);
            A("gemini_cli", "gemini", "Google Gemini CLI", "Official `@google/gemini-cli` autonomous agent", "Free Tier / Google AI", "gemini", "npm install -g @google/gemini-cli", "gemini", "-p {prompt}", false, null);
            A("opencode", "opencode", "OpenCode", "Open-source coding agent & local models", "Free & Local Models", "opencode", "npm install -g opencode-ai@latest", "opencode auth login", "run {prompt}", false, null);
            A("cursor_agent", "cursor", "Cursor Agent", "Cursor background agent CLI (`cursor-agent`)", "Cursor Pro", "cursor-agent", "curl -fsSL https://cursor.com/install-cli | bash", "cursor-agent login", "-p {prompt}", false, "Runs in Git Bash or WSL on Windows.");
            A("github_copilot", "copilot", "GitHub Copilot CLI", "GitHub Copilot workspace CLI (`copilot` / `gh copilot`)", "GitHub Copilot", "copilot", "npm install -g @github/copilot", "copilot auth", "-p {prompt}", false, null);
            A("goose", "goose", "Block Goose (ACP)", "Block Goose native ACP v1 agent (`goose acp`)", "ACP v1 Native", "goose", "winget install --id Block.Goose --exact", "goose configure", "run --text {prompt}", false, null);
            A("cline", "cline", "Cline CLI", "Cline autonomous coding CLI (`cline`)", "Any Provider / 9Router", "cline", "npm install -g cline", "cline auth", "-p {prompt}", false, null);
            A("qwen", "qwen", "Alibaba Qwen Code", "Alibaba Qwen3-Coder terminal agent (`qwen`)", "Qwen OAuth / Free Quota", "qwen", "npm install -g @qwen-code/qwen-code", "qwen", "-p {prompt}", false, null);
            A("aider", "aider", "Aider Architect", "Aider AI pair programming architect (`aider`)", "Git-Native Architect", "aider", "pipx install aider-chat", "aider --help", "--message {prompt} --yes --no-auto-commits", false, null);
        }

        public static AgentConnectionType Find(string id) { return All.FirstOrDefault(a => a.Id == id || a.AcpId == id); }

        /// <summary>Saved Configure / Connect choices are applied to the ACP host without shadowing built-in ACP kinds.</summary>
        public static void ApplySaved()
        {
            foreach (var a in All)
            {
                string path = Defaults.Str("acp_path_" + a.AcpId, ""), args = Defaults.Str("acp_args_" + a.AcpId, "");
                var kind = AcpAgentKinds.Find(a.AcpId);
                if (kind != null && kind != AcpAgentKinds.Custom)
                {
                    if (path.Length > 0 || args.Length > 0)
                        AcpHostService.ConfigureBuiltIn(kind, path, args);
                    continue;
                }
                bool known = AcpHostService.ListKnown().Any(k => k.Id == a.AcpId);
                if (path.Length > 0 || args.Length > 0 || !known)
                    AcpHostService.RegisterAdapter(a.AcpId, a.Title, path.Length > 0 ? path : a.Command, args.Length > 0 ? args : a.ArgTemplate, false);
            }
        }

        /// <summary>The agent chosen with "Connect" (read by the chat's agent picker).</summary>
        public static string ActiveAgent { get { return Defaults.Str("acpActiveAgent", ""); } set { Defaults.Set("acpActiveAgent", value ?? ""); Defaults.Flush(); } }

        /// <summary>Opens a console window running the command (npm / pipx / winget / an agent's login) so the user can follow
        /// and answer it. Git Bash runs the curl | bash installers when it is installed.</summary>
        public static void RunInConsole(string command, string cwd)
        {
            try
            {
                ProcessStartInfo psi;
                if (command.Contains("| bash"))
                {
                    string bash = StudioProcess.FindExecutable(@"C:\Program Files\Git\bin\bash.exe", "bash");
                    if (bash == null) { MessageBox.Show("This installer needs Git Bash or WSL:\n\n" + command, "Install"); return; }
                    psi = new ProcessStartInfo(bash, "-lc \"" + command.Replace("\"", "\\\"") + "; read -p 'Press Enter to close…'\"");
                }
                else psi = new ProcessStartInfo("cmd.exe", "/k " + command);
                psi.UseShellExecute = true;
                if (!string.IsNullOrEmpty(cwd) && Directory.Exists(cwd)) psi.WorkingDirectory = cwd;
                Process.Start(psi);
            }
            catch (Exception ex) { MessageBox.Show("Could not start the console: " + ex.Message, "MicroCode"); }
        }
    }

    // ═══ Agent connections + setup wizard ══════════════════════════════════════
    public class AgentConnectionsWindow : SheetWindow
    {
        readonly AppState _app;
        AgentConnectionType _wizard;
        string _diag = "";
        List<AcpAgentInfo> _known = new List<AcpAgentInfo>();

        public static void Show(AppState app)
        {
            if (Reactivate<AgentConnectionsWindow>()) return;
            ((Window)new AgentConnectionsWindow(app)).Show();
        }

        AgentConnectionsWindow(AppState app) : base("Agent connections", 640, 680)
        {
            _app = app;
            AgentConnectionCatalog.ApplySaved();
            Rescan();
        }

        void Rescan()
        {
            Task.Run(() => AcpHostService.ListKnown()).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() => { _known = tk.Result; Render(); })));
            Render();
        }

        AcpAgentInfo Info(AgentConnectionType a) { return _known.FirstOrDefault(k => k.Id == a.AcpId); }

        void Render()
        {
            if (_wizard != null) { RenderWizard(); return; }
            var t = Theme.Current;
            SetHeader("link.badge.plus", "Agent connections", null,
                Pill("Rescan", "arrow.clockwise", t.P(0.08), t.Primary, Rescan));
            var col = V.VLead(10,
                V.Self(V.Wrap(V.T("MicroCode runs your tasks on an AI coding agent installed on this computer, under your own subscription. You stay signed in to the agent's own CLI — MicroCode never sees those credentials.", 12, FontWeights.Normal, t.Secondary), TextAlignment.Left), Cross.Stretch),
                V.T("1-Click Connect", 11, FontWeights.Bold, t.Secondary));
            col.Align = Cross.Stretch;
            string active = AgentConnectionCatalog.ActiveAgent;
            foreach (var a in AgentConnectionCatalog.All)
            {
                var info = Info(a);
                bool installed = info != null && info.Available;
                var title = V.H(6, V.T(a.Title, 13, FontWeights.SemiBold, t.Primary), V.Box(V.T(a.Badge, 9.5, FontWeights.Medium, t.Secondary), V.P(6, 1.5), t.P(0.06), 8));
                if (a.Recommended) title.Children.Add(V.Box(V.T("Recommended", 9.5, FontWeights.SemiBold, t.Primary), V.P(6, 1.5), Brushes.Transparent, 8, t.P(0.25), 0.8));
                var status = V.H(6, V.Dot(6, installed ? t.P(0.85) : t.S(0.35)), V.T(installed ? "Installed · " + info.ResolvedPath : (_known.Count == 0 ? "Checking…" : "Not installed"), 11, FontWeights.Normal, t.Secondary));
                if (installed) status.Children.Add(V.Box(V.T(info.UsesAcp == true ? "ACP v1 Native" : "Headless CLI", 9, FontWeights.Medium, t.Secondary), V.P(6, 1), t.P(0.06), 8));
                if (active == a.AcpId) status.Children.Add(V.Box(V.T("Active in Chat", 9.5, FontWeights.SemiBold, t.Primary), V.P(6, 1.5), Brushes.Transparent, 8, t.P(0.25), 0.8));
                var tile = V.Size(V.Box(V.T(a.Title.Substring(0, 1), 15, FontWeights.Bold, t.Primary), V.P(0), t.P(0.04), 8, t.P(0.1), 1), 40, 40);
                ((FrameworkElement)tile.Child).HorizontalAlignment = HorizontalAlignment.Center;
                var row = V.H(14, tile, V.Flex(V.VLead(3, title, V.T(a.Subtitle, 11, FontWeights.Normal, t.Secondary), status)), Sym.Icon("chevron.right", 10, t.Secondary));
                var type = a;
                var card = V.Button(V.Box(row, V.P(14, 12), t.P(t.IsDark ? 0.04 : 0.03), 10, active == a.AcpId ? t.P(0.4) : t.P(t.IsDark ? 0.10 : 0.12), active == a.AcpId ? 1.5 : 1), () => { _wizard = type; _diag = ""; Render(); });
                card.Cursor = System.Windows.Input.Cursors.Hand;
                col.Children.Add(V.Self(card, Cross.Stretch));
            }
            SetBody(new ScrollViewer { Content = V.Box(col, V.P(18, 14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            SetFooter(V.H(8,
                Pill("Rules, MCP & Advanced Paths…", "slider.horizontal.3", t.P(0.08), t.Primary, () => { Close(); AgentEcosystemWindow.Show(_app, 0); }),
                V.Sp(), Pill("Skip for now", null, Brushes.Transparent, t.Secondary, Close)));
        }

        void RenderWizard()
        {
            var t = Theme.Current;
            var a = _wizard;
            var info = Info(a);
            bool installed = info != null && info.Available;
            SetHeader("link.badge.plus", "Connect " + a.Title, a.Subtitle);
            Func<string, UIElement> step = s => V.T(s, 10.5, FontWeights.Bold, t.Secondary);
            Func<string, UIElement> mono = s => V.Self(V.Box(V.H(6, V.Mono("$", 11, FontWeights.Bold, t.Secondary), V.Shrink(V.Mono(s, 11, FontWeights.Normal, t.Primary))), V.P(10, 7), t.P(0.05), 6, t.P(0.1), 1), Cross.Stretch);
            var col = V.VLead(12);
            col.Align = Cross.Stretch;
            col.Children.Add(V.H(8, V.Dot(7, installed ? t.SysGreen : t.SysOrange), V.Mono(installed ? "INSTALLED (" + info.ResolvedPath + ")" : "NOT DETECTED IN PATH", 10.5, FontWeights.SemiBold, installed ? t.SysGreen : t.SysOrange)));
            col.Children.Add(V.Self(V.Box(V.VLead(4, V.T("Subprocess Sandboxing & Privacy Assurance", 12, FontWeights.SemiBold, t.Primary),
                V.Wrap(V.T("Tasks execute strictly within your local shell via standard input/output. MicroCode does not transmit, intercept, or store credentials; your subscription tokens remain entirely within your local CLI environment.", 11, FontWeights.Normal, t.Secondary), TextAlignment.Left)), V.P(12), t.P(0.03), 8, t.P(0.08), 1), Cross.Stretch));
            var s1 = V.H(8, step("1. CLI TOOLCHAIN INSTALLATION"), V.Sp());
            if (installed) s1.Children.Add(V.Box(V.T("Verified", 9.5, FontWeights.SemiBold, t.SysGreen), V.P(6, 1.5), t.Op(t.SysGreen, 0.12), 6));
            col.Children.Add(V.Self(s1, Cross.Stretch));
            col.Children.Add(mono(a.InstallCommand));
            if (a.InstallNote != null) col.Children.Add(V.T(a.InstallNote, 10.5, FontWeights.Normal, t.Secondary));
            col.Children.Add(V.H(8, Pill(installed ? "Reinstall / Update" : "Install", "arrow.down.circle", installed ? t.P(0.08) : t.Accent, installed ? t.Primary : Brushes.White, () => AgentConnectionCatalog.RunInConsole(a.InstallCommand, _app.WorkspaceFolder)),
                Pill("Re-check", "arrow.clockwise", t.P(0.08), t.Primary, Rescan)));
            col.Children.Add(step("2. LOCAL AUTHENTICATION"));
            col.Children.Add(V.Self(V.Wrap(V.T("Launches the official CLI authentication flow in your local environment. MicroCode never observes or receives credentials.", 11, FontWeights.Normal, t.Secondary), TextAlignment.Left), Cross.Stretch));
            col.Children.Add(mono(a.LoginCommand));
            col.Children.Add(V.H(8, Pill("Sign In in Console", "person.badge.key", t.P(0.08), t.Primary, () => AgentConnectionCatalog.RunInConsole(a.LoginCommand, _app.WorkspaceFolder))));
            col.Children.Add(step("3. DIAGNOSTICS & VERIFICATION"));
            col.Children.Add(V.H(8, Pill("Run Diagnostics", "terminal", t.P(0.08), t.Primary, () =>
            {
                _diag = "$ " + a.Command + " --version\n…";
                Render();
                string exe = info != null && info.Available ? info.ResolvedPath : a.Command;
                Task.Run(() => StudioProcess.Run(exe, "--version", _app.WorkspaceFolder, 20000, null)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
                {
                    var r = tk.Result;
                    _diag = "$ " + a.Command + " --version\n" + (r.Combined.Trim().Length > 0 ? r.Combined.Trim() : "(no output)") + "\nexit " + r.ExitCode;
                    Render();
                })));
            })));
            if (_diag.Length > 0) col.Children.Add(V.Self(V.Box(new TextBox { Text = _diag, IsReadOnly = true, FontFamily = UIFonts.Mono, FontSize = 11, Foreground = t.EditorText, Background = Brushes.Transparent, BorderThickness = new Thickness(0), TextWrapping = TextWrapping.Wrap, MaxHeight = 160, VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, V.P(10), t.EditorBackground, 6, t.P(0.1), 1), Cross.Stretch));
            SetBody(new ScrollViewer { Content = V.Box(col, V.P(18, 14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
            SetFooter(V.H(8,
                Pill("Back to Agents", "chevron.left", Brushes.Transparent, t.Secondary, () => { _wizard = null; Render(); }), V.Sp(),
                Pill("Cancel", null, t.P(0.08), t.Primary, Close),
                Pill("Connect & Open " + a.Title, "link", installed ? t.Accent : t.P(0.12), installed ? Brushes.White : t.Secondary, () =>
                {
                    if (!installed) { MessageBox.Show(this, a.Title + " is not installed yet. Install it first (step 1), then Re-check.", "Connect"); return; }
                    var kind = AcpAgentKinds.Find(a.AcpId);
                    if (kind != null && kind != AcpAgentKinds.Custom)
                    {
                        string customPath = Defaults.Str("acp_path_" + a.AcpId, "");
                        string customArgs = Defaults.Str("acp_args_" + a.AcpId, "");
                        if (customPath.Length > 0 || customArgs.Length > 0)
                            AcpHostService.ConfigureBuiltIn(kind, customPath.Length > 0 ? customPath : info.ResolvedPath, customArgs);
                        AcpHostService.QuickConnect(kind, null);
                    }
                    else
                    {
                        AcpHostService.RegisterAdapter(a.AcpId, a.Title, info.ResolvedPath, Defaults.Str("acp_args_" + a.AcpId, a.ArgTemplate), false);
                    }
                    AgentConnectionCatalog.ActiveAgent = a.AcpId;
                    _app.Notify("agentBar");
                    Close();
                    AcpChatWindow.Open(a.AcpId, _app.WorkspaceFolder);
                })));
        }
    }

    // ═══ Agent & Ecosystem Settings ════════════════════════════════════════════
    public class AgentEcosystemWindow : SheetWindow
    {
        static readonly string[] Tabs = { "External Agents", "Platform Rules", "MCP Servers", "Context Bridge", "Inference Models" };
        readonly AppState _app;
        int _tab;
        string _configuring, _ruleFilter = "", _testOutput = "";
        PlatformRule _selectedRule;
        List<AcpAgentInfo> _agents = new List<AcpAgentInfo>();
        List<PlatformRule> _rules = new List<PlatformRule>();
        List<AgentHook> _hooks = new List<AgentHook>();
        List<McpServerSpec> _mcp = new List<McpServerSpec>();
        List<InferenceEngine> _engines;
        readonly Border _tabBar = new Border(), _content = new Border();

        public static void Show(AppState app, int tab)
        {
            foreach (Window w in Application.Current.Windows)
                if (w is AgentEcosystemWindow) { var e = (AgentEcosystemWindow)w; e._tab = tab; e.Render(); w.Activate(); return; }
            ((Window)new AgentEcosystemWindow(app, tab)).Show();
        }

        AgentEcosystemWindow(AppState app, int tab) : base("Agent & Ecosystem Settings", 860, 640)
        {
            _app = app; _tab = tab;
            AgentConnectionCatalog.ApplySaved();
            var t = Theme.Current;
            SetHeader("point.3.connected.trianglepath.dotted", "Agent & Ecosystem Settings", "External coding agents, cross-platform rules, MCP servers, and context protocol",
                Pill("Rescan", "arrow.clockwise", t.P(0.08), t.Primary, Rescan));
            var body = new DockPanel();
            DockPanel.SetDock(_tabBar, Dock.Top);
            body.Children.Add(_tabBar);
            body.Children.Add(_content);
            SetBody(body);
            Rescan();
        }

        void Rescan()
        {
            string ws = _app.WorkspaceFolder;
            Task.Run(() =>
            {
                var agents = AcpHostService.ListKnown();
                var rules = ws != null ? RulesEngine.ScanRules(ws) : new List<PlatformRule>();
                var hooks = ws != null ? RulesEngine.ScanHooks(ws, new List<string>()) : new List<AgentHook>();
                var mcp = ws != null ? McpDiscovery.Scan(ws, new List<string>()) : McpDiscovery.Scan(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), new List<string>());
                var engines = InferenceEngineDiscovery.Scan();
                Dispatcher.BeginInvoke(new Action(() => { _agents = agents; _rules = rules; _hooks = hooks; _mcp = mcp; _engines = engines; Render(); }));
            });
            Render();
        }

        void Render()
        {
            var t = Theme.Current;
            var counts = new[] { _agents.Count, _rules.Count, _mcp.Count, -1, _engines == null ? -1 : _engines.Count };
            var row = V.H(4);
            for (int i = 0; i < Tabs.Length; i++)
            {
                int idx = i;
                bool on = i == _tab;
                var label = V.H(5, V.T(Tabs[i], 11.5, on ? FontWeights.SemiBold : FontWeights.Medium, on ? t.Primary : t.Secondary));
                if (counts[i] >= 0) label.Children.Add(V.Box(V.Mono(counts[i].ToString(), 9.5, FontWeights.SemiBold, t.Secondary), V.P(5, 0.5), t.P(0.08), 6));
                row.Children.Add(V.Button(V.Box(label, V.P(10, 5), on ? t.P(0.10) : Brushes.Transparent, 6), () => { _tab = idx; _configuring = null; Render(); }));
            }
            _tabBar.Child = V.Box(row, V.P(14, 8), t.PanelBackground, 0, t.Op(t.Separator, 0.5), 0);
            _tabBar.BorderBrush = t.Op(t.Separator, 0.5); _tabBar.BorderThickness = new Thickness(0, 0, 0, 1);
            UIElement body;
            switch (_tab)
            {
                case 0: body = AgentsTab(); break;
                case 1: body = RulesTab(); break;
                case 2: body = McpTab(); break;
                case 3: body = ContextTab(); break;
                default: body = ModelsTab(); break;
            }
            _content.Child = body;
        }

        static UIElement SectionTitle(string title, string sub)
        {
            var t = Theme.Current;
            var s = V.VLead(3, V.T(title, 13, FontWeights.SemiBold, t.Primary), sub == null ? null : V.Wrap(V.T(sub, 11, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            return V.Self(s, Cross.Stretch);
        }

        static ScrollViewer Scroll(UIElement c) { return new ScrollViewer { Content = V.Box(c, V.P(18, 14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto }; }

        static Border Card(UIElement c, bool highlight)
        {
            var t = Theme.Current;
            return V.Box(c, V.P(12), t.P(0.03), 8, highlight ? t.A(0.5) : t.P(0.08), 1);
        }

        // ── External Agents ───────────────────────────────────────────
        UIElement AgentsTab()
        {
            var t = Theme.Current;
            var col = V.VLead(10);
            col.Align = Cross.Stretch;
            col.Children.Add(V.Self(V.H(8, V.Flex(SectionTitle("Autonomous & External Coding Agents", "Configure binary paths and launch flags, or launch the 1-Click Wizard to install and sign in.")),
                Pill("1-Click Install & Login Wizard…", "link.badge.plus", t.Accent, Brushes.White, () => { AgentConnectionsWindow.Show(_app); })), Cross.Stretch));
            string active = AgentConnectionCatalog.ActiveAgent;
            col.Children.Add(V.Self(Card(V.H(10, Sym.Icon("cpu", 14, t.Accent), V.VLead(2, V.H(6, V.T("MicroCode Native", 12.5, FontWeights.SemiBold, t.Primary), active.Length == 0 ? V.Box(V.T("ACTIVE", 8.5, FontWeights.Bold, t.SysGreen), V.P(5, 1), t.Op(t.SysGreen, 0.12), 4) : null),
                V.T("Internal MicroCore Engine", 10.5, FontWeights.Normal, t.Secondary)), V.Sp(),
                active.Length > 0 ? Pill("Use", null, t.P(0.08), t.Primary, () => { AgentConnectionCatalog.ActiveAgent = ""; _app.Notify("agentBar"); Render(); }) : null), active.Length == 0), Cross.Stretch));
            if (_agents.Count == 0) col.Children.Add(V.T("Detecting installed agents…", 11, FontWeights.Normal, t.Secondary));
            foreach (var a in _agents)
            {
                var ag = a;
                bool isActive = active == a.Id;
                string savedPath = Defaults.Str("acp_path_" + a.Id, "");
                string status = a.Available ? (savedPath.Length > 0 ? "Custom binary executable" : a.ResolvedPath) : "Not detected in PATH (" + a.Command + ")";
                var head = V.H(10, V.Dot(7, a.Available ? t.SysGreen : t.S(0.35)),
                    V.VLead(2, V.H(6, V.T(a.Name, 12.5, FontWeights.SemiBold, t.Primary), isActive ? V.Box(V.T("ACTIVE", 8.5, FontWeights.Bold, t.SysGreen), V.P(5, 1), t.Op(t.SysGreen, 0.12), 4) : null),
                        V.Mono(status, 10, FontWeights.Normal, a.Available ? t.Secondary : t.SysOrange)), V.Sp());
                if (isActive)
                {
                    head.Children.Add(Pill("Open ACP Chat", "terminal", t.Accent, Brushes.White, () => AcpChatWindow.Open(ag.Id, _app.WorkspaceFolder)));
                    head.Children.Add(Pill("Disconnect", null, t.P(0.08), t.Primary, () => { AgentConnectionCatalog.ActiveAgent = ""; _app.Notify("agentBar"); Render(); }));
                }
                else if (a.Available) head.Children.Add(Pill("Connect", null, t.Accent, Brushes.White, () =>
                {
                    var k = AcpAgentKinds.Find(ag.Id);
                    if (k != null && k != AcpAgentKinds.Custom) AcpHostService.QuickConnect(k, null);
                    AgentConnectionCatalog.ActiveAgent = ag.Id;
                    _app.Notify("agentBar");
                    Render();
                    AcpChatWindow.Open(ag.Id, _app.WorkspaceFolder);
                }));
                else
                {
                    var type = AgentConnectionCatalog.Find(a.Id);
                    if (type != null) head.Children.Add(Pill("Install…", null, t.Accent, Brushes.White, () => AgentConnectionsWindow.Show(_app)));
                }
                head.Children.Add(Pill(_configuring == a.Id ? "Close" : "Configure", null, t.P(0.08), t.Primary, () => { _configuring = _configuring == ag.Id ? null : ag.Id; _testOutput = ""; Render(); }));
                var inner = V.VLead(10, V.Self(head, Cross.Stretch));
                inner.Align = Cross.Stretch;
                if (_configuring == a.Id) inner.Children.Add(ConfigurePanel(a));
                col.Children.Add(V.Self(Card(inner, isActive), Cross.Stretch));
            }
            return Scroll(col);
        }

        UIElement ConfigurePanel(AcpAgentInfo a)
        {
            var t = Theme.Current;
            TextBox pathBox, argsBox;
            var pathField = StudioUi.InputBox(a.Command, Defaults.Str("acp_path_" + a.Id, ""), 0, out pathBox);
            var argsField = StudioUi.InputBox("{prompt}", Defaults.Str("acp_args_" + a.Id, a.ArgTemplate), 0, out argsBox);
            var browse = Pill("Browse…", null, t.P(0.08), t.Primary, () =>
            {
                var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "Programs (*.exe;*.cmd;*.bat)|*.exe;*.cmd;*.bat|All files|*.*" };
                if (dlg.ShowDialog() == true) pathBox.Text = dlg.FileName;
            });
            var col = V.VLead(8,
                V.T("Executable Binary Path", 10.5, FontWeights.SemiBold, t.Secondary),
                V.Self(V.H(6, V.Flex(pathField), browse), Cross.Stretch),
                V.T("Default Launch Arguments ({prompt} is replaced with the task)", 10.5, FontWeights.SemiBold, t.Secondary),
                V.Self(argsField, Cross.Stretch),
                V.H(8,
                    Pill("Test Command", "terminal", t.P(0.08), t.Primary, () =>
                    {
                        string exe = pathBox.Text.Trim().Length > 0 ? pathBox.Text.Trim() : (a.Available ? a.ResolvedPath : a.Command);
                        _testOutput = "Running " + exe + " --version …";
                        Task.Run(() => StudioProcess.Run(exe, "--version", null, 15000, null)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
                        {
                            _testOutput = (tk.Result.Combined.Trim().Length > 0 ? tk.Result.Combined.Trim() : "(no output)") + "\nexit " + tk.Result.ExitCode;
                            Render();
                        })));
                        Render();
                    }),
                    Pill("Save Configuration", "checkmark", t.Accent, Brushes.White, () =>
                    {
                        string pText = pathBox.Text.Trim(), aText = argsBox.Text.Trim();
                        Defaults.Set("acp_path_" + a.Id, pText);
                        Defaults.Set("acp_args_" + a.Id, aText);
                        Defaults.Flush();
                        var kind = AcpAgentKinds.Find(a.Id);
                        if (kind != null && kind != AcpAgentKinds.Custom)
                            AcpHostService.ConfigureBuiltIn(kind, pText, aText);
                        else
                            AcpHostService.RegisterAdapter(a.Id, a.Name, pText.Length > 0 ? pText : a.Command, aText.Length > 0 ? aText : a.ArgTemplate, a.UseStdinPrompt);
                        _configuring = null;
                        Rescan();
                    })));
            col.Align = Cross.Stretch;
            if (_testOutput.Length > 0) col.Children.Add(V.Self(V.Box(V.Wrap(V.Mono("Output:\n" + _testOutput, 10.5, FontWeights.Normal, t.P(0.9)), TextAlignment.Left), V.P(8), t.EditorBackground, 6), Cross.Stretch));
            return V.Self(col, Cross.Stretch);
        }

        // ── Platform Rules ────────────────────────────────────────────
        UIElement RulesTab()
        {
            var t = Theme.Current;
            var col = V.VLead(10, SectionTitle("Discovered Workspace Guidelines, Rules & Lifecycle Hooks",
                "Rules automatically loaded from .microcode/ (rules.md, agent.md, /learn), AGENTS.md, CLAUDE.md, Cursor, Windsurf, Cline, Zed and Copilot — shared by the Main Agent and SubAgents."));
            col.Align = Cross.Stretch;
            TextBox add;
            var addField = StudioUi.SafeField("Add a persistent workspace rule (synced with /learn in .microcode/rules.md)…", "", 11, out add);
            Action addRule = () =>
            {
                string rule = add.Text.Trim();
                if (rule.Length == 0) return;
                if (_app.WorkspaceFolder == null) { MessageBox.Show(this, "Open a project folder first — rules are saved to .microcode/rules.md inside it.", "Add Rule"); return; }
                try
                {
                    string dir = Path.Combine(_app.WorkspaceFolder, ".microcode");
                    Directory.CreateDirectory(dir);
                    File.AppendAllText(Path.Combine(dir, "rules.md"), "- " + rule.Replace("\n", " ") + Environment.NewLine);
                    add.Text = "";
                    Rescan();
                }
                catch (IOException ex) { MessageBox.Show(this, ex.Message, "Add Rule"); }
                catch (UnauthorizedAccessException ex) { MessageBox.Show(this, ex.Message, "Add Rule"); }
            };
            add.KeyDown += (s, e) => { if (e.Key == System.Windows.Input.Key.Enter) addRule(); };
            col.Children.Add(V.Self(V.Box(V.H(8, Sym.Icon("bookmark.fill", 10.5, t.Accent), V.Flex(addField), Pill("Add Rule", null, t.Accent, Brushes.White, addRule)), V.P(10, 6), t.P(0.04), 6, t.P(0.08), 1), Cross.Stretch));
            TextBox filter;
            var filterField = StudioUi.SafeField("Filter rules…", _ruleFilter, 11, out filter);
            filter.TextChanged += delegate { _ruleFilter = filter.Text; };
            filter.KeyDown += (s, e) => { if (e.Key == System.Windows.Input.Key.Enter) Render(); };
            col.Children.Add(V.Self(V.Box(V.H(8, Sym.Icon("magnifyingglass", 10.5, t.Secondary), V.Flex(filterField), _ruleFilter.Length > 0 ? Pill("Clear", null, Brushes.Transparent, t.Secondary, () => { _ruleFilter = ""; Render(); }) : null), V.P(10, 6), t.P(0.04), 6, t.P(0.08), 1), Cross.Stretch));
            if (_app.WorkspaceFolder == null) col.Children.Add(V.T("Open a workspace folder to discover its rules.", 11.5, FontWeights.Normal, t.Secondary));
            var shown = _rules.Where(r => _ruleFilter.Trim().Length == 0 || (r.FileName + " " + r.RelativePath + " " + r.Description).IndexOf(_ruleFilter.Trim(), StringComparison.OrdinalIgnoreCase) >= 0).ToList();
            if (_app.WorkspaceFolder != null && shown.Count == 0)
                col.Children.Add(V.Self(V.Wrap(V.T("Create a `.cursorrules`, `.cursor/rules/*.mdc`, or `.microcode/agent.md` file in your workspace to provide persistent agent instructions.", 11, FontWeights.Normal, t.Secondary), TextAlignment.Left), Cross.Stretch));
            foreach (var r in shown)
            {
                var rule = r;
                bool sel = _selectedRule != null && _selectedRule.RelativePath == r.RelativePath;
                var rowc = V.H(8, V.Box(V.T(r.Badge ?? "RULE", 8.5, FontWeights.Bold, t.Accent), V.P(5, 1), t.A(0.12), 4), V.VLead(1, V.T(r.FileName, 12, FontWeights.SemiBold, t.Primary), V.Mono(r.RelativePath, 10, FontWeights.Normal, t.Secondary)), V.Sp(),
                    V.T(r.AlwaysApply ? "always" : string.Join(", ", r.Globs), 10, FontWeights.Normal, t.Secondary));
                col.Children.Add(V.Self(V.Button(Card(rowc, sel), () => { _selectedRule = sel ? null : rule; Render(); }), Cross.Stretch));
                if (sel)
                {
                    var content = new TextBox { Text = r.Content ?? "", IsReadOnly = true, FontFamily = UIFonts.Mono, FontSize = 11, TextWrapping = TextWrapping.Wrap, MaxHeight = 220, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Foreground = t.EditorText, Background = Brushes.Transparent, BorderThickness = new Thickness(0) };
                    col.Children.Add(V.Self(V.Box(V.VLead(6, V.Self(V.H(6, V.T("File Content:", 10.5, FontWeights.SemiBold, t.Secondary), V.Sp(), Pill("Copy", "doc.on.doc", t.P(0.08), t.Primary, () => { try { Clipboard.SetText(rule.Content ?? ""); } catch (Exception ex) { Debug.WriteLine("clipboard: " + ex.Message); } })), Cross.Stretch), V.Self(content, Cross.Stretch)), V.P(10), t.EditorBackground, 6), Cross.Stretch));
                }
            }
            col.Children.Add(V.T("Active Lifecycle Hooks (pre_tool / post_tool / pre_finish)", 12, FontWeights.SemiBold, t.Primary));
            if (_hooks.Count == 0) col.Children.Add(V.T("No hooks declared (.microcode/hooks.json, .claude/settings.json, …).", 11, FontWeights.Normal, t.Secondary));
            foreach (var h in _hooks)
                col.Children.Add(V.Self(Card(V.H(8, V.Box(V.T(AgentHook.StageBadge(h.Stage), 8.5, FontWeights.Bold, t.SysPurple), V.P(5, 1), t.Op(t.SysPurple, 0.12), 4), V.VLead(1, V.T(h.Name ?? h.Command, 11.5, FontWeights.SemiBold, t.Primary), V.Mono(h.Command, 10, FontWeights.Normal, t.Secondary)), V.Sp(), V.Mono("match: " + h.Matcher, 10, FontWeights.Normal, t.Secondary)), false), Cross.Stretch));
            string ignore = _app.WorkspaceFolder != null ? Path.Combine(_app.WorkspaceFolder, ".cursorignore") : null;
            if (ignore != null && File.Exists(ignore))
            {
                col.Children.Add(V.T("Ignored Patterns (.cursorignore)", 12, FontWeights.SemiBold, t.Primary));
                string text = "";
                try { text = File.ReadAllText(ignore); } catch (IOException) { }
                col.Children.Add(V.Self(V.Box(V.Wrap(V.Mono(text.Trim(), 10.5, FontWeights.Normal, t.Secondary), TextAlignment.Left), V.P(10), t.P(0.03), 6), Cross.Stretch));
            }
            return Scroll(col);
        }

        // ── MCP Servers ───────────────────────────────────────────────
        UIElement McpTab()
        {
            var t = Theme.Current;
            var col = V.VLead(10, SectionTitle("Model Context Protocol (MCP) Servers", "Universal tools and resource bridges declared in `.cursor/mcp.json`, `.mcp.json` or the global MicroCode MCP config."));
            col.Align = Cross.Stretch;
            if (_mcp.Count == 0)
                col.Children.Add(V.Self(Card(V.VLead(4, V.T("No external MCP servers detected", 12, FontWeights.SemiBold, t.Primary), V.Wrap(V.T("Declare tools in `.cursor/mcp.json` or `.mcp.json` to auto-bind external MCP tool servers into MicroCode.", 11, FontWeights.Normal, t.Secondary), TextAlignment.Left)), false), Cross.Stretch));
            foreach (var s in _mcp)
            {
                var conn = McpManager.Get(s.Name);
                string state = conn == null ? "Not started" : conn.Connected ? "Connected · " + McpManager.EffectiveTools(conn).Count + " tools" : conn.Starting ? "Starting…" : (conn.Error ?? "Stopped");
                Brush sc = conn != null && conn.Connected ? (Brush)t.SysGreen : conn != null && conn.Error != null ? t.SysOrange : t.Secondary;
                var inner = V.VLead(5,
                    V.Self(V.H(8, Sym.Icon(s.IsRemote ? "globe" : "server.rack", 12, t.Accent), V.T(s.Name, 12.5, FontWeights.SemiBold, t.Primary), V.Box(V.T(s.Source ?? "config", 9, FontWeights.Medium, t.Secondary), V.P(5, 1), t.P(0.06), 4), V.Sp(), V.T(state, 10.5, FontWeights.Medium, sc)), Cross.Stretch),
                    V.T(s.IsRemote ? "URL:" : "Command:", 10, FontWeights.SemiBold, t.Secondary),
                    V.Wrap(V.Mono(s.IsRemote ? s.Url : (s.Command + " " + string.Join(" ", s.Args)).Trim(), 10.5, FontWeights.Normal, t.P(0.9)), TextAlignment.Left),
                    s.Env.Count > 0 ? V.T("Environment: " + string.Join(", ", s.Env.Keys), 10, FontWeights.Normal, t.Secondary) : null);
                inner.Align = Cross.Stretch;
                col.Children.Add(V.Self(Card(inner, false), Cross.Stretch));
            }
            col.Children.Add(V.H(8, Pill("Open MCP Settings…", "server.rack", t.P(0.08), t.Primary, () => SettingsWindow.Show(_app, 8))));
            return Scroll(col);
        }

        // ── Context Bridge ────────────────────────────────────────────
        UIElement ContextTab()
        {
            var t = Theme.Current;
            var col = V.VLead(10, SectionTitle("OpenCode Context Protocol (@ Mentions)", "Type `@` in the prompt to embed real-time workspace context directly into the conversation."));
            col.Align = Cross.Stretch;
            string[,] rows = {
                { "@file:path", "Injects full file content into prompt. E.g. `@file:src/App.cs` or `@MainWindow.cs`" },
                { "@git / @diff", "Attaches live git status and git diff HEAD changes." },
                { "@diagnostics", "Attaches real-time LSP compiler diagnostics, errors, and warnings." },
                { "@symbol:name", "Searches and embeds symbol definitions across the entire workspace." },
                { "@rules", "Embeds active Cursor, Zed, and MicroCode project guidelines." } };
            var table = V.VLead(0);
            table.Align = Cross.Stretch;
            for (int i = 0; i < rows.GetLength(0); i++)
            {
                var tag = V.Mono(rows[i, 0], 11.5, FontWeights.SemiBold, t.Accent); tag.Width = 130;
                table.Children.Add(V.Self(V.Box(V.H(12, tag, V.Flex(V.Wrap(V.T(rows[i, 1], 11, FontWeights.Normal, t.Secondary), TextAlignment.Left))), V.P(12, 8), i % 2 == 0 ? t.P(0.03) : Brushes.Transparent, 6), Cross.Stretch));
            }
            col.Children.Add(V.Self(Card(table, false), Cross.Stretch));
            return Scroll(col);
        }

        // ── Inference Models ──────────────────────────────────────────
        UIElement ModelsTab()
        {
            var t = Theme.Current;
            var col = V.VLead(10);
            col.Align = Cross.Stretch;
            col.Children.Add(V.Self(V.H(8, V.Flex(SectionTitle("Discovered Local Engines & Models Hub", "Discovered from local tools on this PC: Google Antigravity (AGY CLI), OpenAI Codex (~/.codex), Anthropic Claude Code (~/.claude), Gemini CLI (~/.gemini) and Zed (%APPDATA%\\Zed).")),
                Pill("Rescan Engines", "arrow.clockwise", t.P(0.08), t.Primary, () => { _engines = null; Rescan(); })), Cross.Stretch));
            if (_engines == null) { col.Children.Add(V.T("Scanning…", 11, FontWeights.Normal, t.Secondary)); return Scroll(col); }
            foreach (var e in _engines)
            {
                var head = V.H(8, Sym.Icon("cpu", 12, e.Installed ? t.Accent : t.Secondary), V.T(e.Name, 12.5, FontWeights.SemiBold, t.Primary));
                if (e.Installed) head.Children.Add(V.Box(V.T("INSTALLED", 8.5, FontWeights.Bold, t.SysGreen), V.P(5, 1), t.Op(t.SysGreen, 0.12), 4));
                if (!string.IsNullOrEmpty(e.ActiveModel)) head.Children.Add(V.Box(V.Mono("ACTIVE: " + e.ActiveModel, 8.5, FontWeights.Bold, t.Accent), V.P(5, 1), t.A(0.12), 4));
                head.Children.Add(V.Sp());
                head.Children.Add(V.T(e.Models.Count + " models", 10.5, FontWeights.Medium, t.Secondary));
                var inner = V.VLead(6, V.Self(head, Cross.Stretch), V.Mono(e.Source, 10, FontWeights.Normal, t.Secondary));
                inner.Align = Cross.Stretch;
                if (e.Models.Count > 0)
                {
                    var wrap = new WrapPanel();
                    foreach (var m in e.Models.Take(40)) wrap.Children.Add(new Border { Child = V.Mono(m, 10, FontWeights.Normal, t.P(0.9)), Padding = new Thickness(6, 2, 6, 2), Margin = new Thickness(0, 0, 4, 4), CornerRadius = new CornerRadius(4), Background = t.P(0.06) });
                    inner.Children.Add(V.Self(wrap, Cross.Stretch));
                }
                col.Children.Add(V.Self(Card(inner, false), Cross.Stretch));
            }
            return Scroll(col);
        }
    }

    public class InferenceEngine
    {
        public string Name, Source, ActiveModel;
        public bool Installed;
        public List<string> Models = new List<string>();
    }

    /// <summary>LocalEcosystemDiscovery for Windows: models configured in, or listed by, the coding-agent CLIs on this PC.</summary>
    public static class InferenceEngineDiscovery
    {
        static string Home { get { return Environment.GetFolderPath(Environment.SpecialFolder.UserProfile); } }

        static string Read(string path) { try { return File.Exists(path) ? File.ReadAllText(path) : null; } catch (IOException) { return null; } catch (UnauthorizedAccessException) { return null; } }

        /// <summary>`model = "gpt-5-codex"` from a Codex config.toml (top level, before any [table]).</summary>
        public static string TomlModel(string toml)
        {
            if (toml == null) return null;
            foreach (var raw in toml.Replace("\r", "").Split('\n'))
            {
                string line = raw.Trim();
                if (line.StartsWith("[")) break;
                var m = Regex.Match(line, "^model\\s*=\\s*\"([^\"]+)\"");
                if (m.Success) return m.Groups[1].Value;
            }
            return null;
        }

        /// <summary>A string value from a JSON settings file ("model", or a nested "model": { "name": … }).</summary>
        public static string JsonModel(string json, params string[] keys)
        {
            if (string.IsNullOrWhiteSpace(json)) return null;
            try
            {
                var root = new JavaScriptSerializer().DeserializeObject(json) as Dictionary<string, object>;
                if (root == null) return null;
                foreach (var k in keys)
                {
                    object v;
                    if (!root.TryGetValue(k, out v)) continue;
                    if (v is string && ((string)v).Length > 0) return (string)v;
                    var d = v as Dictionary<string, object>;
                    object n;
                    if (d != null && (d.TryGetValue("name", out n) || d.TryGetValue("model", out n)) && n is string) return (string)n;
                }
            }
            catch (ArgumentException) { }
            catch (InvalidOperationException) { }
            return null;
        }

        /// <summary>Model ids from a CLI's model listing, one per line (bullets, numbering and descriptions after whitespace dropped).</summary>
        public static List<string> ParseModelList(string output)
        {
            var list = new List<string>();
            if (output == null) return list;
            foreach (var raw in output.Replace("\r", "").Split('\n'))
            {
                string line = Regex.Replace(raw.Trim(), "^([-*•]|\\d+[.)])\\s*", "");
                if (line.Length == 0 || line.EndsWith(":")) continue;
                string id = line.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries)[0].Trim('`', '"', ',');
                if (Regex.IsMatch(id, "^[A-Za-z0-9][A-Za-z0-9._:/-]{1,80}$") && id.IndexOfAny(new[] { '.', '-', '/', ':' }) >= 0 && !list.Contains(id)) list.Add(id);
            }
            return list;
        }

        public static List<InferenceEngine> Scan()
        {
#if ACP_SUBAGENT_API
            try { return AcpEngineSource.Scan(); } catch (Exception ex) { Debug.WriteLine("acp engines: " + ex.Message); }
#endif
            var list = new List<InferenceEngine>();
            Func<string, bool> has = c => LspManager.FindExecutable(c) != null;
            var agy = new InferenceEngine { Name = "Google Antigravity (AGY CLI)", Source = "agy models", Installed = has("agy") };
            if (agy.Installed)
            {
                var r = StudioProcess.Run(LspManager.FindExecutable("agy"), "models", null, 15000, null);
                if (!r.TimedOut) agy.Models = ParseModelList(r.StdOut);
            }
            list.Add(agy);
            var codex = new InferenceEngine { Name = "OpenAI Codex", Source = "~/.codex/config.toml", Installed = has("codex") };
            codex.ActiveModel = TomlModel(Read(Path.Combine(Home, ".codex", "config.toml")));
            if (codex.ActiveModel != null) codex.Models.Add(codex.ActiveModel);
            list.Add(codex);
            var claude = new InferenceEngine { Name = "Anthropic Claude Code", Source = "~/.claude/settings.json", Installed = has("claude") };
            claude.ActiveModel = JsonModel(Read(Path.Combine(Home, ".claude", "settings.json")), "model");
            if (claude.ActiveModel != null) claude.Models.Add(claude.ActiveModel);
            list.Add(claude);
            var gemini = new InferenceEngine { Name = "Google Gemini CLI", Source = "~/.gemini/settings.json", Installed = has("gemini") };
            gemini.ActiveModel = JsonModel(Read(Path.Combine(Home, ".gemini", "settings.json")), "model");
            if (gemini.ActiveModel != null) gemini.Models.Add(gemini.ActiveModel);
            list.Add(gemini);
            string zedPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Zed", "settings.json");
            var zed = new InferenceEngine { Name = "Zed / ZCode", Source = "%APPDATA%\\Zed\\settings.json", Installed = File.Exists(zedPath) };
            string zedJson = Read(zedPath);
            if (zedJson != null)
            {
                var m = Regex.Match(zedJson, "\"default_model\"\\s*:\\s*\\{[^}]*\"model\"\\s*:\\s*\"([^\"]+)\"");
                if (m.Success) { zed.ActiveModel = m.Groups[1].Value; zed.Models.Add(zed.ActiveModel); }
            }
            list.Add(zed);
            return list;
        }
    }
}
