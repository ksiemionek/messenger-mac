using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using FluentIcons.Common;

namespace Messenger.UI;

public sealed class MessagesListResponse
{
    public List<Message> Messages { get; set; } = new();
    public long? OldestTs { get; set; }
}

/// Right-hand "chat info" panel laid out like Messenger's on the phone: the header with round shortcuts,
/// then grouped cards (members, media, actions, privacy); some rows open a sub-page.
public sealed class ChatInfoView : DockPanel
{
    enum Page { Main, Customize, Themes, Nicknames, Members, Media }

    readonly AppModel _app = AppModel.Shared;
    readonly Room _initialRoom;
    readonly ConversationModel _conv;
    readonly Action<string> _openImage;
    readonly Action<string> _jump;
    readonly Action _openSearch;
    readonly List<IDisposable> _subs = new();
    Page _page = Page.Main;
    bool _adminsOnly;
    readonly Border _body = new();
    readonly Border _errorBar = new() { Padding = new Thickness(10) };
    ScrollViewer? _scroll;

    public ChatInfoView(Room room, ConversationModel conv, Action<string> openImage, Action<string> jump, Action openSearch)
    {
        _initialRoom = room;
        _conv = conv;
        _openImage = openImage;
        _jump = jump;
        _openSearch = openSearch;
        MinWidth = 260;
        Children.Add(_errorBar.Dock(Avalonia.Controls.Dock.Bottom));
        Children.Add(_body);
        Build();
        AttachedToVisualTree += (_, _) =>
        {
            _subs.Add(_conv.Watch(Rebuild, nameof(ConversationModel.Settings), nameof(ConversationModel.Members)));
            _subs.Add(_conv.Watch(UpdateError, nameof(ConversationModel.SettingsError)));
            _subs.Add(_app.Watch(Rebuild, nameof(AppModel.Rooms), nameof(AppModel.Themes)));
            if (_app.Themes.Count == 0) _ = _app.LoadThemes();
            if (_conv.Members.Count == 0) _ = _conv.LoadMembers();
        };
        DetachedFromVisualTree += (_, _) => { foreach (var s in _subs) s.Dispose(); _subs.Clear(); };
        KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape && _page != Page.Main) { Go(_page == Page.Themes ? Page.Customize : Page.Main); e.Handled = true; }
        };
        UpdateError();
    }

    Room Room => _app.Rooms.FirstOrDefault(r => r.RoomId == _initialRoom.RoomId) ?? _initialRoom;
    RoomSettings? Settings => _conv.Settings;
    bool IsGroup => !(Settings?.IsDm ?? Room.IsDm);
    ChatTheme Theme => _conv.Theme(Th.Dark);
    bool IAmAdmin => Settings?.IsAdmin == true;
    /// Admin actions show when we're an admin, or when we don't know who the admins are yet.
    bool CanManage => IAmAdmin || Settings?.AdminsKnown != true;
    bool Left => Settings?.Left == true;

    void Go(Page p)
    {
        _page = p;
        _scroll = null;
        Build();
    }

    /// Model changed: redraw the current page in place (keeping the scroll position). The media and theme
    /// pages hold their own state, so they're left alone.
    void Rebuild()
    {
        if (_page is Page.Media or Page.Themes or Page.Nicknames) return;
        var offset = _scroll?.Offset;
        Build();
        if (offset is { } o && _scroll != null) Avalonia.Threading.Dispatcher.UIThread.Post(() => _scroll.Offset = o, Avalonia.Threading.DispatcherPriority.Loaded);
    }

    void Build()
    {
        _body.Child = _page switch
        {
            Page.Main => Scroll(MainPage()),
            Page.Customize => Subpage("Dostosuj", Page.Main, Scroll(CustomizePage())),
            Page.Themes => Subpage("Motyw", Page.Customize, new ThemePickerPage(_conv)),
            Page.Nicknames => Subpage("Nicki", Page.Main, new NicknamesPage(_conv)),
            Page.Members => Subpage("Członkowie", Page.Main, Scroll(MembersPage())),
            Page.Media => Subpage("Multimedia, linki i pliki", Page.Main, new MediaAndFilesPage(_conv, _openImage, _jump)),
            _ => null,
        };
    }

    Control Scroll(Control content)
    {
        _scroll = new ScrollViewer { Content = content, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
        return _scroll;
    }

    void UpdateError()
    {
        if (_conv.SettingsError is { } err)
        {
            var row = new DockPanel();
            var close = new IconButton(K.Icon(Symbol.Dismiss, 12, Th.SecondaryB), () => _conv.SettingsError = null);
            row.Children.Add(close.Dock(Avalonia.Controls.Dock.Right));
            row.Children.Add(K.Icon(Symbol.Warning, 14, Palette.Rgb(1, 0.6, 0).Brush(), filled: true).Align(v: VerticalAlignment.Top).Margin(0, 1, 6, 0).Dock(Avalonia.Controls.Dock.Left));
            row.Children.Add(K.Text(Loc.F("Messenger odrzucił zmianę: %@", err), 11.5, wrap: true, lines: 0));
            _errorBar.Child = row;
            _errorBar.Background = Palette.Rgb(1, 0.6, 0, 0.1).Brush();
            _errorBar.IsVisible = true;
        }
        else _errorBar.IsVisible = false;
    }

    // MARK: main page

    Control MainPage()
    {
        var room = Room;
        var v = K.V(18);
        v.Margin = new Thickness(12, 0, 12, 12);
        v.Children.Add(Header(room));
        if (Settings?.MessageRequest == true || room.IsRequest) v.Children.Add(RequestCard(room));
        if (Left)
        {
            var t = K.Text(Loc.T("Nie jesteś już członkiem tej grupy."), 13.5, fg: Th.SecondaryB);
            t.HorizontalAlignment = HorizontalAlignment.Center;
            v.Children.Add(t);
        }
        if (IsGroup && _conv.Members.Count > 0) v.Children.Add(MembersCard());
        v.Children.Add(Card("Multimedia, linki i pliki", null,
            new MediaStrip(_conv, _openImage, _jump),
            Row(IconLead(Symbol.ImageMultiple), "Zobacz multimedia, linki i pliki", () => Go(Page.Media))));
        var actions = new List<Control> { MuteRow(room) };
        if (!IsGroup) actions.Add(Row(IconLead(Symbol.People), Loc.F("Utwórz czat grupowy z: %@", room.DisplayName), CreateGroup, raw: true));
        actions.Add(Row(IconLead(Symbol.MailUnread), "Oznacz jako nieprzeczytane", () => _app.MarkUnread(room.RoomId)));
        if (Settings?.ThreadUrl is { Length: > 0 } url) actions.Add(Row(IconLead(Symbol.Globe), "Otwórz w przeglądarce", () => K.OpenUrl(url)));
        v.Children.Add(Card("Działania", null, actions.ToArray()));
        v.Children.Add(Card("Prywatność i wsparcie", null, PrivacyRows(room).ToArray()));
        return v;
    }

    Control Header(Room room)
    {
        var v = K.V(8);
        v.Margin = new Thickness(0, 20, 0, 0);
        v.HorizontalAlignment = HorizontalAlignment.Stretch;
        v.Children.Add(new Avatar(room.Avatar, room.DisplayName, 84).Center());
        var name = K.Text(room.DisplayName, 18, FontWeight.Bold, wrap: true, lines: 0);
        name.TextAlignment = TextAlignment.Center;
        name.HorizontalAlignment = HorizontalAlignment.Center;
        v.Children.Add(name);
        if (IsGroup && Settings?.CanRename == true && !Left)
        {
            var link = K.Text(Loc.T("Zmień nazwę lub obraz"), 12.5, FontWeight.Medium, Theme.Accent.Brush());
            link.HorizontalAlignment = HorizontalAlignment.Center;
            link.Cursor = new Cursor(StandardCursorType.Hand);
            link.OnTap(() =>
            {
                var menu = new MenuFlyout();
                menu.Items.Add(MenuItem("Zmień nazwę", Rename));
                if (Settings?.CanChangePhoto == true) menu.Items.Add(MenuItem("Zmień zdjęcie…", () => _ = _conv.ChooseGroupPhoto()));
                menu.ShowAt(link);
            });
            v.Children.Add(link);
        }
        if (Settings?.Encrypted == true)
        {
            var enc = K.H(4, K.Icon(Symbol.LockClosed, 12, Th.SecondaryB, filled: true), K.Text(Loc.T("Pełne szyfrowanie end-to-end"), 11, fg: Th.SecondaryB));
            enc.HorizontalAlignment = HorizontalAlignment.Center;
            v.Children.Add(enc);
        }
        var buttons = K.H(14);
        buttons.HorizontalAlignment = HorizontalAlignment.Center;
        buttons.Margin = new Thickness(0, 6, 0, 0);
        if (!IsGroup && Settings?.ProfileUrl is { Length: > 0 } profile)
            buttons.Children.Add(CircleButton(Symbol.Person, "Profil", () => K.OpenUrl(profile)));
        buttons.Children.Add(CircleButton(room.IsMuted ? Symbol.AlertOff : Symbol.Alert, room.IsMuted ? "Wyciszony" : "Wycisz",
            () => _app.SetMuted(room.RoomId, !room.IsMuted)));
        buttons.Children.Add(CircleButton(Symbol.Search, "Szukaj", _openSearch));
        buttons.Children.Add(CircleButton(Symbol.Color, "Dostosuj", () => Go(Page.Customize)));
        v.Children.Add(buttons);
        return v;
    }

    Control RequestCard(Room room)
    {
        var v = K.V(10,
            K.Text(IsGroup ? Loc.T("Zaproszono cię do tej rozmowy.") : Loc.F("%@ chce do ciebie napisać.", room.DisplayName), 13.5, FontWeight.Medium, wrap: true, lines: 0),
            K.Text(Loc.T("Dopóki nie zaakceptujesz prośby, nadawca nie zobaczy, że przeczytano wiadomości."), 11, fg: Th.SecondaryB, wrap: true, lines: 0));
        var del = Dialogs.SecondaryButton(Loc.T("Usuń"));
        del.Foreground = Brushes.Red;
        del.Click += (_, _) => _ = _app.DeleteChat(room);
        var accept = Dialogs.PrimaryButton(Loc.T("Akceptuj"));
        accept.Click += (_, _) => _ = _app.AcceptRequest(room.RoomId);
        var row = new DockPanel();
        row.Children.Add(accept.Dock(Avalonia.Controls.Dock.Right));
        row.Children.Add(del.Align(h: HorizontalAlignment.Left));
        v.Children.Add(row);
        return new Border { Child = v, Padding = new Thickness(12), CornerRadius = new CornerRadius(12), Background = Palette.PrimaryFill(Th.Dark, 0.05).Brush() };
    }

    List<Member> SortedMembers => _conv.Members
        .OrderBy(m => m.IsMe)
        .ThenBy(m => !m.IsAdmin)
        .ThenBy(m => _conv.DisplayName(m.UserId, m.Name), StringComparer.CurrentCulture)
        .ToList();

    static string FirstName(string s) => s.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? s;

    Control MembersCard()
    {
        var all = K.Text(Loc.T("Zobacz wszystko"), 12.5, FontWeight.Medium, Theme.Accent.Brush());
        all.Cursor = new Cursor(StandardCursorType.Hand);
        all.OnTap(() => Go(Page.Members));
        var strip = K.H(10);
        strip.Margin = new Thickness(10, 8);
        if (!Left)
        {
            var add = K.V(5,
                new Border { Width = 44, Height = 44, CornerRadius = new CornerRadius(22), Background = Palette.SecondaryFill(Th.Dark, 0.16).Brush(), Child = K.Icon(Symbol.Add, 19, Th.PrimaryB).Center() },
                K.Text(Loc.T("Dodaj"), 10.5).With(t => t.HorizontalAlignment = HorizontalAlignment.Center));
            add.Width = 52;
            add.Background = Brushes.Transparent;
            add.Cursor = new Cursor(StandardCursorType.Hand);
            add.OnTap(() => AddMembersSheet.Show(_conv));
            strip.Children.Add(add);
        }
        foreach (var m in SortedMembers.Take(12))
        {
            var cell = K.V(5, new Avatar(m.Avatar, m.Name, 44).With(a => a.HorizontalAlignment = HorizontalAlignment.Center),
                K.Text(m.IsMe ? Loc.T("Ty") : FirstName(_conv.DisplayName(m.UserId, m.Name)), 10.5).With(t => { t.HorizontalAlignment = HorizontalAlignment.Center; t.TextTrimming = TextTrimming.CharacterEllipsis; }));
            cell.Width = 52;
            cell.Background = Brushes.Transparent;
            cell.Cursor = new Cursor(StandardCursorType.Hand);
            cell.OnTap(() => Go(Page.Members));
            strip.Children.Add(cell);
        }
        var scroller = new ScrollViewer { Content = strip, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled };
        // a plain wheel scrolls the strip sideways
        scroller.AddHandler(PointerWheelChangedEvent, (_, e) =>
        {
            if (scroller.Extent.Width <= scroller.Viewport.Width) return;
            scroller.Offset = scroller.Offset.WithX(Math.Clamp(scroller.Offset.X - (e.Delta.Y + e.Delta.X) * 50, 0, scroller.Extent.Width - scroller.Viewport.Width));
            e.Handled = true;
        }, Avalonia.Interactivity.RoutingStrategies.Tunnel);
        return Card(Loc.F("%d członków", _conv.Members.Count), all, scroller);
    }

    Control MuteRow(Room room)
    {
        if (room.IsMuted) return Row(IconLead(Symbol.Alert), "Wyłącz wyciszenie", () => _app.SetMuted(room.RoomId, false));
        Control row = null!;
        row = Row(IconLead(Symbol.AlertOff), "Wycisz powiadomienia", () =>
        {
            var menu = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedLeft };
            menu.Items.Add(MenuItem("Na 15 minut", () => _app.SetMuted(room.RoomId, true, 15)));
            menu.Items.Add(MenuItem("Na 1 godzinę", () => _app.SetMuted(room.RoomId, true, 60)));
            menu.Items.Add(MenuItem("Na 8 godzin", () => _app.SetMuted(room.RoomId, true, 480)));
            menu.Items.Add(MenuItem("Na 24 godziny", () => _app.SetMuted(room.RoomId, true, 1440)));
            menu.Items.Add(new Separator());
            menu.Items.Add(MenuItem("Do odwołania", () => _app.SetMuted(room.RoomId, true)));
            menu.ShowAt(row);
        });
        return row;
    }

    List<Control> PrivacyRows(Room room)
    {
        var rows = new List<Control>();
        if (Settings?.Encrypted == true)
        {
            var text = K.V(1, K.Text(Loc.T("Pełne szyfrowanie end-to-end"), 14),
                K.Text(Loc.T("Wiadomości i połączenia są zabezpieczone szyfrowaniem end-to-end."), 11, fg: Th.SecondaryB, wrap: true, lines: 0));
            var r = new DockPanel { Margin = new Thickness(10, 8) };
            r.Children.Add(IconLead(Symbol.LockClosed).Align(v: VerticalAlignment.Top).Margin(0, 0, 12, 0).Dock(Avalonia.Controls.Dock.Left));
            r.Children.Add(text);
            rows.Add(r);
        }
        if (IsGroup)
        {
            var others = SortedMembers.Where(m => !m.IsMe).ToList();
            if (others.Count > 0)
            {
                Control row = null!;
                row = Row(IconLead(Symbol.HandRight), "Zablokuj członka grupy", () =>
                {
                    var menu = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedLeft };
                    foreach (var m in others)
                    {
                        var name = _conv.DisplayName(m.UserId, m.Name);
                        menu.Items.Add(MenuItem(name, () => _ = _app.SetBlocked(room, m.UserId, name, true), raw: true));
                    }
                    menu.ShowAt(row);
                });
                rows.Add(row);
            }
        }
        else if (Settings?.Blocked == true)
            rows.Add(Row(IconLead(Symbol.HandRightOff), "Odblokuj", () => _ = _app.SetBlocked(room, null, room.DisplayName, false)));
        else
            rows.Add(Row(IconLead(Symbol.HandRight), "Zablokuj", () => _ = _app.SetBlocked(room, null, room.DisplayName, true)));
        if (IsGroup && !Left)
            rows.Add(Row(IconLead(Symbol.ArrowExit, Brushes.Red), "Opuść czat", () => _ = _app.LeaveChat(room), fg: Brushes.Red));
        rows.Add(Row(IconLead(Symbol.Delete, Brushes.Red), "Usuń czat", () => _ = _app.DeleteChat(room), fg: Brushes.Red));
        return rows;
    }

    void CreateGroup()
    {
        var room = Room;
        if ((Settings?.DmUserId ?? room.DmUserId) is { } uid)
            _app.ComposePreset = [new Person { Id = uid, Mxid = uid, Name = room.DisplayName, Avatar = room.Avatar, RoomId = room.RoomId }];
        _app.ComposingNew = true;
    }

    async void Rename()
    {
        var name = await Dialogs.Prompt(Loc.T("Zmień nazwę czatu"), Loc.T("Nazwa"), Room.Name, Loc.T("Zapisz"));
        if (name != null) _conv.Rename(name);
    }

    // MARK: sub-pages

    Control CustomizePage()
    {
        var v = K.V(2);
        v.Margin = new Thickness(8);
        v.Children.Add(Row(new ThemeIcon(Theme, Settings?.Theme?.IconUrl, 26), "Motyw", () => Go(Page.Themes)));
        Control emojiRow = null!;
        var emoji = new TextBlock { Text = _conv.QuickEmoji, FontSize = 21, FontFamily = Th.EmojiFont, Width = 26, Height = 26, TextAlignment = TextAlignment.Center };
        emojiRow = Row(emoji, "Szybka reakcja", () =>
        {
            FloatingPanel.Show(emojiRow, new EmojiPicker(EmojiPicker.Mode.Insert, null, e =>
            {
                _conv.SetQuickEmoji(e);
                FloatingPanel.CloseAll();
            }), PlacementMode.Left);
        });
        v.Children.Add(emojiRow);
        v.Children.Add(Row(new TextBlock { Text = "Aa", FontSize = 17, FontWeight = FontWeight.Bold, Width = 26, TextAlignment = TextAlignment.Center, VerticalAlignment = VerticalAlignment.Center }, "Nicki", () => Go(Page.Nicknames)));
        if (IsGroup && Settings?.CanRename == true && !Left)
        {
            v.Children.Add(Row(IconLead(Symbol.Edit), "Zmień nazwę czatu", Rename));
            if (Settings?.CanChangePhoto == true)
                v.Children.Add(Row(IconLead(Symbol.Image), "Zmień zdjęcie grupy", () => _ = _conv.ChooseGroupPhoto()));
        }
        return v;
    }

    Control MembersPage()
    {
        var v = K.V(2);
        v.Margin = new Thickness(8);
        var tabs = new PillTabs([Loc.T("Wszyscy"), Loc.T("Administratorzy")], _adminsOnly ? 1 : 0, i => { _adminsOnly = i == 1; Rebuild(); });
        tabs.Margin = new Thickness(4, 0, 4, 4);
        v.Children.Add(tabs);
        var members = SortedMembers;
        v.Children.Add(K.Text(Loc.F("%d użytkowników", members.Count), 11, fg: Th.SecondaryB).Margin(10, 0, 10, 2));
        if (!Left && !_adminsOnly)
        {
            var add = new DockPanel { Margin = new Thickness(10, 5), Background = Brushes.Transparent, Cursor = new Cursor(StandardCursorType.Hand) };
            add.Children.Add(new Border { Width = 36, Height = 36, CornerRadius = new CornerRadius(18), Background = Palette.SecondaryFill(Th.Dark, 0.18).Brush(), Child = K.Icon(Symbol.Add, 18, Th.PrimaryB).Center(), Margin = new Thickness(0, 0, 10, 0) }.Dock(Avalonia.Controls.Dock.Left));
            add.Children.Add(K.Text(Loc.T("Dodaj osoby"), 14, FontWeight.Medium).VCenter());
            add.OnTap(() => AddMembersSheet.Show(_conv));
            v.Children.Add(add);
        }
        foreach (var m in members.Where(m => !_adminsOnly || m.IsAdmin)) v.Children.Add(MemberRow(m));
        if (!CanManage && !Left)
            v.Children.Add(K.Text(Loc.T("Tylko administratorzy mogą usuwać osoby i zmieniać ich uprawnienia."), 11, fg: Th.SecondaryB, wrap: true, lines: 0).Margin(10, 10, 10, 10));
        return v;
    }

    Control MemberRow(Member m)
    {
        var room = Room;
        var name = _conv.DisplayName(m.UserId, m.Name);
        var row = new DockPanel { Margin = new Thickness(10, 5) };
        row.Children.Add(new Avatar(m.Avatar, m.Name, 36).Margin(0, 0, 10, 0).Dock(Avalonia.Controls.Dock.Left));
        var more = new Border
        {
            Width = 28, Height = 28, CornerRadius = new CornerRadius(14), Background = Palette.SecondaryFill(Th.Dark, 0.16).Brush(),
            Child = K.Icon(Symbol.MoreHorizontal, 15, Th.SecondaryB, filled: true).Center(), Cursor = new Cursor(StandardCursorType.Hand),
            VerticalAlignment = VerticalAlignment.Center,
        };
        more.OnTap(() =>
        {
            var menu = new MenuFlyout { Placement = PlacementMode.BottomEdgeAlignedRight };
            if (m.IsMe)
            {
                if (!Left) menu.Items.Add(MenuItem("Opuść czat", () => _ = _app.LeaveChat(room), red: true));
            }
            else
            {
                if (ProfileUrl(m.UserId) is { } url) menu.Items.Add(MenuItem("Zobacz profil na Facebooku", () => K.OpenUrl(url)));
                if (CanManage && !Left)
                    menu.Items.Add(m.IsAdmin
                        ? MenuItem("Usuń uprawnienia administratora", () => _ = _conv.SetAdmin(m, false))
                        : MenuItem("Nadaj uprawnienia administratora", () => _ = _conv.SetAdmin(m, true)));
                menu.Items.Add(MenuItem("Wyślij wiadomość", () => _ = _app.OpenDm(new Person { Id = FacebookId(m.UserId) ?? m.UserId, Mxid = m.UserId, Name = m.Name, Avatar = m.Avatar })));
                menu.Items.Add(new Separator());
                menu.Items.Add(MenuItem("Zablokuj", () => _ = _app.SetBlocked(room, m.UserId, name, true)));
                if (CanManage && !Left) menu.Items.Add(MenuItem("Usuń z grupy", () => _ = _conv.RemoveMember(m, name), red: true));
            }
            if (menu.Items.Count > 0) menu.ShowAt(more);
        });
        row.Children.Add(more.Dock(Avalonia.Controls.Dock.Right));
        var text = K.V(1, K.Text(m.IsMe ? Loc.T("Ty") : name, 14, FontWeight.Medium));
        var sub = new[] { _conv.Nickname(m.UserId) != null && !m.IsMe ? m.Name : null, m.IsAdmin ? Loc.T("Administrator") : null }.OfType<string>().ToList();
        if (sub.Count > 0) text.Children.Add(K.Text(string.Join(" · ", sub), 11, fg: Th.SecondaryB));
        row.Children.Add(text.VCenter());
        return row;
    }

    /// "@fb_123:local" → "123"
    public static string? FacebookId(string userId)
    {
        if (!userId.StartsWith("@fb_")) return null;
        var colon = userId.IndexOf(':');
        return colon > 4 ? userId[4..colon] : null;
    }

    public static string? ProfileUrl(string userId) => FacebookId(userId) is { } id ? $"https://www.facebook.com/{id}" : null;

    // MARK: building blocks

    static Control IconLead(Symbol s, IBrush? fg = null) =>
        new Border { Width = 26, Height = 26, Child = K.Icon(s, 17, fg ?? Th.PrimaryB).Center() };

    static MenuItem MenuItem(string title, Action a, bool red = false, bool raw = false)
    {
        var i = new MenuItem { Header = raw ? title : Loc.T(title) };
        if (red) i.Foreground = Brushes.Red;
        i.Click += (_, _) => a();
        return i;
    }

    /// Full-width row with a Messenger-like hover highlight.
    public static Control Row(Control leading, string title, Action action, IBrush? fg = null, bool raw = false)
    {
        var label = K.Text(raw ? title : Loc.T(title), 14, fg: fg, wrap: true, lines: 2);
        var h = new DockPanel();
        h.Children.Add(leading.VCenter().Margin(0, 0, 12, 0).Dock(Avalonia.Controls.Dock.Left));
        h.Children.Add(label.VCenter());
        var b = new Border { Child = h, Padding = new Thickness(10, 8), CornerRadius = new CornerRadius(8), Background = Brushes.Transparent, Cursor = new Cursor(StandardCursorType.Hand) };
        var hover = false; var pressed = false;
        void Paint() => b.Background = Palette.PrimaryFill(Th.Dark, pressed ? 0.12 : hover ? 0.06 : 0).Brush();
        b.OnHover(x => { hover = x; Paint(); });
        b.PointerPressed += (_, e) => { if (e.GetCurrentPoint(b).Properties.IsLeftButtonPressed) { pressed = true; Paint(); } };
        b.PointerCaptureLost += (_, _) => { pressed = false; Paint(); };
        b.OnTap(() => { pressed = false; Paint(); action(); });
        return b;
    }

    /// A titled group of rows on a soft rounded background, like the phone app's.
    static Control Card(string title, Control? trailing, params Control[] rows)
    {
        var head = new DockPanel { Margin = new Thickness(6, 0) };
        if (trailing != null) head.Children.Add(trailing.Dock(Avalonia.Controls.Dock.Right));
        head.Children.Add(K.Text(Loc.T(title), 13, FontWeight.SemiBold, Th.SecondaryB));
        var body = K.V(0, rows);
        return K.V(6, head, new Border { Child = body, Padding = new Thickness(4), CornerRadius = new CornerRadius(12), Background = Palette.PrimaryFill(Th.Dark, 0.05).Brush() });
    }

    static Control CircleButton(Symbol icon, string title, Action action)
    {
        var circle = new Border { Width = 38, Height = 38, CornerRadius = new CornerRadius(19), Background = Palette.SecondaryFill(Th.Dark, 0.16).Brush(), Child = K.Icon(icon, 17, Th.PrimaryB, filled: true).Center() };
        var v = K.V(5, circle.With(c => c.HorizontalAlignment = HorizontalAlignment.Center), K.Text(Loc.T(title), 10.5).With(t => t.HorizontalAlignment = HorizontalAlignment.Center));
        v.Width = 54;
        v.Background = Brushes.Transparent;
        v.Cursor = new Cursor(StandardCursorType.Hand);
        v.OnHover(h => circle.Opacity = h ? 0.75 : 1);
        v.OnTap(action);
        return v;
    }

    Control Subpage(string title, Page back, Control content)
    {
        var dock = new DockPanel();
        var backB = new Border
        {
            Width = 30, Height = 30, CornerRadius = new CornerRadius(15), Background = Palette.SecondaryFill(Th.Dark, 0.12).Brush(),
            Child = K.Icon(Symbol.ChevronLeft, 15, Th.PrimaryB).Center(), Cursor = new Cursor(StandardCursorType.Hand),
        };
        backB.OnTap(() => Go(back));
        var head = K.H(8, backB, K.Text(Loc.T(title), 16, FontWeight.SemiBold).VCenter());
        head.Margin = new Thickness(12, 10);
        dock.Children.Add(head.Dock(Avalonia.Controls.Dock.Top));
        dock.Children.Add(new Border { Height = 1, Background = Th.Separator.Brush() }.Dock(Avalonia.Controls.Dock.Top));
        dock.Children.Add(content);
        Focusable = true;
        return dock;
    }
}

