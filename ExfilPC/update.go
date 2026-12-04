package main

// Self-update. New versions are published as GitHub releases on updateRepo:
// a tag like v0.2.0 with the assets ExfilPC.exe and SHA256SUMS.txt
// (release.sh makes them). Windows PCs only: Apollo has no ARM version. Exfil PC checks the latest
// release at start and every few hours; "Update now" downloads the exe for this
// PC, checks it against SHA256SUMS.txt, swaps it in for the running exe and
// restarts.

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"
	"time"
)

// updateRepo is the GitHub "owner/name" that holds the releases. It can also
// be set at build time with -ldflags "-X main.updateRepo=owner/name".
var updateRepo = "MEANCreek/exfil-pc"

type UpdateInfo struct {
	Version string `json:"version"`
	Notes   string `json:"notes"`
	URL     string `json:"url"` // the release page
	exeURL  string
	sumsURL string
	asset   string
}

type ghFullRelease struct {
	TagName    string `json:"tag_name"`
	Body       string `json:"body"`
	HTMLURL    string `json:"html_url"`
	Draft      bool   `json:"draft"`
	Prerelease bool   `json:"prerelease"`
	Assets     []struct {
		Name string `json:"name"`
		URL  string `json:"browser_download_url"`
	} `json:"assets"`
}

func updateAssetName() string { return "ExfilPC.exe" }

// parseVersion turns "v1.2.3" or "1.2" into numbers; ok is false for anything else.
func parseVersion(s string) (v [3]int, ok bool) {
	s = strings.TrimPrefix(strings.TrimSpace(s), "v")
	parts := strings.Split(s, ".")
	if len(parts) == 0 || len(parts) > 3 {
		return v, false
	}
	for i, p := range parts {
		n, err := strconv.Atoi(p)
		if err != nil || n < 0 {
			return v, false
		}
		v[i] = n
	}
	return v, true
}

func newerVersion(latest, current string) bool {
	l, ok1 := parseVersion(latest)
	c, ok2 := parseVersion(current)
	if !ok1 || !ok2 {
		return false
	}
	for i := 0; i < 3; i++ {
		if l[i] != c[i] {
			return l[i] > c[i]
		}
	}
	return false
}

// checkUpdate returns the newer release, or nil when this is the latest.
func checkUpdate() (*UpdateInfo, error) {
	if isMock {
		if v := os.Getenv("EXFIL_MOCK_UPDATE"); v != "" && newerVersion(v, version) {
			return &UpdateInfo{Version: strings.TrimPrefix(v, "v"), Notes: "Pretend update for trying the button.",
				exeURL: "https://example.invalid/ExfilPC.exe", sumsURL: "https://example.invalid/SHA256SUMS.txt", asset: updateAssetName()}, nil
		}
		return nil, nil
	}
	if updateRepo == "" {
		return nil, nil
	}
	var rel ghFullRelease
	if err := getJSON("https://api.github.com/repos/"+updateRepo+"/releases/latest", &rel); err != nil {
		return nil, err
	}
	if rel.Draft || rel.Prerelease || !newerVersion(rel.TagName, version) {
		return nil, nil
	}
	u := &UpdateInfo{Version: strings.TrimPrefix(rel.TagName, "v"), Notes: strings.TrimSpace(rel.Body), URL: rel.HTMLURL, asset: updateAssetName()}
	for _, a := range rel.Assets {
		switch a.Name {
		case u.asset:
			u.exeURL = a.URL
		case "SHA256SUMS.txt":
			u.sumsURL = a.URL
		}
	}
	if u.exeURL == "" || u.sumsURL == "" {
		return nil, fmt.Errorf("release %s is missing %s or SHA256SUMS.txt", rel.TagName, u.asset)
	}
	return u, nil
}

// updateLoop checks shortly after start, then every 6 hours.
func (a *App) updateLoop() {
	time.Sleep(5 * time.Second)
	for {
		a.checkForUpdate()
		time.Sleep(6 * time.Hour)
	}
}

func (a *App) checkForUpdate() error {
	u, err := checkUpdate()
	if err != nil {
		logLine("update check: " + err.Error())
		return err
	}
	a.mu.Lock()
	a.update = u
	a.mu.Unlock()
	a.poke(false)
	return nil
}

func (a *App) doCheckUpdate(logf func(string, ...any)) error {
	if updateRepo == "" && !isMock {
		return errors.New("this copy of Exfil PC wasn't built with an update address")
	}
	logf("Checking for a newer Exfil PC")
	if err := a.checkForUpdate(); err != nil {
		return fmt.Errorf("couldn't check: %w", err)
	}
	a.mu.Lock()
	u := a.update
	a.mu.Unlock()
	if u == nil {
		logf("You have the latest version (v%s).", version)
	} else {
		logf("Version %s is available. Press Update now at the top.", u.Version)
	}
	return nil
}

func (a *App) doUpdate(logf func(string, ...any)) error {
	a.mu.Lock()
	u := a.update
	a.mu.Unlock()
	if u == nil {
		return errors.New("no update is waiting")
	}
	if !sysIsAdmin() {
		return errors.New("updating needs administrator rights: press Restart as administrator (This PC row), then Update")
	}
	logf("Downloading Exfil PC %s", u.Version)
	sumsPath, err := download(u.sumsURL, "SHA256SUMS.txt", func(string, ...any) {})
	if err != nil {
		return err
	}
	exePath, err := download(u.exeURL, "ExfilPC-"+u.Version+".exe", logf)
	if err != nil {
		return err
	}
	if !isMock {
		want, err := sumFor(sumsPath, u.asset)
		if err != nil {
			return err
		}
		got, err := fileSHA256(exePath)
		if err != nil {
			return err
		}
		if !strings.EqualFold(want, got) {
			os.Remove(exePath)
			return errors.New("the download doesn't match its checksum, so it wasn't installed. Try again later.")
		}
		logf("Checksum matches")
	}
	logf("Installing and restarting Exfil PC. This window closes and the new version opens in a few seconds.")
	time.Sleep(1500 * time.Millisecond) // let the window show the message
	return sysReplaceSelfAndRestart(exePath)
}

// sumFor finds name's hash in a sha256sum-style file ("<hex>  <name>").
func sumFor(path, name string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	sc := bufio.NewScanner(f)
	for sc.Scan() {
		fields := strings.Fields(sc.Text())
		if len(fields) == 2 && strings.TrimPrefix(fields[1], "*") == name && len(fields[0]) == 64 {
			return fields[0], nil
		}
	}
	return "", fmt.Errorf("SHA256SUMS.txt has no line for %s", name)
}

func fileSHA256(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}
