using System.ComponentModel;
using System.Runtime.CompilerServices;
using System.Text.Json.Nodes;

namespace Messenger.Core;

public abstract class Observable : INotifyPropertyChanged
{
    public event PropertyChangedEventHandler? PropertyChanged;
    protected bool Set<T>(ref T field, T value, [CallerMemberName] string? name = null)
    {
        if (EqualityComparer<T>.Default.Equals(field, value)) return false;
        field = value;
        Raise(name);
        return true;
    }
    public void Raise([CallerMemberName] string? name = null) => PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(name));

    /// runs `action` on the UI thread whenever one of `names` changes (all changes when none given)
    public IDisposable Watch(Action action, params string[] names)
    {
        PropertyChangedEventHandler h = (_, e) =>
        {
            if (names.Length == 0 || names.Contains(e.PropertyName)) action();
        };
        PropertyChanged += h;
        return new Unsub(() => PropertyChanged -= h);
    }

    sealed class Unsub(Action a) : IDisposable { public void Dispose() => a(); }
}

/// A person found on Messenger, to start a chat or group with.
public sealed record Person
{
    public string Id { get; set; } = "";
    public string Mxid { get; set; } = "";
    public string Name { get; set; } = "";
    public string Avatar { get; set; } = "";
    public string? RoomId { get; set; }
}

sealed class PeopleResponse { public List<Person> Results { get; set; } = new(); }

public enum Phase { Starting, NeedsLogin, Pin, Ready, Failed }

public sealed class AppModel : Observable
{
    public static readonly AppModel Shared = new();

    Phase _phase = Phase.Starting;
    public Phase Phase { get => _phase; set => Set(ref _phase, value); }
    public string FailMessage { get; private set; } = "";
    EngineStatus? _status;
    public EngineStatus? Status { get => _status; set => Set(ref _status, value); }
    List<Room> _rooms = new();
    public List<Room> Rooms { get => _rooms; set { _rooms = value; Raise(); Raise(nameof(FilteredRooms)); } }

    string? _selected;
    public string? SelectedRoomId
    {
        get => _selected;
        set
        {
            if (_selected == value) return;
            _selected = value;
            if (value != null)
            {
                Conversation(value).Activate();
                TrimConversations(value);
            }
            Prefs.LastRoom = value;
            Raise();
            Raise(nameof(SelectedRoom));
            Raise(nameof(FilteredRooms));
        }
    }
    bool _restoredLastRoom;

    string _search = "";
    public string Search
    {
        get => _search;
        set { if (Set(ref _search, value)) { ScheduleMessageSearch(); Raise(nameof(FilteredRooms)); } }
    }
    List<SearchResult> _messageResults = new();
    public List<SearchResult> MessageResults { get => _messageResults; set => Set(ref _messageResults, value); }
    bool _searchingMessages;
    public bool SearchingMessages { get => _searchingMessages; set => Set(ref _searchingMessages, value); }
    CancellationTokenSource? _messageSearch;

    JumpRequest? _pendingJump;
    /// set when a search result is opened; the conversation scrolls to it once shown
    public JumpRequest? PendingJump { get => _pendingJump; set => Set(ref _pendingJump, value); }
    string? _viewerImage;
    /// photo shown full-window over the app (media path), null when closed
    public string? ViewerImage { get => _viewerImage; set => Set(ref _viewerImage, value); }

    bool _showArchived;
    public bool ShowArchived
    {
        get => _showArchived;
        set { if (Set(ref _showArchived, value)) { if (value) { ShowRequests = false; UnreadOnly = false; } Raise(nameof(FilteredRooms)); } }
    }
    bool _showRequests;
    /// the chat list shows message requests instead of the inbox
    public bool ShowRequests
    {
        get => _showRequests;
        set { if (Set(ref _showRequests, value)) { if (value) { ShowArchived = false; UnreadOnly = false; } Raise(nameof(FilteredRooms)); } }
    }
    bool _unreadOnly;
    /// the "Nieprzeczytane" tab: only chats with unread messages
    public bool UnreadOnly
    {
        get => _unreadOnly;
        set { if (Set(ref _unreadOnly, value)) { if (value) ShowRequests = false; Raise(nameof(FilteredRooms)); } }
    }

