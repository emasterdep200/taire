//go:build !windows

package pty

import (
	"os"
	"runtime"
	"syscall"

	gopty "github.com/aymanbagabas/go-pty"
)

func defaultShell() (string, []string) {
	if sh := os.Getenv("SHELL"); sh != "" {
		return sh, []string{"-l"}
	}
	if runtime.GOOS == "darwin" {
		return "/bin/zsh", []string{"-l"} // macOS default shell since Catalina
	}
	return "/bin/sh", []string{"-l"}
}

// afterStart closes the parent's copy of the slave so reads on the master
// return EIO once every process holding the tty has exited.
func afterStart(p gopty.Pty) {
	if up, ok := p.(gopty.UnixPty); ok {
		_ = up.Slave().Close()
	}
}

func afterExit(gopty.Pty) {}

// terminate signals the whole process group (the shell runs in its own session).
func terminate(proc *os.Process, force bool) {
	if proc == nil {
		return
	}
	sig := syscall.SIGHUP
	if force {
		sig = syscall.SIGKILL
	}
	if err := syscall.Kill(-proc.Pid, sig); err != nil {
		_ = proc.Signal(sig)
	}
}
