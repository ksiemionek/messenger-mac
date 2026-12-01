#if WINDOWS
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using Avalonia.Threading;
using FluentIcons.Common;
using Microsoft.Toolkit.Uwp.Notifications;
using Microsoft.Web.WebView2.Core;
using NAudio.CoreAudioApi;
using NAudio.MediaFoundation;
using NAudio.Wave;
using NAudio.Wave.SampleProviders;
using SkiaSharp;
using Windows.Graphics.Imaging;
using Windows.Media.Capture;
using Windows.Media.Capture.Frames;

namespace Messenger.UI;

static class Win32
{
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr CreateWindowEx(int exStyle, string className, string windowName, int style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);
    [DllImport("user32.dll")] public static extern bool DestroyWindow(IntPtr hwnd);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandle(string? name);
    [DllImport("user32.dll")] public static extern IntPtr CreateIconIndirect(ref IconInfo info);
    [DllImport("user32.dll")] public static extern bool DestroyIcon(IntPtr icon);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateBitmap(int w, int h, uint planes, uint bitsPerPixel, IntPtr bits);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr obj);

    [StructLayout(LayoutKind.Sequential)]
    public struct IconInfo { public bool IsIcon; public int X; public int Y; public IntPtr Mask; public IntPtr Color; }

    public const int WS_CHILD = 0x40000000, WS_VISIBLE = 0x10000000, WS_CLIPCHILDREN = 0x02000000;
}

// MARK: - login (WebView2)

public static partial class LoginBrowser
{
    static WebView2Host? _current;
    static string UserDataDir => Path.Combine(Engine.DataDir, "WebView2");

    /// Facebook's login page in WebView2, or null when the WebView2 runtime isn't installed.
    public static Control? Create(string userAgent, Action<Dictionary<string, string>> onCookies)
    {
        try { CoreWebView2Environment.GetAvailableBrowserVersionString(); }
        catch { return null; }
        return _current = new WebView2Host(userAgent, onCookies);
    }

    /// Forgets the Facebook session the login page kept (logging out, or "try again").
    public static async Task ClearWebsiteData()
    {
        if (_current?.Web is { } web)
        {
            try { await web.Profile.ClearBrowsingDataAsync(); } catch { }
            return;
        }
        try { if (Directory.Exists(UserDataDir)) Directory.Delete(UserDataDir, true); } catch { }
    }

    sealed class WebView2Host : NativeControlHost
    {
        readonly string _userAgent;
        readonly Action<Dictionary<string, string>> _onCookies;
        CoreWebView2Controller? _controller;
        IntPtr _hwnd;
        DispatcherTimer? _poll;
        bool _delivered;

        public CoreWebView2? Web => _controller?.CoreWebView2;

        public WebView2Host(string userAgent, Action<Dictionary<string, string>> onCookies)
        {
            _userAgent = userAgent;
            _onCookies = onCookies;
            SizeChanged += (_, _) => Resize();
        }

        protected override IPlatformHandle CreateNativeControlCore(IPlatformHandle parent)
        {
            _hwnd = Win32.CreateWindowEx(0, "Static", "", Win32.WS_CHILD | Win32.WS_VISIBLE | Win32.WS_CLIPCHILDREN,
                0, 0, 1, 1, parent.Handle, IntPtr.Zero, Win32.GetModuleHandle(null), IntPtr.Zero);
            _ = Init();
            return new PlatformHandle(_hwnd, "HWND");
        }

        protected override void DestroyNativeControlCore(IPlatformHandle control)
        {
            _poll?.Stop();
            _controller?.Close();
            _controller = null;
            if (_current == this) _current = null;
            Win32.DestroyWindow(control.Handle);
        }