    Message? _forwarding;
    /// message picked for "Przekaż…"; shows the forward sheet while set
    public Message? Forwarding { get => _forwarding; set => Set(ref _forwarding, value); }
    bool _composingNew;
    public bool ComposingNew { get => _composingNew; set => Set(ref _composingNew, value); }
    /// people to start the new-chat sheet with ("create a group with…")
    public List<Person> ComposePreset { get; set; } = new();

    string? _loginError;
    public string? LoginError { get => _loginError; set => Set(ref _loginError, value); }
    bool _loginBusy;
    public bool LoginBusy { get => _loginBusy; set => Set(ref _loginBusy, value); }
    bool _sessionExpired;
    /// Facebook ended the session; the login screen explains that chats are kept
    public bool SessionExpired { get => _sessionExpired; set => Set(ref _sessionExpired, value); }

    /// room → (user → (name, expiry))
    readonly Dictionary<string, Dictionary<string, (string Name, DateTime Until)>> _typing = new();
    bool _wsConnected;
    public bool WsConnected { get => _wsConnected; set => Set(ref _wsConnected, value); }

    readonly Dictionary<string, ConversationModel> _conversations = new();
    readonly List<string> _recentRooms = new();
    const int KeptConversations = 6;
    CancellationTokenSource? _listen;
    CancellationTokenSource? _roomsReload;

    public Room? SelectedRoom => _rooms.FirstOrDefault(r => r.RoomId == _selected);

    /// fired for a notification-worthy message, when the chat isn't in view (set by the window)
    public Func<string, bool>? IsRoomVisible;
    /// whether the app window is focused (set by the window)
    public Func<bool>? IsWindowActive;
    public event Action<int>? BadgeChanged;

    // MARK: hidden chats

    Dictionary<string, long> _hidden = Prefs.HiddenChats;

    public bool IsHidden(Room room) => _hidden.TryGetValue(room.RoomId, out var at) && room.LastTs <= at;

    public void HideChat(Room room)
    {
        _hidden[room.RoomId] = room.LastTs;
        Prefs.HiddenChats = _hidden;
        if (SelectedRoomId == room.RoomId) SelectedRoomId = null;
        UpdateBadge();
        Raise(nameof(FilteredRooms));
    }

    void PruneHidden()
    {
        var stale = _hidden.Where(kv => _rooms.FirstOrDefault(r => r.RoomId == kv.Key) is { } r && r.LastTs > kv.Value).Select(kv => kv.Key).ToList();
        if (stale.Count == 0) return;
        foreach (var id in stale) _hidden.Remove(id);
        Prefs.HiddenChats = _hidden;
    }

    public List<Room> FilteredRooms
    {
        get
        {
            var q = _search.Trim().ToLowerInvariant();
            return _rooms.Where(room =>
            {
                if (q.Length > 0) return room.DisplayName.ToLowerInvariant().Contains(q) || room.LastPreview.ToLowerInvariant().Contains(q);
                if (_showRequests) return room.IsRequest;
                if (IsHidden(room) && room.RoomId != _selected) return false;
                if (_unreadOnly && !_showArchived && !room.IsUnread && room.RoomId != _selected) return false;
                return room.Archived == _showArchived && !room.IsRequest;
            }).ToList();
        }
    }

    public int RequestCount => _rooms.Count(r => r.IsRequest);

    void ScheduleMessageSearch()
    {
        _messageSearch?.Cancel();
        var q = _search.Trim();
        if (q.Length < 2) { MessageResults = new(); SearchingMessages = false; return; }
        SearchingMessages = true;
        var cts = _messageSearch = new CancellationTokenSource();
        _ = Task.Run(async () =>
        {
            try { await Task.Delay(250, cts.Token); } catch { return; }
            SearchResponse? resp = null;
            try { resp = await Engine.Shared.Request<SearchResponse>("GET", "/api/search", new Dictionary<string, string> { ["q"] = q, ["limit"] = "60" }); } catch { }
            Ui.Post(() =>
            {
                if (cts.IsCancellationRequested) return;
                MessageResults = resp?.Results ?? new();
                SearchingMessages = false;
            });
        });
    }

