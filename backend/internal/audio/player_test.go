//go:build cgo

package audio

import (
	"os"
	"testing"
	"time"
)

// TestPlayerRealDevice plays silently (volume 0) on the default output.
// Opt-in: TERMEX_AUDIO=1.
func TestPlayerRealDevice(t *testing.T) {
	if os.Getenv("TERMEX_AUDIO") != "1" {
		t.Skip("set TERMEX_AUDIO=1 to test the real output device")
	}
	p := NewPlayer()
	defer p.Close()
	p.SetVolume(0)

	const rate = 22050
	clip := make([]int16, rate/2) // 0.5 s
	start := time.Now()
	done, err := p.Play(clip, rate)
	if err != nil {
		t.Fatal(err)
	}
	<-done
	if d := time.Since(start); d < 400*time.Millisecond || d > 1500*time.Millisecond {
		t.Fatalf("0.5 s clip took %v", d)
	}

	// Pause holds the clip; Clear releases it.
	p.SetPaused(true)
	done, _ = p.Play(clip, rate)
	select {
	case <-done:
		t.Fatal("finished while paused")
	case <-time.After(800 * time.Millisecond):
	}
	p.Clear()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("Clear did not release the clip")
	}
	p.SetPaused(false)

	// A different rate reopens the device.
	done, err = p.Play(make([]int16, 1600), 16000)
	if err != nil {
		t.Fatal(err)
	}
	<-done
}
