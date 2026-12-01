using System.Diagnostics;
using System.Runtime.InteropServices;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using FluentIcons.Common;
using LibVLCSharp.Shared;
using SkiaSharp;

namespace Messenger.UI;

/// LibVLC, loaded once: plays voice messages (sped up without the chipmunk voice) and videos.
public static class Vlc
{
    static LibVLC? _lib;
    static bool _failed;

    public static LibVLC? Lib
    {
        get
        {
            if (_lib != null || _failed) return _lib;
            try
            {
                if (OperatingSystem.IsMacOS() && Directory.Exists("/Applications/VLC.app/Contents/MacOS/lib"))
                    LibVLCSharp.Shared.Core.Initialize("/Applications/VLC.app/Contents/MacOS/lib");
                else LibVLCSharp.Shared.Core.Initialize();
                _lib = new LibVLC("--quiet", "--no-video-title-show", "--audio-time-stretch");
            }
            catch { _failed = true; }
            return _lib;
        }
    }
}

/// An animated GIF, decoded frame by frame (all frames kept, at most 60).
public sealed class AnimatedImage : Control
{
    readonly string? _path;
    List<(Bitmap Frame, int Ms)>? _frames;
    int _index;
    DispatcherTimer? _timer;
    public Stretch Stretch { get; set; } = Stretch.Uniform;
    static readonly Dictionary<string, Task<List<(Bitmap, int)>?>> Cache = new();

    public AnimatedImage(string? pathOrUrl)
    {
        _path = pathOrUrl;
        ClipToBounds = true;
        AttachedToVisualTree += (_, _) => _ = Load();
        DetachedFromVisualTree += (_, _) => _timer?.Stop();
    }

    async Task Load()
    {
        if (_frames != null) { Start(); return; }
        var url = _path != null && _path.StartsWith("http") ? new Uri(_path) : Engine.Shared.MediaUrl(_path);
        if (url == null) return;
        Task<List<(Bitmap, int)>?> t;
        lock (Cache)
        {
            if (!Cache.TryGetValue(url.ToString(), out t!))
            {
                t = Task.Run(async () =>
                {
                    try { return Decode(await Engine.Http.GetByteArrayAsync(url)); } catch { return null; }
                });
                Cache[url.ToString()] = t;
                if (Cache.Count > 40) Cache.Remove(Cache.Keys.First());
            }
        }
        var frames = await t;
        if (frames == null || frames.Count == 0) return;
        _frames = frames;
        InvalidateVisual();
        Start();
    }

    void Start()
    {
        if (_frames == null || _frames.Count < 2) return;
        _timer ??= new DispatcherTimer(DispatcherPriority.Render);
        _timer.Tick -= Tick;
        _timer.Tick += Tick;
        _timer.Interval = TimeSpan.FromMilliseconds(Math.Max(20, _frames[_index].Ms));
        _timer.Start();
    }

    void Tick(object? s, EventArgs e)
    {
        if (_frames == null) return;
        _index = (_index + 1) % _frames.Count;
        _timer!.Interval = TimeSpan.FromMilliseconds(Math.Max(20, _frames[_index].Ms));
        InvalidateVisual();
    }

