//go:build linux

package pty

import (
	"os"
	"strconv"
)

// processCwd returns the working directory of process pid, read from /proc.
// It works whether or not the shell reports its cwd with OSC 7.
func processCwd(pid int) string {
	dir, err := os.Readlink("/proc/" + strconv.Itoa(pid) + "/cwd")
	if err != nil {
		return ""
	}
	return dir
}
