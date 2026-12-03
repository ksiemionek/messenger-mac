using System.Diagnostics;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Controls.Primitives;
using Avalonia.Controls.Shapes;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.TextFormatting;
using Avalonia.Threading;
using FluentIcons.Common;

namespace Messenger.UI;

public sealed record MessageLayout(bool FirstInGroup, bool LastInGroup, bool ShowName, bool ShowAvatar, bool ShowStatus, List<ReadReceipt> Readers)
{
    public bool Same(MessageLayout o) => FirstInGroup == o.FirstInGroup && LastInGroup == o.LastInGroup && ShowName == o.ShowName
        && ShowAvatar == o.ShowAvatar && ShowStatus == o.ShowStatus && Readers.Count == o.Readers.Count
        && Readers.Zip(o.Readers).All(p => p.First.UserId == p.Second.UserId && p.First.Avatar == p.Second.Avatar);
}

/// What one row of the message list shows; rows are rebuilt only when this changes.
public sealed record MessageItem(Message Msg, string Fingerprint, MessageLayout Layout, bool ShowTime, bool Highlighted, ChatTheme Theme, bool IsGroup, double TextScale,
    List<ReadReceipt>? SeenBy = null, int SeenTotal = 1, bool TimeAbove = false)
{
    public bool Same(MessageItem o) => Fingerprint == o.Fingerprint && Layout.Same(o.Layout) && ShowTime == o.ShowTime
        && Highlighted == o.Highlighted && Theme.Equals(o.Theme) && IsGroup == o.IsGroup && TextScale == o.TextScale
        && TimeAbove == o.TimeAbove && (SeenBy == null) == (o.SeenBy == null) && (SeenBy == null || SeenBy.Select(r => r.UserId).SequenceEqual(o.SeenBy!.Select(r => r.UserId)));
}

/// Places a message's parts: avatar, the quoted message, the bubble and its hover actions.
/// The bubble is at most 440 wide and leaves at least 80 free on the other side, like the Mac app.
public sealed class MessageLine : Panel
{
    public bool FromMe;
    public Control? Avatar, Quote, Actions, Bubble;
    public double ReactionPad;
    public const double Lane = 18, Tuck = 18;

    double SideInset => FromMe ? Lane : 48;

    protected override Size MeasureOverride(Size available)
    {
        var w = double.IsInfinity(available.Width) ? 800 : available.Width;
        Actions?.Measure(Size.Infinity);
        var actionsW = (Actions?.DesiredSize.Width ?? 0) + 6;
        var max = Math.Max(60, Math.Min(440, w - SideInset - 80 - actionsW));
        Bubble?.Measure(new Size(max, double.PositiveInfinity));
        Quote?.Measure(new Size(Math.Min(max + 40, w - SideInset - 40), double.PositiveInfinity));
        Avatar?.Measure(Size.Infinity);
        var h = BubbleTop() + (Bubble?.DesiredSize.Height ?? 0);
        return new Size(w, h);
    }

    double BubbleTop() => Quote == null ? 0 : Math.Max(0, Quote.DesiredSize.Height - Tuck);

    protected override Size ArrangeOverride(Size final)
    {
        var w = final.Width;
        var top = BubbleTop();
        var b = Bubble?.DesiredSize ?? default;
        var bx = FromMe ? w - Lane - b.Width : 48;
        Quote?.Arrange(new Rect(FromMe ? w - Lane - Quote.DesiredSize.Width : 48, 0, Quote.DesiredSize.Width, Quote.DesiredSize.Height));
        Bubble?.Arrange(new Rect(bx, top, b.Width, b.Height));
        if (Actions != null)
        {
            var a = Actions.DesiredSize;
            var ay = top + (b.Height - ReactionPad) / 2 - a.Height / 2;
            Actions.Arrange(new Rect(FromMe ? bx - 6 - a.Width : bx + b.Width + 6, ay, a.Width, a.Height));
        }
        if (Avatar != null)
        {
            var s = Avatar.DesiredSize;
            Avatar.Arrange(new Rect(12, top + b.Height - ReactionPad - s.Height, s.Width, s.Height));
        }
        return final;
    }

    public void Add(Control? c) { if (c != null) Children.Add(c); }
}

/// Stacks a message's parts (media, text, link card) aligned to its side; parts marked Stretch are widened
/// to the widest other part, so a link card lines up with the text above it.
public sealed class BubbleStack : Panel
{
    public bool Trailing;
    public readonly HashSet<Control> Stretch = new();
    const double Spacing = 2;

    protected override Size MeasureOverride(Size available)
    {
        double w = 0, h = 0;
        foreach (var c in Children)
        {
            c.Measure(new Size(available.Width, double.PositiveInfinity));
            w = Math.Max(w, Math.Min(c.DesiredSize.Width, available.Width));
        }
        foreach (var c in Children.Where(Stretch.Contains)) c.Measure(new Size(w, double.PositiveInfinity));
        foreach (var c in Children) h += c.DesiredSize.Height;
        h += Spacing * Math.Max(0, Children.Count - 1);
        return new Size(w, h);
    }

    protected override Size ArrangeOverride(Size final)
    {
        double y = 0;
        foreach (var c in Children)
        {
            var s = c.DesiredSize;
            var cw = Stretch.Contains(c) ? final.Width : Math.Min(s.Width, final.Width);
            c.Arrange(new Rect(Trailing ? final.Width - cw : 0, y, cw, s.Height));
            y += s.Height + Spacing;
        }
        return final;
    }
}

