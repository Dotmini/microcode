// Port of SettingsView (Views/Workspace/WorkspaceSettingsAndWindowModifiers.swift): Codex-style sidebar (236pt), 20pt title,
// Cancel / Save Changes, 12 sections. Edits are staged and applied on Save Changes, discarded on Cancel / Esc.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Shell;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public static class SettingsWindow
    {
        public static void Show(AppState app) { Show(app, (int)Defaults.Num("settingsSelectedTab", 2)); }
        public static void Show(AppState app, int tab) { new SettingsSheet(app, SettingsSheet.VisibleTab(tab)).ShowDialog(); }
    }

    public partial class SettingsSheet : Window
    {
        static readonly object[,] Items = {
            {0, "General", "gearshape"}, {1, "Editor", "text.cursor"}, {2, "AI & Agent", "cpu"},
            {11, "Connect with Phone", "iphone.radiowaves.left.and.right"}, {12, "Team Collaboration", "person.2"},
            {9, "Cloud GPU", "memorychip"}, {10, "Skills", "square.stack.3d.up"}, {8, "MCP Servers", "server.rack"},
            {3, "Tools", "wrench.and.screwdriver"}, {5, "Extensions", "puzzlepiece.extension"}, {6, "Account & License", "person.badge.key"}, {4, "About", "info.circle"}
        };

        /// <summary>The MicroCode AI edition hides Editor, Cloud GPU and Extensions (README §0.4, AppEdition.isStandaloneAI).</summary>
        public static bool TabHidden(int tab) { return DotminiNet.StandaloneAI && (tab == 1 || tab == 9 || tab == 5); }
        public static int VisibleTab(int tab) { return TabHidden(tab) ? 2 : tab; }

        readonly AppState _app;
        int _tab;
        readonly Dictionary<string, object> _pending = new Dictionary<string, object>();
        readonly Border _sidebar = new Border(), _title = new Border(), _content = new Border();
        readonly ScrollViewer _scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        static Style _sliderStyle;

        public SettingsSheet(AppState app, int tab)
        {
            _app = app; _tab = VisibleTab(tab);
            var t = Theme.Current;
            var owner = Application.Current.MainWindow;
            if (owner != null && owner.IsVisible) Owner = owner; else owner = null;
            double ow = owner != null && owner.ActualWidth > 0 ? owner.ActualWidth : 1400, oh = owner != null && owner.ActualHeight > 0 ? owner.ActualHeight : 900;
            Width = Math.Max(Math.Min(880, ow - 24), Math.Min(1000, ow - 60));
            Height = Math.Max(Math.Min(600, oh - 24), Math.Min(700, oh - 60));
            MinWidth = Math.Min(880, ow - 24); MinHeight = Math.Min(600, oh - 24); MaxWidth = 1240; MaxHeight = 920;
            WindowStartupLocation = owner != null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen;
            ShowInTaskbar = false;
            ResizeMode = ResizeMode.CanResize;
            FontFamily = UIFonts.UI;
            UseLayoutRounding = true;
            Title = "Settings";
            Background = t.WindowBackground;
            WindowChrome.SetWindowChrome(this, new WindowChrome { CaptionHeight = 0, ResizeBorderThickness = new Thickness(5), GlassFrameThickness = new Thickness(0, 0, 0, 1), UseAeroCaptionButtons = false });
            SourceInitialized += delegate { Native.StyleWindow(this, t.IsDark); };

            var root = new Grid { Background = t.WindowBackground };
            root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(236) });
            root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1) });
            root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            _sidebar.Background = Theme.B(t.IsDark ? Theme.Rgb(14, 14, 18) : Theme.Rgb(236, 236, 240));
            TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);
            RenderOptions.SetClearTypeHint(this, ClearTypeHint.Enabled);
            root.Children.Add(_sidebar);
            var div = new Border { Background = t.Separator }; Grid.SetColumn(div, 1); root.Children.Add(div);
            var right = new Grid();
            right.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            right.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            right.Children.Add(_title);
            _scroll.Content = _content;
            Grid.SetRow(_scroll, 1); right.Children.Add(_scroll);
            Grid.SetColumn(right, 2); root.Children.Add(right);
            Content = root;
            // drag the sheet by its sidebar / title area
            MouseLeftButtonDown += (s, e) => { if (e.GetPosition(this).Y < 60 && e.ClickCount == 1) { try { DragMove(); } catch { } } };
            PreviewKeyDown += (s, e) => { if (e.Key == Key.Escape) { Close(); e.Handled = true; } };
            if (SkillStore.Skills.Count == 0)
                Task.Run(() => { SkillStore.Rescan(); Dispatcher.BeginInvoke(new Action(() => { if (IsLoaded && _tab == 10) Rerender(); })); });
            Action live = () => Dispatcher.BeginInvoke(new Action(() => { if (IsLoaded && (_tab == 6 || _tab == 2)) Rerender(); }));
            Action phoneLive = () => Dispatcher.BeginInvoke(new Action(() => { if (IsLoaded && _tab == 11) Rerender(); }));
            DotminiAuth.Changed += live; DotminiPlatformKey.Changed += live; DotminiCloud.Changed += live; Subscription.CopilotTokenChanged += live;
            PhoneCompanionService.Shared.Changed += phoneLive;
            Closed += delegate { DotminiAuth.Changed -= live; DotminiPlatformKey.Changed -= live; DotminiCloud.Changed -= live; Subscription.CopilotTokenChanged -= live; PhoneCompanionService.Shared.Changed -= phoneLive; };
            Render();
        }

        // ── staged values ──────────────────────────────────────────────
        T Get<T>(string key, T def)
        {
            object v;
            if (_pending.TryGetValue(key, out v)) return (T)v;
            object d = Defaults.Get(key);
            if (d == null) return def;
            try { return (T)Convert.ChangeType(d, typeof(T)); } catch { return def; }
        }
        void Set(string key, object value) { _pending[key] = value; }

        void Save()
        {
            foreach (var kv in _pending)
            {
                if (kv.Key.StartsWith("key:")) AIConfig.SetKeyFor(kv.Key.Substring(4), (string)kv.Value);
                else if (kv.Key.StartsWith("base:")) AIConfig.SetBaseUrlFor(kv.Key.Substring(5), (string)kv.Value);
                else if (kv.Key == "appTheme") { }
                else if (kv.Key == "editorFontSize") { }
                else Defaults.Set(kv.Key, kv.Value);
            }
            object theme, size;
            if (_pending.TryGetValue("editorFontSize", out size)) _app.SetFontSize(Convert.ToDouble(size));
            if (_pending.TryGetValue("sidebarVisible", out size)) _app.SetSidebarVisible((bool)size);
            Defaults.Flush();
            _app.Notify("agentBar");
            _app.Notify("font");
            if (_pending.TryGetValue("appTheme", out theme) && (string)theme != _app.ThemeRaw)
            {
                string raw = (string)theme;
                Close();
                _app.SetTheme(raw); // deferThemeUntilDismissed
                return;
            }
            Close();
        }

        // ── layout ─────────────────────────────────────────────────────
        void Render()
        {
            var t = Theme.Current;
            Defaults.Set("settingsSelectedTab", _tab);
            // Sidebar (Codex-style)
            var side = V.VLead(2); side.Align = Cross.Stretch;
            var back = V.Button(V.H(6, Sym.Icon("chevron.left", 12, t.Secondary, FontWeights.Medium), V.T("Back to app", 12, FontWeights.Medium, t.Secondary)), Close);
            side.Children.Add(V.Box(back, V.P(0, 6, 0, 16), null, 0));
            for (int i = 0; i < Items.GetLength(0); i++)
            {
                int tab = (int)Items[i, 0];
                if (TabHidden(tab)) continue;
                bool sel = tab == _tab;
                var icon = V.Size(new Grid { Children = { Sym.Icon((string)Items[i, 2], 13, sel ? t.Primary : t.Secondary, sel ? FontWeights.SemiBold : FontWeights.Normal) } }, 18, double.NaN);
                var row = V.Button(V.Box(V.H(10, icon, V.T((string)Items[i, 1], 13, sel ? FontWeights.SemiBold : FontWeights.Normal, sel ? t.Primary : t.Secondary), V.Sp()), V.P(10, 6.5), sel ? t.P(0.09) : Brushes.Transparent, 7), () => { _tab = tab; Render(); _scroll.ScrollToTop(); });
                if (!sel) row.OnState = b => ((Border)b.Child).Background = b.IsHover ? t.P(0.045) : Brushes.Transparent;
                side.Children.Add(row);
            }
            side.Children.Add(V.Sp());
            side.Children.Add(V.T(AppInfo.Copyright, 10, FontWeights.Normal, t.S(0.65)));
            _sidebar.Child = V.Box(side, V.P(14, 18), null, 0);

            // Title bar
            string title = "Settings";
            for (int i = 0; i < Items.GetLength(0); i++) if ((int)Items[i, 0] == _tab) title = (string)Items[i, 1];
            var cancel = V.Button(V.Box(V.T("Cancel", 11.5, FontWeights.Medium, t.Secondary), V.P(12, 6), t.P(0.05), 6, t.P(0.10), 1), Close);
            var save = V.Button(V.Box(V.T("Save Changes", 11.5, FontWeights.SemiBold, Brushes.White), V.P(14, 6), t.Accent, 6), Save);
            var closeX = V.Button(V.Size(V.Box(Sym.Icon("xmark", 11, t.Secondary, FontWeights.SemiBold), V.P(0), Brushes.Transparent, 6), 28, 28), Close);
            closeX.ToolTip = "Close (Esc)";
            closeX.OnState = b => ((Border)b.Child).Background = b.IsHover ? Theme.B(Theme.Rgb(196, 43, 28)) : Brushes.Transparent;
            var head = V.VLead(0, V.Self(V.Box(V.H(8, V.T(title, 20, FontWeights.Bold, t.Primary), V.Sp(), cancel, save, closeX), V.P(32, 18, 20, 14), null, 0), Cross.Stretch),
                V.Self(V.Line(t.Op(t.Separator, 0.5), true), Cross.Stretch));
            head.Align = Cross.Stretch;
            _title.Child = head;

            UIElement body;
            switch (_tab)
            {
                case 0: body = General(); break;
                case 1: body = EditorTab(); break;
                case 2: body = AITab(); break;
                case 11: body = PhoneTab(); break;
                case 12: body = TeamTab(); break;
                case 9: body = CloudGPUTab(); break;
                case 10: body = SkillsTab(); break;
                case 8: body = MCPTab(); break;
                case 3: body = ToolsTab(); break;
                case 5: body = ExtensionsTab(); break;
                case 6: body = AccountTab(); break;
                default: body = AboutTab(); break;
            }
            var wrap = V.VLead(18, V.Self(body, Cross.Stretch)); wrap.Align = Cross.Stretch;
            _content.Child = V.Box(wrap, V.P(32, 20, 32, 32), null, 0);
        }

        void Rerender()
        {
            if (!IsLoaded) return;
            double off = _scroll.VerticalOffset;
            var focused = Keyboard.FocusedElement as FrameworkElement;
            string tag = focused != null ? focused.Tag as string : null;
            int caret = focused is TextBox ? ((TextBox)focused).CaretIndex : -1;
            Render();
            _scroll.ScrollToVerticalOffset(off);
            if (tag != null && tag.StartsWith("field:"))
                Dispatcher.BeginInvoke(new Action(() =>
                {
                    if (!IsLoaded) return;
                    var el = FindTagged(_content, tag);
                    if (el == null) return;
                    el.Focus();
                    if (el is TextBox && caret >= 0) ((TextBox)el).CaretIndex = Math.Min(caret, ((TextBox)el).Text.Length);
                }), System.Windows.Threading.DispatcherPriority.Input);
        }

        static FrameworkElement FindTagged(DependencyObject root, string tag)
        {
            if (root == null) return null;
            var fe = root as FrameworkElement;
            if (fe != null && tag.Equals(fe.Tag as string)) return fe;
            int n = VisualTreeHelper.GetChildrenCount(root);
            for (int i = 0; i < n; i++) { var r = FindTagged(VisualTreeHelper.GetChild(root, i), tag); if (r != null) return r; }
            return null;
        }

        /// <summary>Runs async work off the UI thread and refreshes the sheet when it completes.</summary>
        void RunAsync(Func<Task> work)
        {
            Task.Run(work).ContinueWith(tk =>
            {
                var unused = tk.Exception;
                Dispatcher.BeginInvoke(new Action(() => { if (IsLoaded) Rerender(); }));
            });
        }

        Btn SmallBtn(string label, string icon, Action a)
        {
            var t = Theme.Current;
            var row = V.H(5);
            if (icon != null) row.Children.Add(Sym.Icon(icon, 10.5, t.Primary));
            row.Children.Add(V.T(label, 11.5, FontWeights.Medium, t.Primary));
            return V.Button(V.Box(row, V.P(9, 3.5), t.P(0.09), 5, t.P(0.12), 0.5), a);
        }

        Btn PrimaryBtn(string label, Action a)
        {
            var t = Theme.Current;
            var tb = V.T(label, 12, FontWeights.SemiBold, Brushes.White); tb.HorizontalAlignment = HorizontalAlignment.Center;
            return V.Button(V.Box(tb, V.P(14, 5), t.Accent, 6), a);
        }

        // ── macOS controls ─────────────────────────────────────────────
        UIElement SectionHeader(string title)
        {
            return V.Box(V.T(title.ToUpperInvariant(), 11, FontWeights.Bold, Theme.Current.Secondary), V.P(0, 8, 0, 0), null, 0);
        }

        UIElement Card(params UIElement[] kids)
        {
            var s = V.VLead(12, kids); s.Align = Cross.Stretch;
            return V.Self(V.Box(s, V.P(16), Theme.Current.ControlBackground, 12), Cross.Stretch);
        }

        UIElement Checkbox(string label, string key, bool def)
        {
            var t = Theme.Current;
            bool on = Get(key, def);
            var mark = Sym.Icon("checkmark", 9, Brushes.White, FontWeights.Bold);
            var box = new Border { Width = 14, Height = 14, CornerRadius = new CornerRadius(3.5), Child = mark, VerticalAlignment = VerticalAlignment.Center };
            Action paint = () =>
            {
                bool v = Get(key, def);
                box.Background = v ? t.Accent : t.P(0.08);
                box.BorderBrush = v ? t.Accent : t.P(0.32);
                box.BorderThickness = new Thickness(v ? 0 : 1);
                mark.Visibility = v ? Visibility.Visible : Visibility.Hidden;
            };
            paint();
            var b = V.Button(V.H(7, box, V.T(label, 13, FontWeights.Normal, t.Primary)), () =>
            {
                bool next = !Get(key, def);
                Set(key, next);
                paint();
                if (key == "wordWrap" || key == "showLineNumbers") { Defaults.Set(key, next); _app.Notify("font"); }
            });
            b.PressedOpacity = 0.85;
            return b;
        }

        UIElement PopUp(string current, IEnumerable<string> options, Action<string> pick, double width)
        {
            var t = Theme.Current;
            var b = V.Button(V.Box(V.H(6, V.Flex(V.T(current, 13, FontWeights.Normal, t.Primary)), Sym.Icon("chevron.up.chevron.down", 9, t.Secondary, FontWeights.SemiBold)), V.P(9, 3), t.P(0.12), 5, t.P(0.06), 0.5), null);
            if (!double.IsNaN(width)) b.Width = width;
            var opts = options.ToList();
            b.MenuItems = () => opts.Select(o => new MenuItemSpec { Title = o, Checked = o == current, Action = () => pick(o) }).ToList();
            return b;
        }

        UIElement Slider(double value, double min, double max, Action<double> changed)
        {
            if (_sliderStyle == null)
            {
                _sliderStyle = (Style)System.Windows.Markup.XamlReader.Parse(@"<Style TargetType='Slider' xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' xmlns:x='http://schemas.microsoft.com/winfx/2006/xaml'>
  <Setter Property='Template'><Setter.Value><ControlTemplate TargetType='Slider'>
    <Grid Height='20' Background='Transparent'>
      <Border Height='4' CornerRadius='2' Background='#33FFFFFF' VerticalAlignment='Center'/>
      <Track x:Name='PART_Track' VerticalAlignment='Center'>
        <Track.DecreaseRepeatButton><RepeatButton Command='Slider.DecreaseLarge' Focusable='False'><RepeatButton.Template><ControlTemplate TargetType='RepeatButton'><Border Height='4' CornerRadius='2' Background='#0A84FF'/></ControlTemplate></RepeatButton.Template></RepeatButton></Track.DecreaseRepeatButton>
        <Track.IncreaseRepeatButton><RepeatButton Command='Slider.IncreaseLarge' Focusable='False'><RepeatButton.Template><ControlTemplate TargetType='RepeatButton'><Border Background='Transparent'/></ControlTemplate></RepeatButton.Template></RepeatButton></Track.IncreaseRepeatButton>
        <Track.Thumb><Thumb><Thumb.Template><ControlTemplate TargetType='Thumb'><Ellipse Width='18' Height='18' Fill='White'><Ellipse.Effect><DropShadowEffect BlurRadius='4' ShadowDepth='1' Opacity='0.4'/></Ellipse.Effect></Ellipse></ControlTemplate></Thumb.Template></Thumb></Track.Thumb>
      </Track>
    </Grid></ControlTemplate></Setter.Value></Setter></Style>");
            }
            var s = new System.Windows.Controls.Slider { Minimum = min, Maximum = max, Value = value, IsSnapToTickEnabled = true, TickFrequency = 1, Style = _sliderStyle, VerticalAlignment = VerticalAlignment.Center };
            s.ValueChanged += (o, e) => changed(Math.Round(e.NewValue));
            return s;
        }

        UIElement Segmented(string[] labels, int selected, Action<int> pick)
        {
            var t = Theme.Current;
            var row = new UniformGrid { Rows = 1, Columns = labels.Length };
            for (int i = 0; i < labels.Length; i++)
            {
                int idx = i;
                bool on = i == selected;
                var label = V.T(labels[i], 12, on ? FontWeights.Medium : FontWeights.Normal, on ? t.Primary : t.Secondary);
                label.HorizontalAlignment = HorizontalAlignment.Center;
                row.Children.Add(V.Button(V.Box(label, V.P(6, 3), on ? t.P(0.20) : Brushes.Transparent, 5), () => pick(idx)));
            }
            return V.Self(V.Box(row, V.P(2), t.P(0.08), 7), Cross.Stretch);
        }

        UIElement Stepper(string label, int value, int min, int max, int step, Action<int> changed)
        {
            var t = Theme.Current;
            var minus = V.Button(V.Size(V.Box(V.T("−", 13, FontWeights.Medium, t.Primary), V.P(0), Brushes.Transparent, 0), 20, 20), () => changed(Math.Max(min, value - step)));
            var plus = V.Button(V.Size(V.Box(V.T("+", 13, FontWeights.Medium, t.Primary), V.P(0), Brushes.Transparent, 0), 20, 20), () => changed(Math.Min(max, value + step)));
            foreach (var b in new[] { minus, plus }) ((TextBlock)((Border)b.Child).Child).HorizontalAlignment = HorizontalAlignment.Center;
            return V.H(8, V.T(label, 13, FontWeights.Normal, t.Primary), V.Box(V.H(0, minus, V.Size(V.Line(t.P(0.15), false), 1, 14), plus), V.P(0), t.P(0.12), 5));
        }

        TextBox TextArea(string key, string def, double height)
        {
            var t = Theme.Current;
            var tb = new TextBox
            {
                Text = Get(key, def), AcceptsReturn = true, TextWrapping = TextWrapping.Wrap, FontFamily = UIFonts.Mono, FontSize = 11, Height = height,
                Foreground = t.Primary, Background = Brushes.Transparent, BorderThickness = new Thickness(0), CaretBrush = t.Primary, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
            };
            tb.TextChanged += delegate { Set(key, tb.Text); };
            return tb;
        }

        UIElement Framed(UIElement inner) { var t = Theme.Current; return V.Self(V.Box(inner, V.P(6), t.Op(t.TextBackground, 0.5), 6, t.P(0.1), 1), Cross.Stretch); }

        UIElement Field(string placeholder, string value, bool secure, Action<string> changed, double width) { return Field(placeholder, value, secure, changed, width, null); }

        UIElement Field(string placeholder, string value, bool secure, Action<string> changed, double width, Action onEnter)
        {
            var t = Theme.Current;
            FrameworkElement input;
            if (secure)
            {
                var pb = new PasswordBox { Password = value ?? "", Background = Brushes.Transparent, BorderThickness = new Thickness(0), Foreground = t.Primary, CaretBrush = t.Primary, FontSize = 11, VerticalContentAlignment = VerticalAlignment.Center, Tag = "field:" + placeholder };
                var ph = V.T(placeholder, 11, FontWeights.Normal, t.Secondary); ph.IsHitTestVisible = false;
                ph.Visibility = string.IsNullOrEmpty(value) ? Visibility.Visible : Visibility.Collapsed;
                pb.PasswordChanged += delegate { ph.Visibility = pb.Password.Length == 0 ? Visibility.Visible : Visibility.Collapsed; changed(pb.Password); };
                if (onEnter != null) pb.KeyDown += (s, e) => { if (e.Key == Key.Enter) { e.Handled = true; onEnter(); } };
                var g = new Grid(); g.Children.Add(ph); g.Children.Add(pb);
                input = g;
            }
            else
            {
                TextBox tb;
                var g = Styles.Field(placeholder, 11, t.Primary, t.Secondary, out tb);
                tb.FontFamily = UIFonts.Mono; tb.Text = value ?? "";
                tb.Tag = "field:" + placeholder;
                tb.TextChanged += delegate { changed(tb.Text); };
                if (onEnter != null) tb.KeyDown += (s, e) => { if (e.Key == Key.Enter) { e.Handled = true; onEnter(); } };
                input = g;
            }
            var box = V.Box(input, V.P(8, 5), t.Op(t.TextBackground, 0.8), 5, t.P(0.12), 1);
            if (!double.IsNaN(width)) box.Width = width;
            return box;
        }

        static readonly string[] FontNames = { "SF Pro", "SF Mono", "Menlo", "Fira Code", "Monaco", "Courier New", "Helvetica Neue" };

        // ── General ────────────────────────────────────────────────────
        UIElement General()
        {
            var t = Theme.Current;
            var root = V.VLead(20); root.Align = Cross.Stretch;
            int iters = Get("agentMaxIterations", 0);
            var iterRow = V.VLead(3, V.Self(V.H(8, V.T("Max Tool Loop Iterations:", 12, FontWeights.Medium, t.Primary), V.Sp(),
                Stepper(iters <= 0 ? "Unlimited (∞)" : iters + " steps", iters, 0, 200, 5, v => { Set("agentMaxIterations", v); Rerender(); })), Cross.Stretch));
            if (iters <= 0) iterRow.Children.Add(V.T("No limit — Agent will continue multi-turn thinking & tool loops until the task is complete.", 10.5, FontWeights.Normal, t.S(0.8)));
            iterRow.Align = Cross.Stretch;
            double af = Get("agentFontSize", 16.0);
            TextBlock afLabel = V.T("Agent Size: " + (int)af + " pt", 12, FontWeights.Medium, t.Primary); afLabel.Width = 120;
            root.Children.Add(Card(
                SectionHeader("AI Agent & Automation"),
                Checkbox("Autonomous Agent Mode (Multi-turn tool loop & file edits)", "agentMode", true),
                Checkbox("Auto-Approve Tool Execution (Files, Shell, Refactor)", "agentAutoApproveTools", false),
                Checkbox("Auto-Failover between BYOK API Keys on rate limit (isolated from Cloud / Sub / Enterprise)", "autoFailoverEnabled", false),
                iterRow,
                V.Self(V.H(8, V.T("Agent Font:", 12, FontWeights.Medium, t.Primary), V.Sp(), PopUp(Get("agentFontName", "SF Pro"), FontNames.Take(4), v => { Set("agentFontName", v); Rerender(); }, 120)), Cross.Stretch),
                V.Self(V.H(8, afLabel, V.Flex(Slider(af, 12, 26, v => { Set("agentFontSize", v); afLabel.Text = "Agent Size: " + (int)v + " pt"; }))), Cross.Stretch),
                V.VLead(4, V.T("Custom System Instructions / Rules:", 11, FontWeights.SemiBold, t.Secondary), Framed(TextArea("agentCustomInstructions", "", 70)))));
            root.Children.Add(V.Line(t.Separator, true));
            root.Children.Add(SectionHeader("Appearance"));
            root.Children.Add(Checkbox("Show sidebar on startup", "sidebarVisible", _app.SidebarVisible));
            root.Children.Add(Checkbox("Show console on startup", "showConsoleOnStartup", false));
            root.Children.Add(V.Line(t.Separator, true));
            root.Children.Add(SectionHeader("Theme"));
            root.Children.Add(ThemePicker());
            return root;
        }

        UIElement ThemePicker()
        {
            var t = Theme.Current;
            string sel = Get("appTheme", _app.ThemeRaw);
            var root = V.VLead(20); root.Align = Cross.Stretch;
            Action<string, string[]> section = (title, raws) =>
            {
                var grid = new WrapPanel();
                foreach (var raw in raws)
                {
                    var d = ThemeTable.Find(raw);
                    if (d.Raw != raw) continue;
                    bool on = raw == sel;
                    string r = raw;
                    var preview = new Border { Height = 70, Width = 148, CornerRadius = new CornerRadius(8), Background = Theme.B(Theme.WithAlpha(d.EditorBackground, Math.Max(0.35, d.EditorBackground.A / 255.0))), BorderBrush = on ? t.Accent : Brushes.Transparent, BorderThickness = new Thickness(on ? 3 : 0) };
                    if (raw == "transparent") preview.Background = new LinearGradientBrush(Theme.WithAlpha(Colors.Blue, 0.4), Theme.WithAlpha(Colors.DeepPink, 0.4), 45);
                    var bars = V.VLead(2, new Border { Width = 30, Height = 4, CornerRadius = new CornerRadius(1), Background = Theme.B(d.Keyword) }, new Border { Width = 50, Height = 4, CornerRadius = new CornerRadius(1), Background = Theme.B(d.EditorText) }, new Border { Width = 40, Height = 4, CornerRadius = new CornerRadius(1), Background = Theme.B(d.String) });
                    bars.Margin = new Thickness(8); bars.VerticalAlignment = VerticalAlignment.Top; bars.HorizontalAlignment = HorizontalAlignment.Left;
                    var pg = new Grid(); pg.Children.Add(bars);
                    if (on) { var chk = Sym.Icon("checkmark.circle.fill", 13, t.Accent); chk.HorizontalAlignment = HorizontalAlignment.Right; chk.VerticalAlignment = VerticalAlignment.Top; chk.Margin = new Thickness(0, 4, 4, 0); pg.Children.Add(chk); }
                    preview.Child = pg;
                    preview.BorderBrush = on ? t.Accent : t.P(0.14);
                    preview.BorderThickness = new Thickness(on ? 2.5 : 1);
                    var name = V.T(d.DisplayName, 11, on ? FontWeights.Bold : FontWeights.Medium, on ? t.Accent : t.Primary); name.Width = 148;
                    var card = V.Button(V.VLead(6, preview, name), () => { Set("appTheme", r); Rerender(); });
                    card.Margin = new Thickness(0, 0, 12, 12);
                    grid.Children.Add(card);
                }
                root.Children.Add(V.VLead(8, V.T(title.ToUpperInvariant(), 10, FontWeights.Bold, t.Secondary), V.Self(grid, Cross.Stretch)));
            };
            section("Festive Season 🎆", new[] { "happyNewYear2026", "happyNewYear2026Light", "christmas", "christmasLight" });
            section("Modern & Sleek", new[] { "dark", "vscode", "xcodeDark", "githubDark", "dracula", "navy", "doki", "monokaiPro", "oneDarkPro", "nord", "tokyoNight", "catppuccin" });
            section("Classic & Familiar", new[] { "light", "xcodeLight", "visualStudio", "githubLight", "lightBlue", "solarizedDark", "solarizedLight", "gruvboxDark" });
            section("Retro & Synthwave", new[] { "cyberPunk", "synthWave", "powershell" });
            section("Transparency & Special", new[] { "transparent", "crystalClear", "obsidianGlass", "extraClear", "wwdc", "wwdcLight", "keynote", "keynoteLight", "xnuDark" });
            bool sys = sel == "system";
            root.Children.Add(V.Box(V.H(10, V.T("System Default", 11, FontWeights.Bold, t.Secondary),
                V.Button(V.Box(V.H(6, Sym.Icon("desktopcomputer", 12, sys ? Brushes.White : t.Primary), V.T("Follow Windows Appearance", 13, FontWeights.Normal, sys ? Brushes.White : t.Primary)), V.P(12, 6), sys ? t.Accent : t.S(0.1), 6), () => { Set("appTheme", "system"); Rerender(); })), V.P(0, 10, 0, 0), null, 0));
            return root;
        }

        // ── Editor ─────────────────────────────────────────────────────
        UIElement FontCard(string header, string nameKey, string nameDef, string sizeKey, double sizeDef, double min, double max, string weightKey, string[] fonts)
        {
            var t = Theme.Current;
            double size = Get(sizeKey, sizeDef);
            var label = V.T("Size: " + (int)size, 13, FontWeights.Normal, t.Primary); label.Width = 60;
            var kids = new List<UIElement>
            {
                SectionHeader(header),
                V.H(8, V.T("Font Family", 13, FontWeights.Normal, t.Primary), PopUp(Get(nameKey, nameDef), fonts, v => { Set(nameKey, v); Rerender(); }, 220)),
                V.Self(V.H(8, label, V.Flex(Slider(size, min, max, v => { Set(sizeKey, v); label.Text = "Size: " + (int)v; }))), Cross.Stretch)
            };
            if (weightKey != null)
                kids.Add(V.Self(V.H(10, V.T("Font Weight", 13, FontWeights.Normal, t.Primary), V.Flex(Segmented(new[] { "Thin", "Light", "Regular", "Medium", "Semibold", "Bold" }, Get(weightKey, 2), i => { Set(weightKey, i); Rerender(); }))), Cross.Stretch));
            return Card(kids.ToArray());
        }

        UIElement EditorTab()
        {
            var t = Theme.Current;
            var root = V.VLead(24); root.Align = Cross.Stretch;
            root.Children.Add(FontCard("AI Agent & Chat Font", "agentFontName", "SF Pro", "agentFontSize", 16, 12, 26, null, new[] { "SF Pro", "SF Mono", "Menlo", "Fira Code", "Monaco", "Helvetica Neue" }));
            root.Children.Add(FontCard("Main Editor Font", "editorFontFamily", "SF Mono", "editorFontSize", _app.FontSize, 10, 24, null, FontNames));
            root.Children.Add(FontCard("Playground Font", "playgroundFontName", "SF Mono", "playgroundFontSize", 13, 10, 24, "playgroundFontWeight", FontNames.Take(5).ToArray()));
            root.Children.Add(FontCard("Cell Mode Font", "cellFontName", "SF Mono", "cellFontSize", 13, 10, 24, "cellFontWeight", FontNames.Take(5).ToArray()));
            root.Children.Add(Card(SectionHeader("Editing Preferences"), Checkbox("Show line numbers", "showLineNumbers", true),
                V.T("On by default. Large files in Performance mode hide line numbers automatically for stability.", 11, FontWeights.Normal, t.Secondary),
                Checkbox("Word wrap", "wordWrap", false)));
            root.Children.Add(V.T("Windows maps SF Pro → Segoe UI and SF Mono / Menlo / Monaco → Consolas (Apple fonts are licensed for Apple platforms only).", 10.5, FontWeights.Normal, t.S(0.75)));
            return root;
        }

        // ── AI & Agent ─────────────────────────────────────────────────
        string _fetchStatus = "";
        List<string> _fetched;

        UIElement AITab()
        {
            var t = Theme.Current;
            string mode = Get("ai_key_mode", AIConfig.Mode);
            var root = V.VLead(18); root.Align = Cross.Stretch;
            var modes = new WrapPanel { Orientation = Orientation.Horizontal };
            Action<string, string, string> modeBtn = (id, label, icon) =>
            {
                bool on = mode == id;
                var b = V.Button(V.Size(V.Box(V.Self(V.H(6, Sym.Icon(icon, 12, t.Primary), V.T(label, 11.5, on ? FontWeights.SemiBold : FontWeights.Normal, t.Primary)), Cross.Center), V.P(10, 0), on ? t.P(0.12) : t.P(0.03), 6, on ? t.P(0.25) : t.P(0.06), 1), double.NaN, 32), () => { Set("ai_key_mode", id); Rerender(); });
                b.Margin = new Thickness(0, 0, 8, 8);
                modes.Children.Add(b);
            };
            modeBtn("cloud", "Dotmini Cloud", "globe");
            modeBtn("subscription", "Web Subscription", "person.crop.circle");
            modeBtn("direct", "Direct API Key", "key");
            modeBtn("enterprise", "Enterprise", "building.2");
            modeBtn("local", "Local LLM", "desktopcomputer");
            root.Children.Add(V.VLead(10, V.H(8, Sym.Icon("slider.horizontal.3", 12, t.Primary, FontWeights.SemiBold), V.T("AI Mode & Provider", 13, FontWeights.SemiBold, t.Primary)), V.Self(modes, Cross.Stretch)));
            if (mode == "direct") root.Children.Add(DirectPanel());
            else if (mode == "local") root.Children.Add(LocalPanel());
            else if (mode == "cloud") root.Children.Add(CloudPanel());
            else if (mode == "subscription") root.Children.Add(SubscriptionPanel());
            else root.Children.Add(EnterprisePanel());
            return root;
        }

        UIElement LinkBtn(string label, string url) { var t = Theme.Current; return V.Button(V.Box(V.T(label, 12, FontWeights.Medium, t.Primary), V.P(12, 5), t.P(0.1), 6), () => OpenUrl(url)); }

        UIElement Panel(string title, string mono, string desc, UIElement extra)
        {
            var t = Theme.Current;
            var s = V.VLead(10, V.VLead(2, V.T(title, 13, FontWeights.SemiBold, t.Primary), V.Mono(mono, 10, FontWeights.Normal, t.Secondary)), V.Wrap(V.T(desc, 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left), extra);
            s.Align = Cross.Stretch;
            return V.Self(V.Box(s, V.P(16), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch);
        }

        UIElement DirectPanel()
        {
            var t = Theme.Current;
            string pid = Get("ai_provider", AIConfig.SelectedProvider);
            var info = AIConfig.Info(pid);
            string model = Get("ai_model_" + pid, AIConfig.ModelFor(pid));
            var models = new List<string>(_fetched != null ? _fetched : ModelCatalog.Ids(pid));
            if (model.Length > 0 && !models.Contains(model)) models.Insert(0, model);
            var s = V.VLead(12); s.Align = Cross.Stretch;
            s.Children.Add(V.H(8, Sym.Icon("key", 12, t.Primary, FontWeights.SemiBold), V.T("Bring Your Own Key (BYOK) & Custom Base URL", 13, FontWeights.SemiBold, t.Primary),
                V.Box(V.T("Isolated from Local/LAN LLM", 9.5, FontWeights.SemiBold, t.Secondary), V.P(6, 2), t.P(0.08), 4)));
            s.Children.Add(V.Wrap(V.T("Connect directly to official AI providers (OpenAI, Claude, Gemini, etc.) or any custom Base URL / remote Cloudflare Tunnel (*.trycloudflare.com/v1) without mixing with Local/LAN LLM.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            var lbl1 = V.T("Active Provider:", 12, FontWeights.Medium, t.Primary); lbl1.Width = 110;
            s.Children.Add(V.Self(V.H(8, lbl1, V.Flex(PopUp(info.Name, AIConfig.Catalog.Select(c => c.Name), n => { var p = AIConfig.Catalog.First(c => c.Name == n); Set("ai_provider", p.Id); _fetched = null; _fetchStatus = ""; Rerender(); }, double.NaN))), Cross.Stretch));
            var lbl2 = V.T("Model:", 12, FontWeights.Medium, t.Primary); lbl2.Width = 110;
            var fetch = V.Button(V.Box(V.H(4, Sym.Icon("bolt", 11, t.Primary), V.T(_fetchStatus == "…" ? "Fetching…" : "Fetch Models", 10.5, FontWeights.Medium, t.Primary)), V.P(8, 3), t.P(0.1), 5, t.P(0.12), 0.5), () => FetchModels(pid));
            fetch.ToolTip = "Query /v1/models from this provider's Base URL / Cloudflare Tunnel";
            s.Children.Add(V.Self(V.H(8, lbl2, V.Flex(PopUp(model.Length > 0 ? info.Name + " : " + model : "Custom model…", models.Select(m => info.Name + " : " + m).Concat(new[] { "Custom model…" }), sel =>
            {
                if (sel == "Custom model…") { var m = Prompt.Ask("Custom Model", "Model id:", model); if (!string.IsNullOrWhiteSpace(m)) Set("ai_model_" + pid, m.Trim()); }
                else Set("ai_model_" + pid, sel.Substring(info.Name.Length + 3));
                Rerender();
            }, double.NaN)), fetch), Cross.Stretch));
            if (_fetchStatus.Length > 1) s.Children.Add(V.T(_fetchStatus, 10.5, FontWeights.Medium, _fetchStatus.StartsWith("✓") ? t.SysGreen : t.SysOrange));
            var lbl3 = V.T("Base URL:", 12, FontWeights.Medium, t.Primary); lbl3.Width = 110;
            s.Children.Add(V.Self(V.H(8, lbl3, V.Flex(Field(info.Endpoint, Get("base:" + pid, AIConfig.BaseUrlFor(pid)), false, v => Set("base:" + pid, v), double.NaN))), Cross.Stretch));
            s.Children.Add(V.Line(t.Op(t.Separator, 0.6), true));
            s.Children.Add(V.T("Provider API Keys & Endpoints", 11, FontWeights.SemiBold, t.Secondary));
            var keys = V.VLead(6); keys.Align = Cross.Stretch;
            foreach (var p in AIConfig.Catalog) keys.Children.Add(KeyCard(p, p.Id == pid));
            s.Children.Add(keys);
            return V.Self(V.Box(s, V.P(16), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch);
        }

        UIElement KeyCard(ProviderInfo p, bool active)
        {
            var t = Theme.Current;
            var tile = new Border { Width = 28, Height = 28, CornerRadius = new CornerRadius(6), Background = t.P(0.06), BorderBrush = t.P(0.08), BorderThickness = new Thickness(0.5), Child = V.T(p.Name.Substring(0, 1), 13, FontWeights.Bold, t.Primary) };
            ((TextBlock)tile.Child).HorizontalAlignment = HorizontalAlignment.Center;
            var nameRow = V.H(5, V.T(p.Name, 12, FontWeights.SemiBold, t.Primary));
            if (active) nameRow.Children.Add(V.Box(V.T("ACTIVE", 8, FontWeights.Bold, t.Primary), V.P(4, 1.5), t.P(0.1), 3));
            if (AIConfig.HasCustomUrl(p.Id)) nameRow.Children.Add(V.Box(V.T("URL", 8, FontWeights.Bold, t.SysTeal), V.P(4, 1.5), t.Op(t.SysTeal, 0.14), 3));
            var left = V.H(8, tile, V.VLead(1, nameRow, V.Mono(AIConfig.BaseUrlFor(p.Id), 9.5, FontWeights.Normal, t.Secondary)));
            left.Width = 195;
            string existing = AIConfig.KeyFor(p.Id);
            var key = Field(p.Id == "custom" ? "API Key (optional for Cloudflare Tunnel)" : "Paste API key here", existing, true, v => Set("key:" + p.Id, v), double.NaN);
            var row = V.H(10, left, V.Flex(key));
            return V.Self(V.Box(row, V.P(10, 6), active ? t.P(0.05) : Brushes.Transparent, 6, active ? t.P(0.12) : t.P(0.05), 1), Cross.Stretch);
        }

        void FetchModels(string pid)
        {
            _fetchStatus = "Scanning…"; Rerender();
            string rawBase = Get("base:" + pid, AIConfig.BaseUrlFor(pid));
            string normBase = pid == "local" ? AIConfig.NormalizeLocalBaseUrl(rawBase) : rawBase.TrimEnd('/');
            string url = normBase + "/models";
            string key = _pending.ContainsKey("key:" + pid) ? (string)_pending["key:" + pid] : AIConfig.KeyFor(pid);
            bool anthropic = pid == "anthropic";
            Task.Run(async () =>
            {
                using (var http = new HttpClient { Timeout = TimeSpan.FromSeconds(15) })
                {
                    var ids = new List<string>();
                    string lastErr = null;
                    try
                    {
                        // the key always travels in a header, never in the URL
                        var req = new HttpRequestMessage(HttpMethod.Get, url);
                        if (anthropic) { foreach (var kv in ModelCatalog.AnthropicHeaders(key ?? "", AIConfig.HasCustomUrl(pid))) req.Headers.TryAddWithoutValidation(kv.Key, kv.Value); }
                        else if (pid == "gemini") req.Headers.TryAddWithoutValidation("x-goog-api-key", key ?? "");
                        else if (!string.IsNullOrEmpty(key)) req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
                        var resp = await http.SendAsync(req);
                        string body = await resp.Content.ReadAsStringAsync();
                        if (!resp.IsSuccessStatusCode) throw AIException.FromHttp((int)resp.StatusCode, body, null);
                        var o = new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.Deserialize<Dictionary<string, object>>(body);
                        var arr = (o != null && o.ContainsKey("data") ? o["data"] : o != null && o.ContainsKey("models") ? o["models"] : null) as System.Collections.ArrayList;
                        if (arr != null) foreach (Dictionary<string, object> m in arr) { object id; if (m.TryGetValue("id", out id) || m.TryGetValue("name", out id)) ids.Add(Convert.ToString(id).Replace("models/", "")); }
                    }
                    catch (Exception ex) { lastErr = AIException.Describe(ex, false); }

                    // Fallback for native Ollama /api/tags when /v1/models fails or returns empty
                    if (ids.Count == 0 && pid == "local" && normBase.EndsWith("/v1", StringComparison.OrdinalIgnoreCase))
                    {
                        try
                        {
                            string tagsUrl = normBase.Substring(0, normBase.Length - 3) + "/api/tags";
                            var resp = await http.GetAsync(tagsUrl);
                            if (resp.IsSuccessStatusCode)
                            {
                                string body = await resp.Content.ReadAsStringAsync();
                                var o = new JavaScriptSerializer { MaxJsonLength = int.MaxValue }.Deserialize<Dictionary<string, object>>(body);
                                var arr = o != null && o.ContainsKey("models") ? o["models"] as System.Collections.ArrayList : null;
                                if (arr != null) foreach (Dictionary<string, object> m in arr) { object id; if (m.TryGetValue("name", out id) || m.TryGetValue("model", out id)) ids.Add(Convert.ToString(id)); }
                            }
                        }
                        catch { }
                    }
                    if (ids.Count == 0 && !string.IsNullOrEmpty(lastErr)) throw new Exception(lastErr);
                    return ids;
                }
            }).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
            {
                if (tk.IsFaulted) { _fetchStatus = "Could not connect to " + normBase + ": " + tk.Exception.GetBaseException().Message; _fetched = null; }
                else
                {
                    _fetched = tk.Result.Distinct().OrderBy(x => x).ToList();
                    if (pid == "local" && _fetched.Count > 0)
                    {
                        string cur = Get("ai_model_local", AIConfig.ModelFor("local"));
                        if (string.IsNullOrWhiteSpace(cur) || !_fetched.Contains(cur)) Set("ai_model_local", _fetched[0]);
                        Set("base:local", normBase);
                    }
                    _fetchStatus = _fetched.Count > 0 ? ("✓ Connected — " + _fetched.Count + " model(s) ready") : "Connected, but no models are loaded yet (pull a model in Ollama or load one in LM Studio).";
                }
                Rerender();
            })));
        }

        UIElement LocalPanel()
        {
            var t = Theme.Current;
            string ep = Get("base:local", AIConfig.BaseUrlFor("local"));
            string model = Get("ai_model_local", AIConfig.ModelFor("local"));
            var s = V.VLead(12); s.Align = Cross.Stretch;
            s.Children.Add(V.H(8, Sym.Icon("desktopcomputer", 12, t.Primary, FontWeights.SemiBold), V.T("Local LLM (Ollama · LM Studio · llama.cpp · vLLM)", 13, FontWeights.SemiBold, t.Primary)));
            s.Children.Add(V.Wrap(V.T("Runs fully on this PC or your LAN (uses 127.0.0.1 to avoid Windows IPv6 localhost delays). Click Scan Models to auto-detect running models, then click Save Changes.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            var l1 = V.T("Endpoint:", 12, FontWeights.Medium, t.Primary); l1.Width = 110;
            s.Children.Add(V.Self(V.H(8, l1, V.Flex(Field("http://127.0.0.1:11434/v1", ep, false, v => Set("base:local", v), double.NaN)),
                V.Button(V.Box(V.T("Ollama", 11, FontWeights.Medium, t.Primary), V.P(8, 4), t.P(0.1), 5), () => { Set("base:local", "http://127.0.0.1:11434/v1"); FetchModels("local"); }),
                V.Button(V.Box(V.T("LM Studio", 11, FontWeights.Medium, t.Primary), V.P(8, 4), t.P(0.1), 5), () => { Set("base:local", "http://127.0.0.1:1234/v1"); FetchModels("local"); }),
                V.Button(V.Box(V.T("llama.cpp", 11, FontWeights.Medium, t.Primary), V.P(8, 4), t.P(0.1), 5), () => { Set("base:local", "http://127.0.0.1:8080/v1"); FetchModels("local"); })), Cross.Stretch));
            var l2 = V.T("Model ID:", 12, FontWeights.Medium, t.Primary); l2.Width = 110;
            var models = _fetched ?? new List<string> { model };
            if (!string.IsNullOrEmpty(model) && !models.Contains(model)) models.Insert(0, model);
            var scan = V.Button(V.Box(V.H(4, Sym.Icon("arrow.clockwise", 11, t.Primary), V.T("Scan Models", 10.5, FontWeights.Medium, t.Primary)), V.P(8, 4), t.P(0.1), 5), () => FetchModels("local"));
            s.Children.Add(V.Self(V.H(8, l2,
                V.Flex(Field("e.g. qwen2.5-coder:7b or llama3.1", model, false, v => Set("ai_model_local", v), double.NaN)),
                models.Count > 1 ? (UIElement)PopUp(model, models, v => { Set("ai_model_local", v); Rerender(); }, 180) : null,
                scan), Cross.Stretch));
            if (_fetchStatus.Length > 1) s.Children.Add(V.Wrap(V.T(_fetchStatus, 11, FontWeights.Medium, _fetchStatus.StartsWith("✓") ? t.SysGreen : t.SysOrange), TextAlignment.Left));
            return V.Self(V.Box(s, V.P(16), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch);
        }

        // ── Connect with Phone / Team / Cloud GPU ──────────────────────
        UIElement HeroCard(string icon, string title, string subtitle, UIElement body)
        {
            var t = Theme.Current;
            var head = V.H(12, V.Size(V.Box(Sym.Icon(icon, 18, t.Primary), V.P(0), t.P(0.08), 10), 40, 40), V.VLead(2, V.T(title, 15, FontWeights.SemiBold, t.Primary), V.Wrap(V.T(subtitle, 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left)));
            var s = V.VLead(14, V.Self(head, Cross.Stretch), body); s.Align = Cross.Stretch;
            return V.Self(V.Box(s, V.P(18), t.ControlBackground, 12, t.P(0.08), 1), Cross.Stretch);
        }

        UIElement Note(string text)
        {
            var t = Theme.Current;
            return V.Self(V.Box(V.H(8, V.Self(Sym.Icon("info.circle", 12, t.SysOrange), Cross.Start), V.Flex(V.Wrap(V.T(text, 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left))), V.P(12, 9), t.Op(t.SysOrange, 0.08), 8), Cross.Stretch);
        }

        string _phoneCopyNotice = "";
        bool _cloudProbing;
        List<string> _cloudProbeSteps;

        UIElement TogglePill(bool on, Action toggle)
        {
            var t = Theme.Current;
            var knob = new Border { Width = 14, Height = 14, CornerRadius = new CornerRadius(7), Background = Brushes.White, Margin = on ? new Thickness(19, 0, 0, 0) : new Thickness(3, 0, 0, 0), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Center };
            var track = new Border { Width = 36, Height = 20, CornerRadius = new CornerRadius(10), Background = on ? t.Accent : t.P(0.16), BorderBrush = on ? t.Accent : t.P(0.22), BorderThickness = new Thickness(1), Child = knob };
            return V.Button(track, toggle);
        }

        UIElement PhoneTab()
        {
            var t = Theme.Current;
            var pc = PhoneCompanionService.Shared;
            pc.RefreshNetworksAsync();
            string statusText = !pc.IsEnabled ? "OFF" : (pc.ConnectionMode == PhoneConnectionMode.Online ? "CLOUD RELAY" : ("ON :" + pc.ListeningPort));
            Color statusClr = !pc.IsEnabled ? Color.FromRgb(142, 142, 147) : Color.FromRgb(48, 209, 88);
            var statusBadge = V.Box(V.H(5, V.Dot(6, Theme.B(statusClr)), V.Mono(statusText, 10, FontWeights.SemiBold, pc.IsEnabled ? t.Primary : t.Secondary)), V.P(8, 3), t.P(0.08), 5);
            var masterToggle = TogglePill(pc.IsEnabled, () => { pc.SetEnabled(!pc.IsEnabled); Rerender(); });

            var header = V.Self(V.H(12,
                V.Size(V.Box(Sym.Icon("qrcode", 18, t.Primary), V.P(0), t.P(0.08), 10), 40, 40),
                V.Flex(V.VLead(2, V.T("Mobile Connect 2.0", 15, FontWeights.SemiBold, t.Primary),
                    V.Wrap(V.T("Remote Chat, File/Camera uploads, Live Preview, Git controls, Terminal, Voice Dictation, and Seamless Cloud Standby.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left))),
                statusBadge, masterToggle), Cross.Stretch);

            var root = V.VLead(14, Card(header));
            root.Align = Cross.Stretch;

            if (!pc.IsEnabled)
            {
                var enableRow = V.Self(V.H(10,
                    V.Flex(V.Wrap(V.T("Turn on Mobile Connect to control MicroCode from your phone over LAN, Tailscale, or Dotmini Cloud Relay (works even if your PC goes offline via Seamless Standby).", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left)),
                    PrimaryBtn("Enable Mobile Connect", () => { pc.SetEnabled(true); Rerender(); })), Cross.Stretch);
                root.Children.Add(Card(enableRow));
                return root;
            }

            // Pending approvals banner
            var pendingDevs = pc.ConnectedDevices.Where(d => d.ApprovalState == PhoneDeviceApprovalState.Pending).ToList();
            if (pendingDevs.Count > 0)
            {
                var pKids = new List<UIElement> {
                    V.H(8, Sym.Icon("exclamationmark.shield.fill", 13, t.SysOrange), V.T("Pending Device Approval (" + pendingDevs.Count + ")", 12.5, FontWeights.SemiBold, t.SysOrange))
                };
                foreach (var d in pendingDevs)
                {
                    var dev = d;
                    pKids.Add(V.Self(V.H(8,
                        V.Flex(V.VLead(1, V.T(dev.Name + " (" + dev.IpAddress + ")", 12, FontWeights.Medium, t.Primary), V.Mono("via " + dev.ConnectionVia, 10, FontWeights.Normal, t.Secondary))),
                        PrimaryBtn("Approve", () => { pc.ApproveDevice(dev.Id); Rerender(); }),
                        SmallBtn("Reject", null, () => { pc.RejectDevice(dev.Id); Rerender(); })), Cross.Stretch));
                }
                var pStack = V.VLead(8, pKids.ToArray()); pStack.Align = Cross.Stretch;
                root.Children.Add(V.Self(V.Box(pStack, V.P(14), t.Op(t.SysOrange, 0.10), 10, t.Op(t.SysOrange, 0.35), 1), Cross.Stretch));
            }

            // Connection Mode & Network Selector Card
            int modeIdx = pc.ConnectionMode == PhoneConnectionMode.LAN ? 0 : pc.ConnectionMode == PhoneConnectionMode.Tailscale ? 1 : 2;
            var modeSeg = Segmented(new[] { "Local Wi-Fi (LAN)", "Tailscale VPN", "Dotmini Cloud (Online)" }, modeIdx, idx =>
            {
                pc.SetConnectionMode(idx == 0 ? PhoneConnectionMode.LAN : idx == 1 ? PhoneConnectionMode.Tailscale : PhoneConnectionMode.Online);
                Rerender();
            });
            var connKids = new List<UIElement> { SectionHeader("Connection Mode"), modeSeg };

            if (pc.ConnectionMode == PhoneConnectionMode.LAN)
            {
                var adapterNames = pc.AllAdapters.Select(a => a.InterfaceName + " (" + a.IpAddress + ")").ToList();
                string curAdapter = "";
                foreach (var a in pc.AllAdapters) if (a.IpAddress == pc.LanIpAddress) { curAdapter = a.InterfaceName + " (" + a.IpAddress + ")"; break; }
                if (adapterNames.Count > 0)
                {
                    var pop = PopUp(curAdapter.Length > 0 ? curAdapter : adapterNames[0], adapterNames, picked =>
                    {
                        foreach (var a in pc.AllAdapters)
                            if (picked == a.InterfaceName + " (" + a.IpAddress + ")") { pc.SetSelectedLanIp(a.IpAddress); break; }
                        Rerender();
                    }, double.NaN);
                    connKids.Add(V.Self(V.H(8, V.T("Network Adapter:", 12, FontWeights.Medium, t.Secondary), V.Flex(pop), SmallBtn("Refresh", "arrow.clockwise", () => { pc.RefreshNetworksAsync(); })), Cross.Stretch));
                }
                else
                {
                    connKids.Add(V.Self(V.H(8, V.Flex(Note("No active IPv4 LAN adapter detected. Check your Wi-Fi / Ethernet connection.")), SmallBtn("Refresh", "arrow.clockwise", () => { pc.RefreshNetworksAsync(); })), Cross.Stretch));
                }
            }
            else if (pc.ConnectionMode == PhoneConnectionMode.Tailscale)
            {
                if (!string.IsNullOrEmpty(pc.TailscaleIp))
                    connKids.Add(V.Self(V.H(8, V.Dot(7, Theme.B(Color.FromRgb(48, 209, 88))), V.T("Tailscale Interface Ready:", 12, FontWeights.Medium, t.Primary), V.Mono(pc.TailscaleIp, 12, FontWeights.SemiBold, t.Accent), V.Sp(), SmallBtn("Refresh", "arrow.clockwise", () => { pc.RefreshNetworksAsync(); })), Cross.Stretch));
                else
                    connKids.Add(V.Self(V.H(8, V.Flex(Note("Tailscale IPv4 (100.64.0.0/10) not found on this PC. Ensure Tailscale is connected.")), SmallBtn("Refresh", "arrow.clockwise", () => { pc.RefreshNetworksAsync(); })), Cross.Stretch));
            }
            else
            {
                string ts = pc.TunnelStatus ?? "stopped";
                Color tClr = ts == "connected" ? Color.FromRgb(48, 209, 88) : ts == "starting" ? Color.FromRgb(255, 159, 10) : ts == "failed" ? Color.FromRgb(255, 69, 58) : Color.FromRgb(142, 142, 147);
                string tLabel = ts == "connected" ? "LIVE RELAY · Seamless Standby Armed" : ts == "starting" ? "Connecting to CloudAI Relay…" : ts == "failed" ? ("Relay Error: " + (pc.TunnelError ?? "Disconnected")) : "Relay Stopped";
                connKids.Add(V.Self(V.H(8,
                    V.Dot(7, Theme.B(tClr)),
                    V.Flex(V.T(tLabel, 12, FontWeights.Medium, ts == "failed" ? t.SysRed : t.Primary)),
                    SmallBtn("Sync Standby", "arrow.triangle.2.circlepath", () => { pc.TriggerShadowSync(true); _phoneCopyNotice = "Shadow state synced to Cloud Standby."; Rerender(); }),
                    SmallBtn("Reconnect", "arrow.clockwise", () => { pc.StartOnlineTunnel(); Rerender(); })), Cross.Stretch));
                if (!DotminiAuth.SignedIn)
                    connKids.Add(V.Self(V.H(8, V.Flex(Note("Sign in with your Dotmini ID for CloudAI Relay & Seamless Offline Standby continuity.")), SmallBtn("Sign In", null, () => { _tab = 6; Render(); _scroll.ScrollToTop(); })), Cross.Stretch));
            }
            root.Children.Add(Card(connKids.ToArray()));

            // QR Code + Pairing URL + 6-Digit PIN Card
            bool waitingOnlineRelay = pc.ConnectionMode == PhoneConnectionMode.Online && string.IsNullOrEmpty(pc.PublicTunnelUrl);
            string pairUrl = waitingOnlineRelay ? "" : (pc.ActivePairingUrl ?? "");
            string baseUrl = waitingOnlineRelay ? "" : (pc.ActiveBaseUrl ?? "");
            UIElement qrBox;
            if (waitingOnlineRelay)
            {
                string waitMsg = pc.TunnelStatus == "failed" ? "Relay offline.\nClick Reconnect or use LAN." : "Connecting to CloudAI Relay…";
                qrBox = V.Size(V.Box(V.Vs(6, Sym.Icon(pc.TunnelStatus == "failed" ? "wifi.slash" : "arrow.triangle.2.circlepath", 22, t.Secondary), V.Wrap(V.T(waitMsg, 10.5, FontWeights.Normal, t.Secondary), TextAlignment.Center)), V.P(12), t.P(0.05), 12), 192, 192);
            }
            else if (!string.IsNullOrEmpty(pairUrl))
            {
                var bmp = QrEncoder.RenderBitmap(pairUrl, 8);
                var img = new System.Windows.Controls.Image { Source = bmp, Width = 176, Height = 176, Stretch = Stretch.Uniform };
                RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.NearestNeighbor);
                qrBox = V.Box(img, V.P(8), Brushes.White, 12, t.P(0.12), 1);
            }
            else
            {
                qrBox = V.Size(V.Box(V.Vs(6, Sym.Icon("wifi.slash", 22, t.Secondary), V.T("Waiting for URL…", 11, FontWeights.Normal, t.Secondary)), V.P(12), t.P(0.05), 12), 192, 192);
            }

            var pinBox = V.Box(V.H(10,
                V.VLead(2, V.T("6-DIGIT FALLBACK PIN", 9.5, FontWeights.Bold, t.Secondary), V.Mono(pc.SixDigitPIN ?? "000000", 20, FontWeights.Bold, t.Primary)),
                V.Sp(),
                SmallBtn("Copy PIN", "doc.on.doc", () => { try { Clipboard.SetText(pc.SixDigitPIN ?? ""); _phoneCopyNotice = "PIN copied."; Rerender(); } catch { } })),
                V.P(12, 9), t.P(0.06), 8, t.P(0.10), 1);

            var urlActions = V.H(6,
                SmallBtn("Copy Link", "doc.on.doc", () => { try { if (pairUrl.Length > 0) { Clipboard.SetText(pairUrl); _phoneCopyNotice = "Pairing URL copied."; Rerender(); } } catch { } }),
                SmallBtn("Open Web UI", "safari", () => { if (pairUrl.Length > 0) OpenUrl(pairUrl); }),
                SmallBtn("New QR & PIN", "arrow.clockwise", () => { pc.RotateTokenAndUrl(); _phoneCopyNotice = "Rotated pairing token & PIN."; Rerender(); }));

            string urlDisplay = baseUrl.Length > 0
                ? baseUrl
                : (waitingOnlineRelay ? (pc.TunnelStatus == "failed" ? "(CloudAI Relay disconnected)" : "Connecting to CloudAI Relay…") : "(no network interface active)");
            var pairRight = V.VLead(8,
                V.T("PAIRING URL", 9.5, FontWeights.Bold, t.Secondary),
                V.Wrap(V.Mono(urlDisplay, 11.5, FontWeights.Medium, t.Accent), TextAlignment.Left),
                urlActions,
                pinBox,
                V.Wrap(V.T("Scan the QR code with your phone camera, or open the link and enter the 6-digit PIN.", 10.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));
            pairRight.Align = Cross.Stretch;
            if (!string.IsNullOrEmpty(_phoneCopyNotice))
                pairRight.Children.Add(V.T(_phoneCopyNotice, 10.5, FontWeights.Medium, t.SysGreen));

            root.Children.Add(Card(V.Self(V.H(16, V.Self(qrBox, Cross.Start), V.Flex(pairRight)), Cross.Stretch)));

            // Security & Power Card
            var secCard = Card(
                SectionHeader("Security & Power"),
                V.Self(V.H(10, V.Flex(V.VLead(1, V.T("Require PC Approval for New Devices", 12.5, FontWeights.Medium, t.Primary), V.T("Shows an Approve / Reject prompt here whenever a new phone pairs.", 10.5, FontWeights.Normal, t.Secondary))), TogglePill(pc.RequireApprovalForNewDevices, () => { pc.SetRequireApproval(!pc.RequireApprovalForNewDevices); Rerender(); })), Cross.Stretch),
                V.Self(V.Line(t.Op(t.Separator, 0.5), true), Cross.Stretch),
                V.Self(V.H(10, V.Flex(V.VLead(1, V.T("Keep PC Awake While Running", 12.5, FontWeights.Medium, t.Primary), V.T("Prevents Windows sleep (ES_SYSTEM_REQUIRED) so remote sessions stay reachable.", 10.5, FontWeights.Normal, t.Secondary))), TogglePill(pc.KeepAwake, () => { pc.SetKeepAwake(!pc.KeepAwake); Rerender(); })), Cross.Stretch));
            root.Children.Add(secCard);

            // Connected & Paired Devices Card
            var devKids = new List<UIElement> { SectionHeader("Connected Devices (" + pc.ConnectedDevices.Count + ")") };
            if (pc.ConnectedDevices.Count == 0)
            {
                devKids.Add(V.T("No phones connected yet. Scan the QR code above to pair your device.", 11.5, FontWeights.Normal, t.Secondary));
            }
            else
            {
                foreach (var d in pc.ConnectedDevices)
                {
                    var dev = d;
                    string stText = dev.ApprovalState == PhoneDeviceApprovalState.Approved ? "APPROVED" : dev.ApprovalState == PhoneDeviceApprovalState.Pending ? "PENDING" : "REJECTED";
                    Color stClr = dev.ApprovalState == PhoneDeviceApprovalState.Approved ? Color.FromRgb(48, 209, 88) : dev.ApprovalState == PhoneDeviceApprovalState.Pending ? Color.FromRgb(255, 159, 10) : Color.FromRgb(255, 69, 58);
                    var acts = V.H(6);
                    if (dev.ApprovalState != PhoneDeviceApprovalState.Approved)
                        acts.Children.Add(SmallBtn("Approve", null, () => { pc.ApproveDevice(dev.Id); Rerender(); }));
                    if (dev.ApprovalState != PhoneDeviceApprovalState.Rejected)
                        acts.Children.Add(SmallBtn("Revoke", null, () => { pc.RejectDevice(dev.Id); Rerender(); }));
                    devKids.Add(V.Self(V.Box(V.H(10,
                        V.Dot(7, Theme.B(stClr)),
                        V.Flex(V.VLead(1, V.T(dev.Name, 12, FontWeights.SemiBold, t.Primary), V.Mono(dev.IpAddress + " · " + dev.ConnectionVia + " · " + stText, 10, FontWeights.Normal, t.Secondary))),
                        acts), V.P(10, 8), t.P(0.05), 8), Cross.Stretch));
                }
            }
            root.Children.Add(Card(devKids.ToArray()));
            return root;
        }

        // Port of the Mac's Team Collaboration tab: the same CollaborationView, embedded (no nested scroll view)
        UIElement TeamTab() { return new CollabView(true); }

        UIElement CloudGPUTab() { return V.Self(new CloudGpuHubView(), Cross.Stretch); }

        // ── Skills ─────────────────────────────────────────────────────
        string _skillQuery = "";
        UIElement SkillsTab()
        {
            var t = Theme.Current;
            var all = SkillStore.Skills;
            int active = all.Count(s => Get("skill_enabled_" + s.Path.ToLowerInvariant(), true));
            var head = V.H(12, V.Size(V.Box(Sym.Icon("square.stack.3d.up", 18, t.Primary), V.P(0), t.P(0.08), 10), 40, 40),
                V.Flex(V.VLead(2, V.H(8, V.T("Agent Skills Engine", 15, FontWeights.SemiBold, t.Primary), V.Box(V.T(active + " / " + all.Count + " Active", 10, FontWeights.SemiBold, t.SysGreen), V.P(6, 2), t.Op(t.SysGreen, 0.12), 4)),
                    V.T("Live-loaded real instruction toolkits from Antigravity, Codex, Science & MCP on disk", 11.5, FontWeights.Normal, t.Secondary))));
            Func<string, string, Action, UIElement> btn = (icon, label, a) => V.Button(V.Box(V.H(5, Sym.Icon(icon, 11, t.Primary), V.T(label, 12, FontWeights.Medium, t.Primary)), V.P(10, 5), t.P(0.08), 6), a);
            var actions = V.H(8, btn("arrow.clockwise", "Rescan Disk", () => RunAsync(() => Task.Run(() => SkillStore.Rescan()))),
                btn("square.and.arrow.down", "Import Skill / .md...", () => { var d = new Microsoft.Win32.OpenFileDialog { Filter = "Skill (*.md)|*.md" }; if (d.ShowDialog() == true) { SkillStore.Import(d.FileName); Rerender(); } }),
                V.Sp(), btn("checkmark", "Enable All", () => { foreach (var s in all) Set("skill_enabled_" + s.Path.ToLowerInvariant(), true); Rerender(); }),
                btn("xmark", "Disable All", () => { foreach (var s in all) Set("skill_enabled_" + s.Path.ToLowerInvariant(), false); Rerender(); }));
            TextBox search;
            var sf = Styles.Field("Search skills…", 12, t.Primary, t.Secondary, out search);
            search.Tag = "field:skillsSearch";
            search.Text = _skillQuery;
            search.TextChanged += delegate
            {
                if (search.Text == _skillQuery) return;
                _skillQuery = search.Text;
                Rerender();
            };
            var list = V.VLead(6); list.Align = Cross.Stretch;
            var shown = all.Where(s => _skillQuery.Length == 0 || (s.Name + " " + s.Description).IndexOf(_skillQuery, StringComparison.OrdinalIgnoreCase) >= 0).ToList();
            if (shown.Count == 0)
                list.Children.Add(V.Box(V.Vs(6, Sym.Icon("magnifyingglass", 18, t.S(0.6)), V.T(all.Count == 0 ? "No skills found. Put SKILL.md folders in " + SkillStore.UserSkillsDir : "No skills match your search", 12, FontWeights.Normal, t.Secondary)), V.P(0, 24), null, 0));
            foreach (var sk in shown)
            {
                var skill = sk;
                string k = "skill_enabled_" + sk.Path.ToLowerInvariant();
                var check = Checkbox("", k, true);
                list.Children.Add(V.Self(V.Box(V.H(10, check, V.Flex(V.VLead(2, V.H(6, V.T(sk.Name, 12.5, FontWeights.SemiBold, t.Primary), V.Box(V.T(sk.Source, 9, FontWeights.SemiBold, t.Secondary), V.P(5, 1.5), t.P(0.08), 3)),
                    V.T(sk.Description, 11, FontWeights.Normal, t.Secondary))), V.Button(Sym.Icon("folder", 11, t.Secondary), () => Process.Start("explorer.exe", "/select,\"" + skill.Path + "\""))), V.P(12, 8), t.ControlBackground, 8, t.P(0.06), 1), Cross.Stretch));
            }
            var root = V.VLead(14, V.Self(head, Cross.Stretch), V.Self(actions, Cross.Stretch), V.Self(V.Box(V.H(6, Sym.Icon("magnifyingglass", 11, t.Secondary), V.Flex(sf)), V.P(10, 6), t.P(0.05), 7), Cross.Stretch), list);
            root.Align = Cross.Stretch;
            return root;
        }

        // ── MCP / Tools / Extensions / Account / About ─────────────────
        UIElement MCPTab()
        {
            var t = Theme.Current;
            bool running = LocalBridge.Running && LocalMcpServer.Enabled;
            var toolDefs = LocalMcpServer.ToolDefinitions();
            Func<string, string, UIElement> stat = (label, value) => V.VLead(2, V.T(label, 9, FontWeights.SemiBold, t.Secondary), V.Mono(value, 16, FontWeights.Bold, t.Primary));
            var tools = new WrapPanel();
            foreach (var td in toolDefs)
            {
                string n = Convert.ToString(td["name"]);
                var chip = V.Box(V.Mono(n, 10, FontWeights.Medium, t.P(0.85)), V.P(7, 3), t.P(0.06), 5);
                chip.Margin = new Thickness(0, 0, 6, 6);
                tools.Children.Add(chip);
            }
            var toggleBtn = V.Button(V.Box(V.T(running ? "Stop" : "Start", 11.5, FontWeights.SemiBold, running ? t.Primary : Brushes.White), V.P(12, 4), running ? t.P(0.12) : t.Accent, 6), () =>
            {
                LocalMcpServer.Enabled = !LocalMcpServer.Enabled;
                if (LocalMcpServer.Enabled) { LocalBridge.McpRpcHandler = LocalMcpServer.HandleJsonRpc; LocalBridge.Start(); }
                Rerender();
            });
            var copyBtn = SmallBtn("Copy Config", "doc.on.doc", () =>
            {
                // the bridge token changes every launch (also in %USERPROFILE%\.microcode\run\bridge-token)
                try { Clipboard.SetText("{\"mcpServers\":{\"microcode\":{\"url\":\"http://127.0.0.1:" + LocalBridge.Port + "/mcp\",\"headers\":{\"Authorization\":\"Bearer " + LocalBridge.BridgeToken + "\"}}}}"); } catch { }
            });
            var s = V.VLead(12,
                V.Self(V.H(8, Sym.Icon("server.rack", 13, t.Primary), V.T("MCP Protocol Server", 13, FontWeights.SemiBold, t.Primary),
                    V.Box(V.H(4, V.Dot(6, running ? t.SysGreen : t.SysGray), V.T(running ? "Listening :" + LocalBridge.Port + "/mcp" : "Stopped", 10, FontWeights.Medium, running ? t.SysGreen : t.Secondary)), V.P(6, 2), t.P(0.06), 4),
                    V.Sp(), copyBtn, toggleBtn), Cross.Stretch),
                V.Wrap(V.T("Streamable HTTP JSON-RPC 2.0 MCP server exposes MicroCode workspace, browser, API, database, and computer-use tools to Claude Desktop, Cursor, and external clients.", 11, FontWeights.Normal, t.Secondary), TextAlignment.Left),
                V.H(24, stat("Requests", LocalMcpServer.RequestCount.ToString()), stat("Endpoint", "127.0.0.1:" + LocalBridge.Port), stat("Tools", toolDefs.Count.ToString())),
                V.T("Available Tools", 10, FontWeights.SemiBold, t.Secondary), V.Self(tools, Cross.Stretch),
                V.T("Recent Activity", 10, FontWeights.SemiBold, t.Secondary), V.Mono(LocalMcpServer.LastActivity, 11, FontWeights.Normal, t.S(0.75)));
            s.Align = Cross.Stretch;
            var col = V.VLead(18, V.Self(V.Box(s, V.P(16), t.ControlBackground, 12, t.P(0.08), 1), Cross.Stretch), V.Self(ExternalMcpSection(), Cross.Stretch));
            col.Align = Cross.Stretch;
            return col;
        }

        /// <summary>AgentEcosystemConfigView.mcpServersSection: the external servers the agent can use, live.</summary>
        UIElement ExternalMcpSection()
        {
            var t = Theme.Current;
            var host = new Border();
            Action render = null;
            render = () =>
            {
                var col = V.VLead(10); col.Align = Cross.Stretch;
                col.Children.Add(V.VLead(3, V.T("Model Context Protocol (MCP) Servers", 13, FontWeights.SemiBold, t.Primary),
                    V.Wrap(V.T("Universal tools and resource bridges declared in `.cursor/mcp.json` or `.mcp.json` — plus ~/.microcode/mcp.json, Cursor, Windsurf, Codex, Antigravity and Claude configs. The agent calls them as mcp__<server>__<tool>.", 11, FontWeights.Normal, t.Secondary), TextAlignment.Left)));
                var conns = McpManager.Connections;
                if (conns.Count == 0)
                    col.Children.Add(V.Self(V.Box(V.Vs(8, Sym.Icon("network", 30, t.P(0.3)), V.T("No external MCP servers detected", 13, FontWeights.Medium, t.Primary),
                        V.Wrap(V.T("Declare tools in `.cursor/mcp.json` or `.mcp.json` to auto-bind external MCP tool servers into MicroCode.", 11, FontWeights.Normal, t.Secondary), TextAlignment.Center)), V.P(20, 30), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch));
                foreach (var c in conns)
                {
                    var conn = c;
                    var tools = McpManager.EffectiveTools(c);
                    Brush dot = c.Connected ? t.SysGreen : c.Starting ? t.SysOrange : !string.IsNullOrEmpty(c.Error) ? t.SysRed : tools.Count > 0 ? t.SysBlue : t.SysGray;
                    string state = c.Connected ? "Online" : c.Starting ? "Starting…" : !string.IsNullOrEmpty(c.Error) ? "Error" : tools.Count > 0 ? "Ready (hibernated)" : "Discovered";
                    Func<string, Action, UIElement> small = (label, a) => V.Button(V.Box(V.T(label, 10.5, FontWeights.Medium, t.Primary), V.P(9, 3), t.P(0.08), 5), a);
                    var buttons = V.H(6);
                    if (c.Connected) buttons.Children.Add(small("Stop", () => System.Threading.ThreadPool.QueueUserWorkItem(_ => conn.Stop())));
                    else buttons.Children.Add(small("Start", () => System.Threading.ThreadPool.QueueUserWorkItem(_ => conn.Start(30000))));
                    buttons.Children.Add(small("Restart", () => System.Threading.ThreadPool.QueueUserWorkItem(_ => { conn.Stop(); conn.Start(30000); })));
                    if (c.Spec.Source.StartsWith("MicroCode Global")) buttons.Children.Add(small("Remove", () => { McpManager.RemoveGlobalServer(conn.Name); McpManager.Sync(_app.WorkspaceFolder, false); }));
                    var card = V.VLead(7,
                        V.H(8, V.Dot(7, dot), V.T(c.Name, 12, FontWeights.SemiBold, t.Primary), V.Box(V.T(state, 9.5, FontWeights.Medium, t.Secondary), V.P(5, 1.5), t.P(0.07), 3), V.Sp(), V.Mono(c.Spec.Source, 10, FontWeights.Normal, t.Secondary)),
                        V.H(8, V.T(c.Spec.IsRemote ? "URL:" : "Command:", 10, FontWeights.Medium, t.Secondary), V.Shrink(V.Box(V.Mono(c.Spec.IsRemote ? c.Spec.Url : (c.Spec.Command + " " + string.Join(" ", c.Spec.Args)).Trim(), 10, FontWeights.Normal, t.Primary), V.P(6, 2), t.P(0.06), 4))));
                    card.Align = Cross.Stretch;
                    if (c.Spec.Env.Count > 0) card.Children.Add(V.T("Environment: " + string.Join(", ", c.Spec.Env.Keys), 10, FontWeights.Normal, t.Secondary));
                    if (tools.Count > 0) card.Children.Add(V.Wrap(V.T(tools.Count + " tools: " + string.Join(", ", tools.Take(14).Select(x => x.Name)) + (tools.Count > 14 ? " …" : ""), 10, FontWeights.Normal, t.Secondary), TextAlignment.Left));
                    if (!string.IsNullOrEmpty(c.Error) && !c.Connected) card.Children.Add(V.Wrap(V.T(c.Error, 10, FontWeights.Normal, t.SysRed), TextAlignment.Left));
                    card.Children.Add(V.H(8, V.T("Calls " + c.CallCount + " · errors " + c.ErrorCount + " · avg " + c.AvgLatencyMs + " ms", 10, FontWeights.Normal, t.S(0.7)), V.Sp(), buttons));
                    col.Children.Add(V.Self(V.Box(card, V.P(12), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch));
                }
                // Add server (mcp_orchestrator connect): name + URL, or a command line
                TextBox nameBox, targetBox;
                var nameField = V.Size(V.Box(Styles.Field("Server name (e.g. github)", 11, t.Primary, t.Secondary, out nameBox), V.P(8, 0), t.TextBackground, 6, t.P(0.12), 1), 180, 28);
                var targetField = V.Box(Styles.Field("https://…/mcp  or  npx -y @modelcontextprotocol/server-github", 11, t.Primary, t.Secondary, out targetBox), V.P(8, 0), t.TextBackground, 6, t.P(0.12), 1); targetField.Height = 28;
                var status = V.T("", 10.5, FontWeights.Normal, t.Secondary);
                var add = V.Button(V.Box(V.T("Add Server", 11.5, FontWeights.Medium, Brushes.White), V.P(12, 5), t.Accent, 6), () =>
                {
                    string n = nameBox.Text.Trim(), target = targetBox.Text.Trim();
                    if (n.Length == 0 || target.Length == 0) { status.Text = "Enter a name and a URL or command."; return; }
                    status.Text = "Connecting…";
                    bool remote = target.StartsWith("http://", StringComparison.OrdinalIgnoreCase) || target.StartsWith("https://", StringComparison.OrdinalIgnoreCase);
                    var parts = remote ? new List<string>() : target.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries).ToList();
                    System.Threading.ThreadPool.QueueUserWorkItem(_ =>
                    {
                        string r = McpManager.Connect(n, remote ? target : null, remote ? null : parts[0], remote ? null : parts.Skip(1).ToList(), null);
                        Dispatcher.BeginInvoke(new Action(() => { status.Text = r.Split('\n')[0]; render(); }));
                    });
                });
                col.Children.Add(V.Self(V.Box(V.VLead(8, V.T("Add an MCP server (saved to ~/.microcode/mcp.json)", 10.5, FontWeights.SemiBold, t.Secondary), V.H(8, nameField, V.Flex(targetField), add), status), V.P(12), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch));
                host.Child = col;
            };
            McpManager.EnsureSynced(_app.WorkspaceFolder);
            Action onChange = () => Dispatcher.BeginInvoke(new Action(() => render()), System.Windows.Threading.DispatcherPriority.Background);
            McpManager.Changed += onChange;
            host.Unloaded += delegate { McpManager.Changed -= onChange; };
            render();
            return host;
        }

        UIElement ToolsTab()
        {
            var root = V.VLead(12, SectionHeader("Code Execution"), Checkbox("Auto-run on save", "autoRunOnSave", false), Checkbox("Clear console before run", "clearConsoleBeforeRun", true),
                SectionHeader("Git"), Checkbox("Auto-fetch on open", "gitAutoFetch", true), Checkbox("Show commit message suggestions", "gitCommitSuggestions", true),
                SectionHeader("Refactoring"), Checkbox("Use AI for refactoring", "aiRefactoring", true));
            return root;
        }

        UIElement ExtensionsTab() { return V.Self(new ExtensionStudioView(), Cross.Stretch); }

        // ── Dotmini Cloud panel (AI & Agent → Dotmini Cloud) ───────────────────
        UIElement CloudPanel()
        {
            var t = Theme.Current;
            DotminiCloud.EnsureFresh();
            var s = V.VLead(14); s.Align = Cross.Stretch;
            var tile = V.Size(V.Box(Sym.Icon("globe", 12, t.Primary), V.P(0), t.P(0.08), 5), 22, 22);
            var refresh = SmallBtn(DotminiCloud.Refreshing ? "Refreshing…" : "Refresh Catalog", null, () => RunAsync(async () => { await DotminiCloud.Refresh(true); await DotminiAuth.RefreshEntitlement(); }));
            var testBtn = SmallBtn(_cloudProbing ? "Testing…" : "Test Connection", "bolt.horizontal.fill", () =>
            {
                if (_cloudProbing) return;
                _cloudProbing = true; Rerender();
                RunAsync(async () => { try { _cloudProbeSteps = await DotminiCloud.RunProbe(); } finally { _cloudProbing = false; } });
            });
            s.Children.Add(V.Self(V.H(8, tile, V.VLead(1, V.T("Dotmini Cloud Subscription", 13, FontWeights.SemiBold, t.Primary), V.Mono("microcode.dotmini.net/v1", 10, FontWeights.Normal, t.Secondary)), V.Sp(), V.T(DotminiCloud.Source, 10, FontWeights.Normal, t.Secondary), testBtn, refresh), Cross.Stretch));
            s.Children.Add(V.Self(V.Line(t.Op(t.Separator, 0.6), true), Cross.Stretch));
            string cur = Get("ai_model_omni", AIConfig.ModelFor("omni"));
            var cm = DotminiCloud.Find(cur);
            string label = DotminiCloud.Models.Count == 0 ? "Fetching live models from microcode.dotmini.net/v1…" : cm != null ? cm.Name + " (" + cm.Rate + ")" : AIConfig.FormatModelName(cur);
            var picker = V.Button(V.Box(V.H(6, V.Flex(V.T(label, 13, FontWeights.Normal, t.Primary)), Sym.Icon("chevron.up.chevron.down", 9, t.Secondary, FontWeights.SemiBold)), V.P(9, 3), t.P(0.12), 5, t.P(0.06), 0.5), null);
            picker.MenuItems = () => DotminiCloud.ByProvider().Select(g => MenuItemSpec.Sub(DotminiCloud.ProviderName(g.Key) + " (" + g.Value.Count + ")", null,
                g.Value.Select(m => { var id = m.Id; return new MenuItemSpec { Title = m.Name + " (" + m.Rate + ")", Checked = id == cur, Action = () => { Set("ai_model_omni", id); Rerender(); } }; }).ToList())).ToList();
            var lbl = V.T("Active Model:", 12, FontWeights.Medium, t.Secondary); lbl.Width = 110;
            s.Children.Add(V.Self(V.H(12, lbl, V.Flex(picker)), Cross.Stretch));
            var status = V.H(10);
            var sess = DotminiAuth.Session; var e = DotminiAuth.Entitlement;
            if (sess != null)
            {
                status.Children.Add(V.Dot(6, t.P(e.IsPaid || e.TotalAvailableTHB > 0 ? 0.85 : 0.45)));
                status.Children.Add(V.T(sess.Email + " · Plan: " + e.PlanUpper, 11.5, FontWeights.SemiBold, t.Primary));
                if (e.Loaded)
                {
                    var tb = V.T("(Available: " + e.FormattedAvailable + " · Plan: " + e.FormattedPlanPool + " + AI Top-Up: ฿" + e.TopupTHB.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture) + ")", 11, FontWeights.Normal, t.Secondary);
                    tb.TextTrimming = TextTrimming.CharacterEllipsis;
                    status.Children.Add(V.Shrink(tb));
                }
                status.Children.Add(V.Sp());
                status.Children.Add(SmallBtn("Top Up / Plans", null, () => { _tab = 6; Render(); _scroll.ScrollToTop(); }));
                status.Children.Add(SmallBtn("Web Console", null, () => OpenUrl(DotminiAuth.PortalUrl("/dashboard"))));
            }
            else if (DotminiPlatformKey.IsConfigured)
            {
                status.Children.Add(V.Dot(6, t.P(0.85)));
                status.Children.Add(V.T("Dotmini Cloud Platform Key Configured", 11.5, FontWeights.Medium, t.Secondary));
                status.Children.Add(V.Sp());
            }
            else
            {
                status.Children.Add(V.Dot(6, t.S(0.35)));
                var tb = V.T("Not signed in — sign in on microcode.dotmini.net (auto-syncs) or Account & License.", 11, FontWeights.Normal, t.Secondary);
                tb.TextTrimming = TextTrimming.CharacterEllipsis;
                status.Children.Add(V.Shrink(tb));
                status.Children.Add(V.Sp());
                status.Children.Add(SmallBtn("Sign In", null, () => { _tab = 6; Render(); _scroll.ScrollToTop(); }));
            }
            s.Children.Add(V.Self(V.Box(status, V.P(0, 2, 0, 0), null, 0), Cross.Stretch));
            string cloudErr = !string.IsNullOrEmpty(DotminiCloud.LastError) ? DotminiCloud.LastError : DotminiAuth.LastError;
            if (!string.IsNullOrEmpty(cloudErr))
                s.Children.Add(V.Wrap(V.Mono("Diagnostics: " + cloudErr, 10.5, FontWeights.Normal, t.SysRed), TextAlignment.Left));
            if (_cloudProbeSteps != null && _cloudProbeSteps.Count > 0)
            {
                var pList = V.VLead(3); pList.Align = Cross.Stretch;
                foreach (var line in _cloudProbeSteps)
                {
                    bool pass = line.StartsWith("PASS");
                    bool warn = line.StartsWith("WARN");
                    pList.Children.Add(V.Wrap(V.Mono(line, 10.5, FontWeights.Normal, pass ? t.SysGreen : warn ? t.SysOrange : t.SysRed), TextAlignment.Left));
                }
                s.Children.Add(V.Self(V.Box(pList, V.P(10, 8), t.P(0.05), 6, t.P(0.10), 1), Cross.Stretch));
            }
            return V.Self(V.Box(s, V.P(16), t.ControlBackground, 8, t.P(0.08), 1), Cross.Stretch);
        }

        // ── Account & License (MicroCodeLicenseSettingsView) ───────────────────
        string _email, _password = "", _displayName = "", _status = "", _checkout = "", _platformInput = "", _connectCode = "", _customTopup = "";
        bool _creating, _working, _checkingOut, _checkoutOk, _accountRefreshed;

        UIElement AccountTab()
        {
            if (_email == null) _email = Defaults.Str("dotminiUserEmail", "");
            LocalBridge.Start();
            if (!_accountRefreshed)
            {
                _accountRefreshed = true;
                RunAsync(async () =>
                {
                    await DotminiAuth.AccessToken(false);
                    await DotminiAuth.RefreshEntitlement();
                    if (DotminiPlatformKey.IsConfigured) await DotminiPlatformKey.Validate();
                });
            }
            var root = V.VLead(16); root.Align = Cross.Stretch;
            root.Children.Add(ServiceHeader());
            root.Children.Add(DotminiAuth.SignedIn ? AccountCard() : SignInCard());
            root.Children.Add(EntitlementCard());
            root.Children.Add(PlatformKeyCard());
            var t = Theme.Current;
            root.Children.Add(Card(V.Self(V.H(8, V.T("License Key:", 12, FontWeights.Medium, t.Primary), V.Flex(Field("XXXX-XXXX-XXXX-XXXX", AIConfig.KeyFor("license"), true, v => Set("key:license", v), double.NaN))), Cross.Stretch),
                V.T("Optional MicroCode license (sent as X-Dotmini-License with Dotmini Cloud requests). Saved with Save Changes.", 10.5, FontWeights.Normal, t.S(0.8))));
            return root;
        }

        UIElement ServiceHeader()
        {
            var t = Theme.Current;
            bool signed = DotminiAuth.SignedIn;
            var e = DotminiAuth.Entitlement;
            string planLabel = signed ? (string.IsNullOrWhiteSpace(e.Plan) ? "FREE PLAN" : e.Plan.Trim().ToUpperInvariant() + " PLAN") : "NOT SIGNED IN";
            var chip = V.Box(V.H(5, V.Dot(5.5, signed ? Theme.B(Color.FromArgb(217, 48, 209, 88)) : t.S(0.45)), V.Mono(planLabel, 10, FontWeights.SemiBold, t.Secondary)), V.P(7, 2), t.P(0.05), 4);
            var titleRow = V.H(8, V.T("Dotmini ID & Cloud Billing", 13.5, FontWeights.SemiBold, t.Primary), chip);
            if ((e.Role ?? "").ToLowerInvariant() == "admin") titleRow.Children.Add(V.Box(V.Mono("ADMIN", 9.5, FontWeights.SemiBold, t.SysOrange), V.P(6, 2), t.Op(t.SysOrange, 0.12), 4));
            var desc = V.Wrap(V.T("Sign in with Google or your Dotmini ID to sync Cloud AI credits, monthly subscriptions, and devices across MicroCode.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left);
            var tile = V.Size(V.Box(Sym.Icon("globe", 18, t.Primary), V.P(0), t.P(0.06), 8), 38, 38);
            var row = V.H(14, V.Self(tile, Cross.Start), V.Flex(V.VLead(3, titleRow, desc)));
            if (signed) row.Children.Add(V.Self(SmallBtn("Manage Billing", "arrow.up.right.square", () => OpenUrl(DotminiAuth.PortalUrl("/dashboard"))), Cross.Start));
            return Card(V.Self(row, Cross.Stretch));
        }

        UIElement StatusText(string text, bool ok)
        {
            var t = Theme.Current;
            string l = (text ?? "").ToLowerInvariant();
            bool bad = !ok && (l.Contains("fail") || l.Contains("invalid") || l.Contains("could not") || l.Contains("rejected") || l.Contains("ไม่") || l.Contains("error"));
            return V.Wrap(V.T(text, 11, FontWeights.Medium, ok ? t.SysGreen : bad ? t.SysRed : t.Secondary), TextAlignment.Left);
        }

        UIElement AccountCard()
        {
            var t = Theme.Current;
            var s = DotminiAuth.Session;
            string email = s.Email ?? "";
            var letter = V.T((email.Length > 0 ? email.Substring(0, 1) : "U").ToUpperInvariant(), 14, FontWeights.SemiBold, t.Primary);
            letter.HorizontalAlignment = HorizontalAlignment.Center;
            var avatar = new Border { Width = 36, Height = 36, CornerRadius = new CornerRadius(18), Background = t.P(0.08), Child = letter };
            var info = V.VLead(2, V.T(email.Length > 0 ? email : "Signed in with Dotmini ID", 13, FontWeights.SemiBold, t.Primary),
                V.H(6, Sym.Icon("checkmark.circle.fill", 10.5, t.SysGreen), V.T("Authenticated session active (Windows DPAPI)", 11, FontWeights.Normal, t.Secondary)));
            var sync = SmallBtn(_working ? "Syncing…" : "Sync", "arrow.clockwise", () =>
            {
                if (_working) return;
                _working = true; Rerender();
                RunAsync(async () => { try { await DotminiAuth.AccessToken(true); await DotminiAuth.RefreshEntitlement(); } finally { _working = false; } });
            });
            var outTb = V.T("Sign Out", 11.5, FontWeights.Medium, t.Op(t.SysRed, 0.9));
            var signOut = V.Button(V.Box(outTb, V.P(9, 3.5), t.P(0.09), 5, t.P(0.12), 0.5), () => { DotminiAuth.SignOut(); _status = "Signed out from this PC."; Rerender(); });
            var kids = new List<UIElement> { V.Self(V.H(12, avatar, V.Flex(info), sync, signOut), Cross.Stretch) };
            if (AIConfig.Mode != "cloud")
                kids.Add(V.Self(V.H(8, Sym.Icon("globe", 11, t.Accent), V.T("AI Agent is using " + AIConfig.BadgeTitle + ". Switch it to your Dotmini Cloud credits?", 11.5, FontWeights.Normal, t.Secondary), V.Sp(),
                    SmallBtn("Use Dotmini Cloud AI now", null, () => { AIConfig.Mode = "cloud"; _pending.Remove("ai_key_mode"); Defaults.Flush(); _app.Notify("agentBar"); _status = "สลับ AI Agent ไปใช้ Dotmini Cloud แล้ว (โมเดล " + AIConfig.ModelDisplayName + ")"; Rerender(); })), Cross.Stretch));
            if (_status.StartsWith("Opened ") || _status.StartsWith("Could not start")) _status = "";
            if (_status.Length > 0) kids.Add(StatusText(_status, _status.StartsWith("สลับ") || _status.StartsWith("Signed in")));
            return Card(kids.ToArray());
        }

        UIElement SignInCard()
        {
            var t = Theme.Current;
            var kids = new List<UIElement>();
            if (DotminiAuth.ReauthReason.Length > 0)
                kids.Add(V.Self(V.Box(V.H(8, Sym.Icon("exclamationmark.triangle.fill", 12, t.SysOrange), V.Wrap(V.T(DotminiAuth.ReauthReason, 11.5, FontWeights.Medium, t.Primary), TextAlignment.Left)), V.P(10), t.Op(t.SysOrange, 0.12), 8, t.Op(t.SysOrange, 0.28), 1), Cross.Stretch));
            var g = new TextBlock { Text = "G", FontSize = 12, FontWeight = FontWeights.Black, Foreground = new LinearGradientBrush(new GradientStopCollection { new GradientStop(Color.FromRgb(66, 133, 245), 0), new GradientStop(Color.FromRgb(52, 168, 83), 0.4), new GradientStop(Color.FromRgb(250, 188, 5), 0.7), new GradientStop(Color.FromRgb(235, 66, 54), 1) }, 45), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            var mark = new Border { Width = 19, Height = 19, CornerRadius = new CornerRadius(9.5), Background = Brushes.White, Child = g };
            var gRow = V.H(8, mark, V.T("Continue with Google", 12.5, FontWeights.SemiBold, t.Primary)); gRow.HorizontalAlignment = HorizontalAlignment.Center;
            var google = V.Button(V.Size(V.Box(gRow, V.P(0), t.P(0.08), 7, t.P(0.16), 1), double.NaN, 36), () =>
            {
                bool ok = DotminiAuth.StartBrowserSignIn("google");
                _status = ok ? "Opened Google sign-in in your browser. Finish there — MicroCode connects automatically."
                             : "Could not start the local sign-in bridge on 127.0.0.1:" + LocalBridge.Port + " (" + LocalBridge.Error + "). Sign in with email below instead.";
                Rerender();
            });
            kids.Add(V.Self(google, Cross.Stretch));
            kids.Add(V.Self(V.H(10, V.Flex(V.Line(t.P(0.08), true)), V.T(_creating ? "or create a Dotmini ID with email" : "or sign in with email", 10.5, FontWeights.Medium, t.Secondary), V.Flex(V.Line(t.P(0.08), true))), Cross.Stretch));
            if (_creating) kids.Add(V.Self(Field("Display Name (optional)", _displayName, false, v => _displayName = v, double.NaN), Cross.Stretch));
            Action submit = SubmitAuth;
            var emailF = Field("Email address", _email, false, v => _email = v, double.NaN, submit);
            var passF = Field("Password", _password, true, v => _password = v, double.NaN, submit);
            var go = PrimaryBtn(_working ? (_creating ? "Creating…" : "Signing in…") : (_creating ? "Create Account" : "Sign In"), submit);
            kids.Add(V.Self(V.H(8, V.Flex(emailF), V.Flex(passF), go), Cross.Stretch));
            var toggle = V.Button(V.T(_creating ? "Already have an account? Sign in" : "Create a new account", 11.5, FontWeights.Medium, t.Accent), () => { _creating = !_creating; _status = ""; Rerender(); });
            var links = V.H(8, toggle, V.Sp());
            if (!_creating) links.Children.Add(V.Button(V.T("Forgot password?", 11.5, FontWeights.Medium, t.Accent), () =>
            {
                string em = (_email ?? "").Trim();
                if (em.Length == 0) { _status = "กรอกอีเมลก่อน แล้วกด Forgot password?"; Rerender(); return; }
                _working = true; Rerender();
                Task.Run(() => DotminiAuth.SendPasswordReset(em)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
                {
                    _working = false;
                    _status = tk.IsFaulted ? tk.Exception.GetBaseException().Message : "หากอีเมลนี้มีบัญชี ระบบได้ส่งลิงก์รีเซ็ตรหัสผ่านไปแล้ว";
                    Rerender();
                })));
            }));
            kids.Add(V.Self(links, Cross.Stretch));
            if (_status.Length > 0) kids.Add(StatusText(_status, false));
            return Card(kids.ToArray());
        }

        void SubmitAuth()
        {
            string em = (_email ?? "").Trim(), pw = _password ?? "", dn = _displayName ?? "";
            if (_working || em.Length == 0 || pw.Length == 0) { if (!_working) { _status = "กรอกอีเมลและรหัสผ่านก่อน"; Rerender(); } return; }
            bool creating = _creating;
            _working = true; _status = ""; Rerender();
            Task.Run(async () =>
            {
                if (creating)
                {
                    var s = await DotminiAuth.SignUp(em, pw, dn);
                    return s == null ? "ส่งอีเมลยืนยันไปที่ " + em + " แล้ว กรุณากดลิงก์ในอีเมล จากนั้นกลับมากด Sign In" : "Signed in securely.";
                }
                await DotminiAuth.SignIn(em, pw);
                return "Signed in securely.";
            }).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
            {
                _working = false;
                _status = tk.IsFaulted ? tk.Exception.GetBaseException().Message : tk.Result;
                if (!tk.IsFaulted) { _password = ""; if (DotminiAuth.SignedIn) _creating = false; _app.Notify("agentBar"); }
                Rerender();
            })));
        }

        UIElement EntitlementCard()
        {
            var t = Theme.Current;
            var e = DotminiAuth.Entitlement;
            bool signed = DotminiAuth.SignedIn;
            string active = (e.Plan ?? "").ToLowerInvariant();
            var verify = SmallBtn(_checkingOut ? "Verifying…" : "Verify Payment", "checkmark.seal", () =>
            {
                if (!signed || _checkingOut) return;
                _checkingOut = true; Rerender();
                Task.Run(() => DotminiAuth.VerifyLatestPayment()).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
                {
                    _checkingOut = false;
                    if (tk.IsFaulted) { _checkout = tk.Exception.GetBaseException().Message; _checkoutOk = false; }
                    else { _checkout = tk.Result.Value; _checkoutOk = tk.Result.Key; }
                    Rerender();
                })));
            });
            if (!signed) verify.Opacity = 0.45;
            var kids = new List<UIElement>
            {
                V.Self(V.H(8, V.Flex(V.VLead(2, V.T("Cloud AI Credit & Monthly Plans", 13, FontWeights.SemiBold, t.Primary),
                    V.Wrap(V.T("Token-metered billing across Claude, GPT, Gemini, DeepSeek, and Omni AI. Top-up wallet credits never expire.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left))), V.Self(verify, Cross.Start)), Cross.Stretch)
            };
            if (e.Loaded)
            {
                Func<string, string, UIElement> metric = (label, value) => V.VLead(2, V.T(label, 10, FontWeights.Medium, t.Secondary), V.T(value, 14, FontWeights.SemiBold, t.Primary));
                var grid = new UniformGrid { Rows = 1, Columns = 4 };
                grid.Children.Add(metric("Available Credit", e.FormattedAvailable));
                grid.Children.Add(metric("Monthly Plan Pool", e.FormattedPlanPool));
                grid.Children.Add(metric("Top-Up Wallet", "฿" + e.TopupTHB.ToString("0.00", System.Globalization.CultureInfo.InvariantCulture)));
                grid.Children.Add(metric("Metered Tokens", e.TotalTokens.ToString("N0")));
                var strip = V.VLead(10, V.Self(grid, Cross.Stretch)); strip.Align = Cross.Stretch;
                if (e.CreditLimitTHB > 0)
                {
                    double ratio = Math.Max(0, Math.Min(1, e.CreditRemainingTHB / e.CreditLimitTHB));
                    var fill = new Border { CornerRadius = new CornerRadius(2.5), Background = ratio > 0.2 ? t.Accent : (Brush)t.SysOrange, HorizontalAlignment = HorizontalAlignment.Left };
                    var bar = new Grid { Height = 5 };
                    bar.Children.Add(new Border { CornerRadius = new CornerRadius(2.5), Background = t.P(0.08) });
                    bar.Children.Add(fill);
                    bar.SizeChanged += delegate { fill.Width = Math.Max(4, bar.ActualWidth * ratio); };
                    strip.Children.Add(V.Self(bar, Cross.Stretch));
                    strip.Children.Add(V.Wrap(V.T(string.Format(System.Globalization.CultureInfo.InvariantCulture, "฿{0:0.00} used of ฿{1:0} monthly plan pool · Automatically draws from Top-Up Wallet when monthly pool reaches ฿0.00.", e.CreditUsedTHB, e.CreditLimitTHB), 10.5, FontWeights.Normal, t.Secondary), TextAlignment.Left));
                }
                kids.Add(V.Self(V.Box(strip, V.P(12), t.P(0.03), 8, t.P(0.06), 1), Cross.Stretch));
            }
            kids.Add(V.Self(V.H(8, V.T("Monthly Subscriptions", 11.5, FontWeights.SemiBold, t.Primary), V.Sp(), V.T("PromptPay QR / Credit Card via Beam Checkout", 10.5, FontWeights.Normal, t.Secondary)), Cross.Stretch));
            var tiles = new UniformGrid { Columns = 2 };
            Action<string, string, string, string, bool> tileFn = (title, price, quota, key, current) =>
            {
                var head = V.H(4, V.T(title, 12, FontWeights.SemiBold, t.Primary), V.Sp());
                if (current) head.Children.Add(V.Box(V.Mono("ACTIVE", 8.5, FontWeights.Bold, t.SysGreen), V.P(5, 2), t.Op(t.SysGreen, 0.18), 8));
                var col = V.VLead(6, V.Self(head, Cross.Stretch), V.H(2, V.T(price, 15, FontWeights.Bold, t.Primary), V.T("/mo", 11, FontWeights.Normal, t.Secondary)),
                    V.T(quota, 10.5, FontWeights.Normal, t.Secondary), current ? (UIElement)V.T("Current Plan", 11, FontWeights.Medium, t.SysGreen) : SmallBtn("Subscribe", null, () => StartCheckout(key, null, title)));
                col.Align = Cross.Stretch;
                var card = V.Box(col, V.P(10), current ? t.Op(t.SysGreen, 0.06) : t.P(0.03), 8, current ? t.Op(t.SysGreen, 0.35) : t.P(0.08), 1);
                card.Margin = new Thickness(0, 0, 10, 10);
                tiles.Children.Add(card);
            };
            tileFn("Lite", "฿179", "฿179 AI Credit Pool", "microai_lite", active == "lite" || active == "microai_lite");
            tileFn("Pro", "฿529", "฿529 AI Credit Pool", "microai_pro", active == "pro" || active == "microai_pro");
            tileFn("Advanced", "฿990", "฿990 AI Credit Pool", "microai_advanced", active == "advanced" || active == "microai_advanced");
            tileFn("Bundle Pro", "฿1,365", "฿1,365 Credit + IDE", "bundle_pro", active == "bundle_pro" || active == "bundle");
            kids.Add(V.Self(tiles, Cross.Stretch));
            var topWrap = new WrapPanel { Orientation = Orientation.Horizontal };
            var topLbl = V.T("Top-Up Wallet:", 11.5, FontWeights.Medium, t.Secondary);
            topLbl.VerticalAlignment = VerticalAlignment.Center;
            topLbl.Margin = new Thickness(0, 0, 8, 6);
            topWrap.Children.Add(topLbl);
            foreach (var amt in new[] { new[] { "+฿100", "ai_topup_100" }, new[] { "+฿300", "ai_topup_300" }, new[] { "+฿500", "ai_topup_500" }, new[] { "+฿1,000", "ai_topup_1000" } })
            {
                var a = amt;
                var b = SmallBtn(a[0], null, () => StartCheckout(a[1], null, a[0]));
                b.Margin = new Thickness(0, 0, 6, 6);
                topWrap.Children.Add(b);
            }
            var customBox = V.H(6, Field("Custom ฿ (≥20)", _customTopup, false, v => _customTopup = v, 116), SmallBtn("Top Up", null, () =>
            {
                double amt;
                if (!double.TryParse((_customTopup ?? "").Trim(), System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out amt) || amt < 20) { _checkout = "กรุณาระบุยอดเติมเครดิต Cloud AI ขั้นต่ำ ฿20"; _checkoutOk = false; Rerender(); return; }
                StartCheckout("ai_topup_custom", amt, "฿" + (int)amt);
            }));
            customBox.Margin = new Thickness(0, 0, 0, 6);
            topWrap.Children.Add(customBox);
            kids.Add(V.Self(V.Box(topWrap, V.P(12, 9), t.P(0.03), 8, t.P(0.06), 1), Cross.Stretch));
            string watchMsg = DotminiAuth.PaymentWatchMessage;
            if (!string.IsNullOrEmpty(watchMsg)) kids.Add(StatusText(watchMsg, watchMsg.Contains("สำเร็จ")));
            else if (_checkout.Length > 0) kids.Add(StatusText(_checkout, _checkoutOk));
            return Card(kids.ToArray());
        }

        void StartCheckout(string plan, double? amount, string title)
        {
            if (!DotminiAuth.SignedIn) { _checkout = "กรุณาเข้าสู่ระบบบัญชี MicroCode ก่อนทำการสมัครแพ็กเกจหรือเติมเครดิต"; _checkoutOk = false; Rerender(); return; }
            if (_checkingOut) return;
            _checkingOut = true; _checkoutOk = false;
            _checkout = "กำลังสร้างลิงก์ชำระเงิน (" + title + ") ผ่าน Beam Checkout…";
            Rerender();
            Task.Run(() => DotminiAuth.CreateCheckout(plan, amount)).ContinueWith(tk => Dispatcher.BeginInvoke(new Action(() =>
            {
                _checkingOut = false;
                if (tk.IsFaulted) _checkout = tk.Exception.GetBaseException().Message;
                else
                {
                    _checkout = "เปิดหน้าชำระเงินแล้ว กรุณาสแกน QR PromptPay หรือชำระผ่านบัตร — ระบบจะอัปเดตสิทธิ์ให้อัตโนมัติ";
                    OpenUrl(tk.Result);
                    DotminiAuth.BeginPaymentWatch();
                }
                Rerender();
            })));
        }

        UIElement PlatformKeyCard()
        {
            var t = Theme.Current;
            var head = V.H(8, V.Flex(V.VLead(2, V.T("Dotmini Platform (Unified Omni AI + MicroCode)", 13, FontWeights.SemiBold, t.Primary),
                V.Wrap(V.T("SHA-256 hashed developer credential shared across Omni AI, MicroCode Cloud Runtime, and API Gateway. Stored only in Windows DPAPI.", 11.5, FontWeights.Normal, t.Secondary), TextAlignment.Left))));
            bool busy = DotminiPlatformKey.Provisioning || DotminiPlatformKey.Validating;
            if (DotminiAuth.SignedIn)
                head.Children.Add(V.Self(SmallBtn(DotminiPlatformKey.Provisioning ? "Connecting…" : DotminiPlatformKey.IsConfigured ? "Rotate Key" : "1-Click Auto-Connect", null, () => { if (!busy) RunAsync(async () => { if (await DotminiPlatformKey.AutoConnect()) await DotminiCloud.Refresh(true); }); }), Cross.Start));
            head.Children.Add(V.Self(SmallBtn("Open Platform", null, () => OpenUrl(DotminiPlatformKey.PlatformOrigin)), Cross.Start));
            var kids = new List<UIElement> { V.Self(head, Cross.Stretch) };
            if (DotminiPlatformKey.IsConfigured)
            {
                var row = V.H(8, Sym.Icon("checkmark.shield", 11, t.SysGreen), V.Mono(DotminiPlatformKey.Masked, 11, FontWeights.Medium, t.Primary));
                if (DotminiPlatformKey.AvailableTHB.HasValue) row.Children.Add(V.T(string.Format(System.Globalization.CultureInfo.InvariantCulture, "Shared Pool: ฿{0:0.00}", DotminiPlatformKey.AvailableTHB.Value), 11, FontWeights.Medium, t.Secondary));
                if (DotminiPlatformKey.OmniPlan.Length > 0 || DotminiPlatformKey.MicroCodePlan.Length > 0)
                    row.Children.Add(V.T("Omni: " + (DotminiPlatformKey.OmniPlan.Length == 0 ? "FREE" : DotminiPlatformKey.OmniPlan) + " · MC: " + (DotminiPlatformKey.MicroCodePlan.Length == 0 ? "FREE" : DotminiPlatformKey.MicroCodePlan), 11, FontWeights.Medium, t.Secondary));
                row.Children.Add(V.Sp());
                row.Children.Add(SmallBtn(DotminiPlatformKey.Validating ? "Checking…" : "Verify", null, () => { if (!busy) RunAsync(() => DotminiPlatformKey.Validate()); }));
                var rm = V.Button(V.Box(V.T("Remove", 11.5, FontWeights.Medium, t.Op(t.SysRed, 0.9)), V.P(9, 3.5), t.P(0.09), 5, t.P(0.12), 0.5), () => { DotminiPlatformKey.Remove(); _app.Notify("agentBar"); Rerender(); });
                row.Children.Add(rm);
                kids.Add(V.Self(row, Cross.Stretch));
            }
            else
            {
                Action save = () => { if (DotminiPlatformKey.Save(_platformInput)) { _platformInput = ""; _app.Notify("agentBar"); RunAsync(() => DotminiPlatformKey.Validate()); } Rerender(); };
                kids.Add(V.Self(V.H(8, V.Flex(Field("sk-dotmini-live-… or mci-live-…", _platformInput, true, v => _platformInput = v, double.NaN, save)), SmallBtn("Save Key", null, save)), Cross.Stretch));
            }
            Action connect = () => { string c = _connectCode; _connectCode = ""; RunAsync(async () => { if (await DotminiPlatformKey.RedeemConnectCode(c)) { Dispatcher.Invoke(new Action(() => _app.Notify("agentBar"))); await DotminiCloud.Refresh(true); } }); };
            kids.Add(V.Self(V.H(8, V.T("1-Click Connect code:", 11.5, FontWeights.Medium, t.Secondary), V.Flex(Field("otc_… (from platform.dotmini.net → Connect)", _connectCode, false, v => _connectCode = v, double.NaN, connect)), SmallBtn("Connect", null, connect)), Cross.Stretch));
            if (DotminiPlatformKey.Message.Length > 0) kids.Add(StatusText(DotminiPlatformKey.Message, DotminiPlatformKey.Message.StartsWith("Connected")));
            return Card(kids.ToArray());
        }

        UIElement AboutTab()
        {
            var t = Theme.Current;
            UIElement icon;
            try
            {
                string p = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "MicroCode.ico");
                // pick the largest frame of the .ico (256px) instead of the default 16px one
                var dec = System.Windows.Media.Imaging.BitmapDecoder.Create(new Uri(p), System.Windows.Media.Imaging.BitmapCreateOptions.None, System.Windows.Media.Imaging.BitmapCacheOption.OnLoad);
                var frame = dec.Frames.OrderByDescending(f => f.PixelWidth).First();
                var img = new Image { Source = frame, Width = 116, Height = 116, Clip = new RectangleGeometry(new Rect(0, 0, 116, 116), 26, 26) };
                RenderOptions.SetBitmapScalingMode(img, BitmapScalingMode.HighQuality);
                icon = new Border { Child = img, Effect = new DropShadowEffect { BlurRadius = 14, ShadowDepth = 8, Direction = 270, Opacity = 0.25 } };
            }
            catch { icon = Sym.Icon("chevron.left.forwardslash.chevron.right", 60, t.Primary); }
            var col = V.Vs(0, new Border { Height = 24 }, icon, new Border { Height = 18 },
                V.T("MicroCode", 30, FontWeights.SemiBold, t.Primary),
                V.Box(V.T("Version " + AppInfo.Version + " (" + AppInfo.Build + ")", 13, FontWeights.Normal, t.Secondary), V.P(0, 2, 0, 0), null, 0),
                V.Box(V.T("The native AI-powered IDE — Windows edition", 12, FontWeights.Normal, t.Secondary), V.P(0, 10, 0, 0), null, 0),
                V.Box(V.H(18, V.Button(V.H(5, Sym.Icon("chevron.left.forwardslash.chevron.right", 12, t.Accent), V.T("GitHub", 12, FontWeights.Medium, t.Accent)), () => OpenUrl("https://github.com/Dotmini/microcode")),
                    V.Button(V.H(5, Sym.Icon("globe", 12, t.Accent), V.T("dotmini.net", 12, FontWeights.Medium, t.Accent)), () => OpenUrl("https://dotmini.net"))), V.P(0, 20, 0, 0), null, 0),
                new Border { Height = 48 },
                V.T("Dotmini Software", 12, FontWeights.SemiBold, t.Primary),
                V.Box(V.T(AppInfo.Copyright, 11, FontWeights.Normal, t.Secondary), V.P(0, 3, 0, 8), null, 0));
            return V.Self(col, Cross.Stretch);
        }

        static void OpenUrl(string url) { DotminiNet.OpenExternalUrl(url); }
    }
}