    public void Open(SearchResult result)
    {
        PendingJump = new JumpRequest(result.RoomId, result.Message.EventId, result.Message.Ts);
        SelectedRoomId = result.RoomId;
    }

    public string? ConnectionLabel => Status?.BridgeState?.StateEvent switch
    {
        "CONNECTING" => "Łączenie…",
        "TRANSIENT_DISCONNECT" => "Brak połączenia – ponawiam…",
        "BAD_CREDENTIALS" => "Sesja wygasła – zaloguj się ponownie",
        "UNKNOWN_ERROR" => "Problem z połączeniem",
        _ => null,
    };

    /// Called when the window is hidden to the tray: drop what's only needed for display.
    public void TrimMemory()
    {
        foreach (var c in _conversations.Values) c.ReleaseMessages();
        _recentRooms.Clear();
        ImageCache.Shared.Clear();
        GC.Collect();
    }

    void TrimConversations(string keep)
    {
        _recentRooms.Remove(keep);
        _recentRooms.Insert(0, keep);
        if (_recentRooms.Count <= KeptConversations) return;
        foreach (var id in _recentRooms.Skip(KeptConversations)) if (_conversations.TryGetValue(id, out var c)) c.ReleaseMessages();
        _recentRooms.RemoveRange(KeptConversations, _recentRooms.Count - KeptConversations);
    }

    /// Settings → "Reload all chats": the chat list and every chat's messages are read again from the
    /// engine; the open chat reloads right away, the others when next opened.
    public async Task ReloadAllChats()
    {
        foreach (var c in _conversations.Values) c.ReleaseMessages();
        await ReloadRooms();
        if (SelectedRoomId is { } id && _conversations.TryGetValue(id, out var open)) open.Activate();
    }

    public ConversationModel Conversation(string roomId)
    {
        if (_conversations.TryGetValue(roomId, out var c)) return c;
        c = new ConversationModel(roomId, this);
        _conversations[roomId] = c;
        return c;
    }

    // MARK: lifecycle

    bool _bootStarted;

    public void StartIfNeeded()
    {
        if (_bootStarted) return;
        _bootStarted = true;
        _ = Boot();
    }

    public async Task Boot()
    {
        Phase = Phase.Starting;
        try
        {
            await Engine.Shared.Start();
            await RefreshStatus();
            if (Status?.LoggedIn == true && Status.SessionEnded == true) await SessionDidEnd();
            else if (Status?.LoggedIn == true) { Phase = Phase.Ready; await ReloadRooms(); }
            else Phase = Phase.NeedsLogin;
            StartListening();
        }
        catch (Exception e)
        {
            FailMessage = e.Message;
            Phase = Phase.Failed;
        }
    }

    public async Task RefreshStatus()
    {
        Status = await Engine.Shared.Request<EngineStatus>("GET", "/api/status");
        Raise(nameof(ConnectionLabel));
    }

    void StartListening()
    {
        _listen?.Cancel();
        _listen = new CancellationTokenSource();
        _ = Task.Run(() => Engine.Shared.Listen(Handle, _listen.Token));
    }

    // MARK: login

    public async Task SubmitCookies(Dictionary<string, string> cookies)
    {
        LoginBusy = true;
        LoginError = null;
        try { await HandleLoginResponse(await Engine.Shared.Post("/api/login/cookies", new { cookies }, 120)); }
        catch (Exception e) { LoginError = e.Message; }
        finally { LoginBusy = false; }
    }

    public async Task SubmitPin(string pin)
    {
        LoginBusy = true;
        LoginError = null;
        try { await HandleLoginResponse(await Engine.Shared.Post("/api/login/pin", new { pin }, 180)); }
        catch (Exception e) { LoginError = e.Message; }
        finally { LoginBusy = false; }
    }

    async Task HandleLoginResponse(JsonNode resp)
    {
        switch (resp.Str("type"))
        {
            case "complete":
                SessionExpired = false;
                try { await RefreshStatus(); } catch { }
                Phase = Phase.Ready;
                await ReloadRooms();
                break;
            case "pin":
                Phase = Phase.Pin;
                break;
            default:
                LoginError = Loc.T("Nieoczekiwana odpowiedź logowania");
                break;
        }
    }

