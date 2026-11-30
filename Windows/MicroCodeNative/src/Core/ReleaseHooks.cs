// Small entry points App.cs / MainWindow.cs call for the release basics (crash prompt, update check, Help menu, file association).
using System;
using System.Collections.Generic;
using System.IO;
using System.Windows;
using System.Windows.Threading;
using MicroCode.UI;
using MicroCode.Views;

namespace MicroCode.Core
{
    public static class ReleaseHooks
    {
        /// <summary>Interactive launches only: once the main window has rendered, offer the previous crash log and start the daily update check.</summary>
        public static void AfterMainWindowShown(Window win)
        {
            if (win == null) return;
            EventHandler once = null;
            once = delegate
            {
                win.ContentRendered -= once;
                CrashReporter.Breadcrumb("main window shown");
                win.Dispatcher.BeginInvoke(new Action(() =>
                {
                    try { CrashReporter.OfferPreviousCrash(win); } catch (Exception ex) { CrashReporter.LogError("crash prompt: " + ex.Message); }
                    try { Updater.ScheduleAutomaticCheck(); } catch (Exception ex) { CrashReporter.LogError("update schedule: " + ex.Message); }
                }), DispatcherPriority.ApplicationIdle);
            };
            win.ContentRendered += once;
        }

        /// <summary>Help menu additions: Check for Updates and the Mac's Diagnostics commands.</summary>
        public static List<MenuItemSpec> HelpMenuItems()
        {
            return new List<MenuItemSpec>
            {
                MenuItemSpec.Item("Check for Updates…", null, () => { var _ = Updater.Check(true); }),
                MenuItemSpec.Sub("Diagnostics", null, new List<MenuItemSpec>
                {
                    MenuItemSpec.Item("Open Crash & Error Logs Folder", null, CrashReporter.OpenLogFolder),
                    MenuItemSpec.Item("Show Latest Crash Report", null, CrashReporter.OpenLatestCrash),
                    MenuItemSpec.Item("Open Breadcrumb Trail", null, CrashReporter.OpenBreadcrumbs),
                    MenuItemSpec.Sep(),
                    MenuItemSpec.Item("Copy Recent Breadcrumbs", null, CrashReporter.CopyRecentBreadcrumbs)
                })
            };
        }

        /// <summary>A .mic / .mcnb passed on the command line (double-click via the installer's file association) opens in Cell Mode.</summary>
        public static bool OpenNotebookFromCommandLine(AppState state, string path)
        {
            if (state == null || string.IsNullOrEmpty(path)) return false;
            string ext = Path.GetExtension(path).ToLowerInvariant();
            if (ext != ".mic" && ext != ".mcnb") return false;
            string full = Path.GetFullPath(path);
            CrashReporter.Breadcrumb("open notebook from command line: " + Path.GetFileName(full));
            state.SwitchToMode(EditorMode.Notebook);
            var app = Application.Current;
            if (app == null) return false;
            app.Dispatcher.BeginInvoke(new Action(() =>
            {
                if (NotebookView.Current != null) NotebookView.Current.OpenNotebook(full);
                else state.LoadFile(full);
            }), DispatcherPriority.ApplicationIdle);
            return true;
        }
    }
}
