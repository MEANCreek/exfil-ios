// Exfil PC: one program that sets up a Windows gaming PC to stream to the Exfil
// iPhone app. It installs and configures Apollo, sets up Tailscale, checks the
// firewall, graphics driver and sleep settings, pairs the phone, repairs the
// 4:3 screen-shape problem, and shows whether the PC is ready to stream.
package main

import (
	"flag"
	"fmt"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"
)

var version = "0.1.0" // set with -ldflags "-X main.version=..."

var logMu sync.Mutex

func logLine(s string) {
	logMu.Lock()
	defer logMu.Unlock()
	_ = os.MkdirAll(sysDataDir(), 0o755)
	f, err := os.OpenFile(filepath.Join(sysDataDir(), "exfilpc.log"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	if err != nil {
		return
	}
	defer f.Close()
	fmt.Fprintf(f, "%s %s\n", time.Now().Format("2006-01-02 15:04:05"), s)
}

// startedAfterUpdate: this copy was started by the updater, so the loading
// screen says the update is finishing rather than just "starting".
var startedAfterUpdate bool

func main() {
	browser := flag.Bool("browser", false, "show the UI in the default browser instead of a window")
	tray := flag.Bool("tray", false, "start in the system tray without opening the window (used at sign-in)")
	updated := flag.Bool("updated", false, "started by the updater: wait for the old copy to exit")
	flag.Parse()
	startedAfterUpdate = *updated

	// One copy at a time: a second start just brings up the running one's window
	if !*browser && signalRunningCopy(!*tray, *updated) {
		return
	}

	loadSettings()
	logLine("Exfil PC " + version + " started")
	go sysCleanupOldExe()
	go func() { _ = repairApolloState(func(f string, a ...any) { logLine(fmt.Sprintf(f, a...)) }) }()
	startSpeedTest()
	app := newApp()
	go app.run()

	srv, ln, err := newServer(app)
	if err != nil {
		fatal("Couldn't start: " + err.Error())
	}
	go func() { _ = http.Serve(ln, srv.handler()) }()

	if *browser || !runUI(srv.url(), *tray, app) {
		// No WebView2 (or not Windows): use the browser and keep running.
		fmt.Println("Exfil PC is running at", srv.url())
		sysOpenURL(srv.url())
		select {}
	}
}