/// A bubble whose gradient spans the visible chat instead of the bubble, so like in Messenger one colour sweep
/// sits behind all messages and bubbles change colour as they scroll through it.
public sealed class GradientFill : Border
{
    readonly IReadOnlyList<Color> _colors;
    public GradientFill(IReadOnlyList<Color> colors) { _colors = colors; Update(null); }

    public void Update(Visual? viewport)
    {
        if (_colors.Count < 2) { Background = new SolidColorBrush(_colors.Count > 0 ? _colors[0] : Palette.MxBlue); return; }
        double y = 0, h = Math.Max(1, Bounds.Height);
        if (viewport != null && this.TranslatePoint(default, viewport) is { } p) { y = p.Y; h = Math.Max(viewport.Bounds.Height, Bounds.Height); }
        var g = new LinearGradientBrush
        {
            StartPoint = new RelativePoint(0, -y, RelativeUnit.Absolute),
            EndPoint = new RelativePoint(0, -y + h, RelativeUnit.Absolute),
        };
        for (var i = 0; i < _colors.Count; i++) g.GradientStops.Add(new GradientStop(_colors[i], (double)i / (_colors.Count - 1)));
        Background = g;
    }
}

/// Text with clickable web links.
public sealed class LinkText : TextBlock
{
    static readonly Regex Url = new(@"\b(?:https?://|www\.)[^\s<>""]+|\b[a-z0-9][a-z0-9-]*(?:\.[a-z0-9-]+)*\.(?:com|pl|net|org|io|eu|dev|app|me|tv|gl|ly|be|co|de|uk|info)(?:/[^\s<>""]*)?", RegexOptions.IgnoreCase | RegexOptions.Compiled);
    readonly List<(int Start, int End, string Url)> _links = new();

    public LinkText(string text, IBrush fg, IBrush linkFg, double size)
    {
        TextWrapping = TextWrapping.Wrap;
        FontSize = size;
        Foreground = fg;
        if (!text.Contains('.') && !text.Contains(':')) { Text = text; return; }
        var pos = 0;
        foreach (Match m in Url.Matches(text))
        {
            var u = m.Value.TrimEnd('.', ',', ')', '!', '?', ';', ':');
            if (m.Index > pos) Inlines!.Add(new Run(text[pos..m.Index]));
            Inlines!.Add(new Run(u) { TextDecorations = Avalonia.Media.TextDecorations.Underline, Foreground = linkFg });
            _links.Add((m.Index, m.Index + u.Length, u.StartsWith("http", StringComparison.OrdinalIgnoreCase) ? u : "https://" + u));
            pos = m.Index + u.Length;
        }
        if (_links.Count == 0) { Inlines!.Clear(); Text = text; return; }
        if (pos < text.Length) Inlines!.Add(new Run(text[pos..]));
        PointerMoved += (_, e) => Cursor = LinkAt(e.GetPosition(this)) != null ? new Cursor(StandardCursorType.Hand) : Cursor.Default;
        PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(this).Properties.IsLeftButtonPressed || LinkAt(e.GetPosition(this)) is not { } url) return;
            e.Handled = true;
            Open(url);
        };
    }

    string? LinkAt(Point p)
    {
        if (_links.Count == 0) return null;
        var hit = TextLayout.HitTestPoint(p);
        if (!hit.IsInside) return null;
        var i = hit.TextPosition;
        return _links.FirstOrDefault(l => i >= l.Start && i < l.End).Url;
    }

    public static string? FirstUrl(string text) => Url.Match(text) is { Success: true } m ? m.Value : null;

    public static void Open(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
    }
}

/// One message in the chat: bubble, quote, reactions, hover actions, time and status lines.
public sealed class MessageRow : StackPanel
{
    readonly MessageItem _item;
    readonly ConversationModel _conv;
    readonly ConversationView _view;
    Message Msg => _item.Msg;
    ChatTheme Theme => _item.Theme;
    double Scale => _item.TextScale;
    IBrush MetaB => (Theme.HasBackground ? Theme.SecondaryTextColor : Palette.Secondary(Theme.Dark)).Brush();
    Control? _actions;
    bool _pickerOpen;
    public Control? BubbleControl { get; private set; }
    public string EventId => Msg.EventId;

    public MessageRow(MessageItem item, ConversationModel conv, ConversationView view)
    {
        _item = item; _conv = conv; _view = view;
        Orientation = Orientation.Vertical;
        Spacing = 2;
        Background = Brushes.Transparent;
        if (Msg.IsSystem) BuildSystem(); else BuildBubble();
    }

    // MARK: system notes

    void BuildSystem()
    {
        Margin = new Thickness(0, 6);
        if (_item.ShowTime && !_item.TimeAbove) Children.Add(FadeIn(K.Text(TimeFormat.Separator(Msg.Date), 11, fg: MetaB).Center().Margin(0, 6, 0, 0)));
        var t = K.Text(Msg.Body, 12 * Scale, fg: MetaB, wrap: true, lines: 0);
        t.TextAlignment = TextAlignment.Center;
        t.HorizontalAlignment = HorizontalAlignment.Center;
        t.Margin = new Thickness(40, 0);
        t.OnTap(() => _view.ToggleTime(Msg.EventId));
        Children.Add(t);
        AddFooter();
    }

    // MARK: bubbles

    bool HasReactions => Msg.Reactions is { Count: > 0 };

