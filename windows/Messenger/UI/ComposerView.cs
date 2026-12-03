using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Primitives;
using Avalonia.Input;
using Avalonia.Input.Platform;
using Avalonia.Interactivity;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using FluentIcons.Common;

namespace Messenger.UI;

/// The message field with Messenger's icons: plus, camera, photos, GIF and mic, the round "Aa" field with the
/// smiley, and the quick emoji / send button. The icons fold behind an arrow while typing.
public sealed class ComposerView : Border
{
    const double FieldHeight = 36, EdgeInset = 6.5;
    readonly ConversationModel _conv;
    readonly ConversationView _view;
    ChatTheme _theme;
    readonly StackPanel _stack = new();
    readonly StackPanel _extras = new();
    /// the glass panel holding the attachments, reply banner and the like, above the input row
    public Border ExtrasHost { get; } = new() { VerticalAlignment = VerticalAlignment.Bottom, Padding = new Thickness(0, 0, 0, 8), IsVisible = false };
    readonly Grid _inputRow = new() { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto") };
    readonly Border _field = new();
    readonly TextBox _input;
    readonly Border _toolsBox = new() { ClipToBounds = false };
    readonly StackPanel _tools = new() { Orientation = Orientation.Horizontal, Spacing = 13.8, Height = FieldHeight };
    readonly IconButton _unfold;
    readonly Border _sendSlot = new() { Width = 28, Height = FieldHeight, Margin = new Thickness(8.8, 0, 0, 0), VerticalAlignment = VerticalAlignment.Bottom };
    readonly List<Control> _toolButtons = new();
    readonly Glyph _smiley;
    readonly VoiceRecorder _recorder = new();
    Control? _recordingRow;
    bool _folded, _showTools;
    double _toolsWidth;
    IDisposable? _foldAnim;
    readonly List<IDisposable> _subs = new();

    public ComposerView(ConversationModel conv, ConversationView view)
    {
        _conv = conv;
        _view = view;
        _theme = conv.Theme(Th.Dark);

        _input = new TextBox
        {
            Classes = { "plain" }, FontSize = 15, Watermark = "Aa", TextWrapping = TextWrapping.Wrap, AcceptsReturn = true,
            MaxLines = 5, MinHeight = FieldHeight - 16, Margin = new Thickness(0, 8), VerticalContentAlignment = VerticalAlignment.Center,
            Text = conv.Draft,
        };
        _input.TextChanged += (_, _) => DraftEdited();
        _input.AddHandler(KeyDownEvent, OnKey, RoutingStrategies.Tunnel);

        _smiley = new Glyph(GlyphKind.Smiley, 20, 20);
        var smileyButton = new IconButton(new Border { Width = 24, Height = FieldHeight, Child = _smiley.Center() }, null, Loc.T("Emoji, naklejki i GIF-y")) { VerticalAlignment = VerticalAlignment.Bottom };
        smileyButton.Action = () => FloatingPanel.Show(smileyButton, new ComposerPicker(_conv, e =>
        {
            var caret = _input.CaretIndex;
            var t = _input.Text ?? "";
            _input.Text = t.Insert(Math.Min(caret, t.Length), e);
            _input.CaretIndex = caret + e.Length;
            _input.Focus();
        }, FloatingPanel.CloseAll), PlacementMode.TopEdgeAlignedRight, radius: 14);

        var fieldRow = new DockPanel();
        fieldRow.Children.Add(smileyButton.Dock(Avalonia.Controls.Dock.Right).Margin(6, 0, 0, 0));
        fieldRow.Children.Add(_input);
        _field.Child = fieldRow;
        _field.Padding = new Thickness(14, 0, 6.7, 0);
        _field.MinHeight = FieldHeight;
        _field.CornerRadius = new CornerRadius(FieldHeight / 2);
        _field.OnTap(() => _input.Focus());

        // the tools
        AddTool(new Glyph(GlyphKind.Plus, 19.8, 19.8), "Wyślij plik", PickFiles);
        AddTool(new Glyph(GlyphKind.Camera, 21.8, 18.2), "Zrób zdjęcie", () => CameraSheet.Show(path => { _conv.AddPending([path]); _input.Focus(); }));
        AddTool(new Glyph(GlyphKind.Photo, 19.8, 18.2), "Wyślij zdjęcia lub filmy", PickPhotos);
        Control? gifAnchor = null;
        gifAnchor = AddTool(new GifBadge(null), "Wyślij GIF-a", () =>
        {
            var p = new MediaGrid(MediaGrid.Kind.Gif, _conv, FloatingPanel.CloseAll) { Width = 360, Margin = new Thickness(0, 10, 0, 0) };
            FloatingPanel.Show(gifAnchor!, p, PlacementMode.Top, radius: 14);
        });
        AddTool(new Glyph(GlyphKind.Mic, 15.5, 19.8), "Nagraj wiadomość głosową", () => _ = StartRecording());
        _toolsBox.Child = _tools;
        _toolsBox.Height = FieldHeight;
        _toolsBox.HorizontalAlignment = HorizontalAlignment.Left;

        _unfold = new IconButton(new Border { Width = 26, Height = FieldHeight, Child = K.Icon(Symbol.ChevronRight, 18).Center() }, Unfold, Loc.T("Pokaż opcje"))
        {
            Opacity = 0, IsHitTestVisible = false, HorizontalAlignment = HorizontalAlignment.Left, RenderTransformOrigin = RelativePoint.Center,
        };
        var left = K.Stack(_toolsBox, _unfold);
        left.VerticalAlignment = VerticalAlignment.Bottom;
        left.Margin = new Thickness(0, 0, 11.5, 0);
        left.Height = FieldHeight;
        _inputRow.Children.Add(left);
        _inputRow.Children.Add(_field.Col(1));
        _inputRow.Children.Add(_sendSlot.Col(2));
        _inputRow.Margin = new Thickness(11.5, EdgeInset, 10.5, EdgeInset);

        // the attachments, reply banner and the like float over the bottom of the message list (the
        // conversation places ExtrasHost), see-through like the header, so the messages carry on under them
        ExtrasHost.Child = _extras;
        _stack.Children.Add(_inputRow);
        Child = _stack;

        AttachedToVisualTree += (_, _) =>
        {
            _subs.Add(_conv.Watch(UpdateExtras, nameof(ConversationModel.ReplyTo), nameof(ConversationModel.Editing), nameof(ConversationModel.SendError),
                nameof(ConversationModel.Pending), nameof(ConversationModel.Members), nameof(ConversationModel.MentionIndex)));
            _subs.Add(_conv.Watch(() =>
            {
                if (_input.Text != _conv.Draft)
                {
                    _input.Text = _conv.Draft;
                    _input.CaretIndex = _conv.Draft.Length;
                    // set from outside (sent, edit cancelled): the icons follow the text, which DraftEdited won't see
                    if (_conv.Draft.Length == 0) _showTools = false;
                    SetFolded(_conv.Draft.Length > 0 && !_showTools, animate: true);
                }
                UpdateSend();
            },
                nameof(ConversationModel.Draft)));
            _subs.Add(_conv.Watch(() => { UpdateSend(); if (_conv.ReplyTo != null || _conv.Editing != null) FocusInput(); },
                nameof(ConversationModel.Editing), nameof(ConversationModel.ReplyTo), nameof(ConversationModel.CanSend)));
            _subs.Add(_conv.Watch(UpdateSend, nameof(ConversationModel.Settings)));
            _recorder.Changed += RecorderChanged;
            UpdateExtras();
            UpdateSend();
            // another chat's draft: folded or not straight away, without animating
            SetFolded(_conv.Draft.Length > 0, animate: false);
            Dispatcher.UIThread.Post(FocusInput, DispatcherPriority.Loaded);
        };
        DetachedFromVisualTree += (_, _) =>
        {
            foreach (var s in _subs) s.Dispose();
            _subs.Clear();
            _recorder.Changed -= RecorderChanged;
            _recorder.Cancel();
        };
        SetTheme(_theme);
    }

    Control AddTool(Control glyph, string tip, Action action)
    {
        var b = new IconButton(new Border { Width = 26, Height = FieldHeight, Child = glyph.Center() }, action, Loc.T(tip))
        {
            RenderTransformOrigin = new RelativePoint(0, 0.5, RelativeUnit.Relative),
        };
        _toolButtons.Add(b);
        _tools.Children.Add(b);
        return b;
    }

    public void SetTheme(ChatTheme t)
    {
        _theme = t;
        var tint = t.IconTint.Brush();
        // over a wallpaper the bar stays transparent, like in Messenger
        Background = t.HasBackground ? null : t.Composer?.Brush();
        _field.Background = t.InputFill;
        _input.Foreground = t.InputText.Brush();
        _input.Resources["TextControlForeground"] = t.InputText.Brush();
        _input.Resources["TextControlPlaceholderForeground"] = t.InputText.WithAlpha(0.5).Brush();
        _smiley.Fill = tint;
        foreach (var b in _toolButtons)
        {
            var inner = ((Border)((IconButton)b).Child!).Child;
            if (inner is Glyph g) g.Fill = tint;
            if (inner is GifBadge gb) gb.Fill = tint;
        }
        switch (((Border)_unfold.Child!).Child)
        {
            case Icon arrow: arrow.Foreground = tint; break;
            case FluentIcons.Avalonia.SymbolIcon fluent: fluent.Foreground = tint; break;
        }
        UpdateSend();
    }

    public void FocusInput()
    {
        _input.Focus();
        _input.CaretIndex = (_input.Text ?? "").Length;
    }

    // MARK: typing

    void DraftEdited()
    {
        var text = _input.Text ?? "";
        var old = _conv.Draft;
        if (old == text) return;
        _conv.Draft = text;
        _conv.DraftChanged();
        _conv.MentionIndex = 0;
        if (old.Length == 0 != (text.Length == 0)) _showTools = false;
        SetFolded(text.Length > 0 && !_showTools, animate: true);
        UpdateExtras();
    }

    void OnKey(object? sender, KeyEventArgs e)
    {
        var mods = e.KeyModifiers;
        var suggestions = _conv.MentionSuggestions;
        switch (e.Key)
        {
            case Key.Enter or Key.Return:
                if (mods.HasFlag(KeyModifiers.Shift) || mods.HasFlag(KeyModifiers.Alt))
                {
                    var caret = _input.CaretIndex;
                    _input.Text = (_input.Text ?? "").Insert(caret, "\n");
                    _input.CaretIndex = caret + 1;
                }
                else if (suggestions.Count > 0) { _conv.PickMention(suggestions[Math.Min(_conv.MentionIndex, suggestions.Count - 1)]); FocusInput(); }
                else _conv.Send();
                e.Handled = true;
                break;
            case Key.Tab when suggestions.Count > 0:
                _conv.PickMention(suggestions[Math.Min(_conv.MentionIndex, suggestions.Count - 1)]);
                FocusInput();
                e.Handled = true;
                break;
            case Key.Down when suggestions.Count > 0:
                _conv.MentionIndex = (_conv.MentionIndex + 1) % suggestions.Count;
                e.Handled = true;
                break;
            case Key.Up when suggestions.Count > 0:
                _conv.MentionIndex = (_conv.MentionIndex + suggestions.Count - 1) % suggestions.Count;
                e.Handled = true;
                break;
            case Key.Escape when _conv.ReplyTo != null || _conv.Editing != null:
                _conv.ReplyTo = null;
                if (_conv.Editing != null) { _conv.Editing = null; _conv.Draft = ""; }
                e.Handled = true;
                break;
            case Key.V when mods.HasFlag(KeyModifiers.Control) || mods.HasFlag(KeyModifiers.Meta):
                // Ctrl+V with an image or files on the clipboard attaches them instead of pasting text
                e.Handled = true;
                _ = PasteAttachments();
                break;
        }
    }

    async Task PasteAttachments()
    {
        var files = await Clipboard.ReadAttachments();
        if (files.Count > 0) { _conv.AddPending(files); return; }
        if (TopLevel.GetTopLevel(this)?.Clipboard is { } cb && await cb.TryGetTextAsync() is { Length: > 0 } text)
        {
            var caret = _input.CaretIndex;
            var t = _input.Text ?? "";
            var start = Math.Min(_input.SelectionStart, _input.SelectionEnd);
            var end = Math.Max(_input.SelectionStart, _input.SelectionEnd);
            if (end > start) { t = t.Remove(start, end - start); caret = start; }
            _input.Text = t.Insert(Math.Min(caret, t.Length), text);
            _input.CaretIndex = caret + text.Length;
        }
    }

    // MARK: folding the icons

    void Unfold()
    {
        _showTools = true;
        SetFolded(false, animate: true);
    }

    void SetFolded(bool fold, bool animate)
    {
        if (fold == _folded && animate) return;
        _folded = fold;
        _tools.Measure(Size.Infinity);
        _toolsWidth = _tools.DesiredSize.Width;
        _foldAnim?.Dispose();
        var n = _toolButtons.Count;
        void Apply(double p)
        {
            // p: 0 = unfolded, 1 = folded; each icon shrinks towards the left edge, the ones nearest the field first
            for (var i = 0; i < n; i++)
            {
                var delay = fold ? (n - 1 - i) * 0.07 : i * 0.08;
                var local = Math.Clamp((fold ? p : 1 - p) * 1.35 - delay, 0, 1);
                var f = fold ? Anim.Spring(local) : 1 - Anim.Spring(local);
                f = Math.Clamp(fold ? f : f, -0.1, 1.1);
                var b = _toolButtons[i];
                var s = 1 - 0.7 * f;
                b.Opacity = Math.Clamp(1 - f, 0, 1);
                b.RenderTransform = new TransformGroup { Children = { new ScaleTransform(s, s), new TranslateTransform(-i * 6 * f, 0) } };
            }
            var w = 26 + (_toolsWidth - 26) * (1 - Anim.Spring(Math.Clamp(p, 0, 1)));
            _toolsBox.Width = Math.Max(26, w);
            ((Control)_toolsBox.Parent!).Margin = new Thickness(0, 0, 11.5 - 1.5 * p, 0);
            var a = Math.Clamp(fold ? (p - 0.25) / 0.75 : p, 0, 1);
            var arrowShown = fold ? Anim.Spring(a) : 1 - Anim.EaseOut(Math.Clamp(1 - p, 0, 1) * 1.5);
            arrowShown = Math.Clamp(arrowShown, 0, 1.1);
            _unfold.Opacity = Math.Clamp(arrowShown, 0, 1);
            var sc = 0.4 + 0.6 * arrowShown;
            _unfold.RenderTransform = new TransformGroup { Children = { new ScaleTransform(sc, sc), new RotateTransform(-90 * (1 - arrowShown)) } };
        }
        _unfold.IsHitTestVisible = fold;
        _tools.IsHitTestVisible = !fold;
        if (!animate) { Apply(fold ? 1 : 0); if (!fold) _toolsBox.Width = double.NaN; return; }
        var from = fold ? 0.0 : 1.0;
        _foldAnim = Anim.Run(380, t => Apply(fold ? t : 1 - t), () => { if (!fold) _toolsBox.Width = double.NaN; });
    }

    // MARK: send / like button

    void UpdateSend()
    {
        var tint = _theme.IconTint.Brush();
        Control content;
        string tip;
        Action action;
        if (!_conv.CanSend && _conv.Editing == null)
        {
            var e = _conv.QuickEmoji;
            content = new TextBlock { Text = e, FontSize = 22, FontFamily = Th.EmojiFont };
            tip = Loc.F("Wyślij %@", e);
            action = () => _conv.SendLike(e);
        }
        else if (_conv.Editing != null)
        {
            content = K.Icon(Symbol.CheckmarkCircle, 22, tint, filled: true);
            tip = Loc.T("Zapisz zmiany (Enter)");
            action = _conv.Send;
        }
        else
        {
            content = new Glyph(GlyphKind.Send, 19.5, 19.5, tint);
            tip = Loc.T("Wyślij (Enter)");
            action = _conv.Send;
        }
        var key = content is TextBlock tb ? "like" + tb.Text : _conv.Editing != null ? "edit" : "send";
        if (_sendSlot.Tag as string == key && key != "send") return;
        _sendSlot.Tag = key;
        _sendSlot.Child = new IconButton(content.Center(), action, tip) { Width = 28, Height = FieldHeight };
    }

    // MARK: banners, attachments, mentions

    void UpdateExtras()
    {
        _extras.Children.Clear();
        if (_conv.Pending.Count > 0) _extras.Children.Add(PendingStrip());
        if (_conv.ReplyTo is { } reply)
            _extras.Children.Add(Banner(reply.FromMe ? Loc.T("Odpowiadasz sobie") : Loc.F("Odpowiadasz: %@", reply.SenderName),
                reply.Body.Length == 0 ? Loc.T("Załącznik") : reply.Body, () => _conv.ReplyTo = null));
        if (_conv.Editing is { } edit)
            _extras.Children.Add(Banner(Loc.T("Edytujesz wiadomość"), edit.Body, () => { _conv.Editing = null; _conv.Draft = ""; }));
        if ((_recorder.Error ?? _conv.SendError) is { } err)
        {
            var row = new DockPanel { Margin = new Thickness(14, 6) };
            row.Children.Add(new IconButton(K.Icon(Symbol.Dismiss, 12, Th.SecondaryB), () => { _conv.SendError = null; _recorder.Error = null; UpdateExtras(); }).Dock(Avalonia.Controls.Dock.Right).VCenter());
            row.Children.Add(K.Icon(Symbol.Warning, 14, Palette.Rgb(1, 0.6, 0).Brush(), filled: true).VCenter().Margin(0, 0, 6, 0).Dock(Avalonia.Controls.Dock.Left));
            row.Children.Add(K.Text(Loc.T(err), 11, wrap: true, lines: 2).VCenter());
            _extras.Children.Add(row);
        }
        var suggestions = _conv.MentionSuggestions;
        if (suggestions.Count > 0) _extras.Children.Add(MentionList(suggestions));
        ExtrasHost.IsVisible = _extras.Children.Count > 0;
    }

    Control Banner(string title, string text, Action close)
    {
        var row = new DockPanel { Margin = new Thickness(16, 8, 16, 0) };
        row.Children.Add(new IconButton(K.Icon(Symbol.Dismiss, 13, Th.SecondaryB), close).Dock(Avalonia.Controls.Dock.Right).Align(v: VerticalAlignment.Top));
        row.Children.Add(K.V(2, K.Text(title, 11, FontWeight.Bold, _theme.InputText.Brush()), K.Text(text, 11, fg: _theme.SecondaryTextColor.Brush())));
        return row;
    }

    Control PendingStrip()
    {
        var row = K.H(8);
        foreach (var path in _conv.Pending)
        {
            var p = path;
            row.Children.Add(new PendingThumb(p, () => _conv.Pending = _conv.Pending.Where(x => x != p).ToList()));
        }
        row.Margin = new Thickness(16, 10, 16, 0);
        return new ScrollViewer { Content = row, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden, VerticalScrollBarVisibility = ScrollBarVisibility.Disabled };
    }

    Control MentionList(List<Member> list)
    {
        var v = new StackPanel { Margin = new Thickness(6) };
        for (var i = 0; i < list.Count; i++)
        {
            var m = list[i];
            var on = i == Math.Min(_conv.MentionIndex, list.Count - 1);
            var row = new Border
            {
                Child = K.H(9, new Avatar(m.Avatar, _conv.MentionName(m), 26), K.Text(_conv.MentionName(m), 13.5, FontWeight.Medium).VCenter()),
                Padding = new Thickness(10, 5), CornerRadius = new CornerRadius(8), Background = Palette.PrimaryFill(Th.Dark, on ? 0.1 : 0).Brush(),
                Cursor = new Cursor(StandardCursorType.Hand),
            };
            row.OnTap(() => { _conv.PickMention(m); FocusInput(); });
            v.Children.Add(row);
        }
        return new Border
        {
            Child = v, MaxWidth = 320, HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(14, 8, 14, 0),
            CornerRadius = new CornerRadius(12), Background = Th.MenuBg.Brush(), BorderBrush = Palette.PrimaryFill(Th.Dark, 0.08).Brush(), BorderThickness = new Thickness(1),
        };
    }

    async void PickFiles()
    {
        var files = await Dialogs.PickFiles(Loc.T("Wyślij plik"), true);
        if (files.Count > 0) { _conv.AddPending(files); FocusInput(); }
    }

    async void PickPhotos()
    {
        var types = new FilePickerFileType(Loc.T("Zdjęcia i filmy"))
        {
            Patterns = ["*.jpg", "*.jpeg", "*.png", "*.gif", "*.webp", "*.heic", "*.bmp", "*.mp4", "*.mov", "*.m4v", "*.avi", "*.webm"],
        };
        var files = await Dialogs.PickFiles(Loc.T("Wyślij zdjęcia lub filmy"), true, [types]);
        if (files.Count > 0) { _conv.AddPending(files); FocusInput(); }
    }

    // MARK: voice messages

    async Task StartRecording()
    {
        await _recorder.Start();
        RecorderChanged();
    }

    void RecorderChanged()
    {
        if (_recorder.IsRecording)
        {
            if (_recordingRow == null)
            {
                _recordingRow = RecordingRow();
                _stack.Children.Remove(_inputRow);
                _stack.Children.Add(_recordingRow);
            }
            UpdateRecording();
        }
        else if (_recordingRow != null)
        {
            _stack.Children.Remove(_recordingRow);
            _recordingRow = null;
            _stack.Children.Add(_inputRow);
            FocusInput();
        }
        UpdateExtras();
    }

    TextBlock? _clock;
    LevelBars? _levels;
    Border? _recDot;

    Control RecordingRow()
    {
        var tint = _theme.IconTint.Brush();
        var discard = new IconButton(new Border { Width = 26, Height = FieldHeight, Child = K.Icon(Symbol.Delete, 19, tint, filled: true).Center() }, _recorder.Cancel, Loc.T("Odrzuć nagranie"));
        _recDot = new Border { Width = 9, Height = 9, CornerRadius = new CornerRadius(5), Background = Brushes.Red };
        _levels = new LevelBars { Height = 22 };
        _clock = K.Text("0:00", 13, FontWeight.Medium, _theme.InputText.WithAlpha(0.8).Brush());
        var mid = new DockPanel();
        mid.Children.Add(_recDot.VCenter().Margin(0, 0, 10, 0).Dock(Avalonia.Controls.Dock.Left));
        mid.Children.Add(_clock.VCenter().Margin(10, 0, 0, 0).Dock(Avalonia.Controls.Dock.Right));
        mid.Children.Add(_levels);
        var field = new Border { Child = mid, Padding = new Thickness(14, 8), CornerRadius = new CornerRadius(18), Background = _theme.InputFill };
        var send = new IconButton(new Glyph(GlyphKind.Send, 19.5, 19.5, tint).Center(), () =>
        {
            if (_recorder.Finish() is { } clip) _conv.SendVoice(clip);
        }, Loc.T("Wyślij nagranie (Enter)")) { Width = 28, Height = FieldHeight };
        var g = new Grid { ColumnDefinitions = new ColumnDefinitions("Auto,*,Auto"), Margin = new Thickness(14, EdgeInset) };
        g.Children.Add(discard);
        g.Children.Add(field.Col(1).Margin(12, 0));
        g.Children.Add(send.Col(2));
        g.Focusable = true;
        g.KeyDown += (_, e) =>
        {
            if (e.Key == Key.Escape) { _recorder.Cancel(); e.Handled = true; }
            else if (e.Key == Key.Enter && _recorder.Finish() is { } clip) { _conv.SendVoice(clip); e.Handled = true; }
        };
        Dispatcher.UIThread.Post(() => g.Focus(), DispatcherPriority.Loaded);
        return g;
    }

    void UpdateRecording()
    {
        if (_clock == null) return;
        var s = (int)_recorder.Elapsed;
        _clock.Text = $"{s / 60}:{s % 60:00}";
        _recDot!.Opacity = (int)(_recorder.Elapsed * 2) % 2 == 0 ? 1 : 0.35;
        _levels!.Levels = _recorder.Levels;
    }
}

/// A waiting attachment's thumbnail with a remove button.
public sealed class PendingThumb : Panel
{
    static readonly string[] Images = [".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp"];

