package main

// Apollo (github.com/ClassicOldSong/Apollo) is the streaming host. Facts used here
// come from Apollo's source (v0.4.6, master):
//   - installed to <Program Files>\Apollo, binary sunshine.exe, config in .\config
//     (platform/windows/misc.cpp appdata()), sunshine.conf + sunshine_state.json
//   - service "ApolloService" (scripts/install-service.bat)
//   - firewall rule "Apollo" for sunshine.exe, TCP and UDP (scripts/add-firewall-rule.bat)
//   - web UI on https://localhost:47990 (base port 47989 + 1), cookie login via
//     POST /api/login; /api/password works without login while no login exists
//   - /api/pin {pin,name}, /api/clients/list (named_certs[] with connected),
//     /api/clients/update, /api/clients/unpair {uuid}, /api/apps (current_app)
//   - NSIS installer, Apollo-<version>.exe on GitHub releases, supports /S

import (
	"bufio"
	"bytes"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/cookiejar"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	apolloServiceName   = "ApolloService"
	sunshineServiceName = "SunshineService" // upstream Sunshine, which conflicts on the same ports
	apolloWebURL        = "https://localhost:47990"
	apolloReleasesAPI   = "https://api.github.com/repos/ClassicOldSong/Apollo/releases/latest"
)

func apolloDir() string      { return filepath.Join(sysProgramFiles(), "Apollo") }
func apolloExe() string      { return filepath.Join(apolloDir(), "sunshine.exe") }
func apolloConfDir() string  { return filepath.Join(apolloDir(), "config") }
func apolloConfPath() string { return filepath.Join(apolloConfDir(), "sunshine.conf") }
func apolloStatePath() string {
	return filepath.Join(apolloConfDir(), "sunshine_state.json")
}

func apolloInstalled() bool {
	return sysFileExists(apolloExe()) || sysService(apolloServiceName).Exists
}

// apolloHasLogin says whether someone has created Apollo's web UI login yet.
func apolloHasLogin() bool {
	b, err := os.ReadFile(apolloStatePath())
	if err != nil {
		return false
	}
	var st struct {
		Username string `json:"username"`
	}
	_ = json.Unmarshal(b, &st)
	return st.Username != ""
}

// ---------------------------------------------------------------- sunshine.conf

// parseConf reads "key = value" lines; comments and blanks are ignored.
func parseConf(text string) map[string]string {
	m := map[string]string{}
	sc := bufio.NewScanner(strings.NewReader(text))
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		m[strings.TrimSpace(k)] = strings.TrimSpace(v)
	}
	return m
}

// mergeConf sets keys in a sunshine.conf, keeping every other line as it was.
// An empty value removes the key (Apollo then uses its default).
func mergeConf(text string, set map[string]string) string {
	done := map[string]bool{}
	var out []string
	lines := strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n")
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	for _, line := range lines {
		t := strings.TrimSpace(line)
		if t != "" && !strings.HasPrefix(t, "#") {
			if k, _, ok := strings.Cut(t, "="); ok {
				k = strings.TrimSpace(k)
				if v, want := set[k]; want {
					if !done[k] && v != "" {
						out = append(out, k+" = "+v)
					}
					done[k] = true
					continue
				}
			}
		}
		out = append(out, line)
	}
	keys := make([]string, 0, len(set))
	for k := range set {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		if !done[k] && set[k] != "" {
			out = append(out, k+" = "+set[k])
		}
	}
	return strings.Join(out, "\r\n") + "\r\n"
}

func readApolloConf() map[string]string {
	b, err := os.ReadFile(apolloConfPath())
	if err != nil {
		return map[string]string{}
	}
	return parseConf(string(b))
}

