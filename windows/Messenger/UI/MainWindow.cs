using Avalonia.VisualTree;
using System.IO.Pipes;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using FluentIcons.Common;

namespace Messenger;

/// One copy of the app at a time; a second launch tells the first to show its window.
public static class SingleInstance
{
    static Mutex? _mutex;
    const string Name = "local.messenger.windows";
    public static event Action? Activated;

    public static bool Claim()
    {
        if (!OperatingSystem.IsWindows()) return true;
        _mutex = new Mutex(true, Name, out var created);
        if (!created)
        {
            try
            {
                using var c = new NamedPipeClientStream(".", Name, PipeDirection.Out);
                c.Connect(1000);
                c.WriteByte(1);
            }
            catch { }
            return false;
        }
        new Thread(() =>
        {
            while (true)
            {
                try
                {
                    using var s = new NamedPipeServerStream(Name, PipeDirection.In);
                    s.WaitForConnection();
                    s.ReadByte();
                    Ui.Post(() => Activated?.Invoke());
                }
                catch { Thread.Sleep(500); }
            }
        }) { IsBackground = true }.Start();
        return true;
    }
}

public sealed class MainWindow : Window
{
    readonly AppModel _app = AppModel.Shared;
    readonly Grid _root = new();
    readonly Grid _content = new();
    readonly Grid _overlay = new();
    Sidebar? _sidebar;
    Border _detail = new();
    Border _divider = new();
    ConversationView? _conversation;
    double _sidebarWidth = Math.Clamp(Prefs.SidebarWidth, Sidebar.CompactWidth, Sidebar.MaxWidth_);
    Grid? _main;
    TrayIcon? _tray;
    bool _quitting;

    public static MainWindow? Current { get; private set; }

