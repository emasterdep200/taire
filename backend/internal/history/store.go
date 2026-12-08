// Package history persists workspaces, panes and terminal events in SQLite.
//
// Writes go through a single background writer that batches them into
// transactions, so terminal I/O never waits on the disk.
package history

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/emasterdep200/taire/backend/internal/config"
	_ "modernc.org/sqlite"
)

// Event kinds.
const (
	KindUserText    = "user_text"
	KindUserVoice   = "user_voice"
	KindTerminalOut = "terminal_out"
	KindTTSSpoken   = "tts_spoken"
)

var validKinds = map[string]bool{KindUserText: true, KindUserVoice: true, KindTerminalOut: true, KindTTSSpoken: true}

const (
	batchMax      = 200
	flushInterval = 300 * time.Millisecond
	queueSize     = 4096
)

const schema = `
CREATE TABLE IF NOT EXISTS workspaces (
  id          INTEGER PRIMARY KEY,
  name        TEXT    NOT NULL,
  layout_json TEXT    NOT NULL,
  position    INTEGER NOT NULL DEFAULT 0,
  created_at  INTEGER NOT NULL,
  updated_at  INTEGER NOT NULL,
  deleted_at  INTEGER
);
CREATE TABLE IF NOT EXISTS saved_layouts (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,
  kind       TEXT    NOT NULL,
  name       TEXT    NOT NULL,
  data_json  TEXT    NOT NULL,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  UNIQUE(kind, name)
);
CREATE TABLE IF NOT EXISTS app_state (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS panes (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  workspace_id INTEGER NOT NULL,
  pty_id       INTEGER NOT NULL,
  title        TEXT    NOT NULL DEFAULT '',
  cwd          TEXT    NOT NULL DEFAULT '',
  tts_enabled  INTEGER NOT NULL DEFAULT 0,
  voice_id     TEXT    NOT NULL DEFAULT '',
  speech_rate  REAL    NOT NULL DEFAULT 1.0,
  created_at   INTEGER NOT NULL,
  closed_at    INTEGER
);
CREATE TABLE IF NOT EXISTS events (
  id           INTEGER PRIMARY KEY AUTOINCREMENT,
  workspace_id INTEGER NOT NULL,
  pane_id      INTEGER NOT NULL REFERENCES panes(id) ON DELETE CASCADE,
  kind         TEXT    NOT NULL,
  content      TEXT    NOT NULL,
  created_at   INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS events_ws_time ON events(workspace_id, created_at);
CREATE INDEX IF NOT EXISTS events_pane    ON events(pane_id, id);
CREATE VIRTUAL TABLE IF NOT EXISTS events_fts USING fts5(
  content, content='events', content_rowid='id', tokenize='unicode61 remove_diacritics 2'
);
CREATE TRIGGER IF NOT EXISTS events_ai AFTER INSERT ON events BEGIN
  INSERT INTO events_fts(rowid, content) VALUES (new.id, new.content);
END;
CREATE TRIGGER IF NOT EXISTS events_ad AFTER DELETE ON events BEGIN
  INSERT INTO events_fts(events_fts, rowid, content) VALUES ('delete', old.id, old.content);
END;
`

// Event is one history record.
type Event struct {
	WorkspaceID int64
	PaneID      int64 // panes.id (stable across the session), not the PTY id
	Kind        string
	Content     string
	At          time.Time
}

// job is one unit of work for the writer goroutine.
type job struct {
	ev    *Event
	exec  func(tx *sql.Tx) error
	flush chan struct{}
}

// Store is the SQLite-backed history.
type Store struct {
	db      *sql.DB
	jobs    chan job
	done    chan struct{}
	dropped atomic.Int64

	// sendMu makes "check closed + send on jobs" atomic with respect to Close,
	// which closes the channel. Senders take it shared.
	sendMu sync.RWMutex
	closed bool
}

// DefaultPath returns the per-user database location.
func DefaultPath() (string, error) {
	return filepath.Join(config.DataDir(), "history.db"), nil
}

