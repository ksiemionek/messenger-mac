using System.Reflection;
using System.Text.Json.Nodes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.TextFormatting;
using Avalonia.Threading;
using FluentIcons.Common;

namespace Messenger.UI;

/// Like a popover, but with no chrome of its own, so the content draws its own shape; shown above the anchor
/// (or below when there's no room), closed by a click elsewhere or Esc.
public static class FloatingPanel
{
    static readonly List<Flyout> Open = new();

    public static Flyout Show(Control anchor, Control content, PlacementMode placement = PlacementMode.Top, Action? onClosed = null, double radius = 18)
    {
        var card = new Border
        {
            Child = content, CornerRadius = new CornerRadius(radius), ClipToBounds = true,
            Background = (Th.Dark ? Palette.Rgb(0.16, 0.16, 0.17, 0.98) : Palette.Rgb(0.985, 0.985, 0.99, 0.98)).Brush(),
            BorderBrush = Palette.PrimaryFill(Th.Dark, Th.Dark ? 0.14 : 0.08).Brush(), BorderThickness = new Thickness(1),
        };
        var shadowed = new ShadowBorder { Child = card, Margin = new Thickness(12), CornerRadius = new CornerRadius(radius) };
        shadowed.SetShadow(6, 24, Color.FromArgb(0x38, 0, 0, 0));
        var f = new Flyout { Content = shadowed, Placement = placement, ShowMode = FlyoutShowMode.Standard };
        f.FlyoutPresenterClasses.Add("bare");
        f.Closed += (_, _) => { Open.Remove(f); onClosed?.Invoke(); };
        Open.Add(f);
        f.ShowAt(anchor);
        // pops in: a little scale and fade from the anchor's side
        shadowed.Opacity = 0;
        shadowed.RenderTransformOrigin = new RelativePoint(0.5, placement is PlacementMode.Top or PlacementMode.TopEdgeAlignedLeft or PlacementMode.TopEdgeAlignedRight ? 1 : 0, RelativeUnit.Relative);
        Anim.Run(180, t =>
        {
            shadowed.Opacity = Anim.EaseOut(t);
            var s = 0.92 + 0.08 * Anim.Spring(t);
            shadowed.RenderTransform = new ScaleTransform(s, s);
        });
        return f;
    }

    public static void CloseAll()
    {
        foreach (var f in Open.ToList()) f.Hide();
    }
}

/// A grey capsule with a magnifier, a text field and a clear button.
public sealed class SearchCapsule : Border
{
    public readonly TextBox Box;
    public event Action<string>? Changed;
    public string Text { get => Box.Text ?? ""; set => Box.Text = value; }

    public SearchCapsule(string prompt)
    {
        Box = new TextBox { Classes = { "plain" }, Watermark = Loc.T(prompt), FontSize = 13 };
        var clear = new IconButton(K.Icon(Symbol.DismissCircle, 14, Th.SecondaryB, filled: true), () => { Box.Text = ""; Box.Focus(); }) { IsVisible = false, VerticalAlignment = VerticalAlignment.Center };
        Box.TextChanged += (_, _) => { clear.IsVisible = Text.Length > 0; Changed?.Invoke(Text); };
        var row = new DockPanel();
        row.Children.Add(new Glyph(GlyphKind.Search, 12.5, 12.5, Th.SecondaryB).VCenter().Margin(0, 0, 6, 0).Dock(Avalonia.Controls.Dock.Left));
        row.Children.Add(clear.Dock(Avalonia.Controls.Dock.Right));
        row.Children.Add(Box);
        Child = row;
        Background = Palette.SecondaryFill(Th.Dark, 0.12).Brush();
        CornerRadius = new CornerRadius(999);
        Padding = new Thickness(10, 6);
        this.OnTap(() => Box.Focus());
    }
}

public sealed record EmojiItem(string Emoji, string Name);
public sealed record EmojiGroup(string Id, string Title, Symbol Icon, List<EmojiItem> Items);

public sealed class EmojiCatalog
{
    public readonly List<EmojiGroup> Groups = new();

