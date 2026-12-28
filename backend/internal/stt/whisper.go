// Package stt transcribes speech offline through whisper.cpp's whisper-server.
//
// The server is started on first use (or on Warmup, while the user is still
// speaking), kept alive so the model stays loaded, and stopped after an idle period.
package stt

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"mime/multipart"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/emasterdep200/taire/backend/internal/config"
)

// ErrUnavailable means whisper-server or the model is missing.
var ErrUnavailable = errors.New("stt: not configured")

// Whisper manages one whisper-server process.
type Whisper struct {
	cfg    config.STT
	client *http.Client

	mu      sync.Mutex
	cmd     *exec.Cmd
	base    string        // http://127.0.0.1:port
	ready   chan struct{} // closed when the server answers /health or failed
	readyOK bool
	lastErr error
	stderr  *tailBuffer
	idle    *time.Timer
}

// New creates an engine from settings; nothing is started yet.
func New(cfg config.STT) *Whisper {
	return &Whisper{cfg: cfg, client: &http.Client{Timeout: 5 * time.Minute}}
}

// Check reports why STT cannot run, or nil if it can.
func (w *Whisper) Check() error {
	if w.cfg.ServerPath == "" {
		return fmt.Errorf("%w: whisper-server not found (run 'make stt' in the Taire folder)", ErrUnavailable)
	}
	if _, err := os.Stat(w.cfg.ServerPath); err != nil {
		return fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	if w.cfg.ModelPath == "" {
		return fmt.Errorf("%w: no ggml model found (run 'make stt' in the Taire folder)", ErrUnavailable)
	}
	if _, err := os.Stat(w.cfg.ModelPath); err != nil {
		return fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	return nil
}

// Model returns the model file name.
func (w *Whisper) Model() string { return filepath.Base(w.cfg.ModelPath) }

// Language returns the default language.
func (w *Whisper) Language() string { return w.cfg.Language }

// Warmup starts the server in the background so the model loads while the user speaks.
func (w *Whisper) Warmup() {
	if w.Check() != nil {
		return
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	w.startLocked()
}

// startLocked launches whisper-server if it isn't running. Caller holds w.mu.
func (w *Whisper) startLocked() {
	if w.cmd != nil {
		return
	}
	port, err := freePort()
	if err != nil {
		w.failLocked(err)
		return
	}
	args := []string{
		"-m", w.cfg.ModelPath,
		"--host", "127.0.0.1",
		"--port", strconv.Itoa(port),
		"-t", strconv.Itoa(w.cfg.Threads),
	}
	if w.cfg.Language != "" {
		args = append(args, "-l", w.cfg.Language)
	}
	cmd := exec.Command(w.cfg.ServerPath, args...)
	w.stderr = &tailBuffer{max: 4096}
	cmd.Stdout = io.Discard
	cmd.Stderr = w.stderr
	setProcAttrs(cmd)
	w.ready = make(chan struct{})
	w.readyOK = false
	if err := cmd.Start(); err != nil {
		w.failLocked(fmt.Errorf("stt: start whisper-server: %w", err))
		return
	}
	w.cmd = cmd
	w.base = fmt.Sprintf("http://127.0.0.1:%d", port)
	ready, base := w.ready, w.base

	exited := make(chan struct{})
	go func() {
		err := cmd.Wait()
		w.mu.Lock()
		if w.cmd == cmd {
			w.cmd = nil
			if !w.readyOK {
				w.lastErr = fmt.Errorf("stt: whisper-server exited: %v: %s", err, w.stderr.String())
			}
		}
		w.mu.Unlock()
		close(exited)
	}()
	go func() {
		defer close(ready)
		deadline := time.Now().Add(2 * time.Minute)
		for time.Now().Before(deadline) {
			select {
			case <-exited:
				return
			case <-time.After(150 * time.Millisecond):
			}
			resp, err := w.client.Get(base + "/health")
			if err == nil {
				resp.Body.Close()
				if resp.StatusCode == http.StatusOK {
					w.mu.Lock()
					if w.cmd == cmd {
						w.readyOK = true
					}
					w.mu.Unlock()
					return
				}
			}
		}
		w.mu.Lock()
		w.lastErr = errors.New("stt: whisper-server did not become ready")
		w.mu.Unlock()
	}()
	w.resetIdleLocked()
}

func (w *Whisper) failLocked(err error) {
	w.lastErr = err
	w.ready = make(chan struct{})
	close(w.ready)
}

func (w *Whisper) resetIdleLocked() {
	d := time.Duration(w.cfg.IdleMinutes) * time.Minute
	if d <= 0 {
		return
	}
	if w.idle != nil {
		w.idle.Stop()
	}
	w.idle = time.AfterFunc(d, w.Stop)
}

// ensure starts the server if needed and waits until it is ready.
func (w *Whisper) ensure(ctx context.Context) (string, error) {
	if err := w.Check(); err != nil {
		return "", err
	}
	w.mu.Lock()
	w.startLocked()
	ready := w.ready
	w.mu.Unlock()

	select {
	case <-ready:
	case <-ctx.Done():
		return "", ctx.Err()
	}
	w.mu.Lock()
	defer w.mu.Unlock()
	if !w.readyOK {
		err := w.lastErr
		if err == nil {
			err = errors.New("stt: whisper-server not ready")
		}
		return "", err
	}
	w.resetIdleLocked()
	return w.base, nil
}

// Transcribe sends a WAV (16 kHz mono) and returns the cleaned text.
// lang overrides the default language ("" = default, "auto" = detect).
func (w *Whisper) Transcribe(ctx context.Context, wav []byte, lang string) (string, error) {
	base, err := w.ensure(ctx)
	if err != nil {
		return "", err
	}
	if lang == "" {
		lang = w.cfg.Language
	}

	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	fw, _ := mw.CreateFormFile("file", "audio.wav")
	fw.Write(wav)
	fields := map[string]string{
		"response_format": "json",
		"temperature":     "0.0",
		"suppress_nst":    "true",
		"no_timestamps":   "true",
	}
	if lang != "" {
		fields["language"] = lang
	}
	if w.cfg.Prompt != "" {
		fields["prompt"] = w.cfg.Prompt
	}
	if n := audioCtx(wav); n > 0 {
		fields["audio_ctx"] = strconv.Itoa(n)
	}
	if w.cfg.BeamSize > 1 {
		// Beam search: clearly fewer misheard words on noisy or quiet audio,
		// for ~0.2 s more per dictation on CPU.
		fields["beam_size"] = strconv.Itoa(w.cfg.BeamSize)
	}
	if w.cfg.SaveLastAudio {
		p := filepath.Join(config.DataDir(), "whisper", "last-dictation.wav")
		_ = os.WriteFile(p, wav, 0o600)
	}
	for k, v := range fields {
		mw.WriteField(k, v)
	}
	mw.Close()

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, base+"/inference", &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	resp, err := w.client.Do(req)
	if err != nil {
		return "", fmt.Errorf("stt: inference: %w", err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("stt: inference: %s: %s", resp.Status, strings.TrimSpace(string(raw)))
	}
	var out struct {
		Text  string `json:"text"`
		Error string `json:"error"`
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return "", fmt.Errorf("stt: bad response: %w", err)
	}
	if out.Error != "" {
		return "", errors.New("stt: " + out.Error)
	}
	return CleanTranscript(out.Text), nil
}

// Stop terminates the server (it restarts on the next request).
func (w *Whisper) Stop() {
	w.mu.Lock()
	cmd := w.cmd
	w.cmd = nil
	if w.idle != nil {
		w.idle.Stop()
	}
	w.mu.Unlock()
	if cmd != nil && cmd.Process != nil {
		cmd.Process.Kill()
	}
}

var (
	tagRe   = regexp.MustCompile(`\[[^\]]*\]|\*[^*]{1,40}\*`)
	parenRe = regexp.MustCompile(`\(\s*[^()\s]+(?:\s+[^()\s]+){0,2}\s*\)`)
	spaceRe = regexp.MustCompile(`\s+`)
)

// Common Whisper hallucinations on silence/noise (subtitle credits, outros).
var hallucinations = []string{
	"subtítulos realizados por la comunidad de amara.org",
	"subtítulos por la comunidad de amara.org",
	"gracias por ver el video",
	"gracias por ver",
	"¡gracias por ver!",
	"thank you for watching",
	"thanks for watching",
	"suscríbete",
}

// CleanTranscript removes non-speech annotations ([BLANK_AUDIO], (música), *risas*)
// and known silence hallucinations.
func CleanTranscript(s string) string {
	s = tagRe.ReplaceAllString(s, " ")
	s = parenRe.ReplaceAllString(s, " ")
	s = strings.TrimSpace(spaceRe.ReplaceAllString(s, " "))
	norm := strings.ToLower(strings.Trim(s, " .!¡"))
	for _, h := range hallucinations {
		if norm == strings.Trim(h, " .!¡") {
			return ""
		}
	}
	return s
}

// audioCtx shrinks Whisper's encoder window (1500 frames = 30 s) to the clip
// length plus 1 s of margin. The encoder dominates CPU time, so short dictations
// get several times faster. Returns 0 for full context.
func audioCtx(wav []byte) int {
	if len(wav) <= 44 {
		return 0
	}
	secs := float64(len(wav)-44) / (2 * 16000) // 16-bit mono 16 kHz
	n := int(math.Ceil((secs + 1) / 30 * 1500))
	n = (n + 63) / 64 * 64
	n = max(n, 384) // very small windows make Whisper hallucinate
	if n >= 1500 {
		return 0
	}
	return n
}

func freePort() (int, error) {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return 0, err
	}
	defer l.Close()
	return l.Addr().(*net.TCPAddr).Port, nil
}

// tailBuffer keeps the last max bytes written (for error messages).
type tailBuffer struct {
	mu  sync.Mutex
	buf []byte
	max int
}

func (t *tailBuffer) Write(p []byte) (int, error) {
	t.mu.Lock()
	defer t.mu.Unlock()
	t.buf = append(t.buf, p...)
	if len(t.buf) > t.max {
		t.buf = t.buf[len(t.buf)-t.max:]
	}
	return len(p), nil
}

func (t *tailBuffer) String() string {
	t.mu.Lock()
	defer t.mu.Unlock()
	return strings.TrimSpace(string(t.buf))
}
