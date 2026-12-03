using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Messenger.Core;

public static class StringExt
{
    /// case- and diacritic-insensitive "contains"; ł counts as l
    public static bool LooselyContains(this string s, string q)
    {
        static string Fold(string x)
        {
            x = x.Replace('ł', 'l').Replace('Ł', 'L').Normalize(NormalizationForm.FormD);
            var sb = new StringBuilder(x.Length);
            foreach (var c in x)
                if (CharUnicodeInfo.GetUnicodeCategory(c) != UnicodeCategory.NonSpacingMark) sb.Append(c);
            return sb.ToString();
        }
        return Fold(s).Contains(Fold(q), StringComparison.OrdinalIgnoreCase);
    }
}

public sealed record VoiceClip(string Path, int DurationMs, List<double> Waveform);

public sealed class ConversationModel : Observable
{
    public readonly string RoomId;
    readonly AppModel _app;

    List<Message> _messages = new();
    public List<Message> Messages { get => _messages; set { _messages = value; _receiptsCache = null; Raise(); } }
    List<ReadReceipt> _receipts = new();
    public List<ReadReceipt> Receipts { get => _receipts; set { _receipts = value; _receiptsCache = null; Raise(); } }
    List<Member> _members = new();
    public List<Member> Members { get => _members; set => Set(ref _members, value); }
    bool _isLoaded;
    public bool IsLoaded { get => _isLoaded; set => Set(ref _isLoaded, value); }
    bool _loadingOlder;
    public bool LoadingOlder { get => _loadingOlder; set => Set(ref _loadingOlder, value); }
    bool _reachedStart;
    public bool ReachedStart { get => _reachedStart; set => Set(ref _reachedStart, value); }
    string _draft = "";
    public string Draft { get => _draft; set { if (Set(ref _draft, value)) Raise(nameof(CanSend)); } }
    Message? _replyTo;
    public Message? ReplyTo { get => _replyTo; set => Set(ref _replyTo, value); }
    Message? _editing;
    public Message? Editing { get => _editing; set => Set(ref _editing, value); }
    string? _sendError;
    public string? SendError { get => _sendError; set => Set(ref _sendError, value); }
    RoomSettings? _settings;
    public RoomSettings? Settings { get => _settings; set { _settings = value; Raise(); } }
    string? _settingsError;
    public string? SettingsError { get => _settingsError; set => Set(ref _settingsError, value); }
    int _bottomVersion;
    /// bumps when new messages arrive at the bottom so the view can autoscroll
    public int BottomVersion { get => _bottomVersion; set => Set(ref _bottomVersion, value); }

    CancellationTokenSource? _reloadCts, _receiptsCts, _typingCts;
    bool _typingSent;
    const int PageSize = 50;

    public ConversationModel(string roomId, AppModel app)
    {
        RoomId = roomId;
        _app = app;
    }

    public string Path => $"/api/rooms/{RoomId}";

    /// Loads the messages if they aren't. A load that fails (the engine busy or still starting) is
    /// tried again for a while rather than left to the next event, which in a quiet chat may never
    /// come: the chat showed up empty until opened a second time.
    public void Activate()
    {
        if (IsLoaded || _loadCts != null) return;
        var cts = _loadCts = new();
        _ = LoadWithRetry(cts);
    }

    CancellationTokenSource? _loadCts;

    async Task LoadWithRetry(CancellationTokenSource cts)
    {
        for (var attempt = 0; attempt < 20 && !cts.IsCancellationRequested; attempt++)
        {
            await Reload();
            if (IsLoaded || cts.IsCancellationRequested) break;
            try { await Task.Delay(Math.Min(250 * (attempt + 1), 2000), cts.Token); } catch (OperationCanceledException) { break; }
        }
        if (_loadCts == cts) _loadCts = null;
    }

    /// Drops the loaded messages to save memory; Activate() loads them again.
    public void ReleaseMessages()
    {
        _loadCts?.Cancel();
        _loadCts = null;
        _reloadCts?.Cancel();
        _receiptsCts?.Cancel();
        Messages = new();
        Receipts = new();
        IsLoaded = false;
        ReachedStart = false;
    }

    static Dictionary<string, string> Q(params (string, string)[] kv) => kv.ToDictionary(x => x.Item1, x => x.Item2);

