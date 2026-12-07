package textclean

import (
	"strings"
	"unicode"
)

// IsNoise reports lines with no readable content: blanks, box drawing/rules,
// spinner frames and bare progress indicators.
func IsNoise(line string) bool {
	t := strings.TrimSpace(line)
	if t == "" {
		return true
	}
	letters := 0
	for _, r := range t {
		switch {
		case r >= 0x2500 && r <= 0x259f: // box drawing + block elements
		case r >= 0x2800 && r <= 0x28ff: // braille (spinners)
		case unicode.IsLetter(r):
			letters++
		}
	}
	if letters == 0 {
		// Only symbols/digits: "─────", "|", "45%", "[####   ]", "..."
		return true
	}
	return false
}

// Sentences splits text into speakable chunks: on sentence punctuation followed by
// whitespace, and on line breaks. Noise lines are dropped and very short pieces
// are merged into the previous one so speech flows naturally.
func Sentences(text string) []string {
	var out []string
	add := func(s string) {
		s = strings.Join(strings.Fields(s), " ")
		if s == "" || IsNoise(s) {
			return
		}
		if len(out) > 0 && len([]rune(s)) < 4 {
			out[len(out)-1] += " " + s
			return
		}
		out = append(out, s)
	}
	for _, line := range strings.Split(text, "\n") {
		rs := []rune(line)
		start := 0
		for i, r := range rs {
			if (r == '.' || r == '?' || r == '!') && (i+1 == len(rs) || unicode.IsSpace(rs[i+1])) {
				// Don't split after very short pieces ("Sr.", "p.ej."); decimals like
				// "3.5" never match because no space follows the dot.
				if r == '.' && i-start < 3 {
					continue
				}
				add(string(rs[start : i+1]))
				start = i + 1
			}
		}
		add(string(rs[start:]))
	}
	return out
}
