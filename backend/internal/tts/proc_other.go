//go:build !linux

package tts

import "os/exec"

func setProcAttrs(*exec.Cmd) {}
