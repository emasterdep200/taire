//go:build !linux

package stt

import "os/exec"

func setProcAttrs(*exec.Cmd) {}
