package main

import (
	"crypto/rand"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"io/fs"
	"net"
	"net/http"
	"regexp"
	"strconv"
	"strings"
)

//go:embed web
var webFS embed.FS

// The UI is a local web page shown in a WebView2 window. The server listens on
// 127.0.0.1 only, and every API call must carry a random per-run token, so other
// programs and websites can't drive it.
type server struct {
	app   *App
	token string
	addr  string
}

func newServer(app *App) (*server, net.Listener, error) {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		return nil, nil, err
	}
	b := make([]byte, 24)
	_, _ = rand.Read(b)
	return &server{app: app, token: hex.EncodeToString(b), addr: ln.Addr().String()}, ln, nil
}

func (s *server) url() string { return "http://" + s.addr + "/#" + s.token }

func (s *server) handler() http.Handler {
	mux := http.NewServeMux()
	static, _ := fs.Sub(webFS, "web")
	mux.Handle("/", http.FileServer(http.FS(static)))
	mux.HandleFunc("/api/status", s.api(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, s.app.Status())
	}))
	mux.HandleFunc("/api/action", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ ID string }
		if !readJSON(w, r, &in) {
			return
		}
		if err := s.app.runAction(in.ID); err != nil {
			writeErr(w, err.Error())
			return
		}
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/dismiss", s.api(func(w http.ResponseWriter, r *http.Request) {
		s.app.dismissJob()
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/terms/accept", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ Version int }
		if !readJSON(w, r, &in) {
			return
		}
		if in.Version != termsVersion() {
			writeErr(w, "The terms changed while they were open. Read them again.")
			return
		}
		setSetting(func(st *Settings) { st.TermsAccepted = in.Version })
		logLine("Terms of use agreed to (version " + strconv.Itoa(in.Version) + ")")
		s.app.poke(false)
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/pair", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ PIN, Name string }
		if !readJSON(w, r, &in) {
			return
		}
		if !termsAgreed() {
			writeErr(w, errTerms.Error())
			return
		}
		in.PIN = strings.TrimSpace(in.PIN)
		if !regexp.MustCompile(`^\d{4}$`).MatchString(in.PIN) {
			writeErr(w, "The PIN is the 4 digits Exfil shows on your phone.")
			return
		}
		name := strings.TrimSpace(in.Name)
		if name == "" {
			name = "Exfil phone"
		}
		if err := s.app.api.pin(in.PIN, name); err != nil {
			writeErr(w, err.Error())
			return
		}
		logLine("Paired " + name)
		if clients, err := s.app.api.clients(); err == nil {
			s.app.grantFullControl(clients)
		}
		s.app.poke(false)
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/fullcontrol", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ On bool }
		if !readJSON(w, r, &in) {
			return
		}
		if err := setFullControlForNew(in.On); err != nil {
			writeErr(w, err.Error())
			return
		}
		s.app.poke(false)
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/login", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ User, Pass string }
		if !readJSON(w, r, &in) {
			return
		}
		if err := s.app.saveLogin(strings.TrimSpace(in.User), in.Pass); err != nil {
			writeErr(w, err.Error())
			return
		}
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/password", s.api(func(w http.ResponseWriter, r *http.Request) {
		u, p := loadApolloCreds()
		writeJSON(w, map[string]string{"user": u, "pass": p})
	}))
	mux.HandleFunc("/api/profile", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ ID string }
		if !readJSON(w, r, &in) {
			return
		}
		p := profileByID(in.ID)
		settingsMu.Lock()
		settings.Profile = p.ID
		settingsMu.Unlock()
		if err := saveSettings(); err != nil {
			writeErr(w, err.Error())
			return
		}
		if apolloInstalled() {
			if err := s.app.runAction("tuning.apply"); err != nil {
				writeErr(w, err.Error())
				return
			}
		}
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/audio", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ ID string }
		if !readJSON(w, r, &in) {
			return
		}
		if err := s.app.setStreamSound(in.ID); err != nil {
			writeErr(w, err.Error())
			return
		}
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/games", s.api(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, map[string]any{"games": detectGames(), "appsFile": sysFileExists(apolloAppsPath()), "apollo": apolloInstalled()})
	}))
	mux.HandleFunc("/api/diagnostics", s.api(func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, map[string]string{"text": s.app.streamDiagnostics()})
	}))
	// The picture a game's tile gets on the phone, so the list can show it
	// (or, as plain text with a 404, why there isn't one)
	mux.HandleFunc("/api/games/art", s.api(func(w http.ResponseWriter, r *http.Request) {
		png, why := gameArtPNG(r.URL.Query().Get("id"))
		if png == nil {
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			w.WriteHeader(http.StatusNotFound)
			_, _ = w.Write([]byte(why))
			return
		}
		w.Header().Set("Content-Type", "image/png")
		_, _ = w.Write(png)
	}))
	mux.HandleFunc("/api/games/refresh-art", s.api(func(w http.ResponseWriter, r *http.Request) {
		artMu.Lock()
		artCache = map[string][]byte{}
		artMu.Unlock()
		if s.app.isStreaming() {
			// Apollo has to restart, which would end the stream: do it after
			s.app.queueArt(true)
			writeJSON(w, map[string]bool{"ok": true, "queued": true})
			return
		}
		artMu.Lock()
		artCache = map[string][]byte{}
		artMu.Unlock()
		if err := s.app.startJob("games", "Updating game pictures", func(l func(string, ...any)) error { return s.app.changeGameTilesArt(l, nil, nil, true) }); err != nil {
			writeErr(w, err.Error())
			return
		}
		writeJSON(w, map[string]bool{"ok": true})
	}))
	mux.HandleFunc("/api/games/change", s.api(func(w http.ResponseWriter, r *http.Request) {
		var in struct{ Add, Remove []string }
		if !readJSON(w, r, &in) {
			return
		}
		if len(in.Add)+len(in.Remove) == 0 {
			writeErr(w, "Pick a game first.")
			return
		}
		if s.app.isStreaming() {
			// Apollo has to restart to show new tiles, which would end the stream:
			// do it as soon as the stream ends instead
			s.app.queueGameTiles(in.Add, in.Remove)
			writeJSON(w, map[string]bool{"ok": true, "queued": true})
			return
		}
		title := "Adding game tiles"
		if len(in.Add) == 0 {
			title = "Removing game tiles"
		}
		if err := s.app.startJob("games", title, func(l func(string, ...any)) error { return s.app.changeGameTiles(l, in.Add, in.Remove) }); err != nil {
			writeErr(w, err.Error())
			return
		}
		writeJSON(w, map[string]bool{"ok": true})
	}))
	return mux
}

// api wraps an API handler with the host and token checks.
func (s *server) api(h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Host != s.addr { // blocks DNS-rebinding pages
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		tok := r.Header.Get("X-Exfil-Token")
		if subtle.ConstantTimeCompare([]byte(tok), []byte(s.token)) != 1 {
			http.Error(w, "forbidden", http.StatusForbidden)
			return
		}
		if r.URL.Path != "/api/status" && r.URL.Path != "/api/password" && r.URL.Path != "/api/games" && r.URL.Path != "/api/games/art" && r.URL.Path != "/api/diagnostics" && r.Method != http.MethodPost {
			http.Error(w, "POST only", http.StatusMethodNotAllowed)
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		h(w, r)
	}
}

func readJSON(w http.ResponseWriter, r *http.Request, v any) bool {
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 1<<16)).Decode(v); err != nil {
		writeErr(w, "bad request")
		return false
	}
	return true
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(v)
}

func writeErr(w http.ResponseWriter, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(http.StatusBadRequest)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": msg})
}