    public async Task Reload()
    {
        try
        {
            var resp = await Engine.Shared.Request<MessagesResponse>("GET", Path + "/messages", Q(("limit", Math.Max(PageSize, _messages.Count).ToString())));
            var had = _messages.Count > 0;
            Messages = resp.Messages;
            Receipts = resp.Receipts;
            IsLoaded = true;
            if (!had) BottomVersion++;
            if (_members.Count == 0) await LoadMembers();
            if (_settings == null) await LoadSettings();
            if (_messages.Count < 15 && !ReachedStart) await LoadOlder();
        }
        catch { /* engine not ready yet; will retry on next event */ }
    }

    public void ScheduleReload()
    {
        _reloadCts?.Cancel();
        var cts = _reloadCts = new();
        _ = After(300, cts.Token, Reload);
    }

    public void ScheduleReceiptsReload()
    {
        _receiptsCts?.Cancel();
        var cts = _receiptsCts = new();
        _ = After(300, cts.Token, async () =>
        {
            try { Receipts = (await Engine.Shared.Request<MessagesResponse>("GET", Path + "/messages", Q(("limit", "1")))).Receipts; } catch { }
        });
    }

    static async Task After(int ms, CancellationToken ct, Func<Task> then)
    {
        try { await Task.Delay(ms, ct); } catch { return; }
        if (!ct.IsCancellationRequested) await then();
    }

    public async Task LoadMembers()
    {
        try { Members = (await Engine.Shared.Request<MembersResponse>("GET", Path + "/members")).Members; } catch { }
    }

    public string MemberName(string userId) => Nickname(userId) ?? _members.FirstOrDefault(m => m.UserId == userId)?.Name ?? "";

    async Task<List<Message>> FetchBefore(int limit)
    {
        var q = Q(("limit", limit.ToString()));
        if (_messages.FirstOrDefault() is { } first)
        {
            q["before_ts"] = first.Ts.ToString();
            q["before_seq"] = first.Seq.ToString();
        }
        try { return (await Engine.Shared.Request<MessagesResponse>("GET", Path + "/messages", q)).Messages; } catch { return new(); }
    }

    public async Task LoadOlder()
    {
        if (LoadingOlder || ReachedStart) return;
        LoadingOlder = true;
        try
        {
            var older = await FetchBefore(PageSize);
            if (older.Count < PageSize)
            {
                // ask Messenger for more history
                JsonNode? resp = null;
                try { resp = await Engine.Shared.Post(Path + "/backfill", null, 60); } catch { }
                var more = await FetchBefore(PageSize);
                if (more.Count > older.Count) older = more;
                if (resp.Bool("done") == true && more.Count < PageSize) ReachedStart = more.Count == 0 || older.Count < PageSize;
                if (resp == null && older.Count == 0) ReachedStart = true;
            }
            var existing = _messages.Select(m => m.EventId).ToHashSet();
            var fresh = older.Where(m => !existing.Contains(m.EventId)).ToList();
            if (fresh.Count == 0 && older.Count < PageSize) ReachedStart = true;
            if (fresh.Count > 0) Messages = fresh.Concat(_messages).ToList();
        }
        finally { LoadingOlder = false; }
    }

    // MARK: chat settings (synced with Messenger)

    public ChatTheme Theme(bool dark) => ChatTheme.From(_settings, dark);

    public string QuickEmoji => string.IsNullOrEmpty(_settings?.CustomEmoji) ? "👍" : _settings!.CustomEmoji;

    public string? Nickname(string userId)
    {
        var n = _settings?.Nicknames.FirstOrDefault(x => x.UserId == userId)?.Nick;
        return string.IsNullOrEmpty(n) ? null : n;
    }

    /// Name to show for a sender: their nickname in this chat, else the profile name.
    public string DisplayName(string userId, string fallback) => Nickname(userId) ?? fallback;

    /// Loads older messages until `eventId` is among them (for jumping to a search result).
    public async Task<bool> LoadUntil(string eventId, long ts)
    {
        for (var i = 0; i < 60 && !IsLoaded; i++) await Task.Delay(50);
        for (var i = 0; i < 100; i++)
        {
            if (_messages.Any(m => m.EventId == eventId)) return true;
            if (_messages.FirstOrDefault() is not { } first || first.Ts < ts) return false;
            var older = await FetchBefore(200);
            if (older.Count == 0) return false;
            var existing = _messages.Select(m => m.EventId).ToHashSet();
            Messages = older.Where(m => !existing.Contains(m.EventId)).Concat(_messages).ToList();
        }
        return _messages.Any(m => m.EventId == eventId);
    }