// Open opens (creating if needed) the database at path.
func Open(path string) (*Store, error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return nil, err
	}
	dsn := "file:" + filepath.ToSlash(path) +
		"?_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)" +
		"&_pragma=busy_timeout(5000)&_pragma=foreign_keys(1)"
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(4)
	if _, err := db.Exec(schema); err != nil {
		db.Close()
		return nil, fmt.Errorf("history: schema: %w", err)
	}
	// Panes left open by a crash are closed now.
	db.Exec(`UPDATE panes SET closed_at = ? WHERE closed_at IS NULL`, nowMs())

	s := &Store{db: db, jobs: make(chan job, queueSize), done: make(chan struct{})}
	go s.writer()
	return s, nil
}

// Close drains pending writes and closes the database.
func (s *Store) Close() error {
	s.sendMu.Lock()
	if s.closed {
		s.sendMu.Unlock()
		return nil
	}
	s.closed = true
	close(s.jobs)
	s.sendMu.Unlock()
	<-s.done
	return s.db.Close()
}

// Dropped reports events discarded because the queue was full.
func (s *Store) Dropped() int64 { return s.dropped.Load() }

// Enqueue queues an event without blocking. It returns false if the queue is full.
func (s *Store) Enqueue(e Event) bool {
	if !validKinds[e.Kind] || e.Content == "" {
		return false
	}
	s.sendMu.RLock()
	defer s.sendMu.RUnlock()
	if s.closed {
		return false
	}
	if e.At.IsZero() {
		e.At = time.Now()
	}
	select {
	case s.jobs <- job{ev: &e}:
		return true
	default:
		s.dropped.Add(1)
		return false
	}
}

// enqueueExec queues an arbitrary write; it blocks briefly if the queue is full
// (these are rare metadata updates, not output).
func (s *Store) enqueueExec(f func(tx *sql.Tx) error) {
	s.sendMu.RLock()
	defer s.sendMu.RUnlock()
	if s.closed {
		return
	}
	select {
	case s.jobs <- job{exec: f}:
	case <-time.After(2 * time.Second):
		s.dropped.Add(1)
	}
}

// Flush blocks until every write queued before the call is committed.
func (s *Store) Flush() {
	ch := make(chan struct{})
	s.sendMu.RLock()
	if s.closed {
		s.sendMu.RUnlock()
		return
	}
	s.jobs <- job{flush: ch}
	s.sendMu.RUnlock()
	<-ch
}

func (s *Store) writer() {
	defer close(s.done)
	ticker := time.NewTicker(flushInterval)
	defer ticker.Stop()
	var batch []job
	commit := func() {
		if len(batch) == 0 {
			return
		}
		if err := s.commit(batch); err != nil {
			fmt.Fprintf(os.Stderr, "history: commit %d jobs: %v\n", len(batch), err)
		}
		batch = batch[:0]
	}
	for {
		select {
		case j, ok := <-s.jobs:
			if !ok {
				commit()
				return
			}
			if j.flush != nil {
				commit()
				close(j.flush)
				continue
			}
			batch = append(batch, j)
			if len(batch) >= batchMax {
				commit()
			}
		case <-ticker.C:
			commit()
		}
	}
}

func (s *Store) commit(batch []job) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	ins, err := tx.Prepare(`INSERT INTO events(workspace_id, pane_id, kind, content, created_at) VALUES (?,?,?,?,?)`)
	if err != nil {
		return err
	}
	defer ins.Close()
	for _, j := range batch {
		var err error
		if j.ev != nil {
			e := j.ev
			_, err = ins.Exec(e.WorkspaceID, e.PaneID, e.Kind, e.Content, e.At.UnixMilli())
		} else if j.exec != nil {
			err = j.exec(tx)
		}
		if err != nil {
			fmt.Fprintf(os.Stderr, "history: write: %v\n", err)
		}
	}
	return tx.Commit()
}

// NewPane registers a pane and returns its stable id.
func (s *Store) NewPane(workspaceID int64, ptyID uint32, cwd string) (int64, error) {
	res, err := s.db.Exec(`INSERT INTO panes(workspace_id, pty_id, cwd, created_at) VALUES (?,?,?,?)`,
		workspaceID, ptyID, cwd, nowMs())
	if err != nil {
		return 0, err
	}
	return res.LastInsertId()
}

