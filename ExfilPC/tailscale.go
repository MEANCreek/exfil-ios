package main

// Tailscale gives the phone a private route to the PC away from home.
//   - installed to <Program Files>\Tailscale, CLI tailscale.exe, service "Tailscale"
//   - latest MSIs listed at https://pkgs.tailscale.com/stable/?mode=json ("MSIs": {"amd64": ...})
//   - MSI property TS_UNATTENDEDMODE=always keeps it connected when nobody is signed in

import (
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

const tailscalePkgs = "https://pkgs.tailscale.com/stable/"

func tailscaleExe() string { return filepath.Join(sysProgramFiles(), "Tailscale", "tailscale.exe") }

func tailscaleInstalled() bool { return sysFileExists(tailscaleExe()) }

type tsStatus struct {
	BackendState   string `json:"BackendState"` // Running, NeedsLogin, NeedsMachineAuth, Stopped, Starting, NoState
	AuthURL        string `json:"AuthURL"`
	MagicDNSSuffix string `json:"MagicDNSSuffix"`
	Self           struct {
		HostName     string   `json:"HostName"`
		DNSName      string   `json:"DNSName"`
		TailscaleIPs []string `json:"TailscaleIPs"`
		Online       bool     `json:"Online"`
	} `json:"Self"`
	CurrentTailnet *struct {
		Name string `json:"Name"`
	} `json:"CurrentTailnet"`
	// Peer is keyed by node public key.
	Peer map[string]tsPeer `json:"Peer"`
}

// tsPeer is one other device on the tailnet, as `tailscale status --json` shows it.
type tsPeer struct {
	HostName string `json:"HostName"`
	DNSName  string `json:"DNSName"`
	OS       string `json:"OS"`
	// TailscaleIPs are the peer's own addresses, to tell which one is asking.
	TailscaleIPs []string `json:"TailscaleIPs"`
	// CurAddr is the ip:port of the direct path; empty while traffic goes through
	// a relay.
	CurAddr string `json:"CurAddr"`
	// Relay is the DERP region code (e.g. "nyc") the peer is homed on. With an
	// empty CurAddr, traffic is relayed through it.
	Relay string `json:"Relay"`
	// PeerRelay is set when traffic goes through a Tailscale peer relay (one of
	// the user's own devices) rather than DERP; that is a UDP path, not the slow
	// HTTPS fallback.
	PeerRelay string `json:"PeerRelay"`
	Active    bool   `json:"Active"`
	Online    bool   `json:"Online"`
}

// Name is the peer's MagicDNS short name, or its host name.
func (p tsPeer) Name() string {
	n := strings.TrimSuffix(p.DNSName, ".")
	if i := strings.IndexByte(n, '.'); i > 0 {
		return n[:i]
	}
	if p.HostName != "" {
		return p.HostName
	}
	return "a device"
}

// relayedPeers lists peers whose traffic right now goes through a DERP relay:
// active (sending traffic) with no direct address. Idle peers are skipped even
// when online, because Tailscale only finds a direct path once traffic flows,
// so an idle peer always has an empty CurAddr.
func (s *tsStatus) relayedPeers() []tsPeer {
	var out []tsPeer
	for _, p := range s.Peer {
		if p.Active && p.CurAddr == "" && p.PeerRelay == "" {
			out = append(out, p)
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name() < out[j].Name() })
	return out
}

// derpRegions names Tailscale's DERP regions by code (tailscale netcheck lists them).
var derpRegions = map[string]string{
	"nyc": "New York", "sfo": "San Francisco", "sea": "Seattle", "ord": "Chicago",
	"dfw": "Dallas", "den": "Denver", "lax": "Los Angeles", "mia": "Miami",
	"tor": "Toronto", "hnl": "Honolulu", "iad": "Ashburn", "atl": "Atlanta",
	"fra": "Frankfurt", "par": "Paris", "lhr": "London", "ams": "Amsterdam",
	"mad": "Madrid", "waw": "Warsaw", "sin": "Singapore", "tok": "Tokyo",
	"hkg": "Hong Kong", "syd": "Sydney", "blr": "Bangalore", "sao": "São Paulo",
	"jnb": "Johannesburg", "dbi": "Dubai", "nai": "Nairobi",
}

// derpRegionName turns "nyc" into "New York (nyc)"; unknown codes stay as they are.
func derpRegionName(code string) string {
	if code == "" {
		return "a Tailscale relay"
	}
	if n, ok := derpRegions[code]; ok {
		return n + " (" + code + ")"
	}
	return code
}

func (s *tsStatus) IPv4() string {
	for _, ip := range s.Self.TailscaleIPs {
		if strings.Count(ip, ".") == 3 {
			return ip
		}
	}
	return ""
}

// ShortName is the MagicDNS name without the tailnet suffix, e.g. "gaming-pc".
func (s *tsStatus) ShortName() string {
	n := strings.TrimSuffix(s.Self.DNSName, ".")
	if i := strings.IndexByte(n, '.'); i > 0 {
		return n[:i]
	}
	return s.Self.HostName
}

func tailscaleStatus() (*tsStatus, error) {
	out, err := sysRun(tailscaleExe(), "status", "--json")
	// `tailscale status` exits non-zero when logged out but still prints JSON.
	var st tsStatus
	if jerr := json.Unmarshal([]byte(jsonPart(out)), &st); jerr != nil {
		if err != nil {
			return nil, fmt.Errorf("%v: %s", err, strings.TrimSpace(out))
		}
		return nil, jerr
	}
	return &st, nil
}

// jsonPart drops any warning lines printed before the JSON object.
func jsonPart(s string) string {
	if i := strings.IndexByte(s, '{'); i >= 0 {
		return s[i:]
	}
	return s
}

func tailscaleInstall(logf func(string, ...any)) error {
	var idx struct {
		MSIs map[string]string `json:"MSIs"`
	}
	if err := getJSON(tailscalePkgs+"?mode=json", &idx); err != nil {
		return fmt.Errorf("couldn't find the latest Tailscale: %w", err)
	}
	arch := runtime.GOARCH
	if arch == "386" {
		arch = "x86"
	}
	name := idx.MSIs[arch]
	if name == "" {
		return fmt.Errorf("no Tailscale installer for %s", arch)
	}
	logf("Downloading %s", name)
	path, err := download(tailscalePkgs+name, name, logf)
	if err != nil {
		return err
	}
	logf("Installing Tailscale (this takes a minute)")
	if err := sysRunInstaller(path, "/qn", "/norestart", "TS_UNATTENDEDMODE=always"); err != nil {
		return err
	}
	for i := 0; i < 30 && !tailscaleInstalled(); i++ {
		time.Sleep(time.Second)
	}
	if !tailscaleInstalled() {
		return errors.New("Tailscale's installer finished but tailscale.exe isn't there")
	}
	return nil
}

// tailscaleLogin starts `tailscale up` and opens the sign-in page in the browser.
func tailscaleLogin(logf func(string, ...any)) error {
	if sysService("Tailscale").Exists && !sysService("Tailscale").Running {
		logf("Starting the Tailscale service")
		if err := sysStartService("Tailscale"); err != nil {
			logf("Couldn't start it: %v", err)
		}
	}
	if err := sysStartDetached(tailscaleExe(), "up", "--unattended"); err != nil {
		return err
	}
	logf("Waiting for Tailscale's sign-in link")
	for i := 0; i < 40; i++ {
		time.Sleep(500 * time.Millisecond)
		st, err := tailscaleStatus()
		if err != nil {
			continue
		}
		if st.BackendState == "Running" {
			logf("Tailscale is connected as %s", st.IPv4())
			return nil
		}
		if st.AuthURL != "" {
			logf("Opening the sign-in page in your browser. Sign in with the same account as on your phone.")
			sysOpenURL(st.AuthURL)
			return nil
		}
	}
	return errors.New("Tailscale didn't give a sign-in link. Open Tailscale from the system tray and choose Log in.")
}