    static readonly Dictionary<string, (string, Symbol)> Meta = new()
    {
        ["Smileys & Emotion"] = ("Buźki i emocje", Symbol.Emoji),
        ["People & Body"] = ("Ludzie", Symbol.HandWave),
        ["Animals & Nature"] = ("Zwierzęta i natura", Symbol.AnimalCat),
        ["Food & Drink"] = ("Jedzenie i picie", Symbol.Food),
        ["Travel & Places"] = ("Podróże i miejsca", Symbol.VehicleCar),
        ["Activities"] = ("Aktywności", Symbol.SportSoccer),
        ["Objects"] = ("Przedmioty", Symbol.Lightbulb),
        ["Symbols"] = ("Symbole", Symbol.Heart),
        ["Flags"] = ("Flagi", Symbol.Flag),
    };

    // after Meta: static fields start in the order they're written, and the constructor reads Meta
    public static readonly EmojiCatalog Shared = new();

    EmojiCatalog()
    {
        using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Messenger.emoji.txt");
        if (s != null)
        {
            foreach (var line in new StreamReader(s).ReadToEnd().Split('\n'))
            {
                if (line.Length == 0) continue;
                if (line.StartsWith('@'))
                {
                    var key = line[1..].Trim();
                    var (title, icon) = Meta.TryGetValue(key, out var m) ? m : (key, Symbol.Circle);
                    Groups.Add(new EmojiGroup(key, title, icon, new()));
                }
                else if (Groups.Count > 0)
                {
                    var parts = line.TrimEnd('\r').Split('\t', 2);
                    Groups[^1].Items.Add(new EmojiItem(parts[0], parts.Length > 1 ? parts[1] : ""));
                }
            }
        }
        if (Groups.Count == 0)
            Groups.Add(new EmojiGroup("basic", "Emoji", Symbol.Emoji, Prefs.DefaultQuickReactions.Concat(["😂", "🥰", "😍", "🔥", "🙏", "👏", "🎉", "😭"]).Select(e => new EmojiItem(e, "")).ToList()));
    }

    public List<EmojiItem> Search(string q)
    {
        q = q.ToLowerInvariant();
        return Groups.SelectMany(g => g.Items).Where(i => i.Name.Contains(q) || i.Emoji == q).ToList();
    }
}

/// A grid of emoji drawn by one control (thousands of separate text blocks would be slow to build).
public sealed class EmojiGrid : Control
{
    readonly List<EmojiItem> _items;
    readonly Action<EmojiItem> _pick;
    readonly Action<EmojiItem?>? _hover;
    const double Cell = 36, Gap = 2;
    const int Columns = 9;
    int _hovered = -1;
    readonly Dictionary<string, TextLayout> _layouts = new();

    public EmojiGrid(List<EmojiItem> items, Action<EmojiItem> pick, Action<EmojiItem?>? hover = null)
    {
        _items = items; _pick = pick; _hover = hover;
        var rows = (items.Count + Columns - 1) / Columns;
        Width = Columns * Cell + (Columns - 1) * Gap;
        Height = rows * Cell + Math.Max(0, rows - 1) * Gap;
        Cursor = new Cursor(StandardCursorType.Hand);
        PointerMoved += (_, e) => SetHover(IndexAt(e.GetPosition(this)));
        PointerExited += (_, _) => SetHover(-1);
        PointerReleased += (_, e) =>
        {
            var i = IndexAt(e.GetPosition(this));
            if (i >= 0 && e.InitialPressMouseButton == MouseButton.Left) _pick(_items[i]);
        };
    }

    int IndexAt(Point p)
    {
        var c = (int)(p.X / (Cell + Gap)); var r = (int)(p.Y / (Cell + Gap));
        if (c < 0 || c >= Columns || r < 0) return -1;
        var i = r * Columns + c;
        return i < _items.Count ? i : -1;
    }

    void SetHover(int i)
    {
        if (i == _hovered) return;
        _hovered = i;
        _hover?.Invoke(i >= 0 ? _items[i] : null);
        InvalidateVisual();
    }

