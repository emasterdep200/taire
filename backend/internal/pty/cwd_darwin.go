//go:build darwin

package pty

import (
	"context"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

// processCwd returns the working directory of process pid. macOS has no /proc
// and zsh only reports OSC 7 inside Apple's Terminal, so ask lsof, which ships
// with every Mac. Output with -Fn is one field per line: "p<pid>", "fcwd", "n<path>".
func processCwd(pid int) string {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/usr/sbin/lsof", "-a", "-p", strconv.Itoa(pid), "-d", "cwd", "-Fn").Output()
	if err != nil {
		return ""
	}
	return parseLsofCwd(string(out))
}

func parseLsofCwd(out string) string {
	for line := range strings.SplitSeq(out, "\n") {
		if path, ok := strings.CutPrefix(line, "n"); ok && path != "" {
			return path
		}
	}
	return ""
}