    /// set by the login view: clears the embedded browser's Facebook cookies
    public Func<Task>? ClearWebsiteData;

    public async Task SessionDidEnd()
    {
        if (SessionExpired) return;
        SessionExpired = true;
        if (ClearWebsiteData != null) await ClearWebsiteData();
        Phase = Phase.NeedsLogin;
    }

    public async Task Logout()
    {
        try { await Engine.Shared.Post("/api/logout"); } catch { }
        Rooms = new();
        _conversations.Clear();
        SelectedRoomId = null;
        try { await RefreshStatus(); } catch { }
        if (ClearWebsiteData != null) await ClearWebsiteData();
        Phase = Phase.NeedsLogin;
        UpdateBadge();
    }

    // MARK: rooms

    public async Task ReloadRooms()
    {
        RoomsResponse resp;
        try { resp = await Engine.Shared.Request<RoomsResponse>("GET", "/api/rooms"); } catch { return; }
        Rooms = resp.Rooms.OrderByDescending(r => r.LastTs).ToList();
        UpdateBadge();
        if (!_restoredLastRoom && _rooms.Count > 0)
        {
            _restoredLastRoom = true;
            if (SelectedRoomId == null && Prefs.LastRoom is { } last && _rooms.Any(r => r.RoomId == last)) SelectedRoomId = last;
        }
    }

    public void ScheduleRoomsReload(int delayMs = 250)
    {
        _roomsReload?.Cancel();
        var cts = _roomsReload = new CancellationTokenSource();
        _ = DelayThen(delayMs, cts.Token, ReloadRooms);
    }

    static async Task DelayThen(int ms, CancellationToken ct, Func<Task> then)
    {
        try { await Task.Delay(ms, ct); } catch { return; }
        await then();
    }

    public void UpdateBadge()
    {
        PruneHidden();
        var n = _rooms.Count(r => r.IsUnread && !r.IsMuted && !r.Archived && !r.IsRequest && !IsHidden(r));
        BadgeChanged?.Invoke(n);
    }

    void PatchRoom(string roomId, Action<Room> change)
    {
        var r = _rooms.FirstOrDefault(x => x.RoomId == roomId);
        if (r == null) return;
        change(r);
        Rooms = _rooms.ToList();
        UpdateBadge();
    }

    public void MarkRead(string roomId)
    {
        if (_rooms.FirstOrDefault(r => r.RoomId == roomId) is { IsUnread: true }) PatchRoom(roomId, r => { r.Unread = 0; r.MarkedUnread = false; });
        _ = Fire($"/api/rooms/{roomId}/read");
    }

    public void MarkUnread(string roomId)
    {
        PatchRoom(roomId, r => r.MarkedUnread = true);
        _ = Fire($"/api/rooms/{roomId}/unread");
    }

    static async Task Fire(string path, object? body = null)
    {
        try { await Engine.Shared.Post(path, body); } catch { }
    }

    public void SetMuted(string roomId, bool muted, int minutes = 0)
    {
        _ = Task.Run(async () =>
        {
            await Fire($"/api/rooms/{roomId}/mute", new { muted, minutes });
            Ui.Post(() => _ = ReloadRooms());
        });
    }

    List<ThemeInfo> _themes = new();
    public List<ThemeInfo> Themes { get => _themes; set => Set(ref _themes, value); }

    public async Task LoadThemes()
    {
        try { Themes = (await Engine.Shared.Request<ThemesResponse>("GET", "/api/themes")).Themes; } catch { }
    }

    public List<string> TypingNames(string roomId)
    {
        var now = DateTime.Now;
        return _typing.TryGetValue(roomId, out var d) ? d.Values.Where(v => v.Until > now).Select(v => v.Name).ToList() : new();
    }

    // MARK: management

    public async Task Forward(Message msg, string roomId) =>
        await Engine.Shared.Post($"/api/rooms/{roomId}/forward", new { event_id = msg.EventId });

    public async Task<List<Person>> SearchPeople(string q) =>
        (await Engine.Shared.Request<PeopleResponse>("GET", "/api/people", new Dictionary<string, string> { ["q"] = q })).Results;

