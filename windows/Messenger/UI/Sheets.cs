using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Threading;
using FluentIcons.Common;

namespace Messenger.UI;

public static class SheetParts
{
    public static Control Header(string title, string button, Action action, bool primary = false)
    {
        var row = new DockPanel { Margin = new Thickness(18, 16, 18, 10) };
        var b = primary ? Dialogs.PrimaryButton(button) : Dialogs.SecondaryButton(button);
        b.MinWidth = 0;
        b.Padding = new Thickness(12, 4);
        b.Click += (_, _) => action();
        row.Children.Add(b.Dock(Avalonia.Controls.Dock.Right));
        row.Children.Add(K.Text(Loc.T(title), 17, FontWeight.Bold).VCenter());
        return row;
    }

    public static Control PillButton(string title, Action action, bool enabled = true)
    {
        var b = new Button
        {
            Content = title, CornerRadius = new CornerRadius(999), Padding = new Thickness(14, 4), MinWidth = 56,
            HorizontalContentAlignment = HorizontalAlignment.Center, Background = Th.Accent.Brush(), Foreground = Brushes.White,
            Classes = { "accent" }, IsEnabled = enabled, FontSize = 13,
        };
        b.Click += (_, _) => action();
        return b;
    }

    public static Control CheckCircle(bool on) => on
        ? K.Icon(Symbol.CheckmarkCircle, 20, Th.Accent.Brush(), filled: true)
        : K.Icon(Symbol.Circle, 20, Th.SecondaryB);

    public static string PreviewText(Message m)
    {
        if (m.Body.Length > 0 && m.Media == null) return m.Body;
        return m.Kind switch
        {
            "image" => Loc.T("📷 Zdjęcie"),
            "video" => Loc.T("🎬 Film"),
            "audio" => Loc.T("🎤 Wiadomość głosowa"),
            "sticker" => Loc.T("Naklejka"),
            _ => m.Media?.Name ?? (m.Body.Length == 0 ? Loc.T("Załącznik") : m.Body),
        };
    }
}

/// Sends a message on to other chats.
public sealed class ForwardSheet : DockPanel
{
    readonly AppModel _app = AppModel.Shared;
    readonly Message _msg;
    readonly HashSet<string> _sent = new(), _sending = new();
    readonly StackPanel _rows = new() { Spacing = 2, Margin = new Thickness(10, 0, 10, 10) };
    readonly TextBlock _error = K.Text("", 11, fg: Brushes.Red, wrap: true, lines: 0);
    string _query = "";

    public ForwardSheet(Message msg)
    {
        _msg = msg;
        var top = K.V(0, SheetParts.Header("Przekaż", Loc.T("Gotowe"), () => _app.Forwarding = null, primary: true));
        var preview = new Border
        {
            Padding = new Thickness(10), CornerRadius = new CornerRadius(12), Background = Palette.SecondaryFill(Th.Dark, 0.1).Brush(), Margin = new Thickness(18, 0, 18, 10),
            Child = K.H(8, K.Icon(Symbol.ArrowForward, 15, Th.SecondaryB, filled: true).VCenter(), K.Text(SheetParts.PreviewText(msg), 13, fg: Th.SecondaryB, wrap: true, lines: 2).VCenter()),
        };
        top.Children.Add(preview);
        var search = new SearchCapsule("Szukaj czatów") { Margin = new Thickness(18, 0, 18, 8) };
        search.Changed += q => { _query = q.Trim(); Fill(); };
        top.Children.Add(search);
        _error.Margin = new Thickness(18, 0, 18, 6);
        _error.IsVisible = false;
        top.Children.Add(_error);
        Children.Add(top.Dock(Avalonia.Controls.Dock.Top));
        Children.Add(new ScrollViewer { Content = _rows });
        Fill();
    }