// writeApolloConf backs up sunshine.conf, then merges in the given keys.
func writeApolloConf(set map[string]string) (backup string, err error) {
	path := apolloConfPath()
	old, err := os.ReadFile(path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	if len(old) > 0 {
		dir := filepath.Join(sysDataDir(), "backups")
		_ = os.MkdirAll(dir, 0o755)
		backup = filepath.Join(dir, "sunshine.conf."+time.Now().Format("20060102-150405")+".bak")
		if err := os.WriteFile(backup, old, 0o644); err != nil {
			return "", err
		}
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return backup, err
	}
	return backup, os.WriteFile(path, []byte(mergeConf(string(old), set)), 0o644)
}

// hideApolloTray turns off Apollo's own tray icon (Exfil PC's icon stands in
// for it). Apollo reads this at start, so its icon goes away the next time
// Apollo restarts. Only touches an existing sunshine.conf.
func hideApolloTray() {
	if _, err := os.Stat(apolloConfPath()); err != nil {
		return
	}
	if readApolloConf()["system_tray"] == "disabled" {
		return
	}
	if _, err := writeApolloConf(map[string]string{"system_tray": "disabled"}); err != nil {
		logLine("Couldn't turn off Apollo's tray icon: " + err.Error())
		return
	}
	logLine("Turned off Apollo's tray icon (Exfil PC's icon replaces it after Apollo restarts)")
}

// ---------------------------------------------------------------- tuning

type Profile struct {
	ID         string `json:"id"`
	Title      string `json:"title"`
	Detail     string `json:"detail"`
	MaxBitrate int    `json:"maxBitrate"` // Kbps, 0 = no cap
	// FEC is Apollo's fec_percentage: repair data sent with each frame, so a few
	// lost packets (common on cellular) are rebuilt instead of freezing the
	// picture until a new full frame arrives. 0 = Apollo's default (20).
	FEC int `json:"fec"`
}

var profiles = []Profile{
	{"balanced", "Balanced", "Caps the stream at 50 Mbps. Good on home Wi-Fi, 5G and away from home.", 50000, 0},
	{"mobile", "Mobile data", "Caps the stream at 15 Mbps so it stays under what a cell connection can carry without stalling, and sends twice Apollo's usual repair data so lost packets on weak signal don't freeze the picture.", 15000, 40},
	{"lan", "No cap", "The phone's own bitrate setting decides. Best picture on strong Wi-Fi.", 0, 0},
}

func profileByID(id string) Profile {
	for _, p := range profiles {
		if p.ID == id {
			return p
		}
	}
	return profiles[0]
}

// pingTimeoutMs is how long Apollo waits without hearing from the phone before
// ending the stream (Apollo's default is 10000). Cellular hand-offs and Tailscale
// path changes can go quiet for several seconds; 20 s rides those out instead of
// dropping the session.
const pingTimeoutMs = 20000

// desiredConf is the set of sunshine.conf keys Exfil PC manages: the stream
// profile's caps, the ping timeout, and the lowest-latency encoder settings for
// the card Apollo encodes on.
//
// There is no host-side minimum-FEC-packets key: Apollo takes it from the
// phone's RTSP request (x-nv-vqos[0].fec.minRequiredFecPackets), so the
// Mobile profile can only raise fec_percentage here.
//
// Names and values were checked against Apollo's src/config.cpp and
// docs/configuration.md (master, Dec 2026); an empty value removes the key so
// Apollo's default applies.
func desiredConf(p Profile, gpus []GPU) map[string]string {
	set := map[string]string{
		"max_bitrate":  fmt.Sprint(p.MaxBitrate),
		"ping_timeout": fmt.Sprint(pingTimeoutMs),
	}
	if p.MaxBitrate == 0 {
		set["max_bitrate"] = "" // remove the key: Apollo's default is no cap
	}
	set["fec_percentage"] = "" // remove the key: Apollo's default (20)
	if p.FEC > 0 {
		set["fec_percentage"] = fmt.Sprint(p.FEC)
	}
	main := mainGPU(gpus)
	if main == nil {
		return set
	}
	for k, v := range encoderConf[main.Vendor] {
		set[k] = v
	}
	return set
}

// encoderConf holds the lowest-latency settings per GPU maker. Booleans are
// written "enabled"/"disabled" (Apollo reads true/yes/enable(d)/on as true).
var encoderConf = map[string]map[string]string{
	"nvidia": {
		"nvenc_preset":             "1",        // P1, fastest (1-7; higher = more encode latency)
		"nvenc_twopass":            "disabled", // default quarter_res adds a pre-pass per frame
		"nvenc_spatial_aq":         "disabled", // default; docs: "may reduce performance"
		"nvenc_vbv_increase":       "0",        // default: single-frame VBV, no frame-size bursts
		// Realtime GPU priority lets Apollo jump ahead of Windows drawing the
		// desktop, so the PC's own screen (mouse, video, everything) stutters
		// while a stream runs. Off, Apollo uses "high" priority when GPU
		// scheduling (HAGS) is on. With HAGS off Apollo always picks realtime on
		// NVIDIA, which is why the GPU scheduling check asks for HAGS on.
		"nvenc_realtime_hags":      "disabled",
		"nvenc_latency_over_power": "enabled",  // default: high power mode; off "can lead to significantly increased encoding latency"
	},
	"amd": {
		"amd_usage":       "ultralowlatency", // default, fastest usage
		"amd_quality":     "speed",           // default balanced
		"amd_preanalysis": "disabled",        // default; docs: costs latency
		"amd_vbaq":        "disabled",        // default enabled; skips per-block quality analysis
		// amd_rc stays at Apollo's default vbr_latency: its docs say it "generally works best"
	},
	"intel": {
		"qsv_preset": "veryfast", // default medium
	},
}

// tuningDiff lists which managed keys differ from what we want.
func tuningDiff(current, want map[string]string) []string {
	var diff []string
	for k, v := range want {
		cur := current[k]
		if v == "" && k == "max_bitrate" && (cur == "" || cur == "0") {
			continue
		}
		if cur != v {
			diff = append(diff, k)
		}
	}
	// HEVC uses far less data than H.264; "1" turns it off.
	if current["hevc_mode"] == "1" {
		diff = append(diff, "hevc_mode")
	}
	sort.Strings(diff)
	return diff
}

// ---------------------------------------------------------------- web API client

type apolloAPI struct {
	mu       sync.Mutex
	client   *http.Client
	user     string
	pass     string
	loggedIn bool
}

type ApolloClient struct {
	Name                    string `json:"name"`
	UUID                    string `json:"uuid"`
	DisplayMode             string `json:"display_mode"`
	Perm                    uint32 `json:"perm"`
	Connected               bool   `json:"connected"`
	EnableLegacyOrdering    bool   `json:"enable_legacy_ordering"`
	AllowClientCommands     bool   `json:"allow_client_commands"`
	AlwaysUseVirtualDisplay bool   `json:"always_use_virtual_display"`
	Do                      []any  `json:"do,omitempty"`
	Undo                    []any  `json:"undo,omitempty"`
}

var errApolloAuth = errors.New("Apollo didn't accept the username and password")

func newApolloAPI() *apolloAPI {
	jar, _ := cookiejar.New(nil)
	return &apolloAPI{client: &http.Client{
		Jar:     jar,
		Timeout: 8 * time.Second,
		// Apollo uses its own self-signed certificate. We only ever talk to localhost.
		Transport: apolloTransport(&tls.Config{InsecureSkipVerify: true}),
	}}
}

func (a *apolloAPI) setCreds(user, pass string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	if user != a.user || pass != a.pass {
		a.user, a.pass, a.loggedIn = user, pass, false
	}
}

func (a *apolloAPI) hasCreds() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.user != ""
}

