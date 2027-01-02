package main

// Lowest latency: Windows settings that change how fast frames get rendered
// and encoded, and the network speed test the Exfil app calls to estimate how
// well a stream will run.

import (
	crand "crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"math/rand/v2"
	"net"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Built-in Windows power plans.
const (
	powerBalanced = "381b4222-f694-41f0-9685-df5bb8b9e3d5"
	powerHigh     = "8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c"
	powerUltimate = "e9a42b02-d5df-448d-aa00-03f14749eb61"
)

// latencyFacts are read with the other slow facts.
type latencyFacts struct {
	hags       bool
	hagsErr    error
	gameMode   bool
	gameErr    error
	powerGUID  string
	powerName  string
	powerErr   error
	speedRules []FirewallRule
	adapter    AdapterPower
	adapterErr error
}

func readLatencyFacts() latencyFacts {
	var f latencyFacts
	f.hags, f.hagsErr = sysHAGS()
	f.gameMode, f.gameErr = sysGameMode()
	f.powerGUID, f.powerName, f.powerErr = sysPowerScheme()
	f.speedRules, _ = sysFirewallRules(speedTestRuleName, "")
	f.adapter, f.adapterErr = sysAdapterPower()
	return f
}

func fastPowerPlan(guid, name string) bool {
	switch guid {
	case powerHigh, powerUltimate:
		return true
	}
	// Copies of those plans (made by sysSetPowerScheme or the user) keep the name
	return name == "High performance" || name == "Ultimate Performance"
}

func (a *App) latencyChecks(f latencyFacts) []Check {
	var out []Check

	hg := Check{ID: "hags", Group: "PC", Title: "GPU scheduling"}
	switch {
	case f.hagsErr != nil:
		hg.State, hg.Summary, hg.Detail = "warn", "Couldn't read it", f.hagsErr.Error()
	case f.hags && a.hagsRestart:
		hg.State, hg.Summary = "warn", "On after you restart the PC"
		hg.Detail = "Windows switches GPU scheduling at startup."
	case f.hags:
		hg.State, hg.Summary = "ok", "Hardware-accelerated"
	default:
		hg.State, hg.Summary = "warn", "Off"
		hg.Detail = "With this off, Apollo gives itself realtime priority on the graphics card, ahead of Windows drawing your screen, so the PC's own screen stutters while you stream. On, Apollo uses high priority instead and your screen stays smooth. It also cuts a little latency. Needs a restart."
		hg.Actions = []Action{{ID: "hags.on", Label: "Turn on", Primary: true}}
	}
	out = append(out, hg)

	gm := Check{ID: "gamemode", Group: "PC", Title: "Game Mode"}
	switch {
	case f.gameErr != nil:
		gm.State, gm.Summary, gm.Detail = "warn", "Couldn't read it", f.gameErr.Error()
	case f.gameMode:
		gm.State, gm.Summary = "ok", "On"
	default:
		gm.State, gm.Summary = "warn", "Off"
		gm.Detail = "Game Mode keeps Windows Update and background work from stealing time from the game while you play."
		gm.Actions = []Action{{ID: "gamemode.on", Label: "Turn on", Primary: true}}
	}
	out = append(out, gm)

	pw := Check{ID: "power", Group: "PC", Title: "Power plan"}
	switch {
	case f.powerErr != nil:
		pw.State, pw.Summary, pw.Detail = "warn", "Couldn't read it", f.powerErr.Error()
	case fastPowerPlan(f.powerGUID, f.powerName):
		pw.State, pw.Summary = "ok", f.powerName
	default:
		pw.State, pw.Summary = "warn", f.powerName
		if pw.Summary == "" {
			pw.Summary = "Not set for speed"
		}
		pw.Detail = "Balanced lets the CPU slow down between frames, which adds latency. High performance keeps it ready. On a laptop this also uses more battery when unplugged."
		pw.Actions = []Action{{ID: "power.high", Label: "Use High performance", Primary: true}}
	}
	out = append(out, pw)

	sp := Check{ID: "speedtest", Group: "Network", Title: "Speed test for the phone"}
	speedTestMu.Lock()
	listenErr := speedTestErr
	speedTestMu.Unlock()
	switch {
	case listenErr != nil:
		sp.State, sp.Summary = "warn", "Couldn't start"
		sp.Detail = fmt.Sprintf("Port %d is busy (%v). Is Exfil PC open twice? Close the other copy.", speedTestPort, listenErr)
	case countEnabledInbound(f.speedRules) >= 2:
		sp.State, sp.Summary = "ok", fmt.Sprintf("Ready on port %d", speedTestPort)
		sp.Detail = "Exfil on the phone uses it to measure the connection and pick stream settings. It only sends random data, and only while Exfil PC is open."
	default:
		sp.State, sp.Summary = "todo", "Blocked by the firewall"
		sp.Detail = fmt.Sprintf("Lets Exfil on your phone measure the connection to this PC. Allows TCP port %d from your home network and from Tailscale only.", speedTestPort)
		sp.Actions = []Action{{ID: "speedtest.allow", Label: "Allow", Primary: true}}
	}
	out = append(out, sp)
	out = append(out, adapterCheck(f.adapter, f.adapterErr))
	return out
}

// adapterSaving lists what the adapter does to save power that costs latency.
func adapterSaving(ap AdapterPower) []string {
	var s []string
	for _, p := range ap.EEE {
		s = append(s, p.Name)
	}
	if ap.Wireless && ap.WifiPowerSave > 0 {
		s = append(s, "Wi-Fi power saving")
	}
	return s
}

func adapterCheck(ap AdapterPower, err error) Check {
	c := Check{ID: "adapter", Group: "Network", Title: "Network adapter power saving"}
	saving := adapterSaving(ap)
	switch {
	case err != nil:
		c.State, c.Summary, c.Detail = "warn", "Couldn't read it", err.Error()
	case len(saving) == 0:
		c.State, c.Summary = "ok", "Off on "+ap.Name
	default:
		c.State, c.Summary = "warn", strings.Join(saving, ", ")+" on "+ap.Name
		c.Detail = "Power saving lets the adapter nap between packets, which adds small, uneven delays to every frame (jitter the phone sees as stutter). Turning it off costs a watt or so."
		if len(ap.EEE) > 0 {
			c.Detail += " The adapter restarts, so the network drops for a few seconds."
		}
		c.Actions = []Action{{ID: "adapter.fix", Label: "Turn off power saving", Primary: true,
			Confirm: "Turn off power saving on " + ap.Name + "? The network drops for a few seconds while the adapter restarts, which ends any stream."}}
	}
	return c
}

func doAdapterPower(logf func(string, ...any)) error {
	ap, err := sysAdapterPower()
	if err != nil {
		return err
	}
	saving := adapterSaving(ap)
	if len(saving) == 0 {
		logf("Power saving is already off on %s", ap.Name)
		return nil
	}
	logf("Turning off %s on %s", strings.Join(saving, ", "), ap.Name)
	return sysFixAdapterPower(ap)
}

func countEnabledInbound(rules []FirewallRule) int {
	n := 0
	for _, r := range rules {
		if r.Enabled && r.Inbound && r.Allow {
			n++
		}
	}
	return n
}

func (a *App) doHAGS(logf func(string, ...any)) error {
	logf("Turning on hardware-accelerated GPU scheduling")
	if err := sysSetHAGS(true); err != nil {
		return err
	}
	a.mu.Lock()
	a.hagsRestart = true
	a.mu.Unlock()
	logf("Done. It takes effect the next time the PC restarts.")
	return nil
}

func doGameMode(logf func(string, ...any)) error {
	logf("Turning on Game Mode")
	return sysSetGameMode(true)
}

func doPowerPlan(logf func(string, ...any)) error {
	logf("Switching the power plan to High performance")
	return sysSetPowerScheme(powerHigh)
}

func doSpeedTestRule(logf func(string, ...any)) error {
	logf("Allowing TCP port %d from the home network and Tailscale", speedTestPort)
	return sysAddPortRule(speedTestRuleName, speedTestPort)
}

// ---------------------------------------------------------------- speed test
//
// Contract with the Exfil app (plain HTTP, TCP 47920, all interfaces):
//   GET /exfil/speedtest/ping                 → 204, no body
//   GET /exfil/speedtest/download?bytes=N     → N random bytes (capped at 64 MB),
//                                               429 when 4 downloads are running
//   GET /exfil/info                           → {"version", "tailscale_ipv4", "tailscale_ipv6",
//                                                "lan_ipv4": ["192.168.1.42", ...]}
//                                               so the phone, paired at home, learns the
//                                               address that works away from home, and,
//                                               reaching the PC over Tailscale, learns its
//                                               home address (default-route adapter first)
//   GET /exfil/sound                          → {"from": "Headphones (…)", "offer": null or
//                                                {"id", "name"}}: another of the mixer's outputs
//                                               that has sound while "from" is silent. The phone
//                                               asks the person; nothing switches by itself
//   GET /exfil/link                           → {"path": "home" | "direct" | "relay" | "peer-relay" |
//                                                "unknown", "relay": "New York (nyc)", "wireless": bool}:
//                                               how the asking phone reaches this PC, and whether
//                                               the PC itself is on Wi-Fi, for its lag report
//   POST /exfil/sound {"use": id}             → 204 after switching to what's on offer,
//                                               409 when that isn't on offer (any more)
//   GET /exfil/screens                        → {"screens": [{"id", "number", "name", "width",
//                                                "height", "primary", "virtual"}]}
//   GET /exfil/screens/picture?id=ID          → a small JPEG of that screen, 404 when it's gone,
//                                               503 while Windows gives no picture (locked)
// The screens are private: they answer only over TLS, and only to phones paired with
// Apollo (403 for anyone else, see screens.go).
// No auth for the rest: it sends random bytes and this PC's Tailscale and home addresses, which
// only the home network and the tailnet can reach (see sysAddPortRule). The one
// thing that can be changed is which of the mixer's own outputs a running stream
// carries, and only to the one on offer. Requests from web pages are refused.

const (
	speedTestPort          = 47920
	speedTestRuleName      = "Exfil PC speed test"
	speedTestMaxBytes      = 64 << 20
	speedTestMaxConcurrent = 4
)

var (
	speedTestMu  sync.Mutex
	speedTestErr error // why the listener couldn't start
)

type speedTest struct {
	slots chan struct{}
	mux   *http.ServeMux
}

func newSpeedTest() *speedTest {
	st := &speedTest{slots: make(chan struct{}, speedTestMaxConcurrent), mux: http.NewServeMux()}
	st.mux.HandleFunc("GET /exfil/speedtest/ping", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.WriteHeader(http.StatusNoContent)
	})
	st.mux.HandleFunc("GET /exfil/speedtest/download", st.download)
	st.mux.HandleFunc("GET /exfil/info", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		_ = json.NewEncoder(w).Encode(phoneInfo())
	})
	st.mux.HandleFunc("GET /exfil/sound", func(w http.ResponseWriter, r *http.Request) {
		if fromWebPage(w, r) {
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		_ = json.NewEncoder(w).Encode(phoneSound())
	})
	st.mux.HandleFunc("GET /exfil/link", func(w http.ResponseWriter, r *http.Request) {
		if fromWebPage(w, r) {
			return
		}
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		_ = json.NewEncoder(w).Encode(phoneLink(r.RemoteAddr))
	})
	st.mux.HandleFunc("POST /exfil/sound", func(w http.ResponseWriter, r *http.Request) {
		if fromWebPage(w, r) {
			return
		}
		var in struct{ Use string }
		if !readJSON(w, r, &in) {
			return
		}
		if !acceptSoundOffer(in.Use) {
			http.Error(w, "that isn't on offer", http.StatusConflict)
			return
		}
		w.WriteHeader(http.StatusNoContent)
	})
	st.mux.HandleFunc("GET /exfil/screens", handleScreens)
	st.mux.HandleFunc("GET /exfil/screens/picture", handleScreenPicture)
	return st
}

