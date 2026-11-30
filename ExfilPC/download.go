package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"time"
)

var webClient = &http.Client{Timeout: 30 * time.Minute}

func getJSON(url string, out any) error {
	if isMock { // the pretend PC doesn't download anything
		b := `{"tag_name":"v0.4.6","assets":[{"name":"Apollo-0.4.6.exe","browser_download_url":"https://example.invalid/Apollo-0.4.6.exe"}],"MSIs":{"amd64":"tailscale-setup-1.104.7-amd64.msi","arm64":"tailscale-setup-1.104.7-arm64.msi"}}`
		return json.Unmarshal([]byte(b), out)
	}
	req, _ := http.NewRequest("GET", url, nil)
	req.Header.Set("User-Agent", "ExfilPC")
	req.Header.Set("Accept", "application/json")
	resp, err := (&http.Client{Timeout: 20 * time.Second}).Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return fmt.Errorf("%s answered %s", url, resp.Status)
	}
	return json.NewDecoder(resp.Body).Decode(out)
}

// download saves url into a fresh temp folder and reports progress.
func download(url, name string, logf func(string, ...any)) (string, error) {
	dir := filepath.Join(os.TempDir(), "ExfilPC")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	path := filepath.Join(dir, filepath.Base(name))
	if isMock {
		for i := 25; i <= 100; i += 25 {
			time.Sleep(400 * time.Millisecond)
			logf("… %d%%", i)
		}
		return path, os.WriteFile(path, []byte("pretend"), 0o644)
	}
	req, _ := http.NewRequest("GET", url, nil)
	req.Header.Set("User-Agent", "ExfilPC")
	resp, err := webClient.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return "", fmt.Errorf("download failed: %s", resp.Status)
	}
	f, err := os.Create(path)
	if err != nil {
		return "", err
	}
	pr := &progressReader{r: resp.Body, total: resp.ContentLength, logf: logf, last: time.Now()}
	_, err = io.Copy(f, pr)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	if err != nil {
		return "", err
	}
	logf("Downloaded %.1f MB", float64(pr.n)/1e6)
	return path, nil
}

type progressReader struct {
	r     io.Reader
	n     int64
	total int64
	logf  func(string, ...any)
	last  time.Time
}

func (p *progressReader) Read(b []byte) (int, error) {
	n, err := p.r.Read(b)
	p.n += int64(n)
	if p.total > 0 && time.Since(p.last) > 2*time.Second {
		p.last = time.Now()
		p.logf("… %d%%", p.n*100/p.total)
	}
	return n, err
}

type ghRelease struct {
	TagName string `json:"tag_name"`
	Assets  []struct {
		Name string `json:"name"`
		URL  string `json:"browser_download_url"`
	} `json:"assets"`
}

var apolloAssetRe = regexp.MustCompile(`(?i)^Apollo-[0-9][0-9A-Za-z.\-]*\.exe$`)

func apolloInstall(logf func(string, ...any)) error {
	var rel ghRelease
	if err := getJSON(apolloReleasesAPI, &rel); err != nil {
		return fmt.Errorf("couldn't check Apollo's latest release: %w", err)
	}
	for _, a := range rel.Assets {
		if !apolloAssetRe.MatchString(a.Name) {
			continue
		}
		logf("Downloading Apollo %s", rel.TagName)
		path, err := download(a.URL, a.Name, logf)
		if err != nil {
			return err
		}
		logf("Installing Apollo. It also installs its virtual display driver and gamepad driver; Windows may ask you to allow a driver.")
		if err := sysRunInstaller(path, "/S"); err != nil {
			return err
		}
		for i := 0; i < 40 && !sysService(apolloServiceName).Exists; i++ {
			time.Sleep(time.Second)
		}
		if !apolloInstalled() {
			return fmt.Errorf("Apollo's installer finished but Apollo isn't in %s", apolloDir())
		}
		logf("Apollo %s installed", rel.TagName)
		return nil
	}
	return fmt.Errorf("Apollo %s has no Windows installer attached", rel.TagName)
}