    void BuildBubble()
    {
        var L = _item.Layout;
        Margin = new Thickness(0, L.FirstInGroup ? 10 : 2, 0, 0);
        if (_item.ShowTime && !_item.TimeAbove)
        {
            var text = Msg.Edited ? Loc.F("Wiadomość edytowana · %@", TimeFormat.Separator(Msg.Date)) : TimeFormat.Separator(Msg.Date);
            Children.Add(FadeIn(K.Text(text, 11, fg: MetaB).Center().Margin(0, 10, 0, 4)));
        }
        if (L.ShowName && !Msg.FromMe)
            Children.Add(K.Text(_conv.DisplayName(Msg.Sender, Msg.SenderName), 11, fg: MetaB).Margin(12 + 28 + 8 + 4, 6, 0, 0));

        var line = new MessageLine { FromMe = Msg.FromMe, ReactionPad = HasReactions ? 18 : 0 };
        if (!Msg.FromMe && L.ShowAvatar) line.Avatar = new Avatar(Msg.SenderAvatar, Msg.SenderName, 28);
        if (Msg.ReplyTo is { } reply) line.Quote = ReplyQuote(reply);
        var content = Content();
        var bubble = new OverlayPanel { Children = { content } };
        if (HasReactions)
        {
            content.Margin = new Thickness(0, 0, 0, 18);
            var pill = ReactionsPill();
            bubble.Children.Add(pill);
        }
        bubble.RenderTransformOrigin = new RelativePoint(Msg.FromMe ? 1 : 0, 0.5, RelativeUnit.Relative);
        OnBubbleClick(content);
        // a clicked message dims a little while its time and "seen by" show
        if (_item.ShowTime && !_item.Highlighted)
            content.AttachedToVisualTree += (_, _) => Anim.Run(180, t => content.Opacity = 1 - 0.2 * Anim.EaseOut(t));
        content.ContextRequested += (_, e) => { content.ContextMenu = MenuFor(); };
        BubbleControl = bubble;
        line.Bubble = bubble;
        _actions = Actions();
        line.Actions = _actions;
        line.Add(line.Quote); line.Add(line.Avatar); line.Add(_actions); line.Add(bubble);
        Children.Add(line);
        // like the phone app: the words go between the bubble and its receipts
        if (_item.SeenBy is { } seen) AddSeenLine(seen);
        AddFooter();
        this.OnHover(h => SetActionsVisible(h || _pickerOpen));
        if (_item.Highlighted) Pop(bubble);
    }

