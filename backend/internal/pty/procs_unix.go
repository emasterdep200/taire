//go:build !windows

package pty

import (
	"context"
	"fmt"
	"os/exec"
	"path"
	"strconv"
	"strings"
	"time"
)

// childProcesses lists, for each shell pid, the jobs alive in its terminal.
// ps works the same on Linux and macOS, and one call covers every pane.
func childProcesses(shells []int) (map[int][]string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "ps", "-axo", "pid=,pgid=,tty=,stat=,comm=").Output()
	if err != nil {
		return nil, fmt.Errorf("pty: ps: %w", err)
	}
	return parsePs(string(out), shells), nil
}

// parsePs groups ps rows (pid pgid tty stat comm) by the shell owning their
// terminal. Every job is one process group, named after its leader; the shell's
// own group (its prompt helpers) does not count.
func parsePs(out string, shells []int) map[int][]string {
	type proc struct {
		pid, pgid int
		tty, name string
	}
	var procs []proc
	ttyOf := map[int]string{}
	for line := range strings.SplitSeq(out, "\n") {
		f := strings.Fields(line)
		if len(f) < 5 {
			continue
		}
		pid, err1 := strconv.Atoi(f[0])
		pgid, err2 := strconv.Atoi(f[1])
		if err1 != nil || err2 != nil || strings.HasPrefix(f[3], "Z") {
			continue
		}
		name := strings.Join(f[4:], " ")
		if strings.HasPrefix(name, "/") {
			name = path.Base(name) // macOS prints the full path
		}
		procs = append(procs, proc{pid, pgid, f[2], name})
		ttyOf[pid] = f[2]
	}

	res := map[int][]string{}
	for _, sh := range shells {
		tty := ttyOf[sh]
		if tty == "" || strings.HasPrefix(tty, "?") {
			continue
		}
		at := map[int]int{} // pgid -> index in names
		var names []string
		for _, p := range procs {
			if p.tty != tty || p.pgid == sh {
				continue
			}
			i, seen := at[p.pgid]
			if !seen {
				at[p.pgid] = len(names)
				names = append(names, p.name)
			} else if p.pid == p.pgid {
				names[i] = p.name
			}
		}
		if len(names) > 0 {
			res[sh] = names
		}
	}
	return res
}
