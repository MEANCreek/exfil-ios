package main

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"
)

// ---------------------------------------------------------------- what the UI receives

type Action struct {
	ID      string `json:"id"`
	Label   string `json:"label"`
	Primary bool   `json:"primary,omitempty"`
	Confirm string `json:"confirm,omitempty"` // ask before running
	Form    string `json:"form,omitempty"`    // open a form instead of running
}

// Check states: ok, todo (needed, not done), fail (broken), warn (recommended), wait (blocked by an earlier step)
type Check struct {
	ID      string   `json:"id"`
	Group   string   `json:"group"`
	Title   string   `json:"title"`
	State   string   `json:"state"`
	Summary string   `json:"summary"`
	Detail  string   `json:"detail,omitempty"`
	Actions []Action `json:"actions,omitempty"`
}

type Device struct {
	Name        string `json:"name"`
	UUID        string `json:"uuid"`
	Connected   bool   `json:"connected"`
	DisplayMode string `json:"displayMode,omitempty"`
	ModeOK      bool   `json:"modeOK"`
	FullControl bool   `json:"fullControl"`
}

type Stream struct {
	Active         bool    `json:"active"`
	Device         string  `json:"device,omitempty"`
	App            string  `json:"app,omitempty"`
	EncoderPercent float64 `json:"encoderPercent"`
	Mbps           float64 `json:"mbps"`
	Since          string  `json:"since,omitempty"`
}

type Job struct {
	ID      string    `json:"id"`
	Title   string    `json:"title"`
	Running bool      `json:"running"`
	Log     []string  `json:"log"`
	Error   string    `json:"error,omitempty"`
	Started time.Time `json:"started"`
}

type PCInfo struct {
	Name           string   `json:"name"`
	Windows        string   `json:"windows"`
	LAN            []string `json:"lan"`
	TailscaleIP    string   `json:"tailscaleIP,omitempty"`
	TailscaleName  string   `json:"tailscaleName,omitempty"`
	TailscaleState string   `json:"tailscaleState,omitempty"`
	TailscaleRelay string   `json:"tailscaleRelay,omitempty"` // set when a device's traffic goes through a DERP relay
	GPU            string   `json:"gpu,omitempty"`
}

type Status struct {
	PC            PCInfo        `json:"pc"`
	Ready         bool          `json:"ready"`
	Headline      string        `json:"headline"`
	Subline       string        `json:"subline"`
	Checks        []Check       `json:"checks"`
	Devices       []Device      `json:"devices"`
	CanPair       bool          `json:"canPair"`
	Stream        Stream        `json:"stream"`
	PendingGames  []string      `json:"pendingGames,omitempty"` // game ids waiting for the stream to end
	PendingArt    bool          `json:"pendingArt,omitempty"`   // tile pictures waiting for the stream to end
	Job           *Job          `json:"job,omitempty"`
	Profiles      []Profile     `json:"profiles"`
	Profile       string        `json:"profile"`
	AudioSources  []AudioDevice `json:"audioSources"`
	AudioSource   string        `json:"audioSource"`            // Settings.StreamSound
	AudioLabel    string        `json:"audioLabel"`             // what that comes to on this PC
	AudioMixer    string        `json:"audioMixer,omitempty"`   // the mixer found, whatever is picked
	AudioOn       bool          `json:"audioOn,omitempty"`      // a mixer or picked device is sent along
	AudioMissing  bool          `json:"audioMissing,omitempty"` // the picked device isn't switched on
	AudioRelay    string        `json:"audioRelay,omitempty"`   // during a stream: heard, quiet, off or what went wrong
	AudioDirect   bool          `json:"audioDirect,omitempty"`  // Apollo records it itself, so the PC plays it too
	AudioOffer    string        `json:"audioOffer,omitempty"`   // what the phone is asking about switching to
	FullCtl       bool          `json:"fullControlNew"`         // "Give new devices full control"
	TermsVersion  int           `json:"termsVersion"`           // current terms of use
	TermsAccepted int           `json:"termsAccepted"`          // version agreed to, 0 if none
	Installed     bool          `json:"installed"`
	Mock          bool          `json:"mock"`
	Version       string        `json:"version"`
	Update        *UpdateInfo   `json:"update,omitempty"`
	Updated       time.Time     `json:"updated"`
	// Loaded is false until the first look over the PC finishes; until then the
	// window shows a loading screen instead of checks that aren't real yet.
	Loaded      bool `json:"loaded"`
	JustUpdated bool `json:"justUpdated"` // started by the updater
}

// ---------------------------------------------------------------- the app