    static List<(Bitmap, int)>? Decode(byte[] data)
    {
        using var codec = SKCodec.Create(new SKMemoryStream(data));
        if (codec == null) return null;
        var info = new SKImageInfo(codec.Info.Width, codec.Info.Height, SKColorType.Bgra8888, SKAlphaType.Premul);
        var count = Math.Min(Math.Max(codec.FrameCount, 1), 60);
        var frames = codec.FrameInfo;
        var list = new List<(Bitmap, int)>();
        var bitmaps = new SKBitmap[count];
        for (var i = 0; i < count; i++)
        {
            var bmp = new SKBitmap(info);
            var prior = i < frames.Length ? frames[i].RequiredFrame : -1;
            if (prior >= 0 && prior < i && bitmaps[prior] != null) bitmaps[prior].CopyTo(bmp);
            var opts = new SKCodecOptions(i, prior >= 0 && prior < i ? prior : -1);
            codec.GetPixels(info, bmp.GetPixels(), opts);
            bitmaps[i] = bmp;
            var wb = new WriteableBitmap(new PixelSize(info.Width, info.Height), new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
            using (var fb = wb.Lock())
            {
                for (var y = 0; y < info.Height; y++)
                    unsafe
                    {
                        Buffer.MemoryCopy((void*)(bmp.GetPixels() + y * bmp.RowBytes), (void*)(fb.Address + y * fb.RowBytes), fb.RowBytes, Math.Min(fb.RowBytes, bmp.RowBytes));
                    }
            }
            list.Add((wb, i < frames.Length ? (frames[i].Duration > 0 ? frames[i].Duration : 100) : 100));
        }
        foreach (var b in bitmaps) b?.Dispose();
        return list;
    }

    public override void Render(DrawingContext ctx)
    {
        if (_frames == null || _frames.Count == 0) { ctx.FillRectangle(Palette.SecondaryFill(Th.Dark, 0.12).Brush(), new Rect(Bounds.Size)); return; }
        var f = _frames[_index].Frame;
        var src = new Rect(f.Size);
        var dst = new Rect(Bounds.Size);
        var scale = Stretch == Stretch.UniformToFill ? Math.Max(dst.Width / src.Width, dst.Height / src.Height) : Math.Min(dst.Width / src.Width, dst.Height / src.Height);
        var w = src.Width * scale; var h = src.Height * scale;
        ctx.DrawImage(f, src, new Rect((dst.Width - w) / 2, (dst.Height - h) / 2, w, h));
    }
}

/// A video in the chat: the poster frame with a play button; plays inline (GIF videos loop silently on their own).
public sealed class VideoView : Panel
{
    readonly MediaInfo _media;
    readonly bool _loop;
    readonly Image _frame = new() { Stretch = Stretch.UniformToFill };
    readonly Border _play;
    LibVLCSharp.Shared.MediaPlayer? _player;
    WriteableBitmap? _bitmap;
    IntPtr _buffer;
    uint _w, _h, _pitch;
    readonly object _lock = new();
    bool _framePending;

    public VideoView(MediaInfo media, bool loopMuted)
    {
        _media = media;
        _loop = loopMuted;
        Background = Brushes.Black;
        Children.Add(new RemoteImage(media.Thumb, 340) { Background = null });
        Children.Add(_frame);
        _play = new Border
        {
            Width = 48, Height = 48, CornerRadius = new CornerRadius(24), Background = new SolidColorBrush(Colors.Black, 0.5),
            Child = K.Icon(Symbol.Play, 22, Brushes.White, filled: true).Center(), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
            IsVisible = !loopMuted, IsHitTestVisible = false,
        };
        Children.Add(_play);
        Cursor = new Cursor(StandardCursorType.Hand);
        this.OnTap(Toggle);
        ContextRequested += (_, _) =>
        {
            if (Engine.Shared.MediaUrl(_media.Url) is not { } url) return;
            var m = new ContextMenu();
            var open = new MenuItem { Header = Loc.T("Otwórz w odtwarzaczu") };
            open.Click += (_, _) => _ = Clipboard.OpenExternally(url, _media.Name ?? "film.mp4");
            m.Items.Add(open);
            var save = new MenuItem { Header = Loc.T("Zapisz plik…") };
            save.Click += (_, _) => _ = Clipboard.SaveMedia(url, _media.Name ?? "film.mp4");
            m.Items.Add(save);
            ContextMenu = m;
        };
        AttachedToVisualTree += (_, _) => { if (_loop) Start(); };
        DetachedFromVisualTree += (_, _) => StopPlayer();
    }

    void Toggle()
    {
        if (_loop) { AppModel.Shared.ViewerImage = null; return; }
        if (_player == null) { Start(); return; }
        if (_player.IsPlaying) { _player.Pause(); _play.IsVisible = true; }
        else { _player.Play(); _play.IsVisible = false; }
    }

    void Start()
    {
        if (Vlc.Lib is not { } lib || Engine.Shared.MediaUrl(_media.Url) is not { } url)
        {
            if (!_loop && Engine.Shared.MediaUrl(_media.Url) is { } u) _ = Clipboard.OpenExternally(u, _media.Name ?? "film.mp4");
            return;
        }
        var media = new Media(lib, url);
        if (_loop) { media.AddOption(":input-repeat=65535"); media.AddOption(":no-audio"); }
        _player = new LibVLCSharp.Shared.MediaPlayer(media) { Mute = _loop };
        _player.SetVideoFormatCallbacks(Format, Cleanup);
        _player.SetVideoCallbacks(LockFrame, null, Display);
        _player.EndReached += (_, _) => Dispatcher.UIThread.Post(() =>
        {
            if (_loop) return;
            _play.IsVisible = true;
            var p = _player;
            _player = null;
            ThreadPool.QueueUserWorkItem(_ => p?.Dispose());
        });
        _player.Play();
        _play.IsVisible = false;
    }

