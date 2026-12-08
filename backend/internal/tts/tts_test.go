package tts

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/emasterdep200/taire/backend/internal/config"
)

// fakeEngine returns 10 ms of "audio" per character.
type fakeEngine struct {
	mu    sync.Mutex
	texts []string
	delay time.Duration
}

func (f *fakeEngine) Check() error { return nil }
func (f *fakeEngine) Synthesize(ctx context.Context, text string) ([]int16, int, error) {
	f.mu.Lock()
	f.texts = append(f.texts, text)
	f.mu.Unlock()
	select {
	case <-time.After(f.delay):
	case <-ctx.Done():
		return nil, 0, ctx.Err()
	}
	return make([]int16, len(text)*10), 1000, nil
}

// fakeOut "plays" a clip in len(samples)/rate seconds.
type fakeOut struct {
	mu     sync.Mutex
	paused bool
	clips  []chan struct{}
}

func (f *fakeOut) Play(s []int16, rate int) (<-chan struct{}, error) {
	done := make(chan struct{})
	f.mu.Lock()
	f.clips = append(f.clips, done)
	f.mu.Unlock()
	go func() {
		remaining := time.Duration(len(s)) * time.Second / time.Duration(rate)
		for remaining > 0 {
			time.Sleep(5 * time.Millisecond)
			f.mu.Lock()
			if !f.paused {
				remaining -= 5 * time.Millisecond
			}
			cleared := f.clips == nil
			f.mu.Unlock()
			if cleared {
				return
			}
		}
		f.mu.Lock()
		f.finish(done)
		f.mu.Unlock()
	}()
	return done, nil
}

func (f *fakeOut) finish(done chan struct{}) {
	for i, c := range f.clips {
		if c == done {
			close(c)
			f.clips = append(f.clips[:i], f.clips[i+1:]...)
			return
		}
	}
}

func (f *fakeOut) Clear() {
	f.mu.Lock()
	defer f.mu.Unlock()
	for _, c := range f.clips {
		close(c)
	}
	f.clips = nil
}
func (f *fakeOut) SetPaused(p bool)  { f.mu.Lock(); f.paused = p; f.mu.Unlock() }
func (f *fakeOut) SetVolume(float32) {}

type recorder struct {
	mu     sync.Mutex
	spoken []Item
	states []State
}

func newSpeaker(t *testing.T, eng *fakeEngine) (*Speaker, *fakeOut, *recorder) {
	out := &fakeOut{}
	rec := &recorder{}
	s := NewSpeaker(eng, out, 5)
	s.OnSpoken = func(it Item) { rec.mu.Lock(); rec.spoken = append(rec.spoken, it); rec.mu.Unlock() }
	s.OnState = func(st State) { rec.mu.Lock(); rec.states = append(rec.states, st); rec.mu.Unlock() }
	t.Cleanup(s.Close)
	return s, out, rec
}

func (r *recorder) spokenTexts() []string {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []string
	for _, it := range r.spoken {
		out = append(out, it.Text)
	}
	return out
}

func waitIdle(t *testing.T, s *Speaker) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		if s.Status().State == StateIdle {
			return
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("not idle: %+v", s.Status())
}

func TestSpeaksSentencesInOrder(t *testing.T) {
	s, _, rec := newSpeaker(t, &fakeEngine{})
	q, dropped := s.Enqueue(3, "Primera frase. Segunda frase.\n───────\nTercera línea")
	if q != 3 || dropped != 0 {
		t.Fatalf("queued=%d dropped=%d", q, dropped)
	}
	waitIdle(t, s)
	got := rec.spokenTexts()
	want := []string{"Primera frase.", "Segunda frase.", "Tercera línea"}
	if len(got) != 3 || got[0] != want[0] || got[1] != want[1] || got[2] != want[2] {
		t.Fatalf("spoken %q", got)
	}
	if rec.spoken[0].PaneID != 3 {
		t.Fatal("pane id lost")
	}
}

