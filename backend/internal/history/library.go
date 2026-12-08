package history

import (
	"encoding/json"
	"errors"
	"strings"
)

// Kinds of saved layouts in the library.
const (
	LibraryWorkspace = "workspace" // one workspace: panes, splits, sizes, cwds, names
	LibrarySpace     = "space"     // a "global space": every open workspace + the active one
)

// ErrBadLibraryEntry is returned for an unknown kind or an empty name.
var ErrBadLibraryEntry = errors.New("library: kind must be workspace or space, and name non-empty")

// LibraryEntry is a named, user-saved layout. Workspaces carry the same
// annotated layouts as the live session (see WorkspaceRecord); IDs are ignored
// when reopening, since every open creates fresh workspaces.
type LibraryEntry struct {
	ID          int64             `json:"id"`
	Kind        string            `json:"kind"`
	Name        string            `json:"name"`
	Workspaces  []WorkspaceRecord `json:"workspaces"`
	ActiveIndex int               `json:"activeIndex"`
	CreatedAt   int64             `json:"createdAt"`
	UpdatedAt   int64             `json:"updatedAt"`
}

type libraryData struct {
	Workspaces  []WorkspaceRecord `json:"workspaces"`
	ActiveIndex int               `json:"activeIndex"`
}

// SaveLayout stores e under (kind, name), replacing an entry with the same
// name. It returns the entry's id.
func (s *Store) SaveLayout(e LibraryEntry) (int64, error) {
	e.Name = strings.TrimSpace(e.Name)
	if (e.Kind != LibraryWorkspace && e.Kind != LibrarySpace) || e.Name == "" {
		return 0, ErrBadLibraryEntry
	}
	if e.Workspaces == nil {
		e.Workspaces = []WorkspaceRecord{}
	}
	data, err := json.Marshal(libraryData{Workspaces: e.Workspaces, ActiveIndex: e.ActiveIndex})
	if err != nil {
		return 0, err
	}
	now := nowMs()
	var id int64
	err = s.db.QueryRow(`INSERT INTO saved_layouts(kind, name, data_json, created_at, updated_at)
		VALUES (?,?,?,?,?)
		ON CONFLICT(kind, name) DO UPDATE SET data_json=excluded.data_json, updated_at=excluded.updated_at
		RETURNING id`, e.Kind, e.Name, string(data), now, now).Scan(&id)
	return id, err
}

// ListLayouts returns the saved entries of kind ("" for all), most recent first.
func (s *Store) ListLayouts(kind string) ([]LibraryEntry, error) {
	rows, err := s.db.Query(`SELECT id, kind, name, data_json, created_at, updated_at
		FROM saved_layouts WHERE ? = '' OR kind = ? ORDER BY updated_at DESC, id DESC`, kind, kind)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []LibraryEntry{}
	for rows.Next() {
		var e LibraryEntry
		var data string
		if err := rows.Scan(&e.ID, &e.Kind, &e.Name, &data, &e.CreatedAt, &e.UpdatedAt); err != nil {
			return nil, err
		}
		var d libraryData
		if err := json.Unmarshal([]byte(data), &d); err != nil {
			continue // a corrupt entry must not hide the rest
		}
		e.Workspaces, e.ActiveIndex = d.Workspaces, d.ActiveIndex
		out = append(out, e)
	}
	return out, rows.Err()
}

// DeleteLayout removes a saved entry; a missing id is not an error.
func (s *Store) DeleteLayout(id int64) error {
	_, err := s.db.Exec(`DELETE FROM saved_layouts WHERE id = ?`, id)
	return err
}
