// Settings sheet (theme, editor, window controls, AI providers), keyboard shortcuts cheat sheet, git actions, other mode surfaces.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    /// <summary>Keyboard Shortcuts (screenshot 59): searchable list by category, built from the live keymap.</summary>
    public static class ShortcutsWindow
    {
        public static UIElement Table(string query)
        {
            var t = Theme.Current;
            var list = V.VLead(0); list.Align = Cross.Stretch;
            string q = (query ?? "").Trim().ToLowerInvariant();
            int row = 0;
            foreach (var group in Keymap.Commands.Where(c => !(DotminiNet.StandaloneAI && c.IdeOnly)).GroupBy(c => c.Category))
            {
                var items = group.Where(c => q.Length == 0 || c.Title.ToLowerInvariant().Contains(q) || c.Id.Contains(q) || Keymap.DisplayAll(c.Id).ToLowerInvariant().Contains(q)).ToList();
                if (items.Count == 0) continue;
                list.Children.Add(V.Box(V.T(group.Key.ToUpperInvariant(), 10, FontWeights.Bold, t.Secondary), V.P(12, 12, 12, 4), null, 0));
                foreach (var c in items)
                {
                    string chords = Keymap.DisplayAll(c.Id);
                    var keys = V.H(4);
                    if (chords.Length == 0) keys.Children.Add(V.T("—", 11.5, FontWeights.Normal, t.Tertiary));
                    else foreach (var ch in chords.Split(new[] { " / " }, StringSplitOptions.None)) keys.Children.Add(V.Box(V.Mono(ch, 11.5, FontWeights.Medium, t.P(0.9)), V.P(7, 2), t.P(0.08), 5));
                    list.Children.Add(V.Self(V.Box(V.H(10, V.T(c.Title, 12.5, FontWeights.Normal, t.Primary), V.Sp(), keys), V.P(12, 7), row++ % 2 == 0 ? t.P(0.02) : Brushes.Transparent, 6), Cross.Stretch));
                }
            }
            if (row == 0) list.Children.Add(V.Box(V.T("No shortcuts match \"" + query + "\"", 12, FontWeights.Normal, t.Secondary), V.P(12), null, 0));
            return list;
        }

        public static void Show()
        {
            if (_open != null) { _open.Activate(); return; }
            var t = Theme.Current;
            var w = new SheetWindow("Keyboard Shortcuts", 560, 680);
            _open = w;
            w.Closed += delegate { _open = null; };
            TextBox box;
            var search = StudioUi.InputBox("Search shortcuts", "", 200, out box);
            var host = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
            Action render = () => host.Content = V.Box(Table(box.Text), V.P(10, 4, 10, 18), null, 0);
            box.TextChanged += delegate { render(); };
            render();
            int count = Keymap.Commands.Count(c => !(DotminiNet.StandaloneAI && c.IdeOnly) && Keymap.For(c.Id).Count > 0);
            w.SetHeader("command", "Keyboard Shortcuts", count + " shortcuts · edit keymap.json to remap", search,
                SheetWindow.Pill("Open Keymap File", "doc.text", t.P(0.08), t.Primary, () => { w.Close(); AppState.Shared.LoadFile(Keymap.EnsureFile()); }));
            List<string> errs;
            lock (Keymap.LoadErrors) errs = new List<string>(Keymap.LoadErrors);
            if (errs.Count > 0) w.SetFooter(V.Wrap(V.T("keymap.json: " + string.Join(" · ", errs), 11, FontWeights.Normal, t.SysOrange), TextAlignment.Left));
            w.SetBody(host);
            w.Loaded += delegate { box.Focus(); };
            w.Show();
        }
        static Window _open;
    }

    public static class GitActions
    {
        public static void Run(AppState app, string args)
        {
            if (app.WorkspaceFolder == null) return;
            string ws = app.WorkspaceFolder;
            app.ConsoleOutput = "$ git " + args + "\nRunning…\n";
            app.ConsoleVisible = true; app.SelectedConsoleTab = 0;
            app.Notify("console"); app.Notify("consoleOutput");
            System.Threading.Tasks.Task.Run(() =>
            {
                string output = StudioProcess.Run("git", args, ws, 15000, null).Combined;
                var cur = Application.Current;
                Action apply = () =>
                {
                    app.ConsoleOutput = "$ git " + args + "\n" + output + "\n";
                    app.Notify("consoleOutput");
                };
                if (cur != null) cur.Dispatcher.BeginInvoke(apply);
                else apply();
            });
        }

        public static void Commit(AppState app) { CommitSheet.Show(app); }
    }
}
