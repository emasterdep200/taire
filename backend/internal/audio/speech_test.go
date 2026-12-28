package audio

import (
	"math"
	"testing"
)

// tone is a 300 Hz sine at amplitude amp (0..1), n samples.
func tone(n int, amp float64) []int16 {
	s := make([]int16, n)
	for i := range s {
		s[i] = int16(amp * 32767 * math.Sin(2*math.Pi*300*float64(i)/SampleRate))
	}
	return s
}

func interleave(l, r []int16) []int16 {
	out := make([]int16, 2*len(l))
	for i := range l {
		out[2*i], out[2*i+1] = l[i], r[i]
	}
	return out
}

func TestDownmix(t *testing.T) {
	v := tone(SampleRate/2, 0.3)
	neg := make([]int16, len(v))
	silent := make([]int16, len(v))
	for i, x := range v {
		neg[i] = -x
	}
	want := RMS(v)
	for name, st := range map[string][]int16{
		"mono mic (duplicated)": interleave(v, v),
		"inverted second mic":   interleave(v, neg),
		"dead right channel":    interleave(v, silent),
		"dead left channel":     interleave(silent, v),
	} {
		got := RMS(Downmix(st))
		if math.Abs(float64(got-want)) > 0.01 {
			t.Errorf("%s: rms %.3f, want %.3f", name, got, want)
		}
	}
	if n := len(Downmix(interleave(v, v))); n != len(v) {
		t.Fatalf("len %d, want %d", n, len(v))
	}
}

func TestPrepareSpeech(t *testing.T) {
	// A quiet recording with a DC offset comes out centered and louder.
	quiet := tone(SampleRate, 0.03)
	for i := range quiet {
		quiet[i] += 2000
	}
	out := PrepareSpeech(quiet)
	var mean float64
	for _, x := range out[SampleRate/4:] {
		mean += float64(x)
	}
	mean /= float64(len(out) - SampleRate/4)
	if math.Abs(mean) > 100 {
		t.Errorf("DC offset left: %.0f", mean)
	}
	if r := RMS(out[SampleRate/4:]); r < 0.2 {
		t.Errorf("quiet input not raised: rms %.3f", r)
	}

	// A healthy recording is not made quieter, and nothing clips.
	loud := tone(SampleRate, 0.9)
	out = PrepareSpeech(loud)
	if r, w := RMS(out[SampleRate/4:]), RMS(loud[SampleRate/4:]); r < w*0.95 {
		t.Errorf("loud input turned down: %.3f < %.3f", r, w)
	}

	// Silence/hiss is not blown up past the gain cap.
	hiss := make([]int16, SampleRate)
	for i := range hiss {
		hiss[i] = int16((i*7919)%41 - 20)
	}
	if r := RMS(PrepareSpeech(hiss)); r > 0.02 {
		t.Errorf("hiss amplified too much: rms %.3f", r)
	}
}
