package main

import (
	"encoding/json"
	"net/http"
	"strconv"
	"strings"

	"maunium.net/go/mautrix/id"
)

// foldText lowercases and drops Polish diacritics, so "zolw" finds "Żółw".
var foldRepl = strings.NewReplacer("ą", "a", "ć", "c", "ę", "e", "ł", "l", "ń", "n", "ó", "o", "ś", "s", "ź", "z", "ż", "z")

func foldText(s string) string { return foldRepl.Replace(strings.ToLower(s)) }

type SearchResult struct {
	RoomID  id.RoomID `json:"room_id"`
	Message *Message  `json:"message"`
}

// handleSearch finds text messages containing q (newest first), in one chat (?room=) or in all of them.
// Results come in pages: ?offset= skips matches, and "next" in the reply is the offset of the next page,
// missing after the last one. In one chat "total" counts every match.
func (e *Engine) handleSearch(w http.ResponseWriter, r *http.Request) {
	query := r.URL.Query()
	needle := foldText(strings.TrimSpace(query.Get("q")))
	results := []SearchResult{}
	if len([]rune(needle)) < 2 {
		writeJSON(w, http.StatusOK, map[string]any{"results": results})
		return
	}
	limit, _ := strconv.Atoi(query.Get("limit"))
	if limit <= 0 || limit > 200 {
		limit = 50
	}
	offset, _ := strconv.Atoi(query.Get("offset"))
	offset = max(offset, 0)
	ctx := r.Context()
	q := `SELECT event_id, room_id, content, rel_type, rel_target FROM lm_event
		WHERE type='m.room.message' AND redacted=0 AND rel_type IN ('', 'm.replace')`
	var args []any
	room := query.Get("room")
	if room != "" {
		q += " AND room_id=$1"
		args = append(args, room)
	}
	q += " ORDER BY ts DESC, seq DESC"
	rows, err := e.store.db.Query(ctx, q, args...)
	if err != nil {
		writeErr(w, http.StatusInternalServerError, err)
		return
	}
	type hit struct {
		event id.EventID
		room  id.RoomID
	}
	var hits []hit
	// whether the newest text of an edited message matches; rows come newest first, so the edits of a
	// message are seen before the message itself, which then goes by its newest edit
	edited := make(map[id.EventID]bool)
	for rows.Next() {
		var evID, roomID, relType, relTarget string
		var content []byte
		if err := rows.Scan(&evID, &roomID, &content, &relType, &relTarget); err != nil {
			continue
		}
		type body struct {
			MsgType string `json:"msgtype"`
			Body    string `json:"body"`
		}
		var c struct {
			body
			New *body `json:"m.new_content"`
		}
		if json.Unmarshal(content, &c) != nil {
			continue
		}
		matches := func(b body) bool {
			return (b.MsgType == "m.text" || b.MsgType == "m.emote") && strings.Contains(foldText(stripReplyFallback(b.Body)), needle)
		}
		if relType == "m.replace" {
			if _, newer := edited[id.EventID(relTarget)]; !newer && c.New != nil {
				edited[id.EventID(relTarget)] = matches(*c.New)
			}
			continue
		}
		match, wasEdited := edited[id.EventID(evID)]
		if !wasEdited {
			match = matches(c.body)
		}
		if !match {
			continue
		}
		hits = append(hits, hit{id.EventID(evID), id.RoomID(roomID)})
		// across all chats only this page is needed (plus one match, to know there's a next page)
		if room == "" && len(hits) > offset+limit {
			break
		}
	}
	rows.Close()
	end := min(offset+limit, len(hits))
	for _, h := range hits[min(offset, end):end] {
		m, err := e.lm.Message(ctx, h.event)
		if err != nil || m == nil || m.Deleted {
			continue
		}
		results = append(results, SearchResult{h.room, m})
	}
	reply := map[string]any{"results": results}
	if end < len(hits) {
		reply["next"] = end
	}
	if room != "" {
		reply["total"] = len(hits)
	}
	writeJSON(w, http.StatusOK, reply)
}