    /// One click shows the time and "seen by"; a double click only reacts with the first of the quick
    /// reactions, like a double tap on the phone. So a single click waits out the double-click time
    /// before it counts, and the second click of a double click cancels it.
    void OnBubbleClick(Control content)
    {
        IDisposable? pending = null;
        var pressed = false;
        content.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(content).Properties.IsLeftButtonPressed) return;
            pressed = e.ClickCount == 1;
            if (e.ClickCount != 2) return;
            pending?.Dispose(); pending = null;
            if (!Msg.Deleted && Prefs.QuickReactions.FirstOrDefault() is { } first) _conv.React(Msg, first);
        };
        content.PointerReleased += (_, e) =>
        {
            if (!pressed || e.InitialPressMouseButton != MouseButton.Left) return;
            pressed = false;
            if (!new Rect(content.Bounds.Size).Contains(e.GetPosition(content))) return;
            var wait = Application.Current?.PlatformSettings?.GetDoubleTapTime(PointerType.Mouse) ?? TimeSpan.FromMilliseconds(500);
            pending?.Dispose();
            pending = DispatcherTimer.RunOnce(() => { pending = null; _view.ToggleTime(Msg.EventId); }, wait);
        };
        content.PointerCaptureLost += (_, _) => pressed = false;
    }

    static void Pop(Control bubble)
    {
        Anim.Run(1450, t =>
        {
            // up with a springy overshoot over the first ~0.45 s, back down over the rest
            var ms = t * 1450;
            double s = ms < 700 ? 1 + 0.08 * Anim.Spring(ms / 700) : 1 + 0.08 * (1 - Anim.EaseInOut(Math.Min(1, (ms - 1100) / 350.0 > 0 ? (ms - 1100) / 350.0 : 0)));
            bubble.RenderTransform = new ScaleTransform(s, s);
        }, () => bubble.RenderTransform = null);
    }

    static Control FadeIn(Control c)
    {
        c.Opacity = 0;
        c.AttachedToVisualTree += (_, _) => Anim.Run(160, t => c.Opacity = Anim.EaseOut(t));
        return c;
    }

    CornerRadius BubbleRadius()
    {
        const double big = 18, small = 5;
        var L = _item.Layout;
        var topOwn = L.FirstInGroup || Msg.ReplyTo != null ? big : small;
        var bottomOwn = L.LastInGroup ? big : small;
        // topLeft, topRight, bottomRight, bottomLeft
        return Msg.FromMe ? new CornerRadius(big, topOwn, bottomOwn, big) : new CornerRadius(topOwn, big, big, bottomOwn);
    }

    string FirstName
    {
        get
        {
            var n = _conv.DisplayName(Msg.Sender, Msg.SenderName);
            return n.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? n;
        }
    }

    Control Content()
    {
        var radius = BubbleRadius();
        if (Msg.Deleted)
        {
            var t = K.Text(Msg.FromMe ? Loc.T("Usunąłeś wiadomość") : Loc.F("%@ usunął(a) wiadomość", FirstName), 14 * Scale, fg: Th.SecondaryB, wrap: true, lines: 0);
            t.FontStyle = FontStyle.Italic;
            return new Border { Child = t, Padding = new Thickness(12, 8), CornerRadius = radius, BorderThickness = new Thickness(1), BorderBrush = Palette.SecondaryFill(Theme.Dark, 0.4).Brush() };
        }
        if (Msg.Kind == "notice" && Msg.Body.StartsWith("Failed to transfer")) return new FailedMediaView(Msg, _conv, Scale);
        if (Msg.IsOnlyEmoji) return new TextBlock { Text = Msg.Body, FontSize = 40 * Scale, FontFamily = Th.EmojiFont };
        var stack = new BubbleStack { Trailing = Msg.FromMe };
        if (Msg.Media is { } media) stack.Children.Add(MediaView(media, radius));
        if (Msg.Kind == "location") stack.Children.Add(LocationView(radius));
        if (Msg.Body.Length > 0 || Msg.Kind == "text") stack.Children.Add(TextBubble(radius));
        if (Msg.Links?.FirstOrDefault() is { Url.Length: > 0 } link)
        {
            var card = LinkCard(link);
            stack.Children.Add(card);
            stack.Stretch.Add(card);
        }
        return stack;
    }

    Control TextBubble(CornerRadius radius)
    {
        var fg = (Msg.FromMe ? Theme.OutgoingText : Theme.IncomingTextColor).Brush();
        var linkFg = Msg.FromMe ? fg : Theme.Accent.Brush();
        var text = new LinkText(Msg.Body, fg, linkFg, 14.5 * Scale);
        if (Msg.Kind == "emote") text.FontStyle = FontStyle.Italic;
        Border b;
        if (Msg.FromMe) b = new GradientFill(Theme.Colors);
        else if (Theme.Incoming is { Count: > 1 } inc) b = new GradientFill(inc);
        else b = new Border { Background = Theme.IncomingFill };
        b.Child = text;
        b.CornerRadius = radius;
        b.Padding = new Thickness(12, 8);
        if (Msg.Status == "sending") b.Opacity = 0.7;
        return b;
    }

    static Size MediaSize(MediaInfo m, double maxW = 300, double maxH = 340)
    {
        double w = m.Width ?? 0, h = m.Height ?? 0;
        if (w <= 0 || h <= 0) return new Size(240, 240);
        var s = Math.Min(Math.Min(maxW / w, maxH / h), 1);
        return new Size(Math.Max(w * s, 60), Math.Max(h * s, 60));
    }

    Control MediaView(MediaInfo m, CornerRadius radius)
    {
        var incoming = Theme.IncomingSolid;
        switch (Msg.Kind)
        {
            case "sticker":
                return new RemoteImage(m.Url, 130, Stretch.Uniform) { Width = 130, Height = 130, Background = null };
            case "image":
            {
                var size = MediaSize(m);
                Control img = m.Gif == true || m.Mime == "image/gif"
                    ? new AnimatedImage(m.Url) { Stretch = Stretch.UniformToFill }
                    : new RemoteImage(m.Url, Math.Max(size.Width, size.Height));
                var box = new AspectBox(img, size) { CornerRadius = new CornerRadius(16) };
                box.Cursor = new Cursor(StandardCursorType.Hand);
                box.OnTap(e => { AppModel.Shared.ViewerImage = m.Url; });
                return box;
            }
            case "video":
            {
                var size = MediaSize(m);
                return new AspectBox(new VideoView(m, loopMuted: m.Gif == true), size) { CornerRadius = new CornerRadius(16) };
            }
            case "audio":
                return new VoiceMessageView(m, Msg.FromMe, incoming, Theme);
            default:
                return new FileBubble(m, Msg.FromMe, incoming, Theme);
        }
    }

    Control LocationView(CornerRadius radius)
    {
        var row = K.H(6, K.Icon(Symbol.Location, 16, Theme.IncomingTextColor.Brush()), K.Text(Loc.T("Lokalizacja – otwórz w Mapach"), 14 * Scale, fg: Theme.IncomingTextColor.Brush()));
        var b = new Border { Child = row, Padding = new Thickness(12, 8), CornerRadius = radius, Background = Theme.IncomingSolid.Brush(), Cursor = new Cursor(StandardCursorType.Hand) };
        return b.OnTap(() =>
        {
            if (Msg.Location is not { } loc) return;
            var coords = loc.Split(':').Last().Split(';').First().Split(',');
            if (coords.Length >= 2) LinkText.Open($"https://www.google.com/maps?q={coords[0]},{coords[1]}");
        });
    }

    static bool SameSite(string text, string host, string url)
    {
        static string Bare(string s)
        {
            var t = s.ToLowerInvariant();
            foreach (var p in new[] { "https://", "http://", "www." }) if (t.StartsWith(p)) t = t[p.Length..];
            return t.TrimEnd('/');
        }
        var d = Bare(text);
        return d == Bare(host) || d == Bare(url);
    }

    Control LinkCard(LinkPreview link)
    {
        var v = new StackPanel();
        if (!string.IsNullOrEmpty(link.Image))
            v.Children.Add(new AspectFill(new RemoteImage(link.Image, 520), 2));
        var info = K.V(2);
        info.Margin = new Thickness(10);
        if (!string.IsNullOrEmpty(link.Title)) info.Children.Add(K.Text(link.Title, 13, FontWeight.Bold, Theme.IncomingTextColor.Brush(), wrap: true, lines: 2));
        var host = Uri.TryCreate(link.Url, UriKind.Absolute, out var u) ? u.Host : link.Url;
        if (link.Description?.Trim() is { Length: > 0 } d && !SameSite(d, host, link.Url))
            info.Children.Add(K.Text(d, 11, fg: Theme.SecondaryTextColor.Brush(), wrap: true, lines: 2));
        info.Children.Add(K.Text(host, 10, fg: Theme.SecondaryTextColor.Brush()));
        v.Children.Add(info);
        var card = new Border
        {
            Child = v, CornerRadius = new CornerRadius(14), ClipToBounds = true, Background = Theme.IncomingSolid.Brush(),
            MinWidth = 220, Width = 280, Cursor = new Cursor(StandardCursorType.Hand),
        };
        // as wide as the text above it (at least 220), so the two read as one message
        card.Width = double.NaN;
        card.MinWidth = 220;
        return card.OnTap(() => LinkText.Open(link.Url));
    }

    // MARK: reply quote

    Control ReplyQuote(ReplyPreview r)
    {
        var me = Msg.FromMe;
        var label = me && r.FromMe ? Loc.T("Odpowiedziałeś sobie")
            : me ? Loc.F("Odpowiedziałeś: %@", r.SenderName)
            : r.FromMe ? Loc.F("%@ odpowiedział(a) Ci", FirstName)
            : Loc.F("%@ odpowiedział(a): %@", FirstName, r.SenderName);
        var head = K.H(5, K.Icon(Symbol.ArrowReply, 11 * Scale, Theme.QuoteText.Brush(), filled: true).VCenter(), K.Text(label, 12 * Scale, fg: MetaB).VCenter());
        head.Margin = new Thickness(6, 0);
        head.HorizontalAlignment = me ? HorizontalAlignment.Right : HorizontalAlignment.Left;
        var text = K.Text(Loc.T(r.Preview), 13.5 * Scale, fg: Theme.QuoteText.Brush(), wrap: true, lines: 3);
        if (r.Deleted) text.FontStyle = FontStyle.Italic;
        // tucked a full corner radius under the reply, square on the aligned side
        var quote = new Border
        {
            Child = text, MaxWidth = 380, Background = Theme.QuoteFill.Brush(),
            Padding = new Thickness(12, 9, 12, 6 + MessageLine.Tuck),
            CornerRadius = me ? new CornerRadius(18, 18, 0, 18) : new CornerRadius(18, 18, 18, 0),
            HorizontalAlignment = me ? HorizontalAlignment.Right : HorizontalAlignment.Left,
            Cursor = new Cursor(StandardCursorType.Hand),
        };
        ToolTip.SetTip(quote, Loc.T("Pokaż oryginalną wiadomość"));
        quote.OnTap(() => _view.Jump(r.EventId));
        var v = K.V(8, head, quote);
        v.Margin = new Thickness(0, 4, 0, 0);
        return v;
    }

    // MARK: reactions

    Control ReactionsPill()
    {
        var reactions = Msg.Reactions!;
        var total = reactions.Sum(r => r.Count);
        var row = K.H(1);
        foreach (var r in reactions.Take(3)) row.Children.Add(new TextBlock { Text = r.Key, FontSize = 14, FontFamily = Th.EmojiFont, VerticalAlignment = VerticalAlignment.Center });
        if (total > 1)
            row.Children.Add(K.Text(total.ToString(), 12, FontWeight.Medium, (Theme.Dark ? Palette.White(1, 0.9) : Palette.PrimaryFill(false, 0.75)).Brush()).VCenter().Margin(3, 0, 0, 0));
        var pill = new ShadowBorder
        {
            Child = row, Height = 24, Padding = new Thickness(total > 1 ? 7 : 5, 0), CornerRadius = new CornerRadius(12),
            Background = (Theme.ReactionPill ?? (Theme.Dark ? Palette.White(0.2) : Colors.White)).Brush(),
            HorizontalAlignment = Msg.FromMe ? HorizontalAlignment.Left : HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Bottom,
            Margin = new Thickness(Msg.FromMe ? -4 : 0, 0, Msg.FromMe ? 0 : -4, 0),
            Cursor = new Cursor(StandardCursorType.Hand),
        };
        if (!Theme.Dark && !Theme.HasBackground) pill.SetShadow(0.5, 3, Color.FromArgb(0x26, 0, 0, 0));
        // the pill sits on the bubble's bottom corner: 6 pt over the bubble, the rest in the room below it
        pill.RenderTransform = new TranslateTransform(0, 0);
        ToolTip.SetTip(pill, Loc.T("Kto zareagował"));
        pill.OnTap(() => FloatingPanel.Show(pill, new ReactionsList(Msg.Reactions ?? new(), AppModel.Shared.Status?.User, key =>
        {
            FloatingPanel.CloseAll();
            _conv.React(Msg, key);
        }), PlacementMode.Top));
        return pill;
    }

    // MARK: hover actions

    void SetActionsVisible(bool on)
    {
        if (_actions == null) return;
        var show = on && !Msg.Deleted;
        _actions.Opacity = show ? 1 : 0;
        _actions.IsHitTestVisible = show;
    }

    Control Actions()
    {
        var fg = Th.SecondaryB;
        Control Circle(Control inner, string tip, Action<Control> action)
        {
            var c = new Border { Width = 26, Height = 26, CornerRadius = new CornerRadius(13), Child = inner.Center(), Background = Palette.SecondaryFill(Th.Dark, 0.12).Brush(), Cursor = new Cursor(StandardCursorType.Hand) };
            ToolTip.SetTip(c, Loc.T(tip));
            c.OnHover(h => c.Background = Palette.SecondaryFill(Th.Dark, h ? 0.28 : 0.12).Brush());
            c.OnTap(() => action(c));
            return c;
        }
        var react = Circle(K.Icon(Symbol.Emoji, 15, fg, filled: true), "Reaguj", c =>
        {
            _pickerOpen = true;
            var current = Msg.Reactions?.FirstOrDefault(r => r.Mine)?.Key;
            FloatingPanel.Show(c, new EmojiPicker(EmojiPicker.Mode.Reaction, current, key =>
            {
                FloatingPanel.CloseAll();
                _conv.React(Msg, key);
            }), PlacementMode.Top, onClosed: () => { _pickerOpen = false; SetActionsVisible(IsPointerOver); });
        });
        var reply = Circle(K.Icon(Symbol.ArrowReply, 14, fg, filled: true), "Odpowiedz", _ => { _conv.Editing = null; _conv.ReplyTo = Msg; _view.FocusComposer(); });
        var dots = new Canvas { Width = 15.4, Height = 3.4 };
        for (var i = 0; i < 3; i++)
        {
            var e = new Ellipse { Width = 3.4, Height = 3.4, Fill = fg };
            Canvas.SetLeft(e, i * 6);
            dots.Children.Add(e);
        }
        var more = Circle(dots, "Więcej", c =>
        {
            var m = MenuFor();
            m.PlacementTarget = c;
            m.Placement = PlacementMode.Bottom;
            m.Open(c);
        });
        var p = Msg.FromMe ? K.H(2, react, reply, more) : K.H(2, react, reply, more);
        if (Msg.FromMe) { p.Children.Clear(); p.Children.Add(more); p.Children.Add(reply); p.Children.Add(react); }
        p.Opacity = 0;
        p.IsHitTestVisible = false;
        p.Transitions = [new Avalonia.Animation.DoubleTransition { Property = OpacityProperty, Duration = TimeSpan.FromMilliseconds(100) }];
        return p;
    }

    ContextMenu MenuFor()
    {
        var m = new ContextMenu();
        if (Msg.Deleted) return m;
        MenuItem Item(string title, Action a, Symbol? icon = null, bool destructive = false)
        {
            var i = new MenuItem { Header = Loc.T(title) };
            if (icon is { } s) i.Icon = K.Icon(s, 16, destructive ? Palette.Rgb(0.93, 0.23, 0.23).Brush() : null);
            if (destructive) i.Foreground = Palette.Rgb(0.93, 0.23, 0.23).Brush();
            i.Click += (_, _) => a();
            return i;
        }
        var reactMenu = new MenuItem { Header = Loc.T("Reaguj"), Icon = K.Icon(Symbol.Emoji, 16) };
        foreach (var k in Prefs.QuickReactions)
        {
            var key = k;
            var i = new MenuItem { Header = new TextBlock { Text = key, FontFamily = Th.EmojiFont, FontSize = 16 } };
            i.Click += (_, _) => _conv.React(Msg, key);
            reactMenu.Items.Add(i);
        }
        m.Items.Add(reactMenu);
        m.Items.Add(Item("Odpowiedz", () => { _conv.Editing = null; _conv.ReplyTo = Msg; _view.FocusComposer(); }, Symbol.ArrowReply));
        if (Msg.Status != "sending" && Msg.Status != "failed" && Msg.Kind != "location")
            m.Items.Add(Item("Przekaż…", () => AppModel.Shared.Forwarding = Msg, Symbol.ArrowForward));
        if (Msg.Body.Length > 0)
            m.Items.Add(Item("Kopiuj", () => _ = Clipboard.CopyText(Msg.Body), Symbol.Copy));
        if (Msg.Media is { } media && Engine.Shared.MediaUrl(media.Url) is { } url)
        {
            if (Msg.Kind is "image" or "sticker") m.Items.Add(Item("Kopiuj obraz", () => _ = Clipboard.CopyImage(url), Symbol.ImageCopy));
            m.Items.Add(Item("Zapisz plik…", () => _ = Clipboard.SaveMedia(url, media.Name ?? "plik"), Symbol.ArrowDownload));
        }
        if (Msg.FromMe && Msg.Kind == "text") m.Items.Add(Item("Edytuj", () => { _conv.StartEditing(Msg); _view.FocusComposer(); }, Symbol.Edit));
        var canDeleteForMe = _conv.Settings?.CanDeleteForMe == true && Msg.Status != "sending" && Msg.Status != "failed";
        if (Msg.FromMe || canDeleteForMe) m.Items.Add(new Separator());
        if (Msg.FromMe) m.Items.Add(Item("Cofnij wysłanie (usuń u wszystkich)", () => _conv.Delete(Msg), Symbol.Delete, true));
        if (canDeleteForMe) m.Items.Add(Item("Usuń u siebie", () => _ = _conv.DeleteForMe(Msg), Symbol.Delete, true));
        return m;
    }

    // MARK: footer

    void AddFooter()
    {
        var L = _item.Layout;
        var edited = Msg.Edited && !Msg.Deleted;
        var failed = Msg.Status == "failed";
        // while "seen by" shows under it, its own row of pictures replaces the receipts
        var shown = L.Readers;
        if (!(edited || failed || L.ShowStatus || shown.Count > 0)) return;
        var words = K.H(4);
        if (edited) words.Children.Add(K.Text(Loc.T("Edytowano"), 10.5, fg: MetaB));
        if (failed)
        {
            var red = Palette.Rgb(0.93, 0.23, 0.23).Brush();
            var label = Msg.Error is { } err ? Loc.F("Nie wysłano: %@", Loc.T(err)) : Loc.T("Nie wysłano");
            words.Children.Add(K.H(3, K.Icon(Symbol.ErrorCircle, 11, red, filled: true).VCenter(), K.Text(label, 10.5, fg: red).VCenter()));
        }
        else if (L.ShowStatus && L.Readers.Count == 0)
            words.Children.Add(K.Text(Loc.T(Msg.Status == "sending" ? "Wysyłanie…" : "Wysłano"), 10.5, fg: MetaB));
        // like the phone app: the words line up with the bubble's text, not its rounded edge
        var inset = Msg.FromMe && shown.Count > 0 ? 0 : 12;
        words.Margin = Msg.FromMe ? new Thickness(0, 0, inset, 0) : new Thickness(inset, 0, 0, 0);
        var readers = K.H(4);
        // the same pictures, order and limit as the "seen by" row, so clicking only adds the words
        foreach (var r in shown.Take(MaxSeenAvatars))
        {
            var a = new Avatar(r.Avatar, r.Name, 14);
            ToolTip.SetTip(a, Loc.F("Wyświetlone przez: %@", r.Name));
            readers.Children.Add(a);
        }
        if (shown.Count > MaxSeenAvatars) readers.Children.Add(K.Text($"+{shown.Count - MaxSeenAvatars}", 10.5, FontWeight.SemiBold, MetaB).VCenter());
        readers.Background = Brushes.Transparent;
        readers.OnTap(() => _view.ToggleTime(Msg.EventId));
        var row = new DockPanel { Margin = new Thickness(Msg.FromMe ? 0 : 48, 1, MessageLine.Lane, 0) };
        // read receipts always sit at the right edge, whoever sent the message
        row.Children.Add(readers.Dock(Avalonia.Controls.Dock.Right).VCenter());
        if (Msg.FromMe) { words.HorizontalAlignment = HorizontalAlignment.Right; words.Margin = new Thickness(0, 0, inset + (shown.Count > 0 ? 4 : 0), 0); }
        row.Children.Add(words.VCenter());
        Children.Add(row);
    }

    /// Under a clicked message (anyone's, always at the right edge by the receipts), like the phone app: "Seen" in a chat with one person;
    /// in a group "Seen by everyone" or the first few names. Pictures stay in the receipts row only.
    /// most pictures in a row of readers before the rest becomes "+N"
    const int MaxSeenAvatars = 8;

    void AddSeenLine(List<ReadReceipt> seen)
    {
        const int maxNames = 3;
        // nothing to add when nobody else has seen it: the last one of mine already says "Sent" under it,
        // and an empty line would only push that word away
        if (seen.Count == 0 && (!Msg.FromMe || _item.Layout.ShowStatus)) return;
        var box = new StackPanel { Spacing = 4, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(80, 2, MessageLine.Lane + 12, 0) };
        if (seen.Count == 0)
            box.Children.Add(K.Text(Loc.T(Msg.Status == "sending" ? "Wysyłanie…" : "Wysłano"), 10.5, fg: MetaB).Hug());
        else if (!_item.IsGroup)
            box.Children.Add(K.Text(Loc.T("Wyświetlono"), 10.5, fg: Theme.Accent.Brush()).Hug());
        else
        {
            var names = seen.Select(r => _conv.DisplayName(r.UserId, r.Name)).ToList();
            var text = seen.Count >= _item.SeenTotal ? Loc.T("Wyświetlona przez: wszyscy") : Loc.F("Wyświetlona przez: %@", NameList(names, maxNames));
            box.Children.Add(new TextBlock { Text = text, FontSize = 10.5, Foreground = MetaB, TextTrimming = TextTrimming.CharacterEllipsis, HorizontalAlignment = HorizontalAlignment.Right });
        }
        Children.Add(FadeIn(box));
    }

    /// "A, B i C"; past `max` names the rest becomes a count: "A, B, C +12".
    static string NameList(List<string> names, int max)
    {
        var first = names.Select(n => n.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? n).ToList();
        if (first.Count > max) return string.Join(", ", first.Take(max)) + $" +{first.Count - max}";
        if (first.Count <= 1) return first.FirstOrDefault() ?? "";
        return Loc.F("%@ i %@", string.Join(", ", first.SkipLast(1)), first[^1]);
    }

    /// keeps theme gradients lined up with the visible chat
    public void UpdateGradients(Visual viewport)
    {
        foreach (var g in this.GetLogicalDescendantsOfType<GradientFill>()) g.Update(viewport);
    }
}

