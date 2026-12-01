using Avalonia.Controls;
using Avalonia.Threading;

namespace Messenger.UI;

/// Records a voice message (AAC in .m4a) with live levels. Windows: WASAPI capture encoded by Media Foundation.
public sealed partial class VoiceRecorder
{
    public bool IsRecording { get; private set; }
    public string? Error { get; set; }
    public double Elapsed => IsRecording ? (DateTime.Now - _start).TotalSeconds : 0;
    public List<float> Levels { get; } = new();
    public event Action? Changed;
    DateTime _start;
    DispatcherTimer? _tick;
    readonly List<float> _waveform = new();

    public async Task Start()
    {
        if (IsRecording) return;
        Error = null;
        Levels.Clear();
        _waveform.Clear();
        try
        {
            await StartPlatform();
            IsRecording = true;
            _start = DateTime.Now;
            _tick = new DispatcherTimer(TimeSpan.FromMilliseconds(80), DispatcherPriority.Normal, (_, _) => Changed?.Invoke());
            _tick.Start();
        }
        catch (Exception e) { Error = e.Message; }
        Changed?.Invoke();
    }

    /// called from the capture thread with the loudness (0…1) of the latest chunk
    void Level(float v)
    {
        lock (Levels)
        {
            Levels.Add(v);
            if (Levels.Count > 400) Levels.RemoveAt(0);
            _waveform.Add(v);
        }
    }

    public void Cancel()
    {
        if (!IsRecording) return;
        var path = StopPlatform();
        IsRecording = false;
        _tick?.Stop();
        try { if (path != null) File.Delete(path); } catch { }
        Changed?.Invoke();
    }

    public VoiceClip? Finish()
    {
        if (!IsRecording) return null;
        var ms = (int)((DateTime.Now - _start).TotalMilliseconds);
        var path = StopPlatform();
        IsRecording = false;
        _tick?.Stop();
        Changed?.Invoke();
        if (path == null || ms < 600) return null;
        // 40 values for the waveform, like Messenger's voice clips
        List<double> wave;
        lock (Levels)
        {
            var n = Math.Max(1, _waveform.Count);
            wave = Enumerable.Range(0, 40).Select(i =>
            {
                var a = i * n / 40; var b = Math.Max(a + 1, (i + 1) * n / 40);
                var slice = _waveform.Skip(a).Take(b - a).DefaultIfEmpty(0);
                return Math.Round((double)slice.Max(), 3);
            }).ToList();
        }
        return new VoiceClip(path, ms, wave);
    }

#if !WINDOWS
    Task StartPlatform() => throw new Exception(Loc.T("Nagrywanie wiadomości głosowych działa tylko na Windowsie."));
    string? StopPlatform() => null;
    public static float[]? DecodeLevels(Uri url, int count) => null;
#endif
}

/// Takes a photo with the webcam. Windows: the camera through Media Foundation; elsewhere a file picker.
public static partial class CameraSheet
{
#if !WINDOWS
    public static async void Show(Action<string> onPhoto)
    {
        var p = await Dialogs.PickImage(Loc.T("Wybierz zdjęcie"));
        if (p != null) onPhoto(p);
    }
#endif
}

/// System notifications and the taskbar badge.
public static partial class Notifications
{
    public static void Post(string roomId, string roomName, string sender, bool isDm, string preview)
    {
        if (!Prefs.NotifEnabled) return;
        var title = isDm || roomName.Length == 0 ? (sender.Length == 0 ? roomName : sender) : roomName;
        var subtitle = isDm || roomName.Length == 0 ? null : sender;
        var body = Prefs.NotifPreview ? Loc.T(preview) : Loc.T("Nowa wiadomość");
        PostPlatform(roomId, title, subtitle, body, Prefs.NotifSound);
    }

#if !WINDOWS
    static void PostPlatform(string roomId, string title, string? subtitle, string body, bool sound) =>
        Console.WriteLine($"[notification] {title} / {subtitle}: {body}");
    public static void SetBadge(Window w, int count) => w.Title = count > 0 ? $"({count}) Messenger" : "Messenger";
#endif
}
