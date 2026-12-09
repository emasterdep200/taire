// Package server exposes the PTY manager over a local WebSocket.
//
// Protocol:
//   - Text frames carry JSON. Client requests: {"id":1,"op":"spawn",...};
//     replies: {"id":1,"ok":true,...} or {"id":1,"error":"..."};
//     server events: {"ev":"exited","paneId":3,"code":0}.
//   - Binary frames carry terminal bytes: 4-byte big-endian pane id + payload.
//     Server→client is PTY output, client→server is keyboard input.
package server

import (
	"context"
	"crypto/subtle"
	"encoding/binary"
	"encoding/json"
	"log"
	"net/http"
	"sync"
	"time"

	"github.com/coder/websocket"
	"github.com/emasterdep200/taire/backend/internal/config"
	"github.com/emasterdep200/taire/backend/internal/history"
	"github.com/emasterdep200/taire/backend/internal/pty"
	"github.com/emasterdep200/taire/backend/internal/tts"
)

// Version is reported in the hello event.
const Version = "0.1.0"

const headerLen = 4

// Server bridges one active WebSocket client to the PTY manager.
type Server struct {
	token  string
	ptys   *pty.Manager
	store  *history.Store    // nil when history is disabled
	rec    *history.Recorder // nil when history is disabled
	voice  *voice            // nil when STT is disabled
	speech *speech           // nil when TTS is disabled

	mu   sync.Mutex
	conn *client
}

// Options holds the optional subsystems; nil fields disable them.
type Options struct {
	Store     *history.Store
	Capture   AudioCapture
	STT       Transcriber
	MaxRecord time.Duration // default 2 minutes

	TTS       VoiceEngine
	Output    tts.Output
	TTSConfig config.TTS
}

// New creates a server; it wires itself as the manager's output/exit sink.
func New(token string, newManager func(pty.OutputFunc, pty.ExitFunc) *pty.Manager, opts Options) *Server {
	store := opts.Store
	s := &Server{token: token, store: store}
	if opts.Capture != nil && opts.STT != nil {
		maxRec := opts.MaxRecord
		if maxRec <= 0 {
			maxRec = 2 * time.Minute
		}
		s.voice = &voice{cap: opts.Capture, eng: opts.STT, max: maxRec, state: sttIdle}
	}
	if opts.TTS != nil && opts.Output != nil {
		c := opts.TTSConfig
		if c.Rate <= 0 {
			c.Rate = 1
		}
		if c.Volume <= 0 {
			c.Volume = 1
		}
		s.initTTS(opts.TTS, opts.Output, c.Voice, c.Rate, c.Volume, c.MaxQueue)
	}
	if store != nil {
		s.rec = history.NewRecorder(store)
		s.rec.OnMeta = s.onMeta
	}
	s.ptys = newManager(s.onOutput, s.onExit)
	return s
}

// Shutdown kills every pane and flushes history (the store is closed by the caller).
func (s *Server) Shutdown() {
	s.closeTTS()
	s.closeVoice()
	s.ptys.CloseAll()
	if s.rec != nil {
		s.rec.Close()
	}
}

// Manager returns the underlying PTY manager.
func (s *Server) Manager() *pty.Manager { return s.ptys }

// Handler returns the HTTP handler serving /ws.
func (s *Server) Handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/ws", s.serveWS)
	return mux
}

type outMsg struct {
	typ  websocket.MessageType
	data []byte
	pool bool
}

type client struct {
	ws     *websocket.Conn
	out    chan outMsg
	ctx    context.Context
	cancel context.CancelFunc
}

var framePool = sync.Pool{New: func() any { b := make([]byte, 0, 32*1024+headerLen); return &b }}

func (s *Server) current() *client {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.conn
}