        async Task Init()
        {
            try
            {
                var env = await CoreWebView2Environment.CreateAsync(null, UserDataDir);
                _controller = await env.CreateCoreWebView2ControllerAsync(_hwnd);
                var web = _controller.CoreWebView2;
                if (_userAgent.Length > 0) web.Settings.UserAgent = _userAgent;
                web.Settings.AreDevToolsEnabled = false;
                web.Settings.IsStatusBarEnabled = false;
                // links that open a new window (help pages and the like) go to the real browser
                web.NewWindowRequested += (_, e) => { e.Handled = true; K.OpenUrl(e.Uri); };
                web.NavigationCompleted += (_, _) => _ = CheckCookies();
                Resize();
                web.Navigate("https://www.facebook.com/login/");
                _poll = new DispatcherTimer(TimeSpan.FromSeconds(1), DispatcherPriority.Background, (_, _) => _ = CheckCookies());
                _poll.Start();
            }
            catch (Exception e)
            {
                AppModel.Shared.LoginError = e.Message;
            }
        }

        void Resize()
        {
            if (_controller == null) return;
            var scale = TopLevel.GetTopLevel(this)?.RenderScaling ?? 1;
            _controller.Bounds = new System.Drawing.Rectangle(0, 0, (int)Math.Ceiling(Bounds.Width * scale), (int)Math.Ceiling(Bounds.Height * scale));
        }

        /// c_user + xs (+ datr) set and the page past any checkpoint: the login finished.
        async Task CheckCookies()
        {
            if (_delivered || Web is not { } web) return;
            List<CoreWebView2Cookie> cookies;
            try { cookies = await web.CookieManager.GetCookiesAsync("https://www.facebook.com"); }
            catch { return; }
            var map = new Dictionary<string, string>();
            foreach (var c in cookies.Where(c => c.Domain.EndsWith("facebook.com"))) map[c.Name] = c.Value;
            if (_delivered || !map.ContainsKey("c_user") || !map.ContainsKey("xs") || !map.ContainsKey("datr")) return;
            var path = Uri.TryCreate(web.Source, UriKind.Absolute, out var u) ? u.AbsolutePath : "";
            if (path.StartsWith("/checkpoint") || path.StartsWith("/two_step") || path.StartsWith("/login")) return;
            _delivered = true;
            _poll?.Stop();
            _onCookies(map);
        }
    }
}

// MARK: - voice recording (WASAPI → AAC)

public sealed partial class VoiceRecorder
{
    WasapiCapture? _capture;
    WaveFileWriter? _writer;
    string? _wavPath;
    string? _outPath;
    readonly object _lock = new();

    Task StartPlatform()
    {
        var dir = Path.Combine(Path.GetTempPath(), "messenger-voice");
        Directory.CreateDirectory(dir);
        var id = Guid.NewGuid().ToString("N")[..6];
        _wavPath = Path.Combine(dir, $"rec-{id}.wav");
        _outPath = Path.Combine(dir, Loc.F("Wiadomość głosowa %@.m4a", id));
        MMDevice device;
        try { device = new MMDeviceEnumerator().GetDefaultAudioEndpoint(DataFlow.Capture, Role.Communications); }
        catch { throw new Exception(Loc.T("Nie znaleziono mikrofonu.")); }
        var capture = new WasapiCapture(device) { ShareMode = AudioClientShareMode.Shared };
        _writer = new WaveFileWriter(_wavPath, capture.WaveFormat);
        capture.DataAvailable += (_, e) =>
        {
            lock (_lock) _writer?.Write(e.Buffer, 0, e.BytesRecorded);
            Level(Loudness(e.Buffer, e.BytesRecorded, capture.WaveFormat));
        };
        try { capture.StartRecording(); }
        catch (Exception e)
        {
            // usually Windows' microphone privacy switch
            capture.Dispose();
            lock (_lock) { _writer?.Dispose(); _writer = null; }
            throw new Exception(Loc.T("Brak dostępu do mikrofonu. Włącz go w Ustawieniach → Prywatność i zabezpieczenia → Mikrofon.") + " (" + e.Message + ")");
        }
        _capture = capture;
        return Task.CompletedTask;
    }

