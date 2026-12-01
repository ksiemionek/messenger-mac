using System.Globalization;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using Avalonia.Threading;

namespace Messenger.Core;

/// Interface text: Polish is the source language (the strings in the code), English comes from the same
/// Localizable.strings file the Mac app uses, so both apps stay translated alike.
public static class Loc
{
    static Dictionary<string, string>? _en;
    public static bool English { get; private set; }

    public static void Init()
    {
        var lang = Prefs.Language; // "system", "pl", "en"
        English = lang switch
        {
            "en" => true,
            "pl" => false,
            _ => !CultureInfo.CurrentUICulture.TwoLetterISOLanguageName.Equals("pl", StringComparison.OrdinalIgnoreCase),
        };
        if (English) _en = Load();
        CultureInfo.CurrentCulture = CultureInfo.CurrentUICulture = English
            ? (CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "pl" ? new CultureInfo("en-GB") : CultureInfo.CurrentUICulture)
            : new CultureInfo("pl-PL");
    }

    static Dictionary<string, string> Load()
    {
        var map = new Dictionary<string, string>();
        using var s = Assembly.GetExecutingAssembly().GetManifestResourceStream("Messenger.en.strings");
        if (s == null) return map;
        var text = new StreamReader(s, Encoding.UTF8).ReadToEnd();
        foreach (Match m in Regex.Matches(text, "^\"((?:[^\"\\\\]|\\\\.)*)\"\\s*=\\s*\"((?:[^\"\\\\]|\\\\.)*)\";", RegexOptions.Multiline))
            map[Unescape(m.Groups[1].Value)] = Unescape(m.Groups[2].Value);
        return map;
    }

    static string Unescape(string s) => s.Replace("\\\"", "\"").Replace("\\n", "\n").Replace("\\\\", "\\");

    /// translated text for a Polish key
    public static string T(string key) => English && _en != null && _en.TryGetValue(key, out var v) ? v : key;

    /// translated format with %@ / %lld placeholders filled in order
    public static string F(string key, params object[] args)
    {
        var fmt = T(key);
        var i = 0;
        return Regex.Replace(fmt, "%(?:@|lld|d|ld)", _ => i < args.Length ? Convert.ToString(args[i++], CultureInfo.CurrentCulture) ?? "" : "");
    }
}

public static class Ui
{
    public static void Post(Action a) => Dispatcher.UIThread.Post(a);
}

public static class Emoji
{
    public static bool IsEmojiRune(Rune r)
    {
        var v = r.Value;
        return (v >= 0x1F000 && v <= 0x1FAFF) || (v >= 0x2600 && v <= 0x27BF) || (v >= 0x2300 && v <= 0x23FF)
            || (v >= 0x2B00 && v <= 0x2BFF) || (v >= 0x2190 && v <= 0x21FF) || (v >= 0x2900 && v <= 0x297F)
            || v == 0x3030 || v == 0x303D || v == 0x3297 || v == 0x3299 || v == 0x20E3 || v == 0x2122 || v == 0x2139
            || (v >= 0x2194 && v <= 0x21AA) || v == 0x24C2 || (v >= 0x25AA && v <= 0x25FE)
            || (v >= 0xE0020 && v <= 0xE007F);
    }
}
