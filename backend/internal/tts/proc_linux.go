//go:build linux

package tts

import (
	"os/exec"
	"syscall"
)

// setProcAttrs kills piper if the daemon dies without cleaning up.
func setProcAttrs(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{Pdeathsig: syscall.SIGKILL}
}
