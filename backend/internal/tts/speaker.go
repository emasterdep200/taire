package tts

import (
	"context"
	"sync"

	"github.com/emasterdep200/taire/backend/internal/textclean"
)

// Engine synthesizes one sentence (real: *Piper).
type Engine interface {
	Check() error
	Synthesize(ctx context.Context, text string) ([]int16, int, error)
}

// Output plays PCM clips (real: *audio.Player).
type Output interface {
	Play(samples []int16, rate int) (<-chan struct{}, error)
	Clear()
	SetPaused(bool)
	SetVolume(float32)
}

// Item is one sentence to speak. PaneID 0 means "not from a pane" (e.g. replay).
type Item struct {
	PaneID uint32 `json:"paneId"`
	Text   string `json:"text"`
}

// Speaker states.
const (
	StateIdle     = "idle"
	StateSpeaking = "speaking"
	StatePaused   = "paused"
)

// State is reported to the UI whenever it changes.
type State struct {
	State  string `json:"state"`
	PaneID uint32 `json:"paneId"`
	Text   string `json:"text"`
	Queued int    `json:"queued"`
}

type ready struct {
	item Item
	pcm  []int16
	rate int
	gen  uint64
}

// Speaker reads sentences in order: while one plays, the next is synthesized.
type Speaker struct {
	eng      Engine
	out      Output
	maxQueue int

	mu         sync.Mutex
	queue      []Item
	gen        uint64 // bumped by Stop: stale audio is discarded
	ctx        context.Context
	cancel     context.CancelFunc
	userPaused bool
	holds      int // pauses requested by the mic (anti-echo)
	current    *Item
	skipped    bool
	synthBusy  bool
	last       State

	wake  chan struct{}
	ready chan ready
	quit  chan struct{}
	wg    sync.WaitGroup

	// Callbacks (called without locks held).
	OnState  func(State)
	OnSpoken func(Item)
	OnError  func(error)
}

// NewSpeaker starts the speaker goroutines.
func NewSpeaker(eng Engine, out Output, maxQueue int) *Speaker {
	if maxQueue <= 0 {
		maxQueue = 200
	}
	s := &Speaker{
		eng: eng, out: out, maxQueue: maxQueue,
		wake: make(chan struct{}, 1), ready: make(chan ready, 1), quit: make(chan struct{}),
	}
	s.ctx, s.cancel = context.WithCancel(context.Background())
	s.wg.Add(2)
	go s.synthLoop()
	go s.playLoop()
	return s
}

// Enqueue splits text into sentences and queues them. It returns how many
// sentences were queued and how many were dropped because the queue was full.
func (s *Speaker) Enqueue(paneID uint32, text string) (queued, dropped int) {
	sentences := textclean.Sentences(text)
	if len(sentences) == 0 {
		return 0, 0
	}
	s.mu.Lock()
	for _, t := range sentences {
		if len(s.queue) >= s.maxQueue {
			dropped++
			continue
		}
		s.queue = append(s.queue, Item{PaneID: paneID, Text: t})
		queued++
	}
	st := s.stateLocked()
	s.mu.Unlock()
	s.signal()
	s.emit(st)
	return queued, dropped
}

// Stop drops everything queued and cuts the current sentence immediately.
func (s *Speaker) Stop() {
	s.mu.Lock()
	s.gen++
	s.cancel()
	s.ctx, s.cancel = context.WithCancel(context.Background())
	s.queue = nil
	s.skipped = true
	s.mu.Unlock()
	s.drainReady()
	s.out.Clear()
	s.emitNow()
}

// StopPane drops queued sentences from one pane (and cuts it if speaking).
func (s *Speaker) StopPane(paneID uint32) {
	s.mu.Lock()
	speaking := s.current != nil && s.current.PaneID == paneID
	kept := s.queue[:0]
	for _, it := range s.queue {
		if it.PaneID != paneID {
			kept = append(kept, it)
		}
	}
	s.queue = kept
	s.mu.Unlock()
	if speaking {
		s.Stop()
		return
	}
	s.emitNow()
}

// Skip cuts the current sentence and continues with the next one.
func (s *Speaker) Skip() {
	s.mu.Lock()
	s.skipped = true
	s.mu.Unlock()
	s.out.Clear()
}

