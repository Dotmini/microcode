// UI Automation for the custom controls: every Btn (the app's Border-based button) is exposed as an invokable Button and every
// SymbolIcon as a named Image, so Narrator and UIA-driven tests (computer-use QA) can find "Settings", "Run", "Toggle Sidebar" ...
// Name order: AutomationProperties.Name > ToolTip text > visible label text > the SF Symbol's label below > "Button".
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Automation.Peers;
using System.Windows.Automation.Provider;
using System.Windows.Controls;
using System.Windows.Media;
using MicroCode.Core;

namespace MicroCode.UI
{
    public static class A11y
    {
        /// <summary>Readable names for the SF Symbols used as icon-only buttons (headers, toolbars, tabs).</summary>
        static readonly Dictionary<string, string> SymbolLabels = new Dictionary<string, string>(StringComparer.Ordinal)
        {
            {"gearshape", "Settings"}, {"gearshape.fill", "Settings"}, {"gear", "Settings"},
            {"plus", "New"}, {"plus.circle", "New"}, {"plus.circle.fill", "New"}, {"plus.square", "New"},
            {"ellipsis", "More"}, {"ellipsis.circle", "More"},
            {"xmark", "Close"}, {"xmark.circle", "Close"}, {"xmark.circle.fill", "Close"},
            {"sidebar.left", "Toggle Sidebar"}, {"sidebar.leading", "Toggle Sidebar"}, {"sidebar.right", "Toggle Preview & Inspector"}, {"sidebar.trailing", "Toggle Preview & Inspector"},
            {"chevron.down", "Show Menu"}, {"chevron.up", "Collapse"}, {"chevron.left", "Back"}, {"chevron.right", "Forward"},
            {"arrow.left", "Back"}, {"arrow.right", "Forward"}, {"arrow.clockwise", "Refresh"}, {"arrow.counterclockwise", "Undo"},
            {"play.fill", "Run"}, {"play", "Run"}, {"play.circle", "Run"}, {"play.circle.fill", "Run"}, {"stop.fill", "Stop"}, {"stop", "Stop"}, {"stop.circle", "Stop"},
            {"pause.fill", "Pause"}, {"hammer.fill", "Build"}, {"hammer", "Build"},
            {"terminal", "Terminal"}, {"terminal.fill", "Terminal"}, {"magnifyingglass", "Search"},
            {"trash", "Delete"}, {"trash.fill", "Delete"}, {"doc.on.doc", "Copy"}, {"doc.on.clipboard", "Paste"},
            {"square.and.arrow.up", "Share"}, {"square.and.arrow.down", "Save"}, {"square.and.pencil", "Edit"}, {"pencil", "Edit"},
            {"folder", "Open Folder"}, {"folder.badge.plus", "New Folder"}, {"doc.badge.plus", "New File"}, {"doc", "File"},
            {"iphone", "Connect with Phone"}, {"iphone.radiowaves.left.and.right", "Connect with Phone"},
            {"paperplane.fill", "Send"}, {"paperplane", "Send"}, {"arrow.up.circle.fill", "Send"}, {"mic", "Dictate"}, {"mic.fill", "Dictate"},
            {"paperclip", "Attach"}, {"photo", "Attach Image"}, {"line.3.horizontal.decrease", "Filter"}, {"slider.horizontal.3", "Options"},
            {"arrow.up.left.and.arrow.down.right", "Expand"}, {"arrow.down.right.and.arrow.up.left", "Collapse"},
            {"sparkles", "AI"}, {"wand.and.stars", "AI Actions"}, {"questionmark.circle", "Help"}, {"info.circle", "Info"},
            {"checkmark", "Accept"}, {"checkmark.circle", "Accept"}, {"checkmark.circle.fill", "Accept"},
            {"bell", "Notifications"}, {"person.crop.circle", "Account"}, {"globe", "Web"}, {"link", "Link"},
            {"chevron.left.forwardslash.chevron.right", "Code"}, {"rectangle.split.3x1", "Layout"}, {"square.split.2x1", "Split Editor"},
        };

        /// <summary>Label for an SF Symbol name: the table above, else the name humanized ("arrow.triangle.branch" -> "Arrow triangle branch").</summary>
        public static string LabelForSymbol(string symbol)
        {
            if (string.IsNullOrEmpty(symbol)) return null;
            string label;
            if (SymbolLabels.TryGetValue(symbol, out label)) return label;
            string s = symbol;
            if (s.EndsWith(".fill", StringComparison.Ordinal)) s = s.Substring(0, s.Length - 5);
            if (SymbolLabels.TryGetValue(s, out label)) return label;
            s = s.Replace('.', ' ').Trim();
            if (s.Length == 0) return null;
            return char.ToUpper(s[0], CultureInfo.InvariantCulture) + s.Substring(1);
        }