    public override void Render(DrawingContext ctx)
    {
        ctx.FillRectangle(Brushes.Transparent, new Rect(Bounds.Size));
        for (var i = 0; i < _items.Count; i++)
        {
            var x = i % Columns * (Cell + Gap); var y = i / Columns * (Cell + Gap);
            if (i == _hovered) ctx.DrawRectangle(Palette.SecondaryFill(Th.Dark, 0.18).Brush(), null, new RoundedRect(new Rect(x, y, Cell, Cell), 7));
            var e = _items[i].Emoji;
            if (!_layouts.TryGetValue(e, out var tl))
                _layouts[e] = tl = new TextLayout(e, new Typeface(Th.EmojiFont), 25, Th.PrimaryB);
            tl.Draw(ctx, new Point(x + (Cell - tl.Width) / 2, y + (Cell - tl.Height) / 2));
        }
    }
}

/// Messenger-style emoji panel: quick reactions on top (in reaction mode), categories, search, recents.
public sealed class EmojiPicker : Border
{
    public enum Mode { Reaction, Insert }
    readonly Mode _mode;
    readonly string? _current;
    readonly Action<string> _onPick;
    bool _expanded, _editingQuick;
    int? _editingSlot;
    readonly EmojiCatalog _catalog = EmojiCatalog.Shared;

    public EmojiPicker(Mode mode, string? current, Action<string> onPick)
    {
        _mode = mode; _current = current; _onPick = onPick;
        Build(animate: true);
    }

    void Build(bool animate = false)
    {
        if (_mode == Mode.Reaction && !_expanded) { Child = QuickRow(animate); return; }
        Child = FullPicker();
    }

    Control QuickRow(bool animate)
    {
        var row = K.H(2);
        var quick = Prefs.QuickReactions;
        for (var i = 0; i < quick.Count; i++)
        {
            var e = quick[i]; var idx = i;
            var text = new TextBlock { Text = e, FontSize = 28, FontFamily = Th.EmojiFont, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
            var dot = new Border { Width = 4, Height = 4, CornerRadius = new CornerRadius(2), Background = Th.SecondaryB, VerticalAlignment = VerticalAlignment.Bottom, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 0, 0, 1), IsVisible = !_editingQuick && e == _current };
            var slot = new Border
            {
                Width = 44, Height = 44, CornerRadius = new CornerRadius(22), Child = K.Stack(text, dot), Cursor = new Cursor(StandardCursorType.Hand),
                Background = _editingQuick && _editingSlot == i ? Th.Accent.WithAlpha(0.15).Brush() : Brushes.Transparent,
                BorderBrush = Th.Accent.Brush(), BorderThickness = new Thickness(_editingQuick && _editingSlot == i ? 2 : 0),
            };
            slot.OnHover(h => { if (!_editingQuick) slot.Background = (h ? Palette.SecondaryFill(Th.Dark, 0.15) : Colors.Transparent).Brush(); });
            slot.OnTap(() => { if (_editingQuick) { _editingSlot = idx; Build(); } else Pick(e); });
            if (animate) PopIn(slot, i);
            row.Children.Add(slot);
        }
        Control end;
        if (_expanded)
        {
            end = new IconButton(K.Icon(_editingQuick ? Symbol.CheckmarkCircle : Symbol.Edit, 20, _editingQuick ? Th.Accent.Brush() : Th.SecondaryB, filled: _editingQuick), () =>
            {
                _editingQuick = !_editingQuick;
                _editingSlot = _editingQuick ? 0 : null;
                Build();
            }, Loc.T(_editingQuick ? "Gotowe" : "Dostosuj szybkie reakcje")).VCenter().Margin(4, 0, 0, 0);
        }
        else
        {
            var plus = new Border { Width = 36, Height = 36, CornerRadius = new CornerRadius(18), Background = Palette.SecondaryFill(Th.Dark, 0.22).Brush(), Child = K.Icon(Symbol.Add, 17, Th.SecondaryB).Center() };
            end = new IconButton(plus, () => { _expanded = true; Build(); }, Loc.T("Więcej emoji")).VCenter().Margin(4, 0, 0, 0);
            if (animate) PopIn(end, quick.Count);
        }
        row.Children.Add(end);
        var v = K.V(4, row);
        if (_editingQuick) v.Children.Add(K.Text(Loc.T("Wybierz miejsce u góry, a potem emoji z listy poniżej"), 11, fg: Th.SecondaryB).Center());
        v.Margin = new Thickness(10, 6);
        return v;
    }

