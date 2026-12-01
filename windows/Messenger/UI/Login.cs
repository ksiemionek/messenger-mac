using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using FluentIcons.Common;

namespace Messenger.UI;

/// Welcome screen, then Facebook's own login page in an embedded browser (WebView2 on Windows); once the
/// session cookies appear they go to the engine. Without WebView2 the cookies can be pasted by hand.
public sealed class LoginView : Grid
{
    readonly AppModel _app = AppModel.Shared;
    readonly List<IDisposable> _subs = new();

    public LoginView()
    {
        ShowWelcome();
        AttachedToVisualTree += (_, _) => _subs.Add(_app.Watch(() => { if (_web == null) ShowWelcome(); else UpdateBusy(); },
            nameof(AppModel.SessionExpired), nameof(AppModel.LoginBusy), nameof(AppModel.LoginError)));
        DetachedFromVisualTree += (_, _) => { foreach (var s in _subs) s.Dispose(); _subs.Clear(); };
    }

    void ShowWelcome()
    {
        Children.Clear();
        _web = null;
        var v = K.V(22);
        v.HorizontalAlignment = HorizontalAlignment.Center;
        v.VerticalAlignment = VerticalAlignment.Center;
        v.Margin = new Thickness(40);
        try { v.Children.Add(new Image { Source = new Bitmap(AssetLoader.Open(new Uri("avares://Messenger/Assets/icon.png"))), Width = 120, Height = 120 }.Center()); } catch { }
        v.Children.Add(K.Text("Messenger", 34, FontWeight.Bold).Center());
        if (_app.SessionExpired)
        {
            var warn = K.H(8, K.Icon(Symbol.Warning, 16, Palette.Rgb(1, 0.6, 0).Brush(), filled: true).Align(v: VerticalAlignment.Top),
                K.Text(Loc.T("Facebook zakończył sesję tej aplikacji, np. po wylogowaniu jej na innym urządzeniu. Zaloguj się ponownie – czaty zostaną na miejscu."), 13, wrap: true, lines: 0).With(t => t.MaxWidth = 400));
            v.Children.Add(new Border { Child = warn, Padding = new Thickness(12), CornerRadius = new CornerRadius(10), Background = Palette.Rgb(1, 0.6, 0, 0.12).Brush(), MaxWidth = 440 }.Center());
        }
        var info = K.Text(Loc.T("Zaloguj się kontem Facebooka. Hasło wpisujesz bezpośrednio na stronie Facebooka – aplikacja zapisuje tylko sesję, lokalnie na tym komputerze."), 13, fg: Th.SecondaryB, wrap: true, lines: 0);
        info.TextAlignment = TextAlignment.Center;
        info.MaxWidth = 420;
        v.Children.Add(info.Center());
        var button = new Border
        {
            Background = Palette.OutgoingGradient(), CornerRadius = new CornerRadius(999), Padding = new Thickness(28, 10),
            Child = K.Text(Loc.T(_app.SessionExpired ? "Zaloguj się ponownie" : "Zaloguj się przez Facebooka"), 15, FontWeight.SemiBold, Brushes.White),
            Cursor = new Cursor(StandardCursorType.Hand), HorizontalAlignment = HorizontalAlignment.Center,
        };
        button.OnHover(h => button.Opacity = h ? 0.9 : 1);
        button.OnTap(ShowWeb);
        v.Children.Add(button);
        Children.Add(v);
    }

    Control? _web;
    Border? _busy;
    Border? _errorBar;

    void ShowWeb()
    {
        Children.Clear();
        var ua = _app.Status?.UserAgent ?? "";
        _web = LoginBrowser.Create(ua, cookies => _ = _app.SubmitCookies(cookies)) ?? new CookiePasteView(cookies => _ = _app.SubmitCookies(cookies), ShowWelcome);
        var g = new Grid { RowDefinitions = new RowDefinitions("*,Auto") };
        g.Children.Add(_web);
        _busy = new Border
        {
            Background = new SolidColorBrush(Colors.Black, 0.35), IsVisible = false,
            Child = K.V(12, new Spinner(32) { Stroke = Brushes.White }.Center(), K.Text(Loc.T("Łączenie z Messengerem…"), 15, FontWeight.SemiBold, Brushes.White).Center()).Center(),
        };
        g.Children.Add(_busy);
        _errorBar = new Border { Padding = new Thickness(10), Background = Th.SidebarBg.Brush(), IsVisible = false };
        g.Children.Add(_errorBar.Row(1));
        Children.Add(g);
        UpdateBusy();
    }

    void UpdateBusy()
    {
        if (_busy == null || _errorBar == null) return;
        _busy.IsVisible = _app.LoginBusy;
        if (_app.LoginError is { } err)
        {
            var row = new DockPanel();
            var retry = Dialogs.SecondaryButton(Loc.T("Spróbuj ponownie"));
            retry.Click += async (_, _) =>
            {
                _app.LoginError = null;
                await LoginBrowser.ClearWebsiteData();
                ShowWeb();
            };
            row.Children.Add(retry.Dock(Avalonia.Controls.Dock.Right));
            row.Children.Add(K.Icon(Symbol.Warning, 16, Palette.Rgb(1, 0.6, 0).Brush(), filled: true).VCenter().Margin(0, 0, 8, 0).Dock(Avalonia.Controls.Dock.Left));
            row.Children.Add(K.Text(Loc.T(err), 13, wrap: true, lines: 0).VCenter());
            _errorBar.Child = row;
            _errorBar.IsVisible = true;
        }
        else _errorBar.IsVisible = false;
    }
}

