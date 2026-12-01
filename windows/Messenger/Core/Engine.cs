using System.Diagnostics;
using System.Net.Http.Headers;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Messenger.Core;

/// Runs the bundled Go engine as a child process and talks to it over localhost HTTP + WebSocket,
/// exactly like the Mac app.
public sealed class Engine
{
    public static readonly Engine Shared = new();

    public Uri? BaseUrl { get; private set; }
    public readonly string Token = Guid.NewGuid().ToString("N") + Guid.NewGuid().ToString("N");
    Process? _process;
    TaskCompletionSource<Uri>? _ready;
    public event Action? Died;

    public static readonly HttpClient Http = new(new SocketsHttpHandler { PooledConnectionLifetime = TimeSpan.FromMinutes(5) })
    { Timeout = Timeout.InfiniteTimeSpan };

    public static string DataDir { get; } = MakeDataDir();

    static string MakeDataDir()
    {
        var dir = Environment.GetEnvironmentVariable("MX_DATA_DIR");
        if (string.IsNullOrEmpty(dir))
        {
            var baseDir = OperatingSystem.IsMacOS()
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Application Support")
                : Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            dir = Path.Combine(baseDir, OperatingSystem.IsWindows() ? "Messenger" : "local.messenger.windows");
        }
        Directory.CreateDirectory(dir);
        return dir;
    }

    string? EnginePath
    {
        get
        {
            var env = Environment.GetEnvironmentVariable("MX_ENGINE_PATH");
            if (!string.IsNullOrEmpty(env)) return env;
            var name = OperatingSystem.IsWindows() ? "messenger-engine.exe" : "messenger-engine";
            var p = Path.Combine(AppContext.BaseDirectory, name);
            return File.Exists(p) ? p : null;
        }
    }

    public async Task<Uri> Start()
    {
        if (BaseUrl != null) return BaseUrl;
        var path = EnginePath ?? throw new Exception(Loc.T("Nie znaleziono silnika (messenger-engine)"));
        var psi = new ProcessStartInfo(path)
        {
            RedirectStandardOutput = true,
            RedirectStandardInput = true,
            RedirectStandardError = true,
            UseShellExecute = false,
            CreateNoWindow = true,
        };
        psi.ArgumentList.Add("-data");
        psi.ArgumentList.Add(DataDir);
        psi.Environment["MX_ENGINE_TOKEN"] = Token;
        var p = new Process { StartInfo = psi, EnableRaisingEvents = true };
        _ready = new TaskCompletionSource<Uri>(TaskCreationOptions.RunContinuationsAsynchronously);
        p.OutputDataReceived += (_, e) =>
        {
            var line = e.Data;
            if (line == null || !line.StartsWith("READY ")) return;
            if (int.TryParse(line[6..].Trim(), out var port))
            {
                var url = new Uri($"http://127.0.0.1:{port}");
                BaseUrl = url;
                _ready?.TrySetResult(url);
            }
        };
        p.ErrorDataReceived += (_, _) => { };
        p.Exited += (_, _) =>
        {
            var code = SafeExit(p);
            _process = null;
            BaseUrl = null;
            _ready?.TrySetException(new Exception(Loc.F("Silnik zakończył działanie (kod %lld)", code)));
            Ui.Post(() => Died?.Invoke());
        };
        p.Start();
        p.BeginOutputReadLine();
        p.BeginErrorReadLine();
        _process = p;
        return await _ready.Task;
    }

    static int SafeExit(Process p) { try { return p.ExitCode; } catch { return -1; } }

    public void Stop()
    {
        try { _process?.StandardInput.Close(); } catch { }
        try { if (_process is { HasExited: false }) _process.Kill(); } catch { }
    }

    // MARK: - HTTP

    public Uri? Url(string path, IDictionary<string, string>? query = null)
    {
        if (BaseUrl == null) return null;
        // keep room IDs (with ! and :) safely encoded, segment by segment
        var encoded = string.Join("/", path.Split('/').Select(Uri.EscapeDataString));
        var sb = new StringBuilder(BaseUrl.ToString().TrimEnd('/')).Append(encoded);
        if (query is { Count: > 0 })
            sb.Append('?').Append(string.Join("&", query.Select(kv => Uri.EscapeDataString(kv.Key) + "=" + Uri.EscapeDataString(kv.Value))));
        return new Uri(sb.ToString());
    }

    /// URL for media paths returned by the engine (e.g. "/media/abc").
    public Uri? MediaUrl(string? path)
    {
        if (string.IsNullOrEmpty(path)) return null;
        if (path.StartsWith("https://")) return Uri.TryCreate(path, UriKind.Absolute, out var u) ? u : null;
        if (BaseUrl == null) return null;
        return new Uri(BaseUrl.ToString().TrimEnd('/') + path + "?token=" + Token);
    }

