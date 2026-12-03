using System.Collections.ObjectModel;
using System.Runtime.CompilerServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Controls.Presenters;
using Avalonia.Controls.Templates;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using FluentIcons.Common;

namespace Messenger.UI;

/// One chat: header, messages, composer, in-chat search and the info panel that slides in from the right.
public sealed class ConversationView : Grid
{
    public const double MinChatWidth = 360, InfoWidth = 300;
    public static ConversationView? Current { get; private set; }
    readonly AppModel _app = AppModel.Shared;
    readonly ConversationModel _conv;
    Room _room;
    public string RoomId => _room.RoomId;
    ChatTheme _theme;

    readonly ObservableCollection<object> _items = new();
    readonly ItemsControl _list;
    readonly ScrollViewer _scroll;
    readonly Grid _chat = new();
    readonly Border _background = new() { IsHitTestVisible = false, ClipToBounds = true };
    readonly Border _header = new();
    readonly StackPanel _headerStack = new();
    readonly ShadowBorder _jumpButton;
    readonly Spinner _loading = new(22) { HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
    readonly ComposerView _composer;
    readonly ShadowBorder _infoHost = new() { Child = new Grid(), HorizontalAlignment = HorizontalAlignment.Right, Width = InfoWidth + 1, IsVisible = false };
    readonly Border _infoDismiss = new() { Background = Brushes.Transparent, IsVisible = false };
    readonly Border _drop;
    readonly List<IDisposable> _subs = new();
    readonly ConditionalWeakTable<Message, string> _fingerprints = new();

    string? _timeShown;
    string? _highlighted;
    bool _atBottom = true;
    IDisposable? _jumpTimer;
    double _headerHeight = 52;

    public ConversationView(Room room, ConversationModel conv)
    {
        Current = this;
        _room = room;
        _conv = conv;
        _theme = conv.Theme(Th.Dark);
        ClipToBounds = true;
        MinWidth = MinChatWidth;

        _list = new ItemsControl
        {
            ItemsSource = _items,
            ItemTemplate = new RowTemplate(this),
            ItemsPanel = new FuncTemplate<Panel?>(() => new VirtualizingStackPanel()),
        };
        _scroll = new ScrollViewer { Content = _list, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled };
        _scroll.ScrollChanged += (_, e) => OnScrolled(e);

        _composer = new ComposerView(conv, this);

        // the chat column: messages over the theme background, composer below
        var column = new Grid { RowDefinitions = new RowDefinitions("*,Auto") };
        column.Children.Add(_scroll);
        column.Children.Add(_composer.ExtrasHost);
        _composer.ExtrasHost.SizeChanged += (_, _) => PlaceList();
        _composer.ExtrasHost.PropertyChanged += (_, e) => { if (e.Property == IsVisibleProperty) PlaceList(); };
        column.Children.Add(_loading);
        column.Children.Add(_composer.Row(1));
        _chat.Children.Add(_background);
        _chat.Children.Add(column);

        _jumpButton = BuildJumpButton();
        column.Children.Add(_jumpButton);

        _header.Child = _headerStack;
        _header.VerticalAlignment = VerticalAlignment.Top;
        _header.SizeChanged += (_, _) =>
        {
            _headerHeight = _header.Bounds.Height;
            PlaceList();
            _searchList.Margin = new Thickness(0, _headerHeight, 0, 0);
        };
        _chat.Children.Add(_header);
        _chat.Children.Add(_searchList);

        _drop = new Border
        {
            IsVisible = false, Margin = new Thickness(8), CornerRadius = new CornerRadius(12), IsHitTestVisible = false,
            Background = Palette.MxBlue.WithAlpha(0.06).Brush(),
            Child = K.Stack(
                new Avalonia.Controls.Shapes.Rectangle { Stroke = Palette.MxBlue.Brush(), StrokeThickness = 3, StrokeDashArray = [3, 1.5], RadiusX = 12, RadiusY = 12 },
                K.Text(Loc.T("Upuść, aby dodać"), 17, FontWeight.Bold, Palette.MxBlue.Brush()).Center()),
        };
        _chat.Children.Add(_drop);

        Children.Add(_chat);
        Children.Add(_infoDismiss);
        Children.Add(_infoHost);
        _infoDismiss.OnTap(ToggleInfo);

        DragDrop.SetAllowDrop(this, true);
        AddHandler(DragDrop.DragOverEvent, (_, e) => { e.DragEffects = e.DataTransfer.Contains(DataFormat.File) ? DragDropEffects.Copy : DragDropEffects.None; _drop.IsVisible = e.DragEffects != DragDropEffects.None; });
        AddHandler(DragDrop.DragLeaveEvent, (_, _) => _drop.IsVisible = false);
        AddHandler(DragDrop.DropEvent, (_, e) =>
        {
            _drop.IsVisible = false;
            var files = e.DataTransfer.TryGetFiles()?.Select(f => f.TryGetLocalPath()).OfType<string>().ToList();
            if (files is { Count: > 0 }) _conv.AddPending(files);
        });

        AttachedToVisualTree += (_, _) =>
        {
            Current = this;
            _subs.Add(_conv.Watch(Rebuild, nameof(ConversationModel.Messages), nameof(ConversationModel.Receipts), nameof(ConversationModel.ReachedStart)));
            _subs.Add(_conv.Watch(() => { _theme = _conv.Theme(Th.Dark); ApplyTheme(); Rebuild(); }, nameof(ConversationModel.Settings)));
            _subs.Add(_conv.Watch(() => _loading.IsVisible = !_conv.IsLoaded, nameof(ConversationModel.IsLoaded)));
            _subs.Add(_conv.Watch(OnBottomVersion, nameof(ConversationModel.BottomVersion)));
            _subs.Add(_app.Watch(() => { BuildHeader(); Rebuild(); if (_atBottom) ScrollToEnd(true); }, "Typing"));
            _subs.Add(_app.Watch(() =>
            {
                if (_app.Rooms.FirstOrDefault(r => r.RoomId == _room.RoomId) is { } r && !r.SameAs(_room)) { _room = r; BuildHeader(); }
            }, nameof(AppModel.Rooms)));
            _subs.Add(_app.Watch(CheckPendingJump, nameof(AppModel.PendingJump)));
            _conv.Activate();
            _ = _conv.LoadSettings();
            if (_room.IsUnread && (_app.IsWindowActive?.Invoke() ?? true)) _app.MarkRead(_room.RoomId);
            _loading.IsVisible = !_conv.IsLoaded;
            ApplyTheme();
            Rebuild();
            ScrollToEnd(false);
            CheckPendingJump();
        };
        DetachedFromVisualTree += (_, _) => { foreach (var s in _subs) s.Dispose(); _subs.Clear(); if (Current == this) Current = null; };
        SizeChanged += (_, _) => LayoutInfo();
    }

    bool IsGroup => !_room.IsDm && _room.MemberCount > 2;

    // MARK: theme and header

    void ApplyTheme()
    {
        var t = _theme;
        // like the phone app in dark mode: a black chat when the theme has no background of its own
        IBrush? bg = t.Dark && !t.HasBackground ? Brushes.Black : null;
        if (t.Background is { Count: > 0 } colors) bg = Palette.Vertical(colors.Count == 1 ? [colors[0], colors[0]] : colors);
        _background.Background = bg;
        _background.Child = t.BackgroundImage is { } img ? new ThemeImage(img) : null;
        _composer.SetTheme(t);
        _jumpButton.Child = new Avalonia.Controls.Shapes.Path
        {
            Data = Geometry.Parse("M 8 1.5 V 14.5 M 2.5 9 L 8 14.5 L 13.5 9"), Stroke = t.IconTint.Brush(), StrokeThickness = 2,
            StrokeLineCap = PenLineCap.Round, StrokeJoin = PenLineJoin.Round, Width = 16, Height = 16,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        BuildHeader();
    }

    void BuildHeader()
    {
        var t = _theme;
        var tint = (t.TitleBarTint ?? t.Accent).Brush();
        _header.Background = t.TitleBar is { } bar ? bar.Brush() : (t.Dark ? Palette.Rgb(0, 0, 0, 0.82) : Palette.Rgb(1, 1, 1, 0.86)).Brush();
        _composer.ExtrasHost.Background = (t.Dark ? Palette.Rgb(0, 0, 0, 0.82) : Palette.Rgb(1, 1, 1, 0.86)).Brush();
        var row = new DockPanel { Margin = new Thickness(8), Height = 36 };
        row.Children.Add(new Avatar(_room.Avatar, _room.DisplayName, 36).Dock(Avalonia.Controls.Dock.Left));
        var info = new IconButton(new Glyph(GlyphKind.Info, 18.25, 18.25, tint), ToggleInfo, Loc.T("Ustawienia czatu")).VCenter().Margin(0, 0, 9, 0);
        // the glyphs are drawn edge to edge: 9 + the header's 8 puts the last one 17 pt from the window edge, 19.5 between them, as on the Mac
        row.Children.Add(info.Dock(Avalonia.Controls.Dock.Right));
        var search = new IconButton(new Glyph(GlyphKind.Search, 17.5, 17.5, tint), OpenSearch, Loc.T("Szukaj w rozmowie (Ctrl+Shift+F)")).VCenter().Margin(0, 0, 19.5, 0);
        row.Children.Add(search.Dock(Avalonia.Controls.Dock.Right));
        var titles = K.V(1, K.Text(_room.DisplayName, 15, FontWeight.SemiBold, (t.TitleBarText ?? Th.Primary).Brush()));
        if (IsGroup) titles.Children.Add(K.Text(Loc.F("%lld osób", _room.MemberCount), 11, fg: Th.SecondaryB));
        else if (_app.TypingNames(_room.RoomId).Count > 0) titles.Children.Add(K.Text(Loc.T("pisze…"), 11, fg: Th.SecondaryB));
        row.Children.Add(titles.VCenter().Margin(10, 0, 0, 0));
        _headerStack.Children.Clear();
        _headerStack.Children.Add(row);
        if (_searching) { _headerStack.Children.Add(_searchBar!); _headerStack.Children.Add(new Border { Height = 1, Background = Th.Separator.Brush() }); }
    }

    /// Leaves room in the list for the header above and the composer's glass panel below, which both
    /// float over it; a list resting at the bottom stays there.
    void PlaceList()
    {
        var extras = _composer.ExtrasHost.IsVisible ? _composer.ExtrasHost.Bounds.Height : 0;
        var m = new Thickness(0, _headerHeight, 0, extras);
        if (_list.Margin == m) return;
        var stay = _atBottom;
        _list.Margin = m;
        _jumpButton.Margin = new Thickness(16, 16, 16, 16 + extras);
        if (stay) Dispatcher.UIThread.Post(() => ScrollToEnd(false), DispatcherPriority.Background);
    }

    ShadowBorder BuildJumpButton()
    {
        var b = new ShadowBorder
        {
            Width = 36, Height = 36, CornerRadius = new CornerRadius(18),
            Background = (Th.Dark ? Palette.White(0.17) : Colors.White).Brush(),
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(16), IsVisible = false, Cursor = new Cursor(StandardCursorType.Hand),
        };
        b.SetShadow(1, 8, Color.FromArgb(0x2E, 0, 0, 0));
        ToolTip.SetTip(b, Loc.T("Przewiń na dół"));
        b.OnHover(h => b.Opacity = h ? 0.85 : 1);
        b.OnTap(() => ScrollToEnd(true));
        return b;
    }

    // MARK: rows

    sealed record Separator(string Key, string Text);
    sealed record StartHeader(string Name, string Avatar);
    sealed record LoadingOlder;
    sealed record Typing(string Name);
    sealed record BottomSpace;

    string Fingerprint(Message m) => _fingerprints.GetValue(m, x => x.Fingerprint());

    static bool NeedsSeparator(List<Message> msgs, int i) => i == 0 || msgs[i].Ts - msgs[i - 1].Ts > 15 * 60 * 1000;
    static bool SameGroup(Message a, Message b) => a.Sender == b.Sender && Math.Abs(a.Ts - b.Ts) < 5 * 60 * 1000;

    void Rebuild()
    {
        var msgs = _conv.Messages;
        var want = new List<object>();
        if (_conv.IsLoaded || msgs.Count > 0)
        {
            if (_conv.ReachedStart) want.Add(new StartHeader(_room.DisplayName, _room.Avatar));
            else want.Add(new LoadingOlder());
        }
        var dark = Th.Dark;
        var scale = Prefs.TextScale;
        for (var i = 0; i < msgs.Count; i++)
        {
            var m = msgs[i];
            if (NeedsSeparator(msgs, i)) want.Add(new Separator("sep" + m.EventId, TimeFormat.Separator(m.Date)));
            var first = i == 0 || NeedsSeparator(msgs, i) || !SameGroup(msgs[i - 1], m);
            var last = i == msgs.Count - 1 || NeedsSeparator(msgs, i + 1) || !SameGroup(msgs[i + 1], m);
            var layout = new MessageLayout(first, last, IsGroup && first, last, m.FromMe && i == msgs.Count - 1, _conv.Readers(i));
            want.Add(new MessageItem(m, Fingerprint(m), layout, _timeShown == m.EventId, _highlighted == m.EventId, _theme, IsGroup, scale,
                _timeShown == m.EventId && !m.IsSystem ? _conv.SeenBy(i) : null,
                // everyone but me, and but the sender too when it isn't me
                Math.Max((_conv.Members.Count > 0 ? _conv.Members.Count : _room.MemberCount) - (m.FromMe ? 1 : 2), 1),
                NeedsSeparator(msgs, i)));
        }
        var typers = _app.TypingNames(_room.RoomId);
        if (typers.Count > 0) want.Add(new Typing(typers[0]));
        want.Add(new BottomSpace());
        var wasAtBottom = _atBottom;
        Sidebar.SyncList(_items, want, KeyOf, Same);
        if (wasAtBottom && _conv.IsLoaded) Dispatcher.UIThread.Post(() => { if (_atBottom) ScrollToEnd(false); }, DispatcherPriority.Loaded);
    }

    static string KeyOf(object o) => o switch
    {
        MessageItem m => m.Msg.EventId,
        Separator s => s.Key,
        StartHeader => "start",
        LoadingOlder => "loading",
        Typing => "typing",
        BottomSpace => "bottom",
        _ => "?",
    };

    static bool Same(object a, object b) => (a, b) switch
    {
        (MessageItem x, MessageItem y) => x.Same(y),
        _ => Equals(a, b),
    };

    sealed class RowTemplate(ConversationView owner) : IDataTemplate
    {
        public bool Match(object? data) => true;
        public Control? Build(object? data) => data switch
        {
            MessageItem m => new MessageRow(m, owner._conv, owner),
            Separator s => K.Text(s.Text, 11, fg: owner.MetaBrush).Center().Margin(0, 14, 0, 4),
            StartHeader h => owner.BuildStartHeader(h),
            LoadingOlder => owner.BuildLoadingOlder(),
            Typing t => owner.BuildTyping(t),
            BottomSpace => new Border { Height = 8 },
            _ => new Control(),
        };
    }

    IBrush MetaBrush => (_theme.HasBackground ? _theme.SecondaryTextColor : Palette.Secondary(_theme.Dark)).Brush();

    Control BuildStartHeader(StartHeader h)
    {
        var p = K.V(8, new Avatar(h.Avatar, h.Name, 72).Center(), K.Text(h.Name, 17, FontWeight.Bold, (_theme.TitleBarText ?? Th.Primary).Brush()).Center(),
            K.Text(Loc.T("Początek rozmowy"), 11, fg: MetaBrush).Center());
        p.Margin = new Thickness(0, 24);
        return p;
    }

    Control BuildLoadingOlder()
    {
        var b = new Border { Height = 40, Child = new Spinner(14).Center() };
        b.AttachedToVisualTree += (_, _) => Dispatcher.UIThread.Post(LoadOlder, DispatcherPriority.Background);
        return b;
    }

    async void LoadOlder()
    {
        if (!_conv.IsLoaded || _conv.Messages.Count == 0 || _conv.LoadingOlder) return;
        // keep the first visible message where it is while older ones are added above it
        var anchor = FirstVisibleRow();
        var anchorY = anchor?.TranslatePoint(default, _scroll)?.Y;
        var anchorId = anchor?.EventId;
        await _conv.LoadOlder();
        if (anchorId == null || anchorY == null) return;
        Dispatcher.UIThread.Post(() => RestoreAnchor(anchorId, anchorY.Value, 0), DispatcherPriority.Loaded);
    }

    void RestoreAnchor(string eventId, double y, int attempt)
    {
        var row = RealizedRows().FirstOrDefault(r => r.EventId == eventId);
        if (row == null)
        {
            if (attempt > 3) return;
            var idx = _items.ToList().FindIndex(o => o is MessageItem m && m.Msg.EventId == eventId);
            if (idx >= 0) _list.ScrollIntoView(idx);
            Dispatcher.UIThread.Post(() => RestoreAnchor(eventId, y, attempt + 1), DispatcherPriority.Loaded);
            return;
        }
        if (row.TranslatePoint(default, _scroll) is { } p)
            _scroll.Offset = new Vector(0, Math.Max(0, _scroll.Offset.Y + p.Y - y));
    }

    Control BuildTyping(Typing t)
    {
        var bubble = K.Capsule(new TypingDots(), Palette.SecondaryFill(Th.Dark, 0.15).Brush(), 14, 12);
        var row = K.H(8, new Avatar(null, t.Name, 28).Align(v: VerticalAlignment.Bottom), bubble);
        row.Margin = new Thickness(12, 6, 0, 0);
        return row;
    }

    IEnumerable<MessageRow> RealizedRows() =>
        _list.ItemsPanelRoot?.Children.OfType<ContentPresenter>().Select(c => c.Child).OfType<MessageRow>()
        ?? _list.GetRealizedContainers().OfType<ContentPresenter>().Select(c => c.Child).OfType<MessageRow>();

    MessageRow? FirstVisibleRow() =>
        RealizedRows().Where(r => r.TranslatePoint(default, _scroll) is { } p && p.Y + r.Bounds.Height > _headerHeight)
            .OrderBy(r => r.TranslatePoint(default, _scroll)!.Value.Y).FirstOrDefault();

    // MARK: scrolling

    IDisposable? _jumpDebounce;

    public string ScrollInfo() => $"offset {_scroll.Offset.Y:0.#} extent {_scroll.Extent.Height:0.#} viewport {_scroll.Viewport.Height:0.#} atBottom {_atBottom} jump {_jumpButton.IsVisible}";

    void OnScrolled(ScrollChangedEventArgs e)
    {
        // rows measured late (estimated heights, pictures arriving) grow the list under a chat that sits at the
        // bottom: follow it down instead of leaving the newest messages out of view
        if (_atBottom && (e.ExtentDelta.Y != 0 || e.ViewportDelta.Y != 0) && _scrollAnim == null)
        {
            _scroll.ScrollToEnd();
            return;
        }
        var bottom = _scroll.Offset.Y >= _scroll.Extent.Height - _scroll.Viewport.Height - 4;
        if (bottom != _atBottom)
        {
            _atBottom = bottom;
            _jumpDebounce?.Dispose();
            // the button follows only after a short wait, so it doesn't flash while a new message
            // pushes the bottom out of view for the moment it takes the list to scroll after it
            if (bottom) _jumpButton.IsVisible = false;
            else _jumpDebounce = K.After(500, () => _jumpButton.IsVisible = !_atBottom);
        }
        foreach (var r in RealizedRows()) r.UpdateGradients(_scroll);
    }

    IDisposable? _scrollAnim;

    public void ScrollToEnd(bool animated)
    {
        _scrollAnim?.Dispose();
        _scrollAnim = null;
        _atBottom = true;
        _jumpButton.IsVisible = false;
        if (!animated) { _scroll.ScrollToEnd(); Dispatcher.UIThread.Post(() => _scroll.ScrollToEnd(), DispatcherPriority.Loaded); return; }
        var from = _scroll.Offset.Y;
        _scrollAnim = Anim.Run(220, t =>
        {
            var target = Math.Max(0, _scroll.Extent.Height - _scroll.Viewport.Height);
            _scroll.Offset = new Vector(0, from + (target - from) * Anim.EaseOut(t));
        }, () => _scrollAnim = null);
    }

    void OnBottomVersion()
    {
        if (_atBottom || _conv.Messages.LastOrDefault()?.FromMe == true)
            Dispatcher.UIThread.Post(() => ScrollToEnd(true), DispatcherPriority.Loaded);
    }

    public void ToggleTime(string eventId)
    {
        _timeShown = _timeShown == eventId ? null : eventId;
        Rebuild();
    }

    // MARK: jumping to a message

    public void Jump(string eventId)
    {
        var idx = _items.ToList().FindIndex(o => o is MessageItem m && m.Msg.EventId == eventId);
        if (idx < 0) return;
        _list.ScrollIntoView(idx);
        Dispatcher.UIThread.Post(() =>
        {
            if (RealizedRows().FirstOrDefault(r => r.EventId == eventId) is { } row && row.TranslatePoint(default, _scroll) is { } p)
            {
                var target = Math.Clamp(_scroll.Offset.Y + p.Y - (_scroll.Viewport.Height + _headerHeight - row.Bounds.Height) / 2,
                    0, Math.Max(0, _scroll.Extent.Height - _scroll.Viewport.Height));
                var from = _scroll.Offset.Y;
                _scrollAnim?.Dispose();
                _scrollAnim = Anim.Run(300, t => _scroll.Offset = new Vector(0, from + (target - from) * Anim.EaseInOut(t)), () => _scrollAnim = null);
            }
            _jumpTimer?.Dispose();
            // pop the bubble once the scroll has landed, then let it settle back
            _jumpTimer = K.After(350, () =>
            {
                _highlighted = eventId;
                Rebuild();
                _jumpTimer = K.After(1500, () => { if (_highlighted == eventId) { _highlighted = null; Rebuild(); } });
            });
        }, DispatcherPriority.Loaded);
    }

    async Task Show(string eventId, long ts)
    {
        if (!await _conv.LoadUntil(eventId, ts)) return;
        await Task.Delay(60);
        Jump(eventId);
    }

    void CheckPendingJump()
    {
        if (_app.PendingJump is not { } j || j.RoomId != _room.RoomId) return;
        _app.PendingJump = null;
        _ = Show(j.EventId, j.Ts);
    }

    public void AddPending(string path) => _conv.AddPending([path]);
    public void FocusComposer() => _composer.FocusInput();
    public void SetDraft(string s) => _conv.Draft = s;

    // MARK: in-chat search

    bool _searching;
    Control? _searchBar;
    TextBox? _searchBox;
    TextBlock? _searchCount;
    Spinner? _searchSpinner;
    List<Message> _results = new();
    int _resultIndex;
    bool _showList;
    CancellationTokenSource? _searchCts;
    readonly Border _searchList = new() { VerticalAlignment = VerticalAlignment.Top, IsVisible = false, MaxHeight = 340 };
    IconButton? _listButton, _olderButton, _newerButton;

    public void OpenSearch()
    {
        if (!_searching)
        {
            _searching = true;
            _searchBar = BuildSearchBar();
            BuildHeader();
        }
        Dispatcher.UIThread.Post(() => _searchBox?.Focus(), DispatcherPriority.Loaded);
    }

    void CloseSearch()
    {
        _searching = false;
        _searchCts?.Cancel();
        _results = new();
        _resultIndex = 0;
        _showList = false;
        _searchList.IsVisible = false;
        BuildHeader();
    }

    Control BuildSearchBar()
    {
        var tint = (_theme.TitleBarTint ?? _theme.Accent).Brush();
        _searchBox = new TextBox { Classes = { "plain" }, Watermark = Loc.T("Szukaj w rozmowie"), FontSize = 13 };
        _searchBox.TextChanged += (_, _) => SearchChanged();
        _searchBox.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) { CloseSearch(); e.Handled = true; }
            else if (e.Key == Key.Enter) { Step(1); e.Handled = true; }
        };
        var capsule = new DockPanel();
        capsule.Children.Add(new Glyph(GlyphKind.Search, 12.5, 12.5, Th.SecondaryB).VCenter().Margin(0, 0, 6, 0).Dock(Avalonia.Controls.Dock.Left));
        capsule.Children.Add(_searchBox);
        var box = K.Capsule(capsule, Palette.SecondaryFill(Th.Dark, 0.12).Brush(), 10, 6);
        _searchSpinner = new Spinner(14) { IsVisible = false };
        _searchCount = K.Text("", 13, fg: Th.SecondaryB);
        _listButton = new IconButton(K.Icon(Symbol.TextBulletList, 16, Th.PrimaryB), () => { _showList = !_showList; UpdateSearchUi(); });
        _olderButton = new IconButton(K.Icon(Symbol.ChevronUp, 16, Th.PrimaryB), () => Step(1), Loc.T("Starsze"));
        _newerButton = new IconButton(K.Icon(Symbol.ChevronDown, 16, Th.PrimaryB), () => Step(-1), Loc.T("Nowsze"));
        var done = new IconButton(K.Text(Loc.T("Gotowe"), 13, FontWeight.Medium, tint), CloseSearch);
        var right = K.H(12, _searchSpinner.VCenter(), _searchCount.VCenter(), _listButton.VCenter(), _olderButton.VCenter(), _newerButton.VCenter(), done.VCenter());
        right.Margin = new Thickness(8, 0, 0, 0);
        var row = new DockPanel { Margin = new Thickness(16, 6) };
        row.Children.Add(right.Dock(Avalonia.Controls.Dock.Right));
        row.Children.Add(box);
        if (_theme.TitleBar is { } bar) return new Border { Background = bar.Brush(), Child = row };
        UpdateSearchUi();
        return row;
    }