type App struct {
	autoSoundTried map[string]bool // outputs Apollo was set up for this run, once each (guarded by mu)
	api            *apolloAPI

	mu     sync.Mutex
	status Status
	job    *Job
	update *UpdateInfo

	// Slow facts (PowerShell) are cached and refreshed less often.
	slowMu      sync.Mutex
	gpus        []GPU
	gpuErr      error
	firewall    []FirewallRule
	firewallErr error
	vdisplayPnP bool
	sleepMin    int
	sleepErr    error
	regCount    int
	latency     latencyFacts
	slowAt      time.Time
	hagsRestart bool // turned GPU scheduling on; Windows applies it at the next start

	// Stream sampling
	lastSent   uint64
	lastSentAt time.Time
	streamFrom time.Time
	counters   StreamCounters
	mbps       float64

	kick chan struct{}

	// Game tiles picked during a stream: id -> add (true) or remove (false).
	// Applied once the stream has ended, because Apollo has to restart.
	pendingGames  map[string]bool
	streamEndedAt time.Time

	// Tile pictures to make once no phone is streaming: artPending is set by
	// the Update pictures button during a stream (artRedo: remake them all)
	// and, once per run, when a tile Exfil PC made has no picture yet.
	artPending, artRedo, artChecked bool
}

func newApp() *App {
	a := &App{api: newApolloAPI(), kick: make(chan struct{}, 1)}
	a.status = Status{Version: version, JustUpdated: startedAfterUpdate}
	if u, p := loadApolloCreds(); u != "" {
		a.api.setCreds(u, p)
	}
	return a
}

func (a *App) run() {
	a.refreshSlow()
	a.refresh()
	go a.sampler()
	go a.soundRelay()
	go a.updateLoop()
	t := time.NewTicker(3 * time.Second)
	for {
		select {
		case <-t.C:
		case <-a.kick:
		}
		// The slow facts start PowerShell, WMI and firewall scans, which cost the
		// PC a hitch each time: while a stream runs, read them only when asked
		// (a button, a fix), not on the 30 s timer.
		a.mu.Lock()
		streaming := a.status.Stream.Active
		a.mu.Unlock()
		a.slowMu.Lock()
		due := a.slowAt.IsZero() || (!streaming && time.Since(a.slowAt) > 30*time.Second)
		a.slowMu.Unlock()
		if due {
			a.refreshSlow()
		}
		a.refresh()
		a.autoSound()
	}
}

// poke asks for a refresh soon; slow=true also re-reads the slow facts.
func (a *App) poke(slow bool) {
	if slow {
		a.slowMu.Lock()
		a.slowAt = time.Time{}
		a.slowMu.Unlock()
	}
	select {
	case a.kick <- struct{}{}:
	default:
	}
}

func (a *App) refreshSlow() {
	gpus, gerr := sysGPUs()
	fw, ferr := sysFirewallRules("Apollo", apolloExe())
	vd := sysDevicePresent("SudoVDA") || sysDevicePresent("SudoMaker")
	sm, serr := sysSleepTimeoutAC()
	lat := readLatencyFacts()
	rc := 0
	for _, k := range displayCacheKeys {
		n, _ := sysRegistrySubkeyCount(k)
		rc += n
	}
	a.slowMu.Lock()
	a.gpus, a.gpuErr, a.firewall, a.firewallErr = gpus, gerr, fw, ferr
	a.vdisplayPnP, a.sleepMin, a.sleepErr, a.regCount = vd, sm, serr, rc
	a.latency = lat
	pcWireless.Store(lat.adapterErr == nil && lat.adapter.Wireless)
	a.slowAt = time.Now()
	a.slowMu.Unlock()
}

func (a *App) sampler() {
	for {
		time.Sleep(2 * time.Second)
		a.mu.Lock()
		active := a.status.Stream.Active
		a.mu.Unlock()
		if !active {
			a.mu.Lock()
			a.lastSent = 0
			a.mu.Unlock()
			continue
		}
		c := sysStreamCounters()
		now := time.Now()
		a.mu.Lock()
		if a.lastSent > 0 && c.SentBytes >= a.lastSent {
			if secs := now.Sub(a.lastSentAt).Seconds(); secs > 0 {
				a.mbps = float64(c.SentBytes-a.lastSent) * 8 / secs / 1e6
			}
		}
		a.mu.Unlock()
		a.mu.Lock()
		a.lastSent, a.lastSentAt, a.counters = c.SentBytes, now, c
		a.mu.Unlock()
	}
}

func (a *App) Status() Status {
	a.mu.Lock()
	defer a.mu.Unlock()
	s := a.status
	if a.job != nil {
		j := *a.job
		j.Log = append([]string(nil), a.job.Log...)
		s.Job = &j
	}
	return s
}

// ---------------------------------------------------------------- building the status

var displayCacheKeys = []string{
	`SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Configuration`,
	`SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Connectivity`,
	`SYSTEM\CurrentControlSet\Control\GraphicsDrivers\ScaleFactors`,
}

