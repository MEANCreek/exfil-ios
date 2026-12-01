package main

import (
	"bytes"
	"compress/gzip"
	"io"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"
)

func TestSpeedTestPing(t *testing.T) {
	srv := httptest.NewServer(newSpeedTest())
	defer srv.Close()
	resp, err := http.Get(srv.URL + "/exfil/speedtest/ping")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != http.StatusNoContent || len(body) != 0 {
		t.Fatalf("ping: %d with %d bytes", resp.StatusCode, len(body))
	}
}

func TestSpeedTestDownload(t *testing.T) {
	srv := httptest.NewServer(newSpeedTest())
	defer srv.Close()
	resp, err := http.Get(srv.URL + "/exfil/speedtest/download?bytes=1000000")
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	resp.Body.Close()
	if resp.StatusCode != 200 || len(body) != 1000000 {
		t.Fatalf("download: %d with %d bytes", resp.StatusCode, len(body))
	}
	if ct := resp.Header.Get("Content-Type"); ct != "application/octet-stream" {
		t.Fatalf("content type %q", ct)
	}
	// Incompressible: gzip can't shrink it
	var z bytes.Buffer
	zw := gzip.NewWriter(&z)
	zw.Write(body)
	zw.Close()
	if z.Len() < len(body)*99/100 {
		t.Fatalf("data compresses to %d of %d bytes", z.Len(), len(body))
	}
}

func TestSpeedTestCapsSize(t *testing.T) {
	srv := httptest.NewServer(newSpeedTest())
	defer srv.Close()
	req, _ := http.NewRequest("HEAD", srv.URL+"/exfil/speedtest/download?bytes=999999999999", nil)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if got := resp.Header.Get("Content-Length"); got != strconv.Itoa(speedTestMaxBytes) {
		t.Fatalf("Content-Length %s, want the 64 MB cap", got)
	}
}

func TestSpeedTestBusy(t *testing.T) {
	st := newSpeedTest()
	for i := 0; i < speedTestMaxConcurrent; i++ {
		st.slots <- struct{}{} // four downloads running
	}
	rec := httptest.NewRecorder()
	st.ServeHTTP(rec, httptest.NewRequest("GET", "/exfil/speedtest/download?bytes=10", nil))
	if rec.Code != http.StatusTooManyRequests {
		t.Fatalf("fifth download: %d, want 429", rec.Code)
	}
	<-st.slots
	rec = httptest.NewRecorder()
	st.ServeHTTP(rec, httptest.NewRequest("GET", "/exfil/speedtest/download?bytes=10", nil))
	if rec.Code != 200 || rec.Body.Len() != 10 {
		t.Fatalf("after a slot frees: %d with %d bytes", rec.Code, rec.Body.Len())
	}
}

func TestSpeedTestRejects(t *testing.T) {
	st := newSpeedTest()
	for _, c := range []struct {
		method, path string
		want         int
	}{
		{"GET", "/exfil/speedtest/download?bytes=-5", 400},
		{"GET", "/exfil/speedtest/download?bytes=lots", 400},
		{"GET", "/exfil/speedtest/download", 400},
		{"POST", "/exfil/speedtest/ping", 405},
		{"GET", "/", 404},
		{"GET", "/api/status", 404},
	} {
		rec := httptest.NewRecorder()
		st.ServeHTTP(rec, httptest.NewRequest(c.method, c.path, nil))
		if rec.Code != c.want {
			t.Errorf("%s %s: %d, want %d", c.method, c.path, rec.Code, c.want)
		}
	}
}

func TestEncoderConfPerVendor(t *testing.T) {
	nv := desiredConf(profileByID("balanced"), []GPU{{Name: "AMD Radeon(TM) Graphics", Vendor: "amd"}, {Name: "NVIDIA GeForce RTX 5070", Vendor: "nvidia"}})
	if nv["nvenc_twopass"] != "disabled" || nv["nvenc_preset"] != "1" {
		t.Fatalf("NVIDIA card next to Radeon graphics should get NVENC settings: %v", nv)
	}
	if _, ok := nv["amd_usage"]; ok {
		t.Fatalf("CPU graphics shouldn't add AMD settings: %v", nv)
	}
	amd := desiredConf(profileByID("balanced"), []GPU{{Name: "AMD Radeon RX 9070 XT", Vendor: "amd"}})
	if amd["amd_usage"] != "ultralowlatency" || amd["amd_quality"] != "speed" {
		t.Fatalf("AMD: %v", amd)
	}
	if _, ok := amd["amd_rc"]; ok {
		t.Fatal("amd_rc should stay at Apollo's default (vbr_latency)")
	}
	intel := desiredConf(profileByID("balanced"), []GPU{{Name: "Intel(R) Arc(TM) B580", Vendor: "intel"}})
	if intel["qsv_preset"] != "veryfast" {
		t.Fatalf("Intel: %v", intel)
	}
}
