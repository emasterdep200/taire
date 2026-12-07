// Package textclean turns raw terminal output into clean, human-readable text:
// it strips escape sequences, applies carriage returns/backspaces, filters noise
// and splits text into sentences for speech.
package textclean

import (
	"net/url"
	"strings"
	"unicode/utf8"
)

const maxLineRunes = 4096

type state uint8

const (
	stGround state = iota
	stEsc
	stEscInter // ESC followed by an intermediate byte (e.g. ESC ( B)
	stCSI
	stString    // OSC/DCS/APC/PM/SOS payload until BEL or ST
	stStringEsc // saw ESC inside a string (possible ST)
)

// Stripper is a streaming, stateful cleaner for one terminal's output.
// It is not safe for concurrent use.
type Stripper struct {
	st        state
	strKind   byte // ']' OSC, 'P' DCS, '_' APC, '^' PM, 'X' SOS
	strBuf    []byte
	csiBuf    []byte
	line      []rune
	col       int
	pending   []byte // incomplete UTF-8 sequence
	altScreen bool   // full-screen TUI active (vim, htop, less): its output is not text
	OnTitle   func(string)
	OnCwd     func(string)
}

// Feed consumes a chunk and returns the lines completed by it (without '\n').
func (s *Stripper) Feed(data []byte) []string {
	var out []string
	if len(s.pending) > 0 {
		data = append(s.pending, data...)
		s.pending = nil
	}
	for i := 0; i < len(data); {
		b := data[i]
		switch s.st {
		case stGround:
			switch {
			case b == 0x1b:
				s.st = stEsc
			case b == '\n':
				if s.altScreen {
					s.line, s.col = s.line[:0], 0
				} else {
					out = append(out, s.takeLine())
				}
			case b == '\r':
				s.col = 0
			case b == '\b':
				if s.col > 0 {
					s.col--
				}
			case b == '\t':
				next := (s.col/8 + 1) * 8
				for s.col < next {
					s.put(' ')
				}
			case b == 0x9b: // 8-bit CSI (rare; only valid as a lone byte in non-UTF-8 streams)
				s.st, s.csiBuf = stCSI, s.csiBuf[:0]
			case b < 0x20 || b == 0x7f:
				// other C0 controls (BEL, SO/SI, ...) are dropped
			case b < 0x80:
				s.put(rune(b))
			default:
				if !utf8.FullRune(data[i:]) {
					s.pending = append(s.pending[:0], data[i:]...)
					return out
				}
				r, size := utf8.DecodeRune(data[i:])
				if r != utf8.RuneError {
					s.put(r)
				}
				i += size
				continue
			}
		case stEsc:
			switch {
			case b == '[':
				s.st, s.csiBuf = stCSI, s.csiBuf[:0]
			case b == ']' || b == 'P' || b == '_' || b == '^' || b == 'X':
				s.st, s.strKind, s.strBuf = stString, b, s.strBuf[:0]
			case b >= 0x20 && b <= 0x2f:
				s.st = stEscInter
			default:
				s.st = stGround // two-byte sequence (ESC 7, ESC =, ESC M, ...)
			}
		case stEscInter:
			if b < 0x20 || b > 0x2f {
				s.st = stGround
			}
		case stCSI:
			if b >= 0x40 && b <= 0x7e {
				s.csi(b)
				s.st = stGround
			} else if len(s.csiBuf) < 64 {
				s.csiBuf = append(s.csiBuf, b)
			}
		case stString:
			switch b {
			case 0x07:
				s.endString()
			case 0x1b:
				s.st = stStringEsc
			default:
				if len(s.strBuf) < 4096 {
					s.strBuf = append(s.strBuf, b)
				}
			}
		case stStringEsc:
			if b == '\\' {
				s.endString()
			} else {
				s.st = stString
				s.strBuf = append(s.strBuf, 0x1b, b)
			}
		}
		i++
	}
	return out
}

// Partial returns the current unterminated line (e.g. a prompt).
func (s *Stripper) Partial() string { return strings.TrimRight(string(s.line), " ") }

// InAltScreen reports whether a full-screen program currently owns the terminal.
func (s *Stripper) InAltScreen() bool { return s.altScreen }

func (s *Stripper) put(r rune) {
	if s.altScreen {
		return
	}
	if s.col < len(s.line) {
		s.line[s.col] = r
	} else if len(s.line) < maxLineRunes {
		for len(s.line) < s.col {
			s.line = append(s.line, ' ')
		}
		s.line = append(s.line, r)
	}
	s.col++
}

func (s *Stripper) takeLine() string {
	l := strings.TrimRight(string(s.line), " ")
	s.line, s.col = s.line[:0], 0
	return l
}

func (s *Stripper) csi(final byte) {
	params := string(s.csiBuf)
	if (final == 'h' || final == 'l') && (params == "?1049" || params == "?1047" || params == "?47") {
		s.altScreen = final == 'h'
		s.line, s.col = s.line[:0], 0
		return
	}
	switch final {
	case 'K': // erase in line
		switch params {
		case "", "0":
			if s.col < len(s.line) {
				s.line = s.line[:s.col]
			}
		case "1":
			for i := 0; i < s.col && i < len(s.line); i++ {
				s.line[i] = ' '
			}
		case "2":
			s.line = s.line[:0]
		}
	case 'G': // cursor horizontal absolute
		s.col = atoiDefault(params, 1) - 1
	case 'C': // cursor forward
		s.col += atoiDefault(params, 1)
	case 'D': // cursor back
		s.col -= atoiDefault(params, 1)
	}
	if s.col < 0 {
		s.col = 0
	}
	if s.col > maxLineRunes {
		s.col = maxLineRunes
	}
}

func (s *Stripper) endString() {
	s.st = stGround
	if s.strKind != ']' {
		return
	}
	num, arg, ok := strings.Cut(string(s.strBuf), ";")
	if !ok {
		return
	}
	switch num {
	case "0", "2":
		if s.OnTitle != nil {
			s.OnTitle(arg)
		}
	case "7":
		if s.OnCwd != nil {
			if u, err := url.Parse(arg); err == nil && u.Scheme == "file" && u.Path != "" {
				s.OnCwd(u.Path)
			}
		}
	}
}

func atoiDefault(s string, def int) int {
	n, seen := 0, false
	for _, c := range s {
		if c < '0' || c > '9' {
			break
		}
		n = n*10 + int(c-'0')
		seen = true
	}
	if !seen || n == 0 {
		return def
	}
	return n
}
