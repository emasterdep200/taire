package stt

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/emasterdep200/taire/backend/internal/config"
)

func TestCleanTranscript(t *testing.T) {
	cases := map[string]string{
		" [BLANK_AUDIO]":                                               "",
		" (música) hola  mundo [risas]":                                "hola mundo",
		"*suspiro* git status":                                         "git status",
		"Subtítulos realizados por la comunidad de Amara.org":          "",
		" ¡Gracias por ver!":                                           "",
		"lista los archivos (incluidos ocultos y también los enlaces)": "lista los archivos (incluidos ocultos y también los enlaces)",
	}
	for in, want := range cases {
		if got := CleanTranscript(in); got != want {
			t.Errorf("CleanTranscript(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestAudioCtx(t *testing.T) {
	wav := func(secs float64) []byte { return make([]byte, 44+int(secs*32000)) }
	cases := []struct {
		secs float64
		want int
	}{
		{0.5, 384}, // clamped to the minimum
		{4, 384},   // (4+1)/30*1500 = 250 → 256 → clamped
		{11, 640},  // 600 → rounded up to a multiple of 64
		{29, 0},    // ≥1500 → full context
		{60, 0},
	}
	for _, c := range cases {
		if got := audioCtx(wav(c.secs)); got != c.want {
			t.Errorf("audioCtx(%vs) = %d, want %d", c.secs, got, c.want)
		}
	}
}

func TestCheckReportsMissingPieces(t *testing.T) {
	if err := New(config.STT{}).Check(); err == nil {
		t.Fatal("expected error")
	}
}

// TestTranscribeSample runs the real whisper-server on whisper.cpp's jfk.wav.
// Skipped unless scripts/setup-stt.sh has been run.
func TestTranscribeSample(t *testing.T) {
	if testing.Short() {
		t.Skip("short mode")
	}
	cfg, err := config.Load(filepath.Join(t.TempDir(), "none.json"))
	if err != nil {
		t.Fatal(err)
	}
	home, _ := os.UserHomeDir()
	sample := filepath.Join(home, ".cache", "terminal-ex", "whisper.cpp", "samples", "jfk.wav")
	wav, err := os.ReadFile(sample)
	w := New(cfg.STT)
	if err != nil || w.Check() != nil {
		t.Skip("whisper not installed (scripts/setup-stt.sh)")
	}
	defer w.Stop()

	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Minute)
	defer cancel()
	start := time.Now()
	text, err := w.Transcribe(ctx, wav, "en")
	if err != nil {
		t.Fatal(err)
	}
	t.Logf("cold: %v %q", time.Since(start), text)
	if !strings.Contains(strings.ToLower(text), "your country") {
		t.Fatalf("unexpected transcript %q", text)
	}

	start = time.Now()
	if _, err := w.Transcribe(ctx, wav, "en"); err != nil {
		t.Fatal(err)
	}
	t.Logf("warm: %v", time.Since(start))
}
