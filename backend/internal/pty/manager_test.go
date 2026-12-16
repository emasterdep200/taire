//go:build !windows

package pty

import (
	"bytes"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

type recorder struct {
	mu    sync.Mutex
	out   map[uint32]*bytes.Buffer
	exits chan [2]int
}

func newRecorder() *recorder {
	return &recorder{out: map[uint32]*bytes.Buffer{}, exits: make(chan [2]int, 8)}
}

func (r *recorder) output(id uint32, data []byte) {
	r.mu.Lock()
	defer r.mu.Unlock()
	b, ok := r.out[id]
	if !ok {
		b = &bytes.Buffer{}
		r.out[id] = b
	}
	b.Write(data)
}

func (r *recorder) exit(id uint32, code int) { r.exits <- [2]int{int(id), code} }

func (r *recorder) waitFor(t *testing.T, id uint32, s string) {
	t.Helper()
	deadline := time.Now().Add(5 * time.Second)
	for time.Now().Before(deadline) {
		r.mu.Lock()
		got := ""
		if b, ok := r.out[id]; ok {
			got = b.String()
		}
		r.mu.Unlock()
		if strings.Contains(got, s) {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("pane %d: timed out waiting for %q", id, s)
}

func shOpts() Options { return Options{Shell: "/bin/sh", Cols: 100, Rows: 30} }

func TestSpawnWriteAndExit(t *testing.T) {
	r := newRecorder()
	m := NewManager(r.output, r.exit)

	id, err := m.Spawn(shOpts())
	if err != nil {
		t.Fatal(err)
	}
	if err := m.Write(id, []byte("echo hola-$TERMEX_PANE_ID\n")); err != nil {
		t.Fatal(err)
	}
	r.waitFor(t, id, "hola-1")

	if err := m.Write(id, []byte("exit 3\n")); err != nil {
		t.Fatal(err)
	}
	select {
	case e := <-r.exits:
		if e[0] != int(id) || e[1] != 3 {
			t.Fatalf("exit = %v, want [%d 3]", e, id)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("no exit event")
	}
	if len(m.IDs()) != 0 {
		t.Fatalf("pane still registered: %v", m.IDs())
	}
}

func TestResize(t *testing.T) {
	r := newRecorder()
	m := NewManager(r.output, r.exit)
	id, err := m.Spawn(shOpts())
	if err != nil {
		t.Fatal(err)
	}
	defer m.CloseAll()

	if err := m.Resize(id, 123, 45); err != nil {
		t.Fatal(err)
	}
	m.Write(id, []byte("stty size\n"))
	r.waitFor(t, id, "45 123")
}

func TestPanesAreIsolated(t *testing.T) {
	r := newRecorder()
	m := NewManager(r.output, r.exit)
	a, _ := m.Spawn(shOpts())
	b, _ := m.Spawn(shOpts())
	defer m.CloseAll()

	m.Write(a, []byte("X=solo-a; echo val=$X\n"))
	r.waitFor(t, a, "val=solo-a")
	m.Write(b, []byte("echo val=[$X]\n"))
	r.waitFor(t, b, "val=[]")
}

func TestCloseKillsChildren(t *testing.T) {
	r := newRecorder()
	m := NewManager(r.output, r.exit)
	id, _ := m.Spawn(shOpts())
	m.Write(id, []byte("sleep 1000 & echo started\n"))
	r.waitFor(t, id, "started")

	start := time.Now()
	if err := m.Close(id); err != nil {
		t.Fatal(err)
	}
	if time.Since(start) > 3*time.Second {
		t.Fatalf("close took %v", time.Since(start))
	}
	if err := m.Write(id, []byte("x")); err != ErrNotFound {
		t.Fatalf("write after close: %v", err)
	}
}

func TestBuildEnvLocaleOnDarwin(t *testing.T) {
	t.Setenv("LANG", "")
	t.Setenv("LC_ALL", "")
	t.Setenv("LC_CTYPE", "")
	for _, k := range []string{"LANG", "LC_ALL", "LC_CTYPE"} {
		os.Unsetenv(k)
	}
	env := buildEnv(1, nil)
	if got := hasLocale(env); got != (runtime.GOOS == "darwin") {
		t.Fatalf("hasLocale = %v on %s; env %v", got, runtime.GOOS, env)
	}

	t.Setenv("LANG", "es_MX.UTF-8")
	if env := buildEnv(1, nil); slices.Contains(env, "LANG=en_US.UTF-8") {
		t.Fatal("overrode the user's LANG")
	}
}

func TestBuildEnvDropsHostTerminalVars(t *testing.T) {
	t.Setenv("TERM_PROGRAM", "Apple_Terminal")
	t.Setenv("TERM_SESSION_ID", "abc")
	t.Setenv("TERM", "dumb")
	env := buildEnv(7, []string{"X=1"})
	for _, kv := range env {
		if kv == "TERM_PROGRAM=Apple_Terminal" || strings.HasPrefix(kv, "TERM_SESSION_ID=") || kv == "TERM=dumb" {
			t.Fatalf("leaked %q", kv)
		}
	}
	for _, want := range []string{"TERM=xterm-256color", "TERM_PROGRAM=Taire", "TERMEX_PANE_ID=7", "X=1"} {
		if !slices.Contains(env, want) {
			t.Fatalf("missing %q in %v", want, env)
		}
	}
}

func TestCwdFollowsShell(t *testing.T) {
	if runtime.GOOS != "linux" && runtime.GOOS != "darwin" {
		t.Skip("process cwd is only read on Linux and macOS")
	}
	r := newRecorder()
	m := NewManager(r.output, r.exit)
	defer m.CloseAll()

	id, err := m.Spawn(shOpts())
	if err != nil {
		t.Fatal(err)
	}
	dir, _ := filepath.EvalSymlinks(t.TempDir())
	if err := m.Write(id, []byte("cd '"+dir+"' && echo listo-$((40+2))\n")); err != nil {
		t.Fatal(err)
	}
	r.waitFor(t, id, "listo-42")
	if got := m.Cwd(id); got != dir {
		t.Fatalf("Cwd = %q, want %q", got, dir)
	}
}

func TestRunningListsJobsNotTheShell(t *testing.T) {
	r := newRecorder()
	m := NewManager(r.output, r.exit)
	defer m.CloseAll()
	idle, _ := m.Spawn(shOpts())
	busy, _ := m.Spawn(shOpts())
	m.Write(idle, []byte("echo listo-$((40+2))\n"))
	r.waitFor(t, idle, "listo-42")
	m.Write(busy, []byte("sleep 5 & echo listo-$((40+2))\n"))
	r.waitFor(t, busy, "listo-42")
	m.Write(busy, []byte("cat | cat\n"))

	want := []string{"cat", "sleep"}
	var got map[uint32][]string
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(50 * time.Millisecond) {
		var err error
		if got, err = m.Running(); err != nil {
			t.Fatal(err)
		}
		slices.Sort(got[busy])
		if slices.Equal(got[busy], want) {
			break
		}
	}
	if len(got) != 1 || !slices.Equal(got[busy], want) {
		t.Fatalf("Running = %v, want only pane %d: %v", got, busy, want)
	}
}

func TestParsePs(t *testing.T) {
	out := `  10    10 ttys001  Ss   -zsh
  11    10 ttys001  S    helper
  20    20 ttys001  S+   /usr/local/bin/node
  21    20 ttys001  S+   /bin/cat
  30    30 ttys001  Z    (gone)
  40    40 ttys002  S+   /usr/bin/vim
  50    50 ??       Ss   /sbin/launchd
`
	got := parsePs(out, []int{10, 50})
	if len(got) != 1 || !slices.Equal(got[10], []string{"node"}) {
		t.Fatalf("parsePs = %v", got)
	}
}