/// A square cell: as tall as it is wide.
public sealed class Square : Decorator
{
    protected override Size MeasureOverride(Size available)
    {
        var w = double.IsInfinity(available.Width) ? 100 : available.Width;
        Child?.Measure(new Size(w, w));
        return new Size(w, w);
    }

    protected override Size ArrangeOverride(Size final)
    {
        Child?.Arrange(new Rect(final));
        return final;
    }
}

/// A photo or video thumbnail cell (video with a play badge).
static class MediaCell
{
    public static Control Make(Message m, double maxPoint, double radius, double playSize, Action open)
    {
        var media = m.Media!;
        var isVideo = m.Kind == "video";
        var g = new Grid { Background = Palette.SecondaryFill(Th.Dark, 0.1).Brush() };
        g.Children.Add(new RemoteImage(isVideo ? (media.Thumb ?? media.Url) : media.Url, maxPoint));
        if (isVideo)
            g.Children.Add(K.Icon(Symbol.PlayCircle, playSize, Brushes.White, filled: true).Center().With(i => i.Effect = new DropShadowEffect { BlurRadius = 6, OffsetX = 0, OffsetY = 0, Opacity = 0.5 }));
        var cell = new Square { Child = new Border { Child = g, CornerRadius = new CornerRadius(radius), ClipToBounds = true }, Cursor = new Cursor(StandardCursorType.Hand) };
        cell.OnTap(open);
        return cell;
    }
}