        /// <summary>Explicit name for any element (wins over the derived one).</summary>
        public static T Name<T>(T e, string name) where T : DependencyObject
        {
            if (e != null && !string.IsNullOrEmpty(name)) AutomationProperties.SetName(e, name);
            return e;
        }

        /// <summary>Derived accessible name for a custom button.</summary>
        public static string DeriveName(FrameworkElement owner)
        {
            string n = AutomationProperties.GetName(owner);
            if (!string.IsNullOrWhiteSpace(n)) return n;
            var tip = owner.ToolTip as string;
            if (tip == null && owner.ToolTip is TextBlock) tip = ((TextBlock)owner.ToolTip).Text;
            if (!string.IsNullOrWhiteSpace(tip)) return tip.Trim();
            var text = new StringBuilder();
            string symbol = null;
            Collect(owner, text, ref symbol, 0);
            string t = text.ToString().Trim();
            if (t.Length > 0) return t.Length > 120 ? t.Substring(0, 120) : t;
            return LabelForSymbol(symbol);
        }

        static void Collect(DependencyObject d, StringBuilder text, ref string symbol, int depth)
        {
            if (d == null || depth > 12 || text.Length > 160) return;
            var icon = d as SymbolIcon;
            if (icon != null)
            {
                if (symbol == null) symbol = icon.SymbolName;
                return; // the glyph text is a private-use icon-font character, not a label
            }
            var tb = d as TextBlock;
            if (tb != null)
            {
                string s = tb.Text;
                if (!string.IsNullOrWhiteSpace(s) && !IsIconGlyph(s)) { if (text.Length > 0) text.Append(' '); text.Append(s.Trim()); }
                return;
            }
            int n = 0;
            try { n = VisualTreeHelper.GetChildrenCount(d); } catch (Exception) { }
            if (n == 0)
            {
                // not yet in the visual tree: fall back to the logical content
                var border = d as Decorator;
                if (border != null) { Collect(border.Child, text, ref symbol, depth + 1); return; }
                var panel = d as Panel;
                if (panel != null) { foreach (UIElement c in panel.Children) Collect(c, text, ref symbol, depth + 1); return; }
                var cc = d as ContentControl;
                if (cc != null && cc.Content is DependencyObject) { Collect((DependencyObject)cc.Content, text, ref symbol, depth + 1); return; }
                return;
            }
            for (int i = 0; i < n; i++) Collect(VisualTreeHelper.GetChild(d, i), text, ref symbol, depth + 1);
        }

        static bool IsIconGlyph(string s)
        {
            foreach (char c in s) if (!(c >= '' && c <= '') && !char.IsWhiteSpace(c)) return false;
            return true;
        }
    }

    /// <summary>Exposes Btn as a UIA Button with the Invoke pattern (and ExpandCollapse-like behavior through Invoke for menu buttons).</summary>
    public class BtnAutomationPeer : FrameworkElementAutomationPeer, IInvokeProvider
    {
        public BtnAutomationPeer(Btn owner) : base(owner) { }
        Btn B { get { return (Btn)Owner; } }
        protected override string GetClassNameCore() { return "Btn"; }
        protected override AutomationControlType GetAutomationControlTypeCore() { return B.MenuItems != null ? AutomationControlType.MenuItem : AutomationControlType.Button; }
        protected override string GetNameCore() { return A11y.DeriveName(B) ?? "Button"; }
        protected override string GetHelpTextCore()
        {
            string h = base.GetHelpTextCore();
            if (!string.IsNullOrEmpty(h)) return h;
            var tip = B.ToolTip as string;
            return tip != null && tip != GetNameCore() ? tip : "";
        }
        protected override bool IsControlElementCore() { return true; }
        protected override bool IsContentElementCore() { return true; }
        public override object GetPattern(PatternInterface pattern)
        {
            if (pattern == PatternInterface.Invoke) return this;
            return base.GetPattern(pattern);
        }
        void IInvokeProvider.Invoke()
        {
            if (!IsEnabled()) throw new ElementNotEnabledException();
            var b = B;
            b.Dispatcher.BeginInvoke(new Action(b.Fire));
        }
    }

    /// <summary>SymbolIcon is a named Image; its icon-font glyph is hidden from the tree.</summary>
    public class SymbolIconAutomationPeer : FrameworkElementAutomationPeer
    {
        public SymbolIconAutomationPeer(SymbolIcon owner) : base(owner) { }
        protected override string GetClassNameCore() { return "SymbolIcon"; }
        protected override AutomationControlType GetAutomationControlTypeCore() { return AutomationControlType.Image; }
        protected override string GetNameCore()
        {
            string n = base.GetNameCore();
            return !string.IsNullOrEmpty(n) ? n : (A11y.LabelForSymbol(((SymbolIcon)Owner).SymbolName) ?? "");
        }
        protected override List<AutomationPeer> GetChildrenCore() { return null; }
        protected override bool IsControlElementCore() { return false; }
    }
}