    void SearchChanged()
    {
        _searchCts?.Cancel();
        var q = (_searchBox?.Text ?? "").Trim();
        if (q.Length < 2) { _results = new(); _searchSpinner!.IsVisible = false; _showList = false; UpdateSearchUi(); return; }
        _searchSpinner!.IsVisible = true;
        var cts = _searchCts = new();
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(300, cts.Token); } catch { return; }
            var found = await _conv.Search(q);
            Ui.Post(() =>
            {
                if (cts.IsCancellationRequested) return;
                _searchSpinner.IsVisible = false;
                _results = found;
                _resultIndex = 0;
                // the matches as a list first; picking one (or the arrows / Enter) goes to it in the chat
                _showList = found.Count > 0;
                UpdateSearchUi();
            });
        });
    }

    void UpdateSearchUi()
    {
        if (_searchCount == null) return;
        var q = (_searchBox?.Text ?? "").Trim();
        _searchCount.IsVisible = q.Length >= 2 && !(_searchSpinner?.IsVisible ?? false);
        _searchCount.Text = _results.Count == 0 ? Loc.T("Brak wyników") : Loc.F("%lld z %lld", _resultIndex + 1, _results.Count);
        void Enable(IconButton? b, bool on) { if (b == null) return; b.IsEnabled = on; b.Opacity = on ? 1 : 0.35; }
        Enable(_listButton, _results.Count > 0);
        Enable(_olderButton, _resultIndex + 1 < _results.Count);
        Enable(_newerButton, _resultIndex > 0 && _results.Count > 0);
        ToolTip.SetTip(_listButton!, Loc.T(_showList ? "Ukryj wyniki" : "Pokaż wszystkie wyniki"));
        var show = _searching && _showList && _results.Count > 0;
        if (show) BuildSearchList(q);
        if (show != _searchList.IsVisible)
        {
            _searchList.IsVisible = true;
            var list = _searchList;
            Anim.Run(180, t =>
            {
                var e = Anim.EaseOut(t);
                list.Opacity = show ? e : 1 - e;
                list.RenderTransform = new TranslateTransform(0, (show ? 1 - e : e) * -12);
            }, () => list.IsVisible = show);
        }
    }

    void BuildSearchList(string q)
    {
        var panel = new StackPanel { Margin = new Thickness(6) };
        for (var i = 0; i < _results.Count; i++)
        {
            var m = _results[i];
            var idx = i;
            var name = m.FromMe ? Loc.T("Ty") : _conv.DisplayName(m.Sender, m.SenderName);
            var text = new TextBlock { FontSize = 12.5, TextWrapping = TextWrapping.Wrap, MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis, Foreground = Th.PrimaryB };
            AddBolded(text.Inlines!, Snippet(m.Body, q), q);
            text.Inlines!.Add(new Run(" · " + TimeFormat.Short(m.Date)) { Foreground = Th.SecondaryB });
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*") };
            g.Children.Add(new Avatar(m.SenderAvatar, m.SenderName, 34).Align(v: VerticalAlignment.Top));
            g.Children.Add(K.V(2, K.Text(name, 13, FontWeight.SemiBold), text).Col(1).Margin(10, 0, 0, 0));
            var row = new Border { Child = g, Padding = new Thickness(8, 6), CornerRadius = new CornerRadius(8), Background = Brushes.Transparent };
            row.OnHover(h => row.Background = Palette.PrimaryFill(Th.Dark, h ? 0.06 : 0).Brush());
            row.OnTap(() => Pick(idx));
            panel.Children.Add(row);
        }
        _searchList.Background = (Th.Dark ? Palette.Rgb(0.12, 0.12, 0.13, 0.97) : Palette.Rgb(0.98, 0.98, 0.98, 0.97)).Brush();
        _searchList.BorderBrush = Th.Separator.Brush();
        _searchList.BorderThickness = new Thickness(0, 0, 0, 1);
        _searchList.Child = new ScrollViewer { Content = panel };
    }

    static string Snippet(string body, string q)
    {
        var flat = body.Replace('\n', ' ');
        if (flat.Length <= 90) return flat;
        var i = flat.IndexOf(q, StringComparison.CurrentCultureIgnoreCase);
        if (i < 0) return flat;
        var start = Math.Max(0, i - 30);
        return (start == 0 ? "" : "…") + flat[start..];
    }

    static void AddBolded(InlineCollection inlines, string text, string q)
    {
        var pos = 0;
        while (q.Length > 0)
        {
            var i = text.IndexOf(q, pos, StringComparison.CurrentCultureIgnoreCase);
            if (i < 0) break;
            if (i > pos) inlines.Add(new Run(text[pos..i]));
            inlines.Add(new Run(text.Substring(i, q.Length)) { FontWeight = FontWeight.Bold });
            pos = i + q.Length;
        }
        if (pos < text.Length) inlines.Add(new Run(text[pos..]));
    }

    void Pick(int i)
    {
        _resultIndex = i;
        _showList = false;
        UpdateSearchUi();
        var m = _results[i];
        _ = Show(m.EventId, m.Ts);
    }

    /// +1 goes to the next older match, -1 to the next newer one
    void Step(int d)
    {
        if (_showList && d == 1 && _resultIndex == 0 && _results.Count > 0) { Pick(0); return; }
        _showList = false;
        var i = _resultIndex + d;
        if (i < 0 || i >= _results.Count) { UpdateSearchUi(); return; }
        Pick(i);
    }

    // MARK: info panel

    bool _showInfo;
    double _infoProgress;
    IDisposable? _infoAnim;
    ChatInfoView? _infoView;

    Grid InfoGrid => (Grid)_infoHost.Child!;

    bool RoomForInfo => Bounds.Width >= MinChatWidth + InfoWidth + 1;

    /// Slides the info panel in or out while the chat narrows (or widens) with it, stepped frame by frame.
    public void ToggleInfo()
    {
        _showInfo = !_showInfo;
        if (_showInfo && _infoView == null)
        {
            _infoView = new ChatInfoView(_room, _conv, path => _app.ViewerImage = path, id => Jump(id), OpenSearch);
            var edge = new Border { Width = 1, Background = new SolidColorBrush(Colors.Black, 0.25), HorizontalAlignment = HorizontalAlignment.Left };
            var panel = new Border
            {
                Child = _infoView, Width = InfoWidth, HorizontalAlignment = HorizontalAlignment.Right,
                Background = (_theme.Dark ? Palette.Rgb(0.04, 0.04, 0.045, 0.94) : Palette.Rgb(0.975, 0.975, 0.98, 0.95)).Brush(),
            };
            InfoGrid.Children.Clear();
            InfoGrid.Children.Add(panel);
            InfoGrid.Children.Add(edge);
        }
        _infoAnim?.Dispose();
        var from = _infoProgress;
        var to = _showInfo ? 1.0 : 0.0;
        _infoHost.IsVisible = true;
        _infoAnim = Anim.Run(280, t =>
        {
            _infoProgress = from + (to - from) * Anim.EaseOut(t);
            LayoutInfo();
        }, () =>
        {
            if (!_showInfo) { _infoHost.IsVisible = false; InfoGrid.Children.Clear(); _infoView = null; }
        });
    }

    void LayoutInfo()
    {
        var inset = RoomForInfo;
        _chat.Margin = new Thickness(0, 0, inset ? Math.Round(_infoProgress * (InfoWidth + 1)) : 0, 0);
        _infoHost.RenderTransform = new TranslateTransform(Math.Round((1 - _infoProgress) * (InfoWidth + 1)), 0);
        if (inset) _infoHost.ClearShadow(); else _infoHost.SetShadow(0, 16, Color.FromArgb(0x2E, 0, 0, 0));
        // floating over the chat it covers the header's info button; a click beside it closes it
        _infoDismiss.IsVisible = _showInfo && !inset;
        // the theme carries on under the docked info panel
        if (InfoGrid.Children.FirstOrDefault() is Border panel && _theme.HasBackground)
            panel.Background = (_theme.Dark ? Palette.Rgb(0.04, 0.04, 0.045, 0.9) : Palette.Rgb(0.975, 0.975, 0.98, 0.9)).Brush();
    }
}

/// Theme art that stays invisible until loaded (no grey placeholder), cropped a hair at each edge.
public sealed class ThemeImage : Border
{
    public ThemeImage(string path)
    {
        var img = new Image { Stretch = Stretch.UniformToFill, RenderTransform = new ScaleTransform(1.025, 1.025) };
        Child = img;
        ClipToBounds = true;
        if (Engine.Shared.MediaUrl(path) is { } url)
            _ = ImageCache.Shared.Load(url, 1400).ContinueWith(t => Ui.Post(() => img.Source = t.Result));
    }
}
