package main

import (
	"bytes"
	"crypto/rand"
	"crypto/rsa"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"image/jpeg"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"testing"
	"time"
)

// testCert makes a certificate like the app's (mkcert.c): RSA, serial number 0.
func testCert(t *testing.T, name string) (cert tls.Certificate, certPEM, keyPEM []byte) {
	t.Helper()
	key, err := rsa.GenerateKey(rand.Reader, 2048)
	if err != nil {
		t.Fatal(err)
	}
	tmpl := &x509.Certificate{SerialNumber: big.NewInt(0), Subject: pkix.Name{CommonName: name},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(time.Hour)}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		t.Fatal(err)
	}
	k, err := x509.MarshalPKCS8PrivateKey(key)
	if err != nil {
		t.Fatal(err)
	}
	certPEM = pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der})
	keyPEM = pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: k})
	if cert, err = tls.X509KeyPair(certPEM, keyPEM); err != nil {
		t.Fatal(err)
	}
	return cert, certPEM, keyPEM
}

func stateWith(t *testing.T, perm any, certPEM []byte) []byte {
	t.Helper()
	b, err := json.Marshal(map[string]any{"root": map[string]any{"uniqueid": "X",
		"named_devices": []any{map[string]any{"name": "iPhone", "cert": string(certPEM), "perm": perm}}}})
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestMayView(t *testing.T) {
	phone, phonePEM, _ := testCert(t, "phone")
	other, _, _ := testCert(t, "other")
	raw := phone.Certificate[0]
	for _, c := range []struct {
		name  string
		state []byte
		cert  []byte
		want  bool
	}{
		{"full control", stateWith(t, apolloPermAll, phonePEM), raw, true},
		{"number saved as text", stateWith(t, "50331648", phonePEM), raw, true},
		{"list only", stateWith(t, 1<<24, phonePEM), raw, false},
		{"no permission saved", stateWith(t, nil, phonePEM), raw, false},
		{"another phone", stateWith(t, apolloPermAll, phonePEM), other.Certificate[0], false},
		{"no certificate", stateWith(t, apolloPermAll, nil), nil, false},
		{"unreadable", []byte("{"), raw, false},
	} {
		if got := mayView(c.state, c.cert); got != c.want {
			t.Errorf("%s: got %v", c.name, got)
		}
	}
}

func TestScreensOnlyForPairedPhones(t *testing.T) {
	pc, pcPEM, pcKey := testCert(t, "pc")
	phone, phonePEM, _ := testCert(t, "phone")
	stranger, _, _ := testCert(t, "stranger")
	dir := filepath.Join(apolloConfDir(), "credentials")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	old, oldErr := os.ReadFile(apolloStatePath())
	t.Cleanup(func() {
		os.RemoveAll(dir)
		if oldErr == nil {
			_ = os.WriteFile(apolloStatePath(), old, 0o644)
		} else {
			os.Remove(apolloStatePath())
		}
	})
	for p, b := range map[string][]byte{
		filepath.Join(dir, "cacert.pem"): pcPEM, filepath.Join(dir, "cakey.pem"): pcKey,
		apolloStatePath(): stateWith(t, apolloPermAll, phonePEM),
	} {
		if err := os.WriteFile(p, b, 0o600); err != nil {
			t.Fatal(err)
		}
	}

	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	srv := &http.Server{Handler: newSpeedTest()}
	go func() { _ = srv.Serve(newPhoneListener(ln)) }()
	defer srv.Close()
	addr := ln.Addr().String()

	// A connection that says nothing mustn't hold up the others
	idle, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer idle.Close()

	client := func(certs ...tls.Certificate) *http.Client {
		return &http.Client{Timeout: 3 * time.Second, Transport: &http.Transport{TLSClientConfig: &tls.Config{
			Certificates: certs, InsecureSkipVerify: true,
			VerifyPeerCertificate: func(raw [][]byte, _ [][]*x509.Certificate) error {
				if len(raw) != 1 || !bytes.Equal(raw[0], pc.Certificate[0]) {
					return fmt.Errorf("not Apollo's certificate")
				}
				return nil
			}}}}
	}
	get := func(c *http.Client, url string) (int, []byte) {
		t.Helper()
		resp, err := c.Get(url)
		if err != nil {
			return 0, nil
		}
		defer resp.Body.Close()
		b, _ := io.ReadAll(resp.Body)
		return resp.StatusCode, b
	}

	picture := "/exfil/screens/picture?id=" + url.QueryEscape(`\\.\DISPLAY2`)
	for _, path := range []string{"/exfil/screens", picture} {
		if code, _ := get(http.DefaultClient, "http://"+addr+path); code != http.StatusForbidden {
			t.Errorf("plain HTTP %s: %d", path, code)
		}
		if code, _ := get(client(stranger), "https://"+addr+path); code != http.StatusForbidden {
			t.Errorf("stranger %s: %d", path, code)
		}
		if code, _ := get(client(), "https://"+addr+path); code != 0 {
			t.Errorf("no certificate %s: %d", path, code)
		}
	}
	// What already worked over plain HTTP still does
	if code, _ := get(http.DefaultClient, "http://"+addr+"/exfil/speedtest/ping"); code != http.StatusNoContent {
		t.Errorf("ping: %d", code)
	}

	c := client(phone)
	code, body := get(c, "https://"+addr+"/exfil/screens")
	var list struct{ Screens []Screen }
	if err := json.Unmarshal(body, &list); code != 200 || err != nil || len(list.Screens) != 3 || list.Screens[1].Number != 2 {
		t.Fatalf("screens: %d %s %v", code, body, err)
	}
	code, body = get(c, "https://"+addr+picture)
	img, err := jpeg.Decode(bytes.NewReader(body))
	if code != 200 || err != nil || img.Bounds().Dx() != 360 || img.Bounds().Dy() != 640 {
		t.Fatalf("picture: %d %v", code, err)
	}
	if code, _ = get(c, "https://"+addr+"/exfil/screens/picture?id=nope"); code != http.StatusNotFound {
		t.Errorf("missing screen: %d", code)
	}

	// Unpairing counts at once, on the same connection too
	if err := os.WriteFile(apolloStatePath(), []byte(`{"root":{"named_devices":[]}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if code, _ = get(c, "https://"+addr+"/exfil/screens"); code != http.StatusForbidden {
		t.Errorf("after unpairing: %d", code)
	}
}

func TestBGRAImage(t *testing.T) {
	r, g, b, a := bgraImage([]byte{1, 2, 3, 0}, 1, 1).At(0, 0).RGBA()
	if r>>8 != 3 || g>>8 != 2 || b>>8 != 1 || a>>8 != 255 {
		t.Fatal(r, g, b, a)
	}
}