func (a *App) refresh() {
	a.slowMu.Lock()
	gpus, gpuErr, fw, vdPnP, sleepMin, sleepErr, regCount := a.gpus, a.gpuErr, a.firewall, a.vdisplayPnP, a.sleepMin, a.sleepErr, a.regCount
	lat := a.latency
	a.slowMu.Unlock()
	latChecks := a.latencyChecks(lat) // GPU scheduling, Game Mode, power plan, speed test

	st := Status{Profiles: profiles, Profile: getSettings().Profile, FullCtl: !getSettings().LimitNewDevices, Mock: isMock, Version: version, Updated: time.Now()}
	st.TermsVersion, st.TermsAccepted = termsVersion(), getSettings().TermsAccepted
	st.PC = PCInfo{Name: sysComputerName(), Windows: sysWindowsVersion(), LAN: lanAddresses()}
	installed := apolloInstalled()
	svc := sysService(apolloServiceName)
	sunshine := sysService(sunshineServiceName)
	web := installed && svc.Running && a.api.webReachable()
	hasLogin := installed && apolloHasLogin()

	// Apollo login and the data behind it
	var clients []ApolloClient
	var clientsErr error
	loginOK := false
	if web && hasLogin && a.api.hasCreds() {
		clients, clientsErr = a.api.clients()
		loginOK = clientsErr == nil
		if loginOK {
			clients = a.grantFullControl(clients)
		}
	}
	var apps apolloApps
	if loginOK {
		apps, _ = a.api.apps()
	}

	add := func(c Check) { st.Checks = append(st.Checks, c) }

	// 1. This PC
	pc := Check{ID: "pc", Group: "PC", Title: "This PC", State: "ok", Summary: st.PC.Windows}
	if !sysIsAdmin() {
		pc.State, pc.Summary = "fail", "Exfil PC needs administrator rights"
		pc.Detail = "Installing Apollo and Tailscale, the firewall and Windows settings all need them. Exfil PC reopens and Windows asks you to allow it."
		pc.Actions = []Action{{ID: "self.elevate", Label: "Restart as administrator", Primary: true}}
	}
	add(pc)

	// 2. Graphics
	add(gpuCheck(gpus, gpuErr, &st.PC))
	for _, c := range latChecks[:3] {
		add(c)
	}

	// 3. Apollo installed
	ap := Check{ID: "apollo", Group: "Streaming host", Title: "Apollo streaming host"}
	switch {
	case installed && sunshine.Exists && sunshine.Running:
		ap.State, ap.Summary = "fail", "Sunshine is also running and is using Apollo's ports"
		ap.Detail = "Apollo and Sunshine can't both run. Turn Sunshine off; you can uninstall it later in Settings → Apps."
		ap.Actions = []Action{{ID: "sunshine.stop", Label: "Turn off Sunshine", Primary: true}}
	case installed:
		ap.State, ap.Summary = "ok", "Installed in "+apolloDir()
	case sunshine.Exists:
		ap.State, ap.Summary = "todo", "Sunshine is installed, but not Apollo"
		ap.Detail = "Exfil works with Sunshine, but Apollo makes a screen sized for your phone, which keeps the picture 16:9. Installing Apollo turns Sunshine off."
		ap.Actions = []Action{{ID: "apollo.install", Label: "Install Apollo", Primary: true,
			Confirm: "Install Apollo and turn off Sunshine? Sunshine's paired devices won't carry over; you'll pair your phone again."}}
	default:
		ap.State, ap.Summary = "todo", "Not installed"
		ap.Detail = "Apollo is the free program that streams this PC to Exfil. Exfil PC downloads the latest version from Apollo's GitHub page and installs it, with its virtual display driver."
		ap.Actions = []Action{{ID: "apollo.install", Label: "Install Apollo", Primary: true}}
	}
	add(ap)

	// 4. Apollo running
	sv := Check{ID: "service", Group: "Streaming host", Title: "Apollo service"}
	switch {
	case !installed:
		sv.State, sv.Summary = "wait", "Install Apollo first"
	case !svc.Exists:
		sv.State, sv.Summary = "fail", "Apollo's service is missing"
		sv.Detail = "Reinstalling Apollo puts it back."
		sv.Actions = []Action{{ID: "apollo.install", Label: "Reinstall Apollo", Primary: true}}
	case !svc.Running:
		sv.State, sv.Summary = "fail", "Stopped"
		sv.Actions = []Action{{ID: "apollo.start", Label: "Start Apollo", Primary: true}}
	case !web:
		sv.State, sv.Summary = "warn", "Running, but not answering yet"
		sv.Detail = "It can take a few seconds after starting. If this stays, restart it."
		sv.Actions = []Action{{ID: "apollo.restart", Label: "Restart Apollo"}}
	default:
		sv.State, sv.Summary = "ok", "Running"
		sv.Actions = []Action{{ID: "apollo.restart", Label: "Restart"}, {ID: "open.apollo", Label: "Open Apollo's page"}}
	}
	add(sv)

	// 5. Apollo login (lets Exfil PC pair phones)
	lg := Check{ID: "login", Group: "Streaming host", Title: "Apollo login"}
	switch {
	case !web:
		lg.State, lg.Summary = "wait", "Waiting for Apollo"
	case !hasLogin:
		lg.State, lg.Summary = "todo", "Not created yet"
		lg.Detail = "Apollo's settings page needs a username and password. Exfil PC can create one and remember it for you, so you never have to type it."
		lg.Actions = []Action{{ID: "login.create", Label: "Create login", Primary: true}}
	case loginOK:
		u, _ := loadApolloCreds()
		lg.State, lg.Summary = "ok", "Signed in as "+u
		lg.Detail = "Exfil PC made this login and signs in for you, so there's no Apollo account to create. If Apollo's own page in your browser asks you to sign in, you can close it, or sign in with username " + u + " and the password from Show password."
		lg.Actions = []Action{{ID: "login.show", Label: "Show password", Form: "show-password"}, {ID: "open.apollo", Label: "Open Apollo's page"}}
	default:
		lg.State, lg.Summary = "todo", "Exfil PC needs your Apollo login"
		if errors.Is(clientsErr, errApolloAuth) {
			lg.Summary = "The saved login no longer works"
		}
		lg.Detail = "Type the username and password you made for Apollo's web page. If you've forgotten them, Reset makes a new login (paired phones stay paired)."
		lg.Actions = []Action{{ID: "login.form", Label: "Enter login", Primary: true, Form: "apollo-login"},
			{ID: "login.reset", Label: "Reset login", Confirm: "Replace Apollo's username and password with a new one that Exfil PC remembers? Apollo restarts, which ends any stream."}}
	}
	add(lg)

	// 6. Virtual display
	vd := Check{ID: "vdisplay", Group: "Streaming host", Title: "Virtual display"}
	vdStatus, vdKnown := 0, false
	if loginOK {
		vdStatus, vdKnown = a.api.vdisplayStatus()
	}
	switch {
	case !installed:
		vd.State, vd.Summary = "wait", "Comes with Apollo"
	case vdKnown && vdStatus == 0, !vdKnown && vdPnP:
		vd.State, vd.Summary = "ok", "SudoVDA driver ready"
		vd.Detail = "Each stream gets its own screen at the size Exfil asks for (16:9 in landscape), so games aren't squashed onto your monitor's shape."
	case vdKnown && vdStatus == -2:
		vd.State, vd.Summary = "fail", "Driver version doesn't match Apollo"
		vd.Detail = "Reinstall the driver that came with this Apollo."
		vd.Actions = []Action{{ID: "vdisplay.install", Label: "Reinstall driver", Primary: true}}
	default:
		vd.State, vd.Summary = "warn", "Driver not found"
		vd.Detail = "Without it, the stream uses your real monitor's shape and resolution."
		vd.Actions = []Action{{ID: "vdisplay.install", Label: "Install driver", Primary: true}}
	}
	add(vd)

	// 7. Exfil settings
	tn := Check{ID: "tuning", Group: "Streaming host", Title: "Exfil stream settings"}
	prof := profileByID(st.Profile)
	if !installed {
		tn.State, tn.Summary = "wait", "Install Apollo first"
	} else if diff := tuningDiff(readApolloConf(), desiredConf(prof, gpus)); len(diff) > 0 {
		tn.State, tn.Summary = "warn", fmt.Sprintf("%s profile not applied", prof.Title)
		tn.Detail = profileDetail(prof, gpus) + " Changes: " + strings.Join(diff, ", ") + "."
		tn.Actions = []Action{{ID: "tuning.apply", Label: "Apply", Primary: true}}
	} else {
		tn.State, tn.Summary = "ok", prof.Title+" profile"
		tn.Detail = profileDetail(prof, gpus)
	}
	add(tn)

	// 8. Firewall
	fwc := Check{ID: "firewall", Group: "Network", Title: "Windows Firewall"}
	if !installed {
		fwc.State, fwc.Summary = "wait", "Install Apollo first"
	} else if v := countRules(fw, apolloExe()); v.ok() {
		fwc.State, fwc.Summary = "ok", "Apollo is allowed in (TCP and UDP)"
	} else if len(v.Blocks) > 0 {
		fwc.State, fwc.Summary = "fail", fmt.Sprintf("Apollo is blocked by %d firewall rule%s", len(v.Blocks), plural(len(v.Blocks)))
		fwc.Detail = "A Block rule wins over Allow, so the phone can find the PC but can't connect (often from pressing Cancel on Windows' \"allow access?\" prompt). Blocking rules: " +
			ruleNames(v.Blocks) + ". The fix removes them and adds Apollo's two Allow rules again."
		fwc.Actions = []Action{{ID: "firewall.add", Label: "Remove block and allow Apollo", Primary: true}}
	} else {
		fwc.State, fwc.Summary = "todo", "Apollo isn't allowed through the firewall"
		if missing := v.missing(); len(missing) == 1 {
			fwc.Summary = "Apollo's " + missing[0] + " rule is missing"
		}
		fwc.Detail = "Without this, the phone can find the PC but can't connect: video and audio use UDP, pairing and control use TCP. Adds the same two rules Apollo's installer adds."
		fwc.Actions = []Action{{ID: "firewall.add", Label: "Allow Apollo", Primary: true}}
	}
	add(fwc)
	add(latChecks[3])
	add(latChecks[4]) // network adapter power saving

	// 9. Tailscale
	add(a.tailscaleCheck(&st.PC))

	// 10. Sleep
	sl := Check{ID: "sleep", Group: "Network", Title: "Stay awake"}
	switch {
	case sleepErr != nil:
		sl.State, sl.Summary = "warn", "Couldn't read the sleep setting"
	case sleepMin == 0:
		sl.State, sl.Summary = "ok", "Never sleeps when plugged in"
	default:
		sl.State, sl.Summary = "warn", fmt.Sprintf("Sleeps after %d minutes", sleepMin)
		sl.Detail = "A sleeping PC can't be reached from your phone. The screen can still turn off."
		sl.Actions = []Action{{ID: "sleep.fix", Label: "Keep awake", Primary: true}}
	}
	add(sl)

	// 11. Sound
	devs, devsErr := sysAudioDevices()
	set := getSettings()
	plan := set.soundPlan(devs)
	add(soundCheckFor(installed, devs, devsErr, plan))
	st.AudioSources, st.AudioSource = soundSources(devs), set.StreamSound
	st.AudioLabel, st.AudioMixer = plan.label(), findMixer(devs).Mixer
	st.AudioMissing = plan.Missing && devsErr == nil
	if target, ok := planTarget(plan, devs); ok {
		st.AudioOn, st.AudioDirect = true, !isSteamAudio(target)
		switch r := getRelay(); {
		case r.Err != "":
			st.AudioRelay = r.Err
		case r.Running && r.Heard:
			st.AudioRelay = "heard"
		case r.Running:
			st.AudioRelay = "quiet"
			if r.Offer != nil {
				st.AudioOffer = r.Offer.Name
			}
		default:
			st.AudioRelay = "off"
		}
	}

	// 12. Screen shape
	add(displayCheck(clients, loginOK, regCount))

	// 13. Phone pairing
	ph := Check{ID: "phone", Group: "Phone", Title: "Paired phone"}
	for _, c := range clients {
		st.Devices = append(st.Devices, Device{Name: c.Name, UUID: c.UUID, Connected: c.Connected,
			DisplayMode: c.DisplayMode, ModeOK: c.DisplayMode == "" || is16by9(c.DisplayMode),
			FullControl: c.Perm&apolloPermAll == apolloPermAll})
	}
	sort.SliceStable(st.Devices, func(i, j int) bool { return st.Devices[i].Connected && !st.Devices[j].Connected })
	st.CanPair = loginOK
	switch {
	case !loginOK:
		ph.State, ph.Summary = "wait", "Needs the Apollo login"
	case len(clients) == 0:
		ph.State, ph.Summary = "todo", "No phone paired yet"
		ph.Detail = "In Exfil on your phone, tap this PC. It shows a 4-digit PIN; type it in Pair a phone."
	default:
		names := make([]string, 0, len(clients))
		for _, c := range clients {
			names = append(names, c.Name)
		}
		ph.State, ph.Summary = "ok", strings.Join(names, ", ")
	}
	add(ph)

	// Live stream
	for _, d := range st.Devices {
		if d.Connected {
			st.Stream.Active, st.Stream.Device = true, d.Name
			break
		}
	}
	if st.Stream.Active {
		for _, ap := range apps.Apps {
			if ap.UUID != "" && ap.UUID == apps.CurrentApp {
				st.Stream.App = ap.Name
			}
		}
		a.mu.Lock()
		if a.streamFrom.IsZero() {
			a.streamFrom = time.Now()
		}
		st.Stream.Since = a.streamFrom.Format(time.RFC3339)
		st.Stream.EncoderPercent, st.Stream.Mbps = a.counters.EncoderPercent, a.mbps
		a.mu.Unlock()
	} else {
		a.mu.Lock()
		a.streamFrom, a.mbps = time.Time{}, 0
		a.counters = StreamCounters{EncoderPercent: -1}
		a.mu.Unlock()
	}

	// Headline
	st.Ready = true
	todo := 0
	for _, c := range st.Checks {
		if c.State == "fail" || c.State == "todo" || c.State == "wait" {
			st.Ready = false
		}
		if c.State == "fail" || c.State == "todo" || c.State == "wait" {
			todo++
		}
	}
	switch {
	case st.Stream.Active:
		st.Headline = "STREAMING"
		st.Subline = "To " + st.Stream.Device
		if st.Stream.App != "" {
			st.Subline += " · " + st.Stream.App
		}
	case st.Ready:
		st.Headline = "READY TO STREAM"
		st.Subline = "Open Exfil on your phone and tap " + st.PC.Name + "."
		if st.PC.TailscaleIP == "" {
			st.Subline += " Set up Tailscale to play away from home."
		}
	default:
		st.Headline = "SETUP NEEDED"
		st.Subline = fmt.Sprintf("%d step%s left. Press Set up this PC to do them in one go.", todo, plural(todo))
	}

	exe := strings.ToLower(filepath.Clean(sysExePath()))
	st.Installed = strings.HasPrefix(exe, strings.ToLower(filepath.Join(sysProgramFiles(), "Exfil PC")))

	a.mu.Lock()
	st.Update = a.update
	for id := range a.pendingGames {
		st.PendingGames = append(st.PendingGames, id)
	}
	sort.Strings(st.PendingGames)
	st.PendingArt = a.artPending
	if st.Stream.Active {
		a.streamEndedAt = time.Time{}
	} else if a.streamEndedAt.IsZero() {
		a.streamEndedAt = time.Now()
	}
	st.Loaded, st.JustUpdated = true, startedAfterUpdate
	a.status = st
	a.mu.Unlock()
	a.applyPendingGames()
	a.applyPendingArt()
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}

