using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using Messenger.Core;

namespace Messenger.UI;

/// A sheet shown over the window: dimmed backdrop, a card in the middle, Esc / click outside closes it.
public sealed class Sheet
{
    public readonly Border Card;
    readonly Grid _layer;
    readonly Panel _host;
    public event Action? Closed;
    public bool IsOpen { get; private set; } = true;
    /// whether clicking the dimmed area closes the sheet
    public bool DismissOnBackdrop = true;

    public Sheet(Panel host, Control content, double width, double? height = null)
    {
        _host = host;
        Card = new Border
        {
            Child = content, Width = width, Background = Th.Card.Brush(), CornerRadius = new CornerRadius(12),
            ClipToBounds = true,
            BorderBrush = Palette.PrimaryFill(Th.Dark, Th.Dark ? 0.12 : 0.08).Brush(), BorderThickness = new Thickness(1),
        };
        if (height is { } h) Card.Height = h;
        var shadow = new ShadowBorder
        {
            Child = Card, CornerRadius = new CornerRadius(12),
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            RenderTransformOrigin = RelativePoint.Center, RenderTransform = new ScaleTransform(0.96, 0.96), Opacity = 0,
        };
        shadow.SetShadow(10, 40, Color.FromArgb(0x50, 0, 0, 0));
        var dim = new Border { Background = new SolidColorBrush(Colors.Black, Th.Dark ? 0.45 : 0.25), Opacity = 0 };
        dim.PointerPressed += (_, e) => { if (DismissOnBackdrop) Close(); e.Handled = true; };
        _layer = new Grid { Children = { dim, shadow }, Focusable = true };
        _layer.KeyDown += (_, e) => { if (e.Key == Key.Escape) { Close(); e.Handled = true; } };
        host.Children.Add(_layer);
        Anim.Run(160, t =>
        {
            var e = Anim.EaseOut(t);
            dim.Opacity = e; shadow.Opacity = e;
            var s = 0.96 + 0.04 * Anim.Spring(t);
            shadow.RenderTransform = new ScaleTransform(s, s);
        });
        Dispatcher.UIThread.Post(() => (FirstFocusable(content) ?? _layer).Focus(), DispatcherPriority.Loaded);
    }

    static Control? FirstFocusable(Control c) => c.GetLogicalDescendantsOfType<TextBox>().FirstOrDefault();

    public void Close()
    {
        if (!IsOpen) return;
        IsOpen = false;
        _layer.IsHitTestVisible = false;
        Anim.Run(120, t =>
        {
            _layer.Opacity = 1 - t;
        }, () => { _host.Children.Remove(_layer); Closed?.Invoke(); });
    }
}

public static class LogicalExt
{
    public static IEnumerable<T> GetLogicalDescendantsOfType<T>(this Control c) where T : Control
    {
        foreach (var child in Avalonia.LogicalTree.LogicalExtensions.GetLogicalDescendants(c))
            if (child is T t) yield return t;
    }
}

public static class Dialogs
{
    /// set by the main window: the layer sheets are shown in
    public static Panel? Host;
    public static TopLevel? Top;

    public static Sheet? Present(Control content, double width, double? height = null) =>
        Host == null ? null : new Sheet(Host, content, width, height);