/// The newest few photos and videos of the chat, as a row of thumbnails.
public sealed class MediaStrip : Border
{
    public MediaStrip(ConversationModel conv, Action<string> openImage, Action<string> jump)
    {
        _ = Load(conv, openImage, jump);
    }

    async Task Load(ConversationModel conv, Action<string> openImage, Action<string> jump)
    {
        MessagesListResponse? r = null;
        try { r = await Engine.Shared.Request<MessagesListResponse>("GET", conv.Path + "/media", new Dictionary<string, string> { ["kind"] = "media" }); } catch { }
        var items = (r?.Messages ?? new()).Where(m => m.Media != null).Take(4).ToList();
        if (items.Count == 0) return;
        var grid = new UniformGrid { Columns = 4, Margin = new Thickness(6) };
        foreach (var m in items)
            grid.Children.Add(MediaCell.Make(m, 100, 6, 18, () => { if (m.Kind == "video") jump(m.EventId); else openImage(m.Media!.Url); }).Margin(2, 0));
        for (var i = items.Count; i < 4; i++) grid.Children.Add(new Square().Margin(2, 0));
        Child = grid;
    }
}

/// Two or three tabs in a grey capsule, the chosen one on a lighter pill that slides between them.
public sealed class PillTabs : Border
{
    readonly Border _pill;
    readonly List<TextBlock> _labels = new();
    int _selected;
    double _x;
    IDisposable? _anim;

