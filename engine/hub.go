package main

import (
	"encoding/json"
	"sync"
)

// Hub fans out live updates to connected UI websockets.
type Hub struct {
	lock sync.Mutex
	subs map[chan []byte]struct{}
}

func NewHub() *Hub { return &Hub{subs: make(map[chan []byte]struct{})} }

func (h *Hub) Subscribe() chan []byte {
	ch := make(chan []byte, 512)
	h.lock.Lock()
	h.subs[ch] = struct{}{}
	h.lock.Unlock()
	return ch
}

func (h *Hub) Unsubscribe(ch chan []byte) {
	h.lock.Lock()
	delete(h.subs, ch)
	h.lock.Unlock()
}

func (h *Hub) Emit(kind string, data any) {
	payload, err := json.Marshal(map[string]any{"type": kind, "data": data})
	if err != nil {
		return
	}
	h.lock.Lock()
	defer h.lock.Unlock()
	for ch := range h.subs {
		select {
		case ch <- payload:
		default:
			// slow consumer: drop; UI resyncs on reconnect
		}
	}
}
