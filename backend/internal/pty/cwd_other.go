//go:build !linux

package pty

// processCwd is not available here; callers fall back to the cwd the shell
// reported with OSC 7.
func processCwd(int) string { return "" }
