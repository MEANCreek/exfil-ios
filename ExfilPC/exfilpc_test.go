package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestMergeConfKeepsOtherLines(t *testing.T) {
	in := "# Apollo\r\nsunshine_name = GAMING-PC\r\nmax_bitrate = 10000\r\nmax_bitrate = 12000\r\n"
	out := mergeConf(in, map[string]string{"max_bitrate": "50000", "nvenc_preset": "1"})
	want := "# Apollo\r\nsunshine_name = GAMING-PC\r\nmax_bitrate = 50000\r\nnvenc_preset = 1\r\n"
	if out != want {
		t.Fatalf("got %q want %q", out, want)
	}
	got := parseConf(out)
	if got["sunshine_name"] != "GAMING-PC" || got["max_bitrate"] != "50000" {
		t.Fatalf("parse: %v", got)
	}
}

func TestMergeConfRemovesEmpty(t *testing.T) {
	out := mergeConf("max_bitrate = 20000\nhevc_mode = 1\n", map[string]string{"max_bitrate": "", "hevc_mode": ""})
	if strings.TrimSpace(out) != "" {
		t.Fatalf("expected empty, got %q", out)
	}
}

func TestTuningDiff(t *testing.T) {
	gpus := []GPU{{Name: "NVIDIA GeForce RTX 4070", Vendor: "nvidia"}}
	want := desiredConf(profileByID("balanced"), gpus)
	if d := tuningDiff(map[string]string{}, want); len(d) != 8 {
		t.Fatalf("fresh conf should need max_bitrate, ping_timeout and 6 NVENC keys, got %v", d)
	}
	applied := map[string]string{"max_bitrate": "50000", "ping_timeout": "20000"}
	for k, v := range encoderConf["nvidia"] {
		applied[k] = v
	}
	if d := tuningDiff(applied, want); len(d) != 0 {
		t.Fatalf("applied conf should match, got %v", d)
	}
	applied["fec_percentage"] = "30" // v0.2.1's Balanced: back to Apollo's default
	if d := tuningDiff(applied, want); len(d) != 1 {
		t.Fatalf("old repair-data setting should be flagged, got %v", d)
	}
	delete(applied, "fec_percentage")
	applied["hevc_mode"] = "1"
	if d := tuningDiff(applied, want); len(d) != 1 {
		t.Fatalf("hevc off should be flagged, got %v", d)
	}
	lan := desiredConf(profileByID("lan"), nil)
	if d := tuningDiff(map[string]string{}, lan); len(d) != 1 || d[0] != "ping_timeout" {
		t.Fatalf("no-cap on a default conf should only need ping_timeout, got %v", d)
	}
	if d := tuningDiff(map[string]string{"fec_percentage": "40", "ping_timeout": "20000"}, lan); len(d) != 1 || d[0] != "fec_percentage" {
		t.Fatalf("no-cap should put repair data back to Apollo's default, got %v", d)
	}
}

func TestIs16by9(t *testing.T) {
	for mode, want := range map[string]bool{
		"2560x1440": true, "1920x1080x59.94": true, "1080x1920x60": true,
		"2853x2007x60": false, "1600x1200": false, "2000x1407": false, "": false, "garbage": false,
	} {
		if got := is16by9(mode); got != want {
			t.Errorf("is16by9(%q) = %v", mode, got)
		}
	}
}

func TestTailscaleStatusParsing(t *testing.T) {
	var st tsStatus
	out := "Warning: something\n" + `{"BackendState":"Running","Self":{"HostName":"GAMING-PC","DNSName":"gaming-pc.tail1234.ts.net.","TailscaleIPs":["fd7a:115c:a1e0::1","100.101.42.7"]}}`
	if err := jsonUnmarshal(jsonPart(out), &st); err != nil {
		t.Fatal(err)
	}
	if st.IPv4() != "100.101.42.7" || st.ShortName() != "gaming-pc" {
		t.Fatalf("got %q %q", st.IPv4(), st.ShortName())
	}
}

func TestGPUVendor(t *testing.T) {
	cases := map[string]string{
		"NVIDIA GeForce RTX 4070": "nvidia", "AMD Radeon RX 7800 XT": "amd",
		"Intel(R) UHD Graphics 770": "intel", "Microsoft Basic Display Adapter": "microsoft",
		"SudoMaker Virtual Display Adapter": "other",
	}
	for name, want := range cases {
		if got := gpuVendor(name); got != want {
			t.Errorf("%s: %s", name, got)
		}
	}
}

func TestMainGPU(t *testing.T) {
	mk := func(names ...string) []GPU {
		var gs []GPU
		for _, n := range names {
			gs = append(gs, GPU{Name: n, Vendor: gpuVendor(n)})
		}
		return gs
	}
	for want, list := range map[string][]GPU{
		"NVIDIA GeForce RTX 5070":  mk("AMD Radeon(TM) Graphics", "NVIDIA GeForce RTX 5070"),
		"AMD Radeon RX 9070 XT":    mk("AMD Radeon(TM) Graphics", "AMD Radeon RX 9070 XT"),
		"NVIDIA GeForce RTX 4060":  mk("Intel(R) UHD Graphics 770", "NVIDIA GeForce RTX 4060", "Microsoft Basic Display Adapter"),
		"Intel(R) Arc(TM) B580":    mk("Intel(R) UHD Graphics", "Intel(R) Arc(TM) B580"),
		"AMD Radeon 780M Graphics": mk("Microsoft Remote Display Adapter", "AMD Radeon 780M Graphics"),
	} {
		if g := mainGPU(list); g == nil || g.Name != want {
			t.Errorf("want %s, got %+v", want, g)
		}
	}
	if mainGPU(mk("Microsoft Basic Display Adapter")) != nil {
		t.Error("basic display adapter isn't a real GPU")
	}
}

func TestApolloAssetName(t *testing.T) {
	for name, want := range map[string]bool{"Apollo-0.4.6.exe": true, "Apollo-0.4.6-debug.zip": false, "sunshine-windows.exe": false} {
		if apolloAssetRe.MatchString(name) != want {
			t.Errorf("%s", name)
		}
	}
}

func jsonUnmarshal(s string, v any) error { return json.Unmarshal([]byte(s), v) }

func TestNewerVersion(t *testing.T) {
	for _, c := range []struct {
		latest, current string
		want            bool
	}{
		{"v0.2.0", "0.1.2", true}, {"v0.1.2", "0.1.2", false}, {"v0.1.10", "0.1.9", true},
		{"v1.0", "0.9.9", true}, {"v0.1.1", "0.1.2", false}, {"nightly", "0.1.0", false}, {"v0.2.0", "dev", false},
	} {
		if got := newerVersion(c.latest, c.current); got != c.want {
			t.Errorf("newerVersion(%s, %s) = %v", c.latest, c.current, got)
		}
	}
}

func TestSumFor(t *testing.T) {
	p := filepath.Join(t.TempDir(), "SHA256SUMS.txt")
	h := strings.Repeat("ab", 32)
	os.WriteFile(p, []byte(strings.Repeat("cd", 32)+"  ExfilPC-arm64.exe\n"+h+"  ExfilPC.exe\n"), 0o644)
	if got, err := sumFor(p, "ExfilPC.exe"); err != nil || got != h {
		t.Errorf("got %q %v", got, err)
	}
	if _, err := sumFor(p, "Other.exe"); err == nil {
		t.Error("expected a missing-line error")
	}
}