    public PendingThumb(string path, Action remove)
    {
        Width = 64; Height = 64;
        ToolTip.SetTip(this, Path.GetFileName(path));
        var box = new Border { CornerRadius = new CornerRadius(10), ClipToBounds = true, Background = Palette.SecondaryFill(Th.Dark, 0.15).Brush() };
        if (Images.Contains(Path.GetExtension(path).ToLowerInvariant()))
        {
            var img = new Image { Stretch = Stretch.UniformToFill };
            box.Child = img;
            _ = Task.Run(() => { try { return ImageCache.Decode(File.ReadAllBytes(path), 160); } catch { return null; } })
                .ContinueWith(t => Ui.Post(() => img.Source = t.Result));
        }
        else
        {
            var name = K.Text(Path.GetFileName(path), 9, wrap: true, lines: 2);
            name.TextAlignment = TextAlignment.Center;
            box.Child = K.V(3, K.Icon(Symbol.Document, 18, filled: true).Center(), name).Center().Margin(4, 0);
        }
        Children.Add(box);
        var x = new IconButton(new Border
        {
            Width = 18, Height = 18, CornerRadius = new CornerRadius(9), Background = new SolidColorBrush(Colors.Black, 0.6),
            Child = K.Icon(Symbol.Dismiss, 10, Brushes.White).Center(),
        }, remove, Loc.T("Usuń"))
        {
            HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Top,
            RenderTransform = new TranslateTransform(5, -5),
        };
        Children.Add(x);
        ClipToBounds = false;
    }
}

/// The live loudness while recording, as bars that scroll in from the right.
public sealed class LevelBars : Control
{
    IReadOnlyList<float> _levels = Array.Empty<float>();
    public IReadOnlyList<float> Levels { get => _levels; set { _levels = value; InvalidateVisual(); } }

    public override void Render(DrawingContext ctx)
    {
        var count = Math.Max(1, (int)(Bounds.Width / 4));
        var shown = _levels.Skip(Math.Max(0, _levels.Count - count)).ToList();
        var brush = new SolidColorBrush(Colors.Red, 0.85);
        var x = Bounds.Width - shown.Count * 4;
        foreach (var l in shown)
        {
            var h = Math.Max(3, l * Bounds.Height);
            ctx.DrawRectangle(brush, null, new RoundedRect(new Rect(x, (Bounds.Height - h) / 2, 2, h), 1));
            x += 4;
        }
    }
}