    uint Format(ref IntPtr opaque, IntPtr chroma, ref uint width, ref uint height, ref uint pitches, ref uint lines)
    {
        // scale big videos down to what the bubble shows
        var max = 680.0;
        if (width > max || height > max)
        {
            var s = max / Math.Max(width, height);
            width = (uint)(width * s) & ~1u; height = (uint)(height * s) & ~1u;
        }
        Marshal.Copy("RV32"u8.ToArray(), 0, chroma, 4);
        _w = width; _h = height;
        _pitch = width * 4;
        pitches = _pitch;
        lines = height;
        lock (_lock)
        {
            if (_buffer != IntPtr.Zero) Marshal.FreeHGlobal(_buffer);
            _buffer = Marshal.AllocHGlobal((int)(_pitch * _h));
        }
        return 1;
    }

    void Cleanup(ref IntPtr opaque) { }

    IntPtr LockFrame(IntPtr opaque, IntPtr planes)
    {
        Monitor.Enter(_lock);
        Marshal.WriteIntPtr(planes, _buffer);
        return IntPtr.Zero;
    }

    void Display(IntPtr opaque, IntPtr picture)
    {
        Monitor.Exit(_lock);
        if (_framePending) return;
        _framePending = true;
        Dispatcher.UIThread.Post(CopyFrame, DispatcherPriority.Render);
    }

    void CopyFrame()
    {
        _framePending = false;
        lock (_lock)
        {
            if (_buffer == IntPtr.Zero || _w == 0) return;
            if (_bitmap == null || _bitmap.PixelSize.Width != _w || _bitmap.PixelSize.Height != _h)
                _bitmap = new WriteableBitmap(new PixelSize((int)_w, (int)_h), new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Opaque);
            using var fb = _bitmap.Lock();
            unsafe
            {
                for (var y = 0; y < _h; y++)
                    Buffer.MemoryCopy((void*)(_buffer + (int)(y * _pitch)), (void*)(fb.Address + y * fb.RowBytes), fb.RowBytes, Math.Min(fb.RowBytes, (int)_pitch));
            }
        }
        _frame.Source = _bitmap;
        _frame.InvalidateVisual();
    }

    void StopPlayer()
    {
        var p = _player;
        _player = null;
        if (p != null) ThreadPool.QueueUserWorkItem(_ => { try { p.Stop(); p.Dispose(); } catch { } });
    }
}

/// Plays one voice message at a time: play / pause / resume, seeking, and 1× / 1.5× / 2× like the phone.
public sealed class AudioPlayback : Observable
{
    public static readonly AudioPlayback Shared = new();
    LibVLCSharp.Shared.MediaPlayer? _player;
    Uri? _playing;
    public Uri? PlayingUrl { get => _playing; private set => Set(ref _playing, value); }
    bool _isPlaying;
    public bool IsPlaying { get => _isPlaying; private set => Set(ref _isPlaying, value); }
    double _progress, _elapsed;
    public double Progress { get => _progress; private set => Set(ref _progress, value); }
    public double Elapsed { get => _elapsed; private set => Set(ref _elapsed, value); }
    float _rate = 1;
    public float Rate { get => _rate; private set => Set(ref _rate, value); }
    DispatcherTimer? _timer;
    Process? _fallback;

    public void Toggle(Uri url)
    {
        if (PlayingUrl == url && _player != null)
        {
            if (IsPlaying) { _player.SetPause(true); IsPlaying = false; }
            else { _player.SetPause(false); IsPlaying = true; }
            return;
        }
        Start(url, 0);
    }

    /// 1× → 1.5× → 2× → 1×
    public void CycleRate()
    {
        Rate = Rate == 1 ? 1.5f : Rate == 1.5f ? 2 : 1;
        _player?.SetRate(Rate);
    }

    public void Seek(Uri url, double fraction)
    {
        var f = Math.Clamp(fraction, 0, 1);
        if (PlayingUrl != url || _player == null) { Start(url, f); return; }
        _player.Position = (float)f;
        Progress = f;
    }