func TestQueueLimit(t *testing.T) {
	s, _, _ := newSpeaker(t, &fakeEngine{delay: 50 * time.Millisecond})
	q, dropped := s.Enqueue(1, "Uno. Dos. Tres. Cuatro. Cinco. Seis. Siete.")
	if q+dropped != 7 || dropped == 0 {
		t.Fatalf("queued=%d dropped=%d", q, dropped)
	}
}

func TestStopCutsEverything(t *testing.T) {
	s, _, rec := newSpeaker(t, &fakeEngine{})
	s.Enqueue(1, "Una frase bastante larga para que tarde en sonar. Otra frase. Y otra más.")
	time.Sleep(100 * time.Millisecond)
	if s.Status().State != StateSpeaking {
		t.Fatalf("state %+v", s.Status())
	}
	start := time.Now()
	s.Stop()
	waitIdle(t, s)
	if time.Since(start) > 200*time.Millisecond {
		t.Fatal("stop was not immediate")
	}
	if n := len(rec.spokenTexts()); n != 0 {
		t.Fatalf("spoken after stop: %d", n)
	}
	// Still usable afterwards.
	s.Enqueue(1, "Hola.")
	waitIdle(t, s)
	if got := rec.spokenTexts(); len(got) != 1 || got[0] != "Hola." {
		t.Fatalf("after stop: %q", got)
	}
}

func TestSkipMovesToNext(t *testing.T) {
	s, _, rec := newSpeaker(t, &fakeEngine{})
	s.Enqueue(1, "Esta primera frase es larga y la vamos a saltar. Segunda.")
	time.Sleep(80 * time.Millisecond)
	s.Skip()
	waitIdle(t, s)
	if got := rec.spokenTexts(); len(got) != 1 || got[0] != "Segunda." {
		t.Fatalf("spoken %q", got)
	}
}

func TestPauseAndHold(t *testing.T) {
	s, _, rec := newSpeaker(t, &fakeEngine{})
	s.Hold(true) // mic recording
	s.Enqueue(1, "Hola mundo.")
	time.Sleep(300 * time.Millisecond)
	if st := s.Status(); st.State != StatePaused {
		t.Fatalf("expected paused while held, got %+v", st)
	}
	s.SetPaused(true)
	s.Hold(false)
	time.Sleep(200 * time.Millisecond)
	if len(rec.spokenTexts()) != 0 {
		t.Fatal("spoke while user-paused")
	}
	s.SetPaused(false)
	waitIdle(t, s)
	if len(rec.spokenTexts()) != 1 {
		t.Fatal("did not resume")
	}
}

func TestStopPaneKeepsOthers(t *testing.T) {
	s, _, rec := newSpeaker(t, &fakeEngine{delay: 30 * time.Millisecond})
	s.SetPaused(true)
	s.Enqueue(1, "Del panel uno.")
	s.Enqueue(2, "Del panel dos.")
	s.Enqueue(1, "Otra del uno.")
	s.StopPane(1)
	s.SetPaused(false)
	waitIdle(t, s)
	for _, it := range rec.spoken {
		if it.PaneID == 1 && it.Text == "Otra del uno." {
			t.Fatalf("pane 1 still spoke: %+v", rec.spoken)
		}
	}
}

func TestLegacyConfigAndWAV(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "es_MX-test-medium.onnx"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(dir, "es_MX-test-medium.onnx.json"), []byte(
		`{"audio":{"sample_rate":22050},"language":{"code":"es_MX"},"phoneme_id_map":{"a":[1],"aɪ":[161]}}`), 0o644)
	p, err := NewPiper("/nonexistent/piper", dir)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	vs := p.Voices()
	if len(vs) != 1 || vs[0].Language != "es_MX" || vs[0].SampleRate != 22050 || vs[0].Name != "test (medium)" {
		t.Fatalf("voices %+v", vs)
	}
	if p.Check() == nil {
		t.Fatal("missing binary not reported")
	}
	cfg, err := p.legacyConfig(vs[0])
	if err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(cfg)
	if string(b) == "" || contains(string(b), "aɪ") || !contains(string(b), `"a":[1]`) {
		t.Fatalf("legacy config %s", b)
	}
	if v, err := p.Configure("es", 9); err != nil || v.ID != "es_MX-test-medium" {
		t.Fatalf("configure %v %v", v, err)
	}
	if _, rate := p.Current(); rate != 2.5 {
		t.Fatalf("rate not clamped: %v", rate)
	}
}