    public PillTabs(IReadOnlyList<string> titles, int selected, Action<int> onChange)
    {
        _selected = selected;
        Padding = new Thickness(3);
        CornerRadius = new CornerRadius(999);
        Background = Palette.SecondaryFill(Th.Dark, 0.12).Brush();
        var grid = new Grid { ColumnDefinitions = new ColumnDefinitions(string.Join(",", titles.Select(_ => "*"))) };
        _pill = new Border { CornerRadius = new CornerRadius(999), Background = Palette.SecondaryFill(Th.Dark, 0.28).Brush(), Height = 26, HorizontalAlignment = HorizontalAlignment.Stretch };
        Grid.SetColumnSpan(_pill, 1);
        grid.Children.Add(_pill);
        for (var i = 0; i < titles.Count; i++)
        {
            var idx = i;
            var t = K.Text(titles[i], 12.5, FontWeight.SemiBold).Center();
            var cell = new Border { Child = t, Height = 26, Background = Brushes.Transparent, Cursor = new Cursor(StandardCursorType.Hand) }.Col(i);
            cell.OnTap(() =>
            {
                if (idx == _selected) return;
                var from = _x;
                _selected = idx;
                var to = Target();
                _anim?.Dispose();
                _anim = Anim.Run(220, p => { _x = from + (to - from) * Anim.EaseOut(p); _pill.RenderTransform = new TranslateTransform(_x, 0); },
                    () => onChange(idx));
            });
            grid.Children.Add(cell);
        }
        Child = grid;
        grid.SizeChanged += (_, _) => { _x = Target(); _pill.RenderTransform = new TranslateTransform(_x, 0); };
    }