    /// The reaction bar's entrance: each emoji springs up from small, a beat after the one before.
    static void PopIn(Control c, int index)
    {
        c.Opacity = 0;
        c.RenderTransformOrigin = RelativePoint.Center;
        c.RenderTransform = new ScaleTransform(0.2, 0.2);
        K.After(index * 30, () => Anim.Run(420, t =>
        {
            var s = Anim.Spring(t);
            c.Opacity = Math.Min(1, t * 3);
            var sc = 0.2 + 0.8 * s;
            c.RenderTransform = new TransformGroup { Children = { new ScaleTransform(sc, sc), new TranslateTransform(0, 12 * (1 - s)) } };
        }));
    }

    TextBlock? _footer;
    StackPanel? _sections;
    ScrollViewer? _scroll;
    readonly Dictionary<string, Control> _headers = new();

    Control FullPicker()
    {
        var root = new DockPanel { Width = 360, Height = _mode == Mode.Reaction ? 450 : 400 };
        var top = K.V(0);
        if (_mode == Mode.Reaction) { top.Children.Add(QuickRow(false)); top.Children.Add(new Border { Height = 1, Background = Th.Separator.Brush() }); }
        var search = new SearchCapsule("Szukaj emoji (po angielsku)") { CornerRadius = new CornerRadius(8), Margin = new Thickness(10, 8, 10, 6) };
        top.Children.Add(search);
        var cats = new UniformGrid { Rows = 1, Height = 30, Margin = new Thickness(6, 0) };
        if (Prefs.RecentEmoji.Count > 0) cats.Children.Add(CatButton(Symbol.Clock, "recent"));
        foreach (var g in _catalog.Groups) cats.Children.Add(CatButton(g.Icon, g.Id));
        top.Children.Add(cats);
        top.Children.Add(new Border { Height = 1, Background = Th.Separator.Brush() });
        root.Children.Add(top.Dock(Avalonia.Controls.Dock.Top));
        _footer = K.Text(" ", 11, fg: Th.SecondaryB);
        root.Children.Add(new Border { Child = _footer, Padding = new Thickness(10, 5) }.Dock(Avalonia.Controls.Dock.Bottom));
        _sections = new StackPanel { Margin = new Thickness(8, 0, 8, 8) };
        _scroll = new ScrollViewer { Content = _sections };
        root.Children.Add(_scroll);
        FillSections("");
        search.Changed += q => { cats.IsVisible = q.Length == 0; FillSections(q); };
        Dispatcher.UIThread.Post(() => search.Box.Focus(), DispatcherPriority.Loaded);
        return root;
    }

    Control CatButton(Symbol icon, string id) => new IconButton(K.Icon(icon, 15, Th.SecondaryB).Center(), () =>
    {
        if (_headers.TryGetValue(id, out var h) && _scroll != null && h.TranslatePoint(default, _sections!) is { } p)
        {
            var from = _scroll.Offset.Y;
            Anim.Run(200, t => _scroll.Offset = new Vector(0, from + (p.Y - from) * Anim.EaseOut(t)));
        }
    }) { Height = 28 };

    void FillSections(string q)
    {
        _sections!.Children.Clear();
        _headers.Clear();
        if (q.Length > 0) Section("search", "Wyniki", _catalog.Search(q));
        else
        {
            var recent = Prefs.RecentEmoji.Select(e => new EmojiItem(e, "")).ToList();
            if (recent.Count > 0) Section("recent", "Ostatnio używane", recent);
            foreach (var g in _catalog.Groups) Section(g.Id, g.Title, g.Items);
        }
    }

    void Section(string id, string title, List<EmojiItem> items)
    {
        var h = K.Text(Loc.T(title), 11, FontWeight.SemiBold, Th.SecondaryB).Margin(0, 5);
        _headers[id] = h;
        _sections!.Children.Add(h);
        _sections.Children.Add(new EmojiGrid(items, i => Pick(i.Emoji), i => { if (_footer != null) _footer.Text = i == null ? " " : $"{i.Emoji}  {i.Name}"; }).Margin(0, 0, 0, 6));
    }

