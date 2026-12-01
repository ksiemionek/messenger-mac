using System.Text;

namespace Messenger.Core;

/// Turns typed emoticons like ":(" or "<3" into emoji when a message is sent, like Messenger does.
/// Only standalone emoticons are replaced (surrounded by spaces or line edges), so links, times
/// and code such as "http://" or "12:30" stay untouched.
public static class Emoticons
{
    static readonly Dictionary<string, string> Map = new()
    {
        [":)"] = "🙂", [":-)"] = "🙂", ["(:"] = "🙂",
        [":("] = "🙁", [":-("] = "🙁", ["):"] = "🙁",
        [":D"] = "😀", [":-D"] = "😀", ["xD"] = "😆", ["XD"] = "😆",
        [";)"] = "😉", [";-)"] = "😉",
        [":P"] = "😛", [":-P"] = "😛", [":p"] = "😛", [":-p"] = "😛",
        [":O"] = "😮", [":-O"] = "😮", [":o"] = "😮", [":-o"] = "😮",
        [":*"] = "😘", [":-*"] = "😘",
        [":'("] = "😢", [":’("] = "😢",
        [":/"] = "😕", [":-/"] = "😕", [":\\"] = "😕",
        [":|"] = "😐", [":-|"] = "😐",
        [">:("] = "😠", [">:-("] = "😠",
        [">:O"] = "😡", [">:o"] = "😡",
        ["B-)"] = "😎", ["8-)"] = "😎",
        ["O:)"] = "😇", ["O:-)"] = "😇",
        ["3:)"] = "😈", ["3:-)"] = "😈",
        ["^_^"] = "😊", ["^^"] = "😊",
        ["-_-"] = "😑",
        ["o.O"] = "😳", ["O.o"] = "😳",
        [":3"] = "😺",
        ["<3"] = "❤️", ["</3"] = "💔",
        ["(y)"] = "👍", ["(Y)"] = "👍",
    };

    public static string Replace(string text)
    {
        if (text.IndexOfAny(":;()<>^_-38BOoxX".ToCharArray()) < 0) return text;
        var o = new StringBuilder();
        var word = new StringBuilder();
        void Flush()
        {
            var w = word.ToString();
            o.Append(Map.TryGetValue(w, out var e) ? e : w);
            word.Clear();
        }
        foreach (var ch in text)
        {
            if (char.IsWhiteSpace(ch)) { Flush(); o.Append(ch); }
            else word.Append(ch);
        }
        Flush();
        return o.ToString();
    }
}