    public async Task<List<Message>> Search(string text)
    {
        try
        {
            var r = await Engine.Shared.Request<SearchResponse>("GET", "/api/search", Q(("q", text), ("room", RoomId), ("limit", "200")));
            return r.Results.Select(x => x.Message).ToList();
        }
        catch { return new(); }
    }

    public async Task LoadSettings()
    {
        try { Settings = await Engine.Shared.Request<RoomSettings>("GET", Path + "/settings"); } catch { }
    }

    void SettingsAction(string sub, object body, Action<RoomSettings> optimistic)
    {
        var before = _settings;
        if (_settings != null) { var s = _settings.Clone(); optimistic(s); Settings = s; }
        SettingsError = null;
        _ = Task.Run(async () =>
        {
            try
            {
                await Engine.Shared.Post(Path + sub, body);
                Ui.Post(() => _ = LoadSettings());
            }
            catch (Exception e) { Ui.Post(() => { Settings = before; SettingsError = e.Message; }); }
        });
    }

    public void SetTheme(ThemeInfo t) => SettingsAction("/theme", new { fbid = t.Fbid }, s => { s.ThemeFbid = t.Fbid; s.Theme = t; });
    public void SetQuickEmoji(string e) => SettingsAction("/emoji", new { emoji = e }, s => s.CustomEmoji = e);

    public void SetNickname(string userId, string nick)
    {
        var n = nick.Trim();
        SettingsAction("/nickname", new { user_id = userId, nickname = n }, s =>
        {
            s.Nicknames.RemoveAll(x => x.UserId == userId);
            if (n.Length > 0) s.Nicknames.Add(new Nickname { UserId = userId, Nick = n });
        });
    }

    public void Rename(string name) => SettingsAction("/rename", new { name }, _ => { });

    // MARK: live updates

    public void HandleEvent(string eventId)
    {
        _ = Task.Run(async () =>
        {
            Message msg;
            try { msg = await Engine.Shared.Request<Message>("GET", $"/api/messages/{eventId}"); } catch { return; }
            Ui.Post(() =>
            {
                Upsert(msg);
                if (!msg.FromMe && _app.SelectedRoomId == RoomId && (_app.IsWindowActive?.Invoke() ?? true)) _app.MarkRead(RoomId);
            });
        });
    }

    void Upsert(Message msg)
    {
        var list = _messages.ToList();
        var i = list.FindIndex(m => m.EventId == msg.EventId);
        if (i >= 0) { list[i] = msg; Messages = list; return; }
        // insert keeping (ts, seq) order; new messages almost always go last
        var idx = list.FindLastIndex(m => m.Ts < msg.Ts || (m.Ts == msg.Ts && m.Seq < msg.Seq)) + 1;
        list.Insert(idx, msg);
        Messages = list;
        if (idx == list.Count - 1) BottomVersion++;
    }

    public void UpdateStatus(string eventId, string status, string? error)
    {
        var i = _messages.FindIndex(m => m.EventId == eventId);
        if (i < 0) return;
        var list = _messages.ToList();
        var m = JsonSerializer.Deserialize<Message>(JsonSerializer.Serialize(list[i], Engine.Json), Engine.Json)!;
        m.Status = status;
        m.Error = error;
        list[i] = m;
        Messages = list;
    }

    // MARK: actions

    /// Attachments waiting in the composer (pasted, dropped or picked), sent with the next Enter.
    List<string> _pending = new();
    public List<string> Pending { get => _pending; set { _pending = value; Raise(); Raise(nameof(CanSend)); } }

    public void AddPending(IEnumerable<string> paths) => Pending = _pending.Concat(paths.Where(p => !_pending.Contains(p))).ToList();

    public bool CanSend => _draft.Trim().Length > 0 || _pending.Count > 0;

    // MARK: @ mentions

    /// people picked from the @ suggestions since the draft was last sent
    readonly List<Member> _mentioned = new();
    int _mentionIndex;
    public int MentionIndex { get => _mentionIndex; set => Set(ref _mentionIndex, value); }

    /// the "@abc" being typed at the end of the draft, in a group chat
    public string? MentionQuery
    {
        get
        {
            if (_members.Count <= 2) return null;
            var at = _draft.LastIndexOf('@');
            if (at < 0) return null;
            if (at > 0 && !char.IsWhiteSpace(_draft[at - 1])) return null;
            var q = _draft[(at + 1)..];
            if (q.Length > 30 || q.Contains('\n') || q.Count(c => c == ' ') > 2) return null;
            return q;
        }
    }

