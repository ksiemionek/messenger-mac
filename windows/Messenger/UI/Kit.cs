using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Shapes;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using FluentIcons.Avalonia;
using FluentIcons.Common;
using Messenger.Core;

namespace Messenger.UI;

/// The app's light/dark state and shared colours.
public static class Th
{
    public static bool Dark { get; set; }
    public static Color Primary => Palette.Primary(Dark);
    public static Color Secondary => Palette.Secondary(Dark);
    public static Color Tertiary => Palette.Tertiary(Dark);
    public static IBrush PrimaryB => Primary.Brush();
    public static IBrush SecondaryB => Secondary.Brush();
    public static IBrush TertiaryB => Tertiary.Brush();
    /// window / chat background: white in light mode, near-black in dark, like Messenger
    public static Color ChatBg => Dark ? Palette.Rgb(0.11, 0.11, 0.118) : Colors.White;
    public static Color SidebarBg => Dark ? Palette.Rgb(0.137, 0.137, 0.145) : Palette.Rgb(0.965, 0.965, 0.97);
    public static Color Separator => Dark ? Palette.White(1, 0.1) : Palette.White(0, 0.1);
    public static Color Accent => Palette.MxBlue;
    public static Color Hover => Palette.PrimaryFill(Dark, 0.05);
    public static Color Selected => Palette.PrimaryFill(Dark, 0.09);
    public static Color Card => Dark ? Palette.Rgb(0.17, 0.17, 0.18) : Colors.White;
    public static Color MenuBg => Dark ? Palette.Rgb(0.19, 0.19, 0.2) : Colors.White;

    /// SF, the font of the Mac app. Avalonia's default on macOS is Helvetica, whose metrics give a 1.0 em
    /// line box – text then sits visibly above the middle of every pill, bubble and row.
    public const string MacFont = ".AppleSystemUIFont";
    public static readonly FontFamily Font = OperatingSystem.IsWindows()
        ? new FontFamily("Segoe UI Variable Text, Segoe UI, Segoe UI Emoji, Segoe UI Symbol")
        : new FontFamily(MacFont);
    public static readonly FontFamily EmojiFont = OperatingSystem.IsWindows()
        ? new FontFamily("Segoe UI Emoji, Segoe UI")
        : new FontFamily("Apple Color Emoji");
    /// text size scale chosen in settings
    public static double TextScale => Prefs.TextScale;
}

public static class K
{
    public static TextBlock Text(string text, double size = 13, FontWeight weight = FontWeight.Normal, IBrush? fg = null, bool wrap = false, int lines = 1)
    {
        var t = new TextBlock
        {
            Text = text, FontSize = size, FontWeight = weight, Foreground = fg ?? Th.PrimaryB,
            TextWrapping = wrap ? TextWrapping.Wrap : TextWrapping.NoWrap,
            TextTrimming = wrap && lines == 0 ? TextTrimming.None : TextTrimming.CharacterEllipsis,
        };
        if (wrap && lines > 0) t.MaxLines = lines;
        return t;
    }

    /// One of the app's own Mac-style icons (see Icons.cs), Fluent for a symbol it doesn't draw.
    public static Control Icon(Symbol s, double size = 16, IBrush? fg = null, bool filled = false) => UI.Icon.Create(s, size, fg ?? Th.PrimaryB, filled);

    public static T With<T>(this T c, Action<T> a) where T : Control { a(c); return c; }
    public static T Margin<T>(this T c, double l, double t, double r, double b) where T : Control { c.Margin = new Thickness(l, t, r, b); return c; }
    public static T Margin<T>(this T c, double h, double v) where T : Control { c.Margin = new Thickness(h, v); return c; }
    public static T Align<T>(this T c, HorizontalAlignment h = HorizontalAlignment.Stretch, VerticalAlignment v = VerticalAlignment.Stretch) where T : Control
    { c.HorizontalAlignment = h; c.VerticalAlignment = v; return c; }
    public static T Center<T>(this T c) where T : Control { c.HorizontalAlignment = HorizontalAlignment.Center; c.VerticalAlignment = VerticalAlignment.Center; return c; }
    public static T VCenter<T>(this T c) where T : Control { c.VerticalAlignment = VerticalAlignment.Center; return c; }
    public static T Col<T>(this T c, int col) where T : Control { Grid.SetColumn(c, col); return c; }
    public static T Row<T>(this T c, int row) where T : Control { Grid.SetRow(c, row); return c; }
    public static T Dock<T>(this T c, Avalonia.Controls.Dock d) where T : Control { DockPanel.SetDock(c, d); return c; }
    public static T Size<T>(this T c, double w, double h) where T : Control { c.Width = w; c.Height = h; return c; }
    public static T Tip<T>(this T c, string tip) where T : Control { ToolTip.SetTip(c, tip); return c; }

