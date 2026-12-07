// Command termexd is the local daemon behind the terminal-ex UI.
//
// On start it prints one JSON line to stdout: {"port":N,"token":"..."}.
// It shuts down (killing every pane) when stdin reaches EOF, so it never
// outlives the UI that launched it. Use -detach to disable that while developing.
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"flag"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/emasterdep200/taire/backend/internal/history"
	"github.com/emasterdep200/taire/backend/internal/pty"
	"github.com/emasterdep200/taire/backend/internal/server"
)

func main() {
	addr := flag.String("addr", "127.0.0.1:0", "listen address (loopback only)")
	token := flag.String("token", "", "auth token (random if empty)")
	detach := flag.Bool("detach", false, "keep running when stdin closes")
	dbPath := flag.String("db", "", "history database path (default: per-user data dir)")
	noHistory := flag.Bool("no-history", false, "disable SQLite history")
	retainDays := flag.Int("retain-days", 90, "delete history older than this many days (0 = keep forever)")
	flag.Parse()
	log.SetOutput(os.Stderr)
	log.SetPrefix("termexd: ")

	if *token == "" {
		b := make([]byte, 24)
		if _, err := rand.Read(b); err != nil {
			log.Fatal(err)
		}
		*token = hex.EncodeToString(b)
	}

	ln, err := net.Listen("tcp", *addr)
	if err != nil {
		log.Fatal(err)
	}
	var store *history.Store
	if !*noHistory {
		path := *dbPath
		if path == "" {
			if path, err = history.DefaultPath(); err != nil {
				log.Fatal(err)
			}
		}
		if store, err = history.Open(path); err != nil {
			log.Fatalf("history: %v", err)
		}
		if *retainDays > 0 {
			if n, err := store.Prune(time.Duration(*retainDays) * 24 * time.Hour); err == nil && n > 0 {
				log.Printf("history: pruned %d old events", n)
			}
		}
	}
	srv := server.New(*token, pty.NewManager, store)
	httpSrv := &http.Server{Handler: srv.Handler(), ReadHeaderTimeout: 5 * time.Second}

	hs, _ := json.Marshal(map[string]any{
		"port":    ln.Addr().(*net.TCPAddr).Port,
		"token":   *token,
		"version": server.Version,
	})
	os.Stdout.Write(append(hs, '\n'))

	stop := make(chan struct{}, 1)
	sigs := make(chan os.Signal, 1)
	signal.Notify(sigs, os.Interrupt, syscall.SIGTERM)
	go func() { <-sigs; stop <- struct{}{} }()
	if !*detach {
		go func() { io.Copy(io.Discard, os.Stdin); stop <- struct{}{} }()
	}

	go func() {
		if err := httpSrv.Serve(ln); err != nil && err != http.ErrServerClosed {
			log.Fatal(err)
		}
	}()

	<-stop
	srv.Shutdown()
	if store != nil {
		store.Close()
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_ = httpSrv.Shutdown(ctx)
}