func (s *Server) serveWS(w http.ResponseWriter, r *http.Request) {
	tok := r.URL.Query().Get("token")
	if subtle.ConstantTimeCompare([]byte(tok), []byte(s.token)) != 1 {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	ws, err := websocket.Accept(w, r, nil)
	if err != nil {
		return
	}
	ws.SetReadLimit(4 << 20)

	ctx, cancel := context.WithCancel(context.Background())
	c := &client{ws: ws, out: make(chan outMsg, 256), ctx: ctx, cancel: cancel}

	// Only one UI at a time: a new connection replaces the previous one.
	s.mu.Lock()
	old := s.conn
	s.conn = c
	s.mu.Unlock()
	if old != nil {
		old.cancel()
		old.ws.Close(websocket.StatusGoingAway, "replaced")
	}

	go s.writeLoop(c)
	s.sendJSON(c, map[string]any{"ev": "hello", "version": Version, "panes": s.ptys.IDs()})
	s.readLoop(c)

	cancel()
	s.mu.Lock()
	if s.conn == c {
		s.conn = nil
	}
	s.mu.Unlock()
	ws.CloseNow()
}

func (s *Server) writeLoop(c *client) {
	for {
		select {
		case <-c.ctx.Done():
			return
		case m := <-c.out:
			wctx, cancel := context.WithTimeout(c.ctx, 10*time.Second)
			err := c.ws.Write(wctx, m.typ, m.data)
			cancel()
			if m.pool {
				b := m.data[:0]
				framePool.Put(&b)
			}
			if err != nil {
				c.cancel()
				return
			}
		}
	}
}

func (s *Server) readLoop(c *client) {
	for {
		typ, data, err := c.ws.Read(c.ctx)
		if err != nil {
			return
		}
		switch typ {
		case websocket.MessageBinary:
			if len(data) < headerLen {
				continue
			}
			id := binary.BigEndian.Uint32(data)
			_ = s.ptys.Write(id, data[headerLen:])
		case websocket.MessageText:
			var req request
			if err := json.Unmarshal(data, &req); err != nil {
				s.sendJSON(c, map[string]any{"error": "bad json: " + err.Error()})
				continue
			}
			switch req.Op {
			case "spawn", "close", "history.search", "workspaces.save", "workspaces.load", "stt.stop",
				"library.save", "library.list", "library.delete":
				// May block briefly; keep the read loop responsive.
				go func() { s.sendJSON(c, s.handle(req)) }()
			default:
				// Inline so input stays ordered with binary keystrokes.
				s.sendJSON(c, s.handle(req))
			}
		}
	}
}

// enqueue sends a message, blocking (backpressure) until the writer accepts it
// or the client goes away.
func (s *Server) enqueue(c *client, m outMsg) bool {
	select {
	case c.out <- m:
		return true
	case <-c.ctx.Done():
		return false
	}
}

// broadcast sends an event to the attached UI, if any.
func (s *Server) broadcast(v any) {
	if c := s.current(); c != nil {
		s.sendJSON(c, v)
	}
}

// tryBroadcast is like broadcast but drops the event instead of waiting
// (for high-rate, disposable events such as mic levels).
func (s *Server) tryBroadcast(v any) {
	c := s.current()
	if c == nil {
		return
	}
	b, err := json.Marshal(v)
	if err != nil {
		return
	}
	select {
	case c.out <- outMsg{typ: websocket.MessageText, data: b}:
	default:
	}
}

func (s *Server) sendJSON(c *client, v any) {
	b, err := json.Marshal(v)
	if err != nil {
		log.Printf("server: marshal: %v", err)
		return
	}
	s.enqueue(c, outMsg{typ: websocket.MessageText, data: b})
}

func (s *Server) onOutput(id uint32, data []byte) {
	if s.rec != nil {
		s.rec.Output(id, data)
	}
	c := s.current()
	if c == nil {
		return // no UI attached; output is dropped (history will keep it from phase 2)
	}
	bp := framePool.Get().(*[]byte)
	frame := append((*bp)[:0], 0, 0, 0, 0)
	binary.BigEndian.PutUint32(frame, id)
	frame = append(frame, data...)
	if !s.enqueue(c, outMsg{typ: websocket.MessageBinary, data: frame, pool: true}) {
		b := frame[:0]
		framePool.Put(&b)
	}
}

// onMeta runs inside the recorder's Feed, with the pane locked. Many shells
// (bash outside VTE) never report their cwd, but their prompt retitles the
// pane after a cd: read the live process cwd then, so the UI saves the session
// where the user is. Off this goroutine: on macOS it runs lsof.
func (s *Server) onMeta(id uint32, m history.PaneMeta) {
	c := s.current()
	if c == nil {
		return
	}
	go func() {
		cwd := s.ptys.Cwd(id)
		if cwd == "" {
			cwd = m.Cwd
		}
		s.sendJSON(c, map[string]any{"ev": "pane_meta", "paneId": id, "title": m.Title, "cwd": cwd})
	}()
}

func (s *Server) onExit(id uint32, code int) {
	if s.rec != nil {
		s.rec.Exited(id)
	}
	if c := s.current(); c != nil {
		s.sendJSON(c, map[string]any{"ev": "exited", "paneId": id, "code": code})
	}
}
