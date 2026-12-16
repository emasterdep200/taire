package history

import (
	"context"
	"database/sql"
	"path/filepath"
)

// sessionLock marks the process whose workspaces are the saved session. It is an
// exclusive lock on a side SQLite file: portable, and the OS drops it if we die.
type sessionLock struct {
	db   *sql.DB
	conn *sql.Conn
}

// claimSession returns nil if another process holds the lock.
func claimSession(path string) *sessionLock {
	db, err := sql.Open("sqlite", "file:"+filepath.ToSlash(path)+"?_pragma=busy_timeout(0)")
	if err != nil {
		return nil
	}
	conn, err := db.Conn(context.Background())
	if err != nil {
		db.Close()
		return nil
	}
	if _, err := conn.ExecContext(context.Background(), "BEGIN EXCLUSIVE"); err != nil {
		conn.Close()
		db.Close()
		return nil
	}
	return &sessionLock{db: db, conn: conn}
}

func (l *sessionLock) release() {
	if l == nil {
		return
	}
	l.conn.ExecContext(context.Background(), "ROLLBACK")
	l.conn.Close()
	l.db.Close()
}

// Secondary reports whether this is an extra window: it shares history,
// preferences and library, but starts blank and never touches the saved session.
func (s *Store) Secondary() bool { return s.session == nil }
