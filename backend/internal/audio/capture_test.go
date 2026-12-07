//go:build cgo

package audio

import (
	"os"
	"sync/atomic"
	"testing"
	"time"
)

// TestCaptureRealMic opens the default input device. Opt-in: TERMEX_MIC=1.
func TestCaptureRealMic(t *testing.T) {
	if os.Getenv("TERMEX_MIC") != "1" {
		t.Skip("set TERMEX_MIC=1 to test the real microphone")
	}
	c := NewCapture()
	defer c.Close()

	var levels atomic.Int32
	if err := c.Start(10*time.Second, func(float32) { levels.Add(1) }); err != nil {
		t.Fatal(err)
	}
	if err := c.Start(time.Second, nil); err != ErrBusy {
		t.Fatalf("second start: %v", err)
	}
	time.Sleep(1500 * time.Millisecond)
	samples, err := c.Stop()
	if err != nil {
		t.Fatal(err)
	}
	d := Duration(samples)
	t.Logf("captured %.2fs, rms=%.4f, peak100ms=%.4f, level callbacks=%d", d, RMS(samples), PeakRMS(samples, 100*time.Millisecond), levels.Load())
	if d < 1.2 || d > 1.8 {
		t.Fatalf("unexpected duration %.2fs", d)
	}
	if levels.Load() < 10 {
		t.Fatalf("too few level callbacks: %d", levels.Load())
	}

	// The limit is enforced.
	if err := c.Start(300*time.Millisecond, nil); err != nil {
		t.Fatal(err)
	}
	time.Sleep(700 * time.Millisecond)
	samples, _ = c.Stop()
	if d := Duration(samples); d > 0.31 || !c.Full() && d < 0.29 {
		t.Fatalf("limit not enforced: %.2fs", d)
	}
}
