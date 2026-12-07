import Foundation

/// Turns typed emoticons like ":(" or "<3" into emoji when a message is sent, like Messenger does.
/// Only standalone emoticons are replaced (surrounded by spaces or line edges), so links, times
/// and code such as "http://" or "12:30" stay untouched.
enum Emoticons {
    static let map: [String: String] = [
        ":)": "🙂", ":-)": "🙂", "(:": "🙂",
        ":(": "🙁", ":-(": "🙁", "):": "🙁",
        ":D": "😀", ":-D": "😀", "xD": "😆", "XD": "😆",
        ";)": "😉", ";-)": "😉",
        ":P": "😛", ":-P": "😛", ":p": "😛", ":-p": "😛",
        ":O": "😮", ":-O": "😮", ":o": "😮", ":-o": "😮",
        ":*": "😘", ":-*": "😘",
        ":'(": "😢", ":’(": "😢",
        ":/": "😕", ":-/": "😕", ":\\": "😕",
        ":|": "😐", ":-|": "😐",
        ">:(": "😠", ">:-(": "😠",
        ">:O": "😡", ">:o": "😡",
        "B-)": "😎", "8-)": "😎",
        "O:)": "😇", "O:-)": "😇",
        "3:)": "😈", "3:-)": "😈",
        "^_^": "😊", "^^": "😊",
        "-_-": "😑",
        "o.O": "😳", "O.o": "😳",
        ":3": "😺",
        "<3": "❤️", "</3": "💔",
        "(y)": "👍", "(Y)": "👍",
    ]

    /// While typing: if the draft now ends with a whole emoticon (after a space or at the start),
    /// returns the draft with it swapped for the emoji, otherwise nil.
    static func replaceTrailing(_ text: String) -> String? {
        let start = text.lastIndex(where: { $0.isWhitespace }).map { text.index(after: $0) } ?? text.startIndex
        guard let emoji = map[String(text[start...])] else { return nil }
        return String(text[..<start]) + emoji
    }

    static func replace(_ text: String) -> String {
        guard text.rangeOfCharacter(from: CharacterSet(charactersIn: ":;()<>^_-38BOoxX(")) != nil else { return text }
        var out = ""
        var word = ""
        func flush() {
            out += map[word] ?? word
            word = ""
        }
        for ch in text {
            if ch.isWhitespace {
                flush()
                out.append(ch)
            } else {
                word.append(ch)
            }
        }
        flush()
        return out
    }
}