    void Fill()
    {
        _rows.Children.Clear();
        foreach (var room in _app.Rooms.Where(r => _query.Length == 0 ? !r.Archived : r.DisplayName.LooselyContains(_query)))
        {
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Margin = new Thickness(8, 5) };
            g.Children.Add(new Avatar(room.Avatar, room.DisplayName, 40));
            g.Children.Add(K.Text(room.DisplayName, 14, FontWeight.Medium).VCenter().Col(1).Margin(11, 0, 8, 0));
            Control button;
            var r = room;
            if (_sent.Contains(room.RoomId)) button = K.Text(Loc.T("Wysłano"), 13, FontWeight.Medium, Th.SecondaryB).With(t => { t.MinWidth = 72; t.TextAlignment = TextAlignment.Center; });
            else if (_sending.Contains(room.RoomId)) button = new Spinner(14) { MinWidth = 56 }.Center();
            else button = SheetParts.PillButton(Loc.T("Wyślij"), () => Send(r));
            g.Children.Add(button.VCenter().Col(2));
            _rows.Children.Add(g);
        }
    }

    async void Send(Room room)
    {
        _sending.Add(room.RoomId);
        Fill();
        try
        {
            await _app.Forward(_msg, room.RoomId);
            _sent.Add(room.RoomId);
        }
        catch (Exception e) { _error.Text = e.Message; _error.IsVisible = true; }
        _sending.Remove(room.RoomId);
        Fill();
    }
}

/// Picks people from your chats and a Messenger search: the new chat / group sheet and "add people".
public class PeoplePicker : DockPanel
{
    protected readonly AppModel App = AppModel.Shared;
    protected readonly List<Person> Picked = new();
    List<Person> _found = new();
    bool _searching;
    string _query = "";
    CancellationTokenSource? _cts;
    readonly StackPanel _rows = new() { Spacing = 2, Margin = new Thickness(10, 0, 10, 10) };
    readonly StackPanel _chips = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    readonly ScrollViewer _chipsScroll;
    protected readonly TextBlock Error = K.Text("", 11, fg: Brushes.Red, wrap: true, lines: 0);
    protected readonly StackPanel Top = new();
    readonly SearchCapsule _search;
    readonly Func<Person, bool> _exclude;
    readonly string _prompt, _morePrompt;

    protected PeoplePicker(string title, string cancel, string prompt, string morePrompt, Func<Person, bool>? exclude = null)
    {
        _exclude = exclude ?? (_ => false);
        _prompt = prompt; _morePrompt = morePrompt;
        Top.Children.Add(SheetParts.Header(title, Loc.T(cancel), Close));
        _chipsScroll = new ScrollViewer { Content = _chips, HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled, Margin = new Thickness(18, 0, 18, 8), IsVisible = false };
        Top.Children.Add(_chipsScroll);
        _search = new SearchCapsule(prompt) { Margin = new Thickness(18, 0, 18, 8) };
        _search.Changed += q => { _query = q.Trim(); ScheduleSearch(); Fill(); };
        Top.Children.Add(_search);
        Error.Margin = new Thickness(18, 0, 18, 6);
        Error.IsVisible = false;
        Children.Add(Top.Dock(Avalonia.Controls.Dock.Top));
    }

    protected void Finish(Control bottom)
    {
        Children.Add(Error.Dock(Avalonia.Controls.Dock.Bottom));
        Children.Add(bottom.Dock(Avalonia.Controls.Dock.Bottom));
        Children.Add(new ScrollViewer { Content = _rows });
        Fill();
    }

    protected virtual void Close() { }
    protected virtual void PickedChanged() { }

    static Person PersonOf(Room r) => new() { Id = r.DmUserId ?? "", Mxid = r.DmUserId ?? "", Name = r.DisplayName, Avatar = r.Avatar, RoomId = r.RoomId };

    List<Person> Results()
    {
        var known = _query.Length == 0
            ? App.Rooms.Where(r => r.IsDm && !r.IsRequest && !r.Archived).Take(12)
            : App.Rooms.Where(r => r.IsDm && r.DisplayName.LooselyContains(_query)).Take(8);
        var seen = new HashSet<string>();
        return known.Select(PersonOf).Concat(_found).Where(p => p.Mxid.Length > 0 && !_exclude(p) && seen.Add(p.Mxid)).ToList();
    }

