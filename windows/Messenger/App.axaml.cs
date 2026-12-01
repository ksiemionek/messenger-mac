using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Data;
using Avalonia.Data.Converters;
using Avalonia.Markup.Xaml;
using Avalonia.Media;
using Avalonia.Styling;

namespace Messenger;

public partial class App : Application
{
    public override void Initialize()
    {
        AvaloniaXamlLoader.Load(this);
        CenterTextOptically();
        if (OperatingSystem.IsMacOS())
        {
            // Skia draws SF at its Display optical size, which is tighter than the Text cut the Mac app gets
            // below 20 pt: open the small sizes up by about the difference.
            var tracking = new FuncValueConverter<double, double>(s => s >= 20 ? 0 : s * 0.022 * Math.Min(1, (20 - s) / 6));
            foreach (var (type, spacing) in new (Type, AvaloniaProperty)[] {
                (typeof(TextBlock), TextBlock.LetterSpacingProperty),
                (typeof(Avalonia.Controls.Presenters.TextPresenter), Avalonia.Controls.Presenters.TextPresenter.LetterSpacingProperty) })
                Styles.Add(new Style(x => x.Is(type)) { Setters = { new Setter(spacing, new Binding("FontSize") { RelativeSource = new RelativeSource(RelativeSourceMode.Self), Converter = tracking }) } });
        }
    }

    /// Text is centred by its line box, and the box comes from the font's ascent and descent. Fonts with a
    /// tight box (a short ascent, like Helvetica's or a font's typo metrics) put the capitals above the middle
    /// of whatever holds them. For those, every line gets a taller box: Avalonia adds the extra height above
    /// the text, so a box of 2×descent + cap height puts the capitals in the middle.
    void CenterTextOptically()
    {
        double ascent, descent;
        try
        {
            var m = new Typeface(UI.Th.Font).GlyphTypeface.Metrics;
            ascent = -m.Ascent / (double)m.DesignEmHeight;
            descent = m.Descent / (double)m.DesignEmHeight;
        }
        catch { return; }
        const double cap = 0.7;
        if (ascent - descent >= cap - 0.04) return;
        var factor = 2 * descent + cap;
        var height = new FuncValueConverter<double, double>(s => Math.Round(s * factor, 1));
        foreach (var (type, property) in new (Type, AvaloniaProperty)[] { (typeof(TextBlock), TextBlock.LineHeightProperty), (typeof(TextBox), TextBox.LineHeightProperty) })
            Styles.Add(new Style(x => x.Is(type)) { Setters = { new Setter(property, new Binding("FontSize") { RelativeSource = new RelativeSource(RelativeSourceMode.Self), Converter = height }) } });
    }

    public static void ApplyAppearance()
    {
        if (Current is not { } app) return;
        app.RequestedThemeVariant = Prefs.Appearance switch
        {
            "light" => ThemeVariant.Light,
            "dark" => ThemeVariant.Dark,
            _ => ThemeVariant.Default,
        };
    }

    public static void Quit()
    {
        if (Current?.ApplicationLifetime is IClassicDesktopStyleApplicationLifetime d) d.Shutdown();
    }

    public override void OnFrameworkInitializationCompleted()
    {
        Loc.Init();
        ApplyAppearance();
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime d)
        {
            d.ShutdownMode = ShutdownMode.OnExplicitShutdown;
            var w = new MainWindow();
            d.MainWindow = w;
            w.Show();
            d.Exit += (_, _) => Engine.Shared.Stop();
        }
        base.OnFrameworkInitializationCompleted();
    }
}
