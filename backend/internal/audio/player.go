//go:build cgo

package audio

import (
	"fmt"
	"sync"
	"time"

	"github.com/gen2brain/malgo"
)

// idleClose releases the output device after this long without audio, so an
// idle app keeps no audio stream open.
const idleClose = 3 * time.Second

type clip struct {
	s    []int16
	pos  int
	done chan struct{}
}

// Player plays mono 16-bit PCM clips one after another.
//
// Locking: mu guards the queue and playback state and is the only lock the
// audio callback takes. devMu serializes opening/closing the device; it is never
// held together with mu while calling into miniaudio (Start/Stop wait for the
// callback, which would deadlock on mu).
type Player struct {
	devMu sync.Mutex
	ctx   *malgo.AllocatedContext
	dev   *malgo.Device
	rate  int

	mu       sync.Mutex
	queue    []*clip
	paused   bool
	volume   float32
	lastBusy time.Time
	stopIdle chan struct{}
}

// NewPlayer creates a player; the device opens on the first Play.
func NewPlayer() *Player { return &Player{volume: 1} }

// Play queues samples at the given rate. The returned channel closes when the
// clip has finished playing or was dropped by Clear.
func (p *Player) Play(samples []int16, rate int) (<-chan struct{}, error) {
	p.devMu.Lock()
	defer p.devMu.Unlock()
	if p.dev != nil && p.rate != rate {
		p.mu.Lock()
		busy := len(p.queue) > 0
		p.mu.Unlock()
		if busy {
			return nil, fmt.Errorf("audio: cannot change rate %d→%d while playing", p.rate, rate)
		}
		p.closeDevice()
	}
	if p.dev == nil {
		if err := p.openDevice(rate); err != nil {
			return nil, err
		}
	}
	c := &clip{s: samples, done: make(chan struct{})}
	p.mu.Lock()
	p.queue = append(p.queue, c)
	p.lastBusy = time.Now()
	p.mu.Unlock()
	return c.done, nil
}

// openDevice requires devMu.
func (p *Player) openDevice(rate int) error {
	if p.ctx == nil {
		ctx, err := malgo.InitContext(nil, malgo.ContextConfig{}, nil)
		if err != nil {
			return fmt.Errorf("audio: init: %w", err)
		}
		p.ctx = ctx
	}
	cfg := malgo.DefaultDeviceConfig(malgo.Playback)
	cfg.Playback.Format = malgo.FormatS16
	cfg.Playback.Channels = 1
	cfg.SampleRate = uint32(rate)
	dev, err := malgo.InitDevice(p.ctx.Context, cfg, malgo.DeviceCallbacks{Data: p.onData})
	if err != nil {
		return fmt.Errorf("audio: open output: %w", err)
	}
	p.mu.Lock()
	p.lastBusy = time.Now()
	p.mu.Unlock()
	if err := dev.Start(); err != nil {
		dev.Uninit()
		return fmt.Errorf("audio: start output: %w", err)
	}
	p.dev, p.rate = dev, rate
	stop := make(chan struct{})
	p.stopIdle = stop
	go p.idleWatcher(dev, stop)
	return nil
}

// closeDevice requires devMu.
func (p *Player) closeDevice() {
	dev := p.dev
	if dev == nil {
		return
	}
	p.dev = nil
	close(p.stopIdle)
	dev.Stop()
	dev.Uninit()
}

func (p *Player) onData(out, _ []byte, frames uint32) {
	p.mu.Lock()
	defer p.mu.Unlock()
	n := int(frames)
	i := 0
	for !p.paused && i < n && len(p.queue) > 0 {
		c := p.queue[0]
		for i < n && c.pos < len(c.s) {
			v := float32(c.s[c.pos]) * p.volume
			s := int16(max(-32768, min(32767, v)))
			out[2*i] = byte(s)
			out[2*i+1] = byte(uint16(s) >> 8)
			i++
			c.pos++
		}
		if c.pos >= len(c.s) {
			close(c.done)
			p.queue = p.queue[1:]
		}
	}
	for ; i < n; i++ { // silence
		out[2*i], out[2*i+1] = 0, 0
	}
	if len(p.queue) > 0 || p.paused {
		p.lastBusy = time.Now()
	}
}

func (p *Player) idleWatcher(dev *malgo.Device, stop chan struct{}) {
	t := time.NewTicker(time.Second)
	defer t.Stop()
	for {
		select {
		case <-stop:
			return
		case <-t.C:
		}
		p.mu.Lock()
		idle := len(p.queue) == 0 && !p.paused && time.Since(p.lastBusy) > idleClose
		p.mu.Unlock()
		if !idle {
			continue
		}
		p.devMu.Lock()
		if p.dev == dev {
			p.mu.Lock()
			still := len(p.queue) == 0
			p.mu.Unlock()
			if still {
				p.closeDevice()
				p.devMu.Unlock()
				return
			}
		}
		p.devMu.Unlock()
	}
}

// Clear drops every queued clip (their done channels close).
func (p *Player) Clear() {
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, c := range p.queue {
		close(c.done)
	}
	p.queue = nil
}

// SetPaused pauses or resumes playback without losing the position.
func (p *Player) SetPaused(v bool) {
	p.mu.Lock()
	p.paused = v
	p.mu.Unlock()
}

// SetVolume sets the gain (0..1.5).
func (p *Player) SetVolume(v float32) {
	p.mu.Lock()
	p.volume = max(0, min(v, 1.5))
	p.mu.Unlock()
}

// Close stops playback and releases the backend.
func (p *Player) Close() {
	p.Clear()
	p.devMu.Lock()
	defer p.devMu.Unlock()
	p.closeDevice()
	if p.ctx != nil {
		_ = p.ctx.Uninit()
		p.ctx.Free()
		p.ctx = nil
	}
}