// fromWebPage refuses requests a browser makes for a web page: those that say so,
// and posts that aren't JSON, which are the ones a browser sends without asking first.
func fromWebPage(w http.ResponseWriter, r *http.Request) bool {
	web := r.Header.Get("Origin") != "" || r.Header.Get("Sec-Fetch-Site") != "" ||
		(r.Method == http.MethodPost && r.Header.Get("Content-Type") != "application/json")
	if web {
		http.Error(w, "forbidden", http.StatusForbidden)
	}
	return web
}

func (st *speedTest) ServeHTTP(w http.ResponseWriter, r *http.Request) { st.mux.ServeHTTP(w, r) }

func (st *speedTest) download(w http.ResponseWriter, r *http.Request) {
	n, err := strconv.ParseInt(r.URL.Query().Get("bytes"), 10, 64)
	if err != nil || n < 0 {
		http.Error(w, "bytes must be a whole number", http.StatusBadRequest)
		return
	}
	n = min(n, speedTestMaxBytes)
	select {
	case st.slots <- struct{}{}:
		defer func() { <-st.slots }()
	default:
		w.Header().Set("Retry-After", "1")
		http.Error(w, "too many speed tests at once", http.StatusTooManyRequests)
		return
	}
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Length", strconv.FormatInt(n, 10))
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(http.StatusOK)
	if r.Method == http.MethodHead {
		return
	}
	// A fresh ChaCha8 stream per request: fast, and random enough that
	// nothing along the way can compress it.
	var seed [32]byte
	_, _ = crand.Read(seed[:])
	src := rand.NewChaCha8(seed)
	buf := make([]byte, 64<<10)
	for n > 0 {
		chunk := buf[:min(int64(len(buf)), n)]
		_, _ = src.Read(chunk)
		if _, err := w.Write(chunk); err != nil {
			return // the phone stopped reading
		}
		n -= int64(len(chunk))
	}
}

