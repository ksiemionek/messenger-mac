using System.Diagnostics;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Layout;
using Avalonia.Media;
using FluentIcons.Common;

namespace Messenger.UI;

/// Settings (Ctrl+,): three tabs like the Mac app's – general, notifications, reactions and GIFs.
public sealed class SettingsView : DockPanel
{
    static Sheet? _open;

    public static void Open()
    {
        if (_open != null) return;
        var view = new SettingsView();
        _open = Dialogs.Present(view, 500, 520);
        if (_open != null) _open.Closed += () => _open = null;
    }

    readonly Border _body = new();

    SettingsView()
    {
        var head = new DockPanel { Margin = new Thickness(18, 16, 18, 6) };
        var close = new IconButton(K.Icon(Symbol.Dismiss, 14, Th.SecondaryB), () => _open?.Close(), Loc.T("Zamknij"));
        head.Children.Add(close.Dock(Avalonia.Controls.Dock.Right));
        head.Children.Add(K.Text(Loc.T("Ustawienia"), 17, FontWeight.Bold).VCenter());
        Children.Add(head.Dock(Avalonia.Controls.Dock.Top));
        var tabs = new PillTabs([Loc.T("Ogólne"), Loc.T("Powiadomienia"), Loc.T("Reakcje i GIF-y")], 0, Show);
        tabs.Margin = new Thickness(18, 4, 18, 8);
        Children.Add(tabs.Dock(Avalonia.Controls.Dock.Top));
        Children.Add(_body);
        Show(0);
    }

    void Show(int tab)
    {
        var v = K.V(14);
        v.Margin = new Thickness(18, 4, 18, 18);
        switch (tab)
        {
            case 0: General(v); break;
            case 1: Notifications(v); break;
            default: Reactions(v); break;
        }
        _body.Child = new ScrollViewer { Content = v, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled };
    }

    // MARK: tabs

    static void General(StackPanel v)
    {
        var language = Choice([("system", "Systemowy"), ("pl", "Polski"), ("en", "English")], Prefs.Language, l =>
        {
            Prefs.Language = l;
            _ = AskToRelaunch();
        }, rawTitles: ["pl", "en"]);
        var appearance = Choice([("system", "Systemowy"), ("light", "Jasny"), ("dark", "Ciemny")], Prefs.Appearance, a =>
        {
            Prefs.Appearance = a;
            App.ApplyAppearance();
        });
        var scale = Choice([("0.9", "Mały"), ("1", "Normalny"), ("1.15", "Duży"), ("1.3", "Bardzo duży")],
            Prefs.TextScale.ToString(System.Globalization.CultureInfo.InvariantCulture),
            s => Prefs.TextScale = double.Parse(s, System.Globalization.CultureInfo.InvariantCulture));
        v.Children.Add(Group(null,
            Line("Język", language),
            Line("Sprawdzaj aktualizacje automatycznie", Switch(Prefs.AutoUpdateCheck, x => Prefs.AutoUpdateCheck = x)),
            Line("Wygląd", appearance),
            Line("Rozmiar tekstu", scale),
            Line("Zamieniaj emotikony na emoji, np. :( → 🙁", Switch(Prefs.Emoticons, x => Prefs.Emoticons = x))));
        var app = AppModel.Shared;
        var reload = Dialogs.SecondaryButton(Loc.T("Załaduj ponownie wszystkie czaty"));
        reload.HorizontalAlignment = HorizontalAlignment.Left;
        reload.Click += (_, _) => _ = app.ReloadAllChats();
        v.Children.Add(Group(null, new Border { Child = reload, Padding = new Thickness(12, 8) }));
        v.Children.Add(K.Text(Loc.T("Pobiera od nowa listę czatów i wiadomości, np. gdy czat wyświetla się pusty."), 11, fg: Th.TertiaryB).Margin(6, -4, 0, 4));
        var account = new List<Control>();
        if (app.Status?.User is { } user) account.Add(Line("Zalogowano jako", K.Text(user.Name, 13, fg: Th.SecondaryB)));
        var logout = Dialogs.SecondaryButton(Loc.T("Wyloguj…"));
        logout.Foreground = Brushes.Red;
        logout.HorizontalAlignment = HorizontalAlignment.Left;
        logout.Click += (_, _) => { _open?.Close(); _ = app.Logout(); };
        account.Add(new Border { Child = logout, Padding = new Thickness(12, 8) });
        v.Children.Add(Group("Konto", account.ToArray()));
        v.Children.Add(K.Text(Loc.F("Wersja %@", Updater.Current), 11, fg: Th.TertiaryB).Margin(6, 0, 0, 0));
    }

