// Inline Ctrl+K prompt & review bar of the code editor (WorkspaceEditorAndDebugViews.swift: showInlineCmdK, runInlineCmdKEdit,
// cancelInlineCmdKEdit, the Accept / Reject buttons). The edit runs through the read-only harness limited to silent-approval
// tools (InlineEditPolicy), comes back as a minimal patch (InlineEditEngine) and is applied to the live editor as one undo
// unit, so Ctrl+Z reverts it in one step; Accept saves the file, Reject restores the text from before the first edit.
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;
using MicroCode.Core;
using MicroCode.Editor;
using MicroCode.UI;

namespace MicroCode.Views
{
    public class InlineEditBar : StackPanel
    {
        readonly AppState _app;
        readonly CodeFile _file;
        readonly Func<CodeEditorView> _editor;
        readonly TextBox _prompt;
        readonly Grid _promptField;
        readonly StackPanel _actions = new StackPanel { Orientation = Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
        readonly TextBlock _status, _preview;
        readonly Border _statusBox;
        CancellationTokenSource _cts;
        bool _running;
        string _snapshot;
        CodeEditorView _hooked;

        /// <summary>showInlineCmdK.</summary>
        public bool Open;
        /// <summary>The bar is on screen while it is open or an applied edit awaits Accept / Reject.</summary>
        public bool ShouldShow { get { return Open || _snapshot != null; } }
        public bool HasPendingReview { get { return _snapshot != null; } }
        /// <summary>Raised when the bar appears or disappears (the editor header re-renders).</summary>
        public event Action LayoutChanged;

        public InlineEditBar(AppState app, CodeFile file, Func<CodeEditorView> editor)
        {
            _app = app; _file = file; _editor = editor;
            var t = Theme.Current;
            Orientation = Orientation.Vertical;
            Background = t.A(0.06);
            _promptField = Styles.Field("Describe how to edit " + file.Name + " (e.g., refactor function, add error handling)...", 11.5, t.Primary, t.Secondary, out _prompt);
            _prompt.KeyDown += (s, e) =>
            {
                if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Control) != 0 && _snapshot != null) { Accept(); e.Handled = true; }
                else if (e.Key == Key.Enter) { Run(); e.Handled = true; }
                else if (e.Key == Key.Escape) { if (_snapshot != null) Reject(); else SetOpen(false); e.Handled = true; }
            };
            _prompt.TextChanged += delegate { if (!_running) RenderActions(); };
            var row = V.H(8, Sym.Icon("wand.and.stars", 11, t.Accent, FontWeights.SemiBold), V.Flex(_promptField), _actions);
            Children.Add(V.Self(V.Box(row, V.P(12, 7), null, 0), Cross.Stretch));
            _status = V.T("", 10, FontWeights.Medium, t.Secondary);
            _status.TextWrapping = TextWrapping.Wrap;
            _status.MaxHeight = 30;
            _preview = V.Mono("", 10, FontWeights.Normal, t.S(0.85));
            _preview.TextTrimming = TextTrimming.CharacterEllipsis;
            _preview.MaxHeight = 42;
            var statusCol = V.VLead(3, _status, _preview);
            _statusBox = V.Box(statusCol, V.P(12, 0, 12, 6), null, 0);
            Children.Add(V.Self(_statusBox, Cross.Stretch));
            Children.Add(V.Self(V.Line(t.Separator, true), Cross.Stretch));
            RenderActions();
            RenderStatus("", "");
        }

        /// <summary>Ctrl+K / the header button: toggle the prompt (a pending review keeps the bar on screen).</summary>
        public void Toggle() { SetOpen(!Open); }

        public void SetOpen(bool open)
        {
            bool before = ShouldShow;
            Open = open;
            if (open) FocusPrompt();
            if (before != ShouldShow && LayoutChanged != null) LayoutChanged();
        }