func profileDetail(p Profile, gpus []GPU) string {
	enc := "the graphics card's video encoder"
	if g := mainGPU(gpus); g != nil {
		switch g.Vendor {
		case "nvidia":
			enc = "NVENC at its lowest-latency preset"
		case "amd":
			enc = "AMD's AMF encoder"
		case "intel":
			enc = "Intel Quick Sync"
		}
	}
	return p.Detail + " Encodes with " + enc + "; HEVC (H.265) is offered to the phone, which uses about a third less data than H.264."
}

// gpuIntegrated reports graphics built into the CPU, such as the Radeon
// graphics in Ryzen 7000/9000 chips or Intel UHD/Iris, which sit next to
// the gaming card in Windows' list.
func gpuIntegrated(g GPU) bool {
	n := strings.ToLower(g.Name)
	switch g.Vendor {
	case "amd":
		// Discrete Radeon cards are named "Radeon RX …" or "Radeon Pro …";
		// the built-in ones are "AMD Radeon(TM) Graphics", "Radeon 780M Graphics", "Vega 8 Graphics".
		return !strings.Contains(n, " rx ") && !strings.Contains(n, "radeon pro") && !strings.Contains(n, "radeon vii")
	case "intel":
		return !strings.Contains(n, "arc")
	}
	return false
}