    void Pick(string e)
    {
        if (_editingQuick && _editingSlot is { } slot)
        {
            var l = Prefs.QuickReactions;
            if (slot < l.Count) l[slot] = e;
            Prefs.QuickReactions = l;
            _editingSlot = slot + 1 < l.Count ? slot + 1 : null;
            if (_editingSlot == null) _editingQuick = false;
            Build();
            return;
        }
        Prefs.AddRecent(e);
        _onPick(e);
    }
}

/// Who reacted to a message: everyone with their emoji, tabs per emoji at the bottom; a click on your own
/// reaction removes it.
public sealed class ReactionsList : Border
{
    readonly List<Reaction> _reactions;
    readonly StatusUser? _me;
    readonly Action<string> _onRemove;
    string? _filter;
    readonly StackPanel _rows = new() { Margin = new Thickness(6, 0) };
    readonly StackPanel _tabs = new() { Orientation = Orientation.Horizontal, Spacing = 6, Margin = new Thickness(12, 6, 12, 12) };

    sealed record Entry(ReactionUser User, string Key);

    public ReactionsList(List<Reaction> reactions, StatusUser? me, Action<string> onRemove)
    {
        _reactions = reactions; _me = me; _onRemove = onRemove;
        Width = 300;
        var title = K.Text(Loc.T("Reakcje"), 14, FontWeight.SemiBold).Center();
        var close = new IconButton(new Border { Width = 22, Height = 22, CornerRadius = new CornerRadius(11), Background = Palette.SecondaryFill(Th.Dark, 0.2).Brush(), Child = K.Icon(Symbol.Dismiss, 10).Center() },
            FloatingPanel.CloseAll, Loc.T("Zamknij")) { HorizontalAlignment = HorizontalAlignment.Right };
        var head = K.Stack(title, close);
        head.Margin = new Thickness(14, 12, 14, 8);
        var all = Entries(null).Count;
        var scroll = new ScrollViewer { Content = _rows, Height = Math.Min(all * 50 + 4, 300) };
        var v = K.V(0, head, scroll);
        var total = reactions.Sum(r => r.Count);
        if (reactions.Count > 1 || total > 1) v.Children.Add(_tabs); else v.Children.Add(new Border { Height = 8 });
        Child = v;
        Refresh();
    }

    List<Entry> Entries(string? filter)
    {
        var o = new List<Entry>();
        foreach (var r in _reactions.Where(r => filter == null || r.Key == filter))
        {
            if (r.Users is { Count: > 0 } users) o.AddRange(users.Select(u => new Entry(u, r.Key)));
            else o.AddRange(r.Senders.Select((n, i) => new Entry(new ReactionUser { Id = $"{r.Key}#{i}", Name = n, Mine = r.Mine && i == 0 }, r.Key)));
        }
        // your own reaction first, like on the phone
        return o.Where(e => e.User.Mine).Concat(o.Where(e => !e.User.Mine)).ToList();
    }

    void Refresh()
    {
        _rows.Children.Clear();
        foreach (var e in Entries(_filter))
        {
            var name = e.User.Mine ? _me?.Name ?? e.User.Name : e.User.Name;
            var avatar = e.User.Mine && string.IsNullOrEmpty(e.User.Avatar) ? _me?.Avatar ?? "" : e.User.Avatar;
            var texts = K.V(1, K.Text(name, 13.5, FontWeight.Medium));
            if (e.User.Mine) texts.Children.Add(K.Text(Loc.T("Kliknij, aby usunąć"), 11.5, fg: Th.SecondaryB));
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto") };
            g.Children.Add(new Avatar(avatar, name, 34));
            g.Children.Add(texts.Col(1).VCenter().Margin(10, 0, 8, 0));
            g.Children.Add(new TextBlock { Text = e.Key, FontSize = 20, FontFamily = Th.EmojiFont, VerticalAlignment = VerticalAlignment.Center }.Col(2));
            var row = new Border { Child = g, Padding = new Thickness(10, 8), CornerRadius = new CornerRadius(8), Background = Brushes.Transparent };
            if (e.User.Mine)
            {
                var key = e.Key;
                row.Cursor = new Cursor(StandardCursorType.Hand);
                ToolTip.SetTip(row, Loc.T("Usuń reakcję"));
                row.OnHover(h => row.Background = Palette.PrimaryFill(Th.Dark, h ? 0.06 : 0).Brush());
                row.OnTap(() => _onRemove(key));
            }
            _rows.Children.Add(row);
        }
        _tabs.Children.Clear();
        _tabs.Children.Add(Tab(null, K.Text(Loc.T("WSZYSTKIE"), 11, FontWeight.Bold)));
        foreach (var r in _reactions)
            _tabs.Children.Add(Tab(r.Key, K.H(3, new TextBlock { Text = r.Key, FontSize = 14, FontFamily = Th.EmojiFont }.VCenter(), K.Text(r.Count.ToString(), 12, FontWeight.Medium).VCenter())));
    }

