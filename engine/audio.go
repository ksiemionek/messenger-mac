package main

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// sendableAudio returns an audio file in a form Messenger accepts (m4a, mp3 or wav), converting it with the
// tools macOS comes with if needed. An empty type means it can only go as an ordinary file.
func sendableAudio(ctx context.Context, data []byte, name, mimeType string) ([]byte, string, string) {
	switch {
	case len(data) > 12 && string(data[4:8]) == "ftyp":
		// macOS calls these audio/mp4a-latm or audio/x-m4a
		return data, name, "audio/mp4"
	case len(data) > 12 && string(data[:4]) == "RIFF" && string(data[8:12]) == "WAVE":
		return data, name, "audio/wav"
	case bytes.HasPrefix(data, []byte("ID3")) || mimeType == "audio/mpeg" || mimeType == "audio/mp3":
		return data, name, "audio/mpeg"
	}
	var out []byte
	withAudioFile(data, name, func(path string) {
		ctx, cancel := context.WithTimeout(ctx, time.Minute)
		defer cancel()
		converted := filepath.Join(filepath.Dir(path), "converted.m4a")
		if exec.CommandContext(ctx, "/usr/bin/afconvert", "-f", "m4af", "-d", "aac", path, converted).Run() == nil {
			out, _ = os.ReadFile(converted)
		}
	})
	if len(out) == 0 {
		return data, name, ""
	}
	return out, strings.TrimSuffix(name, filepath.Ext(name)) + ".m4a", "audio/mp4"
}

var afinfoDuration = regexp.MustCompile(`estimated duration: ([0-9.]+) sec`)

// audioDurationMS is the length of an audio file, or 0 if it can't be told.
func audioDurationMS(ctx context.Context, data []byte, name string) (ms int) {
	withAudioFile(data, name, func(path string) {
		ctx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		info, _ := exec.CommandContext(ctx, "/usr/bin/afinfo", path).Output()
		if m := afinfoDuration.FindSubmatch(info); m != nil {
			sec, _ := strconv.ParseFloat(string(m[1]), 64)
			ms = int(sec * 1000)
		}
	})
	return
}

func withAudioFile(data []byte, name string, use func(path string)) {
	dir, err := os.MkdirTemp("", "messenger-audio")
	if err != nil {
		return
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "audio"+strings.ToLower(filepath.Ext(name)))
	if os.WriteFile(path, data, 0o600) == nil {
		use(path)
	}
}