// mainGPU picks the card Apollo should encode on: a dedicated card over
// graphics built into the CPU, and NVIDIA first among dedicated cards.
func mainGPU(gpus []GPU) *GPU {
	score := func(g GPU) int {
		s := 0
		switch g.Vendor {
		case "nvidia":
			s = 3
		case "amd", "intel":
			s = 2
		default:
			return 0
		}
		if gpuIntegrated(g) {
			s -= 2
		}
		return s + 1
	}
	var best *GPU
	for i := range gpus {
		if sc := score(gpus[i]); sc > 0 && (best == nil || sc > score(*best)) {
			best = &gpus[i]
		}
	}
	return best
}

// fwVerdict is what the firewall says about Apollo's program.
type fwVerdict struct {
	AllowTCP bool           // an enabled inbound Allow rule covers TCP
	AllowUDP bool           // … and UDP
	Blocks   []FirewallRule // enabled inbound Block rules for the program (Block beats Allow)
}

func (v fwVerdict) ok() bool { return v.AllowTCP && v.AllowUDP && len(v.Blocks) == 0 }

func (v fwVerdict) missing() []string {
	var m []string
	if !v.AllowTCP {
		m = append(m, "TCP")
	}
	if !v.AllowUDP {
		m = append(m, "UDP")
	}
	return m
}

