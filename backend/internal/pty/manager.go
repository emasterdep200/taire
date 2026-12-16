// Package pty manages isolated pseudo-terminal sessions (one per pane).
package pty

import (
	"errors"
	"fmt"
	"os"
	"runtime"
	"strings"
	"sync"
	"time"

	gopty "github.com/aymanbagabas/go-pty"
)

// ErrNotFound is returned when a pane id does not exist.
var ErrNotFound = errors.New("pty: pane not found")

const readBufSize = 32 * 1024

// OutputFunc receives PTY output. data is only valid during the call;
// implementations must copy it if they need to keep it.
type OutputFunc func(id uint32, data []byte)

// ExitFunc is called once when a pane's process has exited and its output is drained.
type ExitFunc func(id uint32, code int)

// Options configures a new pane.
type Options struct {
	Cols, Rows int
	Cwd        string
	Shell      string   // empty = platform default
	Args       []string // used only when Shell is set
	Env        []string // extra KEY=VALUE entries
}

type pane struct {
	id   uint32
	pty  gopty.Pty
	cmd  *gopty.Cmd
	done chan struct{} // closed when process exited and reader finished

	writeMu sync.Mutex
}

// Manager owns every pane's PTY and process.
type Manager struct {
	mu       sync.Mutex
	panes    map[uint32]*pane
	nextID   uint32
	onOutput OutputFunc
	onExit   ExitFunc
}

// NewManager creates a manager. Callbacks are invoked from per-pane goroutines.
func NewManager(onOutput OutputFunc, onExit ExitFunc) *Manager {
	return &Manager{panes: map[uint32]*pane{}, onOutput: onOutput, onExit: onExit}
}

// Spawn starts a new shell attached to its own PTY and returns its pane id.
func (m *Manager) Spawn(o Options) (uint32, error) {
	if o.Cols <= 0 {
		o.Cols = 80
	}
	if o.Rows <= 0 {
		o.Rows = 24
	}
	shell, args := o.Shell, o.Args
	if shell == "" {
		shell, args = defaultShell()
	}

	p, err := gopty.New()
	if err != nil {
		return 0, fmt.Errorf("pty: create: %w", err)
	}
	if err := p.Resize(o.Cols, o.Rows); err != nil {
		p.Close()
		return 0, fmt.Errorf("pty: resize: %w", err)
	}

	m.mu.Lock()
	m.nextID++
	id := m.nextID
	m.mu.Unlock()

	cmd := p.Command(shell, args...)
	cmd.Dir = resolveCwd(o.Cwd)
	cmd.Env = buildEnv(id, o.Env)
	if err := cmd.Start(); err != nil {
		p.Close()
		return 0, fmt.Errorf("pty: start %s: %w", shell, err)
	}
	afterStart(p)

	pn := &pane{id: id, pty: p, cmd: cmd, done: make(chan struct{})}
	m.mu.Lock()
	m.panes[id] = pn
	m.mu.Unlock()

	go m.run(pn)
	return id, nil
}

// run reads output until EOF and reports the exit code.
func (m *Manager) run(pn *pane) {
	waitDone := make(chan int, 1)
	go func() {
		code := 0
		if err := pn.cmd.Wait(); err != nil {
			code = -1
		}
		if pn.cmd.ProcessState != nil {
			code = pn.cmd.ProcessState.ExitCode()
		}
		afterExit(pn.pty)
		waitDone <- code
	}()

	buf := make([]byte, readBufSize)
	for {
		n, err := pn.pty.Read(buf)
		if n > 0 && m.onOutput != nil {
			m.onOutput(pn.id, buf[:n])
		}
		if err != nil {
			break
		}
	}

	var code int
	select {
	case code = <-waitDone:
	case <-time.After(3 * time.Second):
		// Output closed but the process lingers (e.g. detached the tty): force it.
		terminate(pn.cmd.Process, true)
		code = <-waitDone
	}
	pn.pty.Close()

	m.mu.Lock()
	delete(m.panes, pn.id)
	m.mu.Unlock()
	close(pn.done)
	if m.onExit != nil {
		m.onExit(pn.id, code)
	}
}

func (m *Manager) get(id uint32) (*pane, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	pn, ok := m.panes[id]
	if !ok {
		return nil, ErrNotFound
	}
	return pn, nil
}

// Write sends input bytes to a pane.
func (m *Manager) Write(id uint32, data []byte) error {
	pn, err := m.get(id)
	if err != nil {
		return err
	}
	pn.writeMu.Lock()
	defer pn.writeMu.Unlock()
	_, err = pn.pty.Write(data)
	return err
}

