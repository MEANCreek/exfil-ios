package main

// How a phone's traffic reaches this PC, for the lag report in the Exfil app
// (GET /exfil/link, see perf.go).

import (
	"net/netip"
	"sync"
	"sync/atomic"
	"time"
)

// PhoneLink is what /exfil/link returns.
type PhoneLink struct {
	Path     string `json:"path"`     // home, direct, relay, peer-relay, unknown
	Relay    string `json:"relay"`    // the DERP region when Path is relay
	Wireless bool   `json:"wireless"` // this PC's own network adapter is Wi-Fi
}

// pcWireless is kept from the slow facts, so answering a phone mid-stream never
// has to run PowerShell.
var pcWireless atomic.Bool

// linkStatus keeps the last `tailscale status` for 10 seconds, so repeated
// questions during a stream don't keep starting programs.
var linkStatus struct {
	sync.Mutex
	at  time.Time
	st  *tsStatus
	err error
}

func recentTailscaleStatus() (*tsStatus, error) {
	linkStatus.Lock()
	defer linkStatus.Unlock()
	if linkStatus.at.IsZero() || time.Since(linkStatus.at) > 10*time.Second {
		linkStatus.st, linkStatus.err = tailscaleStatus()
		linkStatus.at = time.Now()
	}
	return linkStatus.st, linkStatus.err
}

func phoneLink(remoteAddr string) PhoneLink {
	l := PhoneLink{Path: "unknown", Wireless: pcWireless.Load()}
	ap, err := netip.ParseAddrPort(remoteAddr)
	if err != nil {
		return l
	}
	ip := ap.Addr().Unmap().WithZone("")
	if std := ip.AsSlice(); !tailscaleV4.Contains(std) && !tailscaleV6.Contains(std) {
		if ip.IsPrivate() || ip.IsLinkLocalUnicast() {
			l.Path = "home"
		}
		return l
	}
	if st, err := recentTailscaleStatus(); err == nil {
		l.Path, l.Relay = st.pathTo(ip)
	}
	return l
}

// pathTo says how traffic with the peer at ip travels, and through which DERP
// region if it's relayed.
func (s *tsStatus) pathTo(ip netip.Addr) (path, relay string) {
	for _, p := range s.Peer {
		for _, a := range p.TailscaleIPs {
			if got, err := netip.ParseAddr(a); err != nil || got != ip {
				continue
			}
			switch {
			case p.CurAddr != "":
				return "direct", ""
			case p.PeerRelay != "":
				return "peer-relay", ""
			case p.Relay != "":
				return "relay", derpRegionName(p.Relay)
			}
			return "unknown", ""
		}
	}
	return "unknown", ""
}
