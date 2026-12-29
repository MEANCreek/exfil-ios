package main

import (
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
)

// Settings is Exfil PC's own small file in %ProgramData%\Exfil PC\settings.json.
// The Apollo password is encrypted with Windows DPAPI before it's saved.
type Settings struct {
	Profile        string `json:"profile"`
	ApolloUser     string `json:"apolloUser,omitempty"`
	ApolloPassword string `json:"apolloPassword,omitempty"` // base64 of the DPAPI blob
	// LimitNewDevices turns off "Give new devices full control" (on by default).
	LimitNewDevices bool `json:"limitNewDevices,omitempty"`
	// PermHandled lists the devices (Apollo UUIDs) Exfil PC already set
	// permissions for once; it never touches them again.
	PermHandled []string `json:"permHandled,omitempty"`
	// NoAutostart turns off "Start with Windows" (in the tray icon's menu).
	NoAutostart bool `json:"noAutostart,omitempty"`
	// TrayHintShown: the "still running in the tray" note was shown once.
	TrayHintShown bool `json:"trayHintShown,omitempty"`
	// TermsAccepted is the version of the terms of use agreed to (0 = none yet).
	TermsAccepted int `json:"termsAccepted,omitempty"`
	// StreamSound is what the phone hears: soundAuto, soundDefault or a device's id.
	StreamSound string `json:"streamSound,omitempty"`
	// MixerSource is the mixer output the person switched to when the phone asked,
	// a soundChoice id. Empty: the best one there is.
	MixerSource string `json:"mixerSource,omitempty"`
}

var (
	settingsMu sync.Mutex
	settings   Settings
)

func settingsPath() string { return filepath.Join(sysDataDir(), "settings.json") }

func loadSettings() {
	settingsMu.Lock()
	defer settingsMu.Unlock()
	b, err := os.ReadFile(settingsPath())
	if err == nil {
		_ = json.Unmarshal(b, &settings)
	}
	if settings.Profile == "" {
		settings.Profile = profiles[0].ID
	}
}

func saveSettings() error {
	settingsMu.Lock()
	b, _ := json.MarshalIndent(settings, "", "  ")
	settingsMu.Unlock()
	if err := os.MkdirAll(sysDataDir(), 0o755); err != nil {
		return err
	}
	tmp := settingsPath() + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, settingsPath())
}

// setSetting changes settings and saves them.
func setSetting(change func(*Settings)) {
	settingsMu.Lock()
	change(&settings)
	settingsMu.Unlock()
	if err := saveSettings(); err != nil {
		logLine("Couldn't save settings: " + err.Error())
	}
}

func getSettings() Settings {
	settingsMu.Lock()
	defer settingsMu.Unlock()
	return settings
}

func storeApolloCreds(user, pass string) error {
	blob, err := sysProtect([]byte(pass))
	if err != nil {
		return err
	}
	settingsMu.Lock()
	settings.ApolloUser = user
	settings.ApolloPassword = base64.StdEncoding.EncodeToString(blob)
	settingsMu.Unlock()
	return saveSettings()
}

func loadApolloCreds() (user, pass string) {
	s := getSettings()
	if s.ApolloUser == "" {
		return "", ""
	}
	blob, err := base64.StdEncoding.DecodeString(s.ApolloPassword)
	if err != nil {
		return "", ""
	}
	p, err := sysUnprotect(blob)
	if err != nil {
		return "", ""
	}
	return s.ApolloUser, string(p)
}

func randomPassword() string {
	b := make([]byte, 18)
	_, _ = rand.Read(b)
	return base64.RawURLEncoding.EncodeToString(b)
}
