//go:build darwin

package pty

import "testing"

func TestParseLsofCwd(t *testing.T) {
	if got := parseLsofCwd("p123\nfcwd\nn/Users/ana/proyecto con espacios\n"); got != "/Users/ana/proyecto con espacios" {
		t.Fatalf("got %q", got)
	}
	if got := parseLsofCwd(""); got != "" {
		t.Fatalf("got %q", got)
	}
}
