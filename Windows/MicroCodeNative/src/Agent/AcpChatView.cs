// ACP agent chat — port of Views/AI/ACPAgentChatView.swift, ACPPermissionView.swift and ACPSessionControlsView: chat with an
// external agent over ACP (or its headless CLI), with the agent-reported model / mode menus, permission mode, permission cards
// (Approve / Reject answer the agent's session/request_permission), a Stop button that sends session/cancel, and New Chat.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public class AcpChatRow
    {
        public string Role = "agent"; // user | agent | system
        public string Type = "text";  // text | thinking | tool_call | tool_result | permission | error
        public string Content = "", ToolName, PermissionId;
        public bool Success = true;
    }

    public class AcpChatView : Border
    {
        readonly List<AcpChatRow> _rows = new List<AcpChatRow>();
        AcpAgentSession _session;
        AcpTurn _turn;
        AcpChatRow _responseRow, _thinkingRow;
        readonly Border _header = new Border(), _permissions = new Border();
        readonly StackPanel _list = new StackPanel();
        readonly ScrollViewer _scroll;
        readonly TextBox _input;
        bool _queued;
        readonly DispatcherTimer _clock;
        const int MaxRows = 400;

        public AcpChatView(string agentId)
        {
            var t = Theme.Current;
            Background = t.WorkspaceBackground;
            _scroll = new ScrollViewer { Content = new Border { Child = _list, Padding = new Thickness(14, 10, 14, 10) }, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
            var field = AgentUI.Field("Ask the agent… (Enter to send, Shift+Enter for a new line)", 12, false, true, out _input);
            _input.PreviewKeyDown += (s, e) =>
            {
                if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Shift) == 0) { e.Handled = true; Send(); }
            };
            var send = AgentUI.Pill("paperplane.fill", "Send", Brushes.White, t.Accent, 11, FontWeights.SemiBold, Send);
            var footer = new DockPanel { LastChildFill = true, Margin = new Thickness(12, 8, 12, 12) };
            DockPanel.SetDock(send, Dock.Right);
            send.Margin = new Thickness(8, 0, 0, 0);
            send.VerticalAlignment = VerticalAlignment.Bottom;
            footer.Children.Add(send);
            footer.Children.Add(field);

            var root = new DockPanel { LastChildFill = true };
            DockPanel.SetDock(_header, Dock.Top);
            DockPanel.SetDock(footer, Dock.Bottom);
            DockPanel.SetDock(_permissions, Dock.Bottom);
            root.Children.Add(_header);
            root.Children.Add(footer);
            root.Children.Add(_permissions);
            root.Children.Add(_scroll);
            Child = root;

            _clock = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
            _clock.Tick += delegate { if (_session != null && _session.IsRunningTask) RenderHeader(); };
            Loaded += delegate
            {
                AcpHostService.Changed -= Queue; AcpHostService.Changed += Queue;
                IsolatedApprovals.Changed -= Queue; IsolatedApprovals.Changed += Queue;
                if (_session != null) _session.SetInteractivePermissions(true);
                _clock.Start();
            };
            Unloaded += delegate
            {
                AcpHostService.Changed -= Queue;
                IsolatedApprovals.Changed -= Queue;
                if (_session != null) _session.SetInteractivePermissions(false);
                _clock.Stop();
            };
            if (!string.IsNullOrEmpty(agentId)) SelectAgent(AcpAgentKinds.Find(agentId));
            else if (AcpHostService.ActiveSession != null) Attach(AcpHostService.ActiveSession);
            Render();
            System.Threading.Tasks.Task.Run(() => AcpHostService.DetectInstalledAgents());
        }

        public AcpAgentSession Session { get { return _session; } }

        static string Workspace
        {
            get
            {
                var app = AppState.Shared;
                if (app != null && !string.IsNullOrEmpty(app.WorkspaceFolder)) return app.WorkspaceFolder;
                return Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            }
        }

        void Queue()
        {
            if (_queued) return;
            _queued = true;
            Dispatcher.BeginInvoke(new Action(() => { _queued = false; Render(); }), DispatcherPriority.Background);
        }

        public void SelectAgent(AcpAgentKind kind)
        {
            if (kind == null) return;
            var cfg = AcpHostService.QuickConnect(kind, null);
            if (cfg == null)
            {
                // not installed: an ACP adapter alone may still be enough (claude-code-acp, codex-acp)
                if (!AcpAdapterResolver.SupportedKinds.Contains(kind)) { AddRow(new AcpChatRow { Role = "system", Type = "error", Content = kind.DisplayName + " is not installed. " + (AcpAdapterResolver.InstallCommand(kind) ?? "") }); Render(); return; }
                cfg = AcpAgentConfig.DefaultFor(kind, kind.DefaultCommand);
                AcpHostService.RegisterAgent(cfg);
                AcpHostService.ActiveAgentId = cfg.Id;
            }
            Attach(AcpHostService.GetOrCreateSession(cfg));
        }

        void Attach(AcpAgentSession s)
        {
            if (_session == s) return;
            if (_session != null) { _session.EventRaised -= OnEvent; _session.Changed -= OnChanged; _session.SetInteractivePermissions(false); }
            _session = s;
            AcpHostService.ActiveAgentId = s.Id;
            s.EventRaised += OnEvent;
            s.Changed += OnChanged;
            s.SetInteractivePermissions(true);
            _rows.Clear();
            _responseRow = _thinkingRow = null;
            Queue();
        }

        void OnChanged(AcpAgentSession s) { Dispatcher.BeginInvoke(new Action(Queue)); }

        void OnEvent(AcpAgentSession s, AcpEvent ev)
        {
            Dispatcher.BeginInvoke(new Action(() => { if (s == _session) Apply(ev); }));
        }

        void AddRow(AcpChatRow r)
        {
            _rows.Add(r);
            if (_rows.Count > MaxRows) _rows.RemoveRange(0, _rows.Count - MaxRows);
        }

        /// <summary>Event → transcript rows (one growing response row per turn, consecutive thinking chunks merged).</summary>
        void Apply(AcpEvent ev)
        {
            if (ev.Kind != "thinking" && ev.Kind != "system" && ev.Kind != "progress" && ev.Kind != "session_init") _thinkingRow = null;
            switch (ev.Kind)
            {
                case "text":
                    if (_responseRow == null) { _responseRow = new AcpChatRow(); AddRow(_responseRow); }
                    _responseRow.Content += ev.Text;
                    break;
                case "thinking":
                    if (_thinkingRow == null) { _thinkingRow = new AcpChatRow { Type = "thinking" }; AddRow(_thinkingRow); }
                    _thinkingRow.Content += ev.Text;
                    break;
                case "tool_call":
                {
                    string summary = ev.Diffs.Count == 0 ? ev.DisplaySummary : string.Join("\n", new[] { ev.DisplaySummary }.Concat(ev.Diffs.Select(d => d.Summary)));
                    AddRow(new AcpChatRow { Type = "tool_call", Content = summary, ToolName = ev.ToolName });
                    _responseRow = null;
                    break;
                }
                case "tool_result":
                    AddRow(new AcpChatRow { Type = "tool_result", Content = ev.Text, ToolName = ev.ToolName, Success = !ev.IsError });
                    _responseRow = null;
                    break;
                case "permission":
                    AddRow(new AcpChatRow { Type = "permission", Content = ev.Permission.Description, PermissionId = ev.Permission.Id });
                    break;
                case "error":
                    AddRow(new AcpChatRow { Type = "error", Content = ev.Text });
                    break;
                case "complete":
                    if (_responseRow == null && !string.IsNullOrEmpty(ev.Text)) AddRow(new AcpChatRow { Content = ev.Text });
                    _responseRow = null;
                    break;
                case "system":
                    if (ev.Subtype == "model_unavailable" || ev.Subtype == "rpc_error" || ev.Subtype == "rpc_timeout") AddRow(new AcpChatRow { Role = "system", Type = "error", Content = ev.Text });
                    break;
            }
            Queue();
        }

        void Send()
        {
            string prompt = (_input.Text ?? "").Trim();
            if (prompt.Length == 0) return;
            if (_session == null)
            {
                AddRow(new AcpChatRow { Role = "agent", Type = "error", Content = "No agent connected. Pick an installed agent from the agent menu." });
                Render();
                return;
            }
            _input.Text = "";
            SendPrompt(prompt);
        }

        /// <summary>Sends a prompt (a prompt during a running turn cancels that turn and runs after it).</summary>
        public void SendPrompt(string prompt)
        {
            if (_session == null || string.IsNullOrWhiteSpace(prompt)) return;
            AddRow(new AcpChatRow { Role = "user", Content = prompt });
            _responseRow = _thinkingRow = null;
            _session.SetInteractivePermissions(true);
            string model = _session.CurrentModelId ?? _session.Model;
            _turn = _session.Start(prompt, Workspace, model);
            Render();
        }

        void Stop()
        {
            if (_session == null) return;
            // session/cancel, pending permissions answered `cancelled`, then the process tree is stopped after a grace period
            _session.Stop();
            AddRow(new AcpChatRow { Role = "system", Type = "error", Content = "Stopped." });
            Render();
        }

        void NewChat()
        {
            if (_session == null) return;
            _session.ResetSession();
            _rows.Clear();
            _responseRow = _thinkingRow = null;
            Render();
        }

        public void Render()
        {
            RenderHeader();
            RenderRows();
            RenderPermissions();
        }

        void RenderHeader()
        {
            var t = Theme.Current;
            string agentName = _session != null ? _session.Config.Name : "No agent";
            var agentBtn = AgentUI.Pill("terminal", agentName + " ▾", t.Primary, t.P(0.06), 11.5, FontWeights.SemiBold, null);
            agentBtn.MenuItems = AgentMenu;
            var row = V.H(8, agentBtn);
            if (_session != null)
            {
                string state = _session.State;
                var c = state == "running" ? t.SysOrange : state == "ready" ? t.SysGreen : state == "error" ? t.SysRed : t.SysGray;
                int secs = _session.ElapsedSeconds;
                string status = _session.StatusLabel + (state == "running" && secs > 0 ? " · " + (secs / 60).ToString("00") + ":" + (secs % 60).ToString("00") : "");
                row.Children.Add(V.Box(V.H(5, V.Dot(7, c), V.Shrink(V.Mono(status.Length > 70 ? status.Substring(0, 67) + "..." : status, 10, FontWeights.Medium, t.Primary))), V.P(8, 3), t.Op(c, 0.12), 99));
                if (_session.TransportLabel != null) row.Children.Add(V.Shrink(V.Mono(_session.TransportLabel, 10, FontWeights.Normal, t.Secondary)));
                row.Children.Add(V.Sp());
                var models = _session.AvailableModels;
                if (models.Count == 0)
                {
                    var eco = AcpEcosystemDiscovery.ModelsFor(_session.Config.Kind.EngineId);
                    models = eco.Select(m => new AcpSessionModel { Id = m.Id, Name = m.Name }).ToList();
                }
                if (models.Count > 0)
                {
                    string cur = _session.CurrentModelId ?? _session.Model ?? "Agent default";
                    var mb = AgentUI.Pill("cpu", cur + " ▾", t.Secondary, t.P(0.05), 10.5, FontWeights.Medium, null);
                    var snapshot = models;
                    mb.MenuItems = () => snapshot.Select(m => { var id = m.Id; return new MenuItemSpec { Title = m.Name, Checked = id == (_session.CurrentModelId ?? _session.Model), Action = () => _session.SelectModel(id) }; }).ToList();
                    row.Children.Add(mb);
                }
                var modes = _session.AvailableModes;
                if (modes.Count > 0)
                {
                    string curMode = _session.CurrentModeId ?? "mode";
                    var md = AgentUI.Pill("slider.horizontal.3", curMode + " ▾", t.Secondary, t.P(0.05), 10.5, FontWeights.Medium, null);
                    md.MenuItems = () => modes.Select(m => { var id = m.Id; return new MenuItemSpec { Title = m.Name, Checked = id == _session.CurrentModeId, Action = () => _session.SelectMode(id) }; }).ToList();
                    row.Children.Add(md);
                }
                var cfg = _session.Config;
                var pm = AgentUI.Pill("lock.shield", AcpHostService.ModeDisplayName(cfg.PermissionMode) + " ▾", t.Secondary, t.P(0.05), 10.5, FontWeights.Medium, null);
                pm.ToolTip = cfg.PermissionMode == AcpPermissionMode.FullAuto ? "CLI agents run with their permission checks bypassed (edits and commands without asking)." : "CLI agents run read-only (edits and commands are denied; ACP agents ask you). Switch to Full Auto to let them edit and run commands.";
                pm.MenuItems = () => new[] { AcpPermissionMode.ReviewEach, AcpPermissionMode.AutoApproveReads, AcpPermissionMode.FullAuto }
                    .Select(m => { var mode = m; return new MenuItemSpec { Title = AcpHostService.ModeDisplayName(mode), Checked = cfg.PermissionMode == mode, Action = () => AcpHostService.SetPermissionMode(cfg.Id, mode) }; }).ToList();
                row.Children.Add(pm);
                row.Children.Add(V.Tip(AgentUI.Pill("square.and.pencil", "New Chat", t.Secondary, t.P(0.05), 10.5, FontWeights.Medium, NewChat), "Start a fresh conversation (frees the agent's session)"));
                if (_session.IsRunningTask || state == "connecting" || state == "initializing")
                    row.Children.Add(V.Tip(AgentUI.Pill("stop.fill", "Stop", t.SysRed, t.Op(t.SysRed, 0.12), 10.5, FontWeights.SemiBold, Stop), "Cancel the running turn (session/cancel)"));
                var usage = _session.ContextUsage;
                if (usage != null) row.Children.Add(V.Mono(usage.Summary, 9.5, FontWeights.Normal, t.Tertiary));
            }
            else row.Children.Add(V.Sp());
            _header.Child = V.Box(row, V.P(12, 8), t.P(0.025), 0);
            _header.BorderBrush = t.Separator;
            _header.BorderThickness = new Thickness(0, 0, 0, 1);
        }

        List<MenuItemSpec> AgentMenu()
        {
            var items = new List<MenuItemSpec> { MenuItemSpec.Header("External Agents (ACP)") };
            foreach (var a in AcpHostService.ListKnown())
            {
                var kind = AcpAgentKinds.Find(a.Id);
                if (kind == null) continue;
                bool usable = a.Available || (AcpAdapterResolver.Cached(kind) != null && AcpAdapterResolver.Cached(kind).UsesAcp);
                string badge = a.UsesAcp == true ? "ACP" : a.Available ? "CLI" : "not installed";
                var k = kind;
                items.Add(new MenuItemSpec
                {
                    Title = a.Name + " · " + badge,
                    Icon = usable ? "checkmark.circle.fill" : "circle.dashed",
                    Disabled = !usable,
                    Checked = _session != null && _session.Config.KindRaw == kind.Raw,
                    Action = () => { SelectAgent(k); Render(); }
                });
            }
            items.Add(MenuItemSpec.Sep());
            items.Add(MenuItemSpec.Item("Rescan installed agents", "arrow.clockwise", () => System.Threading.Tasks.Task.Run(() => { AcpAdapterResolver.Invalidate(); AcpLoginShellPath.Invalidate(); AcpHostService.DetectInstalledAgents(); AcpHostService.RefreshAdapterResolutions(true); AcpEcosystemDiscovery.Refresh(true); })));
            return items;
        }

        void RenderRows()
        {
            var t = Theme.Current;
            bool atBottom = _scroll.VerticalOffset >= _scroll.ScrollableHeight - 24;
            _list.Children.Clear();
            if (_rows.Count == 0)
            {
                string hint = _session == null ? "No agent connected — pick one from the agent menu." : "Send a prompt to " + _session.Config.Name + ".";
                _list.Children.Add(V.Wrap(V.T(hint, 12, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            }
            foreach (var r in _rows)
            {
                UIElement el;
                if (r.Role == "user")
                {
                    var b = V.Box(V.Wrap(V.T(r.Content, 12.5, FontWeights.Normal, t.Primary), TextAlignment.Left), V.P(10, 7), t.A(0.14), 8);
                    b.HorizontalAlignment = HorizontalAlignment.Right;
                    b.MaxWidth = 620;
                    el = b;
                }
                else if (r.Type == "thinking")
                    el = V.Box(V.Wrap(V.T(r.Content, 11, FontWeights.Normal, t.Tertiary), TextAlignment.Left), V.P(10, 6), t.P(0.03), 6);
                else if (r.Type == "tool_call")
                    el = V.Box(V.H(6, Sym.Icon("wrench.and.screwdriver", 10, t.SysBlue), V.Shrink(V.Wrap(V.Mono(r.Content, 10.5, FontWeights.Normal, t.Primary), TextAlignment.Left))), V.P(9, 5), t.Op(t.SysBlue, 0.08), 6);
                else if (r.Type == "tool_result")
                {
                    string body = r.Content.Length > 1200 ? r.Content.Substring(0, 1200) + "…" : r.Content;
                    var c = r.Success ? t.SysGreen : t.SysRed;
                    el = V.Box(V.H(6, Sym.Icon(r.Success ? "checkmark" : "xmark", 9, c), V.Shrink(V.Wrap(V.Mono(body, 10, FontWeights.Normal, t.P(0.8)), TextAlignment.Left))), V.P(9, 5), t.P(0.03), 6);
                }
                else if (r.Type == "permission")
                {
                    var req = _session != null ? _session.PendingPermissions.FirstOrDefault(p => p.Id == r.PermissionId) : null;
                    string verdict = req == null || req.IsApproved == null ? "waiting" : req.IsApproved == true ? "approved" : "rejected";
                    el = V.Box(V.H(6, Sym.Icon("lock.shield", 10, t.SysOrange), V.Shrink(V.Wrap(V.T("Permission requested: " + r.Content, 11, FontWeights.Medium, t.Primary), TextAlignment.Left)), V.Sp(), V.Mono(verdict, 9.5, FontWeights.Medium, t.SysOrange)), V.P(9, 5), t.Op(t.SysOrange, 0.08), 6);
                }
                else if (r.Type == "error")
                    el = V.Box(V.H(6, Sym.Icon("exclamationmark.triangle.fill", 10, t.SysRed), V.Shrink(V.Wrap(V.T(r.Content, 11.5, FontWeights.Normal, t.SysRed), TextAlignment.Left))), V.P(9, 5), t.Op(t.SysRed, 0.08), 6);
                else
                {
                    var tb = V.Wrap(V.T(r.Content, 12.5, FontWeights.Normal, t.Primary), TextAlignment.Left);
                    el = tb;
                }
                var fe = el as FrameworkElement;
                if (fe != null) fe.Margin = new Thickness(0, 0, 0, 8);
                _list.Children.Add(el);
            }
            if (atBottom) _scroll.Dispatcher.BeginInvoke(new Action(() => _scroll.ScrollToBottom()), DispatcherPriority.Background);
        }

        /// <summary>Cards for the session's unanswered permission requests (ACPPermissionView) plus ACP sub-agent approvals.</summary>
        void RenderPermissions()
        {
            var t = Theme.Current;
            var col = V.VLead(8);
            col.Align = Cross.Stretch;
            if (_session != null)
            {
                foreach (var p in _session.PendingPermissions.Where(x => x.IsApproved == null))
                {
                    var req = p;
                    var body = V.VLead(6);
                    body.Align = Cross.Stretch;
                    body.Children.Add(V.H(8, Sym.Icon("lock.shield.fill", 12, t.SysOrange), V.Shrink(V.T("Permission Required — " + _session.Config.Name, 12, FontWeights.SemiBold, t.Primary)), V.Sp(), V.Mono(req.Kind ?? "action", 9.5, FontWeights.Medium, t.SysOrange)));
                    body.Children.Add(V.Wrap(V.T(req.Description, 11.5, FontWeights.Normal, t.Primary), TextAlignment.Left));
                    if (!string.IsNullOrEmpty(req.Command))
                        body.Children.Add(V.Self(V.Box(V.Wrap(V.Mono("$ " + req.Command, 10.5, FontWeights.Normal, t.P(0.9)), TextAlignment.Left), V.P(8, 6), t.P(0.05), 5), Cross.Stretch));
                    if (!string.IsNullOrEmpty(req.FilePath))
                    {
                        body.Children.Add(V.Mono("File Modification: " + req.FilePath, 10.5, FontWeights.Medium, t.Secondary));
                        var diff = new List<UIElement>();
                        foreach (var line in (req.OldContent ?? "").Split('\n').Where(l => l.Length > 0).Take(8)) diff.Add(V.Mono("- " + line, 10, FontWeights.Normal, t.SysRed));
                        foreach (var line in (req.NewContent ?? "").Split('\n').Where(l => l.Length > 0).Take(8)) diff.Add(V.Mono("+ " + line, 10, FontWeights.Normal, t.SysGreen));
                        if (diff.Count > 0) body.Children.Add(V.Self(V.Box(V.VLead(1, diff.ToArray()), V.P(8, 6), t.P(0.04), 5), Cross.Stretch));
                    }
                    var reject = AgentUI.Pill("xmark", "Reject", t.Op(t.SysRed, 0.9), t.Op(t.SysRed, 0.1), 11, FontWeights.Medium, () => { _session.RespondToPermission(req.Id, false); Render(); });
                    var approve = AgentUI.Pill("checkmark", "Approve", Brushes.White, t.Accent, 11, FontWeights.SemiBold, () => { _session.RespondToPermission(req.Id, true); Render(); });
                    body.Children.Add(V.Self(V.H(8, V.Sp(), reject, approve), Cross.Stretch));
                    col.Children.Add(V.Self(V.Box(body, V.P(12, 10), t.P(0.035), 9, t.Op(t.SysOrange, 0.35), 1), Cross.Stretch));
                }
            }
            var others = AgentUI.ApprovalCards("acp");
            if (others != null) col.Children.Add(V.Self((FrameworkElement)others, Cross.Stretch));
            _permissions.Child = col.Children.Count == 0 ? null : V.Box(col, V.P(12, 6, 12, 0), Brushes.Transparent, 0);
            _permissions.Visibility = col.Children.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
        }
    }

    /// <summary>The ACP chat in its own window (one per app; reused).</summary>
    public static class AcpChatWindow
    {
        static Window _window;

        public static AcpChatView Open(string agentId, string prompt)
        {
            var t = Theme.Current;
            AcpChatView view;
            if (_window != null && _window.IsLoaded)
            {
                view = (AcpChatView)_window.Content;
                if (!string.IsNullOrEmpty(agentId)) { view.SelectAgent(AcpAgentKinds.Find(agentId)); view.Render(); }
                _window.Activate();
            }
            else
            {
                view = new AcpChatView(agentId);
                var w = new Window
                {
                    Title = "ACP Agent Chat", Content = view, Width = 860, Height = 720, Background = t.WorkspaceBackground,
                    WindowStartupLocation = WindowStartupLocation.CenterOwner, FontFamily = UIFonts.UI
                };
                var owner = Application.Current != null ? Application.Current.MainWindow : null;
                if (owner != null && owner != w && owner.IsLoaded) w.Owner = owner;
                w.SourceInitialized += delegate { Native.StyleWindow(w, t.IsDark); };
                w.Closed += delegate { _window = null; };
                _window = w;
                w.Show();
            }
            if (!string.IsNullOrWhiteSpace(prompt)) view.SendPrompt(prompt);
            return view;
        }
    }
}