// countRules sorts the enabled inbound rules for program into allows by
// protocol and blocks.
func countRules(rules []FirewallRule, program string) fwVerdict {
	var v fwVerdict
	for _, r := range rules {
		if !r.Enabled || !r.Inbound || !strings.EqualFold(filepath.Clean(r.Program), filepath.Clean(program)) {
			continue
		}
		if strings.EqualFold(r.Action, "Block") || (r.Action == "" && !r.Allow) {
			v.Blocks = append(v.Blocks, r)
			continue
		}
		switch strings.ToUpper(r.Protocol) {
		case "TCP":
			v.AllowTCP = true
		case "UDP":
			v.AllowUDP = true
		case "ANY", "":
			v.AllowTCP, v.AllowUDP = true, true
		}
	}
	return v
}

// firewallFixIDs lists the rules the fix deletes before adding Apollo's two
// Allow rules: every inbound Block rule for program, and the existing rules
// named name for it (so the re-added pair doesn't pile up duplicates).
func firewallFixIDs(rules []FirewallRule, name, program string) []string {
	var ids []string
	for _, r := range rules {
		if r.ID == "" || !strings.EqualFold(filepath.Clean(r.Program), filepath.Clean(program)) {
			continue
		}
		block := r.Inbound && (strings.EqualFold(r.Action, "Block") || (r.Action == "" && !r.Allow))
		if block || strings.EqualFold(r.Name, name) {
			ids = append(ids, r.ID)
		}
	}
	return ids
}