    public static StackPanel H(double spacing, params Control[] children)
    {
        var p = new StackPanel { Orientation = Orientation.Horizontal, Spacing = spacing };
        foreach (var c in children) p.Children.Add(c);
        return p;
    }

    public static StackPanel V(double spacing, params Control[] children)
    {
        var p = new StackPanel { Orientation = Orientation.Vertical, Spacing = spacing };
        foreach (var c in children) p.Children.Add(c);
        return p;
    }

    public static Grid Stack(params Control[] children)
    {
        var g = new Grid();
        foreach (var c in children) g.Children.Add(c);
        return g;
    }

    public static Border Box(Control? child = null, IBrush? bg = null, double radius = 0, Thickness? pad = null) => new()
    {
        Child = child, Background = bg, CornerRadius = new CornerRadius(radius), Padding = pad ?? default,
    };

    public static Border Capsule(Control? child, IBrush? bg, double h = 6, double v = 3) => new()
    {
        Child = child, Background = bg, CornerRadius = new CornerRadius(999), Padding = new Thickness(h, v),
    };

    /// Runs `a` on the UI thread after `ms` milliseconds; dispose the result to cancel.
    public static IDisposable After(int ms, Action a)
    {
        var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(ms) };
        t.Tick += (_, _) => { t.Stop(); a(); };
        t.Start();
        return new Stop(t.Stop);
    }

    sealed class Stop(Action a) : IDisposable { public void Dispose() => a(); }

    public static void OpenUrl(string url)
    {
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
    }

    public static string Initials(string name)
    {
        var parts = name.Split(' ', StringSplitOptions.RemoveEmptyEntries).Take(2);
        var s = string.Concat(parts.Select(p => char.ToUpperInvariant(p[0])));
        return s.Length == 0 ? "?" : s;
    }
}

/// Circle photo of a person or chat, with coloured initials while there is none.
public sealed class Avatar : Border
{
    static readonly Color[] Colours =
    [
        Palette.Rgb(0, 0.48, 1), Palette.Rgb(0.69, 0.32, 0.87), Palette.Rgb(1, 0.18, 0.33), Palette.Rgb(1, 0.58, 0),
        Palette.Rgb(0.19, 0.69, 0.78), Palette.Rgb(0.35, 0.34, 0.84), Palette.Rgb(0.2, 0.78, 0.35), Palette.Rgb(1, 0.23, 0.19),
    ];

    readonly double _size;
    string? _path;
    string _name = "";
    readonly Image _image = new() { Stretch = Stretch.UniformToFill };
    readonly TextBlock _initials;
    readonly Border _backdrop = new();

    public Avatar(string? path, string name, double size = 40)
    {
        _size = size;
        Width = Height = size;
        CornerRadius = new CornerRadius(size / 2);
        ClipToBounds = true;
        _initials = new TextBlock { FontSize = size * 0.38, FontWeight = FontWeight.SemiBold, Foreground = Brushes.White, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        Child = K.Stack(_backdrop, _initials, _image);
        Set(path, name);
    }

    public void Set(string? path, string name)
    {
        if (_path == path && _name == name && (_image.Source != null || string.IsNullOrEmpty(path))) return;
        _path = path; _name = name;
        var h = 0;
        foreach (var r in name.EnumerateRunes()) h = (h * 31 + r.Value) & 0xffff;
        var c = Colours[h % Colours.Length];
        _backdrop.Background = new LinearGradientBrush
        {
            StartPoint = new RelativePoint(0.5, 0, RelativeUnit.Relative), EndPoint = new RelativePoint(0.5, 1, RelativeUnit.Relative),
            GradientStops = { new GradientStop(c.Mix(Colors.White, 0.12), 0), new GradientStop(c, 1) },
        };
        _initials.Text = K.Initials(name);
        _image.Source = null;
        ShowImage(false);
        if (string.IsNullOrEmpty(path) || Engine.Shared.MediaUrl(path) is not { } url) return;
        if (ImageCache.Shared.Cached(url, _size) is { } img) { _image.Source = img; ShowImage(true); return; }
        var want = path;
        _ = ImageCache.Shared.Load(url, _size).ContinueWith(t => Ui.Post(() =>
        {
            if (_path != want || t.Result == null) return;
            _image.Source = t.Result;
            ShowImage(true);
        }));
    }

    /// the coloured circle only while there's no photo: with both, it shows as a ring at the photo's edge
    void ShowImage(bool on)
    {
        _image.IsVisible = on;
        _backdrop.IsVisible = _initials.IsVisible = !on;
    }
}

/// An image from the engine, filling its frame; a faint grey box until it loads.
public sealed class RemoteImage : Border
{
    readonly Image _image = new();
    string? _path;
    readonly double? _maxPoint;
    public event Action<Bitmap>? Loaded;

