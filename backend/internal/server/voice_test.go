//go:build !windows

package server

import (
	"context"
	"encoding/json"
	"math"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/emasterdep200/taire/backend/internal/audio"
)

type fakeCapture struct {
	mu      sync.Mutex
	samples []int16
	active  bool
}

func (f *fakeCapture) Start(_ time.Duration, onLevel func(float32)) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.active {
		return audio.ErrBusy
	}
	f.active = true
	go onLevel(0.2)
	return nil
}

func (f *fakeCapture) Stop() ([]int16, error) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.active = false
	return f.samples, nil
}

func (f *fakeCapture) Close() {}

type fakeSTT struct {
	gotLang string
	delay   time.Duration
}

func (f *fakeSTT) Check() error { return nil }
func (f *fakeSTT) Warmup()      {}
func (f *fakeSTT) Transcribe(ctx context.Context, wav []byte, lang string) (string, error) {
	f.gotLang = lang
	select {
	case <-time.After(f.delay):
	case <-ctx.Done():
		return "", ctx.Err()
	}
	return "lista los archivos", nil
}
func (f *fakeSTT) Model() string    { return "fake.bin" }
func (f *fakeSTT) Language() string { return "es" }
func (f *fakeSTT) Stop()            {}

func tone(secs float64) []int16 {
	s := make([]int16, int(secs*audio.SampleRate))
	for i := range s {
		s[i] = int16(8000 * math.Sin(2*math.Pi*220*float64(i)/audio.SampleRate))
	}
	return s
}

func voiceClient(t *testing.T, capt *fakeCapture, eng *fakeSTT) *testClient {
	s := New("secret", shManager, Options{Capture: capt, STT: eng})
	t.Cleanup(s.Shutdown)
	ts := httptest.NewServer(s.Handler())
	t.Cleanup(ts.Close)
	c := dial(t, "ws"+strings.TrimPrefix(ts.URL, "http")+"/ws?token=secret")
	c.next(func(m map[string]any) bool { return m["ev"] == "hello" })
	return c
}

func isState(state string) func(map[string]any) bool {
	return func(m map[string]any) bool { return m["ev"] == "stt_state" && m["state"] == state }
}

func TestVoiceRecordAndTranscribe(t *testing.T) {
	capt := &fakeCapture{samples: tone(1.5)}
	eng := &fakeSTT{}
	c := voiceClient(t, capt, eng)

	st := c.call(map[string]any{"id": 1, "op": "stt.status"})["stt"].(map[string]any)
	if st["available"] != true || st["model"] != "fake.bin" {
		t.Fatalf("status %v", st)
	}

	c.call(map[string]any{"id": 2, "op": "stt.start"})
	c.waitEvent(isState("recording"))
	c.waitEvent(func(m map[string]any) bool { return m["ev"] == "stt_level" })

	// A second start while recording is rejected.
	b, _ := jsonMarshal(map[string]any{"id": 3, "op": "stt.start"})
	c.ws.Write(c.ctx, 1, b)
	busy := c.waitEvent(func(m map[string]any) bool { return m["id"] == float64(3) })
	if busy["error"] == nil {
		t.Fatalf("expected busy error: %v", busy)
	}

	res := c.call(map[string]any{"id": 4, "op": "stt.stop", "language": "en"})
	if res["text"] != "lista los archivos" || eng.gotLang != "en" {
		t.Fatalf("stop result %v lang=%q", res, eng.gotLang)
	}
	if res["durationMs"] != float64(1500) {
		t.Fatalf("duration %v", res["durationMs"])
	}
}

func TestVoiceSkipsSilenceAndTaps(t *testing.T) {
	for name, samples := range map[string][]int16{
		"silence":   make([]int16, audio.SampleRate),
		"too_short": tone(0.1),
	} {
		t.Run(name, func(t *testing.T) {
			c := voiceClient(t, &fakeCapture{samples: samples}, &fakeSTT{})
			c.call(map[string]any{"id": 1, "op": "stt.start"})
			res := c.call(map[string]any{"id": 2, "op": "stt.stop"})
			if res["skipped"] != name || res["text"] != "" {
				t.Fatalf("got %v", res)
			}
		})
	}
}

func TestVoiceCancelDuringTranscription(t *testing.T) {
	c := voiceClient(t, &fakeCapture{samples: tone(1)}, &fakeSTT{delay: 10 * time.Second})
	c.call(map[string]any{"id": 1, "op": "stt.start"})
	b, _ := jsonMarshal(map[string]any{"id": 2, "op": "stt.stop"})
	c.ws.Write(c.ctx, 1, b)
	c.waitEvent(isState("transcribing"))
	c.call(map[string]any{"id": 3, "op": "stt.cancel"})
	res := c.waitEvent(func(m map[string]any) bool { return m["id"] == float64(2) })
	if res["skipped"] != "cancelled" {
		t.Fatalf("got %v", res)
	}
	c.waitEvent(isState("idle"))
	// and we can record again
	c.call(map[string]any{"id": 4, "op": "stt.start"})
}

func jsonMarshal(v any) ([]byte, error) { return json.Marshal(v) }
