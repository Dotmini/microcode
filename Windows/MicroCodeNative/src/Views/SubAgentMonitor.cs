// Port of Views/AI/SubAgentMonitorView.swift + SubAgentDetailSheet.swift: live list of sub-agents with status pills, Kill /
// Kill All, and an inline inspector (assigned prompt, elapsed time, tokens, execution transcript, final report).
// The monitor reads sub-agents through ISubAgentSource so it can be rewired to the ACP sub-agent state API without touching
// the view; HarnessSubAgentSource adapts today's SubAgentHarness (Agent/Acp.cs).
using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public class SubAgentSnapshot
    {
        public string Id = "", Role = "", TypeName = "", Model = "", State = "running", Detail, Prompt = "", Report, Error, CurrentTool;
        public int TokensUsed;
        public DateTime StartedAt = DateTime.UtcNow;
        public DateTime? FinishedAt;
        public List<string> Log = new List<string>();
        public bool IsRunning { get { return State == "running"; } }
    }

    /// <summary>What the monitor needs from a sub-agent backend.</summary>
    public interface ISubAgentSource
    {
        List<SubAgentSnapshot> List();
        void Kill(string id);
        void KillAll();
        /// <summary>Raised on any thread when the list may have changed (the monitor also polls).</summary>
        event Action Changed;
    }

    /// <summary>Adapter over SubAgentHarness (Acp.cs). Replace SubAgentSources.Current to point the monitor elsewhere.</summary>
    public class HarnessSubAgentSource : ISubAgentSource
    {
        public List<SubAgentSnapshot> List()
        {
            var list = new List<SubAgentSnapshot>();
            foreach (var i in SubAgentHarness.ListSubagents())
            {
                var s = new SubAgentSnapshot { Id = i.Id, Role = i.Role, TypeName = i.TypeName, Model = i.Model, State = i.Status ?? "running", StartedAt = i.CreatedAt, Error = i.Error };
                List<string> inbox;
                lock (i.Inbox) inbox = new List<string>(i.Inbox);
                var first = inbox.FirstOrDefault(m => m.StartsWith("user: "));
                s.Prompt = first != null ? first.Substring(6) : "";
                s.Log = inbox;
                if (!string.IsNullOrEmpty(i.Result)) s.Report = i.Result;
                if (!s.IsRunning) s.FinishedAt = i.UpdatedAt;
                if (!string.IsNullOrEmpty(i.Error)) s.Detail = i.Error;
                else if (s.IsRunning && !string.IsNullOrEmpty(i.Workspace)) s.Detail = "Working in " + i.Workspace;
                // rough size of what went through the agent (4 chars ≈ 1 token), the Mac's "~n tokens"
                int chars = s.Prompt.Length + (s.Report ?? "").Length;
                s.TokensUsed = chars / 4;
                list.Add(s);
            }
            return list;
        }

        public void Kill(string id) { SubAgentHarness.ManageSubagents("kill", id); }
        public void KillAll() { SubAgentHarness.ManageSubagents("kill_all"); }
        public event Action Changed { add { } remove { } } // today's harness has no events; the monitor polls
    }

    public static class SubAgentSources
    {
        /// <summary>The harness behind the monitor. SubAgentEventSource.cs (compiled with ACP_SUBAGENT_API) switches it to
        /// the event-driven SubAgentHarness from the ACP stream.</summary>
        public static ISubAgentSource Current = Create();

        static ISubAgentSource Create()
        {
#if ACP_SUBAGENT_API
            return new EventSubAgentSource();
#else
            return new HarnessSubAgentSource();
#endif
        }

        public static string DisplayState(string s)
        {
            switch (s) { case "running": return "Running"; case "completed": return "Completed"; case "failed": return "Failed"; case "killed": return "Terminated"; default: return string.IsNullOrEmpty(s) ? "Pending" : char.ToUpper(s[0]) + s.Substring(1); }
        }

        public static string StateIcon(string s)
        {
            switch (s) { case "running": return "bolt.fill"; case "completed": return "checkmark.circle.fill"; case "failed": return "exclamationmark.triangle.fill"; case "killed": return "xmark.octagon.fill"; default: return "clock"; }
        }

        public static SolidColorBrush StateColor(string s)
        {
            var t = Theme.Current;
            switch (s) { case "running": return t.Accent; case "completed": return t.SysGreen; case "failed": return t.SysOrange; case "killed": return t.SysRed; default: return t.SysGray; }
        }

        /// <summary>SubAgentDetailSheet.elapsedTime: "42s" under a minute, else "3m 7s".</summary>
        public static string Elapsed(DateTime start, DateTime? end, DateTime now)
        {
            double sec = Math.Max(0, ((end ?? now) - start).TotalSeconds);
            if (sec < 60) return (int)sec + "s";
            return ((int)sec / 60) + "m " + ((int)sec % 60) + "s";
        }
    }

    public class SubAgentMonitorWindow : SheetWindow
    {
        readonly Grid _split = new Grid();
        readonly StackPanel _list = new StackPanel();
        readonly Border _listHost = new Border(), _detail = new Border(), _badge = new Border(), _killAll = new Border();
        string _selected, _sig;
        readonly DispatcherTimer _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(800) };

        public new static void Show()
        {
            if (Reactivate<SubAgentMonitorWindow>()) return;
            ((Window)new SubAgentMonitorWindow()).Show();
        }

        SubAgentMonitorWindow() : base("SubAgent Process Monitor", 720, 480)
        {
            var t = Theme.Current;
            MinWidth = 460; MinHeight = 440;
            var done = Pill("Done", null, t.P(0.08), t.Primary, Close);
            SetHeader("cpu", "SubAgent Process Monitor", null, _badge, _killAll, done);
            _split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 280 });
            _split.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            _split.Children.Add(_listHost);
            Grid.SetColumn(_detail, 1); _split.Children.Add(_detail);
            SetBody(_split);
            _timer.Tick += delegate { Refresh(false); };
            var src = SubAgentSources.Current;
            Action changed = () => Dispatcher.BeginInvoke(new Action(() => Refresh(false)));
            src.Changed += changed;
            Loaded += delegate { _timer.Start(); };
            Closed += delegate { _timer.Stop(); src.Changed -= changed; };
            Refresh(true);
        }

        void Refresh(bool force)
        {
            var subs = SubAgentSources.Current.List();
            string sig = string.Join("|", subs.Select(s => s.Id + s.State + s.Log.Count + (s.Report ?? "").Length)) + "#" + _selected;
            // the elapsed clock of a running agent ticks every refresh; the rest only rebuilds on change
            bool anyRunning = subs.Any(s => s.IsRunning);
            if (!force && sig == _sig && !(anyRunning && _selected != null)) return;
            _sig = sig;
            Render(subs);
        }

        void Render(List<SubAgentSnapshot> subs)
        {
            var t = Theme.Current;
            int running = subs.Count(s => s.IsRunning);
            _badge.Child = running > 0 ? V.Box(V.H(5, V.Dot(6, t.Accent), V.Mono(running + " Active", 10.5, FontWeights.Medium, t.P(0.9))), V.P(8, 3), t.P(0.06), 12) : null;
            _killAll.Child = running > 0 ? Pill("Kill All", "stop.circle", t.Op(t.SysRed, 0.12), t.Op(t.SysRed, 0.9), () => { SubAgentSources.Current.KillAll(); Refresh(true); }) : null;
            if (_killAll.Child != null) ((FrameworkElement)_killAll.Child).ToolTip = "Terminate all running subagents";

            if (subs.Count == 0)
            {
                _listHost.Child = V.Vs(10, V.Sp(), Sym.Icon("square.stack.3d.up", 28, t.S(0.4)), V.T("No SubAgents deployed", 12, FontWeights.Medium, t.Secondary),
                    V.Wrap(V.T("The Main Agent will autonomously invoke domain specialists for complex tasks.", 10.5, FontWeights.Normal, t.S(0.7)), TextAlignment.Center), V.Sp());
                ((FrameworkElement)_listHost.Child).Margin = new Thickness(32);
            }
            else
            {
                _list.Children.Clear();
                foreach (var s in subs) _list.Children.Add(Card(s));
                _listHost.Child = new ScrollViewer { Content = V.Box(_list, V.P(14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            }
            var sel = _selected == null ? null : subs.FirstOrDefault(s => s.Id == _selected);
            if (sel == null) { _selected = null; _detail.Child = null; _split.ColumnDefinitions[1].Width = GridLength.Auto; }
            else { _detail.Child = Detail(sel); _split.ColumnDefinitions[1].Width = new GridLength(Math.Max(300, ActualWidth * 0.5)); }
        }

        UIElement Card(SubAgentSnapshot s)
        {
            var t = Theme.Current;
            var c = SubAgentSources.StateColor(s.State);
            bool selected = s.Id == _selected;
            var top = V.H(6, Sym.Icon(SubAgentSources.StateIcon(s.State), 11, c), V.T(s.Role, 12, FontWeights.SemiBold, t.Primary), V.Mono("(" + s.TypeName + ")", 10, FontWeights.Normal, t.Secondary), V.Sp(),
                V.Box(V.T(SubAgentSources.DisplayState(s.State), 9.5, FontWeights.Medium, c), V.P(6, 2), t.Op(c, 0.12), 4));
            if (s.IsRunning)
            {
                string id = s.Id;
                var kill = V.Button(Sym.Icon("xmark.circle", 12, t.Op(t.SysRed, 0.8)), () => { SubAgentSources.Current.Kill(id); Refresh(true); });
                kill.ToolTip = "Terminate process";
                top.Children.Add(kill);
            }
            var col = V.VLead(6, V.Self(top, Cross.Stretch));
            col.Align = Cross.Stretch;
            if (!string.IsNullOrEmpty(s.Detail)) { var d = V.T(s.Detail, 10.5, FontWeights.Normal, t.Secondary); d.TextWrapping = TextWrapping.Wrap; d.MaxHeight = 30; col.Children.Add(d); }
            col.Children.Add(V.Mono(s.Prompt, 10, FontWeights.Normal, t.S(0.8)));
            string sid = s.Id;
            var inspect = V.Button(V.T(selected ? "Hide Log ▴" : "View Log ➔", 10, FontWeights.Medium, t.Accent), () => { _selected = _selected == sid ? null : sid; Refresh(true); });
            col.Children.Add(V.Self(V.H(4, s.TokensUsed > 0 ? V.Mono("~" + s.TokensUsed + " tokens", 9.5, FontWeights.Normal, t.S(0.6)) : null, V.Sp(), inspect), Cross.Stretch));
            return new Border { Child = col, Padding = new Thickness(10), Margin = new Thickness(0, 0, 0, 8), CornerRadius = new CornerRadius(8), Background = selected ? t.P(0.08) : t.P(0.035), BorderBrush = selected ? t.A(0.5) : t.P(0.08), BorderThickness = new Thickness(1) };
        }

        UIElement Detail(SubAgentSnapshot s)
        {
            var t = Theme.Current;
            var c = SubAgentSources.StateColor(s.State);
            var close = V.Button(V.Box(Sym.Icon("xmark", 10, t.Secondary, FontWeights.SemiBold), V.P(4), Brushes.Transparent, 4), () => { _selected = null; Refresh(true); });
            var col = V.VLead(10,
                V.Self(V.H(6, Sym.Icon(SubAgentSources.StateIcon(s.State), 12, c), V.VLead(1, V.T(s.Role, 13, FontWeights.Bold, t.Primary), V.Mono(s.TypeName + (string.IsNullOrEmpty(s.Model) || s.Model == "inherit" ? "" : " · " + s.Model), 10, FontWeights.Normal, t.Secondary)), V.Sp(),
                    V.Box(V.Mono(SubAgentSources.DisplayState(s.State), 9.5, FontWeights.Medium, t.P(0.7)), V.P(8, 3), t.P(0.06), 4), close), Cross.Stretch),
                V.Self(V.Line(t.Op(t.Separator, 0.3), true), Cross.Stretch),
                Label("Assigned Prompt:"),
                V.Self(Block(s.Prompt, true, t.P(0.04), double.NaN), Cross.Stretch),
                V.H(12, V.H(4, Sym.Icon("clock", 9, t.Secondary), V.Mono(SubAgentSources.Elapsed(s.StartedAt, s.FinishedAt, DateTime.UtcNow), 10, FontWeights.Normal, t.Secondary)),
                    s.TokensUsed > 0 ? V.H(4, Sym.Icon("text.word.spacing", 9, t.Secondary), V.Mono("~" + s.TokensUsed + " tokens", 10, FontWeights.Normal, t.Secondary)) : null),
                Label("Execution Transcript:"),
                V.Self(Block(s.Log.Count == 0 ? "No execution log recorded yet." : string.Join("\n", s.Log), true, Theme.B(Color.FromArgb(51, 0, 0, 0)), 180), Cross.Stretch));
            col.Align = Cross.Stretch;
            if (!string.IsNullOrEmpty(s.Report)) { col.Children.Add(Label("Report:")); col.Children.Add(V.Self(Block(s.Report, false, t.P(0.04), 160), Cross.Stretch)); }
            if (!string.IsNullOrEmpty(s.Error)) { col.Children.Add(Label("Error:")); col.Children.Add(V.Self(Block(s.Error, true, t.Op(t.SysRed, 0.08), 100), Cross.Stretch)); }
            return new Border { Child = new ScrollViewer { Content = V.Box(col, V.P(14), null, 0), VerticalScrollBarVisibility = ScrollBarVisibility.Auto }, Background = t.P(0.025), BorderBrush = t.Op(t.Separator, 0.5), BorderThickness = new Thickness(1, 0, 0, 0) };
        }

        static UIElement Label(string text) { return V.T(text, 10, FontWeights.SemiBold, Theme.Current.Secondary); }

        static UIElement Block(string text, bool mono, Brush bg, double maxH)
        {
            var t = Theme.Current;
            var tb = new TextBox { Text = text ?? "", IsReadOnly = true, TextWrapping = TextWrapping.Wrap, BorderThickness = new Thickness(0), Background = Brushes.Transparent, Foreground = t.P(0.9), FontFamily = mono ? UIFonts.Mono : UIFonts.UI, FontSize = 10.5, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            if (!double.IsNaN(maxH)) tb.MaxHeight = maxH;
            return V.Box(tb, V.P(6), bg, 5);
        }
    }
}