        public void FocusPrompt()
        {
            Dispatcher.BeginInvoke(new Action(() => { _prompt.Focus(); Keyboard.Focus(_prompt); }), DispatcherPriority.Input);
        }

        /// <summary>Accept (Ctrl+Enter) / Reject (Esc) also work from the editor while an edit awaits review.</summary>
        public void HookEditor(CodeEditorView ed)
        {
            if (ed == null || _hooked == ed) return;
            if (_hooked != null) _hooked.Box.PreviewKeyDown -= OnEditorKey;
            _hooked = ed;
            ed.Box.PreviewKeyDown += OnEditorKey;
        }

        void OnEditorKey(object s, KeyEventArgs e)
        {
            if (_snapshot == null) return;
            if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Control) != 0) { Accept(); e.Handled = true; }
            else if (e.Key == Key.Escape && Keyboard.Modifiers == ModifierKeys.None) { Reject(); e.Handled = true; }
        }

        void RenderStatus(string status, string preview)
        {
            _status.Text = status ?? "";
            _preview.Text = preview ?? "";
            _status.Visibility = string.IsNullOrEmpty(status) ? Visibility.Collapsed : Visibility.Visible;
            _preview.Visibility = string.IsNullOrEmpty(preview) ? Visibility.Collapsed : Visibility.Visible;
            _statusBox.Visibility = string.IsNullOrEmpty(status) && string.IsNullOrEmpty(preview) ? Visibility.Collapsed : Visibility.Visible;
        }

        void RenderActions()
        {
            var t = Theme.Current;
            _actions.Children.Clear();
            Action<UIElement> add = e => { var fe = e as FrameworkElement; if (fe != null) fe.Margin = new Thickness(_actions.Children.Count == 0 ? 0 : 8, 0, 0, 0); _actions.Children.Add(e); };
            if (_running)
            {
                add(new Spinner(11, t.Secondary));
                var stop = V.Button(Sym.Icon("stop.fill", 9, t.Secondary, FontWeights.Bold), Cancel);
                stop.ToolTip = "Stop inline edit";
                add(stop);
            }
            else
            {
                bool empty = _prompt.Text.Trim().Length == 0;
                var gen = V.Button(V.Box(V.T("Generate", 10.5, FontWeights.SemiBold, Brushes.White), V.P(10, 4), empty ? t.A(0.45) : t.Accent, 4), Run);
                gen.Opacity = empty ? 0.6 : 1;
                add(gen);
            }
            if (_snapshot != null)
            {
                Color green = Color.FromRgb(52, 199, 89), red = Color.FromRgb(255, 69, 58);
                var accept = V.Button(V.Box(V.H(3, Sym.Icon("checkmark", 9, Theme.B(green), FontWeights.Bold), V.T("Accept (Ctrl+↵)", 10, FontWeights.SemiBold, Theme.B(green))), V.P(8, 4), Theme.B(Theme.WithAlpha(green, 0.14)), 4), Accept);
                accept.ToolTip = "Keep the edit and save the file";
                var reject = V.Button(V.Box(V.H(3, Sym.Icon("arrow.uturn.backward", 9, Theme.B(red), FontWeights.Bold), V.T("Reject (Esc)", 10, FontWeights.SemiBold, Theme.B(red))), V.P(8, 4), Theme.B(Theme.WithAlpha(red, 0.14)), 4), Reject);
                reject.ToolTip = "Restore the text from before the inline edit";
                add(accept); add(reject);
            }
            var close = V.Button(Sym.Icon("xmark", 9.5, t.Secondary, FontWeights.SemiBold), () => SetOpen(false));
            close.ToolTip = "Close";
            add(close);
        }

        /// <summary>The mounted editor of this file, when it is the document on screen.</summary>
        CodeEditorView LiveEditor()
        {
            var ed = _editor != null ? _editor() : null;
            return ed != null && ed.IsLoaded && ed.IsVisible ? ed : null;
        }

        bool IsActiveDocument { get { var cf = _app.CurrentFile; return cf != null && cf.Id == _file.Id && _app.OpenFiles.Any(f => f.Id == _file.Id); } }

        void Cancel()
        {
            if (_cts != null) _cts.Cancel();
            _cts = null;
            _running = false;
            RenderStatus("Stopped.", "");
            RenderActions();
        }

        /// <summary>runInlineCmdKEdit.</summary>
        void Run()
        {
            string instruction = _prompt.Text.Trim();
            if (instruction.Length == 0 || _running || _file.ReadOnly) return;
            if (!AIConfig.IsConfigured) { RenderStatus("Inline edit failed: " + AIClient.NotConnectedText(), ""); return; }
            var ed = LiveEditor();
            string liveText = ed != null ? ed.Box.Text : (_file.Content ?? "");
            int selStart = ed != null ? ed.Box.SelectionStart : 0, selLen = ed != null ? ed.Box.SelectionLength : 0;
            bool firstEdit = _snapshot == null;
            if (_snapshot == null) _snapshot = liveText;
            _running = true;
            RenderStatus(selLen > 0 ? "Editing selection…" : "Preparing patch…", "");
            RenderActions();
            if (firstEdit && LayoutChanged != null && !Open) LayoutChanged();

            var plan = InlineEditEngine.MakePlan(instruction, _file.Path ?? "", _file.Language ?? "", liveText, selStart, selLen);
            var history = new List<ChatMessage> { new ChatMessage { Role = "user", Content = plan.Prompt } };
            var cts = new CancellationTokenSource();
            _cts = cts;
            var disp = Dispatcher;
            var sb = new StringBuilder();
            int contextItems = 0;
            bool uiPending = false;
            DateTime lastUi = DateTime.MinValue;
            Action publish = () =>
            {
                string partial; lock (sb) { partial = sb.ToString(); uiPending = false; }
                if (cts.IsCancellationRequested) return;
                lastUi = DateTime.Now;
                var progress = InlineEditEngine.StreamingPreview(partial);
                RenderStatus(progress.Item1, progress.Item2);
            };
            var cb = new AgentCallbacks
            {
                OnText = d =>
                {
                    bool schedule;
                    lock (sb) { sb.Append(d); schedule = !uiPending; uiPending = true; }
                    if (schedule)
                        disp.BeginInvoke(new Action(() =>
                        {
                            // StreamThrottle: at most ~10 status updates per second
                            int len; lock (sb) len = sb.Length;
                            var wait = StreamThrottle.Interval(len) - (DateTime.Now - lastUi);
                            if (wait > TimeSpan.Zero) { var tm = new DispatcherTimer(DispatcherPriority.Background, disp) { Interval = wait }; tm.Tick += delegate { tm.Stop(); publish(); }; tm.Start(); }
                            else publish();
                        }), DispatcherPriority.Background);
                },
                OnStepStart = st => disp.BeginInvoke(new Action(() => { if (!cts.IsCancellationRequested) RenderStatus("Reading context (" + st.Name + ")…", ""); })),
                OnStep = st => disp.BeginInvoke(new Action(() => { contextItems++; if (!cts.IsCancellationRequested) RenderStatus("Read " + contextItems + " context item(s); writing patch…", ""); }))
                // no Approve callback: anything that would need an approval prompt is refused (silentApprovalOnly)
            };
            bool tools = AgentRunner.AgentModeEnabled && !string.IsNullOrEmpty(_app.WorkspaceFolder);
            Func<string, bool> allow = name => InlineEditPolicy.AllowsTool(name, server => { var c = McpManager.Get(server); return c != null && !c.Spec.IsRemote; }, McpManager.LooksReadOnlyTool);
            Task<AgentResult> work = tools
                ? Task.Run(() => AgentRunner.RunScoped(allow, InlineEditEngine.MaxSteps, history, plan.SystemPrompt, null, cb, cts.Token), cts.Token)
                : Task.Run(() => AgentRunner.Run(history, plan.SystemPrompt, false, true, null, cb, cts.Token), cts.Token);
            work.ContinueWith(task => disp.BeginInvoke(new Action(() => Finish(task, plan, cts))));
        }

        void Finish(Task<AgentResult> task, InlineEditPlan plan, CancellationTokenSource cts)
        {
            if (cts.IsCancellationRequested || task.IsCanceled) return;
            if (_cts == cts) _cts = null;
            _running = false;
            RenderActions();
            if (task.IsFaulted)
            {
                var ex = task.Exception != null ? task.Exception.GetBaseException() : null;
                RenderStatus("Inline edit failed: " + (ex is OperationCanceledException ? "Stopped." : AIException.Describe(ex, AIConfig.Mode == "cloud")), "");
                return;
            }
            // Only patch the file while it is still the document on screen, against its current buffer.
            if (!IsActiveDocument) { RenderStatus("Inline edit not applied: the file is no longer the active editor.", ""); return; }
            var ed = LiveEditor();
            string current = ed != null ? ed.Box.Text : (_file.Content ?? "");
            var result = InlineEditEngine.Changes(task.Result.Text ?? "", plan, current);
            if (!result.Ok) { RenderStatus(result.Error, ""); return; }
            if (ed != null) ApplyToEditor(ed, result.Changes);
            else { _app.UpdateContent(_file, InlineEditEngine.Apply(result.Changes, current)); _app.Notify("content"); }
            RenderStatus("Applied " + result.Changes.Count + " change(s), ~" + InlineEditEngine.ChangedLines(result.Changes) + " line(s). Ctrl+Z undoes it; Accept saves, Reject restores.", "");
        }

        /// <summary>InlineEditEngine.apply(_:to: NSTextView): all changes inside one change block = one undo unit; selects the first result.</summary>
        static void ApplyToEditor(CodeEditorView ed, List<InlineEditChange> changes)
        {
            var box = ed.Box;
            var ascending = changes.OrderBy(c => c.Location).ToList();
            if (ascending.Count == 0 || ascending[ascending.Count - 1].End > box.Text.Length) return;
            box.BeginChange();
            try
            {
                foreach (var c in ascending.AsEnumerable().Reverse())
                {
                    box.Select(c.Location, c.Length);
                    box.SelectedText = c.Replacement;
                }
            }
            finally { box.EndChange(); }
            var first = ascending[0];
            box.Select(first.Location, first.Replacement.Length);
            try { box.ScrollToLine(Math.Max(0, box.GetLineIndexFromCharacterIndex(Math.Min(first.Location, Math.Max(0, box.Text.Length - 1))))); } catch (ArgumentOutOfRangeException) { }
            ed.Focus2();
        }

        /// <summary>Accept: keep the edit and write the file.</summary>
        void Accept()
        {
            if (_snapshot == null) return;
            _snapshot = null;
            RenderStatus("", "");
            Open = false;
            _app.Save(_file);
            RenderActions();
            if (LayoutChanged != null) LayoutChanged();
        }

        /// <summary>Reject: restore the text from before the first inline edit (also one undo step).</summary>
        void Reject()
        {
            var snapshot = _snapshot;
            if (snapshot == null) return;
            if (_running) Cancel();
            _snapshot = null;
            RenderStatus("", "");
            var ed = LiveEditor();
            if (ed != null)
            {
                var change = InlineEditEngine.Minimized(new InlineEditChange(0, ed.Box.Text.Length, snapshot), ed.Box.Text);
                if (change != null) ApplyToEditor(ed, new List<InlineEditChange> { change });
            }
            else { _app.UpdateContent(_file, snapshot); _app.Notify("content"); }
            RenderActions();
            if (!ShouldShow && LayoutChanged != null) LayoutChanged();
        }
    }
}