    public MainWindow()
    {
        Current = this;
        Title = "Messenger";
        Width = 1150; Height = 780;
        MinWidth = 760; MinHeight = 500;
        WindowStartupLocation = WindowStartupLocation.CenterScreen;
        try { Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://Messenger/Assets/icon.png"))); } catch { }
        FontFamily = Th.Font;
        _root.Children.Add(_content);
        _root.Children.Add(_overlay);
        Content = _root;
        Dialogs.Host = _overlay;
        Dialogs.Top = this;
        ImageCache.Scale = 1.5;

        _app.IsRoomVisible = id => IsActive && IsVisible && WindowState != WindowState.Minimized && _app.SelectedRoomId == id;
        _app.IsWindowActive = () => IsActive;
        _app.Watch(Rebuild, nameof(AppModel.Phase));
        _app.Watch(UpdateDetail, nameof(AppModel.SelectedRoomId));
        _app.Watch(ShowSheets, nameof(AppModel.Forwarding), nameof(AppModel.ComposingNew), nameof(AppModel.ViewerImage));
        _app.Notify += Notifications.Post;
        _app.ClearWebsiteData = LoginBrowser.ClearWebsiteData;
        _app.BadgeChanged += n => Notifications.SetBadge(this, n);
        SingleInstance.Activated += ShowFromTray;
        ActualThemeVariantChanged += (_, _) => { Th.Dark = ActualThemeVariant == Avalonia.Styling.ThemeVariant.Dark; Rebuild(); };
        Th.Dark = ActualThemeVariant == Avalonia.Styling.ThemeVariant.Dark;
        Activated += (_, _) =>
        {
            // opening the app on the chat that's shown reads it, like Messenger
            if (_app.SelectedRoom is { IsUnread: true } r) _app.MarkRead(r.RoomId);
        };
        KeyDown += OnKey;
        SetupTray();
        Rebuild();
        Opened += (_, _) =>
        {
            ImageCache.Scale = RenderScaling;
            _app.StartIfNeeded();
            Updater.Shared.StartAutomaticChecks();
            DevHook.Start(this);
        };
    }

    // MARK: window lifecycle

    protected override void OnClosing(WindowClosingEventArgs e)
    {
        // closing the window keeps the app running in the tray for notifications, like on the Mac
        if (!_quitting && _tray != null)
        {
            e.Cancel = true;
            Hide();
            _app.TrimMemory();
        }
        base.OnClosing(e);
    }

    void SetupTray()
    {
        if (Application.Current == null) return;
        try
        {
            var menu = new NativeMenu();
            var open = new NativeMenuItem(Loc.T("Otwórz Messengera"));
            open.Click += (_, _) => ShowFromTray();
            var quit = new NativeMenuItem(Loc.T("Zakończ"));
            quit.Click += (_, _) => Quit();
            menu.Items.Add(open);
            menu.Items.Add(new NativeMenuItemSeparator());
            menu.Items.Add(quit);
            _tray = new TrayIcon
            {
                Icon = new WindowIcon(AssetLoader.Open(new Uri("avares://Messenger/Assets/icon.png"))),
                ToolTipText = "Messenger", Menu = menu, IsVisible = OperatingSystem.IsWindows(),
            };
            _tray.Clicked += (_, _) => ShowFromTray();
            TrayIcon.SetIcons(Application.Current, [_tray]);
            if (!OperatingSystem.IsWindows()) _tray = null;
        }
        catch { _tray = null; }
    }

    public void ShowFromTray()
    {
        Show();
        if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
        Activate();
    }

    public void Quit()
    {
        _quitting = true;
        Engine.Shared.Stop();
        if (Application.Current?.ApplicationLifetime is Avalonia.Controls.ApplicationLifetimes.IClassicDesktopStyleApplicationLifetime d) d.Shutdown();
    }

    // MARK: content

    /// Builds the window's content for the current phase (and again when light/dark changes).
    public void Rebuild()
    {
        Background = Th.ChatBg.Brush();
        _content.Children.Clear();
        _main = null; _sidebar = null; _conversation = null;
        switch (_app.Phase)
        {
            case Phase.Starting:
            {
                var p = K.V(12, new UI.Spinner(28).Center(), K.Text(Loc.T("Uruchamianie…"), 13, fg: Th.SecondaryB).Center());
                _content.Children.Add(p.Center());
                break;
            }
            case Phase.NeedsLogin: _content.Children.Add(new LoginView()); break;
            case Phase.Pin: _content.Children.Add(new PinView()); break;
            case Phase.Failed:
            {
                var retry = Dialogs.SecondaryButton(Loc.T("Spróbuj ponownie"));
                retry.Click += (_, _) => _ = _app.Boot();
                var p = K.V(12, K.Icon(Symbol.Warning, 40).Center(), K.Text(_app.FailMessage, 13, wrap: true, lines: 0).Center(), retry.Center());
                p.MaxWidth = 500;
                _content.Children.Add(p.Center());
                break;
            }
            case Phase.Ready: BuildMain(); break;
        }
        ShowSheets();
    }

    void BuildMain()
    {
        // a rebuild (theme change) starts from fresh pieces: the old grid still holds the previous ones
        _detail = new Border();
        _divider = new Border();
        _conversation = null;
        _main = new Grid { ColumnDefinitions = [new ColumnDefinition(_sidebarWidth, GridUnitType.Pixel), new ColumnDefinition(GridLength.Auto), new ColumnDefinition(GridLength.Star)] };
        _sidebar = new Sidebar { Compact = _sidebarWidth < Sidebar.FullWidth - 40 };
        _main.Children.Add(_sidebar);
        // the divider: a hairline with a wider invisible grip
        _divider.Width = 1;
        _divider.Background = Th.Separator.Brush();
        var grip = new Border { Width = 9, Margin = new Thickness(-4, 0), Background = Brushes.Transparent, Cursor = new Cursor(StandardCursorType.SizeWestEast), Child = _divider, ZIndex = 5 };
        _divider.HorizontalAlignment = HorizontalAlignment.Center;
        SetupDividerDrag(grip);
        _main.Children.Add(grip.Col(1));
        _main.Children.Add(_detail.Col(2));
        _content.Children.Add(_main);
        UpdateDetail();
    }

    void SetupDividerDrag(Border grip)
    {
        double? startX = null;
        double startW = 0;
        grip.PointerPressed += (_, e) =>
        {
            if (!e.GetCurrentPoint(grip).Properties.IsLeftButtonPressed) return;
            startX = e.GetPosition(this).X; startW = _sidebarWidth;
            e.Pointer.Capture(grip);
            e.Handled = true;
        };
        grip.PointerMoved += (_, e) =>
        {
            if (startX is not { } sx) return;
            var maxW = Math.Min(Sidebar.MaxWidth_, Bounds.Width - ConversationView.MinChatWidth);
            SetSidebarWidth(Math.Clamp(startW + e.GetPosition(this).X - sx, Sidebar.CompactWidth, Math.Max(Sidebar.CompactWidth, maxW)));
        };
        grip.PointerReleased += (_, e) =>
        {
            if (startX == null) return;
            startX = null;
            e.Pointer.Capture(null);
            // only the avatar column or a full list: widths in between glide to the nearer one
            var target = _sidebarWidth < (Sidebar.CompactWidth + Sidebar.FullWidth) / 2 ? Sidebar.CompactWidth : Math.Max(_sidebarWidth, Sidebar.FullWidth);
            var from = _sidebarWidth;
            Anim.Run(220, t => SetSidebarWidth(from + (target - from) * Anim.EaseOut(t)), () => Prefs.SidebarWidth = target);
        };
    }

    void SetSidebarWidth(double w)
    {
        _sidebarWidth = w;
        if (_main == null || _sidebar == null) return;
        _main.ColumnDefinitions[0].Width = new GridLength(w);
        _sidebar.Compact = w < Sidebar.FullWidth - 40;
    }

    void UpdateDetail()
    {
        if (_main == null) return;
        if (_app.SelectedRoom is { } room)
        {
            if (_conversation?.RoomId == room.RoomId) return;
            _conversation = new ConversationView(room, _app.Conversation(room.RoomId));
            _detail.Child = _conversation;
        }
        else
        {
            _conversation = null;
            var p = K.V(10, K.Icon(Symbol.ChatMultiple, 44, Th.TertiaryB).Center(), K.Text(Loc.T("Wybierz czat"), 13, fg: Th.SecondaryB).Center());
            _detail.Child = p.Center();
        }
    }

    // MARK: sheets

    Sheet? _forwardSheet, _newChatSheet;
    ImageViewer? _viewer;

    void ShowSheets()
    {
        if (_app.Phase != Phase.Ready) return;
        if (_app.Forwarding is { } msg && _forwardSheet is not { IsOpen: true })
        {
            _forwardSheet = Dialogs.Present(new ForwardSheet(msg), 420, 520);
            if (_forwardSheet != null) _forwardSheet.Closed += () => { if (_app.Forwarding == msg) _app.Forwarding = null; };
        }
        else if (_app.Forwarding == null && _forwardSheet is { IsOpen: true }) _forwardSheet.Close();

        if (_app.ComposingNew && _newChatSheet is not { IsOpen: true })
        {
            _newChatSheet = Dialogs.Present(new NewChatSheet(), 420, 560);
            if (_newChatSheet != null) _newChatSheet.Closed += () => { _app.ComposingNew = false; _app.ComposePreset = new(); };
        }
        else if (!_app.ComposingNew && _newChatSheet is { IsOpen: true }) _newChatSheet.Close();

        if (_app.ViewerImage is { } path && _viewer == null)
        {
            _viewer = new ImageViewer(path, () => _app.ViewerImage = null);
            _overlay.Children.Add(_viewer);
            _viewer.Focus();
        }
        else if (_app.ViewerImage == null && _viewer != null)
        {
            var v = _viewer;
            _viewer = null;
            v.FadeOut(() => _overlay.Children.Remove(v));
        }
    }

    // MARK: keyboard

    void OnKey(object? sender, KeyEventArgs e)
    {
        if (_app.Phase != Phase.Ready) return;
        var ctrl = e.KeyModifiers.HasFlag(KeyModifiers.Control) || e.KeyModifiers.HasFlag(KeyModifiers.Meta);
        var shift = e.KeyModifiers.HasFlag(KeyModifiers.Shift);
        var alt = e.KeyModifiers.HasFlag(KeyModifiers.Alt);
        if (!ctrl) return;
        switch (e.Key)
        {
            case Key.N when !shift: _app.ComposingNew = true; break;
            case Key.F when !shift && _conversation == null || (e.Key == Key.F && shift): _sidebar?.FocusSearch(); break;
            case Key.F: _conversation?.OpenSearch(); break;
            case Key.A when shift: _app.ShowArchived = !_app.ShowArchived; break;
            case Key.R when shift: _app.ShowRequests = !_app.ShowRequests; break;
            case Key.U when shift: if (_app.SelectedRoomId is { } id) _app.MarkUnread(id); break;
            case Key.Down when alt: Move(1); break;
            case Key.Up when alt: Move(-1); break;
            case Key.OemComma: SettingsView.Open(); break;
            default: return;
        }
        e.Handled = true;
    }

    void Move(int d)
    {
        var list = _app.FilteredRooms;
        if (list.Count == 0) return;
        var i = list.FindIndex(r => r.RoomId == _app.SelectedRoomId);
        _app.SelectedRoomId = list[Math.Clamp(i + d, 0, list.Count - 1)].RoomId;
    }

    /// Renders the window into a PNG (the dev hook's screenshots).
    public void Snapshot(string path)
    {
        var px = new PixelSize((int)(Bounds.Width * RenderScaling), (int)(Bounds.Height * RenderScaling));
        using var bmp = new RenderTargetBitmap(px, new Vector(96 * RenderScaling, 96 * RenderScaling));
        bmp.Render(this);
        bmp.Save(path);
    }
}

/// Lets a script drive the app while it's developed: MX_DEV_CMD names a file that gets one command at a time
/// (shot <png>, size <w> <h>, room <id>, appearance <light|dark|system>); the app writes "<file>.done" after each.
public static class DevHook
{
    public static void Start(MainWindow w)
    {
        var path = Environment.GetEnvironmentVariable("MX_DEV_CMD");
        if (string.IsNullOrEmpty(path)) return;
        var t = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
        t.Tick += (_, _) =>
        {
            if (!File.Exists(path)) return;
            string cmd;
            try { cmd = File.ReadAllText(path).Trim(); File.Delete(path); } catch { return; }
            var result = "ok";
            try { result = Run(w, cmd) ?? "ok"; } catch (Exception e) { result = "error: " + e.Message; }
            File.WriteAllText(path + ".done", result);
        };
        t.Start();
    }

