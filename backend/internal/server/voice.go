package server

import (
	"context"
	"errors"
	"sync"
	"time"

	"github.com/emasterdep200/taire/backend/internal/audio"
	"github.com/emasterdep200/taire/backend/internal/stt"
)

// STT states reported to the UI in {"ev":"stt_state","state":...}.
const (
	sttIdle         = "idle"
	sttRecording    = "recording"
	sttTranscribing = "transcribing"
)

const (
	minSpeech   = 300 * time.Millisecond // shorter clips are accidental taps
	silencePeak = 0.015                  // loudest 100 ms window below this = no speech
	// recordTail keeps the mic open briefly after the key is released: people
	// let go while still finishing the last syllable.
	recordTail     = 250 * time.Millisecond
	transcribeTime = 2 * time.Minute
)

// AudioCapture is the microphone interface (real: audio.Capture).
type AudioCapture interface {
	Start(maxDur time.Duration, onLevel func(rms float32)) error
	Stop() ([]int16, error)
	Close()
}

// Transcriber turns WAV audio into text (real: stt.Whisper).
type Transcriber interface {
	Check() error
	Warmup()
	Transcribe(ctx context.Context, wav []byte, lang string) (string, error)
	Model() string
	Language() string
	Stop()
}

type voice struct {
	mu     sync.Mutex
	cap    AudioCapture
	eng    Transcriber
	max    time.Duration
	state  string
	limit  *time.Timer
	cancel context.CancelFunc
}

var errSTTBusy = errors.New("stt: busy")

func (s *Server) sttStatus() map[string]any {
	v := s.voice
	if v == nil || v.eng == nil {
		return map[string]any{"available": false, "reason": "stt disabled", "state": sttIdle}
	}
	v.mu.Lock()
	state := v.state
	v.mu.Unlock()
	out := map[string]any{
		"available":  true,
		"state":      state,
		"model":      v.eng.Model(),
		"language":   v.eng.Language(),
		"maxSeconds": int(v.max.Seconds()),
	}
	if err := v.eng.Check(); err != nil {
		out["available"] = false
		out["reason"] = err.Error()
	}
	return out
}

func (s *Server) setSTTState(state string) {
	s.voice.state = state
	s.broadcast(map[string]any{"ev": "stt_state", "state": state})
}

func (s *Server) sttStart() error {
	v := s.voice
	if v == nil || v.eng == nil {
		return errors.New("stt disabled")
	}
	if err := v.eng.Check(); err != nil {
		return err
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.state != sttIdle {
		return errSTTBusy
	}
	err := v.cap.Start(v.max, func(rms float32) {
		s.tryBroadcast(map[string]any{"ev": "stt_level", "level": rms})
	})
	if err != nil {
		return err
	}
	s.setSTTState(sttRecording)
	s.holdTTS(true) // don't let the speakers talk into the mic
	// Load the model while the user is still talking.
	go v.eng.Warmup()
	v.limit = time.AfterFunc(v.max, func() {
		s.broadcast(map[string]any{"ev": "stt_limit"})
	})
	return nil
}

// sttStop ends the recording and transcribes it.
func (s *Server) sttStop(lang string) (map[string]any, error) {
	v := s.voice
	if v == nil {
		return nil, errors.New("stt disabled")
	}
	v.mu.Lock()
	recording := v.state == sttRecording
	v.mu.Unlock()
	if recording {
		time.Sleep(recordTail)
	}
	v.mu.Lock()
	if v.state != sttRecording {
		v.mu.Unlock()
		return nil, errors.New("stt: not recording")
	}
	if v.limit != nil {
		v.limit.Stop()
	}
	samples, err := v.cap.Stop()
	s.holdTTS(false)
	if err != nil {
		s.setSTTState(sttIdle)
		v.mu.Unlock()
		return nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), transcribeTime)
	v.cancel = cancel
	s.setSTTState(sttTranscribing)
	v.mu.Unlock()

	defer func() {
		cancel()
		v.mu.Lock()
		v.cancel = nil
		s.setSTTState(sttIdle)
		v.mu.Unlock()
	}()

	dur := audio.Duration(samples)
	res := map[string]any{"text": "", "durationMs": int(dur * 1000)}
	switch {
	case dur < minSpeech.Seconds():
		res["skipped"] = "too_short"
		return res, nil
	case audio.PeakRMS(samples, 100*time.Millisecond) < silencePeak:
		res["skipped"] = "silence"
		return res, nil
	}
	start := time.Now()
	wav := audio.EncodeWAV(audio.PrepareSpeech(samples), audio.SampleRate)
	text, err := v.eng.Transcribe(ctx, wav, lang)
	if err != nil {
		if errors.Is(err, context.Canceled) {
			res["skipped"] = "cancelled"
			return res, nil
		}
		return nil, err
	}
	res["text"] = text
	res["elapsedMs"] = time.Since(start).Milliseconds()
	return res, nil
}

// sttCancel discards a recording or aborts a transcription.
func (s *Server) sttCancel() {
	v := s.voice
	if v == nil {
		return
	}
	v.mu.Lock()
	defer v.mu.Unlock()
	switch v.state {
	case sttRecording:
		if v.limit != nil {
			v.limit.Stop()
		}
		v.cap.Stop()
		s.holdTTS(false)
		s.setSTTState(sttIdle)
	case sttTranscribing:
		if v.cancel != nil {
			v.cancel()
		}
	}
}

func (s *Server) closeVoice() {
	if v := s.voice; v != nil {
		s.sttCancel()
		v.cap.Close()
		if v.eng != nil {
			v.eng.Stop()
		}
	}
}

// interface checks for the real implementations
var (
	_ AudioCapture = (*audio.Capture)(nil)
	_ Transcriber  = (*stt.Whisper)(nil)
)
