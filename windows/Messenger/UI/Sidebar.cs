using System.Collections.ObjectModel;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Templates;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using FluentIcons.Common;

namespace Messenger.UI;

/// The chat list: title, search, filter chips, update banner, rooms and message search results.
public sealed class Sidebar : DockPanel
{
    public const double CompactWidth = 96, FullWidth = 280, MaxWidth_ = 480;
    readonly AppModel _app = AppModel.Shared;
    readonly ObservableCollection<object> _items = new();
    readonly ItemsControl _list;
    readonly ScrollViewer _scroll;
    readonly StackPanel _top;
    readonly TextBlock _title;
    readonly IconButton _back;
    readonly TextBox _search;
    readonly IconButton _clear;
    readonly StackPanel _chips;
    readonly Control _chipsRow;
    readonly Border _banner;
    readonly StackPanel _connection;
    readonly TextBlock _connectionText;
    bool _compact;
    public bool Compact
    {
        get => _compact;
        set
        {
            if (_compact == value) return;
            _compact = value;
            if (value) { _app.Search = ""; _app.UnreadOnly = false; _app.ShowRequests = false; }
            var top = _top;
            Anim.Run(180, t => top.Opacity = value ? 1 - t : t);
            _top.IsHitTestVisible = !value;
            _connectionText.IsVisible = !value;
            _list.Margin = new Thickness(value ? 6 : 18, 0, value ? 6 : 18, 8);
            Sync();
        }
    }

    public Sidebar()
    {
        Background = Th.SidebarBg.Brush();
        LastChildFill = true;

        // header
        _back = new IconButton(K.Icon(Symbol.ChevronLeft, 20).VCenter(), () => _app.ShowArchived = false, Loc.T("Wróć do czatów")) { Height = 32, Margin = new Thickness(0, 0, 6, 0), IsVisible = false };
        _title = K.Text(Loc.T("Czaty"), 24, FontWeight.Bold).VCenter();
        var compose = new IconButton(new Glyph(GlyphKind.Compose, 19, 19).Center(), () => _app.ComposingNew = true, Loc.T("Nowa wiadomość (Ctrl+N)")) { Height = 32, Width = 32, HorizontalAlignment = HorizontalAlignment.Right };
        compose.Child!.HorizontalAlignment = HorizontalAlignment.Right;
        var header = new DockPanel { Margin = new Thickness(20, 8, 18, 8) };
        header.Children.Add(_back.Dock(Avalonia.Controls.Dock.Left));
        header.Children.Add(compose.Dock(Avalonia.Controls.Dock.Right));
        header.Children.Add(_title);

        // search capsule
        _search = new TextBox { Classes = { "plain" }, Watermark = Loc.T("Szukaj w Messengerze"), FontSize = 13, VerticalAlignment = VerticalAlignment.Center };
        _search.TextChanged += (_, _) => { if (_app.Search != (_search.Text ?? "")) _app.Search = _search.Text ?? ""; };
        _search.KeyDown += (_, e) => { if (e.Key == Key.Escape) { _search.Text = ""; e.Handled = true; } };
        _clear = new IconButton(K.Icon(Symbol.DismissCircle, 15, Th.SecondaryB, filled: true), () => _search.Text = "") { IsVisible = false, VerticalAlignment = VerticalAlignment.Center };
        var searchRow = new DockPanel();
        searchRow.Children.Add(new Glyph(GlyphKind.Search, 13.5, 13.5, Th.SecondaryB).VCenter().Margin(0, 0, 6, 0).Dock(Avalonia.Controls.Dock.Left));
        searchRow.Children.Add(_clear.Dock(Avalonia.Controls.Dock.Right));
        searchRow.Children.Add(_search);
        var searchBox = K.Capsule(searchRow, Palette.SecondaryFill(Th.Dark, 0.12).Brush(), 10, 5).Margin(18, 0, 18, 8);
        searchBox.MinHeight = 32;
        searchBox.OnTap(() => _search.Focus());

        // filter chips
        _chips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(18, 0) };
        _chipsRow = new ChipStrip(_chips) { Margin = new Thickness(0, 0, 0, 8) };

        _banner = new Border { Margin = new Thickness(18, 0, 18, 8), IsVisible = false };

        _top = K.V(0, header, searchBox, _chipsRow, _banner);

        _connectionText = K.Text("", 11, fg: Th.SecondaryB);
        _connection = K.H(6, new Spinner(11).VCenter(), _connectionText.VCenter());
        _connection.HorizontalAlignment = HorizontalAlignment.Center;
        _connection.Margin = new Thickness(0, 0, 0, 6);

