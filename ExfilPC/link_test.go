package main

import (
	"encoding/json"
	"net/http/httptest"
	"net/netip"
	"testing"
)

func TestPathTo(t *testing.T) {
	var st tsStatus
	if err := json.Unmarshal([]byte(`{"Peer": {
		"a": {"TailscaleIPs": ["100.64.0.1", "fd7a:115c:a1e0::1"], "Relay": "nyc", "Active": true},
		"b": {"TailscaleIPs": ["100.64.0.2"], "Relay": "nyc", "CurAddr": "203.0.113.9:41641"},
		"c": {"TailscaleIPs": ["100.64.0.3"], "Relay": "nyc", "PeerRelay": "100.64.0.9:40000:vni:7"},
		"d": {"TailscaleIPs": ["100.64.0.4"]}}}`), &st); err != nil {
		t.Fatal(err)
	}
	for ip, want := range map[string][2]string{
		"100.64.0.1":        {"relay", "New York (nyc)"},
		"fd7a:115c:a1e0::1": {"relay", "New York (nyc)"},
		"100.64.0.2":        {"direct", ""},
		"100.64.0.3":        {"peer-relay", ""},
		"100.64.0.4":        {"unknown", ""},
		"100.64.0.5":        {"unknown", ""}, // not on the list
	} {
		if p, r := st.pathTo(netip.MustParseAddr(ip)); p != want[0] || r != want[1] {
			t.Errorf("%s: %q %q, want %q", ip, p, r, want)
		}
	}
}

func TestLinkEndpoint(t *testing.T) {
	defer pcWireless.Store(pcWireless.Load())
	pcWireless.Store(true)
	ask := func(from string, headers ...string) (int, PhoneLink) {
		req := httptest.NewRequest("GET", "/exfil/link", nil)
		req.RemoteAddr = from
		for i := 0; i+1 < len(headers); i += 2 {
			req.Header.Set(headers[i], headers[i+1])
		}
		rec := httptest.NewRecorder()
		newSpeedTest().ServeHTTP(rec, req)
		var l PhoneLink
		_ = json.Unmarshal(rec.Body.Bytes(), &l)
		return rec.Code, l
	}
	for from, want := range map[string]string{
		"192.168.1.20:5000":          "home",
		"[::ffff:192.168.1.20]:5000": "home",
		"[fe80::1%eth0]:5000":        "home",
		"8.8.8.8:5000":               "unknown",
	} {
		if code, l := ask(from); code != 200 || l.Path != want || !l.Wireless {
			t.Errorf("%s: %d %+v, want %s", from, code, l, want)
		}
	}
	if code, _ := ask("192.168.1.20:5000", "Origin", "http://example.com"); code != 403 {
		t.Errorf("from a web page: %d", code)
	}
}