func contains(s, sub string) bool { return strings.Contains(s, sub) }

// TestRealPiper synthesizes with the installed piper (scripts/setup-tts.sh).
func TestRealPiper(t *testing.T) {
	if testing.Short() {
		t.Skip("short mode")
	}
	cfg, _ := config.Load(filepath.Join(t.TempDir(), "none.json"))
	p, err := NewPiper(cfg.TTS.PiperPath, cfg.TTS.VoicesDir)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	if p.Check() != nil {
		t.Skip("piper not installed (scripts/setup-tts.sh)")
	}
	v, err := p.Configure("es", 1)
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	start := time.Now()
	pcm, rate, err := p.Synthesize(ctx, "Hola, la compilación terminó sin errores.")
	if err != nil {
		t.Fatal(err)
	}
	normal := float64(len(pcm)) / float64(rate)
	t.Logf("voice %s: %.2fs of audio in %v (cold)", v.ID, normal, time.Since(start))
	if normal < 1 || normal > 6 || rate != v.SampleRate {
		t.Fatalf("unexpected audio %.2fs @%d", normal, rate)
	}

	// A cancelled request must not shift later answers.
	cctx, cancel := context.WithCancel(ctx)
	cancel()
	p.Synthesize(cctx, "Esta respuesta se descarta.")
	short, _, err := p.Synthesize(ctx, "Sí.")
	if err != nil || float64(len(short))/float64(rate) > 1.2 {
		t.Fatalf("got a stale answer: %.2fs %v", float64(len(short))/float64(rate), err)
	}

	p.Configure(v.ID, 2)
	start = time.Now()
	fast, _, err := p.Synthesize(ctx, "Hola, la compilación terminó sin errores.")
	if err != nil {
		t.Fatal(err)
	}
	ratio := float64(len(fast)) / float64(len(pcm))
	t.Logf("2x speed: ratio %.2f, %v incl. restart", ratio, time.Since(start))
	if ratio > 0.7 {
		t.Fatalf("2x speed not applied: ratio %.2f", ratio)
	}
}

// Piper is unloaded after IdleStop without sentences, and reloads on demand.
func TestPiperStopsWhenIdle(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("uses a shell script as a fake piper")
	}
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "es_MX-test-medium.onnx"), []byte("x"), 0o644)
	os.WriteFile(filepath.Join(dir, "es_MX-test-medium.onnx.json"),
		[]byte(`{"audio":{"sample_rate":22050},"language":{"code":"es_MX"}}`), 0o644)
	fake := filepath.Join(dir, "piper")
	// Answers every request with a WAV path (missing: Synthesize then errors, which is fine).
	os.WriteFile(fake, []byte("#!/bin/sh\nwhile read l; do echo /nonexistent/x.wav; done\n"), 0o755)

	old := IdleStop
	IdleStop = 100 * time.Millisecond
	defer func() { IdleStop = old }()

	p, err := NewPiper(fake, dir)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	p.Synthesize(context.Background(), "hola")
	if !p.Running() {
		t.Fatal("piper not started by Synthesize")
	}
	deadline := time.Now().Add(3 * time.Second)
	for p.Running() && time.Now().Before(deadline) {
		time.Sleep(20 * time.Millisecond)
	}
	if p.Running() {
		t.Fatal("piper still running after IdleStop")
	}
	p.Synthesize(context.Background(), "otra vez")
	if !p.Running() {
		t.Fatal("piper not restarted")
	}
}