        _list = new ItemsControl
        {
            ItemsSource = _items,
            ItemTemplate = new RowTemplate(this),
            ItemsPanel = new FuncTemplate<Panel?>(() => new VirtualizingStackPanel()),
            Margin = new Thickness(18, 0, 18, 8),
        };
        _scroll = new ScrollViewer { Content = _list, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled };

        Children.Add(_top.Dock(Avalonia.Controls.Dock.Top));
        Children.Add(_connection.Dock(Avalonia.Controls.Dock.Top));
        Children.Add(_scroll);

        AttachedToVisualTree += (_, _) =>
        {
            _subs.Add(_app.Watch(Refresh, nameof(AppModel.FilteredRooms), nameof(AppModel.Rooms), nameof(AppModel.MessageResults),
                nameof(AppModel.SearchingMessages), nameof(AppModel.ShowArchived), nameof(AppModel.ShowRequests), nameof(AppModel.UnreadOnly),
                nameof(AppModel.ConnectionLabel), nameof(AppModel.Status), nameof(AppModel.Search)));
            _subs.Add(Updater.Shared.Watch(UpdateBanner));
            Refresh();
            UpdateBanner();
        };
        DetachedFromVisualTree += (_, _) => { foreach (var s in _subs) s.Dispose(); _subs.Clear(); };
    }

    readonly List<IDisposable> _subs = new();

    public void FocusSearch() { if (!Compact) { _search.Focus(); _search.SelectAll(); } }

    void Refresh()
    {
        _back.IsVisible = _app.ShowArchived;
        _title.Text = Loc.T(_app.ShowArchived ? "Archiwum" : "Czaty");
        if (_search.Text != _app.Search) _search.Text = _app.Search;
        _clear.IsVisible = _app.Search.Length > 0;
        _chipsRow.IsVisible = _app.Search.Length == 0 && !_app.ShowArchived;
        RebuildChips();
        var label = _app.ConnectionLabel;
        _connection.IsVisible = label != null;
        _connectionText.Text = label == null ? "" : Loc.T(label);
        ToolTip.SetTip(_connection, label == null ? null : Loc.T(label));
        Sync();
    }

    string _chipsKey = "";

    void RebuildChips()
    {
        var key = $"{_app.UnreadOnly}{_app.ShowRequests}{_app.RequestCount}";
        if (key == _chipsKey) return;
        _chipsKey = key;
        _chips.Children.Clear();
        _chips.Children.Add(Chip(Loc.T("Wszystkie"), 0, !_app.UnreadOnly && !_app.ShowRequests, () => { _app.UnreadOnly = false; _app.ShowRequests = false; }));
        _chips.Children.Add(Chip(Loc.T("Nieprzeczytane"), 0, _app.UnreadOnly, () => _app.UnreadOnly = true));
        if (_app.RequestCount > 0 || _app.ShowRequests)
            _chips.Children.Add(Chip(Loc.T("Prośby"), _app.RequestCount, _app.ShowRequests, () => _app.ShowRequests = true));
    }

    Control Chip(string title, int count, bool on, Action action)
    {
        var row = K.H(4, K.Text(title, 12, FontWeight.Medium, on ? Th.Accent.Brush() : Th.PrimaryB));
        if (count > 0) row.Children.Add(K.Text(count.ToString(), 12, FontWeight.Medium, on ? Th.Accent.WithAlpha(0.8).Brush() : Th.SecondaryB));
        var chip = K.Capsule(row, (on ? Th.Accent.WithAlpha(0.2) : Palette.SecondaryFill(Th.Dark, 0.12)).Brush(), 10, 5);
        chip.Cursor = new Cursor(StandardCursorType.Hand);
        return chip.OnTap(() => { if (!ChipStrip.Dragged) action(); });
    }

    void UpdateBanner()
    {
        var u = Updater.Shared;
        if (u.Available is not { } r || u.DismissedVersion == r.Version) { _banner.IsVisible = false; return; }
        _banner.IsVisible = true;
        var info = K.V(1, K.Text(Loc.F("Dostępna wersja %@", r.Version), 12.5, FontWeight.SemiBold));
        switch (u.State)
        {
            case Updater.UpdateState.Downloading: info.Children.Add(K.Text(Loc.T("Pobieranie…"), 11, fg: Th.SecondaryB)); break;
            case Updater.UpdateState.Installing: info.Children.Add(K.Text(Loc.T("Instalowanie…"), 11, fg: Th.SecondaryB)); break;
            case Updater.UpdateState.Failed: info.Children.Add(K.Text(u.Error ?? "", 11, fg: Brushes.Red, wrap: true, lines: 2)); break;
        }
        var row = new DockPanel();
        row.Children.Add(K.Icon(Symbol.ArrowCircleDown, 22, Palette.MxBlue.Brush(), filled: true).VCenter().Margin(0, 0, 10, 0).Dock(Avalonia.Controls.Dock.Left));
        if (u.State is Updater.UpdateState.Downloading or Updater.UpdateState.Installing)
            row.Children.Add(new Spinner(16).VCenter().Dock(Avalonia.Controls.Dock.Right));
        else
        {
            var close = new IconButton(K.Icon(Symbol.Dismiss, 11, Th.SecondaryB), () => u.DismissedVersion = r.Version, Loc.T("Ukryj")).VCenter().Margin(8, 0, 0, 0);
            row.Children.Add(close.Dock(Avalonia.Controls.Dock.Right));
            var install = new Button
            {
                Content = Loc.T("Zainstaluj"), FontSize = 12, Padding = new Thickness(10, 3), CornerRadius = new CornerRadius(999),
                Background = Th.Accent.Brush(), Foreground = Brushes.White, VerticalAlignment = VerticalAlignment.Center,
            };
            install.Click += (_, _) => _ = u.Install();
            row.Children.Add(install.Dock(Avalonia.Controls.Dock.Right));
        }
        row.Children.Add(info.VCenter());
        _banner.Child = K.Box(row, Palette.SecondaryFill(Th.Dark, 0.12).Brush(), 12, new Thickness(12, 9));
    }

    // MARK: list contents

    sealed record SectionHeader(bool Searching);
    sealed record EmptyState(string? Text, bool Loading);

    string? _firstRoom;

    void Sync()
    {
        var want = new List<object>();
        var rooms = _app.FilteredRooms;
        want.AddRange(rooms);
        // the open chat jumping to the top (a message sent or received in it) takes the list up with it,
        // so it doesn't vanish above a scrolled list
        var first = rooms.FirstOrDefault()?.RoomId;
        if (first != null && _firstRoom != null && first != _firstRoom && first == _app.SelectedRoomId && _scroll.Offset.Y > 0)
        {
            var from = _scroll.Offset.Y;
            Anim.Run(300, t => _scroll.Offset = new Vector(0, from * (1 - Anim.EaseInOut(t))));
        }
        _firstRoom = first;
        var q = _app.Search.Trim();
        if (!Compact && q.Length >= 2)
        {
            want.Add(new SectionHeader(_app.SearchingMessages));
            want.AddRange(_app.MessageResults);
        }
        if (rooms.Count == 0 && (_app.Search.Length == 0 || (_app.MessageResults.Count == 0 && !_app.SearchingMessages)))
        {
            if (_app.Rooms.Count == 0) want.Add(new EmptyState(Compact ? null : Loc.T("Synchronizowanie czatów…"), true));
            else if (!Compact)
                want.Add(new EmptyState(Loc.T(_app.ShowRequests ? "Brak próśb o wiadomość" : _app.UnreadOnly ? "Brak nieprzeczytanych czatów" : _app.ShowArchived ? "Brak zarchiwizowanych czatów" : "Brak wyników"), false));
        }
        SyncList(_items, want, KeyOf, Same);
    }

    static string KeyOf(object o) => o switch
    {
        Room r => "r" + r.RoomId,
        SearchResult s => "s" + s.Message.EventId,
        SectionHeader => "h",
        EmptyState => "e",
        _ => o.GetHashCode().ToString(),
    };

    static bool Same(object a, object b) => (a, b) switch
    {
        (Room x, Room y) => x.SameAs(y),
        (SearchResult x, SearchResult y) => x.Message.EventId == y.Message.EventId && x.Message.Body == y.Message.Body,
        _ => Equals(a, b),
    };

    /// Updates `list` in place to match `want`, so rows that didn't change keep their controls.
    public static void SyncList(ObservableCollection<object> list, List<object> want, Func<object, string> key, Func<object, object, bool> same)
    {
        var wantKeys = want.Select(key).ToHashSet();
        for (var i = list.Count - 1; i >= 0; i--) if (!wantKeys.Contains(key(list[i]))) list.RemoveAt(i);
        for (var i = 0; i < want.Count; i++)
        {
            var k = key(want[i]);
            if (i < list.Count && key(list[i]) == k)
            {
                if (!same(list[i], want[i])) list[i] = want[i];
                continue;
            }
            var j = -1;
            for (var x = i + 1; x < list.Count; x++) if (key(list[x]) == k) { j = x; break; }
            if (j >= 0)
            {
                list.Move(j, i);
                if (!same(list[i], want[i])) list[i] = want[i];
            }
            else list.Insert(i, want[i]);
        }
        while (list.Count > want.Count) list.RemoveAt(list.Count - 1);
    }

    sealed class RowTemplate(Sidebar owner) : IRecyclingDataTemplate
    {
        public bool Match(object? data) => true;
        public Control? Build(object? param) => Build(param, null);
        public Control? Build(object? data, Control? existing)
        {
            switch (data)
            {
                case Room r:
                    if (existing is RoomRow row) { row.Set(r, owner.Compact); return row; }
                    return new RoomRow(r, owner.Compact);
                case SearchResult s:
                    return new SearchResultRow(s);
                case SectionHeader h:
                {
                    var p = K.H(6, K.Text(Loc.T("Wiadomości"), 11, FontWeight.SemiBold, Th.SecondaryB));
                    if (h.Searching) p.Children.Add(new Spinner(10).VCenter());
                    p.Margin = new Thickness(8, 12, 8, 2);
                    return p;
                }
                case EmptyState e:
                {
                    var p = K.V(8);
                    p.HorizontalAlignment = HorizontalAlignment.Center;
                    p.Margin = new Thickness(0, 40, 0, 0);
                    if (e.Loading) p.Children.Add(new Spinner(18).Center());
                    if (e.Text != null) p.Children.Add(K.Text(e.Text, 13, fg: Th.SecondaryB).Center());
                    return p;
                }
            }
            return new Control();
        }
    }
}