    protected void Fill()
    {
        _rows.Children.Clear();
        foreach (var p in Results())
        {
            var on = Picked.Any(x => x.Mxid == p.Mxid);
            var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto") };
            g.Children.Add(new Avatar(p.Avatar, p.Name, 40));
            g.Children.Add(K.Text(p.Name, 14, FontWeight.Medium).VCenter().Col(1).Margin(11, 0, 8, 0));
            g.Children.Add(SheetParts.CheckCircle(on).VCenter().Col(2));
            var row = new Border { Child = g, Padding = new Thickness(8, 5), CornerRadius = new CornerRadius(10), Background = Brushes.Transparent, Cursor = new Cursor(StandardCursorType.Hand) };
            row.OnHover(h => row.Background = Palette.PrimaryFill(Th.Dark, h ? 0.05 : 0).Brush());
            var person = p;
            row.OnTap(() => Toggle(person));
            _rows.Children.Add(row);
        }
        if (_searching) _rows.Children.Add(new Spinner(14).Center().Margin(0, 8, 0, 0));
        else if (_rows.Children.Count == 0 && _query.Length > 0)
            _rows.Children.Add(K.Text(Loc.T("Nikogo nie znaleziono"), 13, fg: Th.SecondaryB).Center().Margin(0, 20, 0, 0));
        _chips.Children.Clear();
        foreach (var p in Picked)
        {
            var person = p;
            var x = new IconButton(K.Icon(Symbol.Dismiss, 9, Th.PrimaryB), () => Toggle(person));
            _chips.Children.Add(K.Capsule(K.H(4, K.Text(p.Name, 12.5, FontWeight.Medium).VCenter(), x.VCenter()), Th.Accent.WithAlpha(0.18).Brush(), 10, 5));
        }
        _chipsScroll.IsVisible = Picked.Count > 0;
        _search.Box.Watermark = Loc.T(Picked.Count == 0 ? _prompt : _morePrompt);
    }

    protected void Toggle(Person p)
    {
        var i = Picked.FindIndex(x => x.Mxid == p.Mxid);
        if (i >= 0) Picked.RemoveAt(i); else Picked.Add(p);
        Error.IsVisible = false;
        Fill();
        PickedChanged();
    }

    void ScheduleSearch()
    {
        _cts?.Cancel();
        if (_query.Length < 2) { _found = new(); _searching = false; return; }
        var cts = _cts = new();
        var q = _query;
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(350, cts.Token); } catch { return; }
            Ui.Post(() => { _searching = true; Fill(); });
            try
            {
                var r = await App.SearchPeople(q);
                Ui.Post(() => { if (!cts.IsCancellationRequested) { _found = r; } _searching = false; Fill(); });
            }
            catch (Exception e)
            {
                Ui.Post(() => { _searching = false; if (!cts.IsCancellationRequested) { Error.Text = e.Message; Error.IsVisible = true; } Fill(); });
            }
        });
    }
}

public sealed class NewChatSheet : PeoplePicker
{
    readonly TextBox _groupName = new() { Watermark = Loc.T("Nazwa grupy (opcjonalnie)"), Margin = new Thickness(18, 0, 18, 8), IsVisible = false };
    readonly Border _startSlot = new();
    bool _busy;

    public NewChatSheet() : base("Nowa wiadomość", "Anuluj", "Do: wpisz imię i nazwisko", "Dodaj kolejną osobę")
    {
        Top.Children.Add(_groupName);
        Picked.AddRange(App.ComposePreset);
        var bottom = new Border { Padding = new Thickness(14), Child = _startSlot };
        _startSlot.HorizontalAlignment = HorizontalAlignment.Right;
        Finish(bottom);
        PickedChanged();
    }

    protected override void Close() => App.ComposingNew = false;

