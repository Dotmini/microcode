// Virtualized agent transcript (AgentChatStage's LazyVStack + BOTTOM_CHAT_ANCHOR + "Latest messages"): an ItemsControl on a
// pixel-scrolling VirtualizingStackPanel whose rows are built only when they scroll into view and cached by message id +
// signature, so appending a message or streaming the live turn never rebuilds the rest of the chat. Autoscroll follows
// AutoScrollTracker (pauses while the user reads older messages). Indicators animate with WPF clocks on render
// transforms / opacity only, never with per-frame timers that re-layout the transcript.
using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Media.Effects;
using System.Windows.Shapes;
using System.Windows.Threading;
using MicroCode.Core;
using MicroCode.UI;

namespace MicroCode.Views
{
    /// <summary>One transcript row: a message, the live turn, a queued prompt or a spacer. Rows with the same Key and Signature
    /// reuse the element built before.</summary>
    public class TranscriptItem
    {
        public string Key, Signature = "";
        public Func<UIElement> Build;
        internal TranscriptList Owner;
        public string CacheKey { get { return Key + "\u0001" + Signature; } }
    }

    /// <summary>Item container content: asks the list for the (cached) row of its item when realized.</summary>
    public class TranscriptRowHost : Border
    {
        public TranscriptRowHost()
        {
            HorizontalAlignment = HorizontalAlignment.Stretch;
            MaxWidth = 880;
            Padding = new Thickness(28, 0, 28, 0);
            DataContextChanged += delegate { Realize(); };
        }

        void Realize()
        {
            var item = DataContext as TranscriptItem;
            if (Child != null) Child = null;
            if (item == null || item.Owner == null) return;
            var el = item.Owner.ElementFor(item);
            if (el == null) return;
            TranscriptList.Detach(el);
            Child = el;
        }
    }

    public class TranscriptList : Grid
    {
        readonly ItemsControl _ic = new ItemsControl();
        readonly ObservableCollection<TranscriptItem> _items = new ObservableCollection<TranscriptItem>();
        readonly Dictionary<string, UIElement> _cache = new Dictionary<string, UIElement>();
        readonly LinkedList<string> _lru = new LinkedList<string>();
        const int MaxCachedRows = 48;
        readonly DispatcherTimer _trailing;
        readonly Btn _latest;
        ScrollViewer _sv;
        public readonly AutoScrollTracker Tracker = new AutoScrollTracker();

        public TranscriptList()
        {
            var t = Theme.Current;
            VirtualizingPanel.SetIsVirtualizing(_ic, true);
            VirtualizingPanel.SetVirtualizationMode(_ic, VirtualizationMode.Recycling);
            VirtualizingPanel.SetScrollUnit(_ic, ScrollUnit.Pixel);
            VirtualizingPanel.SetCacheLengthUnit(_ic, VirtualizationCacheLengthUnit.Page);
            VirtualizingPanel.SetCacheLength(_ic, new VirtualizationCacheLength(1, 1));
            ScrollViewer.SetCanContentScroll(_ic, true);
            _ic.ItemsPanel = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(VirtualizingStackPanel)));
            var sv = new FrameworkElementFactory(typeof(ScrollViewer), "PART_Transcript");
            sv.SetValue(ScrollViewer.CanContentScrollProperty, true);
            sv.SetValue(ScrollViewer.VerticalScrollBarVisibilityProperty, ScrollBarVisibility.Auto);
            sv.SetValue(ScrollViewer.HorizontalScrollBarVisibilityProperty, ScrollBarVisibility.Disabled);
            sv.SetValue(UIElement.FocusableProperty, false);
            sv.AppendChild(new FrameworkElementFactory(typeof(ItemsPresenter)));
            _ic.Template = new ControlTemplate(typeof(ItemsControl)) { VisualTree = sv };
            _ic.ItemTemplate = new DataTemplate { VisualTree = new FrameworkElementFactory(typeof(TranscriptRowHost)) };
            _ic.ItemsSource = _items;
            _ic.Focusable = false;
            Children.Add(_ic);

            // Floating "Latest messages" button while the user has scrolled up
            _latest = V.Button(V.Box(V.H(5, Sym.Icon("arrow.down", 9.5, t.Primary, FontWeights.Bold), V.T("Latest messages", 11, FontWeights.Medium, t.Primary)), V.P(10, 5), t.IsDark ? Theme.B(Theme.Rgb(44, 44, 48)) : Theme.B(Theme.Rgb(252, 252, 252)), 14, t.P(0.15), 1),
                () => { Tracker.Reset(); ScrollToBottom(); });
            _latest.Effect = new DropShadowEffect { BlurRadius = 8, ShadowDepth = 2, Direction = 270, Opacity = 0.18 };
            _latest.HorizontalAlignment = HorizontalAlignment.Center;
            _latest.VerticalAlignment = VerticalAlignment.Bottom;
            _latest.Margin = new Thickness(0, 0, 0, 10);
            _latest.Visibility = Visibility.Collapsed;
            Children.Add(_latest);