    public async Task OpenDm(Person person)
    {
        if (_rooms.FirstOrDefault(r => r.IsDm && (r.DmUserId == person.Mxid || r.DmUserId == person.Id)) is { } existing)
        {
            SelectedRoomId = existing.RoomId;
            return;
        }
        var resp = await Engine.Shared.Post("/api/chats/dm", new { user_id = string.IsNullOrEmpty(person.Mxid) ? person.Id : person.Mxid }, 60);
        if (resp.Str("room_id") is { } id) await OpenNewRoom(id);
    }

    public async Task CreateGroup(List<Person> people, string name)
    {
        var ids = people.Select(p => string.IsNullOrEmpty(p.Mxid) ? p.Id : p.Mxid).ToList();
        var resp = await Engine.Shared.Post("/api/chats/group", new { user_ids = ids, name }, 90);
        if (resp.Str("room_id") is { } id) await OpenNewRoom(id);
    }

    async Task OpenNewRoom(string roomId)
    {
        for (var i = 0; i < 20; i++)
        {
            await ReloadRooms();
            if (_rooms.Any(r => r.RoomId == roomId)) break;
            await Task.Delay(300);
        }
        ShowArchived = false;
        ShowRequests = false;
        Search = "";
        SelectedRoomId = roomId;
    }

    public async Task DeleteChat(Room room)
    {
        if (!await Dialogs.ConfirmDestructive(Loc.F("Usunąć czat „%@”?", room.DisplayName),
                Loc.T("Cała rozmowa zniknie z twojej skrzynki, także w Messengerze na telefonie. Tego nie da się cofnąć."),
                Loc.T("Usuń czat"))) return;
        try
        {
            await Engine.Shared.Post($"/api/rooms/{room.RoomId}/delete", null, 60);
            Rooms = _rooms.Where(r => r.RoomId != room.RoomId).ToList();
            if (SelectedRoomId == room.RoomId) SelectedRoomId = null;
            UpdateBadge();
        }
        catch (Exception e) { await Dialogs.ShowError(Loc.T("Nie udało się usunąć czatu"), e); }
    }

    public async Task LeaveChat(Room room)
    {
        if (!await Dialogs.ConfirmDestructive(Loc.F("Opuścić czat „%@”?", room.DisplayName),
                Loc.T("Nie będziesz już otrzymywać wiadomości z tej grupy. Pozostałe osoby zobaczą, że ją opuszczasz."),
                Loc.T("Opuść czat"))) return;
        try { await Engine.Shared.Post($"/api/rooms/{room.RoomId}/leave", null, 60); }
        catch (Exception e) { await Dialogs.ShowError(Loc.T("Nie udało się opuścić czatu"), e); }
    }

    public async Task AcceptRequest(string roomId)
    {
        PatchRoom(roomId, r => r.Request = false);
        try { await Engine.Shared.Post($"/api/rooms/{roomId}/accept"); }
        catch (Exception e)
        {
            await ReloadRooms();
            await Dialogs.ShowError(Loc.T("Nie udało się zaakceptować prośby"), e);
        }
    }

    /// Blocks or unblocks someone on Messenger. `userId` null means the other person in a 1:1 chat.
    public async Task SetBlocked(Room room, string? userId, string name, bool block)
    {
        if (block && !await Dialogs.ConfirmDestructive(Loc.F("Zablokować: %@?", name),
                Loc.T("Ta osoba nie będzie mogła pisać do ciebie ani do ciebie dzwonić w Messengerze. Możesz ją później odblokować."),
                Loc.T("Zablokuj"))) return;
        var body = new Dictionary<string, object> { ["block"] = block };
        if (userId != null) body["user_id"] = userId;
        try { await Engine.Shared.Post($"/api/rooms/{room.RoomId}/block", body); }
        catch (Exception e) { await Dialogs.ShowError(Loc.T(block ? "Nie udało się zablokować" : "Nie udało się odblokować"), e); }
    }

    // MARK: live events

    public event Action<string, string, string, bool, string>? Notify;