    public List<Member> MentionSuggestions
    {
        get
        {
            if (MentionQuery is not { } q) return new();
            var me = _app.Status?.User?.Mxid;
            var others = _members.Where(m => m.UserId != me && !m.UserId.StartsWith("@me:"));
            var hits = q.Length == 0 ? others : others.Where(m => MentionName(m).LooselyContains(q));
            return hits.OrderBy(MentionName, StringComparer.CurrentCultureIgnoreCase).Take(6).ToList();
        }
    }

    public string MentionName(Member m)
    {
        var n = Nickname(m.UserId) ?? m.Name;
        return string.IsNullOrEmpty(n) ? Loc.T("Użytkownik") : n;
    }

    public void PickMention(Member m)
    {
        var at = _draft.LastIndexOf('@');
        if (at < 0) return;
        Draft = _draft[..at] + "@" + MentionName(m) + " ";
        if (!_mentioned.Contains(m)) _mentioned.Add(m);
        MentionIndex = 0;
    }

    void Background(Func<Task> work) => _ = Task.Run(async () =>
    {
        try { await work(); }
        catch (Exception e) { Ui.Post(() => SendError = e.Message); }
    });

    public void Send()
    {
        var text = _draft.Trim();
        if (Prefs.Emoticons) text = Emoticons.Replace(text);
        if (_pending.Count > 0 && _editing == null)
        {
            var files = _pending;
            Pending = new();
            SendFiles(files);
        }
        if (text.Length == 0) return;
        Draft = "";
        StopTyping();
        if (_editing is { } editing)
        {
            Editing = null;
            Background(() => Engine.Shared.Post(Path + "/edit", new { event_id = editing.EventId, text }));
            return;
        }
        var body = new Dictionary<string, object> { ["text"] = text };
        var tagged = _mentioned.Where(m => text.Contains("@" + MentionName(m))).ToList();
        if (tagged.Count > 0) body["mentions"] = tagged.Select(m => new Dictionary<string, string> { ["user_id"] = m.UserId, ["name"] = MentionName(m) }).ToList();
        _mentioned.Clear();
        if (_replyTo != null) body["reply_to"] = _replyTo.EventId;
        ReplyTo = null;
        Background(() => Engine.Shared.Post(Path + "/send", body));
    }

    public void SendLike(string emoji = "👍") => _ = Task.Run(async () => { try { await Engine.Shared.Post(Path + "/send", new { text = emoji }); } catch { } });

    public void SendFiles(IEnumerable<string> paths)
    {
        var reply = _replyTo?.EventId;
        ReplyTo = null;
        foreach (var p in paths) Background(() => Engine.Shared.Upload(RoomId, p, reply));
    }

    public void SendVoice(VoiceClip clip)
    {
        var reply = _replyTo?.EventId;
        ReplyTo = null;
        var waveform = JsonSerializer.Serialize(clip.Waveform);
        Background(async () =>
        {
            try
            {
                await Engine.Shared.Upload(RoomId, clip.Path, reply, new()
                {
                    ["voice"] = "1", ["duration_ms"] = clip.DurationMs.ToString(), ["waveform"] = waveform,
                });
            }
            finally { try { File.Delete(clip.Path); } catch { } }
        });
    }

    /// Sends a sticker or GIF seen earlier, by forwarding the message it came in.
    public void SendAgain(string eventId) => Background(() => Engine.Shared.Post(Path + "/forward", new { event_id = eventId }));

    public void React(Message msg, string key) => _ = Task.Run(async () => { try { await Engine.Shared.Post(Path + "/react", new { event_id = msg.EventId, key }); } catch { } });

    public void Delete(Message msg) => _ = Task.Run(async () => { try { await Engine.Shared.Post(Path + "/redact", new { event_id = msg.EventId }); } catch { } });

    public void StartEditing(Message msg)
    {
        ReplyTo = null;
        Editing = msg;
        Draft = msg.Body;
    }

    public void DraftChanged()
    {
        if (_draft.Length == 0) { StopTyping(); return; }
        if (!_typingSent)
        {
            _typingSent = true;
            _ = Task.Run(async () => { try { await Engine.Shared.Post(Path + "/typing", new { typing = true }); } catch { } });
        }
        _typingCts?.Cancel();
        var cts = _typingCts = new();
        _ = After(5000, cts.Token, () => { StopTyping(); return Task.CompletedTask; });
    }

    void StopTyping()
    {
        _typingCts?.Cancel();
        if (!_typingSent) return;
        _typingSent = false;
        _ = Task.Run(async () => { try { await Engine.Shared.Post(Path + "/typing", new { typing = false }); } catch { } });
    }

