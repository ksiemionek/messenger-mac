using Avalonia;
using Avalonia.Media;

namespace Messenger.Core;

/// Colours used across the app, matching the Mac app's palette.
public static class Palette
{
    public static readonly Color MxBlue = Rgb(0.0, 0.52, 1.0);
    public static readonly Color MxPurple = Rgb(0.54, 0.27, 1.0);
    public static readonly Color IncomingLight = Rgb(0.94, 0.94, 0.95);
    public static readonly Color IncomingDark = Rgb(0.20, 0.20, 0.22);

    public static Color Rgb(double r, double g, double b, double a = 1) =>
        Color.FromArgb((byte)Math.Round(a * 255), (byte)Math.Round(r * 255), (byte)Math.Round(g * 255), (byte)Math.Round(b * 255));
    public static Color White(double w, double a = 1) => Rgb(w, w, w, a);

    public static Color Primary(bool dark) => dark ? Colors.White : Colors.Black;
    /// macOS "secondary" label: the primary colour at about half strength
    public static Color Secondary(bool dark) => dark ? Rgb(0.92, 0.92, 0.96, 0.6) : Rgb(0.24, 0.24, 0.26, 0.6);
    public static Color Tertiary(bool dark) => dark ? Rgb(0.92, 0.92, 0.96, 0.3) : Rgb(0.24, 0.24, 0.26, 0.3);
    /// Color.secondary.opacity(x): the grey fills of capsules and chips
    public static Color SecondaryFill(bool dark, double opacity) => dark ? Rgb(0.6, 0.6, 0.64, opacity) : Rgb(0.5, 0.5, 0.52, opacity);
    /// Color.primary.opacity(x): hover and selection highlights
    public static Color PrimaryFill(bool dark, double opacity) => dark ? Rgb(1, 1, 1, opacity) : Rgb(0, 0, 0, opacity);
    public static Color WindowBackground(bool dark) => dark ? Rgb(0.118, 0.118, 0.118) : Rgb(0.96, 0.96, 0.96);

    public static Color WithAlpha(this Color c, double a) => Color.FromArgb((byte)Math.Round(a * 255), c.R, c.G, c.B);

    /// like SwiftUI's Color.mix(with:by:) in sRGB
    public static Color Mix(this Color a, Color b, double t)
    {
        byte L(byte x, byte y) => (byte)Math.Round(x + (y - x) * t);
        return Color.FromArgb(L(a.A, b.A), L(a.R, b.R), L(a.G, b.G), L(a.B, b.B));
    }

    public static IBrush Brush(this Color c) => new SolidColorBrush(c);

    public static IBrush Vertical(IReadOnlyList<Color> colors)
    {
        if (colors.Count == 1) return new SolidColorBrush(colors[0]);
        var g = new LinearGradientBrush { StartPoint = new RelativePoint(0.5, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0.5, 1, RelativeUnit.Relative) };
        for (var i = 0; i < colors.Count; i++) g.GradientStops.Add(new GradientStop(colors[i], colors.Count == 1 ? 0 : (double)i / (colors.Count - 1)));
        return g;
    }

    /// the default outgoing look: blue to purple, bottom-left to top-right
    public static IBrush OutgoingGradient()
    {
        var g = new LinearGradientBrush { StartPoint = new RelativePoint(0, 1, RelativeUnit.Relative), EndPoint = new RelativePoint(1, 0, RelativeUnit.Relative) };
        g.GradientStops.Add(new GradientStop(MxBlue, 0));
        g.GradientStops.Add(new GradientStop(MxPurple, 1));
        return g;
    }
}

public sealed class ChatTheme : IEquatable<ChatTheme>
{
    public string Id { get; }
    public string Name { get; }
    public IReadOnlyList<Color> Colors { get; }
    public Color OutgoingText { get; private set; } = Avalonia.Media.Colors.White;
    public IReadOnlyList<Color>? Incoming { get; private set; }
    public Color? IncomingText { get; private set; }
    public IReadOnlyList<Color>? Background { get; private set; }
    public string? BackgroundImage { get; private set; }
    public Color? Composer { get; private set; }
    public Color? ComposerInput { get; private set; }
    public Color? ComposerTint { get; private set; }
    public Color? TitleBar { get; private set; }
    public Color? TitleBarText { get; private set; }
    public Color? TitleBarTint { get; private set; }
    public Color? ReactionPill { get; private set; }
    public Color? SecondaryText { get; private set; }
    public bool Dark { get; private set; }