    void Handle(string type, JsonObject data)
    {
        var roomId = data.Str("room_id");
        switch (type)
        {
            case "ws_connected":
                WsConnected = true;
                _ = Task.Run(async () =>
                {
                    try { await RefreshStatusOnUi(); } catch { }
                    Ui.Post(async () =>
                    {
                        await ReloadRooms();
                        foreach (var c in _conversations.Values.Where(c => c.IsLoaded).ToList()) await c.Reload();
                    });
                });
                break;
            case "event":
            {
                if (roomId == null || data.Str("event_id") is not { } eventId) return;
                ScheduleRoomsReload();
                if (_conversations.TryGetValue(roomId, out var c) && c.IsLoaded) c.HandleEvent(eventId);
                if (data.Str("sender") is { } sender && _typing.TryGetValue(roomId, out var t) && t.Remove(sender)) Raise("Typing");
                var reaction = data.Str("reaction");
                var visible = IsRoomVisible?.Invoke(roomId) ?? false;
                // a reaction to my message in the chat being looked at is seen right away (muted or not)
                if (reaction != null && visible) MarkRead(roomId);
                if (data.Bool("notify") == true && !visible)
                    Notify?.Invoke(roomId, data.Str("room_name") ?? "", data.Str("sender_name") ?? "", data.Bool("is_dm") ?? true,
                        reaction != null ? Loc.F("Zareagował(a) %@ na Twoją wiadomość", reaction) : data.Str("preview") ?? "");
                break;
            }
            case "room_changed":
            {
                ScheduleRoomsReload();
                if (roomId != null && data.Bool("backfill") == true && _conversations.TryGetValue(roomId, out var c) && c.IsLoaded) c.ScheduleReload();
                break;
            }
            case "room_settings":
            {
                ScheduleRoomsReload();
                if (roomId != null && _conversations.TryGetValue(roomId, out var c))
                {
                    _ = c.LoadSettings();
                    if (c.IsLoaded) c.ScheduleReload();
                    _ = c.LoadMembers();
                }
                break;
            }
            case "themes_changed": _ = LoadThemes(); break;
            case "room_deleted": ScheduleRoomsReload(); break;
            case "profile": ScheduleRoomsReload(1000); break;
            case "message_status":
            {
                if (roomId != null && data.Str("event_id") is { } eventId && _conversations.TryGetValue(roomId, out var c))
                    c.UpdateStatus(eventId, data.Str("status") ?? "sent", data.Str("error"));
                break;
            }
            case "receipt":
            {
                if (roomId == null) return;
                if (data.Str("user_id") == "@me:local") ScheduleRoomsReload();
                else if (_conversations.TryGetValue(roomId, out var c)) c.ScheduleReceiptsReload();
                break;
            }
            case "typing":
            {
                if (roomId == null || data.Str("user_id") is not { } user || user == "@me:local") return;
                if (data.Bool("typing") == true)
                {
                    var ms = data.Num("timeout_ms") ?? 15000;
                    var name = _conversations.TryGetValue(roomId, out var c) ? c.MemberName(user) : "";
                    if (!_typing.TryGetValue(roomId, out var d)) _typing[roomId] = d = new();
                    var until = DateTime.Now.AddMilliseconds(ms);
                    d[user] = (name, until);
                    Raise("Typing");
                    _ = DelayThen((int)ms + 200, default, () =>
                    {
                        if (_typing.TryGetValue(roomId, out var dd) && dd.TryGetValue(user, out var e) && e.Until <= DateTime.Now) { dd.Remove(user); Raise("Typing"); }
                        return Task.CompletedTask;
                    });
                }
                else if (_typing.TryGetValue(roomId, out var d) && d.Remove(user)) Raise("Typing");
                break;
            }
            case "bridge_state":
                _ = Task.Run(async () =>
                {
                    try { await RefreshStatusOnUi(); } catch { }
                    Ui.Post(async () => { if (Status?.SessionEnded == true && Phase == Phase.Ready) await SessionDidEnd(); });
                });
                break;
            case "logged_out":
                Phase = Phase.NeedsLogin;
                break;
        }
    }

    async Task RefreshStatusOnUi()
    {
        var s = await Engine.Shared.Request<EngineStatus>("GET", "/api/status");
        Ui.Post(() => { Status = s; Raise(nameof(ConnectionLabel)); });
    }
}
