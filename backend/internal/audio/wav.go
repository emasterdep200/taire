// Package audio captures microphone input (and, later, plays speech).
package audio

import (
	"encoding/binary"
	"errors"
	"math"
	"time"
)

// SampleRate is what Whisper expects: 16 kHz mono.
const SampleRate = 16000

// ErrBusy is returned when a recording is already in progress.
var ErrBusy = errors.New("audio: already recording")

// EncodeWAV wraps 16-bit mono PCM samples in a RIFF/WAVE container.
func EncodeWAV(samples []int16, rate int) []byte {
	dataLen := len(samples) * 2
	b := make([]byte, 44+dataLen)
	copy(b[0:], "RIFF")
	binary.LittleEndian.PutUint32(b[4:], uint32(36+dataLen))
	copy(b[8:], "WAVEfmt ")
	binary.LittleEndian.PutUint32(b[16:], 16)             // fmt chunk size
	binary.LittleEndian.PutUint16(b[20:], 1)              // PCM
	binary.LittleEndian.PutUint16(b[22:], 1)              // mono
	binary.LittleEndian.PutUint32(b[24:], uint32(rate))   // sample rate
	binary.LittleEndian.PutUint32(b[28:], uint32(rate*2)) // byte rate
	binary.LittleEndian.PutUint16(b[32:], 2)              // block align
	binary.LittleEndian.PutUint16(b[34:], 16)             // bits per sample
	copy(b[36:], "data")
	binary.LittleEndian.PutUint32(b[40:], uint32(dataLen))
	for i, s := range samples {
		binary.LittleEndian.PutUint16(b[44+i*2:], uint16(s))
	}
	return b
}

// RMS returns the root-mean-square level of samples, normalized to 0..1.
func RMS(samples []int16) float32 {
	if len(samples) == 0 {
		return 0
	}
	var sum float64
	for _, s := range samples {
		f := float64(s) / 32768
		sum += f * f
	}
	return float32(math.Sqrt(sum / float64(len(samples))))
}

// PeakRMS returns the highest RMS over consecutive windows of the given length.
// Speech comes in bursts, so this separates it from steady background noise
// better than the overall RMS.
func PeakRMS(samples []int16, window time.Duration) float32 {
	n := int(window.Seconds() * SampleRate)
	if n <= 0 || len(samples) <= n {
		return RMS(samples)
	}
	var peak float32
	for i := 0; i+n <= len(samples); i += n / 2 {
		if r := RMS(samples[i : i+n]); r > peak {
			peak = r
		}
	}
	return peak
}

// Duration returns the length in seconds of samples at SampleRate.
func Duration(samples []int16) float64 { return float64(len(samples)) / SampleRate }
