using System.Text.Json;
using System.Text.Json.Nodes;

namespace Messenger.Core;

/// App settings, kept in a small JSON file next to the engine's data (the Windows stand-in for UserDefaults).
public static class Prefs
{
    public static readonly string[] DefaultQuickReactions = ["❤️", "😆", "😮", "😢", "😠", "👍"];
    static readonly string FilePath = Path.Combine(Engine.DataDir, "prefs.json");
    static JsonObject _data = Load();
    public static event Action<string>? Changed;

    static JsonObject Load()
    {
        try { if (File.Exists(FilePath)) return JsonNode.Parse(File.ReadAllText(FilePath)) as JsonObject ?? new(); }
        catch { }
        return new JsonObject();
    }

    static void Save()
    {
        try { File.WriteAllText(FilePath, _data.ToJsonString(new JsonSerializerOptions { WriteIndented = true })); } catch { }
    }

    static T Get<T>(string key, T fallback)
    {
        try { if (_data[key] is JsonNode n) return n.GetValue<T>(); } catch { }
        return fallback;
    }

    static void Set<T>(string key, T value)
    {
        _data[key] = value is null ? null : JsonValue.Create(value);
        Save();
        Changed?.Invoke(key);
    }

    public static bool NotifEnabled { get => Get("notifEnabled", true); set => Set("notifEnabled", value); }
    public static bool NotifSound { get => Get("notifSound", true); set => Set("notifSound", value); }
    public static bool NotifPreview { get => Get("notifPreview", true); set => Set("notifPreview", value); }
    /// "system", "light", "dark"
    public static string Appearance { get => Get("appearance", "system"); set => Set("appearance", value); }
    public static double TextScale { get => Get("textScale", 1.0); set => Set("textScale", value); }
    public static bool Emoticons { get => Get("emoticons", true); set => Set("emoticons", value); }
    public static string GiphyKey { get => Get("giphyKey", ""); set => Set("giphyKey", value); }
    public static bool AutoUpdateCheck { get => Get("autoUpdateCheck", true); set => Set("autoUpdateCheck", value); }
    public static string? LastRoom { get => Get<string?>("lastRoom", null); set => Set("lastRoom", value); }
    /// "system", "pl", "en"
    public static string Language { get => Get("language", "system"); set => Set("language", value); }
    public static string? DismissedUpdate { get => Get<string?>("dismissedUpdate", null); set => Set("dismissedUpdate", value); }
    public static double SidebarWidth { get => Get("sidebarWidth", 370.0); set => Set("sidebarWidth", value); }

    public static List<string> QuickReactions
    {
        get { var s = Get("quickReactions", ""); return s.Length == 0 ? DefaultQuickReactions.ToList() : Split(s); }
        set => Set("quickReactions", string.Join("|", value));
    }

    public static List<string> RecentEmoji
    {
        get => Split(Get("recentEmoji", ""));
        set => Set("recentEmoji", string.Join("|", value));
    }

    public static Dictionary<string, long> HiddenChats
    {
        get
        {
            var d = new Dictionary<string, long>();
            if (_data["hiddenChats"] is JsonObject o)
                foreach (var (k, v) in o) { try { d[k] = v!.GetValue<long>(); } catch { } }
            return d;
        }
        set
        {
            var o = new JsonObject();
            foreach (var (k, v) in value) o[k] = v;
            _data["hiddenChats"] = o;
            Save();
            Changed?.Invoke("hiddenChats");
        }
    }

    public static List<string> Split(string s) => s.Split('|', StringSplitOptions.RemoveEmptyEntries).ToList();

    public static void AddRecent(string emoji)
    {
        var list = RecentEmoji;
        list.Remove(emoji);
        list.Insert(0, emoji);
        RecentEmoji = list.Take(27).ToList();
    }
}
