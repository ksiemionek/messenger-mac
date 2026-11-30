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
	ctx := r.Context()
	q := `SELECT event_id, room_id, content, rel_type, rel_target FROM lm_event
		WHERE type='m.room.message' AND redacted=0 AND rel_type IN ('', 'm.replace')`
	var args []any
	if room := query.Get("room"); room != "" {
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
	seen := make(map[id.EventID]bool)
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
		b, target := c.body, id.EventID(evID)
		if relType == "m.replace" {
			if c.New == nil {
				continue
			}
			b, target = *c.New, id.EventID(relTarget)
		}
		if b.MsgType != "m.text" && b.MsgType != "m.emote" {
			continue
		}
		if seen[target] || !strings.Contains(foldText(stripReplyFallback(b.Body)), needle) {
			continue
		}
		seen[target] = true
		hits = append(hits, hit{target, id.RoomID(roomID)})
		// a few spare hits, since an edited message may no longer contain the text
		if len(hits) >= limit+10 {
			break
		}
	}
	rows.Close()
	for _, h := range hits {
		m, err := e.lm.Message(ctx, h.event)
		if err != nil || m == nil || m.Deleted || !strings.Contains(foldText(m.Body), needle) {
			continue
		}
		results = append(results, SearchResult{h.room, m})
		if len(results) >= limit {
			break
		}
	}
	writeJSON(w, http.StatusOK, map[string]any{"results": results})
}