    static void Notifications(StackPanel v)
    {
        ToggleSwitch? sound = null, preview = null;
        var enabled = Switch(Prefs.NotifEnabled, x =>
        {
            Prefs.NotifEnabled = x;
            sound!.IsEnabled = preview!.IsEnabled = x;
        });
        sound = Switch(Prefs.NotifSound, x => Prefs.NotifSound = x);
        preview = Switch(Prefs.NotifPreview, x => Prefs.NotifPreview = x);
        sound.IsEnabled = preview.IsEnabled = Prefs.NotifEnabled;
        v.Children.Add(Group(null,
            Line("Pokazuj powiadomienia o nowych wiadomościach", enabled),
            Line("Dźwięk powiadomień", sound),
            Line("Pokazuj treść wiadomości w powiadomieniu", preview)));
        v.Children.Add(Hint("Pojedyncze czaty wyciszysz w ich ustawieniach (ikona ⓘ w nagłówku rozmowy) albo prawym przyciskiem na liście czatów."));
    }

    static void Reactions(StackPanel v)
    {
        v.Children.Add(Group("Szybkie reakcje",
            new Border { Child = Hint("Te emoji pojawiają się na górze panelu reakcji. Kliknij miejsce, a potem wybierz nowe emoji."), Padding = new Thickness(12, 10, 12, 0) },
            new Border { Child = new QuickReactionsEditor(), Padding = new Thickness(12, 8, 12, 12) }));
        var key = new TextBox { Text = Prefs.GiphyKey, Watermark = Loc.T("wklej klucz"), Width = 220 };
        key.TextChanged += (_, _) => Prefs.GiphyKey = (key.Text ?? "").Trim();
        v.Children.Add(Group("GIF-y i naklejki",
            Line("Klucz API GIPHY", key),
            new Border { Child = Hint("Z kluczem w zakładkach GIF i Naklejki pojawia się wyszukiwarka GIPHY. Darmowy klucz dostaniesz na developers.giphy.com (Create an App → API). Bez klucza widać GIF-y i naklejki z twoich czatów."), Padding = new Thickness(12, 0, 12, 12) }));
    }

    // MARK: parts

    static TextBlock Hint(string text) => K.Text(Loc.T(text), 11.5, fg: Th.SecondaryB, wrap: true, lines: 0);

    /// A titled group of rows on a soft rounded card, like a grouped macOS form.
    static Control Group(string? title, params Control[] rows)
    {
        var body = new StackPanel();
        for (var i = 0; i < rows.Length; i++)
        {
            if (i > 0) body.Children.Add(new Border { Height = 1, Background = Th.Separator.Brush(), Margin = new Thickness(12, 0) });
            body.Children.Add(rows[i]);
        }
        var card = new Border { Child = body, CornerRadius = new CornerRadius(10), Background = Palette.PrimaryFill(Th.Dark, 0.04).Brush(), BorderBrush = Th.Separator.Brush(), BorderThickness = new Thickness(1) };
        if (title == null) return card;
        return K.V(6, K.Text(Loc.T(title), 13, FontWeight.SemiBold, Th.SecondaryB).Margin(6, 0, 0, 0), card);
    }

    static Control Line(string label, Control control)
    {
        var d = new DockPanel { Margin = new Thickness(12, 7), MinHeight = 32 };
        control.VerticalAlignment = VerticalAlignment.Center;
        d.Children.Add(control.Margin(12, 0, 0, 0).Dock(Avalonia.Controls.Dock.Right));
        d.Children.Add(K.Text(Loc.T(label), 13, wrap: true, lines: 0).VCenter());
        return d;
    }