func ruleNames(rules []FirewallRule) string {
	names := make([]string, 0, len(rules))
	for _, r := range rules {
		n := "\"" + r.Name + "\""
		if r.Protocol != "" && r.Protocol != "Any" {
			n += " (" + r.Protocol + ")"
		}
		names = append(names, n)
	}
	return strings.Join(names, ", ")
}

func gpuVendor(name string) string {
	n := strings.ToLower(name)
	switch {
	case strings.Contains(n, "nvidia") || strings.Contains(n, "geforce") || strings.Contains(n, "quadro") || strings.Contains(n, "rtx"):
		return "nvidia"
	case strings.Contains(n, "amd") || strings.Contains(n, "radeon"):
		return "amd"
	case strings.Contains(n, "intel") || strings.Contains(n, "arc "):
		return "intel"
	case strings.Contains(n, "microsoft basic") || strings.Contains(n, "remote"):
		return "microsoft"
	}
	return "other"
}

var driverURLs = map[string]string{
	"nvidia": "https://www.nvidia.com/en-us/software/nvidia-app/",
	"amd":    "https://www.amd.com/en/support/download/drivers.html",
	"intel":  "https://www.intel.com/content/www/us/en/support/detect.html",
}

func gpuCheck(gpus []GPU, err error, pc *PCInfo) Check {
	c := Check{ID: "gpu", Group: "PC", Title: "Graphics card"}
	main := mainGPU(gpus)
	switch {
	case err != nil:
		c.State, c.Summary = "warn", "Couldn't read the graphics card"
		c.Detail = err.Error()
		return c
	case main == nil:
		c.State, c.Summary = "fail", "No graphics driver found"
		c.Detail = "Windows is using a basic display driver, which can't encode video. Install your graphics card's driver."
		return c
	}
	pc.GPU = main.Name
	c.Summary = main.Name
	c.State = "ok"
	if t, perr := time.Parse("2006-01-02", main.DriverDate); perr == nil {
		age := time.Since(t)
		c.Detail = fmt.Sprintf("Driver %s from %s.", main.DriverVersion, t.Format("2 Jan 2006"))
		if age > 365*24*time.Hour {
			c.State = "warn"
			c.Summary = main.Name + " · driver over a year old"
			c.Detail += " Newer drivers fix streaming and encoder bugs."
			c.Actions = []Action{{ID: "gpu.driver", Label: "Get the latest driver"}}
		}
	}
	return c
}

func (a *App) tailscaleCheck(pc *PCInfo) Check {
	c := Check{ID: "tailscale", Group: "Network", Title: "Tailscale (play away from home)"}
	if !tailscaleInstalled() {
		c.State, c.Summary = "warn", "Not installed"
		c.Detail = "Tailscale is a free private network: your phone reaches this PC over mobile data or other Wi-Fi, with no router changes. Install it on the phone too and sign in with the same account."
		c.Actions = []Action{{ID: "ts.install", Label: "Install Tailscale", Primary: true}}
		return c
	}
	st, err := tailscaleStatus()
	if err != nil {
		c.State, c.Summary = "warn", "Installed, but not answering"
		c.Detail = err.Error()
		c.Actions = []Action{{ID: "ts.login", Label: "Turn on"}}
		return c
	}
	pc.TailscaleState = st.BackendState
	switch st.BackendState {
	case "Running":
		pc.TailscaleIP, pc.TailscaleName = st.IPv4(), st.ShortName()
		c.State, c.Summary = "ok", pc.TailscaleIP
		if pc.TailscaleName != "" {
			c.Summary += " · " + pc.TailscaleName
		}
		c.Detail = "Away from home, add this PC in Exfil by this address. Your phone needs Tailscale on and signed in to the same account."
		if w := relayWarning(st.relayedPeers()); w != "" {
			c.State = "warn"
			c.Summary += " · relayed"
			c.Detail = w + " " + c.Detail
			pc.TailscaleRelay = w
		}
	case "NeedsLogin", "NeedsMachineAuth":
		c.State, c.Summary = "warn", "Not signed in"
		c.Actions = []Action{{ID: "ts.login", Label: "Sign in", Primary: true}}
	default:
		c.State, c.Summary = "warn", "Off ("+st.BackendState+")"
		c.Actions = []Action{{ID: "ts.login", Label: "Turn on", Primary: true}}
	}
	return c
}

// relayWarning explains a DERP-relayed connection, or returns "" when none is.
func relayWarning(peers []tsPeer) string {
	if len(peers) == 0 {
		return ""
	}
	p := peers[0]
	who := p.Name()
	if len(peers) > 1 {
		who = fmt.Sprintf("%s and %d other device%s", who, len(peers)-1, plural(len(peers)-1))
	}
	return "Traffic with " + who + " is going through Tailscale's relay in " + derpRegionName(p.Relay) +
		" instead of straight to this PC, which adds lag and caps the speed. Usually the router is blocking UDP:" +
		" turn on UPnP or NAT-PMP on the router, or forward UDP port 41641 to this PC, and check no firewall blocks outgoing UDP." +
		" Some mobile networks always relay; try Wi-Fi to compare."
}