    /// Receipts to show under a given message: users whose read position is at/after it but before the next one.
    public List<ReadReceipt> Readers(int index)
    {
        if (index >= _messages.Count) return new();
        var msg = _messages[index];
        var nextTs = index + 1 < _messages.Count ? _messages[index + 1].Ts : long.MaxValue;
        return EffectiveReceipts.Where(r => r.Ts >= msg.Ts && r.Ts < nextTs).OrderBy(r => r.Ts).ToList();
    }

    /// Everyone but the sender whose read position is at or after this message, earliest reader first
    /// (shown when the message is clicked, like the phone's "Seen by"); whoever wrote after it has seen it too.
    public List<ReadReceipt> SeenBy(int index)
    {
        if (index >= _messages.Count) return new();
        var msg = _messages[index];
        var seen = EffectiveReceipts.Where(r => r.Ts >= msg.Ts && r.UserId != msg.Sender && !r.UserId.StartsWith("@me:")).ToList();
        var ids = seen.Select(r => r.UserId).ToHashSet();
        foreach (var m in _messages.Skip(index + 1))
            if (!m.FromMe && !m.IsSystem && m.Sender != msg.Sender && ids.Add(m.Sender))
                seen.Add(new ReadReceipt { UserId = m.Sender, Ts = m.Ts, Name = m.SenderName, Avatar = m.SenderAvatar });
        return seen.OrderBy(r => r.Ts).ToList();
    }

    List<ReadReceipt>? _receiptsCache;

    /// Read positions moved forward to each person's own newest message: someone who wrote after
    /// reading has obviously seen everything up to their message, so their avatar sits under it.
    List<ReadReceipt> EffectiveReceipts
    {
        get
        {
            if (_receiptsCache != null) return _receiptsCache;
            var lastOwn = new Dictionary<string, long>();
            foreach (var m in _messages.Where(m => !m.Deleted))
                lastOwn[m.Sender] = Math.Max(lastOwn.GetValueOrDefault(m.Sender), m.Ts);
            return _receiptsCache = _receipts.Select(r => lastOwn.TryGetValue(r.UserId, out var own) && own > r.Ts ? r with { Ts = own } : r).ToList();
        }
    }

    // MARK: management

    /// Runs a management call, then refreshes what it may have changed.
    public async Task<bool> Manage(string sub, object? body, string failure)
    {
        try
        {
            await Engine.Shared.Post(Path + sub, body ?? new { }, 60);
            await LoadSettings();
            await LoadMembers();
            return true;
        }
        catch (Exception e)
        {
            await Dialogs.ShowError(Loc.T(failure), e);
            return false;
        }
    }

    public Task<bool> AddMembers(List<Person> people) =>
        Manage("/members/add", new { user_ids = people.Select(p => p.Mxid).ToList() }, "Nie udało się dodać osób");

    public async Task RemoveMember(Member m, string name)
    {
        if (!await Dialogs.ConfirmDestructive(Loc.F("Usunąć z grupy: %@?", name),
                Loc.T("Ta osoba nie będzie już widzieć nowych wiadomości w tej grupie."), Loc.T("Usuń z grupy"))) return;
        await Manage("/members/remove", new { user_id = m.UserId }, "Nie udało się usunąć osoby z grupy");
    }

    public Task SetAdmin(Member m, bool admin) =>
        Manage("/admin", new { user_id = m.UserId, admin }, admin ? "Nie udało się mianować administratora" : "Nie udało się odebrać uprawnień");

    public async Task ChooseGroupPhoto()
    {
        var path = await Dialogs.PickImage(Loc.T("Wybierz nowe zdjęcie grupy"));
        if (path == null) return;
        try { await Engine.Shared.UploadFile(Path + "/photo", path); }
        catch (Exception e) { await Dialogs.ShowError(Loc.T("Nie udało się zmienić zdjęcia"), e); }
    }

    public async Task DeleteForMe(Message msg)
    {
        if (!await Dialogs.ConfirmDestructive(Loc.T("Usunąć wiadomość u siebie?"),
                Loc.T("Wiadomość zniknie tylko u ciebie; inne osoby nadal będą ją widzieć."), Loc.T("Usuń u siebie"))) return;
        try { await Engine.Shared.Post(Path + "/delete_for_me", new { event_id = msg.EventId }); }
        catch (Exception e) { await Dialogs.ShowError(Loc.T("Nie udało się usunąć wiadomości"), e); }
    }
}