/// Fallback login without an embedded browser: the three Facebook cookies, copied from a browser where you're logged in.
public sealed class CookiePasteView : Border
{
    public CookiePasteView(Action<Dictionary<string, string>> submit, Action back)
    {
        var boxes = new Dictionary<string, TextBox>();
        var v = K.V(12);
        v.MaxWidth = 460;
        v.HorizontalAlignment = HorizontalAlignment.Center;
        v.VerticalAlignment = VerticalAlignment.Center;
        v.Children.Add(K.Text(Loc.T("Logowanie bez przeglądarki"), 20, FontWeight.Bold));
        v.Children.Add(K.Text(Loc.T("Na tym komputerze nie ma przeglądarki WebView2, w której otwiera się strona logowania Facebooka. Zainstaluj „Microsoft Edge WebView2 Runtime” albo wklej poniżej ciasteczka c_user, xs i datr z przeglądarki, w której jesteś zalogowany na facebook.com."), 13, fg: Th.SecondaryB, wrap: true, lines: 0));
        foreach (var name in new[] { "c_user", "xs", "datr" })
        {
            var tb = new TextBox { Watermark = name };
            boxes[name] = tb;
            v.Children.Add(tb);
        }
        var go = Dialogs.PrimaryButton(Loc.T("Zaloguj się"));
        go.Click += (_, _) =>
        {
            var c = boxes.ToDictionary(kv => kv.Key, kv => (kv.Value.Text ?? "").Trim());
            if (c.Values.All(x => x.Length > 0)) submit(c);
        };
        var cancel = Dialogs.SecondaryButton(Loc.T("Wróć"));
        cancel.Click += (_, _) => back();
        var buttons = K.H(8, cancel, go);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        v.Children.Add(buttons);
        Child = v;
        Padding = new Thickness(40);
    }
}

/// The embedded browser for Facebook's login page. Windows: WebView2 hosted in the window.
public static partial class LoginBrowser
{
#if !WINDOWS
    public static Control? Create(string userAgent, Action<Dictionary<string, string>> onCookies) => null;
    public static Task ClearWebsiteData() => Task.CompletedTask;
#endif
}

/// Asks for the 6-digit PIN of Messenger's encrypted chat backup.
public sealed class PinView : Border
{
    readonly AppModel _app = AppModel.Shared;

    public PinView()
    {
        var v = K.V(18);
        v.HorizontalAlignment = HorizontalAlignment.Center;
        v.VerticalAlignment = VerticalAlignment.Center;
        v.Margin = new Thickness(40);
        var lockIcon = K.Icon(Symbol.ShieldLock, 56, Palette.OutgoingGradient());
        v.Children.Add(lockIcon.Center());
        v.Children.Add(K.Text(Loc.T("Historia zaszyfrowanych czatów"), 22, FontWeight.Bold).Center());
        var info = K.Text(Loc.T("Messenger trzyma historię zaszyfrowanych rozmów w kopii chronionej 6-cyfrowym PIN-em (tym samym, który ustawiłeś w aplikacji Messenger). Wpisz go, żeby wczytać starsze wiadomości z tych czatów. Możesz też pominąć – nowe wiadomości i tak będą działać."), 13, fg: Th.SecondaryB, wrap: true, lines: 0);
        info.TextAlignment = TextAlignment.Center;
        info.MaxWidth = 460;
        v.Children.Add(info.Center());
        var pin = new TextBox { PasswordChar = '•', Watermark = "PIN", Width = 180, FontSize = 22, FontFamily = new FontFamily("Consolas, Menlo, monospace"), HorizontalContentAlignment = HorizontalAlignment.Center, MaxLength = 6 };
        v.Children.Add(pin.Center());
        var error = K.Text("", 13, fg: Brushes.Red);
        v.Children.Add(error.Center());
        var skip = Dialogs.SecondaryButton(Loc.T("Pomiń"));
        var restore = Dialogs.PrimaryButton(Loc.T("Przywróć historię"));
        restore.IsDefault = true;
        var spinner = new Spinner(18) { IsVisible = false };
        void Submit()
        {
            var p = pin.Text ?? "";
            if (p.Length == 6 && p.All(char.IsDigit)) _ = _app.SubmitPin(p);
        }
        restore.Click += (_, _) => Submit();
        skip.Click += (_, _) => _ = _app.SubmitPin("");
        pin.TextChanged += (_, _) => restore.IsEnabled = (pin.Text ?? "").Length == 6;
        restore.IsEnabled = false;
        var buttons = K.H(12, skip, restore);
        buttons.HorizontalAlignment = HorizontalAlignment.Center;
        v.Children.Add(buttons);
        v.Children.Add(spinner.Center());
        Child = v;
        _app.Watch(() =>
        {
            error.Text = _app.LoginError ?? "";
            spinner.IsVisible = _app.LoginBusy;
            v.IsEnabled = !_app.LoginBusy;
        }, nameof(AppModel.LoginError), nameof(AppModel.LoginBusy));
    }
}