    Control Tab(string? key, Control label)
    {
        var b = new Border
        {
            Child = label.VCenter(), Height = 26, Padding = new Thickness(10, 0), CornerRadius = new CornerRadius(13),
            Background = (_filter == key ? Palette.SecondaryFill(Th.Dark, 0.25) : Colors.Transparent).Brush(), Cursor = new Cursor(StandardCursorType.Hand),
        };
        return b.OnTap(() => { _filter = key; Refresh(); });
    }
}

/// A sticker or GIF seen in your chats.
public sealed class RecentMedia
{
    public string EventId { get; set; } = "";
    public string Url { get; set; } = "";
    public string? Mime { get; set; }
    public string? Thumb { get; set; }
    public int? Width { get; set; }
    public int? Height { get; set; }
}

sealed class RecentMediaResponse { public List<RecentMedia> Items { get; set; } = new(); }

public sealed record GiphyItem(string Id, Uri Preview, Uri Full);

public static class Giphy
{
    public static async Task<List<GiphyItem>> Search(string q, bool stickers, string key)
    {
        var kind = stickers ? "stickers" : "gifs";
        var url = $"https://api.giphy.com/v1/{kind}/{(q.Length == 0 ? "trending" : "search")}?api_key={Uri.EscapeDataString(key)}&limit=36&rating=pg-13";
        if (q.Length > 0) url += $"&q={Uri.EscapeDataString(q)}&lang=pl";
        using var resp = await Engine.Http.GetAsync(url);
        if ((int)resp.StatusCode is 401 or 403) throw new Exception(Loc.T("GIPHY nie przyjął klucza API. Sprawdź go w Ustawieniach."));
        var obj = JsonNode.Parse(await resp.Content.ReadAsStringAsync());
        var list = new List<GiphyItem>();
        foreach (var d in (obj?["data"] as JsonArray) ?? new JsonArray())
        {
            var images = d?["images"];
            string? U(string k) => images?[k]?["url"]?.GetValue<string>();
            var id = d.Str("id");
            var preview = U("fixed_width_small") ?? U("fixed_width");
            var full = U("downsized") ?? U("original");
            if (id != null && preview != null && full != null) list.Add(new GiphyItem(id, new Uri(preview), new Uri(full)));
        }
        return list;
    }

    public static async Task<string> Download(GiphyItem item)
    {
        var data = await Engine.Http.GetByteArrayAsync(item.Full);
        var dir = Path.Combine(Path.GetTempPath(), "messenger-gif");
        Directory.CreateDirectory(dir);
        var path = Path.Combine(dir, $"giphy-{item.Id}.gif");
        await File.WriteAllBytesAsync(path, data);
        return path;
    }
}

/// Stickers or GIFs seen in your chats, plus a GIPHY search when there's an API key.
public sealed class MediaGrid : DockPanel
{
    public enum Kind { Sticker, Gif }
    readonly Kind _kind;
    readonly ConversationModel _conv;
    readonly Action _onSent;
    List<RecentMedia> _recent = new();
    List<GiphyItem> _giphy = new();
    string _query = "";
    bool _loading;
    string? _error;
    string? _sending;
    readonly StackPanel _body = new() { Spacing = 8, Margin = new Thickness(10) };
    CancellationTokenSource? _cts;

    bool HasKey => Prefs.GiphyKey.Trim().Length > 0;

    public MediaGrid(Kind kind, ConversationModel conv, Action onSent)
    {
        _kind = kind; _conv = conv; _onSent = onSent;
        Height = 400;
        BuildTop();
        Children.Add(new ScrollViewer { Content = _body });
        _ = LoadRecent();
        _ = SearchGiphy();
    }

