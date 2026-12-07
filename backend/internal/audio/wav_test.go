package audio

import (
	"encoding/binary"
	"math"
	"testing"
	"time"
)

func TestEncodeWAVHeader(t *testing.T) {
	samples := []int16{0, 1000, -1000, 32767}
	b := EncodeWAV(samples, SampleRate)
	if len(b) != 44+8 || string(b[0:4]) != "RIFF" || string(b[8:16]) != "WAVEfmt " || string(b[36:40]) != "data" {
		t.Fatalf("bad header: %q", b[:44])
	}
	if got := binary.LittleEndian.Uint32(b[24:]); got != SampleRate {
		t.Fatalf("rate %d", got)
	}
	if got := int16(binary.LittleEndian.Uint16(b[44+4:])); got != -1000 {
		t.Fatalf("sample 2 = %d", got)
	}
}

func TestRMS(t *testing.T) {
	if RMS(nil) != 0 || RMS(make([]int16, 100)) != 0 {
		t.Fatal("silence should be 0")
	}
	sine := make([]int16, SampleRate)
	for i := range sine {
		sine[i] = int16(16384 * math.Sin(2*math.Pi*440*float64(i)/SampleRate))
	}
	// RMS of a sine with amplitude 0.5 is 0.5/√2 ≈ 0.354
	if r := RMS(sine); math.Abs(float64(r)-0.3535) > 0.01 {
		t.Fatalf("rms %f", r)
	}
	if Duration(sine) != 1 {
		t.Fatal("duration")
	}
}

func TestPeakRMSFindsBurst(t *testing.T) {
	s := make([]int16, SampleRate*2) // 2 s of near-silence
	for i := range s {
		s[i] = int16((i%7 - 3) * 60) // steady low noise
	}
	quiet := PeakRMS(s, 100*time.Millisecond)
	for i := SampleRate; i < SampleRate+SampleRate/5; i++ { // 200 ms "word"
		s[i] = int16(8000 * math.Sin(2*math.Pi*200*float64(i)/SampleRate))
	}
	loud := PeakRMS(s, 100*time.Millisecond)
	if quiet > 0.01 || loud < 0.15 {
		t.Fatalf("quiet=%.4f loud=%.4f", quiet, loud)
	}
	if RMS(s) > loud/2 {
		t.Fatalf("overall RMS should be diluted: %.4f vs %.4f", RMS(s), loud)
	}
}