    void Start(Uri url, double fraction)
    {
        Stop();
        PlayingUrl = url;
        IsPlaying = true;
        if (Vlc.Lib is not { } lib)
        {
            // no LibVLC: at least play it (no seeking or speed) with the system's player
            if (OperatingSystem.IsMacOS())
                _ = Task.Run(async () =>
                {
                    var tmp = Path.Combine(Path.GetTempPath(), "mx-voice.m4a");
                    await File.WriteAllBytesAsync(tmp, await Engine.Http.GetByteArrayAsync(url));
                    _fallback = Process.Start("afplay", $"\"{tmp}\"");
                    await _fallback.WaitForExitAsync();
                    Ui.Post(Stop);
                });
            return;
        }
        var media = new Media(lib, url);
        _player = new LibVLCSharp.Shared.MediaPlayer(media);
        _player.EndReached += (_, _) => Ui.Post(Stop);
        _player.Play();
        _player.SetRate(Rate);
        if (fraction > 0) _player.Position = (float)fraction;
        _timer = new DispatcherTimer(TimeSpan.FromMilliseconds(50), DispatcherPriority.Render, (_, _) =>
        {
            if (_player == null) return;
            var len = _player.Length / 1000.0;
            if (len <= 0) return;
            Progress = Math.Clamp(_player.Position, 0, 1);
            Elapsed = Progress * len;
        });
        _timer.Start();
    }

    public void Stop()
    {
        _timer?.Stop();
        _timer = null;
        var p = _player;
        _player = null;
        if (p != null) ThreadPool.QueueUserWorkItem(_ => { try { p.Stop(); p.Dispose(); } catch { } });
        try { _fallback?.Kill(); } catch { }
        _fallback = null;
        PlayingUrl = null;
        IsPlaying = false;
        Progress = 0;
        Elapsed = 0;
    }
}

/// Loudness bars for a voice message (steady-looking ones when the audio can't be decoded here).
public static class Waveforms
{
    static readonly Dictionary<string, float[]> Cache = new();

    public static float[] Bars(string key, int count)
    {
        if (Cache.TryGetValue(key, out var c)) return c;
        var seed = (ulong)(uint)key.GetHashCode() | 1;
        var bars = new float[count];
        for (var i = 0; i < count; i++)
        {
            seed = seed * 6364136223846793005 + 1442695040888963407;
            bars[i] = 0.25f + (seed >> 40 & 0xFFFF) / 65535f * 0.75f;
        }
        return bars;
    }

    public static async Task<float[]?> Compute(Uri url, int count)
    {
        if (Cache.TryGetValue(url.ToString(), out var c)) return c;
        var v = await Task.Run(() => VoiceRecorder.DecodeLevels(url, count));
        if (v != null) Cache[url.ToString()] = v;
        return v;
    }
}

/// A voice message: round play button, waveform (click to jump), speed and the time left.
public sealed class VoiceMessageView : Border
{
    const int BarCount = 30;
    readonly Uri? _url;
    readonly MediaInfo _media;
    readonly bool _fromMe;
    readonly ChatTheme _theme;
    float[] _bars;
    readonly Wave _wave;
    readonly Border _playButton = new() { Width = 32, Height = 32, CornerRadius = new CornerRadius(16), Cursor = new Cursor(StandardCursorType.Hand) };
    readonly Border _rate = new() { Height = 20, CornerRadius = new CornerRadius(10), Padding = new Thickness(7, 0), Cursor = new Cursor(StandardCursorType.Hand), IsVisible = false };
    readonly TextBlock _rateText;
    readonly TextBlock _time;
    IDisposable? _sub;

    public VoiceMessageView(MediaInfo media, bool fromMe, Color background, ChatTheme theme)
    {
        _media = media; _fromMe = fromMe; _theme = theme;
        _url = Engine.Shared.MediaUrl(media.Url);
        var fg = (fromMe ? theme.OutgoingText : theme.IncomingTextColor).Brush();
        _bars = Waveforms.Bars(media.Url, BarCount);
        _wave = new Wave(this) { Width = BarCount * 4.5, Height = 26, Fg = fg };
        _rateText = K.Text("1x", 11, FontWeight.Bold, fg);
        _rate.Child = _rateText.VCenter();
        _rate.Background = (fromMe ? theme.OutgoingText : theme.IncomingTextColor).WithAlpha(0.2).Brush();
        ToolTip.SetTip(_rate, Loc.T("Prędkość odtwarzania"));
        _rate.OnTap(() => AudioPlayback.Shared.CycleRate());
        _time = K.Text("", 12.5, fg: fg);
        _time.MinWidth = 30;
        _time.TextAlignment = TextAlignment.Right;
        _playButton.Background = (fromMe ? theme.OutgoingText : theme.Accent).Brush();
        _playButton.OnTap(() => { if (_url != null) AudioPlayback.Shared.Toggle(_url); });
        var row = K.H(10, _playButton.VCenter(), _wave.VCenter(), K.H(6, _rate.VCenter(), _time.VCenter()).VCenter());
        Child = row;
        Padding = new Thickness(6, 6, 12, 6);
        CornerRadius = new CornerRadius(22);
        if (fromMe) { var g = new GradientFill(theme.Colors) { CornerRadius = new CornerRadius(22) }; Background = g.Background; }
        else Background = background.Brush();
        AttachedToVisualTree += (_, _) =>
        {
            _sub = AudioPlayback.Shared.Watch(Update);
            Update();
            if (_url != null) _ = Waveforms.Compute(_url, BarCount).ContinueWith(t => Ui.Post(() => { if (t.Result != null) { _bars = t.Result; _wave.InvalidateVisual(); } }));
        };
        DetachedFromVisualTree += (_, _) => _sub?.Dispose();
    }