    double Target() => Child is Grid g && g.ColumnDefinitions.Count > 0 ? _selected * g.Bounds.Width / g.ColumnDefinitions.Count : 0;
}

/// Theme swatch: Messenger's icon image when we have one, else the bubble gradient.
public sealed class ThemeIcon : Border
{
    public ThemeIcon(ChatTheme theme, string? iconUrl, double size)
    {
        Width = Height = size;
        CornerRadius = new CornerRadius(size / 2);
        ClipToBounds = true;
        Background = Palette.Vertical(theme.Colors.Count == 1 ? [theme.Colors[0], theme.Colors[0]] : theme.Colors);
        if (!string.IsNullOrEmpty(iconUrl)) Child = new RemoteImage(iconUrl, size);
    }
}

public sealed class ThemePickerPage : ScrollViewer
{
    readonly AppModel _app = AppModel.Shared;
    readonly ConversationModel _conv;
    /// The theme picked in the grid but not applied yet: the preview shows it until "Zastosuj".
    ThemeInfo? _pending;
    readonly Border _preview = new() { Height = 110, CornerRadius = new CornerRadius(12), ClipToBounds = true };
    readonly Border _confirm = new();
    readonly UniformGrid _grid = new() { Columns = 3, Margin = new Thickness(0, 4, 0, 0) };
    readonly List<IDisposable> _subs = new();