func (a *apolloAPI) post(path string, body any) (*http.Response, error) {
	var buf []byte
	if body == nil {
		buf = []byte("{}")
	} else {
		buf, _ = json.Marshal(body)
	}
	req, _ := http.NewRequest("POST", apolloWebURL+path, bytes.NewReader(buf))
	req.Header.Set("Content-Type", "application/json")
	return a.client.Do(req)
}

func (a *apolloAPI) login() error {
	a.mu.Lock()
	user, pass := a.user, a.pass
	a.mu.Unlock()
	if user == "" {
		return errApolloAuth
	}
	resp, err := a.post("/api/login", map[string]string{"username": user, "password": pass})
	if err != nil {
		return err
	}
	resp.Body.Close()
	if resp.StatusCode == 401 {
		return errApolloAuth
	}
	if resp.StatusCode >= 300 {
		return fmt.Errorf("Apollo login answered %s", resp.Status)
	}
	a.mu.Lock()
	a.loggedIn = true
	a.mu.Unlock()
	return nil
}

// call sends a request, logging in first (or again) when needed, and decodes JSON.
func (a *apolloAPI) call(method, path string, body, out any) error {
	a.mu.Lock()
	need := !a.loggedIn
	a.mu.Unlock()
	if need {
		if err := a.login(); err != nil {
			return err
		}
	}
	for attempt := 0; ; attempt++ {
		var resp *http.Response
		var err error
		if method == "GET" {
			resp, err = a.client.Get(apolloWebURL + path)
		} else {
			resp, err = a.post(path, body)
		}
		if err != nil {
			return err
		}
		data, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
		resp.Body.Close()
		if resp.StatusCode == 401 && attempt == 0 {
			if err := a.login(); err != nil {
				return err
			}
			continue
		}
		if resp.StatusCode >= 300 {
			var e struct {
				Error string `json:"error"`
			}
			_ = json.Unmarshal(data, &e)
			if e.Error != "" {
				return errors.New(e.Error)
			}
			return fmt.Errorf("Apollo answered %s", resp.Status)
		}
		if out != nil {
			return json.Unmarshal(data, out)
		}
		return nil
	}
}

