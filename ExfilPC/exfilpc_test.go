package main

import (
	"encoding/json"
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
	if d := tuningDiff(map[string]string{}, want); len(d) != 2 {
		t.Fatalf("fresh conf should need 2 keys, got %v", d)
	}
	if d := tuningDiff(map[string]string{"max_bitrate": "50000", "nvenc_preset": "1"}, want); len(d) != 0 {
		t.Fatalf("applied conf should match, got %v", d)
	}
	if d := tuningDiff(map[string]string{"max_bitrate": "50000", "nvenc_preset": "1", "hevc_mode": "1"}, want); len(d) != 1 {
		t.Fatalf("hevc off should be flagged, got %v", d)
	}
	lan := desiredConf(profileByID("lan"), nil)
	if d := tuningDiff(map[string]string{}, lan); len(d) != 0 {
		t.Fatalf("no-cap on a default conf should match, got %v", d)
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

func TestApolloAssetName(t *testing.T) {
	for name, want := range map[string]bool{"Apollo-0.4.6.exe": true, "Apollo-0.4.6-debug.zip": false, "sunshine-windows.exe": false} {
		if apolloAssetRe.MatchString(name) != want {
			t.Errorf("%s", name)
		}
	}
}

func jsonUnmarshal(s string, v any) error { return json.Unmarshal([]byte(s), v) }
