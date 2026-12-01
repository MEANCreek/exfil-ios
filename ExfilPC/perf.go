package main

// Lowest latency: Windows settings that change how fast frames get rendered
// and encoded, and the network speed test the Exfil app calls to estimate how
// well a stream will run.

import (
	crand "crypto/rand"
	"errors"
	"fmt"
	"math/rand/v2"
	"net"
	"net/http"
	"strconv"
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
}

func readLatencyFacts() latencyFacts {
	var f latencyFacts
	f.hags, f.hagsErr = sysHAGS()
	f.gameMode, f.gameErr = sysGameMode()
	f.powerGUID, f.powerName, f.powerErr = sysPowerScheme()
	f.speedRules, _ = sysFirewallRules(speedTestRuleName)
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
		hg.Detail = "Hardware-accelerated GPU scheduling lets the graphics card queue its own work, which cuts a little latency, and lets Apollo run NVIDIA's encoder at realtime priority. Needs a restart."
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
	return out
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
// No auth: it only ever sends random bytes. Nothing else is served on the port.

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
	return st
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
		if err := srv.Serve(ln); err != nil && !errors.Is(err, http.ErrServerClosed) {
			speedTestMu.Lock()
			speedTestErr = err
			speedTestMu.Unlock()
		}
	}()
}
