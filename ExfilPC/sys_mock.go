//go:build !windows

package main

// A pretend Windows PC, so the UI and setup flow can be developed and previewed
// on a Mac: `go run . -browser`. It starts as a fresh PC with nothing installed;
// every action changes the pretend state the way the real one would.
// Set EXFIL_MOCK=ready to start fully set up with a phone streaming.

import (
	"bytes"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/jpeg"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

const isMock = true

var mock = struct {
	sync.Mutex
	root            string
	services        map[string]*ServiceInfo
	firewall        bool
	firewallBlock   bool // a "sunshine.exe" Block rule, as Windows makes when its prompt is cancelled
	tsRelayed       bool // the phone reaches the PC through a DERP relay
	sleepMin        int
	tsInstalled     bool
	tsState         string
	regCount        int
	vdisplay        bool
	clients         []ApolloClient
	sent            uint64
	secretsReversed bool
	hags            bool
	gameMode        bool
	power           string
	speedRule       bool
	adapterEEE      bool
}{services: map[string]*ServiceInfo{}, sleepMin: 30, tsState: "NeedsLogin", regCount: 7, gameMode: true, power: powerBalanced}

func init() {
	mock.root = filepath.Join(os.TempDir(), "exfilpc-mock")
	if os.Getenv("EXFIL_MOCK_KEEP") == "" {
		_ = os.RemoveAll(mock.root)
	}
	_ = os.MkdirAll(filepath.Join(mock.root, "Program Files"), 0o755)
	if os.Getenv("EXFIL_MOCK") == "ready" {
		mockInstallApollo()
		mock.services[apolloServiceName].Running = true
		mock.firewall, mock.sleepMin, mock.tsInstalled, mock.tsState = true, 0, true, "Running"
		mock.hags, mock.power, mock.speedRule = true, powerHigh, true
		_ = os.MkdirAll(filepath.Dir(tailscaleExe()), 0o755)
		_ = os.WriteFile(tailscaleExe(), []byte("pretend"), 0o755)
		_ = os.WriteFile(apolloStatePath(), []byte(`{"username":"exfil","password":"demo-password"}`), 0o644)
		gpus, _ := sysGPUs()
		_ = os.WriteFile(apolloConfPath(), []byte(mergeConf("", desiredConf(profiles[0], gpus))), 0o644)
		settings.ApolloUser = "exfil"
		blob, _ := sysProtect([]byte("demo-password"))
		settings.ApolloPassword = base64.StdEncoding.EncodeToString(blob)
		_ = os.MkdirAll(sysDataDir(), 0o755)
		b, _ := json.Marshal(settings)
		_ = os.WriteFile(settingsPath(), b, 0o600)
		mock.clients = []ApolloClient{{Name: "iPhone Duo", UUID: "c1", Connected: true, Perm: apolloPermAll}}
	}
	// EXFIL_MOCK_FWBLOCK=1 adds Windows' "sunshine.exe" Block rules; EXFIL_MOCK_RELAY=1
	// makes the phone's Tailscale traffic go through a DERP relay.
	mock.firewallBlock = os.Getenv("EXFIL_MOCK_FWBLOCK") != ""
	mock.tsRelayed = os.Getenv("EXFIL_MOCK_RELAY") != ""
	mock.adapterEEE = os.Getenv("EXFIL_MOCK") != "ready"
}

func mockDelay(d time.Duration) { time.Sleep(d) }

func mockInstallApollo() {
	_ = os.MkdirAll(apolloConfDir(), 0o755)
	_ = os.MkdirAll(filepath.Join(apolloDir(), "drivers", "sudovda"), 0o755)
	_ = os.WriteFile(apolloExe(), []byte("pretend"), 0o755)
	_ = os.WriteFile(filepath.Join(apolloDir(), "drivers", "sudovda", "install.bat"), []byte("rem"), 0o644)
	if _, err := os.Stat(apolloConfPath()); err != nil {
		_ = os.WriteFile(apolloConfPath(), []byte("# Apollo config\nsunshine_name = GAMING-PC\n"), 0o644)
	}
	mock.services[apolloServiceName] = &ServiceInfo{Exists: true}
	mock.vdisplay = true
}

func sysComputerName() string   { return "GAMING-PC" }
func sysWindowsVersion() string { return "Windows 11 Pro 24H2 (pretend)" }
func sysIsAdmin() bool          { return true }
func sysExePath() string        { p, _ := os.Executable(); return p }
func sysProgramFiles() string   { return filepath.Join(mock.root, "Program Files") }
func sysDataDir() string        { return filepath.Join(mock.root, "ProgramData", "Exfil PC") }

func sysGPUs() ([]GPU, error) {
	mockDelay(300 * time.Millisecond)
	return []GPU{
		{Name: "NVIDIA GeForce RTX 4070", DriverVersion: "32.0.15.6614", DriverDate: time.Now().AddDate(0, -3, 0).Format("2006-01-02"), Vendor: "nvidia"},
		{Name: "SudoMaker Virtual Display Adapter", DriverVersion: "1.0", Vendor: "other"},
	}, nil
}

func sysService(name string) ServiceInfo {
	mock.Lock()
	defer mock.Unlock()
	if s := mock.services[name]; s != nil {
		return *s
	}
	return ServiceInfo{}
}

func sysStartService(name string) error {
	mockDelay(800 * time.Millisecond)
	mock.Lock()
	defer mock.Unlock()
	s := mock.services[name]
	if s == nil {
		return errors.New("The specified service does not exist as an installed service.")
	}
	s.Running = true
	return nil
}

func sysStopService(name string) error {
	mockDelay(500 * time.Millisecond)
	mock.Lock()
	defer mock.Unlock()
	if s := mock.services[name]; s != nil {
		s.Running = false
	}
	return nil
}

func sysFileExists(path string) bool { _, err := os.Stat(path); return err == nil }

func sysRun(exe string, args ...string) (string, error) {
	base := strings.ToLower(filepath.Base(exe))
	switch {
	case strings.HasSuffix(base, "tailscale.exe"):
		mock.Lock()
		defer mock.Unlock()
		phone := map[string]any{"HostName": "iPhone", "DNSName": "iphone-duo.tail1234.ts.net.", "OS": "iOS",
			"Relay": "nyc", "Online": true, "Active": true, "CurAddr": "203.0.113.9:41641"}
		if mock.tsRelayed {
			phone["CurAddr"] = ""
		}
		st := map[string]any{"BackendState": mock.tsState, "Self": map[string]any{
			"HostName": "GAMING-PC", "DNSName": "gaming-pc.tail1234.ts.net.", "TailscaleIPs": []string{"100.101.42.7", "fd7a:115c:a1e0::1"}},
			"Peer": map[string]any{"nodekey:abc": phone}}
		b, _ := json.Marshal(st)
		return string(b), nil
	case base == "sunshine.exe":
		return "", nil
	case base == "sc":
		return "[SC] ChangeServiceConfig SUCCESS", nil
	case base == "cmd.exe":
		mockDelay(time.Second)
		mock.Lock()
		mock.vdisplay = true
		mock.Unlock()
		return "Driver installed", nil
	}
	return "", nil
}

func sysPowerShell(script string) (string, error) { return "", nil }

func mockRule(name, id, action, proto, program string) FirewallRule {
	return FirewallRule{Name: name, ID: id, Enabled: true, Inbound: true, Allow: action == "Allow",
		Action: action, Protocol: proto, Program: program}
}

func sysFirewallRules(name, program string) ([]FirewallRule, error) {
	mockDelay(200 * time.Millisecond)
	mock.Lock()
	defer mock.Unlock()
	if name == speedTestRuleName {
		if !mock.speedRule {
			return nil, nil
		}
		return []FirewallRule{mockRule(name, "{s1}", "Allow", "TCP", "Any"), mockRule(name, "{s2}", "Allow", "TCP", "Any")}, nil
	}
	var out []FirewallRule
	if mock.firewall {
		out = append(out, mockRule("Apollo", "{a1}", "Allow", "TCP", apolloExe()), mockRule("Apollo", "{a2}", "Allow", "UDP", apolloExe()))
	}
	if mock.firewallBlock && program != "" {
		out = append(out, mockRule("sunshine.exe", "TCP Query User{b1}", "Block", "TCP", program),
			mockRule("sunshine.exe", "UDP Query User{b2}", "Block", "UDP", program))
	}
	return out, nil
}

func sysRemoveFirewallRules(ids []string) error {
	mockDelay(300 * time.Millisecond)
	mock.Lock()
	defer mock.Unlock()
	for _, id := range ids {
		if strings.Contains(id, "Query User") {
			mock.firewallBlock = false
		} else {
			mock.firewall = false
		}
	}
	return nil
}

func sysAddFirewallRules(name, program string) error {
	mockDelay(600 * time.Millisecond)
	mock.Lock()
	mock.firewall = true
	mock.Unlock()
	return nil
}

func sysRegistrySubkeyCount(string) (int, error) {
	mock.Lock()
	defer mock.Unlock()
	return mock.regCount / 3, nil
}
func sysRegistryExport(_, file string) error {
	return os.WriteFile(file, []byte("Windows Registry Editor Version 5.00\n"), 0o644)
}
func sysRegistryClearSubkeys(string) error {
	mockDelay(400 * time.Millisecond)
	mock.Lock()
	mock.regCount = 0
	mock.Unlock()
	return nil
}
func sysKillProcess(string) {}

func sysOpenURL(url string) {
	if strings.HasPrefix(url, "http://127.0.0.1") && os.Getenv("EXFIL_NO_OPEN") == "" {
		_ = exec.Command("open", url).Start()
		return
	}
	logLine("(pretend) open " + url)
}

func sysDevicePresent(string) bool {
	mock.Lock()
	defer mock.Unlock()
	return mock.vdisplay
}

func sysSleepTimeoutAC() (int, error) {
	mock.Lock()
	defer mock.Unlock()
	return mock.sleepMin, nil
}

func sysSetSleepTimeoutAC(m int) error {
	mock.Lock()
	mock.sleepMin = m
	mock.Unlock()
	return nil
}

// Not encryption: the pretend PC just reverses the bytes so the round trip is exercised.
func sysProtect(b []byte) ([]byte, error)   { return reverse(b), nil }
func sysUnprotect(b []byte) ([]byte, error) { return reverse(b), nil }
func reverse(b []byte) []byte {
	out := make([]byte, len(b))
	for i := range b {
		out[len(b)-1-i] = b[i]
	}
	return out
}

func sysStreamCounters() StreamCounters {
	mock.Lock()
	defer mock.Unlock()
	mock.sent += uint64(4_200_000 + time.Now().UnixNano()%900_000) // ~17-20 Mbps over 2 s
	return StreamCounters{EncoderPercent: 18 + float64(time.Now().Unix()%7), SentBytes: mock.sent}
}

func sysInstallSelf() (string, error) {
	mockDelay(500 * time.Millisecond)
	return filepath.Join(sysProgramFiles(), "Exfil PC", "ExfilPC.exe"), nil
}

func sysRunInstaller(path string, args ...string) error {
	mockDelay(2 * time.Second)
	mock.Lock()
	defer mock.Unlock()
	if strings.HasSuffix(path, ".msi") {
		mock.tsInstalled = true
		_ = os.MkdirAll(filepath.Dir(tailscaleExe()), 0o755)
		_ = os.WriteFile(tailscaleExe(), []byte("pretend"), 0o755)
		return nil
	}
	mockInstallApollo()
	mock.services[apolloServiceName].Running = true
	mock.firewall = true // Apollo's installer adds the rules
	return nil
}

func sysStartDetached(exe string, args ...string) error {
	go func() {
		time.Sleep(1500 * time.Millisecond)
		mock.Lock()
		mock.tsState = "Running"
		mock.Unlock()
	}()
	return nil
}

func runUI(string, bool, *App) bool                 { return false }
func signalRunningCopy(show, afterUpdate bool) bool { return false }
func restartArgs() []string                         { return nil }

func fatal(msg string) {
	fmt.Fprintln(os.Stderr, msg)
	os.Exit(1)
}

// ---------------------------------------------------------------- pretend Apollo web API

func apolloTransport(*tls.Config) http.RoundTripper { return mockApollo{} }

type mockApollo struct{}

func (mockApollo) RoundTrip(r *http.Request) (*http.Response, error) {
	mock.Lock()
	running := mock.services[apolloServiceName] != nil && mock.services[apolloServiceName].Running
	mock.Unlock()
	if !running {
		return nil, errors.New("connection refused")
	}
	var body map[string]any
	if r.Body != nil {
		b, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(b, &body)
	}
	str := func(k string) string { s, _ := body[k].(string); return s }
	reply := func(code int, v any) (*http.Response, error) {
		b, _ := json.Marshal(v)
		h := http.Header{"Content-Type": {"application/json"}}
		return &http.Response{StatusCode: code, Status: fmt.Sprint(code), Header: h, Body: io.NopCloser(bytes.NewReader(b)), Request: r}, nil
	}
	state := func() map[string]string {
		m := map[string]string{}
		b, _ := os.ReadFile(apolloStatePath())
		_ = json.Unmarshal(b, &m)
		return m
	}
	switch r.URL.Path {
	case "/":
		return reply(200, map[string]any{})
	case "/api/password":
		if state()["username"] != "" {
			return reply(401, map[string]any{"error": "Unauthorized"})
		}
		b, _ := json.Marshal(map[string]string{"username": str("newUsername"), "password": str("newPassword")})
		_ = os.WriteFile(apolloStatePath(), b, 0o644)
		return reply(200, map[string]any{"status": true})
	case "/api/login":
		st := state()
		if st["username"] == "" || str("username") != st["username"] || str("password") != st["password"] {
			return reply(401, nil)
		}
		return reply(200, nil)
	case "/api/clients/list":
		mock.Lock()
		defer mock.Unlock()
		return reply(200, map[string]any{"named_certs": mock.clients, "status": true})
	case "/api/apps":
		return reply(200, map[string]any{"current_app": "a1", "apps": []map[string]string{{"name": "Desktop", "uuid": "a1"}}})
	case "/api/config":
		return reply(200, map[string]any{"vdisplayStatus": 0})
	case "/api/pin":
		if str("pin") == "0000" {
			return reply(200, map[string]any{"status": false})
		}
		mock.Lock()
		// Like Apollo: the first device gets everything, later ones list and view only
		perm := uint32(0x3 << 24)
		if len(mock.clients) == 0 {
			perm = apolloPermAll
		}
		mock.clients = append(mock.clients, ApolloClient{Name: str("name"), UUID: fmt.Sprint("c", len(mock.clients)+1), DisplayMode: "2853x2007x60", Perm: perm})
		mock.Unlock()
		return reply(200, map[string]any{"status": true})
	case "/api/clients/update":
		mock.Lock()
		for i := range mock.clients {
			if mock.clients[i].UUID == str("uuid") {
				mock.clients[i].DisplayMode = str("display_mode")
				if p, ok := body["perm"].(float64); ok {
					mock.clients[i].Perm = uint32(p) & apolloPermAll
				}
			}
		}
		mock.Unlock()
		return reply(200, map[string]any{"status": true})
	case "/api/clients/unpair":
		mock.Lock()
		var keep []ApolloClient
		for _, c := range mock.clients {
			if c.UUID != str("uuid") {
				keep = append(keep, c)
			}
		}
		mock.clients = keep
		mock.Unlock()
		return reply(200, map[string]any{"status": true})
	}
	return reply(404, map[string]any{"error": "Not Found"})
}

func sysReplaceSelfAndRestart(newExe string) error {
	mockDelay(time.Second)
	return errors.New("the pretend PC can't restart itself; on Windows Exfil PC would now restart as the new version")
}

func sysCleanupOldExe() {}

func sysAdapterPower() (AdapterPower, error) {
	mock.Lock()
	defer mock.Unlock()
	ap := AdapterPower{Name: "Ethernet", Desc: "Realtek PCIe 2.5GbE Family Controller (pretend)", WifiPowerSave: -1}
	if mock.adapterEEE {
		ap.EEE = []AdapterProperty{{"*EEE", "Energy-Efficient Ethernet"}, {"EnableGreenEthernet", "Green Ethernet"}}
	}
	return ap, nil
}

func sysFixAdapterPower(AdapterPower) error {
	mockDelay(800 * time.Millisecond)
	mock.Lock()
	mock.adapterEEE = false
	mock.Unlock()
	return nil
}

func sysHAGS() (bool, error) {
	mock.Lock()
	defer mock.Unlock()
	return mock.hags, nil
}

func sysSetHAGS(on bool) error {
	mockDelay(300 * time.Millisecond)
	mock.Lock()
	mock.hags = on
	mock.Unlock()
	return nil
}

func sysGameMode() (bool, error) {
	mock.Lock()
	defer mock.Unlock()
	return mock.gameMode, nil
}

func sysSetGameMode(on bool) error {
	mock.Lock()
	mock.gameMode = on
	mock.Unlock()
	return nil
}

func sysPowerScheme() (string, string, error) {
	mock.Lock()
	defer mock.Unlock()
	if mock.power == powerHigh {
		return powerHigh, "High performance", nil
	}
	return mock.power, "Balanced", nil
}

func sysSetPowerScheme(guid string) error {
	mockDelay(300 * time.Millisecond)
	mock.Lock()
	mock.power = guid
	mock.Unlock()
	return nil
}

func sysAddPortRule(name string, port int) error {
	mockDelay(300 * time.Millisecond)
	mock.Lock()
	mock.speedRule = true
	mock.Unlock()
	return nil
}

func sysRelaunchElevated() error {
	return errors.New("the pretend PC is already running as administrator")
}

// ---------------------------------------------------------------- games

// A pretend Steam library (two games and a runtime that's skipped), one Epic
// game and the BSG Launcher with Tarkov, built on first use.
func mockGamesRoot() string {
	root := filepath.Join(mock.root, "Games")
	if sysFileExists(root) {
		return root
	}
	steam := filepath.Join(root, "Steam")
	lib2 := filepath.Join(root, "SteamLibrary")
	_ = os.MkdirAll(filepath.Join(steam, "steamapps"), 0o755)
	_ = os.MkdirAll(filepath.Join(lib2, "steamapps"), 0o755)
	_ = os.WriteFile(filepath.Join(steam, "steamapps", "libraryfolders.vdf"), []byte(fmt.Sprintf(
		"\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"%s\"\n\t}\n\t\"1\"\n\t{\n\t\t\"path\"\t\t\"%s\"\n\t}\n}\n",
		strings.ReplaceAll(steam, `\`, `\\`), strings.ReplaceAll(lib2, `\`, `\\`))), 0o644)
	acf := func(dir, id, name string) {
		_ = os.WriteFile(filepath.Join(dir, "steamapps", "appmanifest_"+id+".acf"), []byte(fmt.Sprintf(
			"\"AppState\"\n{\n\t\"appid\"\t\t\"%s\"\n\t\"name\"\t\t\"%s\"\n\t\"installdir\"\t\t\"x\"\n}\n", id, name)), 0o644)
	}
	acf(steam, "1086940", "Baldur's Gate 3")
	acf(lib2, "2440510", "Forza Motorsport")
	acf(steam, "228980", "Steamworks Common Redistributables")
	// A tiny cover for Baldur's Gate 3
	cache := filepath.Join(steam, "appcache", "librarycache", "1086940")
	_ = os.MkdirAll(cache, 0o755)
	_ = os.WriteFile(filepath.Join(cache, "library_600x900.jpg"), mockJPEG(), 0o644)

	epic := filepath.Join(root, "EpicManifests")
	_ = os.MkdirAll(epic, 0o755)
	_ = os.WriteFile(filepath.Join(epic, "A1.item"), []byte(`{"DisplayName":"Fortnite","AppName":"Fortnite","CatalogNamespace":"fn","CatalogItemId":"4fe75bbc","AppCategories":["public","games","applications"]}`), 0o644)

	bsg := filepath.Join(root, "Battlestate Games", "BsgLauncher")
	_ = os.MkdirAll(bsg, 0o755)
	_ = os.WriteFile(filepath.Join(bsg, "BsgLauncher.exe"), []byte("pretend"), 0o644)
	return root
}

func mockJPEG() []byte {
	img := image.NewRGBA(image.Rect(0, 0, 60, 90))
	for y := 0; y < 90; y++ {
		for x := 0; x < 60; x++ {
			img.Set(x, y, color.RGBA{uint8(120 + y), 70, 40, 255})
		}
	}
	var buf bytes.Buffer
	_ = jpeg.Encode(&buf, img, nil)
	return buf.Bytes()
}

func sysSteamPath() string       { return filepath.Join(mockGamesRoot(), "Steam") }
func sysEpicManifestDir() string { return filepath.Join(mockGamesRoot(), "EpicManifests") }
func sysInstalledApps() []InstalledApp {
	root := mockGamesRoot()
	return []InstalledApp{
		{Name: "BsgLauncher", Location: filepath.Join(root, "Battlestate Games", "BsgLauncher")},
		{Name: "EscapeFromTarkov", Location: filepath.Join(root, "Battlestate Games", "EFT")},
		{Name: "Google Chrome"},
	}
}

// EXFIL_MOCK_MIXER=1 adds a BEACN mixer.
func sysAudioDevices() ([]AudioDevice, error) {
	if os.Getenv("EXFIL_MOCK_MIXER") != "" {
		return beacnPC, nil
	}
	return []AudioDevice{
		{ID: "{0.0.0.00000000}.{11111111-1111-1111-1111-111111111111}", Name: "Speakers (Realtek(R) Audio)"},
		{ID: "{0.0.0.00000000}.{22222222-2222-2222-2222-222222222222}", Name: "Headphones (USB Audio)"},
		{ID: "{0.0.0.00000000}.{33333333-3333-3333-3333-333333333333}", Name: "Speakers (Steam Streaming Speakers)"},
		{ID: "{0.0.1.00000000}.{44444444-4444-4444-4444-444444444444}", Name: "Microphone (USB Audio)", Input: true},
	}, nil
}

var mockDefaultOutput = "{0.0.0.00000000}.{aaaa}"

func sysDefaultOutput() (string, error)   { return mockDefaultOutput, nil }
func sysSetDefaultOutput(id string) error { mockDefaultOutput = id; return nil }

func sysRelaySound(choices []soundChoice, direct string, stop func() bool) error {
	return errNotDefault
}

// sysExeIcon on the pretend PC: a stand-in round icon, so the made-up tile
// art can be checked on a Mac.
func sysExeIcon(path string) (image.Image, error) {
	img := image.NewNRGBA(image.Rect(0, 0, 256, 256))
	for y := 0; y < 256; y++ {
		for x := 0; x < 256; x++ {
			dx, dy := float64(x)-127.5, float64(y)-127.5
			if dx*dx+dy*dy <= 120*120 {
				img.Set(x, y, color.NRGBA{0x78, 0xff, 0x6e, 0xff})
			}
		}
	}
	return img, nil
}

func sysFontPaths() []string {
	return []string{"/System/Library/Fonts/Supplemental/DIN Condensed Bold.ttf", "/System/Library/Fonts/Supplemental/Arial Bold.ttf"}
}

// beacnPC is a PC with a BEACN mixer, for the preview and the tests. The names
// follow BEACN's support pages and a real Studio's "Headphones (BEACN Studio)";
// the suffix is a guess for LDM Relay.
var beacnPC = []AudioDevice{
	{ID: "{0.0.0.00000000}.{aaaa}", Name: "System (BEACN Studio)"},
	{ID: "{0.0.0.00000000}.{bbbb}", Name: "Game (BEACN Studio)"},
	{ID: "{0.0.0.00000000}.{ffff}", Name: "Mic Relay (Do Not Use) (BEACN Studio)"},
	{ID: "{0.0.0.00000000}.{cccc}", Name: "Speakers (Steam Streaming Speakers)"},
	{ID: "{0.0.1.00000000}.{dddd}", Name: "LDM Relay (Do Not Use) (BEACN Studio)", Input: true},
	{ID: "{0.0.0.00000000}.{9999}", Name: "Headphones (BEACN Studio)"},
	{ID: "{0.0.1.00000000}.{eeee}", Name: "Microphone (Steam Streaming Microphone)", Input: true},
}