    public ThemePickerPage(ConversationModel conv)
    {
        _conv = conv;
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
        var note = K.Text(Loc.T("Motyw zmienia się dla wszystkich osób w czacie, także w Messengerze na telefonie."), 11, fg: Th.SecondaryB, wrap: true, lines: 0);
        var v = K.V(12, _preview, _confirm, _grid, note);
        v.Margin = new Thickness(14);
        Content = v;
        Refresh();
        AttachedToVisualTree += (_, _) => _subs.Add(_app.Watch(Refresh, nameof(AppModel.Themes)));
        DetachedFromVisualTree += (_, _) => { foreach (var s in _subs) s.Dispose(); _subs.Clear(); };
    }

    ChatTheme Shown => _pending is { } p ? ChatTheme.FromInfo(p, Th.Dark) : _conv.Theme(Th.Dark);

    void Refresh()
    {
        BuildPreview();
        BuildConfirm();
        _grid.Children.Clear();
        var current = _pending?.Fbid ?? _conv.Settings?.ThemeFbid;
        foreach (var t in _app.Themes)
        {
            var ct = ChatTheme.FromInfo(t, Th.Dark);
            var selected = current == t.Fbid;
            var ring = new Border
            {
                Width = 54, Height = 54, CornerRadius = new CornerRadius(27), BorderThickness = new Thickness(2.5),
                BorderBrush = selected ? Palette.PrimaryFill(Th.Dark, 0.9).Brush() : Brushes.Transparent,
                Child = new ThemeIcon(ct, t.IconUrl, 44).Center(), HorizontalAlignment = HorizontalAlignment.Center,
            };
            var label = K.Text(Loc.T(t.Name), 11).With(x => { x.HorizontalAlignment = HorizontalAlignment.Center; x.TextTrimming = TextTrimming.CharacterEllipsis; });
            var cell = K.V(1, ring, label);
            cell.Margin = new Thickness(4, 0, 4, 9);
            cell.Background = Brushes.Transparent;
            cell.Cursor = new Cursor(StandardCursorType.Hand);
            cell.OnTap(() =>
            {
                _pending = t.Fbid == _conv.Settings?.ThemeFbid ? null : t;
                Refresh();
            });
            _grid.Children.Add(cell);
        }
    }

    void BuildPreview()
    {
        var t = Shown;
        var g = new Grid { Background = Palette.SecondaryFill(Th.Dark, 0.07).Brush() };
        if (t.Background is { Count: > 0 } colors) g.Background = Palette.Vertical(colors.Count == 1 ? [colors[0], colors[0]] : colors);
        else if (t.Dark) g.Background = Brushes.Black;
        if (t.BackgroundImage is { } img) g.Children.Add(new ThemeImage(img));
        Control Bubble(string text, IBrush fill, Color fg, HorizontalAlignment side) => new Border
        {
            Background = fill, CornerRadius = new CornerRadius(999), Padding = new Thickness(12, 7), HorizontalAlignment = side,
            Child = new TextBlock { Text = text, FontSize = 13, Foreground = fg.Brush(), FontFamily = Th.Font },
        };
        var v = K.V(6,
            Bubble(Loc.T("Hej! Jak leci? 👋"), t.IncomingFill, t.IncomingTextColor, HorizontalAlignment.Left),
            Bubble(Loc.T("Super, nowy motyw ✨"), Palette.Vertical(t.Colors.Count == 1 ? [t.Colors[0], t.Colors[0]] : t.Colors), t.OutgoingText, HorizontalAlignment.Right));
        v.Margin = new Thickness(12);
        v.VerticalAlignment = VerticalAlignment.Center;
        g.Children.Add(v);
        _preview.Child = g;
    }

    void BuildConfirm()
    {
        if (_pending is not { } p) { _confirm.Child = null; _confirm.IsVisible = false; return; }
        var row = new DockPanel();
        var apply = PillButton(Loc.T("Zastosuj"), true, () => { _conv.SetTheme(p); _pending = null; Refresh(); });
        var cancel = PillButton(Loc.T("Anuluj"), false, () => { _pending = null; Refresh(); });
        row.Children.Add(apply.Dock(Avalonia.Controls.Dock.Right));
        row.Children.Add(cancel.Margin(0, 0, 8, 0).Dock(Avalonia.Controls.Dock.Right));
        row.Children.Add(K.Text(Loc.T(p.Name), 12.5, FontWeight.SemiBold).VCenter());
        _confirm.Child = row;
        _confirm.IsVisible = true;
        _confirm.Opacity = 0;
        Anim.Run(200, x => { _confirm.Opacity = x; _confirm.RenderTransform = new TranslateTransform(0, -6 * (1 - Anim.EaseOut(x))); });
    }

    /// A small capsule button matching the panel's back button and tabs; accent-filled for the confirming one.
    public static Control PillButton(string title, bool prominent, Action action)
    {
        var b = new Border
        {
            Height = 26, Padding = new Thickness(12, 0), CornerRadius = new CornerRadius(13),
            Background = prominent ? Palette.MxBlue.Brush() : Palette.SecondaryFill(Th.Dark, 0.18).Brush(),
            Child = K.Text(title, 12, FontWeight.SemiBold, prominent ? Brushes.White : Th.PrimaryB).VCenter(),
            Cursor = new Cursor(StandardCursorType.Hand),
        };
        b.OnHover(h => b.Opacity = h ? 0.85 : 1);
        b.OnTap(action);
        return b;
    }
}

public sealed class NicknamesPage : ScrollViewer
{
    readonly ConversationModel _conv;
    string? _editing;
    readonly StackPanel _list = K.V(2);
    readonly List<IDisposable> _subs = new();

    public NicknamesPage(ConversationModel conv)
    {
        _conv = conv;
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled;
        _list.Margin = new Thickness(6);
        Content = _list;
        Build();
        AttachedToVisualTree += (_, _) => _subs.Add(_conv.Watch(() => { if (_editing == null) Build(); }, nameof(ConversationModel.Settings), nameof(ConversationModel.Members)));
        DetachedFromVisualTree += (_, _) => { foreach (var s in _subs) s.Dispose(); _subs.Clear(); };
    }