    public ChatTheme(string id, string name, IReadOnlyList<Color> colors, bool dark = false)
    {
        Id = id; Name = name; Colors = colors; Dark = dark;
    }

    public Color Accent => ComposerTint ?? (Colors.Count > 0 ? Colors[0] : Palette.MxBlue);
    public bool HasBackground => BackgroundImage != null || (Background?.Count ?? 0) > 0;
    public Color IncomingSolid => Incoming is { Count: > 0 } ? Incoming[0] : (Dark ? Palette.IncomingDark : Palette.IncomingLight);
    public Color IncomingTextColor => IncomingText ?? Palette.Primary(Dark);
    /// The composer icons' colour: the theme's own tint, else the end of the bubble gradient.
    public Color IconTint => ComposerTint ?? (Colors.Count > 0 ? Colors[^1] : Palette.MxBlue);
    public Color SecondaryTextColor => SecondaryText ?? Palette.Secondary(Dark);
    /// grey text over the chat: the theme's own secondary colour over a wallpaper
    public Color MetaColor => HasBackground ? SecondaryTextColor : Palette.Secondary(Dark);

    public IBrush IncomingFill => Incoming is { Count: > 0 } inc ? Palette.Vertical(inc) : new SolidColorBrush(IncomingSolid);

    /// Bubble behind a quoted message in a reply, matching the phone app.
    public Color QuoteFill
    {
        get
        {
            var b = IncomingSolid;
            if (Incoming != null || HasBackground)
            {
                var darkBubble = Luminance(b) < 0.3;
                return darkBubble ? b.Mix(Avalonia.Media.Colors.White, 0.13) : b.Mix(Avalonia.Media.Colors.Black, 0.07);
            }
            return Dark ? Palette.White(0.11) : b.Mix(Avalonia.Media.Colors.Black, 0.06);
        }
    }

    /// Text and arrow of a quote, as on the phone.
    public Color QuoteText
    {
        get
        {
            if (Incoming != null) return IncomingTextColor.Mix(IncomingSolid, 0.42);
            if (HasBackground) return Dark ? IconTint.Mix(Avalonia.Media.Colors.White, 0.4) : IconTint;
            return Dark ? Palette.White(0.66) : Palette.White(0.42);
        }
    }

    /// Theme's input colour, unless it's the flat grey Facebook sends for some custom themes.
    Color? UsableComposerInput
    {
        get
        {
            if (ComposerInput is not { } c) return null;
            double r = c.R / 255.0, g = c.G / 255.0, b = c.B / 255.0;
            var spread = Math.Max(r, Math.Max(g, b)) - Math.Min(r, Math.Min(g, b));
            var lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            return spread < 0.06 && lum > 0.3 && lum < 0.8 ? null : c;
        }
    }

    public IBrush InputFill
    {
        get
        {
            if (UsableComposerInput is { } c) return new SolidColorBrush(c);
            if (HasBackground) return new SolidColorBrush(Dark ? Palette.Rgb(0, 0, 0, 0.38) : Palette.Rgb(1, 1, 1, 0.6));
            return new SolidColorBrush(Palette.SecondaryFill(Dark, 0.12));
        }
    }

    public Color InputText
    {
        get
        {
            if (UsableComposerInput is { } c) return ReadableText([c]);
            if (HasBackground) return Dark ? Avalonia.Media.Colors.White : Palette.White(0.08);
            return Palette.Primary(Dark);
        }
    }

    public static Color? Hex(string? s)
    {
        if (s == null) return null;
        var t = s.Trim('#');
        if (!uint.TryParse(t, System.Globalization.NumberStyles.HexNumber, null, out var v)) return null;
        if (t.Length == 8) return Color.FromArgb((byte)(v >> 24), (byte)(v >> 16), (byte)(v >> 8), (byte)v);
        if (t.Length == 6) return Color.FromRgb((byte)(v >> 16), (byte)(v >> 8), (byte)v);
        return null;
    }

