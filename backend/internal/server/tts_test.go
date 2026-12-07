//go:build !windows

package server

import (
	"context"
	"net/http/httptest"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/emasterdep200/taire/backend/internal/config"
	"github.com/emasterdep200/taire/backend/internal/history"
	"github.com/emasterdep200/taire/backend/internal/tts"
)

type fakeVoice struct {
	mu    sync.Mutex
	voice tts.Voice
	rate  float64
}

func (f *fakeVoice) Check() error { return nil }
func (f *fakeVoice) Synthesize(_ context.Context, text string) ([]int16, int, error) {
	return make([]int16, len(text)*20), 1000, nil // 20 ms per char
}
func (f *fakeVoice) Voices() []tts.Voice {
	return []tts.Voice{{ID: "es_MX-fake-medium", Language: "es_MX"}, {ID: "en_US-fake-medium", Language: "en_US"}}
}
func (f *fakeVoice) Configure(id string, rate float64) (tts.Voice, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, v := range f.Voices() {
		if v.ID == id || id == "" || strings.HasPrefix(v.Language, id) {
			f.voice, f.rate = v, rate
			return v, nil
		}
	}
	return tts.Voice{}, context.Canceled
}
func (f *fakeVoice) Current() (tts.Voice, float64) {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.voice, f.rate
}

// fakeSpeakers plays in real time and honours pause/clear.
type fakeSpeakers struct {
	mu     sync.Mutex
	paused bool
	cur    chan struct{}
}

func (o *fakeSpeakers) Play(s []int16, rate int) (<-chan struct{}, error) {
	done := make(chan struct{})
	o.mu.Lock()
	o.cur = done
	o.mu.Unlock()
	go func() {
		left := time.Duration(len(s)) * time.Second / time.Duration(rate)
		for left > 0 {
			time.Sleep(5 * time.Millisecond)
			o.mu.Lock()
			if o.cur != done {
				o.mu.Unlock()
				return
			}
			if !o.paused {
				left -= 5 * time.Millisecond
			}
			o.mu.Unlock()
		}
		o.mu.Lock()
		if o.cur == done {
			close(done)
			o.cur = nil
		}
		o.mu.Unlock()
	}()
	return done, nil
}
func (o *fakeSpeakers) Clear() {
	o.mu.Lock()
	defer o.mu.Unlock()
	if o.cur != nil {
		close(o.cur)
		o.cur = nil
	}
}
func (o *fakeSpeakers) SetPaused(p bool)  { o.mu.Lock(); o.paused = p; o.mu.Unlock() }
func (o *fakeSpeakers) SetVolume(float32) {}

func ttsState(state string) func(map[string]any) bool {
	return func(m map[string]any) bool { return m["ev"] == "tts_state" && m["state"] == state }
}

func TestTTSOverWebSocket(t *testing.T) {
	t.Setenv("SHELL", "/bin/sh")
	store, err := history.Open(filepath.Join(t.TempDir(), "h.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	s := New("secret", shManager, Options{
		Store:   store,
		Capture: &fakeCapture{samples: tone(1)}, STT: &fakeSTT{},
		TTS: &fakeVoice{}, Output: &fakeSpeakers{}, TTSConfig: config.TTS{Voice: "es", Rate: 1.2},
	})
	defer s.Shutdown()
	ts := httptest.NewServer(s.Handler())
	defer ts.Close()
	c := dial(t, "ws"+strings.TrimPrefix(ts.URL, "http")+"/ws?token=secret")
	c.next(func(m map[string]any) bool { return m["ev"] == "hello" })

	st := c.call(map[string]any{"id": 1, "op": "tts.status"})["tts"].(map[string]any)
	if st["available"] != true || st["voice"] != "es_MX-fake-medium" || st["rate"] != 1.2 {
		t.Fatalf("status %v", st)
	}
	r := c.call(map[string]any{"id": 2, "op": "tts.config", "voice": "en", "rate": 1.5, "volume": 0.5})
	if r["voice"] != "en_US-fake-medium" {
		t.Fatalf("config %v", r)
	}

	pane := uint32(c.call(map[string]any{"id": 3, "op": "spawn", "workspaceId": 1})["paneId"].(float64))
	r = c.call(map[string]any{"id": 4, "op": "tts.enqueue", "paneId": pane, "text": "Compilación lista. Cero errores."})
	if r["queued"] != float64(2) {
		t.Fatalf("enqueue %v", r)
	}
	c.waitEvent(ttsState("speaking"))

	// Recording pauses speech (anti-echo) and resumes afterwards.
	c.call(map[string]any{"id": 5, "op": "stt.start"})
	c.waitEvent(ttsState("paused"))
	c.call(map[string]any{"id": 6, "op": "stt.stop"})
	c.waitEvent(ttsState("speaking"))
	c.waitEvent(ttsState("idle"))

	store.Flush()
	rows, _ := store.Search(context.Background(), history.Query{Kinds: []string{history.KindTTSSpoken}})
	if len(rows) != 2 || rows[1].Content != "Compilación lista." {
		t.Fatalf("tts_spoken rows %+v", rows)
	}

	// Stop cuts immediately; replay (tts.speak) is not logged.
	c.call(map[string]any{"id": 7, "op": "tts.speak", "text": "Una frase larga para cortarla a la mitad sin piedad."})
	c.waitEvent(ttsState("speaking"))
	c.call(map[string]any{"id": 8, "op": "tts.stop"})
	c.waitEvent(ttsState("idle"))
	store.Flush()
	rows, _ = store.Search(context.Background(), history.Query{Kinds: []string{history.KindTTSSpoken}})
	if len(rows) != 2 {
		t.Fatalf("replay was logged: %d rows", len(rows))
	}
}