// Resize changes a pane's terminal size.
func (m *Manager) Resize(id uint32, cols, rows int) error {
	if cols <= 0 || rows <= 0 {
		return fmt.Errorf("pty: invalid size %dx%d", cols, rows)
	}
	pn, err := m.get(id)
	if err != nil {
		return err
	}
	return pn.pty.Resize(cols, rows)
}

// Close terminates a pane's process tree and waits (bounded) for cleanup.
func (m *Manager) Close(id uint32) error {
	pn, err := m.get(id)
	if err != nil {
		return err
	}
	terminate(pn.cmd.Process, false)
	select {
	case <-pn.done:
		return nil
	case <-time.After(2 * time.Second):
	}
	terminate(pn.cmd.Process, true)
	select {
	case <-pn.done:
	case <-time.After(2 * time.Second):
		return fmt.Errorf("pty: pane %d did not exit", id)
	}
	return nil
}

// IDs returns the ids of live panes.
func (m *Manager) IDs() []uint32 {
	m.mu.Lock()
	defer m.mu.Unlock()
	ids := make([]uint32, 0, len(m.panes))
	for id := range m.panes {
		ids = append(ids, id)
	}
	return ids
}

// CloseAll terminates every pane concurrently.
func (m *Manager) CloseAll() {
	var wg sync.WaitGroup
	for _, id := range m.IDs() {
		wg.Add(1)
		go func(id uint32) {
			defer wg.Done()
			_ = m.Close(id)
		}(id)
	}
	wg.Wait()
}

// Cwd returns the current working directory of pane id's shell, or "" when
// the platform cannot tell (the caller should fall back to OSC 7 reports).
func (m *Manager) Cwd(id uint32) string {
	pn, err := m.get(id)
	if err != nil || pn.cmd.Process == nil {
		return ""
	}
	return processCwd(pn.cmd.Process.Pid)
}

// Running returns the names of the programs alive in each pane besides its
// shell, in the foreground or not. Idle panes are left out.
func (m *Manager) Running() (map[uint32][]string, error) {
	m.mu.Lock()
	paneOf := map[int]uint32{}
	shells := make([]int, 0, len(m.panes))
	for id, pn := range m.panes {
		if pn.cmd.Process != nil {
			paneOf[pn.cmd.Process.Pid] = id
			shells = append(shells, pn.cmd.Process.Pid)
		}
	}
	m.mu.Unlock()
	if len(shells) == 0 {
		return nil, nil
	}
	byShell, err := childProcesses(shells)
	if err != nil {
		return nil, err
	}
	res := map[uint32][]string{}
	for pid, names := range byShell {
		res[paneOf[pid]] = names
	}
	return res, nil
}

func resolveCwd(cwd string) string {
	if cwd != "" {
		if st, err := os.Stat(cwd); err == nil && st.IsDir() {
			return cwd
		}
	}
	if home, err := os.UserHomeDir(); err == nil {
		return home
	}
	return ""
}

func buildEnv(id uint32, extra []string) []string {
	env := make([]string, 0, len(os.Environ())+len(extra)+3)
	for _, kv := range os.Environ() {
		if inheritedTermVar(kv) {
			continue
		}
		env = append(env, kv)
	}
	env = append(env,
		"TERM=xterm-256color",
		"COLORTERM=truecolor",
		"TERM_PROGRAM=Taire",
		fmt.Sprintf("TERMEX_PANE_ID=%d", id),
	)
	// Apps launched from Finder/Dock get no locale from launchd; without one,
	// zsh and most tools mangle UTF-8 (accents, emoji). Terminal.app sets it too.
	if runtime.GOOS == "darwin" && !hasLocale(env) {
		env = append(env, "LANG=en_US.UTF-8")
	}
	return append(env, extra...)
}

// inheritedTermVar reports variables that describe the terminal Taire itself
// was launched from. Leaking them misleads shells: with Terminal.app's
// TERM_PROGRAM/TERM_SESSION_ID, zsh runs its session-restore script in every pane.
func inheritedTermVar(kv string) bool {
	for _, p := range []string{"TERM=", "COLORTERM=", "TERM_PROGRAM=", "TERM_PROGRAM_VERSION=", "TERM_SESSION_ID=", "SHELL_SESSION_ID=", "ITERM_SESSION_ID="} {
		if strings.HasPrefix(kv, p) {
			return true
		}
	}
	return false
}

func hasLocale(env []string) bool {
	for _, kv := range env {
		if strings.HasPrefix(kv, "LANG=") || strings.HasPrefix(kv, "LC_ALL=") || strings.HasPrefix(kv, "LC_CTYPE=") {
			return true
		}
	}
	return false
}