/// One chat in the list: avatar, name, last message and time, unread dot, muted bell.
public sealed class RoomRow : Border
{
    readonly AppModel _app = AppModel.Shared;
    Room _room;
    bool _compact;
    bool _hover;
    readonly Avatar _avatar;
    readonly TextBlock _name = K.Text("", 14);
    readonly TextBlock _preview = K.Text("", 12.5);
    readonly TextBlock _dotSep = K.Text("·", 12.5);
    readonly TextBlock _time = K.Text("", 12.5);
    readonly Control _muted = K.Icon(Symbol.AlertOff, 12, Th.SecondaryB, filled: true).VCenter().Margin(4, 0, 0, 0);
    readonly Border _unread = new() { Width = 11, Height = 11, CornerRadius = new CornerRadius(6), Background = Palette.MxBlue.Brush(), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(6, 0, 0, 0) };
    readonly Border _compactDot = new() { Width = 13, Height = 13, CornerRadius = new CornerRadius(7), Background = Palette.MxBlue.Brush(), BorderThickness = new Thickness(2), HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 3, 3, 0) };
    readonly Border _avatarHalo = new() { CornerRadius = new CornerRadius(29), Padding = new Thickness(5) };
    readonly Grid _full = new() { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto") };
    readonly Grid _compactBox = new();
    readonly List<IDisposable> _subs = new();

    public RoomRow(Room room, bool compact)
    {
        _room = room;
        _avatar = new Avatar(room.Avatar, room.DisplayName, 48);
        CornerRadius = new CornerRadius(10);
        Margin = new Thickness(0, 1);
        var bottom = new DockPanel();
        bottom.Children.Add(_time.Dock(Avalonia.Controls.Dock.Right));
        bottom.Children.Add(_dotSep.Dock(Avalonia.Controls.Dock.Right).Margin(4, 0));
        bottom.Children.Add(_preview);
        var texts = K.V(2, _name, bottom).VCenter().Margin(11, 0, 0, 0);
        _full.Children.Add(_avatar);
        _full.Children.Add(texts.Col(1));
        _full.Children.Add(K.H(0, _muted, _unread).VCenter().Col(2).Margin(4, 0, 0, 0));
        _compactDot.BorderBrush = Th.SidebarBg.Brush();
        _compactBox.Children.Add(_avatarHalo);
        _compactBox.Children.Add(_compactDot);
        _compactBox.HorizontalAlignment = HorizontalAlignment.Left;
        _compactBox.Margin = new Thickness(13, 0, 0, 0);
        this.OnHover(h => { _hover = h; Highlight(); });
        this.OnTap(() => _app.SelectedRoomId = _room.RoomId);
        ContextRequested += (_, _) => ContextMenu = RoomMenu.Build(_room);
        AttachedToVisualTree += (_, _) => _subs.Add(_app.Watch(() => { Highlight(); UpdatePreview(); }, nameof(AppModel.SelectedRoomId), "Typing"));
        DetachedFromVisualTree += (_, _) => { foreach (var s in _subs) s.Dispose(); _subs.Clear(); };
        Set(room, compact, force: true);
    }

    public void Set(Room room, bool compact, bool force = false)
    {
        if (!force && room.SameAs(_room) && compact == _compact) { _room = room; Highlight(); UpdatePreview(); return; }
        _room = room;
        _compact = compact;
        _avatar.Set(room.Avatar, room.DisplayName);
        _avatarHalo.Child = null; _full.Children.Remove(_avatar);
        if (compact) { _avatarHalo.Child = _avatar; Child = _compactBox; Padding = new Thickness(0, 1); ToolTip.SetTip(this, room.DisplayName); }
        else { _full.Children.Insert(0, _avatar); Child = _full; Padding = new Thickness(8, 6); ToolTip.SetTip(this, null); }
        _name.Text = room.DisplayName;
        _name.FontWeight = room.IsUnread ? FontWeight.Bold : FontWeight.Medium;
        _muted.IsVisible = room.IsMuted;
        _unread.IsVisible = room.IsUnread;
        _compactDot.IsVisible = room.IsUnread;
        UpdatePreview();
        Highlight();
    }

    void UpdatePreview()
    {
        var typing = _app.TypingNames(_room.RoomId).Count > 0;
        var fg = _room.IsUnread ? Th.PrimaryB : Th.SecondaryB;
        var w = _room.IsUnread ? FontWeight.SemiBold : FontWeight.Normal;
        foreach (var t in new[] { _preview, _dotSep, _time }) { t.Foreground = fg; t.FontWeight = w; }
        if (typing)
        {
            _preview.Text = Loc.T("pisze…");
            _preview.FontStyle = FontStyle.Italic;
            _dotSep.IsVisible = _time.IsVisible = false;
        }
        else
        {
            _preview.Text = _room.PreviewLine;
            _preview.FontStyle = FontStyle.Normal;
            _dotSep.IsVisible = _time.IsVisible = _room.PreviewLine.Length > 0;
            _time.Text = TimeFormat.Short(_room.LastDate);
        }
    }

    void Highlight()
    {
        var selected = _app.SelectedRoomId == _room.RoomId;
        if (_compact)
        {
            Background = Brushes.Transparent;
            _avatarHalo.Background = Palette.PrimaryFill(Th.Dark, selected ? 0.12 : _hover ? 0.06 : 0).Brush();
        }
        else Background = Palette.PrimaryFill(Th.Dark, selected ? 0.1 : _hover ? 0.05 : 0).Brush();
    }
}

