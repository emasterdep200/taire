//go:build linux

package stt

import (
	"os/exec"
	"syscall"
)

// setProcAttrs kills whisper-server if the daemon dies without cleaning up.
func setProcAttrs(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
}