    void Build()
    {
        _list.Children.Clear();
        var people = _conv.Members.OrderBy(m => m.IsMe).ThenBy(m => m.Name, StringComparer.CurrentCulture);
        foreach (var m in people)
        {
            var nick = _conv.Nickname(m.UserId);
            var row = new DockPanel { Margin = new Thickness(10, 6), Background = Brushes.Transparent };
            row.Children.Add(new Avatar(m.Avatar, m.Name, 36).Margin(0, 0, 10, 0).Dock(Avalonia.Controls.Dock.Left));
            if (_editing == m.UserId)
            {
                var box = new TextBox { Text = nick ?? "", Watermark = m.IsMe ? Loc.T("Twój nick") : m.Name, VerticalAlignment = VerticalAlignment.Center };
                var ok = new IconButton(K.Icon(Symbol.CheckmarkCircle, 20, Palette.MxBlue.Brush(), filled: true), () => Save(m, box.Text ?? "")).Margin(8, 0, 0, 0);
                box.KeyDown += (_, e) =>
                {
                    if (e.Key == Key.Enter) { Save(m, box.Text ?? ""); e.Handled = true; }
                    else if (e.Key == Key.Escape) { _editing = null; Build(); e.Handled = true; }
                };
                row.Children.Add(ok.Dock(Avalonia.Controls.Dock.Right));
                row.Children.Add(box);
                Avalonia.Threading.Dispatcher.UIThread.Post(() => { box.Focus(); box.SelectAll(); }, Avalonia.Threading.DispatcherPriority.Loaded);
            }
            else
            {
                row.Children.Add(K.Icon(Symbol.Edit, 15, Th.SecondaryB).VCenter().Dock(Avalonia.Controls.Dock.Right));
                var me = Loc.T("Ty");
                row.Children.Add(K.V(1,
                    K.Text(nick ?? (m.IsMe ? me : m.Name), 14, FontWeight.Medium),
                    K.Text(nick != null ? (m.IsMe ? me : m.Name) : Loc.T("Ustaw nick"), 11, fg: Th.SecondaryB)).VCenter());
                row.Cursor = new Cursor(StandardCursorType.Hand);
                row.OnTap(() => { _editing = m.UserId; Build(); });
            }
            _list.Children.Add(row);
        }
        _list.Children.Add(K.Text(Loc.T("Nicki widzą wszystkie osoby w czacie. Zostaw puste pole, aby usunąć nick."), 11, fg: Th.SecondaryB, wrap: true, lines: 0).Margin(10, 10, 10, 10));
    }

    void Save(Member m, string text)
    {
        if (text.Trim() != (_conv.Nickname(m.UserId) ?? "")) _conv.SetNickname(m.UserId, text);
        _editing = null;
        Build();
    }
}

/// Photos and videos, files, or links, with a switch between them.
public sealed class MediaAndFilesPage : DockPanel
{
    public MediaAndFilesPage(ConversationModel conv, Action<string> openImage, Action<string> jump)
    {
        var kinds = new[] { "media", "files", "links" };
        var host = new Border();
        var tabs = new PillTabs([Loc.T("Multimedia"), Loc.T("Pliki"), Loc.T("Linki")], 0, i => host.Child = new MediaPage(conv, kinds[i], openImage, jump));
        tabs.Margin = new Thickness(10);
        Children.Add(tabs.Dock(Avalonia.Controls.Dock.Top));
        host.Child = new MediaPage(conv, "media", openImage, jump);
        Children.Add(host);
    }
}

public sealed class MediaPage : Grid
{
    readonly ConversationModel _conv;
    readonly string _kind;
    readonly Action<string> _openImage, _jump;
    readonly List<Message> _items = new();
    bool _loading, _reachedStart, _paused, _detached;
    long _oldestTs;
    /// How many history batches to fetch per automatic step before pausing when nothing new turns up.
    const int EmptyBatchesBeforePause = 3;

    readonly ScrollViewer _scroll = new() { HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, IsVisible = false };
    readonly Panel _itemsPanel;
    readonly StackPanel _footer = K.V(8);
    static readonly Regex UrlRe = new(@"\bhttps?://[^\s<>""]+|\bwww\.[^\s<>""]+", RegexOptions.IgnoreCase);

    public MediaPage(ConversationModel conv, string kind, Action<string> openImage, Action<string> jump)
    {
        _conv = conv; _kind = kind; _openImage = openImage; _jump = jump;
        _itemsPanel = kind == "media" ? new UniformGrid { Columns = 3, Margin = new Thickness(6) } : K.V(2).With(p => p.Margin = new Thickness(6));
        _footer.HorizontalAlignment = HorizontalAlignment.Center;
        _footer.Margin = new Thickness(14);
        _scroll.Content = K.V(0, _itemsPanel, _footer);
        _scroll.ScrollChanged += (_, _) => MaybeLoadMore();
        Children.Add(new Spinner(18).Center());
        Children.Add(_scroll);
        DetachedFromVisualTree += (_, _) => _detached = true;
        _ = Start();
    }

    async Task Start()
    {
        await FetchPage();
        Children.RemoveAt(0);
        _scroll.IsVisible = true;
        UpdateFooter();
        if (_items.Count < 30) await LoadMore();
    }

    /// The footer is on screen (or nearly): keep pulling older history.
    void MaybeLoadMore()
    {
        if (_paused || _loading || _reachedStart || _detached) return;
        if (_scroll.Offset.Y + _scroll.Viewport.Height >= _scroll.Extent.Height - 200) _ = LoadMore();
    }

    async Task<int> FetchPage()
    {
        var q = new Dictionary<string, string> { ["kind"] = _kind };
        if (_items.Count > 0) q["before_ts"] = _items[^1].Ts.ToString();
        MessagesListResponse? r = null;
        try { r = await Engine.Shared.Request<MessagesListResponse>("GET", _conv.Path + "/media", q); } catch { }
        if (r?.OldestTs is > 0) _oldestTs = r.OldestTs.Value;
        var known = _items.Select(m => m.EventId).ToHashSet();
        var fresh = (r?.Messages ?? new()).Where(m => !known.Contains(m.EventId)).ToList();
        _items.AddRange(fresh);
        foreach (var m in fresh)
            if (Cell(m) is { } c) _itemsPanel.Children.Add(c);
        return fresh.Count;
    }

    /// Pull older history from Messenger one batch at a time, showing results as they come.
    async Task LoadMore()
    {
        if (_loading || _reachedStart || _paused || _detached) return;
        _loading = true;
        UpdateFooter();
        try
        {
            if (await FetchPage() > 0) return;
            for (var i = 0; i < EmptyBatchesBeforePause; i++)
            {
                System.Text.Json.Nodes.JsonNode? resp = null;
                try { resp = await Engine.Shared.Post(_conv.Path + "/backfill", null, 60); } catch { }
                if (resp.Num("oldest_ts") is > 0 and var o) _oldestTs = (long)o;
                var got = await FetchPage();
                if (resp == null || resp.Bool("done") == true)
                {
                    if (got == 0) _reachedStart = true;
                    return;
                }
                if (got > 0) return;
            }
            _paused = true;
        }
        finally
        {
            _loading = false;
            UpdateFooter();
            // runs again whenever new items arrived while the footer is still on screen
            Avalonia.Threading.Dispatcher.UIThread.Post(MaybeLoadMore, Avalonia.Threading.DispatcherPriority.Background);
        }
    }