/// Shows `child` at `size`, shrinking with the chat (keeping the aspect ratio) when there isn't room.
public sealed class AspectBox : Border
{
    readonly Size _size;
    public AspectBox(Control child, Size size)
    {
        _size = size;
        Child = child;
        ClipToBounds = true;
    }

    protected override Size MeasureOverride(Size available)
    {
        var w = Math.Min(_size.Width, available.Width);
        var h = w * _size.Height / Math.Max(1, _size.Width);
        Child?.Measure(new Size(w, h));
        return new Size(w, h);
    }

    protected override Size ArrangeOverride(Size final)
    {
        Child?.Arrange(new Rect(final));
        return final;
    }
}

/// A box `ratio` times as wide as tall, filled by the child (link card images).
public sealed class AspectFill : Border
{
    readonly double _ratio;
    public AspectFill(Control child, double ratio) { Child = child; _ratio = ratio; ClipToBounds = true; }
    protected override Size MeasureOverride(Size available)
    {
        var w = double.IsInfinity(available.Width) ? 280 : available.Width;
        Child?.Measure(new Size(w, w / _ratio));
        return new Size(Math.Min(w, 280), Math.Min(w, 280) / _ratio);
    }
    protected override Size ArrangeOverride(Size final)
    {
        var s = new Size(final.Width, final.Width / _ratio);
        Child?.Arrange(new Rect(s));
        return s;
    }
}