    /// 0…1 from the chunk's RMS, on a -50…0 dB scale (what the Mac app showed from averagePower)
    static float Loudness(byte[] buffer, int bytes, WaveFormat f)
    {
        double sum = 0; var n = 0;
        if (f.Encoding == WaveFormatEncoding.IeeeFloat || (f.Encoding == WaveFormatEncoding.Extensible && f.BitsPerSample == 32))
        {
            for (var i = 0; i + 4 <= bytes; i += 4) { var s = BitConverter.ToSingle(buffer, i); sum += s * s; n++; }
        }
        else if (f.BitsPerSample == 16)
        {
            for (var i = 0; i + 2 <= bytes; i += 2) { var s = BitConverter.ToInt16(buffer, i) / 32768.0; sum += s * s; n++; }
        }
        if (n == 0) return 0;
        var db = 20 * Math.Log10(Math.Sqrt(sum / n) + 1e-9);
        return (float)Math.Clamp((db + 50) / 50, 0, 1);
    }

    string? StopPlatform()
    {
        var capture = _capture;
        _capture = null;
        try { capture?.StopRecording(); } catch { }
        capture?.Dispose();
        lock (_lock) { _writer?.Dispose(); _writer = null; }
        if (_wavPath == null || _outPath == null || !File.Exists(_wavPath)) return null;
        try
        {
            MediaFoundationApi.Startup();
            using var reader = new WaveFileReader(_wavPath);
            // AAC wants 16-bit PCM: one channel is plenty for a voice clip
            IWaveProvider pcm = new SampleToWaveProvider16(reader.ToSampleProvider().ToMono());
            if (pcm.WaveFormat.SampleRate is not (44100 or 48000))
                pcm = new SampleToWaveProvider16(new NAudio.Wave.SampleProviders.WdlResamplingSampleProvider(reader.ToSampleProvider().ToMono(), 48000));
            MediaFoundationEncoder.EncodeToAac(pcm, _outPath, 96000);
            return _outPath;
        }
        catch { return null; }
        finally { try { File.Delete(_wavPath); } catch { } }
    }

    /// The loudness of a voice clip in `count` slices, for the waveform of a received voice message.
    public static float[]? DecodeLevels(Uri url, int count)
    {
        string? tmp = null;
        try
        {
            var bytes = Engine.Http.GetByteArrayAsync(url).GetAwaiter().GetResult();
            tmp = Path.Combine(Path.GetTempPath(), "mx-wave-" + Guid.NewGuid().ToString("N") + ".m4a");
            File.WriteAllBytes(tmp, bytes);
            MediaFoundationApi.Startup();
            using var reader = new MediaFoundationReader(tmp);
            var samples = reader.ToSampleProvider().ToMono();
            var all = new List<float>();
            var buf = new float[4096];
            int got;
            while ((got = samples.Read(buf, 0, buf.Length)) > 0)
                for (var i = 0; i < got; i++) all.Add(Math.Abs(buf[i]));
            if (all.Count == 0) return null;
            var bars = new float[count];
            for (var i = 0; i < count; i++)
            {
                var a = i * all.Count / count; var b = Math.Max(a + 1, (i + 1) * all.Count / count);
                double sum = 0;
                for (var j = a; j < b && j < all.Count; j++) sum += all[j] * all[j];
                var db = 20 * Math.Log10(Math.Sqrt(sum / (b - a)) + 1e-9);
                bars[i] = (float)Math.Clamp((db + 50) / 50, 0.05, 1);
            }
            return bars;
        }
        catch { return null; }
        finally { if (tmp != null) try { File.Delete(tmp); } catch { } }
    }
}

// MARK: - notifications and the taskbar badge

public static partial class Notifications
{
    static bool _activationHooked;

    static void PostPlatform(string roomId, string title, string? subtitle, string body, bool sound)
    {
        HookActivation();
        try
        {
            var b = new ToastContentBuilder().AddArgument("room", roomId).AddText(title);
            if (!string.IsNullOrEmpty(subtitle)) b.AddText(subtitle);
            b.AddText(body);
            b.AddAudio(new ToastAudio { Silent = !sound });
            b.Show(t => { t.Tag = Math.Abs(roomId.GetHashCode()).ToString(); t.Group = "messages"; });
        }
        catch (Exception e) { Console.WriteLine("toast failed: " + e.Message); }
    }

    /// Clicking a notification opens its chat.
    static void HookActivation()
    {
        if (_activationHooked) return;
        _activationHooked = true;
        ToastNotificationManagerCompat.OnActivated += e =>
        {
            var args = ToastArguments.Parse(e.Argument);
            if (!args.TryGetValue("room", out var room)) return;
            Dispatcher.UIThread.Post(() =>
            {
                MainWindow.Current?.ShowFromTray();
                AppModel.Shared.SelectedRoomId = room;
            });
        };
    }

