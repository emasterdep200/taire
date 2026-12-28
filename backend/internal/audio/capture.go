//go:build cgo

package audio

import (
	"encoding/binary"
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/gen2brain/malgo"
)

// Capture records 16-bit PCM from the default input device and returns it as
// mono. It records two channels and mixes them down afterwards (see Downmix),
// so a mic with an inverted or dead channel still yields the voice. The device
// is opened only while recording, so the system mic indicator reflects reality.
type Capture struct {
	ctxMu sync.Mutex // guards ctx; never held by the audio callback
	ctx   *malgo.AllocatedContext

	mu       sync.Mutex
	starting bool
	dev      *malgo.Device
	samples  []int16 // interleaved stereo
	max      int     // in samples (frames × 2)
	onLevel  func(rms float32)
	started  time.Time
	lastLvl  time.Time
	full     bool
}

// NewCapture prepares (but does not open) the audio backend.
func NewCapture() *Capture { return &Capture{} }

// Start opens the mic and begins recording, up to maxDur. onLevel (optional)
// receives the RMS level (0..1) roughly every 50 ms from the audio thread.
func (c *Capture) Start(maxDur time.Duration, onLevel func(rms float32)) error {
	c.mu.Lock()
	if c.dev != nil || c.starting {
		c.mu.Unlock()
		return ErrBusy
	}
	c.starting = true
	c.max = int(maxDur.Seconds()*SampleRate) * 2
	c.samples = make([]int16, 0, min(c.max, SampleRate*30*2))
	c.onLevel = onLevel
	c.full = false
	c.mu.Unlock()

	// miniaudio may run the data callback (which takes c.mu) during Start,
	// so the device is opened without holding the lock.
	dev, err := c.open()
	c.mu.Lock()
	defer c.mu.Unlock()
	c.starting = false
	if err != nil {
		return err
	}
	c.dev = dev
	c.started = time.Now()
	return nil
}

func (c *Capture) open() (*malgo.Device, error) {
	c.ctxMu.Lock()
	defer c.ctxMu.Unlock()
	if c.ctx == nil {
		ctx, err := malgo.InitContext(nil, malgo.ContextConfig{}, nil)
		if err != nil {
			return nil, fmt.Errorf("audio: init: %w", err)
		}
		c.ctx = ctx
	}
	cfg := malgo.DefaultDeviceConfig(malgo.Capture)
	cfg.Capture.Format = malgo.FormatS16
	cfg.Capture.Channels = 2    // a mono mic is duplicated into both
	cfg.SampleRate = SampleRate // miniaudio resamples from the device rate
	dev, err := malgo.InitDevice(c.ctx.Context, cfg, malgo.DeviceCallbacks{Data: c.onData})
	if err != nil {
		return nil, fmt.Errorf("audio: open mic: %w", err)
	}
	if err := dev.Start(); err != nil {
		dev.Uninit()
		return nil, fmt.Errorf("audio: start mic: %w", err)
	}
	return dev, nil
}

func (c *Capture) onData(_, in []byte, frames uint32) {
	n := int(frames) * 2 // samples, both channels
	if len(in) < n*2 {
		n = len(in) / 2 &^ 1
	}
	c.mu.Lock()
	room := c.max - len(c.samples)
	if room <= 0 {
		c.full = true
		c.mu.Unlock()
		return
	}
	if n > room {
		n = room &^ 1
	}
	start := len(c.samples)
	for i := 0; i < n; i++ {
		c.samples = append(c.samples, int16(binary.LittleEndian.Uint16(in[i*2:])))
	}
	cb := c.onLevel
	emit := cb != nil && time.Since(c.lastLvl) >= 50*time.Millisecond
	var lvl float32
	if emit {
		c.lastLvl = time.Now()
		lvl = RMS(c.samples[start:])
	}
	c.mu.Unlock()
	if emit {
		cb(lvl)
	}
}

// Recording reports whether the mic is open.
func (c *Capture) Recording() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.dev != nil
}

// Full reports whether the max duration was reached.
func (c *Capture) Full() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.full
}

// Stop closes the mic and returns the recorded samples (mono).
func (c *Capture) Stop() ([]int16, error) {
	c.mu.Lock()
	dev := c.dev
	c.dev = nil
	c.mu.Unlock()
	if dev == nil {
		return nil, errors.New("audio: not recording")
	}
	// Stop outside the lock: it waits for the audio thread, which takes the lock.
	dev.Stop()
	dev.Uninit()

	c.mu.Lock()
	defer c.mu.Unlock()
	s := c.samples
	c.samples = nil
	c.onLevel = nil
	return Downmix(s), nil
}

// Close releases the audio backend.
func (c *Capture) Close() {
	if c.Recording() {
		c.Stop()
	}
	c.ctxMu.Lock()
	defer c.ctxMu.Unlock()
	if c.ctx != nil {
		_ = c.ctx.Uninit()
		c.ctx.Free()
		c.ctx = nil
	}
}