/// Stand-in for an attachment the engine couldn't download; lets the user fetch it again from Messenger.
public sealed class FailedMediaView : Border
{
    static readonly HashSet<string> AutoTried = [];

    public FailedMediaView(Message msg, ConversationModel conv, double scale)
    {
        var fg = Th.SecondaryB;
        var error = K.Text("", 11, fg: fg, wrap: true, lines: 0);
        error.IsVisible = false;
        var spinner = new Spinner(11) { IsVisible = false };
        var icon = K.Icon(Symbol.ArrowClockwise, 12, fg);
        var label = K.Text(Loc.T("Pobierz ponownie"), 11, FontWeight.SemiBold, fg);
        var retry = new IconButton(K.H(5, spinner.VCenter(), icon.VCenter(), label.VCenter()));
        var loading = false;
        async Task Fetch(bool quietly)
        {
            if (loading) return;
            loading = true;
            spinner.IsVisible = true; icon.IsVisible = false; label.Text = Loc.T("Pobieranie…"); error.IsVisible = false;
            try { await Engine.Shared.Post(conv.Path + "/refetch", new { event_id = msg.EventId }, 90); }
            catch (Exception e) when (!quietly)
            {
                error.Text = Loc.F("Messenger nie oddał tego załącznika (%@). Na telefonie powinien być widoczny.", e.Message);
                error.IsVisible = true;
            }
            catch { }
            loading = false;
            spinner.IsVisible = false; icon.IsVisible = true; label.Text = Loc.T("Pobierz ponownie");
        }
        retry.Action = () => Fetch(false);
        // Attachments mostly fail while catching up after sleep, before the encrypted connection is back;
        // by the time one is on screen it can usually be fetched, so try once on our own (once per message
        // per launch, so a lasting failure doesn't loop)
        AttachedToVisualTree += (_, _) => { if (AutoTried.Add(msg.EventId)) _ = Fetch(true); };
        var v = K.V(6, K.H(6, K.Icon(Symbol.Attach, 15, fg).VCenter(), K.Text(Loc.T("Nie udało się pobrać załącznika"), 14 * scale, fg: fg).VCenter()), error, retry);
        var dash = new Rectangle { Stroke = Palette.SecondaryFill(Th.Dark, 0.4).Brush(), StrokeThickness = 1, StrokeDashArray = [4, 3], RadiusX = 16, RadiusY = 16, IsHitTestVisible = false };
        Child = K.Stack(dash, v.Margin(12, 8));
        MaxWidth = 320;
    }
}