    /// Removes the chat's notifications once it's been read.
    public static void Clear(string roomId)
    {
        try { ToastNotificationManagerCompat.History.Remove(Math.Abs(roomId.GetHashCode()).ToString(), "messages"); } catch { }
    }

    static IntPtr _overlay;

    /// The unread count as a red badge over the taskbar button (and in the title).
    public static void SetBadge(Window w, int count)
    {
        w.Title = count > 0 ? $"({count}) Messenger" : "Messenger";
        if (w.TryGetPlatformHandle()?.Handle is not { } hwnd) return;
        try
        {
            var list = (ITaskbarList3)new TaskbarList();
            list.HrInit();
            var icon = count > 0 ? BadgeIcon(count > 99 ? "99+" : count.ToString()) : IntPtr.Zero;
            list.SetOverlayIcon(hwnd, icon, count > 0 ? Loc.F("%d nieprzeczytanych", count) : "");
            if (_overlay != IntPtr.Zero) Win32.DestroyIcon(_overlay);
            _overlay = icon;
        }
        catch { }
    }

    static IntPtr BadgeIcon(string text)
    {
        const int size = 32;
        var badge = new Border
        {
            Width = size, Height = size, CornerRadius = new CornerRadius(size / 2), Background = new SolidColorBrush(Color.FromRgb(0xF0, 0x28, 0x49)),
            Child = new TextBlock
            {
                Text = text, Foreground = Brushes.White, FontWeight = FontWeight.Bold, FontSize = text.Length > 2 ? 12 : text.Length > 1 ? 16 : 20,
                HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center, FontFamily = Th.Font,
            },
        };
        badge.Measure(new Size(size, size));
        badge.Arrange(new Rect(0, 0, size, size));
        using var rtb = new RenderTargetBitmap(new PixelSize(size, size));
        rtb.Render(badge);
        var stride = size * 4;
        var pixels = Marshal.AllocHGlobal(stride * size);
        try
        {
            rtb.CopyPixels(new PixelRect(0, 0, size, size), pixels, stride * size, stride);
            var color = Win32.CreateBitmap(size, size, 1, 32, pixels);
            var mask = Win32.CreateBitmap(size, size, 1, 1, IntPtr.Zero);
            var info = new Win32.IconInfo { IsIcon = true, Color = color, Mask = mask };
            var icon = Win32.CreateIconIndirect(ref info);
            Win32.DeleteObject(color);
            Win32.DeleteObject(mask);
            return icon;
        }
        finally { Marshal.FreeHGlobal(pixels); }
    }

    [ComImport, Guid("56FDF344-FD6D-11d0-958A-006097C9A090"), ClassInterface(ClassInterfaceType.None)]
    class TaskbarList { }

