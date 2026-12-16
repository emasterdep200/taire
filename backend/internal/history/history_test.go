package history

import (
	"context"
	"encoding/json"
	"fmt"
	"path/filepath"
	"testing"
	"time"
)

func openTest(t *testing.T) *Store {
	t.Helper()
	s, err := Open(filepath.Join(t.TempDir(), "h.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.Close() })
	return s
}

func search(t *testing.T, s *Store, q Query) []Row {
	t.Helper()
	rows, err := s.Search(context.Background(), q)
	if err != nil {
		t.Fatal(err)
	}
	return rows
}

func TestRecorderChunksCleanOutput(t *testing.T) {
	s := openTest(t)
	r := NewRecorder(s)
	defer r.Close()

	var gotTitle string
	r.OnMeta = func(_ uint32, m PaneMeta) { gotTitle = m.Title }

	paneID, err := r.Register(7, 1, "/tmp")
	if err != nil {
		t.Fatal(err)
	}
	r.Output(7, []byte("\x1b]0;mi título\x07\x1b[32m$ ls\x1b[0m\r\nfoo.go\nfoo.go\n─────\nbar.txt\n"))
	r.Log(7, KindUserText, "ls -la")
	r.Output(7, []byte("después\n"))
	r.Exited(7)
	s.Flush()

	rows := search(t, s, Query{})
	if len(rows) != 3 {
		t.Fatalf("rows=%d: %+v", len(rows), rows)
	}
	// newest first
	if rows[2].Kind != KindTerminalOut || rows[2].Content != "$ ls\nfoo.go\nbar.txt" {
		t.Fatalf("first chunk: %+v", rows[2])
	}
	if rows[1].Kind != KindUserText || rows[1].Content != "ls -la" {
		t.Fatalf("user event: %+v", rows[1])
	}
	if rows[0].Content != "después" || rows[0].PaneID != paneID || rows[0].PtyID != 7 {
		t.Fatalf("last: %+v", rows[0])
	}
	if gotTitle != "mi título" || rows[0].PaneTitle != "mi título" {
		t.Fatalf("title: cb=%q row=%q", gotTitle, rows[0].PaneTitle)
	}
}

func TestSearchFiltersAndFTS(t *testing.T) {
	s := openTest(t)
	p1, _ := s.NewPane(1, 1, "")
	p2, _ := s.NewPane(2, 2, "")
	base := time.Now().Add(-time.Hour)
	add := func(ws, pane int64, kind, content string, at time.Time) {
		if !s.Enqueue(Event{WorkspaceID: ws, PaneID: pane, Kind: kind, Content: content, At: at}) {
			t.Fatal("enqueue failed")
		}
	}
	add(1, p1, KindTerminalOut, "compilación exitosa del módulo", base)
	add(1, p1, KindUserText, "go build ./...", base.Add(time.Minute))
	add(2, p2, KindUserVoice, "ejecuta las pruebas", base.Add(2*time.Minute))
	add(2, p2, KindTerminalOut, "PASS ok pruebas", base.Add(3*time.Minute))
	s.Flush()

	if n := len(search(t, s, Query{Text: "compilacion"})); n != 1 { // diacritics-insensitive
		t.Fatalf("fts accents: %d", n)
	}
	if n := len(search(t, s, Query{Text: "prueb"})); n != 2 { // prefix
		t.Fatalf("fts prefix: %d", n)
	}
	if n := len(search(t, s, Query{WorkspaceID: 2})); n != 2 {
		t.Fatalf("workspace filter: %d", n)
	}
	if n := len(search(t, s, Query{Kinds: []string{KindUserText, KindUserVoice}})); n != 2 {
		t.Fatalf("kind filter: %d", n)
	}
	if n := len(search(t, s, Query{SinceMs: base.Add(90 * time.Second).UnixMilli()})); n != 2 {
		t.Fatalf("since filter: %d", n)
	}
	page1 := search(t, s, Query{Limit: 2})
	page2 := search(t, s, Query{Limit: 2, BeforeID: page1[1].ID})
	if len(page2) != 2 || page2[0].ID >= page1[1].ID {
		t.Fatalf("pagination: %+v %+v", page1, page2)
	}
	if n := len(search(t, s, Query{Text: `"; DROP TABLE events; --`})); n != 0 {
		t.Fatalf("hostile query matched %d", n)
	}
}

func TestWorkspacesRoundTrip(t *testing.T) {
	s := openTest(t)
	layout := json.RawMessage(`{"type":"pane","paneId":3,"cwd":"/home"}`)
	err := s.SaveWorkspaces([]WorkspaceRecord{{ID: 5, Name: "A", Layout: layout}, {ID: 9, Name: "B", Layout: layout}}, 1)
	if err != nil {
		t.Fatal(err)
	}
	if err := s.SaveWorkspaces([]WorkspaceRecord{{ID: 9, Name: "B2", Layout: layout}}, 0); err != nil {
		t.Fatal(err)
	}
	ws, active, err := s.LoadWorkspaces()
	if err != nil {
		t.Fatal(err)
	}
	if len(ws) != 1 || ws[0].ID != 9 || ws[0].Name != "B2" || active != 0 {
		t.Fatalf("got %+v active=%d", ws, active)
	}
	if string(ws[0].Layout) != string(layout) {
		t.Fatalf("layout %s", ws[0].Layout)
	}
}

func TestEnqueueNeverBlocks(t *testing.T) {
	s := openTest(t)
	p, _ := s.NewPane(1, 1, "")
	start := time.Now()
	for i := 0; i < 50000; i++ {
		s.Enqueue(Event{WorkspaceID: 1, PaneID: p, Kind: KindTerminalOut, Content: fmt.Sprint("line ", i)})
	}
	if d := time.Since(start); d > time.Second {
		t.Fatalf("enqueue took %v", d)
	}
	s.Flush()
	var n int
	s.db.QueryRow(`SELECT count(*) FROM events`).Scan(&n)
	if int64(n)+s.Dropped() != 50000 {
		t.Fatalf("stored %d + dropped %d != 50000", n, s.Dropped())
	}
	if n == 0 {
		t.Fatal("nothing stored")
	}
}

func TestPrefs(t *testing.T) {
	s := openTest(t)
	if err := s.SetPref("stt.autoSend", "true"); err != nil {
		t.Fatal(err)
	}
	s.SetPref("stt.autoSend", "false")
	s.SetPref("stt.lang", "en")
	s.SaveWorkspaces(nil, 0) // writes a non-pref key that must not leak
	p, err := s.Prefs()
	if err != nil || len(p) != 2 || p["stt.autoSend"] != "false" || p["stt.lang"] != "en" {
		t.Fatalf("%v %v", p, err)
	}
	if s.SetPref("", "x") == nil {
		t.Fatal("empty key accepted")
	}
}

func TestLibraryRoundTrip(t *testing.T) {
	s := openTest(t)
	layout := json.RawMessage(`{"type":"pane","paneId":3,"cwd":"/tmp","name":"api"}`)
	ws := []WorkspaceRecord{{ID: 1, Name: "Dev", Layout: layout}}

	if _, err := s.SaveLayout(LibraryEntry{Kind: "bogus", Name: "x", Workspaces: ws}); err == nil {
		t.Fatal("accepted a bad kind")
	}
	if _, err := s.SaveLayout(LibraryEntry{Kind: LibraryWorkspace, Name: "  ", Workspaces: ws}); err == nil {
		t.Fatal("accepted a blank name")
	}
	id1, err := s.SaveLayout(LibraryEntry{Kind: LibraryWorkspace, Name: " Dev ", Workspaces: ws})
	if err != nil {
		t.Fatal(err)
	}
	two := []WorkspaceRecord{{ID: 1, Name: "A", Layout: layout}, {ID: 2, Name: "B", Layout: layout}}
	if _, err := s.SaveLayout(LibraryEntry{Kind: LibrarySpace, Name: "Dev", Workspaces: two, ActiveIndex: 1}); err != nil {
		t.Fatal(err)
	}
	// Same kind + name overwrites in place.
	id1b, err := s.SaveLayout(LibraryEntry{Kind: LibraryWorkspace, Name: "Dev", Workspaces: two[1:]})
	if err != nil || id1b != id1 {
		t.Fatalf("overwrite: id %d vs %d, err %v", id1b, id1, err)
	}

	got, err := s.ListLayouts(LibraryWorkspace)
	if err != nil || len(got) != 1 || got[0].Name != "Dev" || got[0].Workspaces[0].Name != "B" {
		t.Fatalf("workspaces: %+v %v", got, err)
	}
	spaces, _ := s.ListLayouts(LibrarySpace)
	if len(spaces) != 1 || len(spaces[0].Workspaces) != 2 || spaces[0].ActiveIndex != 1 {
		t.Fatalf("spaces: %+v", spaces)
	}
	if string(spaces[0].Workspaces[0].Layout) != string(layout) {
		t.Fatalf("layout %s", spaces[0].Workspaces[0].Layout)
	}
	if all, _ := s.ListLayouts(""); len(all) != 2 {
		t.Fatalf("all: %d", len(all))
	}
	if err := s.DeleteLayout(id1); err != nil {
		t.Fatal(err)
	}
	if got, _ := s.ListLayouts(LibraryWorkspace); len(got) != 0 {
		t.Fatalf("not deleted: %+v", got)
	}
}

func TestSecondWindowLeavesSessionAlone(t *testing.T) {
	path := filepath.Join(t.TempDir(), "h.db")
	open := func(f func(string) (*Store, error)) *Store {
		t.Helper()
		s, err := f(path)
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	names := func(s *Store) string {
		t.Helper()
		ws, _, err := s.LoadWorkspaces()
		if err != nil {
			t.Fatal(err)
		}
		out := ""
		for _, w := range ws {
			out += w.Name
		}
		return out
	}
	layout := json.RawMessage(`{"type":"pane","paneId":1}`)
	first := open(Open)
	if first.Secondary() {
		t.Fatal("the first window must own the session")
	}
	if err := first.SaveWorkspaces([]WorkspaceRecord{{ID: 1, Name: "A", Layout: layout}}, 0); err != nil {
		t.Fatal(err)
	}
	quiet, _ := first.NewPane(1, 1, "") // no output yet

	// Opened again while the first runs, or explicitly as a new window.
	for i, f := range []func(string) (*Store, error){Open, OpenSecondary} {
		s := open(f)
		if !s.Secondary() || names(s) != "" {
			t.Fatalf("window %d must start blank", i)
		}
		s.Prune(24 * time.Hour)
		id := int64(1000 + i)
		if err := s.SaveWorkspaces([]WorkspaceRecord{{ID: id, Name: "B", Layout: layout}}, 0); err != nil {
			t.Fatal(err)
		}
		p, _ := s.NewPane(id, 1, "")
		s.Enqueue(Event{WorkspaceID: id, PaneID: p, Kind: KindUserText, Content: "hola"})
		s.Flush()
		if r := search(t, s, Query{WorkspaceID: id}); len(r) != 1 || r[0].WorkspaceName != "B" {
			t.Fatalf("history of window %d: %+v", i, r)
		}
		s.Close()
	}
	first.Enqueue(Event{WorkspaceID: 1, PaneID: quiet, Kind: KindUserText, Content: "sigo"})
	first.Flush()
	if len(search(t, first, Query{WorkspaceID: 1})) != 1 {
		t.Fatal("the other window pruned a live pane")
	}
	first.Close()

	again := open(Open)
	defer again.Close()
	if again.Secondary() || names(again) != "A" {
		t.Fatalf("session after both closed: %q", names(again))
	}
}
