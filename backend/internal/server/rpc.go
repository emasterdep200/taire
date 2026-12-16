package server

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/emasterdep200/taire/backend/internal/history"
	"github.com/emasterdep200/taire/backend/internal/pty"
)

var errNoHistory = errors.New("history is disabled")

type request struct {
	ID     int64  `json:"id"`
	Op     string `json:"op"`
	PaneID uint32 `json:"paneId"`
	// FromPane, on spawn without Cwd, opens the new shell in that pane's folder.
	FromPane uint32 `json:"fromPane"`
	Cols     int    `json:"cols"`
	Rows     int    `json:"rows"`
	Cwd      string `json:"cwd"`
	Text     string `json:"text"`

	WorkspaceID int64                     `json:"workspaceId"`
	Kind        string                    `json:"kind"`
	Query       *history.Query            `json:"query"`
	Workspaces  []history.WorkspaceRecord `json:"workspaces"`
	ActiveIndex int                       `json:"activeIndex"`
	Language    string                    `json:"language"`
	Key         string                    `json:"key"`
	Value       string                    `json:"value"`
	Voice       string                    `json:"voice"`
	Rate        float64                   `json:"rate"`
	Volume      *float64                  `json:"volume"`
	Name        string                    `json:"name"`
	EntryID     int64                     `json:"entryId"`
}

func (s *Server) handle(req request) map[string]any {
	resp := map[string]any{"id": req.ID}
	var err error
	switch req.Op {
	case "ping":
	case "spawn":
		if req.Cwd == "" && req.FromPane != 0 {
			req.Cwd = s.paneCwd(req.FromPane)
		}
		var id uint32
		id, err = s.ptys.Spawn(pty.Options{Cols: req.Cols, Rows: req.Rows, Cwd: req.Cwd})
		if err == nil && s.rec != nil {
			if _, herr := s.rec.Register(id, req.WorkspaceID, req.Cwd); herr != nil {
				resp["warning"] = "history: " + herr.Error()
			}
		}
		resp["paneId"] = id
	case "resize":
		err = s.ptys.Resize(req.PaneID, req.Cols, req.Rows)
	case "input":
		err = s.ptys.Write(req.PaneID, []byte(req.Text))
	case "close":
		err = s.ptys.Close(req.PaneID)
	case "list":
		resp["panes"] = s.ptys.IDs()
	case "running":
		resp["running"], err = s.ptys.Running()

	case "log":
		// Records what the user sent (composer text, dictation) without touching the PTY.
		if s.rec == nil {
			err = errNoHistory
		} else if !s.rec.Log(req.PaneID, req.Kind, req.Text) {
			err = errors.New("log: unknown pane, invalid kind or queue full")
		}
	case "pane.meta":
		if s.rec == nil {
			err = errNoHistory
		} else if m, ok := s.rec.Meta(req.PaneID); ok {
			resp["meta"] = m
		} else {
			err = pty.ErrNotFound
		}
	case "history.search":
		if s.store == nil {
			err = errNoHistory
			break
		}
		q := history.Query{}
		if req.Query != nil {
			q = *req.Query
		}
		s.rec.FlushAll() // include output from the last second
		s.store.Flush()
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		var rows []history.Row
		rows, err = s.store.Search(ctx, q)
		cancel()
		resp["rows"] = rows
	case "workspaces.save":
		if s.store == nil {
			err = errNoHistory
			break
		}
		for i := range req.Workspaces {
			req.Workspaces[i].Layout = s.annotateLayout(req.Workspaces[i].Layout)
		}
		err = s.store.SaveWorkspaces(req.Workspaces, req.ActiveIndex)
	case "library.save":
		if s.store == nil {
			err = errNoHistory
			break
		}
		for i := range req.Workspaces {
			req.Workspaces[i].Layout = s.annotateLayout(req.Workspaces[i].Layout)
		}
		resp["entryId"], err = s.store.SaveLayout(history.LibraryEntry{
			Kind: req.Kind, Name: req.Name, Workspaces: req.Workspaces, ActiveIndex: req.ActiveIndex,
		})
	case "library.list":
		if s.store == nil {
			resp["entries"] = []history.LibraryEntry{}
			break
		}
		resp["entries"], err = s.store.ListLayouts(req.Kind)
	case "library.delete":
		if s.store == nil {
			err = errNoHistory
			break
		}
		err = s.store.DeleteLayout(req.EntryID)
	case "prefs.get":
		if s.store == nil {
			resp["prefs"] = map[string]string{}
			break
		}
		resp["prefs"], err = s.store.Prefs()
	case "prefs.set":
		if s.store == nil {
			err = errNoHistory
			break
		}
		err = s.store.SetPref(req.Key, req.Value)
	case "tts.status":
		resp["tts"] = s.ttsStatus()
	case "tts.config", "tts.enqueue", "tts.speak", "tts.stop", "tts.skip", "tts.pause", "tts.resume":
		err = s.handleTTS(req, resp)
	case "stt.status":
		resp["stt"] = s.sttStatus()
	case "stt.start":
		err = s.sttStart()
	case "stt.stop":
		var res map[string]any
		res, err = s.sttStop(req.Language)
		for k, v := range res {
			resp[k] = v
		}
	case "stt.cancel":
		s.sttCancel()
	case "workspaces.load":
		if s.store == nil {
			err = errNoHistory
			break
		}
		var ws []history.WorkspaceRecord
		var active int
		ws, active, err = s.store.LoadWorkspaces()
		resp["workspaces"] = ws
		resp["activeIndex"] = active
		if s.store.Secondary() {
			// Workspace ids key the shared history: keep clear of other windows'.
			resp["idBase"] = time.Now().UnixMilli()
		}
	default:
		err = errors.New("unknown op: " + req.Op)
	}
	if err != nil {
		resp["error"] = err.Error()
	} else {
		resp["ok"] = true
	}
	return resp
}

// paneCwd is the folder pane id's shell is in: read from the process when the
// platform allows it (bash and others only report OSC 7 inside VTE terminals),
// otherwise the last OSC 7 report.
func (s *Server) paneCwd(id uint32) string {
	if cwd := s.ptys.Cwd(id); cwd != "" {
		return cwd
	}
	if s.rec != nil {
		if meta, ok := s.rec.Meta(id); ok {
			return meta.Cwd
		}
	}
	return ""
}

// annotateLayout adds each pane leaf's current cwd and title so a later session
// can reopen shells where they were. Unknown shapes are stored untouched.
func (s *Server) annotateLayout(raw json.RawMessage) json.RawMessage {
	var node any
	if err := json.Unmarshal(raw, &node); err != nil {
		return raw
	}
	var walk func(n any)
	walk = func(n any) {
		m, ok := n.(map[string]any)
		if !ok {
			return
		}
		switch m["type"] {
		case "pane":
			if id, ok := m["paneId"].(float64); ok {
				if cwd := s.paneCwd(uint32(id)); cwd != "" {
					m["cwd"] = cwd
				}
				if meta, ok := s.rec.Meta(uint32(id)); ok {
					if meta.Title != "" {
						m["title"] = meta.Title
					}
				}
			}
		case "split":
			walk(m["a"])
			walk(m["b"])
		}
	}
	walk(node)
	out, err := json.Marshal(node)
	if err != nil {
		return raw
	}
	return out
}