    public static Button PrimaryButton(string title, bool destructive = false) => new()
    {
        Content = title, Classes = { "accent" }, MinWidth = 90, HorizontalContentAlignment = HorizontalAlignment.Center,
        Background = (destructive ? Palette.Rgb(0.93, 0.23, 0.23) : Th.Accent).Brush(), Foreground = Brushes.White,
        CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 6),
    };

    public static Button SecondaryButton(string title) => new()
    {
        Content = title, MinWidth = 90, HorizontalContentAlignment = HorizontalAlignment.Center,
        CornerRadius = new CornerRadius(8), Padding = new Thickness(14, 6),
    };

    static Task<bool> Ask(string title, string message, string ok, string? cancel, bool destructive)
    {
        var tcs = new TaskCompletionSource<bool>();
        if (Host == null) { tcs.SetResult(false); return tcs.Task; }
        var okB = PrimaryButton(ok, destructive);
        okB.IsDefault = true;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        Button? cancelB = null;
        if (cancel != null) { cancelB = SecondaryButton(cancel); cancelB.IsCancel = true; buttons.Children.Add(cancelB); }
        buttons.Children.Add(okB);
        var content = K.V(10,
            K.Text(title, 15, FontWeight.Bold, wrap: true, lines: 0),
            K.Text(message, 13, fg: Th.SecondaryB, wrap: true, lines: 0),
            buttons.Margin(0, 8, 0, 0));
        content.Margin = new Thickness(20, 18);
        var sheet = Present(content, 380)!;
        var result = false;
        okB.Click += (_, _) => { result = true; sheet.Close(); };
        if (cancelB != null) cancelB.Click += (_, _) => sheet.Close();
        sheet.Closed += () => tcs.TrySetResult(result);
        Dispatcher.UIThread.Post(() => okB.Focus(), DispatcherPriority.Loaded);
        return tcs.Task;
    }

    /// A one-line text question ("Zmień nazwę czatu"). Null when cancelled.
    public static Task<string?> Prompt(string title, string placeholder, string initial, string ok)
    {
        var tcs = new TaskCompletionSource<string?>();
        if (Host == null) { tcs.SetResult(null); return tcs.Task; }
        var box = new TextBox { Text = initial, Watermark = placeholder };
        var okB = PrimaryButton(ok);
        okB.IsDefault = true;
        var cancelB = SecondaryButton(Loc.T("Anuluj"));
        cancelB.IsCancel = true;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Children = { cancelB, okB } };
        var content = K.V(12, K.Text(title, 15, FontWeight.Bold), box, buttons.Margin(0, 4, 0, 0));
        content.Margin = new Thickness(20, 18);
        var sheet = Present(content, 360)!;
        string? result = null;
        okB.Click += (_, _) => { result = box.Text?.Trim(); sheet.Close(); };
        cancelB.Click += (_, _) => sheet.Close();
        sheet.Closed += () => tcs.TrySetResult(string.IsNullOrEmpty(result) ? null : result);
        Dispatcher.UIThread.Post(() => { box.Focus(); box.SelectAll(); }, DispatcherPriority.Loaded);
        return tcs.Task;
    }

    /// Asks before something that can't be undone. True when the user confirmed.
    public static Task<bool> ConfirmDestructive(string title, string message, string button) =>
        Ask(title, message, button, Loc.T("Anuluj"), true);

    public static Task<bool> Confirm(string title, string message, string button) =>
        Ask(title, message, button, Loc.T("Anuluj"), false);

    public static Task ShowError(string title, Exception e) =>
        Ask(title, Loc.T(e.Message), "OK", null, false);

    public static Task ShowMessage(string title, string message) => Ask(title, message, "OK", null, false);

    public static async Task<string?> PickImage(string title)
    {
        var files = await PickFiles(title, false, [FilePickerFileTypes.ImageAll]);
        return files.FirstOrDefault();
    }

    public static async Task<List<string>> PickFiles(string title, bool multiple, IReadOnlyList<FilePickerFileType>? types = null)
    {
        if (Top == null) return new();
        var res = await Top.StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions { Title = title, AllowMultiple = multiple, FileTypeFilter = types });
        return res.Select(f => f.TryGetLocalPath()).OfType<string>().ToList();
    }

    public static async Task<string?> SaveFile(string title, string suggestedName)
    {
        if (Top == null) return null;
        var res = await Top.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions { Title = title, SuggestedFileName = suggestedName });
        return res?.TryGetLocalPath();
    }
}

/// Small frame-driven animations (the layout tweens and pop-ins SwiftUI did with .animation).
public static class Anim
{
    public static double EaseOut(double t) => 1 - Math.Pow(1 - t, 3);
    public static double EaseInOut(double t) => t < 0.5 ? 4 * t * t * t : 1 - Math.Pow(-2 * t + 2, 3) / 2;
    /// a light spring that overshoots a little, like SwiftUI's default .spring
    public static double Spring(double t) => t >= 1 ? 1 : 1 - Math.Exp(-6 * t) * Math.Cos(9 * t);

    /// calls `step` with 0…1 each frame for `ms`, then `done`; dispose to stop early
    public static IDisposable Run(double ms, Action<double> step, Action? done = null)
    {
        var start = DateTime.Now;
        var timer = new DispatcherTimer(DispatcherPriority.Render) { Interval = TimeSpan.FromMilliseconds(1000.0 / 120) };
        timer.Tick += (_, _) =>
        {
            var t = Math.Min(1, (DateTime.Now - start).TotalMilliseconds / ms);
            step(t);
            if (t >= 1) { timer.Stop(); done?.Invoke(); }
        };
        step(0);
        timer.Start();
        return new Stopper(() => timer.Stop());
    }

    sealed class Stopper(Action a) : IDisposable { public void Dispose() => a(); }
}