            _trailing = new DispatcherTimer(DispatcherPriority.Background) { Interval = AutoScrollTracker.ContentThrottle };
            _trailing.Tick += delegate { _trailing.Stop(); if (!Tracker.UserScrolledUp) { Tracker.LastAutoScroll = DateTime.Now; ScrollNow(); } };
            Loaded += delegate { EnsureScroller(); };
        }

        public int Count { get { return _items.Count; } }

        internal static void Detach(UIElement el)
        {
            var fe = el as FrameworkElement;
            if (fe == null || fe.Parent == null) return;
            var d = fe.Parent as Decorator;
            if (d != null) { d.Child = null; return; }
            var p = fe.Parent as Panel;
            if (p != null) p.Children.Remove(fe);
        }

        internal UIElement ElementFor(TranscriptItem item)
        {
            UIElement el;
            if (_cache.TryGetValue(item.CacheKey, out el)) return el;
            try { el = item.Build != null ? item.Build() : null; }
            catch (Exception ex) { el = V.T("Could not render this message: " + ex.Message, 11, FontWeights.Normal, Theme.Current.SysRed); }
            if (el != null)
            {
                _cache[item.CacheKey] = el;
                _lru.AddLast(item.CacheKey);
                while (_cache.Count > MaxCachedRows && _lru.First != null)
                {
                    string oldest = _lru.First.Value;
                    _lru.RemoveFirst();
                    if (oldest != item.CacheKey) _cache.Remove(oldest);
                }
            }
            return el;
        }

        ScrollViewer EnsureScroller()
        {
            if (_sv != null) return _sv;
            _ic.ApplyTemplate();
            _sv = _ic.Template.FindName("PART_Transcript", _ic) as ScrollViewer;
            if (_sv == null) return null;
            _sv.PreviewMouseWheel += (s, e) =>
            {
                Tracker.OnWheel(e.Delta, _sv.ScrollableHeight - _sv.VerticalOffset);
                UpdateLatest();
            };
            _sv.ScrollChanged += (s, e) =>
            {
                if (e.ExtentHeightChange == 0 && e.ViewportHeightChange == 0 && e.VerticalChange < 0) Tracker.OnManualScrollUp();
                if (_sv.ScrollableHeight - _sv.VerticalOffset <= 1) Tracker.OnReachedBottom();
                UpdateLatest();
            };
            return _sv;
        }

        void UpdateLatest()
        {
            var v = Tracker.UserScrolledUp && _items.Count > 2 ? Visibility.Visible : Visibility.Collapsed;
            if (_latest.Visibility != v) _latest.Visibility = v;
        }

        /// <summary>Empties the list and the row cache (another chat is shown).</summary>
        public void Reset()
        {
            _items.Clear();
            _cache.Clear();
            _lru.Clear();
            Tracker.Reset();
            UpdateLatest();
        }

        /// <summary>Makes the list equal <paramref name="desired"/> with the fewest collection edits: the common prefix stays, the tail is
        /// replaced; rows whose Key+Signature did not change keep their built element.</summary>
        public void Sync(IList<TranscriptItem> desired)
        {
            int prefix = 0;
            while (prefix < _items.Count && prefix < desired.Count && _items[prefix].CacheKey == desired[prefix].CacheKey) prefix++;
            while (_items.Count > prefix) _items.RemoveAt(_items.Count - 1);
            for (int i = prefix; i < desired.Count; i++) { desired[i].Owner = this; _items.Add(desired[i]); }
            var live = new HashSet<string>(desired.Select(d => d.CacheKey));
            foreach (var k in _cache.Keys.Where(k => !live.Contains(k)).ToList()) _cache.Remove(k);
            UpdateLatest();
        }

        /// <summary>Scrolls to the bottom anchor (now and once more after layout settles).</summary>
        public void ScrollToBottom()
        {
            Tracker.LastAutoScroll = DateTime.Now;
            ScrollNow();
            Dispatcher.BeginInvoke(new Action(() => { if (!Tracker.UserScrolledUp) ScrollNow(); }), DispatcherPriority.Background);
        }

        void ScrollNow()
        {
            var sv = EnsureScroller();
            if (sv != null) sv.ScrollToEnd();
            UpdateLatest();
        }

        /// <summary>A message was appended (isUserTurn: the user just sent one).</summary>
        public void OnAppended(bool isUserTurn) { if (Tracker.OnAppend(isUserTurn)) ScrollToBottom(); }

        /// <summary>The live turn grew: throttled scroll, plus one trailing scroll so the last update is not left below the fold.</summary>
        public void OnContentGrew()
        {
            if (Tracker.OnContentChanged(DateTime.Now)) ScrollNow();
            else if (!Tracker.UserScrolledUp && !_trailing.IsEnabled) _trailing.Start();
        }
    }

    /// <summary>ProgressView(.mini): a rotating arc driven by a WPF animation clock (no layout per frame).</summary>
    public class Spinner : Grid
    {
        readonly RotateTransform _rot = new RotateTransform();
        public Spinner(double size, Brush stroke)
        {
            Width = Height = size;
            var arc = new Path
            {
                Stroke = stroke, StrokeThickness = Math.Max(1.2, size / 8), StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
                Data = Geometry.Parse(string.Format(System.Globalization.CultureInfo.InvariantCulture, "M {0},{1} A {2},{2} 0 1 1 {1},{0}", size / 2, size * 0.12, size * 0.38)),
                RenderTransformOrigin = new Point(0.5, 0.5), RenderTransform = _rot, Width = size, Height = size
            };
            Children.Add(arc);
            Loaded += delegate { _rot.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(0, 360, new Duration(TimeSpan.FromSeconds(0.9))) { RepeatBehavior = RepeatBehavior.Forever }); };
            Unloaded += delegate { _rot.BeginAnimation(RotateTransform.AngleProperty, null); };
        }
    }
}