public static class RoomMenu
{
    public static ContextMenu Build(Room room)
    {
        var app = AppModel.Shared;
        var m = new ContextMenu();
        MenuItem Item(string title, Action a, Symbol? icon = null)
        {
            var i = new MenuItem { Header = Loc.T(title) };
            if (icon is { } s) i.Icon = K.Icon(s, 16);
            i.Click += (_, _) => a();
            return i;
        }
        if (room.IsRequest)
        {
            m.Items.Add(Item("Akceptuj prośbę", () => _ = app.AcceptRequest(room.RoomId), Symbol.Checkmark));
            m.Items.Add(new Separator());
        }
        m.Items.Add(room.IsUnread
            ? Item("Oznacz jako przeczytane", () => app.MarkRead(room.RoomId), Symbol.MailRead)
            : Item("Oznacz jako nieprzeczytane", () => app.MarkUnread(room.RoomId), Symbol.MailUnread));
        m.Items.Add(Item(room.IsMuted ? "Włącz powiadomienia" : "Wycisz powiadomienia", () => app.SetMuted(room.RoomId, !room.IsMuted), room.IsMuted ? Symbol.Alert : Symbol.AlertOff));
        var hide = Item("Ukryj czat", () => app.HideChat(room), Symbol.EyeOff);
        ToolTip.SetTip(hide, Loc.T("Czat wróci na listę po nowej wiadomości"));
        m.Items.Add(hide);
        m.Items.Add(new Separator());
        if (!room.IsDm) m.Items.Add(Item("Opuść czat…", () => _ = app.LeaveChat(room), Symbol.SignOut));
        var del = Item("Usuń czat…", () => _ = app.DeleteChat(room), Symbol.Delete);
        del.Foreground = Palette.Rgb(0.93, 0.23, 0.23).Brush();
        m.Items.Add(del);
        return m;
    }
}

