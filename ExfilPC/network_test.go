package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestDesiredConfProfiles(t *testing.T) {
	for _, p := range profiles {
		got := desiredConf(p, nil)
		if got["ping_timeout"] != "20000" {
			t.Errorf("%s: ping_timeout = %q, want 20000", p.ID, got["ping_timeout"])
		}
		// Apollo has no host-side min-FEC key (the phone sends minRequiredFecPackets
		// over RTSP), so Exfil PC must never write one: Apollo would only warn.
		for _, k := range []string{"min_fec_packets", "min_fec", "minRequiredFecPackets"} {
			if _, ok := got[k]; ok {
				t.Errorf("%s: writes unknown Apollo key %s", p.ID, k)
			}
		}
	}
	m := desiredConf(profileByID("mobile"), nil)
	if m["max_bitrate"] != "15000" || m["fec_percentage"] != "40" {
		t.Fatalf("mobile: max_bitrate=%q fec_percentage=%q, want 15000 and 40", m["max_bitrate"], m["fec_percentage"])
	}
	b := desiredConf(profileByID("balanced"), nil)
	if b["max_bitrate"] != "50000" || b["fec_percentage"] != "" {
		t.Fatalf("balanced: max_bitrate=%q fec_percentage=%q", b["max_bitrate"], b["fec_percentage"])
	}
	conf := parseConf(mergeConf("", m))
	if conf["ping_timeout"] != "20000" || conf["max_bitrate"] != "15000" {
		t.Fatalf("written conf: %v", conf)
	}
}

// Trimmed from `tailscale status --json` (Tailscale 1.9x on Windows).
const tsSample = `Warning: client version "1.90.1" != tailscaled server version "1.90.2"
{
  "Version": "1.90.2",
  "BackendState": "Running",
  "Self": {"HostName": "GAMING-PC", "DNSName": "gaming-pc.tail1234.ts.net.", "TailscaleIPs": ["100.101.42.7"], "Online": true},
  "Peer": {
    "nodekey:aaa": {"HostName": "iPhone", "DNSName": "iphone-duo.tail1234.ts.net.", "OS": "iOS",
      "Relay": "nyc", "CurAddr": "", "Active": true, "Online": true},
    "nodekey:bbb": {"HostName": "MacBook", "DNSName": "macbook.tail1234.ts.net.", "OS": "macOS",
      "Relay": "sfo", "CurAddr": "192.168.1.20:41641", "Active": true, "Online": true},
    "nodekey:ccc": {"HostName": "iPad", "DNSName": "ipad.tail1234.ts.net.", "OS": "iOS",
      "Relay": "nyc", "CurAddr": "", "Active": false, "Online": true},
    "nodekey:ddd": {"HostName": "Laptop", "DNSName": "laptop.tail1234.ts.net.", "OS": "windows",
      "Relay": "ord", "CurAddr": "", "PeerRelay": "100.64.0.9:40000:vni:7", "Active": true, "Online": true}
  }
}`

func TestTailscaleRelayedPeers(t *testing.T) {
	var st tsStatus
	if err := json.Unmarshal([]byte(jsonPart(tsSample)), &st); err != nil {
		t.Fatal(err)
	}
	if len(st.Peer) != 4 {
		t.Fatalf("parsed %d peers, want 4", len(st.Peer))
	}
	r := st.relayedPeers()
	// Only the iPhone: the MacBook is direct, the iPad is idle (no path yet),
	// the laptop goes through a peer relay rather than DERP.
	if len(r) != 1 || r[0].Name() != "iphone-duo" || r[0].Relay != "nyc" {
		t.Fatalf("relayed = %+v", r)
	}
	w := relayWarning(r)
	for _, want := range []string{"iphone-duo", "New York (nyc)", "UDP", "router"} {
		if !strings.Contains(w, want) {
			t.Errorf("warning %q lacks %q", w, want)
		}
	}
	if relayWarning(nil) != "" {
		t.Error("no relayed peers should give no warning")
	}
	if derpRegionName("xyz") != "xyz" {
		t.Error("unknown region code should stay as is")
	}
}

func TestCountRules(t *testing.T) {
	exe := `C:\Program Files\Apollo\sunshine.exe`
	allow := func(proto string) FirewallRule {
		return FirewallRule{Name: "Apollo", ID: "{" + proto + "}", Enabled: true, Inbound: true, Allow: true, Action: "Allow", Protocol: proto, Program: exe}
	}
	block := FirewallRule{Name: "sunshine.exe", ID: "TCP Query User{x}", Enabled: true, Inbound: true, Action: "Block", Protocol: "TCP",
		Program: `c:\program files\apollo\sunshine.exe`}

	if v := countRules([]FirewallRule{allow("TCP"), allow("UDP")}, exe); !v.ok() {
		t.Fatalf("TCP+UDP allow should be ok: %+v", v)
	}
	if v := countRules([]FirewallRule{allow("Any")}, exe); !v.ok() {
		t.Fatalf("an Any-protocol allow covers both: %+v", v)
	}
	// Two rules used to count as fine even if both were TCP.
	v := countRules([]FirewallRule{allow("TCP"), allow("TCP")}, exe)
	if v.ok() || len(v.missing()) != 1 || v.missing()[0] != "UDP" {
		t.Fatalf("missing UDP should be flagged: %+v", v)
	}
	v = countRules([]FirewallRule{allow("TCP"), allow("UDP"), block}, exe)
	if v.ok() || len(v.Blocks) != 1 {
		t.Fatalf("an inbound block rule should make it not ok: %+v", v)
	}
	disabled := block
	disabled.Enabled = false
	outbound := block
	outbound.Inbound = false
	other := block
	other.Program = `C:\Games\other.exe`
	if v := countRules([]FirewallRule{allow("TCP"), allow("UDP"), disabled, outbound, other}, exe); !v.ok() {
		t.Fatalf("disabled, outbound or other-program blocks don't matter: %+v", v)
	}

	ids := firewallFixIDs([]FirewallRule{allow("TCP"), block, other, outbound}, "Apollo", exe)
	if strings.Join(ids, ",") != "{TCP},TCP Query User{x}" {
		t.Fatalf("fix should delete the Apollo rule and the inbound block only, got %v", ids)
	}
}

func TestAdapterCheck(t *testing.T) {
	if c := adapterCheck(AdapterPower{Name: "Ethernet", WifiPowerSave: -1}, nil); c.State != "ok" {
		t.Fatalf("nothing on should be ok: %+v", c)
	}
	c := adapterCheck(AdapterPower{Name: "Ethernet", EEE: []AdapterProperty{{"*EEE", "Energy-Efficient Ethernet"}}, WifiPowerSave: -1}, nil)
	if c.State != "warn" || len(c.Actions) != 1 || c.Actions[0].ID != "adapter.fix" {
		t.Fatalf("EEE on should warn with a fix: %+v", c)
	}
	c = adapterCheck(AdapterPower{Name: "Wi-Fi", Wireless: true, WifiPowerSave: 2}, nil)
	if c.State != "warn" || !strings.Contains(c.Summary, "Wi-Fi power saving") {
		t.Fatalf("Wi-Fi power saving should warn: %+v", c)
	}
	if c := adapterCheck(AdapterPower{Name: "Wi-Fi", Wireless: true, WifiPowerSave: 0}, nil); c.State != "ok" {
		t.Fatalf("Maximum Performance should be ok: %+v", c)
	}
}