// UpdatePaneMeta records a pane's latest title and/or cwd (empty = unchanged).
func (s *Store) UpdatePaneMeta(id int64, title, cwd string) {
	s.enqueueExec(func(tx *sql.Tx) error {
		_, err := tx.Exec(`UPDATE panes SET
			title = CASE WHEN ?1 <> '' THEN ?1 ELSE title END,
			cwd   = CASE WHEN ?2 <> '' THEN ?2 ELSE cwd END
			WHERE id = ?3`, title, cwd, id)
		return err
	})
}

// ClosePane marks a pane as closed.
func (s *Store) ClosePane(id int64) {
	s.enqueueExec(func(tx *sql.Tx) error {
		_, err := tx.Exec(`UPDATE panes SET closed_at = ? WHERE id = ?`, nowMs(), id)
		return err
	})
}

// WorkspaceRecord is a persisted workspace. Layout is the client's split tree as JSON.
type WorkspaceRecord struct {
	ID     int64           `json:"id"`
	Name   string          `json:"name"`
	Layout json.RawMessage `json:"layout"`
}

// SaveWorkspaces replaces the set of open workspaces (missing ones are soft-deleted
// so their history keeps its name).
func (s *Store) SaveWorkspaces(ws []WorkspaceRecord, activeIndex int) error {
	tx, err := s.db.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	now := nowMs()
	if _, err := tx.Exec(`UPDATE workspaces SET deleted_at = ? WHERE deleted_at IS NULL`, now); err != nil {
		return err
	}
	for i, w := range ws {
		if len(w.Layout) == 0 {
			w.Layout = json.RawMessage("null")
		}
		_, err := tx.Exec(`INSERT INTO workspaces(id, name, layout_json, position, created_at, updated_at)
			VALUES (?,?,?,?,?,?)
			ON CONFLICT(id) DO UPDATE SET name=excluded.name, layout_json=excluded.layout_json,
			  position=excluded.position, updated_at=excluded.updated_at, deleted_at=NULL`,
			w.ID, w.Name, string(w.Layout), i, now, now)
		if err != nil {
			return err
		}
	}
	if _, err := tx.Exec(`INSERT INTO app_state(key, value) VALUES ('active_workspace', ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value`, fmt.Sprint(activeIndex)); err != nil {
		return err
	}
	return tx.Commit()
}

// LoadWorkspaces returns the open workspaces in order and the active index.
func (s *Store) LoadWorkspaces() ([]WorkspaceRecord, int, error) {
	rows, err := s.db.Query(`SELECT id, name, layout_json FROM workspaces
		WHERE deleted_at IS NULL ORDER BY position, id`)
	if err != nil {
		return nil, 0, err
	}
	defer rows.Close()
	out := []WorkspaceRecord{}
	for rows.Next() {
		var w WorkspaceRecord
		var layout string
		if err := rows.Scan(&w.ID, &w.Name, &layout); err != nil {
			return nil, 0, err
		}
		w.Layout = json.RawMessage(layout)
		out = append(out, w)
	}
	if err := rows.Err(); err != nil {
		return nil, 0, err
	}
	active := 0
	var v string
	if err := s.db.QueryRow(`SELECT value FROM app_state WHERE key='active_workspace'`).Scan(&v); err == nil {
		fmt.Sscan(v, &active)
	} else if !errors.Is(err, sql.ErrNoRows) {
		return nil, 0, err
	}
	if active < 0 || active >= len(out) {
		active = 0
	}
	return out, active, nil
}