/// A message found by the sidebar search: chat, sender and the matching text.
public sealed class SearchResultRow : Border
{
    public SearchResultRow(SearchResult result)
    {
        var app = AppModel.Shared;
        var m = result.Message;
        var room = app.Rooms.FirstOrDefault(r => r.RoomId == result.RoomId);
        var name = room?.DisplayName ?? m.SenderName;
        var top = new DockPanel();
        top.Children.Add(K.Text(TimeFormat.Short(m.Date), 11.5, fg: Th.SecondaryB).Dock(Avalonia.Controls.Dock.Right).Margin(4, 0, 0, 0));
        top.Children.Add(K.Text(name, 13.5, FontWeight.Medium));
        var prefix = m.FromMe ? Loc.T("Ty: ") : room?.IsDm == false ? (m.SenderName.Split(' ').FirstOrDefault() is { Length: > 0 } f ? f + ": " : "") : "";
        var body = K.Text(prefix + m.Body, 12.5, fg: Th.SecondaryB, wrap: true, lines: 2);
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*") };
        g.Children.Add(new Avatar(room?.Avatar, name, 40).VCenter());
        g.Children.Add(K.V(2, top, body).Col(1).VCenter().Margin(11, 0, 0, 0));
        Child = g;
        Padding = new Thickness(8, 5);
        CornerRadius = new CornerRadius(10);
        Background = Brushes.Transparent;
        this.OnHover(h => Background = Palette.PrimaryFill(Th.Dark, h ? 0.05 : 0).Brush());
        this.OnTap(() => app.Open(result));
    }
}