// SetPaused pauses/resumes on user request.
func (s *Speaker) SetPaused(p bool) {
	s.mu.Lock()
	s.userPaused = p
	s.applyPauseLocked()
	s.mu.Unlock()
	s.emitNow()
}

// Hold pauses while the microphone records (so speech isn't transcribed).
// Calls nest; Hold(false) undoes one Hold(true).
func (s *Speaker) Hold(on bool) {
	s.mu.Lock()
	if on {
		s.holds++
	} else if s.holds > 0 {
		s.holds--
	}
	s.applyPauseLocked()
	s.mu.Unlock()
	s.emitNow()
}

func (s *Speaker) applyPauseLocked() { s.out.SetPaused(s.userPaused || s.holds > 0) }

// SetVolume sets the playback gain.
func (s *Speaker) SetVolume(v float32) { s.out.SetVolume(v) }

// Status returns the current state.
func (s *Speaker) Status() State {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.stateLocked()
}

// Close stops the goroutines.
func (s *Speaker) Close() {
	s.Stop()
	close(s.quit)
	s.wg.Wait()
}

func (s *Speaker) signal() {
	select {
	case s.wake <- struct{}{}:
	default:
	}
}

func (s *Speaker) drainReady() {
	for {
		select {
		case <-s.ready:
		default:
			return
		}
	}
}

// synthLoop takes sentences from the queue and synthesizes them ahead of playback.
func (s *Speaker) synthLoop() {
	defer s.wg.Done()
	for {
		s.mu.Lock()
		for len(s.queue) == 0 {
			s.mu.Unlock()
			select {
			case <-s.quit:
				return
			case <-s.wake:
			}
			s.mu.Lock()
		}
		item := s.queue[0]
		s.queue = s.queue[1:]
		gen, ctx := s.gen, s.ctx
		s.synthBusy = true
		s.mu.Unlock()

		pcm, rate, err := s.eng.Synthesize(ctx, item.Text)

		s.mu.Lock()
		s.synthBusy = false
		stale := gen != s.gen
		s.mu.Unlock()
		if err != nil || stale || len(pcm) == 0 {
			if err != nil && ctx.Err() == nil && s.OnError != nil {
				s.OnError(err)
			}
			s.emitNow()
			continue
		}
		select {
		case s.ready <- ready{item: item, pcm: pcm, rate: rate, gen: gen}:
		case <-s.quit:
			return
		}
	}
}

// playLoop plays synthesized sentences one at a time.
func (s *Speaker) playLoop() {
	defer s.wg.Done()
	for {
		var r ready
		select {
		case <-s.quit:
			return
		case r = <-s.ready:
		}
		s.mu.Lock()
		if r.gen != s.gen {
			s.mu.Unlock()
			continue
		}
		s.current = &r.item
		s.skipped = false
		st := s.stateLocked()
		s.mu.Unlock()
		s.emit(st)

		done, err := s.out.Play(r.pcm, r.rate)
		if err != nil {
			if s.OnError != nil {
				s.OnError(err)
			}
		} else {
			select {
			case <-done:
			case <-s.quit:
				return
			}
		}

		s.mu.Lock()
		finished := err == nil && !s.skipped && r.gen == s.gen
		s.current = nil
		s.mu.Unlock()
		if finished && s.OnSpoken != nil {
			s.OnSpoken(r.item)
		}
		s.emitNow()
	}
}

func (s *Speaker) stateLocked() State {
	st := State{State: StateIdle, Queued: len(s.queue)}
	busy := s.current != nil || s.synthBusy || len(s.queue) > 0 || len(s.ready) > 0
	if s.current != nil {
		st.PaneID, st.Text = s.current.PaneID, s.current.Text
	}
	switch {
	case busy && (s.userPaused || s.holds > 0):
		st.State = StatePaused
	case busy:
		st.State = StateSpeaking
	}
	return st
}

func (s *Speaker) emitNow() {
	s.mu.Lock()
	st := s.stateLocked()
	s.mu.Unlock()
	s.emit(st)
}

// emit reports st if it differs from the last reported state.
func (s *Speaker) emit(st State) {
	s.mu.Lock()
	same := st == s.last
	s.last = st
	s.mu.Unlock()
	if !same && s.OnState != nil {
		s.OnState(st)
	}
}
