//go:build !cgo

package audio

import (
	"errors"
	"time"
)

var errNoCgo = errors.New("audio: this build has no microphone support (built with CGO_ENABLED=0)")

// Capture is a stub for builds without cgo.
type Capture struct{}

func NewCapture() *Capture                                      { return &Capture{} }
func (c *Capture) Start(time.Duration, func(rms float32)) error { return errNoCgo }
func (c *Capture) Recording() bool                              { return false }
func (c *Capture) Full() bool                                   { return false }
func (c *Capture) Stop() ([]int16, error)                       { return nil, errNoCgo }
func (c *Capture) Close()                                       {}