    public RemoteImage(string? path, double? maxPoint = null, Stretch stretch = Stretch.UniformToFill)
    {
        _maxPoint = maxPoint;
        _image.Stretch = stretch;
        ClipToBounds = true;
        Background = Palette.SecondaryFill(Th.Dark, 0.12).Brush();
        Child = _image;
        SetPath(path);
    }

    public void SetPath(string? path)
    {
        if (_path == path) return;
        _path = path;
        _image.Source = null;
        if (Engine.Shared.MediaUrl(path) is not { } url) return;
        if (ImageCache.Shared.Cached(url, _maxPoint) is { } img) { Show(img); return; }
        _ = ImageCache.Shared.Load(url, _maxPoint).ContinueWith(t => Ui.Post(() =>
        {
            if (_path == path && t.Result != null) Show(t.Result);
        }));
    }

    void Show(Bitmap b)
    {
        _image.Source = b;
        Background = null;
        Loaded?.Invoke(b);
    }
}

/// Three pulsing dots shown while someone is typing.
public sealed class TypingDots : StackPanel
{
    readonly Ellipse[] _dots;
    readonly DispatcherTimer _timer;
    readonly DateTime _start = DateTime.Now;

    public TypingDots(IBrush? fill = null)
    {
        Orientation = Orientation.Horizontal;
        Spacing = 4;
        _dots = Enumerable.Range(0, 3).Select(_ => new Ellipse { Width = 7, Height = 7, Fill = fill ?? Th.SecondaryB }).ToArray();
        foreach (var d in _dots) Children.Add(d);
        _timer = new DispatcherTimer(TimeSpan.FromMilliseconds(33), DispatcherPriority.Render, (_, _) => Tick());
        AttachedToVisualTree += (_, _) => _timer.Start();
        DetachedFromVisualTree += (_, _) => _timer.Stop();
    }

    void Tick()
    {
        var t = (DateTime.Now - _start).TotalSeconds;
        for (var i = 0; i < 3; i++) _dots[i].Opacity = 0.35 + 0.65 * Math.Max(0, Math.Sin(t * 6 - i * 0.8));
    }
}

public static class TimeFormat
{
    static string Time(DateTime d) => d.ToString("t");

    public static string Short(DateTime date)
    {
        var now = DateTime.Now;
        if (date.Date == now.Date) return Time(date);
        if ((now - date).TotalDays < 7) return date.ToString("ddd");
        if (date.Year == now.Year) return date.ToString("d MMM");
        return date.ToString("d MMM yyyy");
    }

    public static string Separator(DateTime date)
    {
        var now = DateTime.Now;
        var time = Time(date);
        if (date.Date == now.Date) return time;
        if (date.Date == now.Date.AddDays(-1)) return Loc.F("Wczoraj, %@", time);
        if ((now - date).TotalDays < 7) return date.ToString("dddd") + ", " + time;
        return date.ToString("d MMMM yyyy") + ", " + time;
    }
}

/// A rounded box with a soft drop shadow, painted as a few faint stacked layers. Avalonia's BoxShadow (on a
/// Border or in DrawRectangle) left whatever came after it undrawn (reaction pills, the jump button, sheets).
public class ShadowBorder : Decorator
{
    IBrush? _background;
    CornerRadius _radius;
    double _blur, _offsetY;
    Color _color;

    public IBrush? Background { get => _background; set { _background = value; InvalidateVisual(); } }
    public CornerRadius CornerRadius { get => _radius; set { _radius = value; InvalidateVisual(); } }

    /// offset down, blur radius and colour, like CSS's "0 y blur 0 color"
    public void SetShadow(double offsetY, double blur, Color color)
    {
        _offsetY = offsetY; _blur = blur; _color = color;
        InvalidateVisual();
    }

    public void ClearShadow() => SetShadow(0, 0, default);

    public override void Render(DrawingContext ctx)
    {
        var bounds = new Rect(Bounds.Size);
        if (_blur > 0 && _color.A > 0)
        {
            // n rings from the outer edge of the blur inwards; together they add up to about the shadow's opacity
            var n = Math.Clamp((int)Math.Ceiling(_blur / 1.2), 2, 20);
            var a = _color.A / 255.0;
            for (var i = 0; i < n; i++)
            {
                var spread = _blur / 2 * (1 - (double)i / n);
                var r = bounds.Translate(new Vector(0, _offsetY)).Inflate(spread);
                var rr = new RoundedRect(r, _radius.TopLeft + spread, _radius.TopRight + spread, _radius.BottomRight + spread, _radius.BottomLeft + spread);
                ctx.DrawRectangle(new SolidColorBrush(Color.FromArgb((byte)Math.Max(1, Math.Round(255 * a * 1.1 / n)), _color.R, _color.G, _color.B)), null, rr);
            }
        }
        if (_background != null) ctx.DrawRectangle(_background, null, new RoundedRect(bounds, _radius));
    }
}
