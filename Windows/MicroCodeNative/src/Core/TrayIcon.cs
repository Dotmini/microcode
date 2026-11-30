// Notification-area icon (Shell_NotifyIcon) and the taskbar "AI" overlay badge — the Windows counterparts of the macOS
// Dock reopen + NSApp.dockTile.badgeLabel = "AI" used while an AI task keeps running with the window hidden
// (MicroCodeApp.swift applicationShouldHandleReopen / windowShouldClose). No WinForms reference: plain Win32.
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using System.Windows.Media;

namespace MicroCode.Core
{
    public sealed class TrayIcon : IDisposable
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct NOTIFYICONDATA
        {
            public int cbSize;
            public IntPtr hWnd;
            public int uID;
            public int uFlags;
            public int uCallbackMessage;
            public IntPtr hIcon;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string szTip;
            public int dwState;
            public int dwStateMask;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string szInfo;
            public int uTimeoutOrVersion;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)] public string szInfoTitle;
            public int dwInfoFlags;
            public Guid guidItem;
            public IntPtr hBalloonIcon;
        }

        [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode)] static extern bool Shell_NotifyIcon(int msg, ref NOTIFYICONDATA data);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr LoadImage(IntPtr hinst, string name, int type, int cx, int cy, int load);
        [DllImport("user32.dll")] static extern IntPtr LoadIcon(IntPtr hinst, IntPtr name);
        [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr h);
        [DllImport("user32.dll")] static extern IntPtr CreatePopupMenu();
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool AppendMenu(IntPtr menu, int flags, int id, string text);
        [DllImport("user32.dll")] static extern int TrackPopupMenu(IntPtr menu, int flags, int x, int y, int reserved, IntPtr hwnd, IntPtr rect);
        [DllImport("user32.dll")] static extern bool DestroyMenu(IntPtr menu);
        [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT p);
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, int msg, IntPtr w, IntPtr l);

        const int NIM_ADD = 0, NIM_MODIFY = 1, NIM_DELETE = 2;
        const int NIF_MESSAGE = 0x1, NIF_ICON = 0x2, NIF_TIP = 0x4, NIF_INFO = 0x10, NIF_SHOWTIP = 0x80;
        const int CallbackMsg = 0x8001; // WM_APP + 1
        const int WM_LBUTTONUP = 0x0202, WM_LBUTTONDBLCLK = 0x0203, WM_RBUTTONUP = 0x0205, WM_CONTEXTMENU = 0x007B, NIN_BALLOONUSERCLICK = 0x0405;

        HwndSource _sink;
        IntPtr _icon;
        bool _added, _ownsIcon;
        string _tip = "MicroCode";

        /// <summary>Left click, double click or a click on the balloon.</summary>
        public event Action Activated;
        /// <summary>Right-click menu: (title, action); a null title is a separator.</summary>
        public readonly List<Tuple<string, Action>> Menu = new List<Tuple<string, Action>>();

        public bool IsVisible { get { return _added; } }

        void EnsureSink()
        {
            if (_sink != null) return;
            var p = new HwndSourceParameters("MicroCodeTray") { ParentWindow = new IntPtr(-3), WindowStyle = 0, Width = 0, Height = 0 }; // HWND_MESSAGE
            _sink = new HwndSource(p);
            _sink.AddHook(WndProc);
            string ico = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "MicroCode.ico");
            if (File.Exists(ico)) { _icon = LoadImage(IntPtr.Zero, ico, 1, 16, 16, 0x10); _ownsIcon = _icon != IntPtr.Zero; } // IMAGE_ICON, LR_LOADFROMFILE
            if (_icon == IntPtr.Zero) _icon = LoadIcon(IntPtr.Zero, new IntPtr(32512)); // IDI_APPLICATION
        }

        NOTIFYICONDATA Data(int flags)
        {
            var d = new NOTIFYICONDATA();
            d.cbSize = Marshal.SizeOf(typeof(NOTIFYICONDATA));
            d.hWnd = _sink.Handle;
            d.uID = 1;
            d.uFlags = flags;
            d.uCallbackMessage = CallbackMsg;
            d.hIcon = _icon;
            d.szTip = _tip.Length > 127 ? _tip.Substring(0, 127) : _tip;
            d.szInfo = "";
            d.szInfoTitle = "";
            return d;
        }

        public void Show(string tip)
        {
            try
            {
                EnsureSink();
                _tip = tip ?? "MicroCode";
                var d = Data(NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP);
                if (_added) Shell_NotifyIcon(NIM_MODIFY, ref d);
                else _added = Shell_NotifyIcon(NIM_ADD, ref d);
            }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine("tray: " + ex.Message); }
        }

        /// <summary>A Windows toast-style balloon from the tray icon (shown only while the icon is visible).</summary>
        public void Balloon(string title, string text)
        {
            if (!_added) return;
            try
            {
                var d = Data(NIF_INFO);
                d.szInfoTitle = (title ?? "").Length > 63 ? title.Substring(0, 63) : (title ?? "");
                d.szInfo = (text ?? "").Length > 255 ? text.Substring(0, 255) : (text ?? "");
                d.dwInfoFlags = 0x1; // NIIF_INFO
                Shell_NotifyIcon(NIM_MODIFY, ref d);
            }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine("tray balloon: " + ex.Message); }
        }

        public void Hide()
        {
            if (!_added) return;
            try { var d = Data(0); Shell_NotifyIcon(NIM_DELETE, ref d); } catch { }
            _added = false;
        }

        IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg != CallbackMsg) return IntPtr.Zero;
            int ev = lParam.ToInt32() & 0xFFFF;
            if (ev == WM_LBUTTONUP || ev == WM_LBUTTONDBLCLK || ev == NIN_BALLOONUSERCLICK)
            {
                var a = Activated;
                if (a != null) a();
                handled = true;
            }
            else if (ev == WM_RBUTTONUP || ev == WM_CONTEXTMENU)
            {
                ShowMenu(hwnd);
                handled = true;
            }
            return IntPtr.Zero;
        }

        void ShowMenu(IntPtr hwnd)
        {
            if (Menu.Count == 0) return;
            IntPtr m = CreatePopupMenu();
            if (m == IntPtr.Zero) return;
            try
            {
                for (int i = 0; i < Menu.Count; i++)
                    if (Menu[i].Item1 == null) AppendMenu(m, 0x800, 0, null); // MF_SEPARATOR
                    else AppendMenu(m, 0, i + 1, Menu[i].Item1);           // MF_STRING
                POINT p;
                GetCursorPos(out p);
                SetForegroundWindow(hwnd);
                int id = TrackPopupMenu(m, 0x100 | 0x2, p.X, p.Y, 0, hwnd, IntPtr.Zero); // TPM_RETURNCMD | TPM_RIGHTBUTTON
                PostMessage(hwnd, 0, IntPtr.Zero, IntPtr.Zero);
                if (id > 0 && id <= Menu.Count && Menu[id - 1].Item2 != null) Menu[id - 1].Item2();
            }
            finally { DestroyMenu(m); }
        }

        public void Dispose()
        {
            Hide();
            if (_ownsIcon && _icon != IntPtr.Zero) { DestroyIcon(_icon); _icon = IntPtr.Zero; }
            if (_sink != null) { _sink.Dispose(); _sink = null; }
        }
    }

    /// <summary>Taskbar overlay images (TaskbarItemInfo.Overlay), e.g. the "AI" badge while an agent run is active.</summary>
    public static class TaskbarBadge
    {
        static ImageSource _ai;

        public static ImageSource Make(string label)
        {
            var dg = new DrawingGroup();
            using (var dc = dg.Open())
            {
                dc.DrawRoundedRectangle(new SolidColorBrush(Color.FromRgb(255, 59, 48)), new Pen(Brushes.White, 1), new Rect(0.5, 0.5, 15, 15), 4, 4);
#pragma warning disable 618
                var ft = new FormattedText(label, System.Globalization.CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
                    new Typeface(new FontFamily("Segoe UI"), FontStyles.Normal, FontWeights.Bold, FontStretches.Normal), label.Length > 2 ? 6.5 : 8.5, Brushes.White);
#pragma warning restore 618
                dc.DrawText(ft, new Point((16 - ft.Width) / 2, (16 - ft.Height) / 2));
            }
            var img = new DrawingImage(dg);
            img.Freeze();
            return img;
        }

        public static ImageSource AI { get { if (_ai == null) _ai = Make("AI"); return _ai; } }
    }
}
