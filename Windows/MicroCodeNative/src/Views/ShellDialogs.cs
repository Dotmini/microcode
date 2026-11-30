// Window-shell pieces shared by the main window: the pane splitter look (DraggableSplitView.swift), the quit-while-AI-runs
// dialog (MicroCodeApp.swift applicationShouldTerminate, Thai copy) and a small themed sheet window used by the new screens.
using System;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shell;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    /// <summary>README §1.1 splitters: 6 px hit zone, invisible at rest (or a hairline), on hover/drag an accent 0.12 wash,
    /// a 1.5 px accent line and a 3×32 grip pill.</summary>
    public static class PaneSplitter
    {
        public static void Decorate(Border grip, HorizontalAlignment lineAlign, Brush restLine)
        {
            var t = Theme.Current;
            var line = new Border { Width = 1, Background = restLine ?? Brushes.Transparent, HorizontalAlignment = lineAlign };
            var pill = new Border { Width = 3, Height = 32, CornerRadius = new CornerRadius(1.5), Background = t.Accent, Opacity = 0, VerticalAlignment = VerticalAlignment.Center, HorizontalAlignment = HorizontalAlignment.Center };
            var g = new Grid();
            g.Children.Add(line);
            g.Children.Add(pill);
            grip.Child = g;
            grip.Background = Brushes.Transparent;
            Action<bool> st = on =>
            {
                grip.Background = on ? t.A(0.12) : (Brush)Brushes.Transparent;
                line.Background = on ? t.Accent : (restLine ?? Brushes.Transparent);
                line.Width = on ? 1.5 : 1;
                pill.Opacity = on ? 1 : 0;
            };
            grip.MouseEnter += delegate { st(true); };
            grip.MouseLeave += delegate { if (!grip.IsMouseCaptured) st(false); };
            grip.LostMouseCapture += delegate { if (!grip.IsMouseOver) st(false); };
        }
    }

    /// <summary>A themed tool window with a 52 px title row (icon, title, subtitle, trailing controls) and a body.</summary>
    public class SheetWindow : Window
    {
        readonly Border _head = new Border(), _body = new Border(), _foot = new Border();

        public SheetWindow(string title, double width, double height)
        {
            var t = Theme.Current;
            Title = title;
            Width = width; Height = height;
            MinWidth = Math.Min(width, 420); MinHeight = Math.Min(height, 320);
            FontFamily = UIFonts.UI;
            UseLayoutRounding = true;
            ShowInTaskbar = false;
            Background = t.WorkspaceBackground;
            var owner = Application.Current != null ? Application.Current.MainWindow : null;
            if (owner != null && owner.IsVisible && owner != this) { Owner = owner; WindowStartupLocation = WindowStartupLocation.CenterOwner; }
            else WindowStartupLocation = WindowStartupLocation.CenterScreen;
            TextOptions.SetTextFormattingMode(this, TextFormattingMode.Display);
            SourceInitialized += delegate { Native.StyleWindow(this, t.IsDark); };
            var root = new Grid();
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1) });
            root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
            root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            root.Children.Add(_head);
            var div = V.Line(t.Op(t.Separator, 0.6), true); Grid.SetRow(div, 1); root.Children.Add(div);
            Grid.SetRow(_body, 2); root.Children.Add(_body);
            Grid.SetRow(_foot, 3); root.Children.Add(_foot);
            Content = root;
            PreviewKeyDown += delegate(object s, KeyEventArgs e) { if (e.Key == Key.Escape) { Close(); e.Handled = true; } };
        }

        public void SetHeader(string icon, string title, string subtitle, params UIElement[] trailing)
        {
            var t = Theme.Current;
            var row = V.H(10, Sym.Icon(icon, 14, t.Accent, FontWeights.SemiBold),
                V.VLead(1, V.T(title, 13.5, FontWeights.SemiBold, t.Primary), string.IsNullOrEmpty(subtitle) ? null : V.T(subtitle, 10.5, FontWeights.Normal, t.Secondary)), V.Sp());
            if (trailing != null) foreach (var c in trailing) if (c != null) row.Children.Add(c);
            _head.Child = V.Box(row, V.P(16, 12), t.WorkspaceBackground, 0);
        }

        public void SetBody(UIElement body) { _body.Child = body; }

        public void SetFooter(UIElement footer)
        {
            var t = Theme.Current;
            _foot.Child = footer == null ? null : V.Box(footer, V.P(16, 10), t.PanelBackground, 0, t.Op(t.Separator, 0.6), 0);
            if (footer != null) _foot.BorderBrush = t.Op(t.Separator, 0.6);
            _foot.BorderThickness = footer == null ? new Thickness(0) : new Thickness(0, 1, 0, 0);
        }

        /// <summary>Brings an already open window of this kind forward instead of opening a second one.</summary>
        public static bool Reactivate<T>() where T : Window
        {
            if (Application.Current == null) return false;
            foreach (Window w in Application.Current.Windows)
                if (w is T) { if (w.WindowState == WindowState.Minimized) w.WindowState = WindowState.Normal; w.Activate(); return true; }
            return false;
        }

        public static Btn Pill(string label, string icon, Brush bg, Brush fg, Action act)
        {
            var c = icon == null ? (UIElement)V.T(label, 11.5, FontWeights.SemiBold, fg) : V.H(5, Sym.Icon(icon, 10.5, fg), V.T(label, 11.5, FontWeights.SemiBold, fg));
            var b = V.Button(V.Box(c, V.P(10, 5), bg, 6), act);
            b.Cursor = Cursors.Hand;
            return b;
        }
    }

    /// <summary>The macOS quit-confirmation while an AI task runs: 0 continue in background (hide), 1 finish then quit,
    /// 2 save checkpoint &amp; quit now, 3 cancel.</summary>
    public static class QuitWhileRunningDialog
    {
        public static int Ask(Window owner)
        {
            var t = Theme.Current;
            int result = 3;
            var w = new Window
            {
                Title = "MicroCode", Width = 460, SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize,
                WindowStartupLocation = owner != null ? WindowStartupLocation.CenterOwner : WindowStartupLocation.CenterScreen,
                Background = t.ElevatedBackground, ShowInTaskbar = false, FontFamily = UIFonts.UI
            };
            if (owner != null && owner.IsVisible) w.Owner = owner;
            w.SourceInitialized += delegate { Native.StyleWindow(w, t.IsDark); };
            Func<string, int, bool, UIElement> btn = (label, code, primary) =>
            {
                var b = V.Button(V.Box(V.T(label, 12.5, primary ? FontWeights.SemiBold : FontWeights.Medium, primary ? Brushes.White : t.Primary), V.P(14, 8), primary ? t.Accent : t.P(0.08), 7), () => { result = code; w.Close(); });
                b.Cursor = Cursors.Hand;
                ((Border)b.Child).HorizontalAlignment = HorizontalAlignment.Stretch;
                ((TextBlock)((Border)b.Child).Child).HorizontalAlignment = HorizontalAlignment.Center;
                return V.Self(b, Cross.Stretch);
            };
            var body = V.VLead(10,
                V.H(10, Sym.Icon("brain", 22, t.Accent), V.T("AI Agent กำลังทำงานอยู่เบื้องหลัง", 15, FontWeights.Bold, t.Primary)),
                V.Self(V.Wrap(V.T("ขณะนี้ AI กำลังประมวลผลหรือแก้ไขโค้ดอยู่ คุณต้องการซ่อนหน้าต่างเพื่อให้ AI ทำงานต่อเบื้องหลังจนเสร็จแบบไม่ตัดจบ หรือต้องการบันทึก Checkpoint แล้วปิดแอปทันที?", 12, FontWeights.Normal, t.Secondary), TextAlignment.Left), Cross.Stretch),
                new Border { Height = 4 },
                btn("ทำงานต่อเบื้องหลัง (ซ่อนหน้าต่าง)", 0, true),
                btn("ทำจนเสร็จแล้วปิดแอปอัตโนมัติ", 1, false),
                btn("บันทึก Checkpoint แล้วปิดทันที", 2, false),
                btn("ยกเลิก", 3, false));
            body.Align = Cross.Stretch;
            w.Content = V.Box(body, V.P(20), null, 0);
            w.KeyDown += delegate(object s, KeyEventArgs e) { if (e.Key == Key.Escape) { result = 3; w.Close(); } else if (e.Key == Key.Enter) { result = 0; w.Close(); } };
            w.ShowDialog();
            return result;
        }
    }
}
