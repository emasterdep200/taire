package server

import (
	"errors"

	"github.com/emasterdep200/taire/backend/internal/history"
	"github.com/emasterdep200/taire/backend/internal/tts"
)

// VoiceEngine is the synthesis backend (real: *tts.Piper).
type VoiceEngine interface {
	tts.Engine
	Voices() []tts.Voice
	Configure(voiceID string, rate float64) (tts.Voice, error)
	Current() (tts.Voice, float64)
}

type speech struct {
	eng     VoiceEngine
	speaker *tts.Speaker
	volume  float64
}

var errNoTTS = errors.New("tts disabled")

func (s *Server) initTTS(eng VoiceEngine, out tts.Output, voice string, rate, volume float64, maxQueue int) {
	if _, err := eng.Configure(voice, rate); err != nil {
		eng.Configure("", rate) // fall back to the default voice
	}
	sp := tts.NewSpeaker(eng, out, maxQueue)
	sp.SetVolume(float32(volume))
	sp.OnState = func(st tts.State) {
		s.broadcast(map[string]any{"ev": "tts_state", "state": st.State, "paneId": st.PaneID,
			"text": st.Text, "queued": st.Queued})
	}
	sp.OnSpoken = func(it tts.Item) {
		if s.rec != nil && it.PaneID != 0 {
			s.rec.Log(it.PaneID, history.KindTTSSpoken, it.Text)
		}
	}
	sp.OnError = func(err error) {
		s.broadcast(map[string]any{"ev": "tts_error", "error": err.Error()})
	}
	s.speech = &speech{eng: eng, speaker: sp, volume: volume}
}

func (s *Server) ttsStatus() map[string]any {
	sp := s.speech
	if sp == nil {
		return map[string]any{"available": false, "reason": "tts disabled"}
	}
	v, rate := sp.eng.Current()
	st := sp.speaker.Status()
	out := map[string]any{
		"available": true,
		"voices":    sp.eng.Voices(),
		"voice":     v.ID,
		"rate":      rate,
		"volume":    sp.volume,
		"state":     st.State,
		"paneId":    st.PaneID,
		"text":      st.Text,
		"queued":    st.Queued,
	}
	if err := sp.eng.Check(); err != nil {
		out["available"] = false
		out["reason"] = err.Error()
	}
	return out
}

func (s *Server) handleTTS(req request, resp map[string]any) error {
	sp := s.speech
	if sp == nil {
		return errNoTTS
	}
	switch req.Op {
	case "tts.config":
		_, rate := sp.eng.Current()
		if req.Rate > 0 {
			rate = req.Rate
		}
		voice := req.Voice
		if voice == "" {
			cur, _ := sp.eng.Current()
			voice = cur.ID
		}
		v, err := sp.eng.Configure(voice, rate)
		if err != nil {
			return err
		}
		if req.Volume != nil {
			sp.volume = max(0, min(*req.Volume, 1.5))
			sp.speaker.SetVolume(float32(sp.volume))
		}
		resp["voice"] = v.ID
	case "tts.enqueue", "tts.speak":
		if err := sp.eng.Check(); err != nil {
			return err
		}
		pane := req.PaneID
		if req.Op == "tts.speak" {
			pane = 0 // replay: not logged as spoken pane output
		}
		q, d := sp.speaker.Enqueue(pane, req.Text)
		resp["queued"], resp["dropped"] = q, d
	case "tts.stop":
		if req.PaneID != 0 {
			sp.speaker.StopPane(req.PaneID)
		} else {
			sp.speaker.Stop()
		}
	case "tts.skip":
		sp.speaker.Skip()
	case "tts.pause":
		sp.speaker.SetPaused(true)
	case "tts.resume":
		sp.speaker.SetPaused(false)
	default:
		return errors.New("unknown op: " + req.Op)
	}
	return nil
}

// holdTTS pauses speech while the microphone records (anti-echo).
func (s *Server) holdTTS(on bool) {
	if s.speech != nil {
		s.speech.speaker.Hold(on)
	}
}

func (s *Server) closeTTS() {
	if s.speech != nil {
		s.speech.speaker.Close()
	}
}
