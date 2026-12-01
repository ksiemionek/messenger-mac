using System.Diagnostics;
using System.IO.Compression;
using System.Reflection;
using System.Text.Json.Nodes;

namespace Messenger.Core;

/// Checks GitHub Releases for a newer Windows build and, when asked, installs it: downloads the zip,
/// swaps the app's files once it has quit (a small script does that) and starts it again.
public sealed class Updater : Observable
{
    public static readonly Updater Shared = new();
    public const string Repo = "ksiemionek/messenger-mac";

    public sealed record Release(string Version, string Notes, Uri Zip, Uri Page);
    public enum UpdateState { Idle, Checking, Downloading, Installing, Failed }

    Release? _available;
    public Release? Available { get => _available; private set => Set(ref _available, value); }
    UpdateState _state;
    public UpdateState State { get => _state; private set => Set(ref _state, value); }
    public string? Error { get; private set; }
    public string? DismissedVersion { get => Prefs.DismissedUpdate; set { Prefs.DismissedUpdate = value; Raise(); } }
    System.Threading.Timer? _timer;

    public static string Current
    {
        get
        {
            var v = Assembly.GetExecutingAssembly().GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion ?? "0";
            var plus = v.IndexOf('+');
            return plus >= 0 ? v[..plus] : v;
        }
    }

    public void StartAutomaticChecks()
    {
        if (_timer != null) return;
        _timer = new System.Threading.Timer(_ =>
        {
            if (Prefs.AutoUpdateCheck) Ui.Post(() => _ = Check());
        }, null, TimeSpan.FromSeconds(5), TimeSpan.FromHours(6));
    }

    public async Task<bool> Check()
    {
        if (State is UpdateState.Downloading or UpdateState.Installing) return Available != null;
        State = UpdateState.Checking;
        try
        {
            using var req = new HttpRequestMessage(HttpMethod.Get, $"https://api.github.com/repos/{Repo}/releases/latest");
            req.Headers.Add("Accept", "application/vnd.github+json");
            req.Headers.Add("User-Agent", "Messenger-Windows");
            using var resp = await Engine.Http.SendAsync(req);
            if (!resp.IsSuccessStatusCode) return false;
            var obj = JsonNode.Parse(await resp.Content.ReadAsStringAsync());
            var tag = obj.Str("tag_name") ?? "";
            var version = tag.StartsWith('v') ? tag[1..] : tag;
            var zip = (obj?["assets"] as JsonArray)?.Select(a => a.Str("browser_download_url")).FirstOrDefault(u => u != null && u.EndsWith("-windows.zip", StringComparison.OrdinalIgnoreCase));
            if (zip == null || !IsNewer(version, Current)) { Available = null; return false; }
            Available = new Release(version, obj.Str("body") ?? "", new Uri(zip), new Uri(obj.Str("html_url") ?? $"https://github.com/{Repo}/releases"));
            return true;
        }
        catch { return false; }
        finally { if (State == UpdateState.Checking) State = UpdateState.Idle; }
    }

    public static bool IsNewer(string a, string b)
    {
        var pa = a.Split('.').Select(x => int.TryParse(x, out var n) ? n : 0).ToArray();
        var pb = b.Split('.').Select(x => int.TryParse(x, out var n) ? n : 0).ToArray();
        for (var i = 0; i < Math.Max(pa.Length, pb.Length); i++)
        {
            var x = i < pa.Length ? pa[i] : 0; var y = i < pb.Length ? pb[i] : 0;
            if (x != y) return x > y;
        }
        return false;
    }

    public async Task Install()
    {
        if (Available is not { } r || !OperatingSystem.IsWindows()) return;
        Error = null;
        State = UpdateState.Downloading;
        try
        {
            var tmp = Path.Combine(Path.GetTempPath(), "messenger-update-" + Guid.NewGuid().ToString("N")[..8]);
            Directory.CreateDirectory(tmp);
            var zipPath = Path.Combine(tmp, "update.zip");
            await using (var s = await Engine.Http.GetStreamAsync(r.Zip))
            await using (var f = File.Create(zipPath)) await s.CopyToAsync(f);
            State = UpdateState.Installing;
            var dir = Path.Combine(tmp, "new");
            await Task.Run(() => ZipFile.ExtractToDirectory(zipPath, dir));
            // the zip holds a "Messenger" folder; copy its contents over the app's own folder once the app quits
            var src = Directory.Exists(Path.Combine(dir, "Messenger")) ? Path.Combine(dir, "Messenger") : dir;
            var app = AppContext.BaseDirectory.TrimEnd('\\');
            var exe = Path.Combine(app, "Messenger.exe");
            var script = Path.Combine(tmp, "update.cmd");
            File.WriteAllText(script,
                "@echo off\r\n" +
                $":wait\r\ntasklist /FI \"PID eq {Environment.ProcessId}\" | find \"{Environment.ProcessId}\" >nul && (timeout /t 1 /nobreak >nul & goto wait)\r\n" +
                $"robocopy \"{src}\" \"{app}\" /E /NFL /NDL /NJH /NJS /R:5 /W:1 >nul\r\n" +
                $"start \"\" \"{exe}\"\r\n" +
                $"rd /s /q \"{tmp}\"\r\n");
            Process.Start(new ProcessStartInfo("cmd.exe", $"/c \"{script}\"") { CreateNoWindow = true, UseShellExecute = false, WindowStyle = ProcessWindowStyle.Hidden });
            Engine.Shared.Stop();
            Environment.Exit(0);
        }
        catch (Exception e)
        {
            Error = e.Message;
            State = UpdateState.Failed;
        }
    }
}