    string? SearchedUntil
    {
        get
        {
            if (_oldestTs <= 0) return null;
            var d = DateTimeOffset.FromUnixTimeMilliseconds(_oldestTs).LocalDateTime;
            var culture = System.Globalization.CultureInfo.CurrentCulture;
            return d.Year == DateTime.Now.Year ? d.ToString("d MMMM", culture) : d.ToString("d MMMM yyyy", culture);
        }
    }

    void UpdateFooter()
    {
        _footer.Children.Clear();
        TextBlock Caption(string s) => K.Text(Loc.T(s), 11, fg: Th.SecondaryB).With(t => t.HorizontalAlignment = HorizontalAlignment.Center);
        var none = _items.Count == 0;
        if (_reachedStart)
            _footer.Children.Add(Caption(!none ? "To już wszystko"
                : _kind == "media" ? "Brak zdjęć i filmów w tym czacie"
                : _kind == "links" ? "Brak linków w tym czacie" : "Brak plików w tym czacie"));
        else if (_loading)
        {
            _footer.Children.Add(new Spinner(14).Center());
            _footer.Children.Add(Caption("Wczytywanie starszych…"));
        }
        else if (_paused)
        {
            _footer.Children.Add(Caption(_kind == "media"
                ? (none ? "Nie znaleziono zdjęć i filmów" : "Nie znaleziono więcej zdjęć i filmów")
                : _kind == "links"
                ? (none ? "Nie znaleziono linków" : "Nie znaleziono więcej linków")
                : (none ? "Nie znaleziono plików" : "Nie znaleziono więcej plików")));
            _footer.Children.Add(ThemePickerPage.PillButton(Loc.T("Szukaj dalej"), false, () => { _paused = false; _ = LoadMore(); }).With(b => b.HorizontalAlignment = HorizontalAlignment.Center));
        }
        if (!_reachedStart && SearchedUntil is { } until)
            _footer.Children.Add(K.Text(Loc.F("Przeszukano historię do %@", until), 10.5, fg: Th.TertiaryB).With(t => t.HorizontalAlignment = HorizontalAlignment.Center));
    }

    Control? Cell(Message m)
    {
        if (_kind == "media")
        {
            if (m.Media == null) return null;
            var cell = MediaCell.Make(m, 120, 4, 24, () => { if (m.Kind == "video") _jump(m.EventId); else _openImage(m.Media.Url); }).Margin(1.5, 1.5);
            cell.ContextMenu = Menu(("Pokaż w czacie", () => _jump(m.EventId)), ("Zapisz…", () => Save(m)));
            return cell;
        }
        if (_kind == "links") return LinkRow(m);
        return FileRow(m);
    }

    static ContextMenu Menu(params (string title, Action action)[] items)
    {
        var menu = new ContextMenu();
        foreach (var (title, action) in items)
        {
            var i = new MenuItem { Header = Loc.T(title) };
            i.Click += (_, _) => action();
            menu.Items.Add(i);
        }
        return menu;
    }

    Control? FileRow(Message m)
    {
        if (m.Media is not { } media) return null;
        var icon = new Border
        {
            Width = 36, Height = 36, CornerRadius = new CornerRadius(8), Background = Palette.SecondaryFill(Th.Dark, 0.14).Brush(),
            Child = K.Icon(m.Kind == "audio" ? Symbol.Mic : Symbol.Document, 17, Th.PrimaryB, filled: true).Center(),
        };
        var text = K.V(2,
            K.Text(media.Name ?? (string.IsNullOrEmpty(m.Body) ? Loc.T("Plik") : m.Body), 13, FontWeight.Medium).With(t => t.TextTrimming = TextTrimming.CharacterEllipsis),
            K.Text(Subtitle(m), 11, fg: Th.SecondaryB));
        var d = new DockPanel();
        d.Children.Add(icon.Margin(0, 0, 10, 0).Dock(Avalonia.Controls.Dock.Left));
        d.Children.Add(K.Icon(Symbol.ArrowCircleDown, 17, Th.SecondaryB).VCenter().Dock(Avalonia.Controls.Dock.Right));
        d.Children.Add(text.VCenter());
        var row = ChatInfoView.Row(new Border { Width = 0 }, "", () => Save(m), raw: true);
        ((Border)row).Child = d;
        row.ContextMenu = Menu(("Pokaż w czacie", () => _jump(m.EventId)));
        return row;
    }

    /// A shared link: its preview picture, title and address, like the phone's "Linki" tab.
    Control? LinkRow(Message m)
    {
        var preview = m.Links?.FirstOrDefault();
        var url = preview?.Url;
        if (string.IsNullOrEmpty(url)) url = UrlRe.Match(m.Body) is { Success: true } match ? match.Value : null;
        if (url == null) return null;
        if (url.StartsWith("www.", StringComparison.OrdinalIgnoreCase)) url = "https://" + url;
        var thumb = new Border
        {
            Width = 44, Height = 44, CornerRadius = new CornerRadius(8), ClipToBounds = true, Background = Palette.SecondaryFill(Th.Dark, 0.14).Brush(),
            Child = preview?.Image is { Length: > 0 } img ? new RemoteImage(img, 80) : K.Icon(Symbol.Link, 16, Th.SecondaryB).Center(),
        };
        var host = Uri.TryCreate(url, UriKind.Absolute, out var u) ? u.Host : "";
        var text = K.V(2,
            K.Text(string.IsNullOrEmpty(preview?.Title) ? url : preview.Title, 13, FontWeight.Medium, wrap: true, lines: 2),
            K.Text(string.Join(" · ", new[] { host, TimeFormat.Separator(m.Date) }.Where(s => s.Length > 0)), 11, fg: Th.SecondaryB));
        var d = new DockPanel();
        d.Children.Add(thumb.Margin(0, 0, 10, 0).Dock(Avalonia.Controls.Dock.Left));
        d.Children.Add(text.VCenter());
        var link = url;
        var row = ChatInfoView.Row(new Border { Width = 0 }, "", () => K.OpenUrl(link), raw: true);
        ((Border)row).Child = d;
        row.ContextMenu = Menu(("Pokaż w czacie", () => _jump(m.EventId)), ("Kopiuj link", () => _ = Clipboard.CopyText(link)));
        return row;
    }

    static string Subtitle(Message m)
    {
        var parts = new List<string>();
        if (m.Media?.Size is > 0 and var s) parts.Add(FileBubble.FormatSize(s));
        parts.Add(TimeFormat.Separator(m.Date));
        return string.Join(" · ", parts);
    }

    static void Save(Message m)
    {
        if (m.Media is not { } media || Engine.Shared.MediaUrl(media.Url) is not { } url) return;
        _ = Clipboard.SaveMedia(url, media.Name ?? (m.Kind == "image" ? "zdjecie.jpg" : m.Kind == "video" ? "film.mp4" : "plik"));
    }
}