// startSpeedTest listens on all interfaces; failures show on the speed test row.
func startSpeedTest() {
	ln, err := net.Listen("tcp", ":"+strconv.Itoa(speedTestPort))
	speedTestMu.Lock()
	speedTestErr = err
	speedTestMu.Unlock()
	if err != nil {
		logLine("speed test: " + err.Error())
		return
	}
	srv := &http.Server{
		Handler:           newSpeedTest(),
		ReadHeaderTimeout: 5 * time.Second,
		WriteTimeout:      3 * time.Minute, // 64 MB over a slow cellular link
		IdleTimeout:       30 * time.Second,
	}
	go func() {
		if err := srv.Serve(newPhoneListener(ln)); err != nil && !errors.Is(err, http.ErrServerClosed) {
			speedTestMu.Lock()
			speedTestErr = err
			speedTestMu.Unlock()
		}
	}()
}

// PhoneInfo is what /exfil/info returns. Empty strings mean Tailscale isn't up.
// LANIPv4 is always an array (empty, never null), default-route adapter first.
type PhoneInfo struct {
	Version       string   `json:"version"`
	TailscaleIPv4 string   `json:"tailscale_ipv4"`
	TailscaleIPv6 string   `json:"tailscale_ipv6"`
	LANIPv4       []string `json:"lan_ipv4"`
}