    void BuildTop()
    {
        var top = K.V(0);
        if (HasKey)
        {
            var s = new SearchCapsule(_kind == Kind.Gif ? "Szukaj GIF-ów" : "Szukaj naklejek") { Margin = new Thickness(12, 0, 12, 6) };
            s.Changed += q => { _query = q.Trim(); _ = SearchGiphy(); };
            top.Children.Add(s);
        }
        else
        {
            var info = K.Text(Loc.T("Wyszukiwarka korzysta z GIPHY i potrzebuje darmowego klucza API. Załóż go na developers.giphy.com (Create an App → API) i wklej poniżej – wystarczy raz."), 11, fg: Th.SecondaryB, wrap: true, lines: 0);
            var key = new TextBox { Watermark = Loc.T("Klucz API GIPHY"), FontSize = 12 };
            var save = new Button { Content = Loc.T("Zapisz"), FontSize = 12, Margin = new Thickness(6, 0, 0, 0) };
            void Save()
            {
                var v = (key.Text ?? "").Trim();
                if (v.Length == 0) return;
                Prefs.GiphyKey = v;
                Children.Clear();
                BuildTop();
                Children.Add(new ScrollViewer { Content = _body });
                _ = SearchGiphy();
            }
            save.Click += (_, _) => Save();
            key.KeyDown += (_, e) => { if (e.Key == Key.Enter) Save(); };
            var open = new IconButton(K.Icon(Symbol.Open, 16, Th.Accent.Brush()), () => LinkText.Open("https://developers.giphy.com/dashboard/"), Loc.T("Otwórz developers.giphy.com")).VCenter().Margin(6, 0, 0, 0);
            var row = new DockPanel();
            row.Children.Add(open.Dock(Avalonia.Controls.Dock.Right));
            row.Children.Add(save.Dock(Avalonia.Controls.Dock.Right));
            row.Children.Add(key);
            var v = K.V(6, info, row);
            v.Margin = new Thickness(12, 0, 12, 8);
            top.Children.Add(v);
        }
        top.Children.Add(new Border { Height = 1, Background = Th.Separator.Brush() });
        Children.Add(top.Dock(Avalonia.Controls.Dock.Top));
    }

    async Task LoadRecent()
    {
        try
        {
            var r = await Engine.Shared.Request<RecentMediaResponse>("GET", "/api/stickers", new Dictionary<string, string> { ["kind"] = _kind == Kind.Gif ? "gif" : "sticker" });
            _recent = r.Items;
        }
        catch { }
        Render();
    }

    async Task SearchGiphy()
    {
        _cts?.Cancel();
        if (!HasKey) { _giphy = new(); Render(); return; }
        var cts = _cts = new();
        if (_query.Length > 0) { try { await Task.Delay(350, cts.Token); } catch { return; } }
        _loading = true;
        Render();
        try
        {
            var items = await Giphy.Search(_query, _kind == Kind.Sticker, Prefs.GiphyKey.Trim());
            if (!cts.IsCancellationRequested) { _giphy = items; _error = null; }
        }
        catch (Exception e) { if (!cts.IsCancellationRequested) _error = e.Message; }
        _loading = false;
        Render();
    }