func displayCheck(clients []ApolloClient, loginOK bool, regCount int) Check {
	c := Check{ID: "display", Group: "Phone", Title: "Screen shape (16:9)"}
	repair := Action{ID: "display.repair", Label: "Repair stretched / 4:3 picture",
		Confirm: "This stops Apollo (ending any stream), backs up and clears the screen layouts Windows has remembered, then starts Apollo again. Your monitors may blink and windows may move. Continue?"}
	var bad []string
	for _, cl := range clients {
		if cl.DisplayMode != "" && !is16by9(cl.DisplayMode) {
			bad = append(bad, fmt.Sprintf("%s is fixed at %s", cl.Name, cl.DisplayMode))
			c.Actions = append(c.Actions, Action{ID: "display.clear:" + cl.UUID, Label: "Unfix " + cl.Name, Primary: true})
		}
	}
	switch {
	case len(bad) > 0:
		c.State, c.Summary = "warn", strings.Join(bad, "; ")
		c.Detail = "A fixed screen size on this PC overrides what Exfil asks for, which can squash the game to 4:3."
	case !loginOK:
		c.State, c.Summary = "ok", "Nothing to check yet"
	default:
		c.State, c.Summary = "ok", "Follows what Exfil asks for"
	}
	note := fmt.Sprintf(" Windows has %d remembered screen layout%s.", regCount, plural(regCount))
	c.Detail = strings.TrimSpace(c.Detail + " If the game still looks stretched or boxed in at 4:3, Windows has remembered an old screen shape: use Repair." + note)
	c.Actions = append(c.Actions, repair)
	return c
}

func lanAddresses() []string {
	var out []string
	ifs, _ := net.Interfaces()
	for _, ifc := range ifs {
		if ifc.Flags&net.FlagUp == 0 || ifc.Flags&net.FlagLoopback != 0 {
			continue
		}
		name := strings.ToLower(ifc.Name)
		if strings.Contains(name, "tailscale") || strings.Contains(name, "vethernet") || strings.Contains(name, "virtualbox") || strings.Contains(name, "vmware") {
			continue
		}
		addrs, _ := ifc.Addrs()
		for _, ad := range addrs {
			ipn, ok := ad.(*net.IPNet)
			if !ok || ipn.IP.To4() == nil || ipn.IP.IsLinkLocalUnicast() {
				continue
			}
			ip := ipn.IP.To4()
			if ip[0] == 100 && ip[1] >= 64 && ip[1] < 128 { // Tailscale's range
				continue
			}
			if ip.IsPrivate() {
				out = append(out, ip.String())
			}
		}
	}
	return out
}

func documentsDir() string {
	h, _ := os.UserHomeDir()
	return filepath.Join(h, "Documents")
}

// soundCheckFor: Apollo streams the PC's sound by recording a sound output. With
// none switched on (the monitor with the speakers is off, the headset is
// unplugged) the phone gets the picture and no sound, which looks random.
func soundCheckFor(installed bool, devs []AudioDevice, err error, plan soundPlan) Check {
	c := Check{ID: "sound", Group: "Streaming host", Title: "Sound"}
	outs := audioOutputs(devs)
	target, ready := planTarget(plan, devs)
	switch {
	case !installed:
		c.State, c.Summary = "wait", "Install Apollo first"
	case err != nil:
		c.State, c.Summary = "warn", "Couldn't read the PC's sound outputs"
	case len(outs) == 0:
		c.State, c.Summary = "fail", "No sound output is on"
		c.Detail = "Apollo records the PC's sound from a speaker, headset or monitor output. With none on, streams have a picture but no sound. " +
			"Leave one on (a monitor's speakers count only while the monitor is on), or add a virtual output such as Steam Streaming Speakers, which Steam installs with Remote Play."
		c.Actions = []Action{{ID: "open.sound", Label: "Open Sound settings", Primary: true}}
	case plan.Missing:
		c.State, c.Summary = "warn", "The sound device picked for streams isn't on"
		c.Detail = "The phone won't hear it until it's back. Switch it on, or pick another under Stream sound."
	case plan.on() && !ready:
		c.State, c.Summary = "warn", silentOutputName+" isn't on"
		c.Detail = "The sound of your mixer or picked device reaches the phone through it. Without it the phone only hears Windows' default output, and games may be silent. It comes with Steam: install Steam and restart the PC."
	case plan.on():
		c.State, c.Summary = "ok", plan.label()
		c.Detail = "The phone hears this, plus anything playing to Windows' default output. Change it under Stream sound."
		if !isSteamAudio(target) {
			c.Detail += " To hear it on the PC as well, choose Phone + PC in Exfil's sound menu."
		}
	default:
		c.State, c.Summary = "ok", outs[0].Name
		if len(outs) > 1 {
			c.Summary = fmt.Sprintf("%s and %d more", outs[0].Name, len(outs)-1)
		}
		c.Detail = "Apollo records the sound from the PC's default output. If it's a monitor's speakers, the sound stops when that monitor turns off."
	}
	return c
}
