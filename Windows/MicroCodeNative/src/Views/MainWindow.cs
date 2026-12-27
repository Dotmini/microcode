// Port of ContentView / AgenticEditorWorkspace / NativeSidebarSplitContainer / WorkspaceUnifiedHeaderBar /
// WindowTrafficLightsController + the macOS menu bar commands (MicroCodeApp.swift), as a native Windows window.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Shapes;
using System.Windows.Shell;
using System.Windows.Threading;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    public class MainWindow : Window
    {
        readonly AppState _app;
        readonly Grid _root = new Grid();
        readonly Border _page = new Border();
        // workspace (sidebar split)
        Grid _workspace;
        Border _sidebarClip, _sidebarInner, _splitter, _mainHost, _surfaceHost, _inspectorHost;
        HeaderBar _header;
        XcodeSidebar _xcodeSidebar;
        AgentSidebar _agentSidebar;
        EditorArea _editorArea;
        AgentView _agentView;
        WelcomeScreen _welcome;
        readonly Dictionary<EditorMode, UIElement> _modeViews = new Dictionary<EditorMode, UIElement>();
        double _revealed;
        TrafficLights _lights;
        MenuStrip _menuStrip;

        public MainWindow(AppState app)
        {
            _app = app;
            Title = DotminiNet.StandaloneAI ? "MicroCode AI" : "MicroCode";
            var wa = SystemParameters.WorkArea;
            Width = Math.Min(1440, wa.Width * 0.92); Height = Math.Min(900, wa.Height * 0.92);
            // Windows 11 HIG: allow 50/50 Snap Assist & 1280x720 @ 150% DPI without clamping window size
            MinWidth = Math.Min(760, wa.Width); MinHeight = Math.Min(520, wa.Height);
            Width = Math.Max(Width, MinWidth); Height = Math.Max(Height, MinHeight);
            TaskbarItemInfo = new TaskbarItemInfo();
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            UseLayoutRounding = true;
            SnapsToDevicePixels = true;
            TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);
            RenderOptions.SetClearTypeHint(this, ClearTypeHint.Enabled);
            FontFamily = UIFonts.UI;
            WindowChrome.SetWindowChrome(this, new WindowChrome
            {
                CaptionHeight = 36, ResizeBorderThickness = new Thickness(6), GlassFrameThickness = new Thickness(0, 0, 0, 1),
                UseAeroCaptionButtons = false, CornerRadius = new CornerRadius(0)
            });
            try
            {
                var icoPath = System.IO.Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "MicroCode.ico");
                if (File.Exists(icoPath)) Icon = System.Windows.Media.Imaging.BitmapFrame.Create(new Uri(icoPath));
            }
            catch { }

            _root.Children.Add(_page);
            _lights = new TrafficLights(this, app);
            _root.Children.Add(_lights);
            _menuStrip = new MenuStrip(this, app);
            _root.Children.Add(_menuStrip);
            Content = _root;
            if (FirstLaunchWelcome.ShouldShow)
            {
                FirstLaunchWelcome welcome = null;
                welcome = new FirstLaunchWelcome(() => _root.Children.Remove(welcome));
                _root.Children.Add(welcome);
            }
            _revealed = app.SidebarVisible ? app.SidebarWidth : 0;

            SourceInitialized += delegate { Native.StyleWindow(this, Theme.Current.IsDark); ApplyBackdrop(); };
            StateChanged += delegate { _root.Margin = WindowState == WindowState.Maximized ? MaximizedInset() : new Thickness(0); };
            app.Changed += OnChanged;
            Closing += delegate(object s, System.ComponentModel.CancelEventArgs e)
            {
                // README §1.1 / MicroCodeApp.swift windowShouldClose: closing while an AI task runs only hides the window
                if (!_quitting && AgentRunner.IsWorkspaceRunActive && ShowInTaskbar) { e.Cancel = true; HideToTray(false); return; }
                var dirty = _app.OpenFiles.Where(f => f.IsUnsaved).ToList();
                if (dirty.Count > 0)
                {
                    if (!IsVisible) RestoreFromTray();
                    var r = MessageBox.Show(this, "You have " + dirty.Count + " unsaved file(s). Save before closing?", "MicroCode", MessageBoxButton.YesNoCancel, MessageBoxImage.Warning);
                    if (r == MessageBoxResult.Cancel) { e.Cancel = true; _quitting = false; _quitAfterRun = false; return; }
                    if (r == MessageBoxResult.Yes) foreach (var f in dirty) _app.Save(f);
                }
                Defaults.Flush();
            };
            Closed += delegate { DisposeCachedViews(); if (_tray != null) _tray.Dispose(); AgentRunner.RunStateChanged -= OnAgentRunState; };
            AgentRunner.RunStateChanged += OnAgentRunState;
            Keymap.Load();
            Keymap.Watch();
            Keymap.Changed += () => Dispatcher.BeginInvoke(new Action(InstallShortcuts));
            InstallShortcuts();
            Render();
            // re-register CLI agents configured in Agent & Ecosystem Settings (path / launch arguments) with the ACP host
            System.Threading.Tasks.Task.Run(() => { try { AgentConnectionCatalog.ApplySaved(); } catch (Exception ex) { System.Diagnostics.Debug.WriteLine("acp adapters: " + ex.Message); } });
        }

        // MARK: - Background AI: hide to tray, taskbar "AI" badge, quit confirmation (MicroCodeApp.swift:680-770)
        TrayIcon _tray;
        bool _quitting, _quitAfterRun;

        /// <summary>Bypasses background-AI tray hide so silent installer updates can exit cleanly.</summary>
        public void ForceQuitForUpdate()
        {
            _quitting = true;
            try { Defaults.Flush(); } catch { }
            Close();
        }

        void OnAgentRunState(bool active)
        {
            Dispatcher.BeginInvoke(new Action(() =>
            {
                UpdateRunBadge();
                if (active) return;
                // runs can chain (queued messages): settle for a moment before treating the agent as finished
                var settle = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1500) };
                settle.Tick += delegate
                {
                    settle.Stop();
                    if (AgentRunner.IsWorkspaceRunActive) return;
                    UpdateRunBadge();
                    if (_quitAfterRun) { AgentStore.Save(); _quitting = true; Close(); return; }
                    if (!IsVisible && _tray != null && _tray.IsVisible)
                    {
                        _tray.Show("MicroCode — AI task finished");
                        _tray.Balloon("MicroCode AI ทำงานเสร็จแล้ว", "คลิกเพื่อกลับมาดูผลลัพธ์");
                    }
                };
                settle.Start();
            }));
        }

        void UpdateRunBadge()
        {
            bool running = AgentRunner.IsWorkspaceRunActive;
            if (TaskbarItemInfo != null)
            {
                TaskbarItemInfo.Overlay = running ? TaskbarBadge.AI : null;
                TaskbarItemInfo.Description = running ? "MicroCode — AI is working" : null;
            }
            if (_tray != null && _tray.IsVisible) _tray.Show(running ? "MicroCode AI — working in the background" : "MicroCode");
        }

        void EnsureTray()
        {
            if (_tray != null) return;
            _tray = new TrayIcon();
            _tray.Activated += RestoreFromTray;
            _tray.Menu.Add(Tuple.Create<string, Action>("Show MicroCode", RestoreFromTray));
            _tray.Menu.Add(Tuple.Create<string, Action>(null, null));
            _tray.Menu.Add(Tuple.Create<string, Action>("Quit MicroCode", RequestQuit));
        }

        void HideToTray(bool quitWhenDone)
        {
            EnsureTray();
            if (quitWhenDone) _quitAfterRun = true;
            _tray.Show("MicroCode AI — working in the background");
            Hide();
            if (quitWhenDone) _tray.Balloon("MicroCode AI จะปิดแอปอัตโนมัติเมื่อทำเสร็จ", "ระบบกำลังทำงานต่อเบื้องหลังและจะบันทึกข้อมูลก่อนปิดแอปให้อัตโนมัติ");
            else _tray.Balloon("MicroCode AI กำลังทำงานต่อเบื้องหลัง", "หน้าต่างถูกซ่อนไว้โดยไม่ตัดการทำงานของ AI คลิกไอคอน MicroCode ในถาดระบบเพื่อกลับมาดูผลลัพธ์ได้ตลอดเวลา");
        }

        public void RestoreFromTray()
        {
            Show();
            if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
            Native.BringToFront(this);
            if (_tray != null) _tray.Hide();
            UpdateRunBadge();
        }

        /// <summary>Exit MicroCode / tray Quit: asks first while an AI task runs (the macOS 4-choice dialog, Thai copy).</summary>
        public void RequestQuit()
        {
            if (!AgentRunner.IsWorkspaceRunActive) { _quitting = true; if (!IsVisible) RestoreFromTray(); Close(); return; }
            if (!IsVisible) RestoreFromTray();
            int choice = QuitWhileRunningDialog.Ask(this);
            if (choice == 0) HideToTray(false);
            else if (choice == 1) HideToTray(true);
            else if (choice == 2) { AgentStore.Save(); _quitting = true; Close(); }
        }

        // MARK: - Mica / Acrylic for the glass themes (falls back to the opaque theme colors on Windows 10)
        static bool _backdropOn;
        /// <summary>The shell's background: the theme's workspace color, or a translucent tint of it over Mica.</summary>
        public static Brush ShellBackground
        {
            get
            {
                var t = Theme.Current;
                return _backdropOn ? Theme.B(Theme.WithAlpha(t.WorkspaceBackground.Color, t.IsDark ? 0.55 : 0.62)) : (Brush)t.WorkspaceBackground;
            }
        }

        void ApplyBackdrop()
        {
            var t = Theme.Current;
            string kind = t.Def.IsGlass ? Defaults.Str("windowBackdrop", "mica") : "none";
            bool on = Native.ApplyBackdrop(this, kind);
            if (on != _backdropOn)
            {
                _backdropOn = on;
                var chrome = WindowChrome.GetWindowChrome(this);
                if (chrome != null) chrome.GlassFrameThickness = on ? new Thickness(-1) : new Thickness(0, 0, 0, 1);
            }
        }

        static Thickness MaximizedInset()
        {
            var b = SystemParameters.WindowResizeBorderThickness;
            return new Thickness(b.Left + 4, b.Top + 4, b.Right + 4, b.Bottom + 4);
        }

        bool ShouldShowWelcome
        {
            get { return (_app.WorkspaceFolder == null && _app.OpenFiles.Count == 0 && _app.Mode == EditorMode.Code && _app.Surface == Surface.Editor) || _app.ShowingWelcomeHome; }
        }

        bool ModeHasOwnSidebar
        {
            get
            {
                var m = _app.Mode;
                return m == EditorMode.Embedded || m == EditorMode.Browser || m == EditorMode.ApiClient || m == EditorMode.RemoteX || m == EditorMode.Notebook || m == EditorMode.Playground;
            }
        }

        static void SafeDispose(object obj)
        {
            var d = obj as IDisposable;
            if (d != null) { try { d.Dispose(); } catch { } }
        }

        void DisposeCachedViews()
        {
            _page.Child = null;
            if (_surfaceHost != null) _surfaceHost.Child = null;
            if (_inspectorHost != null) _inspectorHost.Child = null;
            if (_sidebarInner != null) _sidebarInner.Child = null;
            SafeDispose(_welcome);
            SafeDispose(_editorArea);
            SafeDispose(_agentView);
            SafeDispose(_xcodeSidebar);
            SafeDispose(_agentSidebar);
            foreach (var v in _modeViews.Values) SafeDispose(v);
            _workspace = null; _welcome = null; _editorArea = null; _agentView = null; _xcodeSidebar = null; _agentSidebar = null;
            _modeViews.Clear();
        }

        void OnChanged(string what)
        {
            switch (what)
            {
                case "theme":
                    Native.StyleWindow(this, Theme.Current.IsDark);
                    ApplyBackdrop();
                    DisposeCachedViews();
                    Render(); break;
                case "workspace": case "mode": case "files":
                    Render(); break;
                case "sidebar": AnimateSidebar(); break;
                case "sidebarWidth": if (_app.SidebarVisible) { _revealed = _app.SidebarWidth; ApplySidebarFrames(); } break;
                case "inspector": RenderInspector(); if (_header != null) _header.Render(); break;
                case "console": case "running": case "agentBar": if (_header != null) _header.Render(); break;
            }
            if (what.StartsWith("agent:"))
            {
                if (_agentView == null) _agentView = new AgentView(_app, false);
                _agentView.HandleCommand(what.Substring(6));
            }
        }

        /// <summary>The workspace agent (created on first use): Team Collaboration runs teammates' @ai requests through it so they
        /// appear in the host's chat and follow the host's tool-approval mode.</summary>
        public AgentView Agent { get { if (_agentView == null) _agentView = new AgentView(_app, false); return _agentView; } }

        public void Render()
        {
            var t = Theme.Current;
            Background = _backdropOn ? Brushes.Transparent : (Brush)t.WorkspaceBackground;
            _root.Background = ShellBackground;
            if (ShouldShowWelcome)
            {
                if (_welcome == null) _welcome = new WelcomeScreen(_app);
                _page.Child = _welcome;
                _lights.SetLeadingContextWelcome(true);
                return;
            }
            _welcome = null;
            _lights.SetLeadingContextWelcome(false);
            if (_workspace == null) BuildWorkspace();
            if (_page.Child != _workspace) _page.Child = _workspace;

            // sidebar content: editor surface => Xcode navigator, agent surface => agentic sidebar
            if (_app.Surface == Surface.Editor)
            {
                if (_xcodeSidebar == null) _xcodeSidebar = new XcodeSidebar(_app);
                if (_sidebarInner.Child != _xcodeSidebar) _sidebarInner.Child = _xcodeSidebar;
            }
            else
            {
                if (_agentSidebar == null) _agentSidebar = new AgentSidebar(_app);
                if (_sidebarInner.Child != _agentSidebar) _sidebarInner.Child = _agentSidebar;
            }
            ApplySidebarFrames();
            _header.Render();
            UIElement surface;
            if (_app.Surface == Surface.Agent || _app.Mode == EditorMode.AIAgent)
            {
                if (_agentView == null) _agentView = new AgentView(_app, false);
                surface = _agentView;
            }
            else if (_app.Mode == EditorMode.Code)
            {
                if (_editorArea == null) _editorArea = new EditorArea(_app);
                surface = _editorArea;
            }
            else
            {
                UIElement v;
                if (!_modeViews.TryGetValue(_app.Mode, out v)) { v = ModeViews.Create(_app.Mode, _app); _modeViews[_app.Mode] = v; }
                surface = v;
            }
            if (_surfaceHost.Child != surface)
            {
                var fe = surface as FrameworkElement;
                if (fe != null && fe.Parent is Decorator) ((Decorator)fe.Parent).Child = null;
                _surfaceHost.Child = surface;
            }
            RenderInspector();
        }

        void BuildWorkspace()
        {
            var t = Theme.Current;
            _workspace = new Grid { ClipToBounds = true };
            _workspace.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0) });
            _workspace.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            // sliding sidebar clip + constant-width inner host (no inner reflow during the slide)
            _sidebarClip = new Border { ClipToBounds = true, Background = t.SidebarBackground };
            _sidebarInner = new Border { HorizontalAlignment = HorizontalAlignment.Right, Width = _app.SidebarWidth };
            _sidebarClip.Child = _sidebarInner;
            Grid.SetColumn(_sidebarClip, 0);
            _workspace.Children.Add(_sidebarClip);

            // main: Row 0 = unified 36pt header spanning full width (leaving 148px on right for Windows caption — □ ✕),
            // Row 1 = active surface (Col 0) + right inspector (Col 1) strictly below the caption strip so the inspector's
            // own close button (×) and tabs can NEVER overlap the window's Minimize / Maximize / Close buttons.
            var main = new Grid { Background = ShellBackground };
            main.RowDefinitions.Add(new RowDefinition { Height = new GridLength(36) });
            main.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            main.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star), MinWidth = 320 });
            main.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            _header = new HeaderBar(this, _app);
            _header.BorderBrush = t.Separator;
            _header.BorderThickness = new Thickness(0, 0, 0, 1);
            Grid.SetRow(_header, 0);
            Grid.SetColumn(_header, 0);
            Grid.SetColumnSpan(_header, 2);
            main.Children.Add(_header);

            _surfaceHost = new Border();
            Grid.SetRow(_surfaceHost, 1);
            Grid.SetColumn(_surfaceHost, 0);
            main.Children.Add(_surfaceHost);

            _inspectorHost = new Border();
            Grid.SetRow(_inspectorHost, 1);
            Grid.SetColumn(_inspectorHost, 1);
            main.Children.Add(_inspectorHost);

            _mainHost = new Border { Child = main };
            Grid.SetColumn(_mainHost, 1);
            _workspace.Children.Add(_mainHost);

            // NativePaneResizeSplitter (leading pane): 6pt hit area over the seam, grip pill, collapse below 95pt, double-click = 270
            _splitter = new Border { Width = 6, HorizontalAlignment = HorizontalAlignment.Left, Background = Brushes.Transparent, Cursor = Cursors.SizeWE };
            Grid.SetColumnSpan(_splitter, 2);
            PaneSplitter.Decorate(_splitter, HorizontalAlignment.Center, null);
            double startX = 0, startW = 0;
            _splitter.MouseLeftButtonDown += delegate(object s, MouseButtonEventArgs e)
            {
                if (e.ClickCount == 2) { _app.SetSidebarWidth(270); AnimateTo(270); e.Handled = true; return; }
                startX = e.GetPosition(this).X; startW = _app.SidebarWidth; _splitter.CaptureMouse(); e.Handled = true;
            };
            _splitter.MouseMove += delegate(object s, MouseEventArgs e)
            {
                if (!_splitter.IsMouseCaptured) return;
                double w = startW + (e.GetPosition(this).X - startX);
                if (w < 95) { _splitter.ReleaseMouseCapture(); _app.SetSidebarVisible(false); return; }
                w = Math.Max(160, Math.Min(600, w));
                _app.SetSidebarWidth(w);
                _sidebarInner.Width = w;
                _revealed = w;
                ApplySidebarFrames();
            };
            _splitter.MouseLeftButtonUp += delegate { _splitter.ReleaseMouseCapture(); };
            _workspace.Children.Add(_splitter);
        }

        void ApplySidebarFrames()
        {
            if (_workspace == null) return;
            bool show = !ModeHasOwnSidebar;
            double w = show ? Math.Max(0, _revealed) : 0;
            _workspace.ColumnDefinitions[0].Width = new GridLength(w);
            _sidebarInner.Width = _app.SidebarWidth;
            _splitter.Visibility = show && w > 1 && !_animating ? Visibility.Visible : Visibility.Collapsed;
            _splitter.Margin = new Thickness(Math.Max(0, w - 3), 0, 0, 0);
            if (_header != null) _header.SetRevealedSidebar(w, show);
        }

        // quartic ease-out slide (0.12s * fraction), like SidebarAnimationBus
        bool _animating;
        EventHandler _tick;
        void AnimateSidebar() { AnimateTo(_app.SidebarVisible ? _app.SidebarWidth : 0); }

        void AnimateTo(double target)
        {
            if (_workspace == null) { _revealed = target; return; }
            if (_tick != null) CompositionTarget.Rendering -= _tick;
            double from = _revealed;
            double dist = Math.Abs(target - from);
            if (dist < 0.5) { _revealed = target; ApplySidebarFrames(); return; }
            double dur = 0.12 * Math.Min(1.0, Math.Max(0.35, dist / Math.Max(_app.SidebarWidth, 1)));
            var start = DateTime.Now;
            _animating = true;
            _tick = delegate
            {
                double tt = Math.Min(1, (DateTime.Now - start).TotalSeconds / dur);
                double inv = 1 - tt;
                _revealed = from + (target - from) * (1 - inv * inv * inv * inv);
                if (tt >= 1) { _revealed = target; _animating = false; CompositionTarget.Rendering -= _tick; _tick = null; if (_header != null) _header.Render(); }
                ApplySidebarFrames();
            };
            CompositionTarget.Rendering += _tick;
        }

        ContextInspector _inspector;

        void RenderInspector()
        {
            if (_inspectorHost == null) return;
            // hidden rather than dropped: the WebApp preview and the emulator stream inside keep running
            if (!_app.AgenticContextVisible) { _inspectorHost.Visibility = Visibility.Collapsed; return; }
            _inspectorHost.Visibility = Visibility.Visible;
            // the inspector's Plan tab drives the same agent surface (approve / reject / run)
            if (_agentView == null) _agentView = new AgentView(_app, false);
            if (_inspector == null || _inspectorHost.Child != _inspector) { _inspector = new ContextInspector(_app, _agentView); _inspectorHost.Child = _inspector; }
            else _inspector.Rebuild();
        }

        /// <summary>The code editor of the current file, if the editor surface is showing one.</summary>
        public MicroCode.Editor.CodeEditorView ActiveEditor { get { return _editorArea != null ? _editorArea.ActiveEditor : null; } }

        public void GoToLine(int line)
        {
            Dispatcher.BeginInvoke(new Action(() => { if (_editorArea != null && _editorArea.ActiveEditor != null) _editorArea.ActiveEditor.GoToLine(line); }), DispatcherPriority.Loaded);
        }

        // MARK: - Keyboard shortcuts — every chord comes from the keymap (Core/Keymap.cs + %APPDATA%\MicroCode\keymap.json)
        readonly List<InputBinding> _keyBindings = new List<InputBinding>();
        readonly List<CommandBinding> _commandBindings = new List<CommandBinding>();
        Dictionary<string, Action> _commands;

        /// <summary>Keymap command id → action. Ids without an entry here are listed in the keymap but do nothing.</summary>
        Dictionary<string, Action> CommandTable()
        {
            var a = _app;
            var d = new Dictionary<string, Action>();
            d["app.settings"] = () => SettingsWindow.Show(a);
            d["file.new"] = () => { if (a.Mode == EditorMode.AIAgent || a.Surface == Surface.Agent) a.Notify("agent:new"); else NewFileSheet.Show(a); };
            d["agent.new"] = () => { a.SwitchToMode(EditorMode.AIAgent); a.Notify("agent:new"); };
            d["file.open"] = a.OpenFileDialog;
            d["folder.open"] = a.OpenFolderDialog;
            d["tab.close"] = () => { if (a.CurrentFile != null) a.CloseFile(a.CurrentFile); };
            d["tab.closeOthers"] = () => { var cur = a.CurrentFile; foreach (var f in a.OpenFiles.Where(x => x != cur).ToList()) a.CloseFile(f); };
            d["workspace.close"] = a.CloseWorkspace;
            d["tab.next"] = () => CycleTab(1);
            d["tab.previous"] = () => CycleTab(-1);
            d["file.save"] = a.SaveCurrentFile;
            d["file.saveAs"] = a.SaveFileAs;
            d["code.run"] = a.RunCode;
            d["code.build"] = a.BuildProject;
            d["code.stop"] = a.StopExecution;
            d["search.find"] = () => { a.SwitchToMode(EditorMode.Code); a.Notify("search:find"); };
            d["search.replace"] = () => { a.SwitchToMode(EditorMode.Code); a.Notify("search:replace"); };
            d["ai.refactor"] = () => a.Notify("agent:send:Refactor the current file for clarity and performance.");
            d["ai.explain"] = () => a.Notify("agent:send:Explain the current file.");
            d["ai.analysis"] = () => { a.ConsoleVisible = true; a.SelectedConsoleTab = 3; a.Notify("console"); };
            d["view.sidebar"] = a.ToggleSidebar;
            d["view.inspector"] = a.ToggleAgenticContext;
            d["view.context"] = a.ToggleAgenticContext;
            d["view.console"] = a.ToggleConsole;
            d["view.terminal"] = () => { a.ConsoleVisible = true; a.SelectedConsoleTab = 1; a.Notify("console"); };
            d["view.git"] = () => { a.SwitchToMode(EditorMode.Code); if (!a.SidebarVisible) a.ToggleSidebar(); a.Notify("sidebar:git"); };
            d["view.deviceDock"] = () =>
            {
                if (a.AgenticContextVisible && PreviewDock.Tab == "preview") { a.AgenticContextVisible = false; a.Notify("inspector"); }
                else PreviewDock.SelectTab("preview");
            };
            d["help.shortcuts"] = ShortcutsWindow.Show;
            d["font.increase"] = () => a.SetFontSize(a.FontSize + 1);
            d["font.decrease"] = () => a.SetFontSize(a.FontSize - 1);
            d["font.reset"] = () => a.SetFontSize(16);
            d["mode.welcome"] = () => { a.ShowingWelcomeHome = !a.ShowingWelcomeHome; a.Notify("mode"); };
            d["mode.code"] = () => a.SwitchToMode(EditorMode.Code);
            d["mode.agent"] = () => a.SwitchToAgentWorkspace("code");
            d["mode.work"] = () => a.SwitchToAgentWorkspace("work");
            d["mode.notebook"] = () => a.SwitchToMode(EditorMode.Notebook);
            d["mode.playground"] = () => a.SwitchToMode(EditorMode.Playground);
            d["mode.science"] = () => a.SwitchToMode(EditorMode.Science);
            d["mode.scenario"] = () => a.SwitchToMode(EditorMode.Scenario);
            d["mode.browser"] = () => a.SwitchToMode(EditorMode.Browser);
            d["mode.remote"] = () => a.SwitchToMode(EditorMode.RemoteX);
            d["mode.embedded"] = () => a.SwitchToMode(EditorMode.Embedded);
            d["mode.api"] = () => a.SwitchToMode(EditorMode.ApiClient);
            d["mode.extensions"] = () => a.SwitchToMode(EditorMode.Extensions);
            d["git.refresh"] = () => a.Notify("tree");
            d["git.commit"] = () => CommitSheet.Show(a);
            d["git.push"] = () => GitActions.Run(a, "push");
            d["git.pull"] = () => GitActions.Run(a, "pull");
            d["tools.runtimes"] = () => RuntimeManagerWindow.Show();
            d["tools.subagents"] = () => SubAgentMonitorWindow.Show();
            d["tools.ecosystem"] = () => AgentEcosystemWindow.Show(a, 0);
            d["tools.connections"] = () => AgentConnectionsWindow.Show(a);
            d["tools.keymap"] = () => a.LoadFile(Keymap.EnsureFile());
            return d;
        }

        /// <summary>Runs a keymap command by id (menus and buttons use the same table as the key bindings).</summary>
        public void RunCommand(string id)
        {
            if (_commands == null) _commands = CommandTable();
            Action act;
            if (_commands.TryGetValue(id, out act)) act();
        }

        /// <summary>The menu hint for a command ("Ctrl+Shift+B"), or null when the user unbound it.</summary>
        static string K(string id) { return Keymap.Display(id); }

        void Bind(KeyChord chord, Action a)
        {
            var cmd = new RoutedCommand();
            // Ctrl+Alt chords must not swallow AltGr characters ({ [ ] } @ … on many European layouts): AltGr arrives as
            // LeftCtrl + RightAlt, so the binding steps aside while Right Alt is down and the key reaches the text box.
            bool ctrlAlt = (chord.Mods & (ModifierKeys.Control | ModifierKeys.Alt)) == (ModifierKeys.Control | ModifierKeys.Alt);
            var cb = new CommandBinding(cmd, delegate { a(); }, delegate(object s, CanExecuteRoutedEventArgs e) { e.CanExecute = !(ctrlAlt && Keyboard.IsKeyDown(Key.RightAlt)); e.Handled = true; });
            KeyBinding kb;
            try { kb = new KeyBinding(cmd, chord.Key, chord.Mods); }
            catch (NotSupportedException) { return; } // e.g. a bare letter: WPF only allows modifier chords and function keys
            catch (ArgumentException) { return; }
            CommandBindings.Add(cb); _commandBindings.Add(cb);
            InputBindings.Add(kb); _keyBindings.Add(kb);
        }

        void InstallShortcuts()
        {
            foreach (var kb in _keyBindings) InputBindings.Remove(kb);
            foreach (var cb in _commandBindings) CommandBindings.Remove(cb);
            _keyBindings.Clear(); _commandBindings.Clear();
            if (_commands == null) _commands = CommandTable();
            foreach (var c in Keymap.Commands)
            {
                if (DotminiNet.StandaloneAI && c.IdeOnly) continue;
                Action act;
                if (!_commands.TryGetValue(c.Id, out act)) continue;
                foreach (var chord in Keymap.For(c.Id)) Bind(chord, act);
            }
            if (_shortcutsHooked) return;
            _shortcutsHooked = true;
            PreviewKeyUp += delegate(object s, KeyEventArgs e)
            {
                // Windows convention: a lone Alt press reveals the menu bar (the macOS window has no in-window menu).
                if ((e.Key == Key.System && (e.SystemKey == Key.LeftAlt || e.SystemKey == Key.RightAlt)) && _altClean) { _menuStrip.Toggle(); e.Handled = true; }
            };
            PreviewKeyDown += delegate(object s, KeyEventArgs e)
            {
                _altClean = e.Key == Key.System && (e.SystemKey == Key.LeftAlt || e.SystemKey == Key.RightAlt);
                if (e.Key == Key.Escape) { MacMenu.CloseAll(); _menuStrip.Hide(); }
            };
        }
        bool _shortcutsHooked;
        bool _altClean;

        void CycleTab(int d)
        {
            if (_app.OpenFiles.Count == 0) return;
            int i = (_app.CurrentFileIndex + d + _app.OpenFiles.Count) % _app.OpenFiles.Count;
            _app.SelectFile(_app.OpenFiles[i]);
        }

        public static void ExportArxCapsule(AppState app)
        {
            var s = AgentStore.Active;
            if (s == null) { MessageBox.Show("Start or open an AI conversation first.", "Export .ARX Capsule"); return; }
            var dlg = new Microsoft.Win32.SaveFileDialog { Filter = "MicroCode ARX Capsule (*.arx)|*.arx", FileName = "agent-capsule.arx" };
            if (dlg.ShowDialog() == true)
            {
                try { string saved = ArxCapsuleService.ExportCapsule(s, dlg.FileName); MessageBox.Show("Exported capsule to:\n" + saved, "Export .ARX Capsule"); }
                catch (Exception ex) { MessageBox.Show("Export failed: " + ex.Message, "Export .ARX Capsule"); }
            }
        }

        public static void ImportArxCapsule(AppState app)
        {
            var dlg = new Microsoft.Win32.OpenFileDialog { Filter = "MicroCode ARX Capsule (*.arx)|*.arx|JSON (*.json)|*.json" };
            if (dlg.ShowDialog() == true)
            {
                try
                {
                    var cap = ArxCapsuleService.ImportCapsule(dlg.FileName);
                    if (cap != null && cap.Session != null)
                    {
                        AgentStore.Sessions.Insert(0, cap.Session);
                        AgentStore.ActiveId = cap.Session.Id;
                        AgentStore.Save();
                        AgentStore.Notify();
                        app.SwitchToMode(EditorMode.AIAgent);
                        MessageBox.Show("Imported capsule (" + cap.Session.Messages.Count + " messages, " + cap.Rules.Count + " rules, " + cap.Memories.Count + " memories).", "Import .ARX Capsule");
                    }
                }
                catch (Exception ex) { MessageBox.Show("Import failed: " + ex.Message, "Import .ARX Capsule"); }
            }
        }

        // MARK: - macOS menu bar commands (shortcut hints come from the keymap, so a remapped chord shows here too)
        public List<Tuple<string, Func<List<MenuItemSpec>>>> Menus()
        {
            var a = _app;
            bool ai = DotminiNet.StandaloneAI;
            Func<string, string, Action, MenuItemSpec> C = (title, id, act) => new MenuItemSpec { Title = title, Shortcut = K(id), Action = act ?? (() => RunCommand(id)) };
            Func<string, string, MenuItemSpec> R = (title, id) => C(title, id, null);
            var list = new List<Tuple<string, Func<List<MenuItemSpec>>>>();
            list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>(ai ? "MicroCode AI" : "MicroCode", () => new List<MenuItemSpec> {
                new MenuItemSpec { Title = ai ? "About MicroCode AI" : "About MicroCode", Action = () => MessageBox.Show(this, (ai ? "MicroCode AI" : "MicroCode") + " for Windows\nVersion " + AppInfo.Version + " (" + AppInfo.Build + ")\n\n" + AppInfo.Copyright, "About MicroCode") },
                MenuItemSpec.Sep(), R("Settings...", "app.settings"), MenuItemSpec.Sep(),
                new MenuItemSpec { Title = ai ? "Exit MicroCode AI" : "Exit MicroCode", Shortcut = "Alt+F4", Action = RequestQuit } }));
            list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("File", () =>
            {
                var f = new List<MenuItemSpec>();
                if (!ai) f.Add(R("New File...", "file.new"));
                f.Add(R("New AI Conversation", "agent.new"));
                f.Add(R("Open File...", "file.open")); f.Add(R("Open Folder...", "folder.open")); f.Add(MenuItemSpec.Sep());
                f.Add(MenuItemSpec.Item("Import .ARX Capsule…", null, () => ImportArxCapsule(a)));
                f.Add(MenuItemSpec.Item("Export .ARX Capsule…", null, () => ExportArxCapsule(a))); f.Add(MenuItemSpec.Sep());
                if (!ai)
                {
                    f.Add(R("Close Tab", "tab.close")); f.Add(R("Close Other Tabs", "tab.closeOthers"));
                }
                f.Add(R("Close Workspace", "workspace.close"));
                if (!ai)
                {
                    f.Add(MenuItemSpec.Sep()); f.Add(R("Next Tab", "tab.next")); f.Add(R("Previous Tab", "tab.previous")); f.Add(MenuItemSpec.Sep());
                    f.Add(R("Save", "file.save")); f.Add(R("Save As...", "file.saveAs"));
                }
                return f;
            }));
            list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("Edit", () => new List<MenuItemSpec> {
                I("Undo", "Ctrl+Z", () => ApplicationCommands.Undo.Execute(null, Keyboard.FocusedElement)), I("Redo", "Ctrl+Y", () => ApplicationCommands.Redo.Execute(null, Keyboard.FocusedElement)), MenuItemSpec.Sep(),
                I("Cut", "Ctrl+X", () => ApplicationCommands.Cut.Execute(null, Keyboard.FocusedElement)), I("Copy", "Ctrl+C", () => ApplicationCommands.Copy.Execute(null, Keyboard.FocusedElement)),
                I("Paste", "Ctrl+V", () => ApplicationCommands.Paste.Execute(null, Keyboard.FocusedElement)), I("Select All", "Ctrl+A", () => ApplicationCommands.SelectAll.Execute(null, Keyboard.FocusedElement)) }));
            if (!ai)
            {
                list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("Modes", () => new List<MenuItemSpec> {
                    R("Code Editor", "mode.code"), R("AI Agent Workspace", "mode.agent"), R("Work Mode (Docs & Research)", "mode.work"), R("Cell Mode (Notebook)", "mode.notebook"), R("Playground Mode", "mode.playground"),
                    R("Science Mode", "mode.science"), R("Scenario Studio", "mode.scenario"), R("IDE Web Browser", "mode.browser"), R("Remote Explorer (SSH)", "mode.remote"), R("Embed & IoT Studio", "mode.embedded"),
                    R("API Studio", "mode.api"), R("Extension Studio", "mode.extensions"), MenuItemSpec.Sep(),
                    C("Welcome Dashboard", "mode.welcome", () => { a.ShowingWelcomeHome = true; a.Notify("mode"); }) }));
                list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("Code", () => new List<MenuItemSpec> {
                    R("Run Code", "code.run"), R("Build Project", "code.build"), R("Stop Execution", "code.stop"), MenuItemSpec.Sep(),
                    R("Find in Workspace...", "search.find"), R("Replace in Workspace...", "search.replace"), MenuItemSpec.Sep(),
                    R("Refactor with AI", "ai.refactor"), R("Explain Code", "ai.explain"), R("Code Analysis", "ai.analysis") }));
            }
            list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("View", () =>
            {
                var v = new List<MenuItemSpec> { R("Toggle Sidebar", "view.sidebar"), R("Toggle Preview & Inspector", "view.inspector") };
                if (!ai) { v.Add(R("Toggle Terminal / Console", "view.console")); v.Add(R("Show Source Control", "view.git")); }
                v.Add(R("Toggle Device Preview Dock", "view.deviceDock"));
                v.Add(MenuItemSpec.Sep()); v.Add(R("Keyboard Shortcuts...", "help.shortcuts")); v.Add(MenuItemSpec.Sep());
                v.Add(R("Increase Font Size", "font.increase")); v.Add(R("Decrease Font Size", "font.decrease")); v.Add(R("Reset Font Size", "font.reset"));
                return v;
            }));
            list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("Tools", () =>
            {
                var tl = new List<MenuItemSpec>();
                if (!ai) { tl.Add(R("Terminal", "view.terminal")); tl.Add(R("Runtime Manager...", "tools.runtimes")); tl.Add(MenuItemSpec.Sep()); }
                tl.Add(R("SubAgent Monitor...", "tools.subagents"));
                tl.Add(R("Connect External Agents...", "tools.connections"));
                tl.Add(R("Agent & Ecosystem Settings...", "tools.ecosystem"));
                tl.Add(MenuItemSpec.Sep());
                tl.Add(R("Open Keymap File", "tools.keymap"));
                return tl;
            }));
            if (!ai)
                list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("Git", () => new List<MenuItemSpec> {
                    R("Refresh Status", "git.refresh"), R("Commit Changes...", "git.commit"), R("Push", "git.push"), R("Pull", "git.pull") }));
            list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("Window", () => new List<MenuItemSpec> {
                I("Minimize", null, () => WindowState = WindowState.Minimized), I("Zoom", null, () => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized) }));
            list.Add(Tuple.Create<string, Func<List<MenuItemSpec>>>("Help", () =>
            {
                var h = new List<MenuItemSpec> { R("Keyboard Shortcuts...", "help.shortcuts") };
                if (!ai) { h.Add(MenuItemSpec.Sep()); h.Add(MenuItemSpec.Item("Welcome to MicroCode", null, () => { a.ShowingWelcomeHome = true; a.Notify("mode"); })); }
                h.Add(MenuItemSpec.Sep()); h.AddRange(ReleaseHooks.HelpMenuItems());
                return h;
            }));
            return list;
        }

        static MenuItemSpec I(string title, string shortcut, Action act) { return new MenuItemSpec { Title = title, Shortcut = shortcut, Action = act }; }
    }

    // MARK: - Unified 36pt Workspace Header Bar
    public class HeaderBar : Border
    {
        enum Bucket { Regular, Compact, Tight, UltraTight }
        readonly MainWindow _win;
        readonly AppState _app;
        Bucket _bucket = Bucket.Regular;
        double _revealed;
        bool _sidebarShown = true;

        public HeaderBar(MainWindow win, AppState app)
        {
            _win = win; _app = app;
            ClipToBounds = true;
            SizeChanged += delegate { var b = From(ActualWidth); if (b != _bucket) { _bucket = b; Render(); } };
        }

        static Bucket From(double w) { return w >= 1240 ? Bucket.Regular : w >= 980 ? Bucket.Compact : w >= 780 ? Bucket.Tight : Bucket.UltraTight; }

        public void SetRevealedSidebar(double w, bool shown)
        {
            double old = _revealed; _revealed = w; _sidebarShown = shown;
            if (Math.Abs(LeadingWidth(old) - LeadingWidth(w)) >= 0.5 && Child is Stack && ((Stack)Child).Children.Count > 0)
                ((FrameworkElement)((Stack)Child).Children[0]).Width = LeadingWidth(w);
        }

        double LeadingWidth(double revealed)
        {
            return 10;
        }

        public void Render()
        {
            var t = Theme.Current;
            Background = MainWindow.ShellBackground;
            bool compact = _bucket != Bucket.Regular, tight = _bucket == Bucket.Tight || _bucket == Bucket.UltraTight, ultra = _bucket == Bucket.UltraTight;
            bool agentSurface = _app.Surface == Surface.Agent || _app.Mode == EditorMode.AIAgent;
            bool own = !_sidebarShown;
            var outer = V.H(0, new Border { Width = LeadingWidth(_revealed), Height = 1 });
            var row = V.H(tight ? 4 : (compact ? 5 : 8));

            if (!own)
            {
                var lead = V.H(compact ? 4 : 6, SidebarToggle());
                if (agentSurface)
                {
                    bool canBack = AgentStore.CanGoBack;
                    bool canFwd = AgentStore.CanGoForward;
                    var backBtn = V.Button(V.Size(V.Box(Sym.Icon("arrow.left", 10.5, canBack ? t.P(0.85) : t.S(0.35)), V.P(0), Brushes.Transparent, 5), 22, 24), () => { if (AgentStore.CanGoBack) AgentStore.GoBack(); });
                    backBtn.ToolTip = "Previous Conversation";
                    var fwdBtn = V.Button(V.Size(V.Box(Sym.Icon("arrow.right", 10.5, canFwd ? t.P(0.85) : t.S(0.35)), V.P(0), Brushes.Transparent, 5), 22, 24), () => { if (AgentStore.CanGoForward) AgentStore.GoForward(); });
                    fwdBtn.ToolTip = "Next Conversation";
                    lead.Children.Add(backBtn);
                    lead.Children.Add(fwdBtn);
                }
                if (agentSurface && !_app.SidebarVisible)
                {
                    var plus = V.Button(V.Size(V.Box(Sym.Icon("plus", 11, t.P(0.85), FontWeights.SemiBold), V.P(0), t.P(0.06), 6), 26, 26), () => _app.Notify("agent:new"));
                    plus.ToolTip = "New Conversation (Ctrl+N)";
                    lead.Children.Add(plus);
                }
                row.Children.Add(lead);
                if (!(tight && _app.SidebarVisible)) row.Children.Add(V.Shrink(Breadcrumb(!tight, compact ? 180 : 240, agentSurface)));
            }
            row.Children.Add(V.Sp(4)); // WindowDragSpacerView

            if (agentSurface)
            {
                var g = V.H(compact ? 4 : 6, AgentModePills(tight), PreviewMenu(tight), ActionsMenu(compact));
                row.Children.Add(g);
            }
            else if (_app.Mode == EditorMode.Code)
            {
                var run = V.Button(V.Box(V.H(4, Sym.Icon("play.fill", 9, t.SysGreen, FontWeights.Bold), ultra ? null : V.T("Run", 11, FontWeights.SemiBold, t.SysGreen)), V.P(ultra ? 7 : 8, 4), t.Op(t.SysGreen, 0.12), 6), _app.RunCode);
                run.ToolTip = "Run Code (Ctrl+R)";
                if (_app.IsRunning)
                {
                    run = V.Button(V.Box(V.H(4, Sym.Icon("stop.fill", 9, t.SysRed, FontWeights.Bold), ultra ? null : V.T("Stop", 11, FontWeights.SemiBold, t.SysRed)), V.P(ultra ? 7 : 8, 4), t.Op(t.SysRed, 0.12), 6), _app.StopExecution);
                    run.ToolTip = "Stop Execution (Ctrl+.)";
                }
                var build = V.Button(V.Box(V.H(4, Sym.Icon("hammer.fill", 9, t.P(0.85), FontWeights.Medium), tight ? null : V.T("Build", 11, FontWeights.Medium, t.P(0.85))), V.P(tight ? 7 : 8, 4), t.P(0.06), 6), _app.BuildProject);
                build.ToolTip = "Build Project (Ctrl+Shift+B)";
                Brush cfg = _app.ConsoleVisible ? t.Accent : t.Secondary;
                var console = V.Button(V.Box(V.H(4, Sym.Icon("terminal", 9, cfg), tight ? null : V.T("Console", 11, FontWeights.Medium, cfg)), V.P(tight ? 7 : 8, 4), _app.ConsoleVisible ? t.A(0.12) : t.P(0.06), 6), _app.ToggleConsole);
                console.ToolTip = "Toggle Terminal / Console (Ctrl+J)";
                row.Children.Add(V.H(tight ? 4 : 5, run, build, PreviewMenu(tight), console));
            }

            // 3-Surface Switcher (macOS v2.5.50 parity): Agent | Work | Editor | More Mode
            bool moreActive = !agentSurface && _app.Mode != EditorMode.Code;
            bool isWork = agentSurface && _app.IsWorkMode;
            bool isAgent = agentSurface && !_app.IsWorkMode;
            var seg = V.H(2,
                Tab("brain", ultra ? null : "Agent", isAgent, compact, () => _app.SwitchToAgentWorkspace("code"), "Agent Mode — Autonomous Coding & Engineering"),
                Tab("briefcase", ultra ? null : "Work", isWork, compact, () => _app.SwitchToAgentWorkspace("work"), "Work Mode — Official Documents, Research & Operations"),
                Tab("curlybraces", ultra ? null : "Editor", !agentSurface && _app.Mode == EditorMode.Code, compact, () => _app.SwitchToMode(EditorMode.Code), "Code Editor Mode"),
                MoreModeTab(moreActive, compact, ultra));
            // the MicroCode AI edition is Agent-only: no surface / mode switcher (README §0.4)
            if (!DotminiNet.StandaloneAI) row.Children.Add(V.Box(seg, V.P(2), t.P(0.04), 6));

            // trailing: match macOS top bar — when Agent sidebar is visible (Settings & Phone live in sidebar footer),
            // keep top-right clean ([...] Layout Menu + [◨] Inspector) so controls never crowd Windows 11 caption buttons.
            bool sidebarHasFooter = agentSurface && _app.SidebarVisible;
            var trailing = V.H(compact ? 4 : 6);
            if (!sidebarHasFooter)
            {
                bool phoneOn = PhoneCompanionService.Shared.IsEnabled;
                var phoneContent = V.H(3, Sym.Icon("iphone.radiowaves.left.and.right", 11.5, phoneOn ? t.SysGreen : t.Secondary));
                if (phoneOn) phoneContent.Children.Add(V.Dot(5, t.SysGreen));
                var phoneBtn = V.Button(V.Size(V.Box(phoneContent, V.P(4, 0), phoneOn ? t.Op(t.SysGreen, 0.12) : Brushes.Transparent, 5, phoneOn ? t.Op(t.SysGreen, 0.28) : Brushes.Transparent, 0.8), phoneOn ? 34 : 26, 26), () => SettingsWindow.Show(_app, 11));
                phoneBtn.ToolTip = phoneOn ? "Mobile Connect 2.0 (Active) — Click to view QR & devices" : "Connect with Phone (Mobile Connect 2.0)";
                trailing.Children.Add(phoneBtn);
            }
            var dots = V.Button(V.Size(new Grid { Children = { Sym.Icon("ellipsis", 12, t.Secondary, FontWeights.Medium) } }, 26, 26), null);
            dots.ToolTip = "Tools & Layout";
            dots.MenuAlignRight = true;
            dots.MenuItems = LayoutMenu;
            trailing.Children.Add(dots);
            bool rightOpen = _app.AgenticContextVisible || _app.ShowingPreviewView;
            var insp = V.Button(V.Size(V.Box(Sym.Icon("sidebar.right", 12, rightOpen ? t.Primary : t.Secondary), V.P(0), rightOpen ? t.P(0.11) : Brushes.Transparent, 5, rightOpen ? t.P(0.16) : Brushes.Transparent, 0.8), 28, 26), _app.ToggleAgenticContext);
            insp.ToolTip = "Toggle Preview & Context Inspector (Ctrl+I)";
            trailing.Children.Add(insp);
            if (!sidebarHasFooter)
            {
                var gear = V.Button(V.Size(new Grid { Children = { Sym.Icon("gearshape", 12, t.Secondary) } }, 28, 26), () => SettingsWindow.Show(_app));
                gear.ToolTip = "Settings (Ctrl+,)";
                trailing.Children.Add(gear);
            }
            row.Children.Add(trailing);
            // Leave 148px on the right for the native Windows 11 caption buttons (— □ ✕)
            outer.Children.Add(V.Flex(V.Box(row, V.P(0, 0, 148, 0), null, 0)));
            Child = outer;
        }

        Btn SidebarToggle()
        {
            var t = Theme.Current;
            var icon = Sym.Icon("sidebar.left", 13, t.Primary, FontWeights.Medium);
            var box = V.Size(V.Box(icon, V.P(0), Brushes.Transparent, 6, Brushes.Transparent, 1), 28, 26);
            var b = V.Button(box, _app.ToggleSidebar);
            b.ToolTip = _app.SidebarVisible ? "Hide Sidebar (Ctrl+B)" : "Show Sidebar (Ctrl+B)";
            Action<Btn> st = x =>
            {
                bool vis = _app.SidebarVisible;
                icon.SetBrush(x.IsHover ? t.Primary : (vis ? t.P(0.8) : t.Secondary));
                box.Background = x.IsHover ? t.P(0.1) : (vis ? Brushes.Transparent : t.P(0.08));
                box.BorderBrush = x.IsHover ? t.P(0.18) : (vis ? Brushes.Transparent : t.P(0.12));
            };
            b.OnState = st; st(b);
            return b;
        }

        UIElement Breadcrumb(bool detail, double maxW, bool agent)
        {
            var t = Theme.Current;
            string project = _app.WorkspaceFolder != null ? System.IO.Path.GetFileName(_app.WorkspaceFolder.TrimEnd('\\')) : "MicroCode";
            var s = V.H(5, Sym.Icon("folder", 11, t.Secondary), V.Shrink(V.T(project, 12, FontWeights.SemiBold, t.Primary)));
            if (detail)
            {
                s.Children.Add(V.T("/", 11, FontWeights.Normal, t.S(0.6)));
                string d = agent ? AgentStore.ActiveTitle() : (_app.CurrentFile != null ? _app.CurrentFile.Name : (_app.Mode == EditorMode.Code ? "Editor" : EditorModeInfo.DisplayName(_app.Mode)));
                s.Children.Add(V.Shrink(V.T(d, 12, FontWeights.Medium, t.P(0.85))));
            }
            s.MaxWidth = maxW;
            return s;
        }

        UIElement Tab(string icon, string label, bool active, bool compact, Action act, string tip)
        {
            var t = Theme.Current;
            Brush fg = active ? t.Primary : t.Secondary;
            var b = V.Button(V.Box(V.H(4, Sym.Icon(icon, 10, fg), label == null ? null : V.T(label, 11, active ? FontWeights.SemiBold : FontWeights.Medium, fg)), V.P(compact ? 7 : 10, 4), active ? t.P(0.1) : Brushes.Transparent, 5), act);
            b.ToolTip = tip;
            return b;
        }

        UIElement MoreModeTab(bool active, bool compact, bool ultra)
        {
            var t = Theme.Current;
            Brush fg = active ? t.Primary : t.Secondary;
            var h = V.H(3, Sym.Icon("square.grid.2x2", 10, fg));
            if (!ultra && (active || !compact)) h.Children.Add(V.T(active ? EditorModeInfo.DisplayName(_app.Mode) : "More Mode", 11, active ? FontWeights.SemiBold : FontWeights.Medium, fg));
            h.Children.Add(Sym.Icon("chevron.down", 7, fg, FontWeights.Bold));
            var b = V.Button(V.Box(h, V.P(compact ? 7 : 10, 4), active ? t.P(0.1) : Brushes.Transparent, 5), null);
            b.ToolTip = "More Modes (Playground, Notebook, Science, SSH, Browser, IoT, API)";
            b.MenuItems = () => new List<MenuItemSpec>
            {
                MenuItemSpec.Item("Playground Mode", null, () => _app.SwitchToMode(EditorMode.Playground)),
                MenuItemSpec.Item("Cell Mode (Notebook)", null, () => _app.SwitchToMode(EditorMode.Notebook)),
                MenuItemSpec.Item("SSH Remote Browser", null, () => _app.SwitchToMode(EditorMode.RemoteX)),
                MenuItemSpec.Item("Science Mode", null, () => _app.SwitchToMode(EditorMode.Science)),
                MenuItemSpec.Item("Scenario Studio", null, () => _app.SwitchToMode(EditorMode.Scenario)),
                MenuItemSpec.Item("IDE Web Browser", null, () => _app.SwitchToMode(EditorMode.Browser)),
                MenuItemSpec.Item("Embed & IoT Studio", null, () => _app.SwitchToMode(EditorMode.Embedded)),
                MenuItemSpec.Item("API Studio", null, () => _app.SwitchToMode(EditorMode.ApiClient)),
                MenuItemSpec.Item("Extension Studio", null, () => _app.SwitchToMode(EditorMode.Extensions))
            };
            return b;
        }

        /// <summary>DevicePreviewHeaderMenu: "Preview" shows or hides the Preview pane; the chevron opens the device menu.</summary>
        UIElement PreviewMenu(bool iconOnly)
        {
            var t = Theme.Current;
            bool showing = _app.AgenticContextVisible && PreviewDock.Tab == "preview";
            var active = PreviewDock.Active;
            string icon = active != null && active.Kind == "android" ? "candybarphone" : active != null && active.Kind == "ios" ? "iphone" : "rectangle.split.2x1";
            var h = V.H(4, Sym.Icon(icon, 10, showing ? t.Accent : t.Secondary));
            if (!iconOnly) h.Children.Add(V.T("Preview", 11, showing ? FontWeights.SemiBold : FontWeights.Medium, showing ? t.Primary : t.Secondary));
            var toggle = V.Button(V.Box(h, new Thickness(8, 4, 2, 4), Brushes.Transparent, 5), () =>
            {
                if (showing) { _app.AgenticContextVisible = false; _app.Notify("inspector"); }
                else PreviewDock.SelectTab("preview");
            });
            toggle.ToolTip = showing ? "Hide Simulator / Preview" : "Show Simulator / Preview";
            var chevron = V.Button(V.Box(Sym.Icon("chevron.down", 7, t.Secondary, FontWeights.SemiBold), new Thickness(2, 4, 6, 4), Brushes.Transparent, 5), null);
            chevron.ToolTip = "Live Multi-Platform Preview (Web, iOS Simulator, Android Emulator & USB Devices)";
            chevron.MenuItems = () =>
            {
                var items = new List<MenuItemSpec>
                {
                    MenuItemSpec.Header("Live Preview"),
                    MenuItemSpec.Item("WebApp Preview (Localhost)", "globe", () => PreviewDock.SelectStandard("web")),
                    MenuItemSpec.Item("WebApp in iPhone Frame", "iphone", () => { WebAppPreview.Shared.Open(null, "iphone"); PreviewDock.SelectStandard("web"); }),
                    MenuItemSpec.Item("WebApp in iPad Frame", "ipad", () => { WebAppPreview.Shared.Open(null, "ipad"); PreviewDock.SelectStandard("web"); }),
                    MenuItemSpec.Item("WebApp on MacBook", "laptopcomputer", () => { WebAppPreview.Shared.Open(null, "macbook"); PreviewDock.SelectStandard("web"); }),
                    MenuItemSpec.Sep(),
                    MenuItemSpec.Item("Android Emulator & USB Devices", "candybarphone", () => PreviewDock.SelectStandard("android")),
                    MenuItemSpec.Item("iOS Simulator", "iphone", () => PreviewDock.SelectStandard("ios")),
                    MenuItemSpec.Sep(),
                    MenuItemSpec.Item("Open File to Preview…", "doc.badge.plus", () =>
                    {
                        var dlg = new Microsoft.Win32.OpenFileDialog { Title = "Open File to Preview", InitialDirectory = _app.WorkspaceFolder ?? "" };
                        if (dlg.ShowDialog() == true) PreviewDock.OpenFile(dlg.FileName);
                    })
                };
                if (showing) { items.Add(MenuItemSpec.Sep()); items.Add(MenuItemSpec.Item("Close Preview", "xmark", () => { _app.AgenticContextVisible = false; _app.Notify("inspector"); })); }
                return items;
            };
            var pill = V.Box(V.H(0, toggle, chevron), V.P(0), showing ? t.A(0.12) : t.P(0.06), 5);
            return pill;
        }

        UIElement AgentModePills(bool veryCompact)
        {
            var t = Theme.Current;
            var bar = AgentStore.Bar;
            Func<string, string, bool, Action, bool, UIElement> pillDot = (label, icon, active, act, dot) =>
            {
                Brush fg = active ? t.Primary : t.Secondary;
                UIElement c = veryCompact ? (UIElement)Sym.Icon(icon, 10, fg) : V.T(label, 11, active ? FontWeights.SemiBold : FontWeights.Medium, fg);
                var row = V.H(4, c);
                if (dot) row.Children.Add(V.Dot(5, Theme.B(Color.FromRgb(255, 159, 10))));
                var b = V.Button(V.Box(row, V.P(veryCompact ? 6 : 8, 4), active ? t.P(0.10) : Brushes.Transparent, 5), act);
                b.ToolTip = label;
                return b;
            };
            Func<string, string, bool, Action, UIElement> pill = (label, icon, active, act) => pillDot(label, icon, active, act, false);
            bool plan = bar.PlanMode, task = bar.TaskMode && bar.TaskTab == 0, chat = bar.ChatActive;
            var more = V.H(3);
            more.Children.Add(veryCompact && !bar.SecondaryMode ? (UIElement)Sym.Icon("square.grid.2x2", 9.5, t.Secondary) : V.T(bar.SecondaryMode ? bar.SecondaryLabel : "More", 11, bar.SecondaryMode ? FontWeights.SemiBold : FontWeights.Medium, bar.SecondaryMode ? t.Primary : t.Secondary));
            more.Children.Add(Sym.Icon("chevron.down", 7, bar.SecondaryMode ? t.Primary : t.Secondary, FontWeights.Bold));
            var moreBtn = V.Button(V.Box(more, V.P(veryCompact ? 6 : 7, 4), bar.SecondaryMode ? t.P(0.10) : Brushes.Transparent, 5), null);
            moreBtn.ToolTip = "Walkthrough, Cells, Logs, Cost & Advanced Tools";
            moreBtn.MenuItems = () => new List<MenuItemSpec>
            {
                MenuItemSpec.Item("Walkthrough Summary", "doc.text.magnifyingglass", () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.SelectWalkthrough(); }),
                MenuItemSpec.Item("Interactive Notebook Cells", "square.grid.2x2", () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.SelectCells(); }),
                MenuItemSpec.Sep(),
                MenuItemSpec.Item("Token & Cost Usage", "chart.bar.xaxis", () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.SelectTaskTab(4); }),
                MenuItemSpec.Item("Diagnostic Logs", "terminal", () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.SelectTaskTab(3); }),
                MenuItemSpec.Sep(),
                MenuItemSpec.Header("Advanced & Experimental"),
                MenuItemSpec.Item("Audit Log (Flight Recorder)", "shield.checkered", () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.SelectTaskTab(5); }),
                MenuItemSpec.Item("Consensus Engine", "checkmark.shield", () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.SelectTaskTab(6); })
            };
            var h = V.H(2,
                pill("Chat", "bubble.left.and.bubble.right", chat, () => AgentStore.SelectChat()),
                pillDot("Plan", "list.bullet.clipboard", plan, () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.TogglePlan(); }, AgentStore.PlanPending),
                pill("Task", "checklist", task, () => { _app.SwitchToMode(EditorMode.AIAgent); AgentStore.SelectTask(); }),
                moreBtn);
            return V.Box(h, V.P(2), t.P(0.04), 6);
        }

        UIElement ActionsMenu(bool compact)
        {
            var t = Theme.Current;
            var h = V.H(3, Sym.Icon("slider.horizontal.3", 10, t.P(0.85)));
            if (!compact) { h.Children.Add(V.T("Actions", 11, FontWeights.Medium, t.P(0.85))); h.Children.Add(Sym.Icon("chevron.down", 7, t.P(0.85), FontWeights.SemiBold)); }
            var b = V.Button(V.Box(h, V.P(7, 4), t.P(0.06), 6), null);
            b.ToolTip = "Agent Actions (External Agents, Rules & MCP, Team, .ARX Capsule, Clear Chat)";
            b.MenuItems = () => new List<MenuItemSpec>
            {
                MenuItemSpec.Header("Agents, Rules & MCP"),
                MenuItemSpec.Item("Connect External Agents (1-Click)…", "link.badge.plus", () => AgentConnectionsWindow.Show(_app)),
                MenuItemSpec.Item("Rules, MCP & Context Settings…", "slider.horizontal.3", () => AgentEcosystemWindow.Show(_app, 1)),
                MenuItemSpec.Item("SubAgent Monitor…", "cpu", () => SubAgentMonitorWindow.Show()),
                MenuItemSpec.Item("Team Tasks…", "checklist", () => AgentStore.SelectTask()),
                MenuItemSpec.Item("Configure Team Collaboration…", "person.2", () => SettingsWindow.Show(_app, 12)),
                MenuItemSpec.Sep(),
                MenuItemSpec.Item("Index Project (Repo Map)", "database", () =>
                {
                    if (_app.WorkspaceFolder == null) { MessageBox.Show("Open a folder first to index its symbols.", "MicroCode"); return; }
                    string ws = _app.WorkspaceFolder;
                    System.Threading.Tasks.Task.Run(() =>
                    {
                        string map = RepoMapService.BuildRepoMap(ws, 8000);
                        Dispatcher.BeginInvoke(new Action(() =>
                            MessageBox.Show("Indexed workspace symbols:\n\n" + (map.Length > 1200 ? map.Substring(0, 1200) + "…" : map), "Index Project")));
                    });
                }),
                MenuItemSpec.Sep(),
                MenuItemSpec.Item("Export .ARX Capsule…", "shippingbox.and.arrow.backward", () => MainWindow.ExportArxCapsule(_app)),
                MenuItemSpec.Item("Import .ARX Capsule…", "shippingbox", () => MainWindow.ImportArxCapsule(_app)),
                MenuItemSpec.Sep(),
                MenuItemSpec.Item("Undo Last", "arrow.uturn.backward", () => _app.Notify("agent:undoLast")),
                new MenuItemSpec { Title = "Clear Chat", Icon = "trash", Destructive = true, Action = () => _app.Notify("agent:clear") }
            };
            return b;
        }

        List<MenuItemSpec> LayoutMenu()
        {
            if (DotminiNet.StandaloneAI)
                return new List<MenuItemSpec>
                {
                    MenuItemSpec.Header("Agents"),
                    MenuItemSpec.Item("SubAgent Monitor…", "cpu", () => SubAgentMonitorWindow.Show()),
                    MenuItemSpec.Item("Agent & Ecosystem Settings…", "slider.horizontal.3", () => AgentEcosystemWindow.Show(_app, 0)),
                    MenuItemSpec.Header("Window & Panels"),
                    MenuItemSpec.Item(_app.AgenticContextVisible ? "Hide Context Inspector" : "Show Context Inspector (Ctrl+I)", "sidebar.right", _app.ToggleAgenticContext),
                    MenuItemSpec.Item("Connect with Phone (QR)…", "qrcode", () => SettingsWindow.Show(_app, 11))
                };
            return new List<MenuItemSpec>
            {
                MenuItemSpec.Header("Developer Tools"),
                new MenuItemSpec { Title = "Run Code", Icon = "play.fill", Shortcut = Keymap.Display("code.run"), Action = _app.RunCode },
                new MenuItemSpec { Title = "Build Project", Icon = "hammer.fill", Shortcut = Keymap.Display("code.build"), Action = _app.BuildProject },
                new MenuItemSpec { Title = _app.ConsoleVisible ? "Hide Terminal / Console" : "Show Terminal / Console", Icon = "terminal.fill", Shortcut = Keymap.Display("view.console"), Action = _app.ToggleConsole },
                MenuItemSpec.Item("Runtime Manager…", "shippingbox", () => RuntimeManagerWindow.Show()),
                MenuItemSpec.Header("Specialized Studios"),
                MenuItemSpec.Item("Database Studio", "server.rack", () => ModeViews.ShowStudio("Database Studio")),
                MenuItemSpec.Item("API Studio", "network", () => _app.SwitchToMode(EditorMode.ApiClient)),
                MenuItemSpec.Item("Container Studio", "shippingbox.fill", () => ModeViews.ShowStudio("Container Studio")),
                MenuItemSpec.Item("CI/CD Pipelines", "checklist", () => ModeViews.ShowStudio("CI/CD Pipelines")),
                MenuItemSpec.Item("Realtime Collaboration", "person.2.fill", () => CollabView.ShowWindow()),
                MenuItemSpec.Header("Window & Panels"),
                MenuItemSpec.Item(_app.AgenticContextVisible ? "Hide Context Inspector" : "Show Context Inspector (Ctrl+I)", "sidebar.right", _app.ToggleAgenticContext),
                MenuItemSpec.Item("Connect with Phone (QR)…", "qrcode", () => SettingsWindow.Show(_app, 11))
            };
        }
    }

    // MARK: - Native Windows 11 top-right window caption buttons (Minimize / Maximize-Restore / Close)
    public class TrafficLights : Grid
    {
        readonly Window _win;
        readonly Border[] _btns = new Border[3];
        readonly System.Windows.Shapes.Path[] _glyphs = new System.Windows.Shapes.Path[3];
        int _pressedIdx = -1;

        public TrafficLights(Window win, AppState app)
        {
            _win = win;
            HorizontalAlignment = HorizontalAlignment.Right;
            VerticalAlignment = VerticalAlignment.Top;
            Width = 138;
            Height = 36;
            Background = Brushes.Transparent;
            WindowChrome.SetIsHitTestVisibleInChrome(this, true);

            for (int i = 0; i < 3; i++) ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(46) });
            var tips = new[] { "Minimize", "Maximize", "Close" };
            for (int i = 0; i < 3; i++)
            {
                int idx = i;
                var glyph = new System.Windows.Shapes.Path
                {
                    StrokeThickness = 1.0,
                    Width = 10, Height = 10,
                    Stretch = Stretch.None,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    VerticalAlignment = VerticalAlignment.Center,
                    SnapsToDevicePixels = true
                };
                var b = new Border
                {
                    Background = Brushes.Transparent,
                    Child = glyph,
                    ToolTip = tips[i],
                    Cursor = Cursors.Arrow
                };
                Grid.SetColumn(b, i);
                b.MouseEnter += delegate { ApplyHover(idx, true); };
                b.MouseLeave += delegate { ApplyHover(idx, false); };
                b.MouseLeftButtonDown += delegate(object s, MouseButtonEventArgs e)
                {
                    _pressedIdx = idx;
                    b.CaptureMouse();
                    e.Handled = true;
                };
                b.MouseLeftButtonUp += delegate(object s, MouseButtonEventArgs e)
                {
                    bool fire = _pressedIdx == idx;
                    _pressedIdx = -1;
                    if (b.IsMouseCaptured) b.ReleaseMouseCapture();
                    var pos = e.GetPosition(b);
                    bool inside = pos.X >= 0 && pos.Y >= 0 && pos.X <= b.ActualWidth && pos.Y <= b.ActualHeight;
                    if (!fire || !inside) { ApplyHover(idx, inside); return; }
                    if (idx == 0) _win.WindowState = WindowState.Minimized;
                    else if (idx == 1) _win.WindowState = _win.WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
                    else _win.Close();
                };
                b.LostMouseCapture += delegate { if (_pressedIdx == idx) { _pressedIdx = -1; ApplyHover(idx, b.IsMouseOver); } };
                _btns[i] = b;
                _glyphs[i] = glyph;
                Children.Add(b);
            }
            _win.StateChanged += delegate { Update(); };
            _win.Activated += delegate { Update(); };
            _win.Deactivated += delegate { Update(); };
            app.Changed += w => { if (w == "theme" || w == "lights") Update(); };
            Update();
        }

        public void SetLeadingContextWelcome(bool welcome) { Update(); }

        void ApplyHover(int idx, bool hover)
        {
            var t = Theme.Current;
            if (idx == 2)
            {
                _btns[idx].Background = hover ? Theme.B(Theme.Rgb(196, 43, 28)) : Brushes.Transparent;
                _glyphs[idx].Stroke = hover ? Brushes.White : (_win.IsActive ? t.Primary : t.Secondary);
            }
            else
            {
                _btns[idx].Background = hover ? t.P(0.10) : Brushes.Transparent;
                _glyphs[idx].Stroke = hover ? t.Primary : (_win.IsActive ? t.Primary : t.Secondary);
            }
        }

        void Update()
        {
            var t = Theme.Current;
            bool max = _win.WindowState == WindowState.Maximized;
            _glyphs[0].Data = Geometry.Parse("M 0,5 L 10,5");
            _glyphs[1].Data = Geometry.Parse(max ? "M 2,0 L 10,0 L 10,8 L 8,8 M 0,2 L 8,2 L 8,10 L 0,10 Z" : "M 0.5,0.5 L 9.5,0.5 L 9.5,9.5 L 0.5,9.5 Z");
            _glyphs[2].Data = Geometry.Parse("M 0.5,0.5 L 9.5,9.5 M 9.5,0.5 L 0.5,9.5");
            _btns[1].ToolTip = max ? "Restore Down" : "Maximize";
            var stroke = _win.IsActive ? t.Primary : t.Secondary;
            for (int i = 0; i < 3; i++)
            {
                _btns[i].Background = Brushes.Transparent;
                _glyphs[i].Stroke = stroke;
            }
        }
    }

    // MARK: - Menu bar (revealed with Alt, Windows convention for apps without an in-window menu)
    public class MenuStrip : Border
    {
        readonly MainWindow _win;
        public MenuStrip(MainWindow win, AppState app)
        {
            _win = win;
            VerticalAlignment = VerticalAlignment.Top;
            Margin = new Thickness(0, 0, 138, 0);
            Visibility = Visibility.Collapsed;
            Height = 28;
        }

        public void Toggle() { if (Visibility == Visibility.Visible) Hide(); else Show(); }
        public void Hide() { Visibility = Visibility.Collapsed; }

        public void Show()
        {
            var t = Theme.Current;
            var row = V.H(2, new Border { Width = 8 });
            foreach (var m in _win.Menus())
            {
                var menu = m;
                var b = V.Button(V.Box(V.T(menu.Item1, 13, menu.Item1 == "MicroCode" ? FontWeights.Bold : FontWeights.Normal, t.Primary), V.P(9, 3), Brushes.Transparent, 5), null);
                b.MenuItems = () => { var items = menu.Item2(); return items; };
                b.OnState = x => ((Border)x.Child).Background = x.IsHover ? t.P(0.12) : Brushes.Transparent;
                row.Children.Add(b);
            }
            row.Children.Add(V.Sp());
            row.Children.Add(V.Box(V.T("Esc", 11, FontWeights.Normal, t.Secondary), V.P(10, 0), null, 0));
            Child = row;
            Background = t.ElevatedBackground;
            BorderBrush = t.Separator;
            BorderThickness = new Thickness(0, 0, 0, 1);
            Visibility = Visibility.Visible;
        }
    }
}
