//go:build windows

package pty

import (
	"os"
	"os/exec"

	gopty "github.com/aymanbagabas/go-pty"
)

func defaultShell() (string, []string) {
	for _, sh := range []string{"pwsh.exe", "powershell.exe"} {
		if p, err := exec.LookPath(sh); err == nil {
			return p, []string{"-NoLogo"}
		}
	}
	if c := os.Getenv("COMSPEC"); c != "" {
		return c, nil
	}
	return "cmd.exe", nil
}

func afterStart(gopty.Pty) {}

// afterExit closes the ConPTY: its output pipe does not reach EOF on its own.
func afterExit(p gopty.Pty) { _ = p.Close() }

func terminate(proc *os.Process, _ bool) {
	if proc != nil {
		_ = proc.Kill()
	}
}
