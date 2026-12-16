//go:build windows

package pty

import (
	"fmt"
	"strings"
	"syscall"
	"unsafe"
)

// childProcesses lists, for each shell pid, the programs it started.
func childProcesses(shells []int) (map[int][]string, error) {
	snap, err := syscall.CreateToolhelp32Snapshot(syscall.TH32CS_SNAPPROCESS, 0)
	if err != nil {
		return nil, fmt.Errorf("pty: process snapshot: %w", err)
	}
	defer syscall.CloseHandle(snap)

	owned := map[int]bool{}
	for _, sh := range shells {
		owned[sh] = true
	}
	res := map[int][]string{}
	var e syscall.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	for err = syscall.Process32First(snap, &e); err == nil; err = syscall.Process32Next(snap, &e) {
		name := syscall.UTF16ToString(e.ExeFile[:])
		parent := int(e.ParentProcessID)
		if owned[parent] && !strings.EqualFold(name, "conhost.exe") {
			res[parent] = append(res[parent], name)
		}
	}
	return res, nil
}