    protected override void PickedChanged()
    {
        _groupName.IsVisible = Picked.Count >= 2;
        if (_busy) { _startSlot.Child = new Spinner(16) { MinWidth = 110 }; return; }
        var b = Dialogs.PrimaryButton(Loc.T(Picked.Count >= 2 ? "Utwórz grupę" : "Napisz"));
        b.MinWidth = 110;
        b.IsEnabled = Picked.Count > 0;
        b.IsDefault = true;
        b.Click += async (_, _) =>
        {
            _busy = true;
            PickedChanged();
            try
            {
                if (Picked.Count == 1) await App.OpenDm(Picked[0]);
                else await App.CreateGroup(Picked.ToList(), (_groupName.Text ?? "").Trim());
                App.ComposingNew = false;
            }
            catch (Exception e) { Error.Text = e.Message; Error.IsVisible = true; }
            _busy = false;
            PickedChanged();
        };
        _startSlot.Child = b;
    }
}

public sealed class AddMembersSheet : PeoplePicker
{
    readonly ConversationModel _conv;
    readonly Border _slot = new();
    Sheet? _sheet;
    bool _busy;

    public AddMembersSheet(ConversationModel conv)
        : base("Dodaj osoby", "Anuluj", "Szukaj osób", "Szukaj osób", p => conv.Members.Any(m => m.UserId == p.Mxid))
    {
        _conv = conv;
        var bottom = new DockPanel { Margin = new Thickness(14) };
        bottom.Children.Add(_slot.Dock(Avalonia.Controls.Dock.Right));
        bottom.Children.Add(K.Text(Loc.T("Nowe osoby zobaczą historię czatu."), 11, fg: Th.SecondaryB).VCenter());
        Finish(bottom);
        PickedChanged();
    }

    public static void Show(ConversationModel conv)
    {
        var s = new AddMembersSheet(conv);
        s._sheet = Dialogs.Present(s, 420, 520);
    }

    protected override void Close() => _sheet?.Close();

    protected override void PickedChanged()
    {
        if (_busy) { _slot.Child = new Spinner(16) { MinWidth = 80 }; return; }
        var b = Dialogs.PrimaryButton(Loc.T("Dodaj"));
        b.IsEnabled = Picked.Count > 0;
        b.Click += async (_, _) =>
        {
            _busy = true;
            PickedChanged();
            if (await _conv.AddMembers(Picked.ToList())) _sheet?.Close();
            _busy = false;
            PickedChanged();
        };
        _slot.Child = b;
    }
}

/// Full-window photo viewer: the photo over a dimmed backdrop with save and close buttons; zoom with the wheel
/// or a double-click, drag to pan; a click beside the photo or Esc closes it.
public sealed class ImageViewer : Grid
{
    readonly string _path;
    readonly Action _close;
    readonly Image _image = new() { Stretch = Stretch.Uniform };
    readonly Border _frame = new() { CornerRadius = new CornerRadius(18), ClipToBounds = true };
    Bitmap? _bmp;
    double _zoom = 1;
    Vector _pan;
    Point? _dragFrom;
    Vector _panFrom;