    static string? Run(MainWindow w, string cmd)
    {
        var parts = cmd.Split(' ', 2);
        var arg = parts.Length > 1 ? parts[1] : "";
        var app = AppModel.Shared;
        switch (parts[0])
        {
            case "shot": w.Snapshot(arg); break;
            case "size": { var s = arg.Split(' '); w.Width = double.Parse(s[0]); w.Height = double.Parse(s[1]); break; }
            case "room": app.SelectedRoomId = arg.Length == 0 ? null : arg; break;
            case "appearance": Prefs.Appearance = arg; App.ApplyAppearance(); break;
            case "search": app.Search = arg; break;
            case "viewer": app.ViewerImage = arg.Length == 0 ? null : arg; break;
            case "compose": app.ComposingNew = arg != "0"; break;
            case "info": ConversationView.Current?.ToggleInfo(); break;
            case "draft": if (ConversationView.Current is { } c) c.SetDraft(arg); break;
            case "tree": return DumpTree(w);
            case "scroll": return ConversationView.Current?.ScrollInfo();
            case "settings": SettingsView.Open(); break;
            case "iconbounds":
                return string.Join("\n", Enum.GetValues<Symbol>().Distinct().Select(x => (x, g: UI.Icon.Geo(x))).Where(t => t.g != null)
                    .Select(t => FormattableString.Invariant($"{t.x} {t.g!.Bounds.Width:0.00} {t.g.Bounds.Height:0.00}")));
            case "icons":
            {
                // a contact sheet of the drawn icons, to compare with the Mac's symbols
                var syms = Enum.GetValues<Symbol>().Where(x => UI.Icon.Geo(x) != null).ToList();
                var grid = new Avalonia.Controls.Primitives.UniformGrid { Columns = 8, Background = Brushes.White };
                foreach (var x in syms)
                    grid.Children.Add(new StackPanel { Width = 70, Height = 70, Children = { UI.K.Icon(x, 30, Brushes.Black).With(i => { i.Margin = new Thickness(0, 10, 0, 4); i.HorizontalAlignment = HorizontalAlignment.Center; }), new TextBlock { Text = x.ToString(), FontSize = 8, Foreground = Brushes.Black, HorizontalAlignment = HorizontalAlignment.Center } } });
                var size = new Size(560, 70 * Math.Ceiling(syms.Count / 8.0));
                grid.Measure(size); grid.Arrange(new Rect(size));
                using var bmp = new RenderTargetBitmap(new PixelSize((int)size.Width * 2, (int)size.Height * 2), new Vector(192, 192));
                bmp.Render(grid);
                bmp.Save(arg);
                return "ok " + syms.Count;
            }
            case "font":
            {
                var gt = new Typeface(arg.Length > 0 ? new FontFamily(arg) : UI.Th.Font).GlyphTypeface;
                var m = gt.Metrics;
                return $"{gt.FamilyName} em={m.DesignEmHeight} asc={m.Ascent} desc={m.Descent} gap={m.LineGap}";
            }
            case "pending": ConversationView.Current?.AddPending(arg); break;
            case "time": ConversationView.Current?.ToggleTime(arg); break;
            case "video":
            {
                // video hover 1|0, video toggle, video seek 0.5
                var v = w.GetVisualDescendants().OfType<VideoView>().LastOrDefault();
                var a = arg.Split(' ');
                if (v == null) return "no video";
                if (a[0] == "hover") v.DevHover(a.Length > 1 && a[1] == "1");
                else if (a[0] == "toggle") v.DevToggle();
                else if (a[0] == "seek") v.DevSeek(double.Parse(a[1], System.Globalization.CultureInfo.InvariantCulture));
                else if (a[0] == "volume") v.DevVolume(a.Length > 1 && a[1] == "1");
                break;
            }
            case "esc": Dialogs.Host?.Children.OfType<Grid>().LastOrDefault()?.RaiseEvent(new KeyEventArgs { RoutedEvent = InputElement.KeyDownEvent, Key = Key.Escape }); break;
            default: return "unknown command";
        }
        return null;
    }

    static string DumpTree(Visual v, int depth = 0)
    {
        var sb = new System.Text.StringBuilder();
        void Walk(Visual x, int d)
        {
            if (d > 40) return;
            sb.Append(new string(' ', d * 2)).Append(x.GetType().Name).Append(' ').Append(x.Bounds.ToString());
            if (x is TextBlock tb) sb.Append(" \"").Append(tb.Text).Append('"');
            sb.Append('\n');
            foreach (var c in Avalonia.VisualTree.VisualExtensions.GetVisualChildren(x)) Walk(c, d + 1);
        }
        Walk(v, depth);
        return sb.ToString();
    }
}