    void Render()
    {
        _body.Children.Clear();
        if (_error != null) _body.Children.Add(K.Text(_error, 11, fg: Brushes.Red, wrap: true, lines: 0));
        if (HasKey)
        {
            if (_giphy.Count > 0)
            {
                var g = new UniformGrid { Columns = 3 };
                foreach (var item in _giphy) g.Children.Add(Cell(item.Id, new AnimatedImage(item.Preview.ToString()) { Stretch = Stretch.Uniform }, () => SendGiphy(item)));
                _body.Children.Add(g);
                _body.Children.Add(K.Text(Loc.T("Z GIPHY"), 10, fg: Th.TertiaryB).Center());
            }
            else if (_loading) _body.Children.Add(new Spinner(14).Center().Margin(0, 20, 0, 0));
        }
        if (_query.Length == 0)
        {
            if (_recent.Count > 0)
            {
                _body.Children.Add(K.Text(Loc.T(_kind == Kind.Gif ? "Z twoich czatów" : "Ostatnie naklejki"), 11, FontWeight.SemiBold, Th.SecondaryB));
                var g = new UniformGrid { Columns = 3 };
                foreach (var item in _recent)
                {
                    Control img = item.Mime == "image/gif" ? new AnimatedImage(item.Url) { Stretch = Stretch.Uniform }
                        : new RemoteImage(item.Mime?.StartsWith("video/") == true ? item.Thumb : item.Url, 200, Stretch.Uniform) { Background = null };
                    var it = item;
                    g.Children.Add(Cell(item.EventId, img, () => { _conv.SendAgain(it.EventId); _onSent(); }));
                }
                _body.Children.Add(g);
            }
            else if (!HasKey && !_loading)
            {
                var t = K.Text(Loc.T(_kind == Kind.Gif ? "Tu pojawią się też GIF-y z twoich czatów." : "Tu pojawią się też naklejki z twoich czatów."), 13, fg: Th.SecondaryB, wrap: true, lines: 0);
                t.TextAlignment = TextAlignment.Center;
                t.Margin = new Thickness(10, 30, 10, 0);
                _body.Children.Add(t);
            }
        }
    }

    Control Cell(string id, Control content, Action action)
    {
        var box = new Border
        {
            Child = K.Stack(content, new Spinner(14) { IsVisible = _sending == id }.Center()), Height = 96, Margin = new Thickness(3),
            CornerRadius = new CornerRadius(10), ClipToBounds = true, Cursor = new Cursor(StandardCursorType.Hand),
            Background = _kind == Kind.Gif ? Palette.SecondaryFill(Th.Dark, 0.1).Brush() : Brushes.Transparent,
        };
        return box.OnTap(() => { if (_sending == null) action(); });
    }

    async void SendGiphy(GiphyItem item)
    {
        _sending = item.Id;
        Render();
        try
        {
            var file = await Giphy.Download(item);
            _conv.SendFiles([file]);
            _onSent();
        }
        catch (Exception e) { _error = e.Message; }
        _sending = null;
        Render();
    }
}

/// The composer's smiley panel: emoji, stickers and GIFs in tabs.
public sealed class ComposerPicker : DockPanel
{
    public ComposerPicker(ConversationModel conv, Action<string> onEmoji, Action onSent)
    {
        Width = 360;
        var body = new Border();
        var tabs = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Stretch };
        var seg = new Border { Background = Palette.SecondaryFill(Th.Dark, 0.15).Brush(), CornerRadius = new CornerRadius(7), Padding = new Thickness(2), Margin = new Thickness(12, 10, 12, 6), Child = new UniformGrid { Rows = 1 } };
        var grid = (UniformGrid)seg.Child;
        var titles = new[] { "Emoji", "Naklejki", "GIF" };
        var buttons = new List<ShadowBorder>();
        void Select(int i)
        {
            for (var j = 0; j < buttons.Count; j++)
            {
                buttons[j].Background = j == i ? (Th.Dark ? Palette.White(0.36) : Colors.White).Brush() : Brushes.Transparent;
                if (j == i && !Th.Dark) buttons[j].SetShadow(1, 2, Color.FromArgb(0x22, 0, 0, 0)); else buttons[j].ClearShadow();
            }
            body.Child = i switch
            {
                0 => new EmojiPicker(EmojiPicker.Mode.Insert, null, onEmoji),
                1 => new MediaGrid(MediaGrid.Kind.Sticker, conv, onSent),
                _ => new MediaGrid(MediaGrid.Kind.Gif, conv, onSent),
            };
        }
        for (var i = 0; i < titles.Length; i++)
        {
            var idx = i;
            var b = new ShadowBorder { Child = K.Text(Loc.T(titles[i]), 12, FontWeight.Medium).Center(), Height = 24, CornerRadius = new CornerRadius(5), Cursor = new Cursor(StandardCursorType.Hand) };
            b.OnTap(() => Select(idx));
            buttons.Add(b);
            grid.Children.Add(b);
        }
        Children.Add(seg.Dock(Avalonia.Controls.Dock.Top));
        Children.Add(body);
        Select(0);
    }
}
