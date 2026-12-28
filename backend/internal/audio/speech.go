package audio

import "math"

// Downmix turns interleaved stereo into mono without losing the voice when the
// two channels disagree. Plain averaging fails on two common laptop setups,
// mostly seen on Linux:
//   - a dual digital mic whose second channel is phase-inverted: L+R cancels
//     the voice, leaving only noise;
//   - one dead or much quieter channel: averaging halves the level.
func Downmix(stereo []int16) []int16 {
	n := len(stereo) / 2
	var eL, eR, cross float64
	for i := 0; i < n; i++ {
		l, r := float64(stereo[2*i]), float64(stereo[2*i+1])
		eL += l * l
		eR += r * r
		cross += l * r
	}
	mode := 0 // 0 = (L+R)/2, 1 = L, 2 = R, 3 = (L-R)/2
	switch {
	case eR < eL*0.05:
		mode = 1
	case eL < eR*0.05:
		mode = 2
	case eL > 0 && eR > 0 && cross/math.Sqrt(eL*eR) < -0.3:
		mode = 3
	}
	out := make([]int16, n)
	for i := range out {
		l, r := int32(stereo[2*i]), int32(stereo[2*i+1])
		switch mode {
		case 0:
			out[i] = int16((l + r) / 2)
		case 1:
			out[i] = int16(l)
		case 2:
			out[i] = int16(r)
		case 3:
			out[i] = int16((l - r) / 2)
		}
	}
	return out
}

const (
	normTarget  = 0.7  // peak after normalization, of full scale
	normMaxGain = 12.0 // ~ +22 dB: enough for a low mic gain, not enough to turn hiss into "speech"
)

// PrepareSpeech readies a recording for Whisper: removes DC offset and
// low-frequency rumble (a ~80 Hz high-pass) and brings a quiet recording up to
// a normal level. A low mic gain is common on Linux and costs Whisper accuracy.
func PrepareSpeech(samples []int16) []int16 {
	if len(samples) == 0 {
		return samples
	}
	// One-pole DC blocker / high-pass: y[n] = x[n] - x[n-1] + a*y[n-1].
	const a = 1 - 2*math.Pi*80/SampleRate
	f := make([]float64, len(samples))
	var px, py, peak float64
	px = float64(samples[0])
	for i, s := range samples {
		x := float64(s)
		py = x - px + a*py
		px = x
		f[i] = py
		peak = max(peak, math.Abs(py))
	}
	gain := 1.0
	if peak > 0 {
		gain = min(normTarget*32767/peak, normMaxGain)
	}
	gain = max(gain, 1) // never turn a healthy recording down
	out := make([]int16, len(f))
	for i, v := range f {
		out[i] = int16(max(-32768, min(32767, math.Round(v*gain))))
	}
	return out
}