    bool Active => _url != null && AudioPlayback.Shared.PlayingUrl == _url;
    double Duration => (_media.DurationMs ?? 0) / 1000.0;

    void Update()
    {
        var pb = AudioPlayback.Shared;
        var playing = Active && pb.IsPlaying;
        var glyph = (_fromMe ? (_theme.Colors.FirstOrDefault()) : Colors.White).Brush();
        _playButton.Child = K.Icon(playing ? Symbol.Pause : Symbol.Play, 15, glyph, filled: true).Center();
        ToolTip.SetTip(_playButton, Loc.T(playing ? "Wstrzymaj" : "Odtwórz"));
        if (_rate.IsVisible != Active)
        {
            _rate.IsVisible = Active;
            if (Active)
            {
                _rate.RenderTransformOrigin = RelativePoint.Center;
                Anim.Run(300, t => { var s = 0.6 + 0.4 * Anim.Spring(t); _rate.RenderTransform = new ScaleTransform(s, s); _rate.Opacity = t; });
            }
        }
        _rateText.Text = pb.Rate == 1.5f ? Loc.T("1,5x") : pb.Rate == 2 ? "2x" : "1x";
        var secs = Active ? Math.Max(Duration - pb.Elapsed, 0) : Duration;
        _time.Text = secs > 0 ? $"{(int)Math.Round(secs) / 60}:{(int)Math.Round(secs) % 60:00}" : "";
        _wave.InvalidateVisual();
    }

    sealed class Wave(VoiceMessageView owner) : Control
    {
        public IBrush Fg = Brushes.White;

        protected override void OnPointerReleased(Avalonia.Input.PointerReleasedEventArgs e)
        {
            // a click on the wave jumps there
            if (owner._url != null) AudioPlayback.Shared.Seek(owner._url, e.GetPosition(this).X / Math.Max(1, Bounds.Width));
            e.Handled = true;
        }

        public override void Render(DrawingContext ctx)
        {
            ctx.FillRectangle(Brushes.Transparent, new Rect(Bounds.Size));
            var bars = owner._bars;
            var progress = owner.Active ? AudioPlayback.Shared.Progress : 0;
            var step = Bounds.Width / bars.Length;
            var color = (Fg as ISolidColorBrush)?.Color ?? Colors.White;
            for (var i = 0; i < bars.Length; i++)
            {
                var played = (i + 0.5) / bars.Length <= progress;
                var h = Math.Max(3, Bounds.Height * bars[i]);
                var b = new SolidColorBrush(color, played || progress == 0 ? 1 : 0.4);
                ctx.DrawRectangle(b, null, new RoundedRect(new Rect(i * step + (step - 2.5) / 2, (Bounds.Height - h) / 2, 2.5, h), 1.25));
            }
        }
    }
}

/// An attached file: icon, name and size; a click saves it to Downloads and shows it.
public sealed class FileBubble : Border
{
    public FileBubble(MediaInfo media, bool fromMe, Color background, ChatTheme theme)
    {
        var fg = (fromMe ? theme.OutgoingText : theme.IncomingTextColor).Brush();
        var texts = K.V(1, K.Text(media.Name ?? Loc.T("Plik"), 13.5, FontWeight.SemiBold, fg));
        if (media.Size is > 0 and var size) texts.Children.Add(K.Text(FormatSize(size), 11, fg: fg).With(t => t.Opacity = 0.8));
        Child = K.H(10, K.Icon(Symbol.Document, 24, fg, filled: true).VCenter(), texts.VCenter());
        Padding = new Thickness(12, 9);
        CornerRadius = new CornerRadius(18);
        Background = fromMe ? new GradientFill(theme.Colors).Background : background.Brush();
        Cursor = new Cursor(StandardCursorType.Hand);
        this.OnTap(() => _ = Open(media));
    }