/// Sized by its first child alone; the others are laid over it and may stick out (like SwiftUI's .overlay).
public sealed class OverlayPanel : Panel
{
    protected override Size MeasureOverride(Size available)
    {
        if (Children.Count == 0) return default;
        Children[0].Measure(available);
        var s = Children[0].DesiredSize;
        for (var i = 1; i < Children.Count; i++) Children[i].Measure(new Size(double.PositiveInfinity, double.PositiveInfinity));
        return s;
    }

    protected override Size ArrangeOverride(Size final)
    {
        if (Children.Count == 0) return final;
        Children[0].Arrange(new Rect(final));
        for (var i = 1; i < Children.Count; i++)
        {
            var c = Children[i];
            var d = c.DesiredSize;
            var m = c.Margin;
            var w = d.Width - m.Left - m.Right;
            var h = d.Height - m.Top - m.Bottom;
            var x = c.HorizontalAlignment switch
            {
                HorizontalAlignment.Right => final.Width - w + m.Left - m.Right - m.Left,
                HorizontalAlignment.Center => (final.Width - w) / 2,
                HorizontalAlignment.Stretch when w <= final.Width => 0,
                _ => 0,
            };
            if (c.HorizontalAlignment == HorizontalAlignment.Right) x = final.Width - w - m.Right;
            else if (c.HorizontalAlignment == HorizontalAlignment.Left) x = m.Left;
            var y = c.VerticalAlignment switch
            {
                VerticalAlignment.Bottom => final.Height - h - m.Bottom,
                VerticalAlignment.Center => (final.Height - h) / 2,
                _ => m.Top,
            };
            c.Arrange(new Rect(x - m.Left, y - m.Top, d.Width, d.Height));
        }
        return final;
    }
}

static class SeenText
{
    public static TextBlock Hug(this TextBlock t) { t.HorizontalAlignment = HorizontalAlignment.Right; return t; }
}
