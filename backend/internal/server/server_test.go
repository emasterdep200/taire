//go:build !windows

package server

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
	"github.com/emasterdep200/taire/backend/internal/history"
	"github.com/emasterdep200/taire/backend/internal/pty"
)

type testClient struct {
	t   *testing.T
	ws  *websocket.Conn
	ctx context.Context
	out map[uint32]*strings.Builder
	// events holds every JSON frame read so far that no predicate consumed.
	events []map[string]any
}

func dial(t *testing.T, url string) *testClient {
	t.Helper()
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	t.Cleanup(cancel)
	ws, _, err := websocket.Dial(ctx, url, nil)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ws.CloseNow() })
	return &testClient{t: t, ws: ws, ctx: ctx, out: map[uint32]*strings.Builder{}}
}

// next reads frames, buffering binary output, until a JSON frame matches pred.
// With a nil pred it returns after the first binary frame.
func (c *testClient) next(pred func(map[string]any) bool) map[string]any {
	c.t.Helper()
	for {
		typ, data, err := c.ws.Read(c.ctx)
		if err != nil {
			c.t.Fatal(err)
		}
		if typ == websocket.MessageBinary {
			id := binary.BigEndian.Uint32(data)
			if c.out[id] == nil {
				c.out[id] = &strings.Builder{}
			}
			c.out[id].Write(data[4:])
			if pred == nil {
				return nil
			}
			continue
		}
		var m map[string]any
		json.Unmarshal(data, &m)
		if pred != nil && pred(m) {
			return m
		}
		c.events = append(c.events, m)
	}
}

// waitEvent returns the first frame matching pred, including ones already read.
func (c *testClient) waitEvent(pred func(map[string]any) bool) map[string]any {
	c.t.Helper()
	for i, m := range c.events {
		if pred(m) {
			c.events = append(c.events[:i], c.events[i+1:]...)
			return m
		}
	}
	return c.next(pred)
}

func (c *testClient) call(req map[string]any) map[string]any {
	c.t.Helper()
	b, _ := json.Marshal(req)
	if err := c.ws.Write(c.ctx, websocket.MessageText, b); err != nil {
		c.t.Fatal(err)
	}
	id := req["id"].(int)
	m := c.next(func(m map[string]any) bool { v, ok := m["id"].(float64); return ok && int(v) == id })
	if e, ok := m["error"]; ok {
		c.t.Fatalf("%v: %v", req["op"], e)
	}
	return m
}

func (c *testClient) waitOutput(id uint32, s string) {
	c.t.Helper()
	for c.out[id] == nil || !strings.Contains(c.out[id].String(), s) {
		c.next(nil)
	}
}

func shManager(o pty.OutputFunc, e pty.ExitFunc) *pty.Manager { return pty.NewManager(o, e) }

func TestRejectsBadToken(t *testing.T) {
	ts := httptest.NewServer(New("secret", shManager, Options{}).Handler())
	defer ts.Close()
	resp, err := http.Get(ts.URL + "/ws?token=nope")
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("status %d", resp.StatusCode)
	}
}