    public ImageViewer(string path, Action close)
    {
        _path = path; _close = close;
        Focusable = true;
        Background = new SolidColorBrush(Colors.Black, Th.Dark ? 0.82 : 0.7);
        _frame.Child = _image;
        var spinner = new Spinner(28) { Stroke = Brushes.White }.Center();
        Children.Add(spinner);
        Children.Add(_frame);
        var buttons = K.H(8);
        buttons.HorizontalAlignment = HorizontalAlignment.Right;
        buttons.VerticalAlignment = VerticalAlignment.Top;
        buttons.Margin = new Thickness(0, 14, 16, 0);
        if (Engine.Shared.MediaUrl(path) is { } url)
            buttons.Children.Add(Circle(Symbol.ArrowDownload, Loc.T("Pobierz"), () => _ = Clipboard.SaveMedia(url, "zdjecie.jpg")));
        buttons.Children.Add(Circle(Symbol.Dismiss, Loc.T("Zamknij (Esc)"), close));
        Children.Add(buttons);
        Opacity = 0;
        Anim.Run(200, t => Opacity = Anim.EaseOut(t));
        KeyDown += (_, e) => { if (e.Key == Key.Escape) { close(); e.Handled = true; } };
        PointerPressed += (_, e) =>
        {
            var p = e.GetPosition(this);
            if (!_frame.Bounds.Contains(p)) { close(); e.Handled = true; return; }
            if (e.ClickCount == 2) { ZoomAt(p, _zoom > 1.01 ? 1 : 2.5); return; }
            if (_zoom > 1) { _dragFrom = p; _panFrom = _pan; e.Pointer.Capture(this); }
        };
        PointerMoved += (_, e) =>
        {
            if (_dragFrom is not { } f) return;
            _pan = _panFrom + (e.GetPosition(this) - f);
            Place();
        };
        PointerReleased += (_, e) => { _dragFrom = null; e.Pointer.Capture(null); };
        PointerWheelChanged += (_, e) =>
        {
            ZoomAt(e.GetPosition(this), Math.Clamp(_zoom * Math.Pow(1.15, e.Delta.Y), 1, 8));
            e.Handled = true;
        };
        _frame.ContextRequested += (_, _) =>
        {
            if (Engine.Shared.MediaUrl(path) is not { } u) return;
            var m = new ContextMenu();
            var copy = new MenuItem { Header = Loc.T("Kopiuj obraz") };
            copy.Click += (_, _) => _ = Clipboard.CopyImage(u);
            var save = new MenuItem { Header = Loc.T("Zapisz plik…") };
            save.Click += (_, _) => _ = Clipboard.SaveMedia(u, "zdjecie.jpg");
            m.Items.Add(copy); m.Items.Add(save);
            _frame.ContextMenu = m;
        };
        SizeChanged += (_, _) => Place();
        if (Engine.Shared.MediaUrl(path) is { } full)
            _ = ImageCache.Shared.Load(full).ContinueWith(t => Ui.Post(() =>
            {
                spinner.IsVisible = false;
                _bmp = t.Result;
                _image.Source = _bmp;
                Place();
            }));
    }

    Control Circle(Symbol s, string tip, Action action)
    {
        var b = new Border
        {
            Width = 36, Height = 36, CornerRadius = new CornerRadius(18), Background = new SolidColorBrush(Colors.White, 0.16),
            BorderBrush = new SolidColorBrush(Colors.White, 0.12), BorderThickness = new Thickness(0.5),
            Child = K.Icon(s, 16, Brushes.White).Center(),
        };
        return new IconButton(b, action, tip);
    }

    /// natural size, scaled down (never up) to fit inside a 56 pt margin, then zoomed and panned
    void Place()
    {
        if (_bmp == null) return;
        const double margin = 56;
        var box = new Size(Math.Max(1, Bounds.Width - margin * 2), Math.Max(1, Bounds.Height - margin * 2));
        var s = Math.Min(Math.Min(box.Width / _bmp.Size.Width, box.Height / _bmp.Size.Height), 1) * _zoom;
        var w = _bmp.Size.Width * s; var h = _bmp.Size.Height * s;
        _frame.Width = w; _frame.Height = h;
        _frame.HorizontalAlignment = HorizontalAlignment.Left;
        _frame.VerticalAlignment = VerticalAlignment.Top;
        if (_zoom <= 1) _pan = default;
        _frame.Margin = new Thickness((Bounds.Width - w) / 2 + _pan.X, (Bounds.Height - h) / 2 + _pan.Y, 0, 0);
        _frame.CornerRadius = new CornerRadius(_zoom > 1 ? 0 : 18);
    }

    void ZoomAt(Point p, double z)
    {
        var center = new Point(Bounds.Width / 2 + _pan.X, Bounds.Height / 2 + _pan.Y);
        var k = z / _zoom;
        _pan = new Vector((center.X - p.X) * k + p.X - Bounds.Width / 2, (center.Y - p.Y) * k + p.Y - Bounds.Height / 2);
        _zoom = z;
        Place();
    }

    public void FadeOut(Action done) => Anim.Run(180, t => Opacity = 1 - Anim.EaseOut(t), done);
}
