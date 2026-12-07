package textclean

import (
	"reflect"
	"testing"
)

func feedAll(s *Stripper, chunks ...string) []string {
	var out []string
	for _, c := range chunks {
		out = append(out, s.Feed([]byte(c))...)
	}
	return out
}

func TestStripsColorsAndCursorMoves(t *testing.T) {
	var s Stripper
	got := feedAll(&s, "\x1b[0m\x1b[1m\x1b[32muser@host\x1b[0m:~$ ls\r\n", "a\x1b[2Cb\n")
	want := []string{"user@host:~$ ls", "a  b"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestCarriageReturnOverwritesProgress(t *testing.T) {
	var s Stripper
	got := feedAll(&s, "progress 10%\rprogress 55%\rdone\x1b[K\n")
	if want := []string{"done"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestBackspaceAndTabs(t *testing.T) {
	var s Stripper
	got := feedAll(&s, "abc\b\bX\n", "a\tb\n")
	if want := []string{"aXc", "a       b"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestOSCTitleAndCwdAcrossChunks(t *testing.T) {
	var title, cwd string
	s := Stripper{OnTitle: func(v string) { title = v }, OnCwd: func(v string) { cwd = v }}
	got := feedAll(&s,
		"\x1b]0;my ti", "tle\x07",
		"\x1b]7;file://fedora/home/me/my%20dir\x1b", "\\",
		"\x1b]133;A\x1b\\hola\n",
	)
	if title != "my title" || cwd != "/home/me/my dir" {
		t.Fatalf("title=%q cwd=%q", title, cwd)
	}
	if want := []string{"hola"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestUTF8SplitAcrossChunks(t *testing.T) {
	var s Stripper
	b := []byte("¿Qué tal? ñ\n")
	var got []string
	for i := range b {
		got = append(got, s.Feed(b[i:i+1])...)
	}
	if want := []string{"¿Qué tal? ñ"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q want %q", got, want)
	}
}

func TestPartialPrompt(t *testing.T) {
	var s Stripper
	s.Feed([]byte("$ "))
	if s.Partial() != "$" {
		t.Fatalf("partial=%q", s.Partial())
	}
}

func TestIsNoise(t *testing.T) {
	noise := []string{"", "   ", "──────────", "│  │", "⠋", "45%", "[####    ] 12/40", "..."}
	for _, n := range noise {
		if !IsNoise(n) {
			t.Errorf("%q should be noise", n)
		}
	}
	for _, ok := range []string{"Done.", "│ hola │", "error: x", "3 files changed"} {
		if IsNoise(ok) {
			t.Errorf("%q should not be noise", ok)
		}
	}
}

func TestSentences(t *testing.T) {
	got := Sentences("Hola mundo. ¿Cómo estás? Bien!\nVersión 3.5 lista\n──────\nSr. Pérez llegó. Ok.")
	want := []string{"Hola mundo.", "¿Cómo estás?", "Bien!", "Versión 3.5 lista", "Sr. Pérez llegó. Ok."}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q\nwant %q", got, want)
	}
}

func TestAlternateScreenIsIgnored(t *testing.T) {
	var s Stripper
	got := feedAll(&s, "$ htop\n", "\x1b[?1049h\x1b[1;1HCPU[|||  ]\n\x1b[2;1HMem\n", "\x1b[?1049l", "$ echo back\n")
	want := []string{"$ htop", "$ echo back"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("got %q want %q", got, want)
	}
	if s.InAltScreen() {
		t.Fatal("still in alt screen")
	}
}
