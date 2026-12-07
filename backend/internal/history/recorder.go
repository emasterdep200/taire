package history

import (
	"strings"
	"sync"
	"time"

	"github.com/emasterdep200/taire/backend/internal/textclean"
)

const (
	chunkFlushBytes = 4 * 1024   // flush a pane's pending output at this size
	maxPendingBytes = 256 * 1024 // if the writer is saturated, keep at most this much
	idleFlush       = time.Second
)

// PaneMeta is the live metadata the recorder tracks for a pane.
type PaneMeta struct {
	ID          int64  `json:"id"` // stable panes.id
	WorkspaceID int64  `json:"workspaceId"`
	Title       string `json:"title"`
	Cwd         string `json:"cwd"`
}

type paneRec struct {
	mu      sync.Mutex
	meta    PaneMeta
	strip   textclean.Stripper
	pending strings.Builder
	last    string
}

// Recorder turns each PTY's raw output into clean history events. Output is
// grouped into chunks of consecutive lines (flushed by size or after 1s idle).
type Recorder struct {
	store *Store
	mu    sync.Mutex
	panes map[uint32]*paneRec
	stop  chan struct{}
	wg    sync.WaitGroup

	// OnMeta, if set, is called when a pane's title or cwd changes.
	OnMeta func(ptyID uint32, meta PaneMeta)
}

// NewRecorder starts a recorder backed by store.
func NewRecorder(store *Store) *Recorder {
	r := &Recorder{store: store, panes: map[uint32]*paneRec{}, stop: make(chan struct{})}
	r.wg.Add(1)
	go r.ticker()
	return r
}

// Register starts recording a PTY that belongs to workspaceID.
func (r *Recorder) Register(ptyID uint32, workspaceID int64, cwd string) (int64, error) {
	id, err := r.store.NewPane(workspaceID, ptyID, cwd)
	if err != nil {
		return 0, err
	}
	pr := &paneRec{meta: PaneMeta{ID: id, WorkspaceID: workspaceID, Cwd: cwd}}
	pr.strip.OnTitle = func(t string) { r.metaChanged(ptyID, pr, t, "") }
	pr.strip.OnCwd = func(c string) { r.metaChanged(ptyID, pr, "", c) }
	r.mu.Lock()
	r.panes[ptyID] = pr
	r.mu.Unlock()
	return id, nil
}

// called with pr.mu held (from inside Feed)
func (r *Recorder) metaChanged(ptyID uint32, pr *paneRec, title, cwd string) {
	changed := false
	if title != "" && title != pr.meta.Title {
		pr.meta.Title, changed = title, true
	}
	if cwd != "" && cwd != pr.meta.Cwd {
		pr.meta.Cwd, changed = cwd, true
	}
	if !changed {
		return
	}
	r.store.UpdatePaneMeta(pr.meta.ID, title, cwd)
	if r.OnMeta != nil {
		r.OnMeta(ptyID, pr.meta)
	}
}

func (r *Recorder) get(ptyID uint32) *paneRec {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.panes[ptyID]
}

// Meta returns a pane's current metadata.
func (r *Recorder) Meta(ptyID uint32) (PaneMeta, bool) {
	pr := r.get(ptyID)
	if pr == nil {
		return PaneMeta{}, false
	}
	pr.mu.Lock()
	defer pr.mu.Unlock()
	return pr.meta, true
}

// Output feeds raw PTY bytes.
func (r *Recorder) Output(ptyID uint32, data []byte) {
	pr := r.get(ptyID)
	if pr == nil {
		return
	}
	pr.mu.Lock()
	defer pr.mu.Unlock()
	for _, line := range pr.strip.Feed(data) {
		if textclean.IsNoise(line) || line == pr.last {
			continue
		}
		pr.last = line
		pr.pending.WriteString(line)
		pr.pending.WriteByte('\n')
	}
	if pr.pending.Len() >= chunkFlushBytes {
		r.flushLocked(pr)
	}
}

func (r *Recorder) flushLocked(pr *paneRec) {
	if pr.pending.Len() == 0 {
		return
	}
	content := strings.TrimRight(pr.pending.String(), "\n")
	ok := r.store.Enqueue(Event{
		WorkspaceID: pr.meta.WorkspaceID, PaneID: pr.meta.ID, Kind: KindTerminalOut, Content: content,
	})
	if ok {
		pr.pending.Reset()
		return
	}
	// Writer saturated: keep accumulating, but bounded.
	if pr.pending.Len() > maxPendingBytes {
		keep := content[len(content)-maxPendingBytes/2:]
		pr.pending.Reset()
		pr.pending.WriteString("[…]\n")
		pr.pending.WriteString(keep)
		pr.pending.WriteByte('\n')
	}
}

// Log records a user/TTS event for a pane, after any output that preceded it.
func (r *Recorder) Log(ptyID uint32, kind, content string) bool {
	pr := r.get(ptyID)
	if pr == nil {
		return false
	}
	pr.mu.Lock()
	defer pr.mu.Unlock()
	r.flushLocked(pr)
	return r.store.Enqueue(Event{
		WorkspaceID: pr.meta.WorkspaceID, PaneID: pr.meta.ID, Kind: kind, Content: content,
	})
}

// Exited flushes everything for a pane (including an unterminated last line) and closes it.
func (r *Recorder) Exited(ptyID uint32) {
	r.mu.Lock()
	pr := r.panes[ptyID]
	delete(r.panes, ptyID)
	r.mu.Unlock()
	if pr == nil {
		return
	}
	pr.mu.Lock()
	if p := pr.strip.Partial(); p != "" && !textclean.IsNoise(p) && p != pr.last {
		pr.pending.WriteString(p)
	}
	r.flushLocked(pr)
	pr.mu.Unlock()
	r.store.ClosePane(pr.meta.ID)
}

// FlushAll pushes every pane's pending output to the store.
func (r *Recorder) FlushAll() {
	r.mu.Lock()
	recs := make([]*paneRec, 0, len(r.panes))
	for _, pr := range r.panes {
		recs = append(recs, pr)
	}
	r.mu.Unlock()
	for _, pr := range recs {
		pr.mu.Lock()
		r.flushLocked(pr)
		pr.mu.Unlock()
	}
}

func (r *Recorder) ticker() {
	defer r.wg.Done()
	t := time.NewTicker(idleFlush)
	defer t.Stop()
	for {
		select {
		case <-r.stop:
			return
		case <-t.C:
			r.FlushAll()
		}
	}
}

// Close stops the recorder and flushes pending output (the store stays open).
func (r *Recorder) Close() {
	close(r.stop)
	r.wg.Wait()
	r.FlushAll()
}