    public static string FormatSize(long bytes)
    {
        string[] units = ["B", "KB", "MB", "GB"];
        double v = bytes; var u = 0;
        while (v >= 1000 && u < units.Length - 1) { v /= 1000; u++; }
        return u == 0 ? $"{bytes} B" : $"{v:0.#} {units[u]}";
    }

    static async Task Open(MediaInfo media)
    {
        if (Engine.Shared.MediaUrl(media.Url) is not { } url) return;
        try
        {
            var data = await Engine.Http.GetByteArrayAsync(url);
            var downloads = OperatingSystem.IsWindows()
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads")
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");
            Directory.CreateDirectory(downloads);
            var name = media.Name ?? "plik";
            var dest = Path.Combine(downloads, name);
            for (var n = 1; File.Exists(dest); n++)
                dest = Path.Combine(downloads, $"{Path.GetFileNameWithoutExtension(name)} ({n}){Path.GetExtension(name)}");
            await File.WriteAllBytesAsync(dest, data);
            Clipboard.Reveal(dest);
        }
        catch (Exception e) { await Dialogs.ShowError(Loc.T("Nie udało się pobrać pliku"), e); }
    }
}

/// Clipboard and file helpers.
public static class Clipboard
{
    static Avalonia.Input.Platform.IClipboard? Board => Dialogs.Top?.Clipboard;

    public static async Task CopyText(string text)
    {
        if (Board is { } b) await Avalonia.Input.Platform.ClipboardExtensions.SetTextAsync(b, text);
    }

    public static async Task CopyImage(Uri url)
    {
        try
        {
            var data = await Engine.Http.GetByteArrayAsync(url);
            using var ms = new MemoryStream(data);
            var bmp = new Bitmap(ms);
            if (Board is { } b) await Avalonia.Input.Platform.ClipboardExtensions.SetBitmapAsync(b, bmp);
        }
        catch { }
    }

    public static async Task SaveMedia(Uri url, string name)
    {
        var dest = await Dialogs.SaveFile(Loc.T("Zapisz plik…"), name);
        if (dest == null) return;
        try { await File.WriteAllBytesAsync(dest, await Engine.Http.GetByteArrayAsync(url)); }
        catch (Exception e) { await Dialogs.ShowError(Loc.T("Nie udało się zapisać pliku"), e); }
    }

    public static async Task OpenExternally(Uri url, string name)
    {
        try
        {
            var dir = Path.Combine(Path.GetTempPath(), "messenger-open");
            Directory.CreateDirectory(dir);
            var path = Path.Combine(dir, Path.GetFileName(name));
            await File.WriteAllBytesAsync(path, await Engine.Http.GetByteArrayAsync(url));
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true });
        }
        catch { }
    }

    /// shows a file in Explorer (Finder on the Mac)
    public static void Reveal(string path)
    {
        try
        {
            if (OperatingSystem.IsWindows()) Process.Start("explorer.exe", $"/select,\"{path}\"");
            else if (OperatingSystem.IsMacOS()) Process.Start("open", $"-R \"{path}\"");
        }
        catch { }
    }

    /// Files copied in Explorer, or an image (a screenshot, an image copied from a browser) saved to a temp file.
    public static async Task<List<string>> ReadAttachments()
    {
        if (Board is not { } b) return new();
        try
        {
            if (await Avalonia.Input.Platform.ClipboardExtensions.TryGetFilesAsync(b) is { } files)
            {
                var paths = files.Select(f => f.TryGetLocalPath()).OfType<string>().Where(File.Exists).ToList();
                if (paths.Count > 0) return paths;
            }
            if (await Avalonia.Input.Platform.ClipboardExtensions.TryGetBitmapAsync(b) is { } bmp)
            {
                var dir = Path.Combine(Path.GetTempPath(), "messenger-paste");
                Directory.CreateDirectory(dir);
                var path = Path.Combine(dir, $"{Loc.T("Wklejony obraz")} {DateTime.Now:yyyy-MM-dd HH.mm.ss}-{Guid.NewGuid().ToString("N")[..4]}.png");
                bmp.Save(path);
                return [path];
            }
        }
        catch { }
        return new();
    }
}