// Prefs returns UI preferences (keys prefixed "pref."), without the prefix.
func (s *Store) Prefs() (map[string]string, error) {
	rows, err := s.db.Query(`SELECT key, value FROM app_state WHERE key LIKE 'pref.%'`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := map[string]string{}
	for rows.Next() {
		var k, v string
		if err := rows.Scan(&k, &v); err != nil {
			return nil, err
		}
		out[strings.TrimPrefix(k, "pref.")] = v
	}
	return out, rows.Err()
}

// SetPref stores one UI preference.
func (s *Store) SetPref(key, value string) error {
	if key == "" || len(key) > 64 || len(value) > 4096 {
		return errors.New("history: invalid preference")
	}
	_, err := s.db.Exec(`INSERT INTO app_state(key, value) VALUES (?, ?)
		ON CONFLICT(key) DO UPDATE SET value = excluded.value`, "pref."+key, value)
	return err
}

// Query filters history. Zero values mean "any".
type Query struct {
	Text        string   `json:"text"`
	WorkspaceID int64    `json:"workspaceId"`
	PaneID      int64    `json:"paneId"`
	Kinds       []string `json:"kinds"`
	SinceMs     int64    `json:"since"`
	UntilMs     int64    `json:"until"`
	BeforeID    int64    `json:"beforeId"` // pagination: only ids < BeforeID
	Limit       int      `json:"limit"`
}

// Row is a search result.
type Row struct {
	ID            int64  `json:"id"`
	WorkspaceID   int64  `json:"workspaceId"`
	WorkspaceName string `json:"workspaceName"`
	PaneID        int64  `json:"paneId"`
	PtyID         int64  `json:"ptyId"`
	PaneTitle     string `json:"paneTitle"`
	Kind          string `json:"kind"`
	Content       string `json:"content"`
	CreatedAt     int64  `json:"createdAt"`
}

// Search returns matching events, newest first.
func (s *Store) Search(ctx context.Context, q Query) ([]Row, error) {
	var where []string
	var args []any
	if fts := ftsQuery(q.Text); fts != "" {
		where = append(where, `e.id IN (SELECT rowid FROM events_fts WHERE events_fts MATCH ?)`)
		args = append(args, fts)
	}
	if q.WorkspaceID != 0 {
		where = append(where, `e.workspace_id = ?`)
		args = append(args, q.WorkspaceID)
	}
	if q.PaneID != 0 {
		where = append(where, `e.pane_id = ?`)
		args = append(args, q.PaneID)
	}
	if len(q.Kinds) > 0 {
		ph := make([]string, 0, len(q.Kinds))
		for _, k := range q.Kinds {
			ph = append(ph, "?")
			args = append(args, k)
		}
		where = append(where, `e.kind IN (`+strings.Join(ph, ",")+`)`)
	}
	if q.SinceMs > 0 {
		where = append(where, `e.created_at >= ?`)
		args = append(args, q.SinceMs)
	}
	if q.UntilMs > 0 {
		where = append(where, `e.created_at <= ?`)
		args = append(args, q.UntilMs)
	}
	if q.BeforeID > 0 {
		where = append(where, `e.id < ?`)
		args = append(args, q.BeforeID)
	}
	limit := q.Limit
	if limit <= 0 || limit > 500 {
		limit = 100
	}
	sqlText := `SELECT e.id, e.workspace_id, COALESCE(w.name, ''), e.pane_id, p.pty_id, p.title,
		e.kind, e.content, e.created_at
		FROM events e JOIN panes p ON p.id = e.pane_id
		LEFT JOIN workspaces w ON w.id = e.workspace_id`
	if len(where) > 0 {
		sqlText += " WHERE " + strings.Join(where, " AND ")
	}
	sqlText += " ORDER BY e.id DESC LIMIT ?"
	args = append(args, limit)

	rows, err := s.db.QueryContext(ctx, sqlText, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Row{}
	for rows.Next() {
		var r Row
		if err := rows.Scan(&r.ID, &r.WorkspaceID, &r.WorkspaceName, &r.PaneID, &r.PtyID,
			&r.PaneTitle, &r.Kind, &r.Content, &r.CreatedAt); err != nil {
			return nil, err
		}
		out = append(out, r)
	}
	return out, rows.Err()
}

// Prune deletes events older than the given age. Returns the number removed.
func (s *Store) Prune(olderThan time.Duration) (int64, error) {
	res, err := s.db.Exec(`DELETE FROM events WHERE created_at < ?`, time.Now().Add(-olderThan).UnixMilli())
	if err != nil {
		return 0, err
	}
	n, _ := res.RowsAffected()
	s.db.Exec(`DELETE FROM panes WHERE closed_at IS NOT NULL AND id NOT IN (SELECT DISTINCT pane_id FROM events)`)
	return n, nil
}

// ftsQuery turns free text into an FTS5 query: every word must match as a prefix.
func ftsQuery(text string) string {
	var parts []string
	for _, w := range strings.Fields(text) {
		parts = append(parts, `"`+strings.ReplaceAll(w, `"`, `""`)+`"*`)
	}
	return strings.Join(parts, " ")
}

func nowMs() int64 { return time.Now().UnixMilli() }
