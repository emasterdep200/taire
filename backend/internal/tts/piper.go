// Package tts speaks text offline with Piper.
//
// Piper runs as one persistent process per (voice, speed): each JSON line on
// stdin produces a WAV file whose path is printed on stdout, which delimits
// sentences cleanly. Changing voice or speed restarts the process.
package tts

import (
	"bufio"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// IdleStop is how long Piper stays loaded after the last sentence. Restarting
// it costs a few hundred ms; keeping it costs the voice model in RAM.
var IdleStop = 2 * time.Minute

// ErrUnavailable means Piper or its voices are missing.
var ErrUnavailable = errors.New("tts: not configured")

// Voice is an installed Piper voice.
type Voice struct {
	ID         string `json:"id"`       // file name without .onnx, e.g. es_MX-ald-medium
	Language   string `json:"language"` // e.g. es_MX
	Name       string `json:"name"`     // e.g. ald (medium)
	SampleRate int    `json:"sampleRate"`
	model      string
	config     string
}

// ListVoices returns the voices in dir (each needs .onnx and .onnx.json).
func ListVoices(dir string) []Voice {
	entries, _ := os.ReadDir(dir)
	var out []Voice
	for _, e := range entries {
		name := e.Name()
		if !strings.HasSuffix(name, ".onnx") {
			continue
		}
		model := filepath.Join(dir, name)
		cfgPath := model + ".json"
		b, err := os.ReadFile(cfgPath)
		if err != nil {
			continue
		}
		var meta struct {
			Audio struct {
				SampleRate int `json:"sample_rate"`
			} `json:"audio"`
			Language struct {
				Code string `json:"code"`
			} `json:"language"`
			Dataset string `json:"dataset"`
		}
		if json.Unmarshal(b, &meta) != nil || meta.Audio.SampleRate == 0 {
			continue
		}
		id := strings.TrimSuffix(name, ".onnx")
		label := id
		if parts := strings.SplitN(id, "-", 3); len(parts) == 3 {
			label = parts[1] + " (" + parts[2] + ")"
		}
		out = append(out, Voice{
			ID: id, Language: meta.Language.Code, Name: label,
			SampleRate: meta.Audio.SampleRate, model: model, config: cfgPath,
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out
}

// Piper synthesizes speech with the piper binary.
type Piper struct {
	bin    string
	voices []Voice
	tmp    string

	mu    sync.Mutex
	voice Voice
	rate  float64

	cmd     *exec.Cmd
	stdin   io.WriteCloser
	paths   chan string // WAV paths in request order
	exited  chan struct{}
	orphans int // answers still to come for cancelled requests
	idle    *time.Timer
}

// NewPiper prepares an engine; nothing is started until the first Synthesize.
func NewPiper(bin, voicesDir string) (*Piper, error) {
	tmp, err := os.MkdirTemp("", "termex-tts-")
	if err != nil {
		return nil, err
	}
	return &Piper{bin: bin, voices: ListVoices(voicesDir), tmp: tmp, rate: 1}, nil
}

// Voices lists installed voices.
func (p *Piper) Voices() []Voice { return p.voices }

// Check reports why TTS cannot run, or nil.
func (p *Piper) Check() error {
	if p.bin == "" {
		return fmt.Errorf("%w: piper not found (run 'make tts' in the Taire folder)", ErrUnavailable)
	}
	if _, err := os.Stat(p.bin); err != nil {
		return fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	if len(p.voices) == 0 {
		return fmt.Errorf("%w: no voices installed (run 'make tts' in the Taire folder)", ErrUnavailable)
	}
	return nil
}

// Configure selects the voice (by id, or the best match for a language prefix
// such as "es") and speed. It restarts Piper only if something changed.
func (p *Piper) Configure(voiceID string, rate float64) (Voice, error) {
	v, ok := p.pick(voiceID)
	if !ok {
		return Voice{}, fmt.Errorf("tts: unknown voice %q", voiceID)
	}
	rate = max(0.5, min(rate, 2.5))
	p.mu.Lock()
	defer p.mu.Unlock()
	if v.ID != p.voice.ID || rate != p.rate {
		p.stopLocked()
		p.voice, p.rate = v, rate
	}
	return v, nil
}

// Current returns the selected voice and rate.
func (p *Piper) Current() (Voice, float64) {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.voice, p.rate
}

func (p *Piper) pick(id string) (Voice, bool) {
	if len(p.voices) == 0 {
		return Voice{}, false
	}
	if id == "" {
		id = "es" // Spanish first by default
	}
	for _, v := range p.voices {
		if v.ID == id {
			return v, true
		}
	}
	for _, v := range p.voices {
		if strings.HasPrefix(strings.ToLower(v.Language), strings.ToLower(id)) {
			return v, true
		}
	}
	if id == "es" {
		return p.voices[0], true
	}
	return Voice{}, false
}

func (p *Piper) startLocked() error {
	if p.cmd != nil {
		return nil
	}
	if p.voice.ID == "" {
		v, ok := p.pick("")
		if !ok {
			return ErrUnavailable
		}
		p.voice = v
	}
	cfg, err := p.legacyConfig(p.voice)
	if err != nil {
		return err
	}
	cmd := exec.Command(p.bin,
		"--model", p.voice.model,
		"--config", cfg,
		"--json-input",
		"--output_dir", p.tmp,
		"--length_scale", strconv.FormatFloat(1/p.rate, 'f', 3, 64),
		"--sentence_silence", "0.15",
		"--quiet",
	)
	cmd.Dir = filepath.Dir(p.bin) // espeak-ng-data and libs live beside the binary
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	cmd.Stderr = io.Discard
	setProcAttrs(cmd)
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("tts: start piper: %w", err)
	}
	paths := make(chan string, 16)
	exited := make(chan struct{})
	go func() {
		sc := bufio.NewScanner(stdout)
		for sc.Scan() {
			if line := strings.TrimSpace(sc.Text()); strings.HasSuffix(line, ".wav") {
				paths <- line
			}
		}
		cmd.Wait()
		close(exited)
	}()
	p.cmd, p.stdin, p.paths, p.exited, p.orphans = cmd, stdin, paths, exited, 0
	return nil
}

func (p *Piper) stopLocked() {
	if p.cmd == nil {
		return
	}
	p.stdin.Close()
	p.cmd.Process.Kill()
	<-p.exited
	p.cmd = nil
}

// legacyConfig writes a copy of the voice config that the 2023 C++ piper
// accepts: newer voice files add multi-codepoint phonemes (diphthongs used only
// by piper1) that make the old binary abort; espeak never emits them.
func (p *Piper) legacyConfig(v Voice) (string, error) {
	b, err := os.ReadFile(v.config)
	if err != nil {
		return "", err
	}
	var cfg map[string]any
	if err := json.Unmarshal(b, &cfg); err != nil {
		return "", fmt.Errorf("tts: %s: %w", v.config, err)
	}
	if m, ok := cfg["phoneme_id_map"].(map[string]any); ok {
		for k := range m {
			if utf8.RuneCountInString(k) != 1 {
				delete(m, k)
			}
		}
	}
	out, _ := json.Marshal(cfg)
	path := filepath.Join(p.tmp, v.ID+".json")
	return path, os.WriteFile(path, out, 0o600)
}

// Synthesize returns 16-bit mono PCM for text and its sample rate.
func (p *Piper) Synthesize(ctx context.Context, text string) ([]int16, int, error) {
	text = strings.Join(strings.Fields(text), " ")
	if text == "" {
		return nil, 0, nil
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if err := p.Check(); err != nil {
		return nil, 0, err
	}
	defer p.resetIdleLocked()
	if err := p.startLocked(); err != nil {
		return nil, 0, err
	}
	line, _ := json.Marshal(map[string]string{"text": text})
	if _, err := p.stdin.Write(append(line, '\n')); err != nil {
		p.stopLocked()
		return nil, 0, fmt.Errorf("tts: write: %w", err)
	}
	rate := p.voice.SampleRate

	for {
		select {
		case path := <-p.paths:
			if p.orphans > 0 { // answer to an earlier, cancelled request
				p.orphans--
				os.Remove(path)
				continue
			}
			samples, err := readWAV(path)
			os.Remove(path)
			return samples, rate, err
		case <-p.exited:
			p.cmd = nil
			return nil, 0, errors.New("tts: piper exited")
		case <-ctx.Done():
			p.orphans++
			return nil, 0, ctx.Err()
		}
	}
}

// resetIdleLocked (re)arms the timer that unloads Piper when reading stops.
func (p *Piper) resetIdleLocked() {
	if p.idle != nil {
		p.idle.Stop()
	}
	p.idle = time.AfterFunc(IdleStop, func() {
		p.mu.Lock()
		defer p.mu.Unlock()
		p.stopLocked()
	})
}

// Running reports whether the Piper process is loaded.
func (p *Piper) Running() bool {
	p.mu.Lock()
	defer p.mu.Unlock()
	return p.cmd != nil
}

// Close stops Piper and removes temp files.
func (p *Piper) Close() {
	p.mu.Lock()
	if p.idle != nil {
		p.idle.Stop()
	}
	p.stopLocked()
	p.mu.Unlock()
	os.RemoveAll(p.tmp)
}

// readWAV parses a 16-bit mono PCM WAV file.
func readWAV(path string) ([]int16, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	if len(b) < 12 || string(b[0:4]) != "RIFF" || string(b[8:12]) != "WAVE" {
		return nil, errors.New("tts: not a WAV file")
	}
	for off := 12; off+8 <= len(b); {
		id := string(b[off : off+4])
		size := int(binary.LittleEndian.Uint32(b[off+4:]))
		body := off + 8
		if id == "data" {
			end := min(body+size, len(b))
			n := (end - body) / 2
			out := make([]int16, n)
			for i := range out {
				out[i] = int16(binary.LittleEndian.Uint16(b[body+2*i:]))
			}
			return out, nil
		}
		off = body + size + size%2
	}
	return nil, errors.New("tts: WAV without data chunk")
}