func TestEndToEnd(t *testing.T) {
	t.Setenv("SHELL", "/bin/sh")
	// Like Taire's own panes: no VTE, so bash never reports its cwd (OSC 7).
	t.Setenv("VTE_VERSION", "")
	store, err := history.Open(filepath.Join(t.TempDir(), "h.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer store.Close()
	s := New("secret", shManager, Options{Store: store})
	defer s.Shutdown()
	ts := httptest.NewServer(s.Handler())
	defer ts.Close()

	c := dial(t, "ws"+strings.TrimPrefix(ts.URL, "http")+"/ws?token=secret")
	c.next(func(m map[string]any) bool { return m["ev"] == "hello" })

	r := c.call(map[string]any{"id": 1, "op": "spawn", "cols": 90, "rows": 20, "workspaceId": 4, "cwd": "/tmp"})
	pane := uint32(r["paneId"].(float64))

	// Keyboard input over a binary frame.
	frame := binary.BigEndian.AppendUint32(nil, pane)
	frame = append(frame, "echo bin-$((20+22))\n"...)
	c.ws.Write(c.ctx, websocket.MessageBinary, frame)
	c.waitOutput(pane, "bin-42")

	// Composer input over RPC.
	c.call(map[string]any{"id": 2, "op": "input", "paneId": pane, "text": "echo rpc-ok\n"})
	c.waitOutput(pane, "rpc-ok")

	c.call(map[string]any{"id": 10, "op": "log", "paneId": pane, "kind": "user_text", "text": "echo rpc-ok"})
	// A cd the shell never reports: the prompt only retitles the pane, and the
	// UI must still learn the new folder, or it saves the session where it began.
	c.ws.Write(c.ctx, websocket.MessageBinary, append(binary.BigEndian.AppendUint32(nil, pane),
		"cd /usr; printf '\\033]0;en usr\\007'\n"...))
	if runtime.GOOS == "linux" {
		c.next(func(m map[string]any) bool { return m["ev"] == "pane_meta" && m["cwd"] == "/usr" })
	}
	time.Sleep(300 * time.Millisecond)

	// Layout is annotated with the shell's cwd (from OSC 7, bash only) and survives a reload.
	layout := map[string]any{"type": "pane", "paneId": pane}
	c.call(map[string]any{"id": 11, "op": "workspaces.save", "activeIndex": 0,
		"workspaces": []any{map[string]any{"id": 4, "name": "Dev", "layout": layout}}})
	loaded := c.call(map[string]any{"id": 12, "op": "workspaces.load"})
	ws := loaded["workspaces"].([]any)[0].(map[string]any)
	if ws["name"] != "Dev" || ws["layout"].(map[string]any)["type"] != "pane" {
		t.Fatalf("loaded %v", loaded)
	}

	// The library keeps named copies, annotated like the live session.
	c.call(map[string]any{"id": 20, "op": "library.save", "kind": "space", "name": "Proyecto",
		"activeIndex": 0, "workspaces": []any{map[string]any{"id": 4, "name": "Dev", "layout": layout}}})
	lib := c.call(map[string]any{"id": 21, "op": "library.list", "kind": "space"})
	entries := lib["entries"].([]any)
	if len(entries) != 1 || entries[0].(map[string]any)["name"] != "Proyecto" {
		t.Fatalf("library %v", lib)
	}
	entry := entries[0].(map[string]any)
	saved := entry["workspaces"].([]any)[0].(map[string]any)["layout"].(map[string]any)
	// The shell never reported OSC 7 here: the cwd must come from the live
	// process, so a workspace reopens where the user cd'd, not where it began.
	if wantCwd := "/usr"; runtime.GOOS == "linux" && saved["cwd"] != wantCwd {
		t.Fatalf("library layout cwd = %v, want %s", saved["cwd"], wantCwd)
	} else if saved["cwd"] == nil {
		t.Fatalf("library layout not annotated with cwd: %v", saved)
	}
	c.call(map[string]any{"id": 22, "op": "library.delete", "entryId": entry["id"]})
	if lib := c.call(map[string]any{"id": 23, "op": "library.list", "kind": "space"}); len(lib["entries"].([]any)) != 0 {
		t.Fatalf("not deleted: %v", lib)
	}

	res := c.call(map[string]any{"id": 13, "op": "history.search", "query": map[string]any{"text": "rpc-ok"}})
	rows := res["rows"].([]any)
	kinds := map[string]bool{}
	for _, r := range rows {
		kinds[r.(map[string]any)["kind"].(string)] = true
	}
	if !kinds["user_text"] || !kinds["terminal_out"] {
		t.Fatalf("search rows: %v", rows)
	}

	c.call(map[string]any{"id": 3, "op": "input", "paneId": pane, "text": "exit 0\n"})
	ev := c.next(func(m map[string]any) bool { return m["ev"] == "exited" })
	if uint32(ev["paneId"].(float64)) != pane {
		t.Fatalf("exited event for wrong pane: %v", ev)
	}
}
