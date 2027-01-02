package main

// The PC's screens, for the screen picker in the Exfil app: which ones there are
// (GET /exfil/screens) and a small picture of each (GET /exfil/screens/picture).
//
// What's on the PC's screens is private, so unlike the rest of port 47920 these
// answer only over TLS and only to phones paired with Apollo. Both sides already
// know each other: this PC shows Apollo's own certificate, which the phone pinned
// when it paired, and the phone shows the certificate Apollo saved for it.

import (
	"bytes"
	"crypto/tls"
	"encoding/json"
	"encoding/pem"
	"errors"
	"image"
	"image/jpeg"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"time"
)

// Screen is one entry of /exfil/screens. Number is what Apollo calls it:
// Ctrl+Alt+Shift+F<number> makes the stream show that screen.
type Screen struct {
	ID      string `json:"id"` // \\.\DISPLAY1
	Number  int    `json:"number"`
	Name    string `json:"name"` // "DELL U2720Q"; empty when Windows doesn't know
	Width   int    `json:"width"`
	Height  int    `json:"height"`
	Primary bool   `json:"primary"`
	Virtual bool   `json:"virtual"` // made by software, like the one Apollo makes for a stream

	x, y int // where it is on the desktop
}

const (
	screenPictureEdge = 640 // longest side, enough for a card on an iPad
	screenPictureAge  = time.Second
	permView          = 1 << 25 // crypto::PERM::view in Apollo's src/crypto.h
)

var errNoScreen = errors.New("that screen isn't connected")

// screenPictures takes one picture at a time and keeps each for a second, so
// that asking often can't slow the PC down.
var screenPictures = struct {
	sync.Mutex
	kept map[string]keptPicture
}{kept: map[string]keptPicture{}}

type keptPicture struct {
	at   time.Time
	jpeg []byte
}

func screenPicture(id string) ([]byte, error) {
	screenPictures.Lock()
	defer screenPictures.Unlock()
	for k, p := range screenPictures.kept {
		if time.Since(p.at) > screenPictureAge {
			delete(screenPictures.kept, k)
		}
	}
	if p, ok := screenPictures.kept[id]; ok {
		return p.jpeg, nil
	}
	screens, err := sysScreens()
	if err != nil {
		return nil, err
	}
	for _, s := range screens {
		if s.ID != id {
			continue
		}
		w, h := fitWithin(s.Width, s.Height, screenPictureEdge)
		img, err := sysScreenImage(s, w, h)
		if err != nil {
			return nil, err
		}
		var b bytes.Buffer
		if err := jpeg.Encode(&b, img, &jpeg.Options{Quality: 75}); err != nil {
			return nil, err
		}
		screenPictures.kept[id] = keptPicture{at: time.Now(), jpeg: b.Bytes()}
		return b.Bytes(), nil
	}
	return nil, errNoScreen
}

// fitWithin scales w×h down so that its longest side is at most edge.
func fitWithin(w, h, edge int) (int, int) {
	long := max(w, h)
	if long <= edge {
		return max(w, 1), max(h, 1)
	}
	return max(w*edge/long, 1), max(h*edge/long, 1)
}

// bgraImage turns Windows' top-down BGRA pixels into an image.
func bgraImage(pix []byte, w, h int) image.Image {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	for i := 0; i+3 < len(pix) && i+3 < len(img.Pix); i += 4 {
		img.Pix[i], img.Pix[i+1], img.Pix[i+2], img.Pix[i+3] = pix[i+2], pix[i+1], pix[i], 0xff
	}
	return img
}