/// A row of chips that scrolls sideways when it doesn't fit (wheel, or dragged with the mouse);
/// the edge with more chips past it fades out.
public sealed class ChipStrip : Border
{
    public static bool Dragged;
    readonly ScrollViewer _scroll;
    Point? _dragStart;
    double _startOffset;

    public ChipStrip(Control content)
    {
        _scroll = new ScrollViewer
        {
            Content = content, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Hidden,
            VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled,
        };
        Child = _scroll;
        _scroll.ScrollChanged += (_, _) => UpdateMask();
        _scroll.SizeChanged += (_, _) => UpdateMask();
        _scroll.PointerWheelChanged += (_, e) =>
        {
            if (_scroll.Extent.Width <= _scroll.Viewport.Width) return;
            _scroll.Offset = new Vector(Math.Clamp(_scroll.Offset.X - (e.Delta.Y + e.Delta.X) * 40, 0, _scroll.Extent.Width - _scroll.Viewport.Width), 0);
            e.Handled = true;
        };
        AddHandler(PointerPressedEvent, (_, e) => { _dragStart = e.GetPosition(this); _startOffset = _scroll.Offset.X; }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
        AddHandler(PointerMovedEvent, (_, e) =>
        {
            if (_dragStart is not { } s || !e.GetCurrentPoint(this).Properties.IsLeftButtonPressed) return;
            var dx = e.GetPosition(this).X - s.X;
            if (!Dragged && Math.Abs(dx) < 4) return;
            var max = _scroll.Extent.Width - _scroll.Viewport.Width;
            if (max <= 0) return;
            Dragged = true;
            _scroll.Offset = new Vector(Math.Clamp(_startOffset - dx, 0, max), 0);
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
        AddHandler(PointerReleasedEvent, (_, _) =>
        {
            _dragStart = null;
            // the chip under the pointer sees the release after this; clear the flag after it
            Avalonia.Threading.Dispatcher.UIThread.Post(() => Dragged = false);
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
    }

    void UpdateMask()
    {
        var max = _scroll.Extent.Width - _scroll.Viewport.Width;
        var left = _scroll.Offset.X > 1;
        var right = _scroll.Offset.X < max - 1;
        var w = Math.Max(1, Bounds.Width);
        var f = 22 / w;
        OpacityMask = !left && !right ? null : new LinearGradientBrush
        {
            StartPoint = new RelativePoint(0, 0.5, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 0.5, RelativeUnit.Relative),
            GradientStops =
            {
                new GradientStop(left ? Colors.Transparent : Colors.Black, 0), new GradientStop(Colors.Black, f),
                new GradientStop(Colors.Black, 1 - f), new GradientStop(right ? Colors.Transparent : Colors.Black, 1),
            },
        };
    }
}