    [ComImport, Guid("ea1afb91-9e28-4b86-90e9-9e9f8a5eefaf"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ITaskbarList3
    {
        // ITaskbarList
        void HrInit();
        void AddTab(IntPtr hwnd);
        void DeleteTab(IntPtr hwnd);
        void ActivateTab(IntPtr hwnd);
        void SetActiveAlt(IntPtr hwnd);
        // ITaskbarList2
        void MarkFullscreenWindow(IntPtr hwnd, [MarshalAs(UnmanagedType.Bool)] bool fullscreen);
        // ITaskbarList3
        void SetProgressValue(IntPtr hwnd, ulong completed, ulong total);
        void SetProgressState(IntPtr hwnd, int flags);
        void RegisterTab(IntPtr tab, IntPtr mdi);
        void UnregisterTab(IntPtr tab);
        void SetTabOrder(IntPtr tab, IntPtr insertBefore);
        void SetTabActive(IntPtr tab, IntPtr mdi, uint reserved);
        void ThumbBarAddButtons(IntPtr hwnd, uint count, IntPtr buttons);
        void ThumbBarUpdateButtons(IntPtr hwnd, uint count, IntPtr buttons);
        void ThumbBarSetImageList(IntPtr hwnd, IntPtr imageList);
        void SetOverlayIcon(IntPtr hwnd, IntPtr icon, [MarshalAs(UnmanagedType.LPWStr)] string description);
        void SetThumbnailTooltip(IntPtr hwnd, [MarshalAs(UnmanagedType.LPWStr)] string tip);
        void SetThumbnailClip(IntPtr hwnd, IntPtr clip);
    }
}

// MARK: - camera

public static partial class CameraSheet
{
    public static void Show(Action<string> onPhoto)
    {
        var view = new CameraView(onPhoto);
        var sheet = Dialogs.Present(view, 560);
        if (sheet == null) return;
        view.Close = sheet.Close;
        sheet.Closed += view.Stop;
        _ = view.Start();
    }

    sealed class CameraView : DockPanel
    {
        readonly Action<string> _onPhoto;
        public Action? Close;
        MediaCapture? _capture;
        MediaFrameReader? _reader;
        WriteableBitmap? _frame;
        byte[]? _last;
        int _w, _h;
        bool _frozen, _stopped;
        readonly Image _preview = new() { Stretch = Stretch.UniformToFill, RenderTransformOrigin = RelativePoint.Center, RenderTransform = new ScaleTransform(-1, 1) };
        readonly TextBlock _error = K.Text("", 13, fg: new SolidColorBrush(Colors.White, 0.8), wrap: true, lines: 0);
        readonly StackPanel _buttons = K.H(8);

        public CameraView(Action<string> onPhoto)
        {
            _onPhoto = onPhoto;
            _error.TextAlignment = TextAlignment.Center;
            _error.Margin = new Thickness(30);
            _error.HorizontalAlignment = HorizontalAlignment.Center;
            _error.VerticalAlignment = VerticalAlignment.Center;
            var bar = new DockPanel { Margin = new Thickness(14, 10) };
            var cancel = Dialogs.SecondaryButton(Loc.T("Anuluj"));
            cancel.IsCancel = true;
            cancel.Click += (_, _) => Close?.Invoke();
            bar.Children.Add(cancel.Dock(Avalonia.Controls.Dock.Left));
            _buttons.HorizontalAlignment = HorizontalAlignment.Right;
            bar.Children.Add(_buttons);
            Children.Add(bar.Dock(Avalonia.Controls.Dock.Bottom));
            var stage = new Grid { Height = 420, Background = Brushes.Black, ClipToBounds = true };
            stage.Children.Add(_preview);
            stage.Children.Add(_error);
            stage.Children.Add(new Spinner(24) { Stroke = Brushes.White }.Center().With(s => s.Name = "spinner"));
            Children.Add(stage);
            ShowShutter();
        }

        void ShowShutter()
        {
            _buttons.Children.Clear();
            var shoot = Dialogs.PrimaryButton("");
            shoot.Content = K.Icon(Symbol.Camera, 16, Brushes.White, filled: true);
            shoot.MinWidth = 60;
            shoot.IsDefault = true;
            shoot.Click += (_, _) => Capture();
            _buttons.Children.Add(shoot);
        }

        void ShowReview()
        {
            _buttons.Children.Clear();
            var again = Dialogs.SecondaryButton(Loc.T("Zrób ponownie"));
            again.Click += (_, _) => { _frozen = false; ShowShutter(); };
            var use = Dialogs.PrimaryButton(Loc.T("Użyj zdjęcia"));
            use.IsDefault = true;
            use.Click += (_, _) => Save();
            _buttons.Children.Add(again);
            _buttons.Children.Add(use);
        }

        public async Task Start()
        {
            try
            {
                _capture = new MediaCapture();
                await _capture.InitializeAsync(new MediaCaptureInitializationSettings
                {
                    StreamingCaptureMode = StreamingCaptureMode.Video,
                    MemoryPreference = MediaCaptureMemoryPreference.Cpu,
                    SharingMode = MediaCaptureSharingMode.SharedReadOnly,
                });
                var source = _capture.FrameSources.Values.FirstOrDefault(s => s.Info.SourceKind == MediaFrameSourceKind.Color)
                    ?? throw new Exception(Loc.T("Nie znaleziono kamery."));
                _reader = await _capture.CreateFrameReaderAsync(source, Windows.Media.MediaProperties.MediaEncodingSubtypes.Bgra8);
                _reader.FrameArrived += OnFrame;
                await _reader.StartAsync();
            }
            catch (UnauthorizedAccessException)
            {
                Fail(Loc.T("Brak dostępu do kamery. Włącz go w Ustawieniach → Prywatność i zabezpieczenia → Kamera."));
            }
            catch (Exception e)
            {
                Fail(e.Message.Length > 0 ? e.Message : Loc.T("Nie znaleziono kamery."));
            }
        }

        void Fail(string message)
        {
            Dispatcher.UIThread.Post(() =>
            {
                _error.Text = message;
                HideSpinner();
                _buttons.Children.Clear();
            });
        }

        void HideSpinner()
        {
            foreach (var s in this.GetLogicalDescendantsOfType<Spinner>()) s.IsVisible = false;
        }

        void OnFrame(MediaFrameReader reader, MediaFrameArrivedEventArgs args)
        {
            if (_frozen || _stopped) return;
            using var frame = reader.TryAcquireLatestFrame();
            var sb = frame?.VideoMediaFrame?.SoftwareBitmap;
            if (sb == null) return;
            using var bgra = sb.BitmapPixelFormat == BitmapPixelFormat.Bgra8 && sb.BitmapAlphaMode != BitmapAlphaMode.Straight
                ? SoftwareBitmap.Copy(sb) : SoftwareBitmap.Convert(sb, BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied);
            var w = bgra.PixelWidth; var h = bgra.PixelHeight;
            var buffer = new Windows.Storage.Streams.Buffer((uint)(w * h * 4));
            bgra.CopyToBuffer(buffer);
            var bytes = buffer.ToArray();
            // the camera fills in alpha as 0 on some drivers: make it opaque
            for (var i = 3; i < bytes.Length; i += 4) bytes[i] = 255;
            Dispatcher.UIThread.Post(() =>
            {
                if (_frozen || _stopped) return;
                if (_frame == null || _w != w || _h != h)
                {
                    _frame = new WriteableBitmap(new PixelSize(w, h), new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Premul);
                    _w = w; _h = h;
                    HideSpinner();
                }
                using (var fb = _frame.Lock()) Marshal.Copy(bytes, 0, fb.Address, Math.Min(bytes.Length, fb.RowBytes * h));
                _last = bytes;
                _preview.Source = null;
                _preview.Source = _frame;
            });
        }

        void Capture()
        {
            if (_last == null) return;
            _frozen = true;
            ShowReview();
        }

        void Save()
        {
            if (_last == null) return;
            var dir = Path.Combine(Path.GetTempPath(), "messenger-camera");
            Directory.CreateDirectory(dir);
            var path = Path.Combine(dir, Loc.F("Zdjęcie %@.jpg", DateTime.Now.ToString("yyyy-MM-dd HH.mm.ss")));
            // mirrored like the preview, as the phone's front camera saves it
            using var bmp = new SKBitmap(new SKImageInfo(_w, _h, SKColorType.Bgra8888, SKAlphaType.Premul));
            Marshal.Copy(_last, 0, bmp.GetPixels(), Math.Min(_last.Length, _w * _h * 4));
            using var flipped = new SKBitmap(_w, _h);
            using (var canvas = new SKCanvas(flipped))
            {
                canvas.Scale(-1, 1, _w / 2f, 0);
                canvas.DrawBitmap(bmp, 0, 0);
            }
            using (var data = flipped.Encode(SKEncodedImageFormat.Jpeg, 90))
            using (var f = File.Create(path)) data.SaveTo(f);
            Close?.Invoke();
            _onPhoto(path);
        }

        public void Stop()
        {
            if (_stopped) return;
            _stopped = true;
            var reader = _reader; var capture = _capture;
            _reader = null; _capture = null;
            _ = Task.Run(async () =>
            {
                try { if (reader != null) { await reader.StopAsync(); reader.Dispose(); } } catch { }
                try { capture?.Dispose(); } catch { }
            });
        }
    }
}
#endif