func handleScreens(w http.ResponseWriter, r *http.Request) {
	if fromWebPage(w, r) || !fromPairedPhone(w, r) {
		return
	}
	screens, err := sysScreens()
	if err != nil {
		logLine("screens: " + err.Error())
		http.Error(w, "couldn't read the screens", http.StatusInternalServerError)
		return
	}
	if screens == nil {
		screens = []Screen{}
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	_ = json.NewEncoder(w).Encode(map[string]any{"screens": screens})
}

func handleScreenPicture(w http.ResponseWriter, r *http.Request) {
	if fromWebPage(w, r) || !fromPairedPhone(w, r) {
		return
	}
	b, err := screenPicture(r.URL.Query().Get("id"))
	switch {
	case errors.Is(err, errNoScreen):
		http.Error(w, err.Error(), http.StatusNotFound)
		return
	case err != nil:
		// Windows gives no picture while it's locked or asking for an administrator's OK
		http.Error(w, "no picture right now", http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("Content-Length", strconv.Itoa(len(b)))
	w.Header().Set("Cache-Control", "no-store")
	_, _ = w.Write(b)
}

// ---------------------------------------------------------------- who's asking

// fromPairedPhone refuses anyone but a phone that Apollo lets view streams. The
// TLS handshake has already proved that the phone holds the certificate's key.
func fromPairedPhone(w http.ResponseWriter, r *http.Request) bool {
	if r.TLS != nil && len(r.TLS.PeerCertificates) > 0 {
		state, err := os.ReadFile(apolloFile("file_state", "sunshine_state.json"))
		if err == nil && mayView(state, r.TLS.PeerCertificates[0].Raw) {
			return true
		}
	}
	http.Error(w, "only for paired phones", http.StatusForbidden)
	return false
}

// mayView looks the certificate up in Apollo's sunshine_state.json.
func mayView(state, cert []byte) bool {
	type devices []struct {
		Cert string          `json:"cert"`
		Perm json.RawMessage `json:"perm"`
	}
	var st struct {
		Root struct {
			Devices devices `json:"named_devices"`
		} `json:"root"`
	}
	if len(cert) == 0 || json.Unmarshal(state, &st) != nil {
		return false
	}
	for _, d := range st.Root.Devices {
		block, _ := pem.Decode([]byte(d.Cert))
		if block == nil || !bytes.Equal(block.Bytes, cert) {
			continue
		}
		// Older versions of Apollo saved the number as text. Anything else means no.
		perm, err := strconv.ParseUint(string(bytes.Trim(d.Perm, `"`)), 10, 32)
		return err == nil && perm&permView != 0
	}
	return false
}

// apolloFile is where Apollo keeps a file, which sunshine.conf can move.
func apolloFile(key, usual string) string {
	p := readApolloConf()[key]
	if p == "" {
		p = usual
	}
	if !filepath.IsAbs(p) {
		p = filepath.Join(apolloConfDir(), p)
	}
	return p
}

func phoneTLSConfig() *tls.Config {
	return &tls.Config{
		MinVersion: tls.VersionTLS12,
		// Any certificate gets through the handshake; fromPairedPhone decides
		ClientAuth: tls.RequireAnyClientCert,
		GetCertificate: func(*tls.ClientHelloInfo) (*tls.Certificate, error) {
			c, err := tls.LoadX509KeyPair(apolloFile("cert", "credentials/cacert.pem"), apolloFile("pkey", "credentials/cakey.pem"))
			if err != nil {
				return nil, err
			}
			return &c, nil
		},
	}
}

// ---------------------------------------------------------------- one port, both ways

// phoneListener takes plain HTTP and TLS on the same port, so that the firewall
// rule people already have covers both. A TLS connection starts with byte 0x16,
// which no HTTP request does.
type phoneListener struct {
	net.Listener
	cfg    *tls.Config
	conns  chan net.Conn
	closed chan struct{} // closed once Accept has failed for good, with err set
	err    error
}

func newPhoneListener(ln net.Listener) net.Listener {
	l := &phoneListener{Listener: ln, cfg: phoneTLSConfig(), conns: make(chan net.Conn), closed: make(chan struct{})}
	go l.run()
	return l
}

func (l *phoneListener) run() {
	defer close(l.closed)
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			var ne net.Error
			if errors.As(err, &ne) && ne.Timeout() {
				continue
			}
			l.err = err
			return
		}
		go l.sort(c) // on its own, so one that says nothing holds up nobody
	}
}

func (l *phoneListener) sort(c net.Conn) {
	first := make([]byte, 1)
	_ = c.SetReadDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.ReadFull(c, first); err != nil {
		c.Close()
		return
	}
	_ = c.SetReadDeadline(time.Time{})
	var out net.Conn = &peekedConn{Conn: c, first: first}
	if first[0] == 0x16 {
		out = tls.Server(out, l.cfg)
	}
	select {
	case l.conns <- out:
	case <-l.closed:
		c.Close()
	}
}

func (l *phoneListener) Accept() (net.Conn, error) {
	select {
	case c := <-l.conns:
		return c, nil
	case <-l.closed:
		return nil, l.err
	}
}

// peekedConn gives back the byte that was read to tell the two apart.
type peekedConn struct {
	net.Conn
	first []byte
}

func (c *peekedConn) Read(b []byte) (int, error) {
	if len(c.first) > 0 && len(b) > 0 {
		n := copy(b, c.first)
		c.first = c.first[n:]
		return n, nil
	}
	return c.Conn.Read(b)
}
