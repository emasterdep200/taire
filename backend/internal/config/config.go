// Package config loads user settings from <UserConfigDir>/terminal-ex/config.json.
// Missing fields fall back to defaults; a missing file is not an error.
package config

import (
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

const appDir = "terminal-ex"

// STT configures offline speech-to-text (whisper.cpp).
type STT struct {
	ServerPath  string `json:"serverPath"`  // whisper-server binary; auto-detected if empty
	ModelPath   string `json:"modelPath"`   // ggml model; auto-detected if empty
	Language    string `json:"language"`    // "es", "en", ... or "auto"
	Prompt      string `json:"prompt"`      // initial prompt to bias vocabulary
	Threads     int    `json:"threads"`     // inference threads
	IdleMinutes int    `json:"idleMinutes"` // stop whisper-server after this idle time
	MaxSeconds  int    `json:"maxSeconds"`  // max recording length
	BeamSize    int    `json:"beamSize"`    // decoder beams: 5 = more accurate, 1 = greedy (faster)
	// SaveLastAudio keeps the last dictation as whisper/last-dictation.wav in
	// the data dir, to listen to what the mic actually captured.
	SaveLastAudio bool `json:"saveLastAudio"`
}

// TTS configures offline text-to-speech (Piper).
type TTS struct {
	PiperPath string  `json:"piperPath"` // piper binary; auto-detected if empty
	VoicesDir string  `json:"voicesDir"` // folder with *.onnx + *.onnx.json voices
	Voice     string  `json:"voice"`     // default voice id (file name without .onnx)
	Rate      float64 `json:"rate"`      // speed multiplier, 0.5..2.5
	Volume    float64 `json:"volume"`    // 0..1.5
	MaxQueue  int     `json:"maxQueue"`  // sentences queued before new ones are dropped
}

// Config is the whole settings file.
type Config struct {
	STT STT `json:"stt"`
	TTS TTS `json:"tts"`
}

// DataDir is the per-user data directory (history, models, binaries).
func DataDir() string {
	if la := os.Getenv("LOCALAPPDATA"); la != "" && runtime.GOOS == "windows" {
		return filepath.Join(la, appDir)
	}
	if x := os.Getenv("XDG_DATA_HOME"); x != "" {
		return filepath.Join(x, appDir)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return filepath.Join(os.TempDir(), appDir)
	}
	return filepath.Join(home, ".local", "share", appDir)
}

// Path is the settings file location.
func Path() string {
	dir, err := os.UserConfigDir()
	if err != nil {
		dir = DataDir()
	}
	return filepath.Join(dir, appDir, "config.json")
}

// Defaults returns the built-in settings.
func Defaults() Config {
	threads := runtime.NumCPU() / 2
	threads = max(2, min(threads, 8))
	return Config{STT: STT{
		Language:    "es",
		Prompt:      "Comandos de terminal y programación: git, docker, npm, pnpm, ls, cd, sudo, kubectl, Python, Go, Flutter, Claude.",
		Threads:     threads,
		IdleMinutes: 10,
		MaxSeconds:  120,
		BeamSize:    5,
	}, TTS: TTS{
		Rate:     1.0,
		Volume:   1.0,
		MaxQueue: 200,
	}}
}

// Load reads the settings file at path (or Path() if empty) over the defaults.
func Load(path string) (Config, error) {
	cfg := Defaults()
	if path == "" {
		path = Path()
	}
	b, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		cfg.resolve()
		return cfg, nil
	}
	if err != nil {
		return cfg, err
	}
	var file Config
	if err := json.Unmarshal(b, &file); err != nil {
		return cfg, err
	}
	cfg.merge(file)
	cfg.resolve()
	return cfg, nil
}

func (c *Config) merge(f Config) {
	s, o := &c.STT, f.STT
	if o.ServerPath != "" {
		s.ServerPath = o.ServerPath
	}
	if o.ModelPath != "" {
		s.ModelPath = o.ModelPath
	}
	if o.Language != "" {
		s.Language = o.Language
	}
	if o.Prompt != "" {
		s.Prompt = o.Prompt
	}
	if o.Threads > 0 {
		s.Threads = o.Threads
	}
	if o.IdleMinutes > 0 {
		s.IdleMinutes = o.IdleMinutes
	}
	if o.MaxSeconds > 0 {
		s.MaxSeconds = o.MaxSeconds
	}
	if o.BeamSize > 0 {
		s.BeamSize = o.BeamSize
	}
	s.SaveLastAudio = s.SaveLastAudio || o.SaveLastAudio
	t, ot := &c.TTS, f.TTS
	if ot.PiperPath != "" {
		t.PiperPath = ot.PiperPath
	}
	if ot.VoicesDir != "" {
		t.VoicesDir = ot.VoicesDir
	}
	if ot.Voice != "" {
		t.Voice = ot.Voice
	}
	if ot.Rate > 0 {
		t.Rate = ot.Rate
	}
	if ot.Volume > 0 {
		t.Volume = ot.Volume
	}
	if ot.MaxQueue > 0 {
		t.MaxQueue = ot.MaxQueue
	}
}

// resolve fills auto-detected paths.
func (c *Config) resolve() {
	s := &c.STT
	whisperDir := filepath.Join(DataDir(), "whisper")
	if s.ServerPath == "" {
		exe := "whisper-server"
		if runtime.GOOS == "windows" {
			exe += ".exe"
		}
		if p := filepath.Join(whisperDir, "bin", exe); fileExists(p) {
			s.ServerPath = p
		} else if exe, err := exec.LookPath(exe); err == nil {
			s.ServerPath = exe
		}
	}
	if s.ModelPath == "" {
		s.ModelPath = findModel(filepath.Join(whisperDir, "models"))
	}

	t := &c.TTS
	piperDir := filepath.Join(DataDir(), "piper")
	if t.PiperPath == "" {
		exe := "piper"
		if runtime.GOOS == "windows" {
			exe += ".exe"
		}
		if p := filepath.Join(piperDir, "bin", exe); fileExists(p) {
			t.PiperPath = p
		} else if p, err := exec.LookPath(exe); err == nil {
			t.PiperPath = p
		}
	}
	if t.VoicesDir == "" {
		t.VoicesDir = filepath.Join(piperDir, "voices")
	}
}

// findModel prefers multilingual models in a sensible size order.
func findModel(dir string) string {
	prefs := []string{
		// Most accurate first: 'make stt' only downloads small by default, so a
		// bigger model present was fetched on purpose (MODEL=...) and should win.
		"ggml-large-v3-turbo-q5_0.bin", "ggml-large-v3-turbo.bin",
		"ggml-medium-q5_0.bin", "ggml-small-q5_1.bin", "ggml-small.bin",
		"ggml-base-q5_1.bin", "ggml-base.bin",
	}
	for _, p := range prefs {
		if f := filepath.Join(dir, p); fileExists(f) {
			return f
		}
	}
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		n := e.Name()
		// ".en" models are English-only: last resort.
		if strings.HasPrefix(n, "ggml-") && strings.HasSuffix(n, ".bin") && !strings.Contains(n, ".en") {
			return filepath.Join(dir, n)
		}
	}
	for _, e := range entries {
		if strings.HasSuffix(e.Name(), ".bin") {
			return filepath.Join(dir, e.Name())
		}
	}
	return ""
}

func fileExists(p string) bool {
	st, err := os.Stat(p)
	return err == nil && !st.IsDir()
}