// createLogin sets the first web UI login. Apollo allows this without signing in
// only while no login exists.
func (a *apolloAPI) createLogin(user, pass string) error {
	resp, err := a.post("/api/password", map[string]string{
		"newUsername": user, "newPassword": pass, "confirmNewPassword": pass,
	})
	if err != nil {
		return err
	}
	data, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("Apollo refused: %s", strings.TrimSpace(string(data)))
	}
	a.setCreds(user, pass)
	return nil
}

func (a *apolloAPI) pin(pin, name string) error {
	var out struct {
		Status bool `json:"status"`
	}
	if err := a.call("POST", "/api/pin", map[string]string{"pin": pin, "name": name}, &out); err != nil {
		return err
	}
	if !out.Status {
		return errors.New("Apollo didn't accept that PIN. Check it and make sure the phone is still showing it.")
	}
	return nil
}

func (a *apolloAPI) clients() ([]ApolloClient, error) {
	var out struct {
		NamedCerts []ApolloClient `json:"named_certs"`
	}
	err := a.call("GET", "/api/clients/list", nil, &out)
	return out.NamedCerts, err
}

func (a *apolloAPI) unpair(uuid string) error {
	return a.call("POST", "/api/clients/unpair", map[string]string{"uuid": uuid}, nil)
}

// clearDisplayMode removes a per-device resolution override, keeping everything else.
func (a *apolloAPI) clearDisplayMode(c ApolloClient) error {
	c.DisplayMode = ""
	return a.updateClient(c)
}

// setPerm changes a device's permissions, keeping everything else.
func (a *apolloAPI) setPerm(c ApolloClient, perm uint32) error {
	c.Perm = perm
	return a.updateClient(c)
}

// updateClient saves every field of c: Apollo resets any field left out.
func (a *apolloAPI) updateClient(c ApolloClient) error {
	body := map[string]any{
		"uuid": c.UUID, "name": c.Name, "display_mode": c.DisplayMode, "perm": c.Perm,
		"enable_legacy_ordering": c.EnableLegacyOrdering, "allow_client_commands": c.AllowClientCommands,
		"always_use_virtual_display": c.AlwaysUseVirtualDisplay,
		"do":                         nonNil(c.Do), "undo": nonNil(c.Undo),
	}
	return a.call("POST", "/api/clients/update", body, nil)
}

func nonNil(v []any) []any {
	if v == nil {
		return []any{}
	}
	return v
}

type apolloApps struct {
	CurrentApp string `json:"current_app"`
	HostName   string `json:"host_name"`
	Apps       []struct {
		Name string `json:"name"`
		UUID string `json:"uuid"`
	} `json:"apps"`
}

func (a *apolloAPI) apps() (apolloApps, error) {
	var out apolloApps
	err := a.call("GET", "/api/apps", nil, &out)
	return out, err
}

func (a *apolloAPI) vdisplayStatus() (int, bool) {
	var out map[string]any
	if err := a.call("GET", "/api/config", nil, &out); err != nil {
		return 0, false
	}
	v, ok := out["vdisplayStatus"].(float64)
	return int(v), ok
}

// webReachable says whether Apollo's web server answers at all.
func (a *apolloAPI) webReachable() bool {
	c := &http.Client{Timeout: 2 * time.Second, Transport: a.client.Transport,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	resp, err := c.Get(apolloWebURL + "/")
	if err != nil {
		return false
	}
	resp.Body.Close()
	return true
}

// ---------------------------------------------------------------- display mode helpers

// is16by9 accepts "2560x1440", "2560x1440x60" or "1920x1080x59.94".
func is16by9(mode string) bool {
	var w, h int
	if _, err := fmt.Sscanf(mode, "%dx%d", &w, &h); err != nil || w <= 0 || h <= 0 {
		return false
	}
	if h > w {
		w, h = h, w
	}
	r := float64(w) / float64(h)
	return r > 1.76 && r < 1.79
}