var (
	tailscaleV4 = mustCIDR("100.64.0.0/10")
	tailscaleV6 = mustCIDR("fd7a:115c:a1e0::/48")
)

func mustCIDR(s string) *net.IPNet {
	_, n, err := net.ParseCIDR(s)
	if err != nil {
		panic(err)
	}
	return n
}

func phoneInfo() PhoneInfo {
	info := PhoneInfo{Version: version}
	addrs, _ := net.InterfaceAddrs()
	info.TailscaleIPv4, info.TailscaleIPv6 = tailscaleAddrs(addrs)
	info.LANIPv4 = preferFirst(lanAddresses(), defaultRouteIPv4())
	if info.LANIPv4 == nil {
		info.LANIPv4 = []string{}
	}
	return info
}

// defaultRouteIPv4 is the local address Windows would send internet traffic
// from. A UDP "dial" only picks a route; nothing is sent. "" if there's none.
func defaultRouteIPv4() string {
	c, err := net.Dial("udp4", "1.1.1.1:53")
	if err != nil {
		return ""
	}
	defer c.Close()
	if a, ok := c.LocalAddr().(*net.UDPAddr); ok {
		return a.IP.String()
	}
	return ""
}

// preferFirst moves first to the front of list if it's there.
func preferFirst(list []string, first string) []string {
	for i, s := range list {
		if s == first && i > 0 {
			out := append([]string{first}, list[:i]...)
			return append(out, list[i+1:]...)
		}
	}
	return list
}

// tailscaleAddrs picks this PC's Tailscale addresses out of its interface addresses.
func tailscaleAddrs(addrs []net.Addr) (v4, v6 string) {
	for _, a := range addrs {
		ipn, ok := a.(*net.IPNet)
		if !ok {
			continue
		}
		switch {
		case v4 == "" && ipn.IP.To4() != nil && tailscaleV4.Contains(ipn.IP):
			v4 = ipn.IP.String()
		case v6 == "" && ipn.IP.To4() == nil && tailscaleV6.Contains(ipn.IP):
			v6 = ipn.IP.String()
		}
	}
	return v4, v6
}