    public static Color Hex(uint v) => Color.FromRgb((byte)(v >> 16), (byte)(v >> 8), (byte)v);

    public static double Luminance(Color c)
    {
        static double Lin(double v) => v <= 0.03928 ? v / 12.92 : Math.Pow((v + 0.055) / 1.055, 2.4);
        return 0.2126 * Lin(c.R / 255.0) + 0.7152 * Lin(c.G / 255.0) + 0.0722 * Lin(c.B / 255.0);
    }

    static double? AverageLuminance(IReadOnlyList<Color> colors) => colors.Count == 0 ? null : colors.Average(Luminance);

    /// White on dark bubbles, near-black on light ones.
    public static Color ReadableText(IReadOnlyList<Color> colors)
    {
        if (AverageLuminance(colors) is not { } l) return Avalonia.Media.Colors.White;
        return 1.05 / (l + 0.05) >= (l + 0.05) / 0.0546 ? Avalonia.Media.Colors.White : Palette.White(0.08);
    }

    /// The theme's text colour if it contrasts enough with the bubble (WCAG ≥ 3:1), else black/white.
    static Color Legible(Color? text, IReadOnlyList<Color> bubble)
    {
        if (text is not { } t || AverageLuminance(bubble) is not { } lb) return ReadableText(bubble);
        var lt = Luminance(t);
        var ratio = (Math.Max(lt, lb) + 0.05) / (Math.Min(lt, lb) + 0.05);
        return ratio >= 3 ? t : ReadableText(bubble);
    }

    static List<Color>? HexList(List<string>? l)
    {
        var cs = (l ?? new()).Select(Hex).Where(c => c.HasValue).Select(c => c!.Value).ToList();
        return cs.Count == 0 ? null : cs;
    }

    static readonly Color[] MessengerColors = [Hex(0x8A45FF), Hex(0x0084FF)];

    /// Messenger's current default look (blue → purple).
    public static ChatTheme Messenger(bool dark) => new("", Loc.T("Domyślny"), MessengerColors, dark);

    public static ChatTheme FromInfo(ThemeInfo info, bool dark)
    {
        var style = dark ? info.Dark ?? info.Light : info.Light ?? info.Dark;
        var cs = HexList(style?.Outgoing) ?? HexList(info.Colors) ?? MessengerColors.ToList();
        var t = new ChatTheme(info.Fbid, info.Name, cs, dark) { OutgoingText = ReadableText(cs) };
        if (style == null) return t;
        t.OutgoingText = Legible(Hex(style.OutgoingText), cs);
        t.Incoming = HexList(style.Incoming);
        t.IncomingText = t.Incoming != null ? Legible(Hex(style.IncomingText), t.Incoming) : Hex(style.IncomingText);
        t.Background = HexList(style.Background);
        t.BackgroundImage = string.IsNullOrEmpty(style.BackgroundImage) ? null : style.BackgroundImage;
        t.Composer = Hex(style.Composer);
        t.ComposerInput = Hex(style.ComposerInput);
        t.ComposerTint = Hex(style.ComposerTint);
        t.TitleBar = Hex(style.TitleBar);
        t.TitleBarText = Hex(style.TitleBarText);
        t.TitleBarTint = Hex(style.TitleBarTint);
        t.ReactionPill = Hex(style.ReactionPill);
        t.SecondaryText = Hex(style.SecondaryText);
        return t;
    }

    /// The theme to draw for a chat, given what Facebook told us.
    public static ChatTheme From(RoomSettings? s, bool dark)
    {
        if (s == null || string.IsNullOrEmpty(s.ThemeFbid)) return Messenger(dark);
        if (s.Theme != null) return FromInfo(s.Theme, dark);
        if (Hex(s.BubbleColor) is { } c) return new ChatTheme(s.ThemeFbid, Loc.T("Motyw"), [c], dark);
        return Messenger(dark);
    }

    public bool Equals(ChatTheme? o) => o != null && Id == o.Id && Dark == o.Dark && Colors.SequenceEqual(o.Colors)
        && BackgroundImage == o.BackgroundImage && Name == o.Name;
    public override bool Equals(object? obj) => Equals(obj as ChatTheme);
    public override int GetHashCode() => HashCode.Combine(Id, Dark, BackgroundImage);
}