    static ToggleSwitch Switch(bool on, Action<bool> changed)
    {
        var t = new ToggleSwitch { IsChecked = on, OnContent = null, OffContent = null, MinWidth = 0 };
        t.IsCheckedChanged += (_, _) => changed(t.IsChecked == true);
        return t;
    }

    static ComboBox Choice((string value, string title)[] items, string current, Action<string> changed, string[]? rawTitles = null)
    {
        var box = new ComboBox { MinWidth = 150 };
        foreach (var (value, title) in items)
            box.Items.Add(new ComboBoxItem { Content = rawTitles?.Contains(value) == true ? title : Loc.T(title), Tag = value });
        var idx = Array.FindIndex(items, i => i.value == current || (double.TryParse(i.value, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var a)
            && double.TryParse(current, System.Globalization.NumberStyles.Float, System.Globalization.CultureInfo.InvariantCulture, out var b) && Math.Abs(a - b) < 0.001));
        box.SelectedIndex = Math.Max(0, idx);
        box.SelectionChanged += (_, _) => { if (box.SelectedItem is ComboBoxItem { Tag: string v }) changed(v); };
        return box;
    }

    /// The language applies after a restart: offer one now.
    static async Task AskToRelaunch()
    {
        if (!await Dialogs.Confirm(Loc.T("Język zmieni się po ponownym uruchomieniu aplikacji."), "", Loc.T("Uruchom ponownie"))) return;
        var exe = Environment.ProcessPath;
        if (exe == null) return;
        var pid = Environment.ProcessId;
        try
        {
            if (OperatingSystem.IsWindows())
                Process.Start(new ProcessStartInfo("powershell.exe", $"-NoProfile -WindowStyle Hidden -Command \"Wait-Process -Id {pid} -ErrorAction SilentlyContinue; Start-Process '{exe}'\"")
                    { CreateNoWindow = true, UseShellExecute = false });
            else
                Process.Start("/bin/sh", ["-c", $"while kill -0 {pid} 2>/dev/null; do sleep 0.2; done; \"$0\" &", exe]);
        }
        catch { return; }
        App.Quit();
    }
}

/// The six quick reactions: click a slot, then pick its new emoji.
public sealed class QuickReactionsEditor : DockPanel
{
    public QuickReactionsEditor() => Build();

    void Build()
    {
        Children.Clear();
        var reset = Dialogs.SecondaryButton(Loc.T("Przywróć domyślne"));
        reset.MinWidth = 0;
        reset.VerticalAlignment = VerticalAlignment.Center;
        reset.Click += (_, _) => { Prefs.QuickReactions = Prefs.DefaultQuickReactions.ToList(); Build(); };
        Children.Add(reset.Dock(Avalonia.Controls.Dock.Right));
        var row = K.H(8);
        var list = Prefs.QuickReactions;
        for (var i = 0; i < list.Count; i++)
        {
            var slot = i;
            var cell = new Border
            {
                Width = 44, Height = 44, CornerRadius = new CornerRadius(10), Background = Palette.SecondaryFill(Th.Dark, 0.12).Brush(),
                Child = new TextBlock { Text = list[i], FontSize = 26, FontFamily = Th.EmojiFont, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center },
                Cursor = new Avalonia.Input.Cursor(Avalonia.Input.StandardCursorType.Hand),
            };
            cell.OnHover(h => cell.Background = Palette.SecondaryFill(Th.Dark, h ? 0.22 : 0.12).Brush());
            cell.OnTap(() => FloatingPanel.Show(cell, new EmojiPicker(EmojiPicker.Mode.Insert, null, picked =>
            {
                var l = Prefs.QuickReactions;
                if (slot < l.Count) l[slot] = picked;
                Prefs.QuickReactions = l;
                FloatingPanel.CloseAll();
                Build();
            }), PlacementMode.Bottom));
            row.Children.Add(cell);
        }
        Children.Add(row);
    }
}