    public static readonly JsonSerializerOptions Json = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.SnakeCaseLower,
        PropertyNameCaseInsensitive = true,
    };

    public async Task<T> Request<T>(string method, string path, IDictionary<string, string>? query = null, object? body = null, double timeout = 30)
    {
        var u = Url(path, query) ?? throw new HttpRequestException("engine not running");
        using var req = new HttpRequestMessage(new HttpMethod(method), u);
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Token);
        if (body != null)
            req.Content = new StringContent(JsonSerializer.Serialize(body, Json), Encoding.UTF8, "application/json");
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(timeout));
        using var resp = await Http.SendAsync(req, cts.Token);
        var data = await resp.Content.ReadAsStringAsync(cts.Token);
        if ((int)resp.StatusCode >= 400)
        {
            string? msg = null;
            try { msg = JsonNode.Parse(data)?["error"]?.GetValue<string>(); } catch { }
            throw new EngineException(msg != null ? Loc.T(msg) : Loc.F("Błąd %lld", (int)resp.StatusCode), (int)resp.StatusCode);
        }
        if (typeof(T) == typeof(JsonNode)) return (T)(object)(JsonNode.Parse(string.IsNullOrWhiteSpace(data) ? "{}" : data) ?? new JsonObject());
        return JsonSerializer.Deserialize<T>(data, Json)!;
    }

    public Task<JsonNode> Post(string path, object? body = null, double timeout = 30)
        => Request<JsonNode>("POST", path, body: body ?? new Dictionary<string, object>(), timeout: timeout);

    public Task Upload(string roomId, string filePath, string? replyTo, Dictionary<string, string>? extra = null)
    {
        var fields = extra ?? new();
        if (replyTo != null) fields["reply_to"] = replyTo;
        return UploadFile($"/api/rooms/{roomId}/upload", filePath, fields);
    }

    /// Sends a file (and form fields) as multipart/form-data.
    public async Task UploadFile(string path, string filePath, Dictionary<string, string>? fields = null)
    {
        var u = Url(path);
        if (u == null) return;
        using var form = new MultipartFormDataContent("mx-" + Guid.NewGuid().ToString("N"));
        foreach (var (k, v) in fields ?? new()) form.Add(new StringContent(v), k);
        var file = new ByteArrayContent(await File.ReadAllBytesAsync(filePath));
        file.Headers.ContentType = new MediaTypeHeaderValue("application/octet-stream");
        form.Add(file, "file", Path.GetFileName(filePath));
        using var req = new HttpRequestMessage(HttpMethod.Post, u) { Content = form };
        req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", Token);
        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(300));
        using var resp = await Http.SendAsync(req, cts.Token);
        if ((int)resp.StatusCode >= 400)
        {
            var data = await resp.Content.ReadAsStringAsync();
            string? msg = null;
            try { msg = JsonNode.Parse(data)?["error"]?.GetValue<string>(); } catch { }
            throw new EngineException(msg != null ? Loc.T(msg) : Loc.T("Błąd wysyłania"), (int)resp.StatusCode);
        }
    }

    public async Task<byte[]?> Download(Uri url)
    {
        try { return await Http.GetByteArrayAsync(url); } catch { return null; }
    }

    // MARK: - WebSocket

    /// Live events from the engine; reconnects by itself. Handlers run on the UI thread.
    public async Task Listen(Action<string, JsonObject> onEvent, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            var u = Url("/api/ws", new Dictionary<string, string> { ["token"] = Token });
            if (u == null) { await Task.Delay(1000, ct); continue; }
            var ws = new ClientWebSocket();
            try
            {
                var wsUrl = new UriBuilder(u) { Scheme = "ws" }.Uri;
                await ws.ConnectAsync(wsUrl, ct);
                Ui.Post(() => onEvent("ws_connected", new JsonObject()));
                var buf = new byte[64 << 10];
                var ms = new MemoryStream();
                while (!ct.IsCancellationRequested && ws.State == WebSocketState.Open)
                {
                    var r = await ws.ReceiveAsync(buf, ct);
                    if (r.MessageType == WebSocketMessageType.Close) break;
                    ms.Write(buf, 0, r.Count);
                    if (!r.EndOfMessage) continue;
                    var text = Encoding.UTF8.GetString(ms.GetBuffer(), 0, (int)ms.Length);
                    ms.SetLength(0);
                    try
                    {
                        if (JsonNode.Parse(text) is JsonObject obj && obj["type"]?.GetValue<string>() is { } type)
                        {
                            var data = obj["data"] as JsonObject ?? new JsonObject();
                            data = (JsonObject)data.DeepClone();
                            Ui.Post(() => onEvent(type, data));
                        }
                    }
                    catch { }
                }
            }
            catch (OperationCanceledException) { return; }
            catch { }
            finally { ws.Dispose(); }
            try { await Task.Delay(1000, ct); } catch { return; }
        }
    }
}

public sealed class EngineException(string message, int code) : Exception(message)
{
    public int Code { get; } = code;
}

public static class JsonExt
{
    public static string? Str(this JsonNode? n, string key)
    {
        try { return n?[key] is JsonValue v && v.TryGetValue<string>(out var s) ? s : null; } catch { return null; }
    }
    public static bool? Bool(this JsonNode? n, string key)
    {
        try { return n?[key] is JsonValue v && v.TryGetValue<bool>(out var b) ? b : null; } catch { return null; }
    }
    public static double? Num(this JsonNode? n, string key)
    {
        try { return n?[key] is JsonValue v && v.TryGetValue<double>(out var d) ? d : null; } catch { return null; }
    }
}
