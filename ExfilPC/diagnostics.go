package main

// Stream diagnostics: what Apollo did in the last stream, read from its own
// log, plus the settings that decide how it treats the PC's screen. One
// button in Exfil PC shows it, ready to copy and send.

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Lines worth keeping from Apollo's log: how it captured the screen and the
// sound, its GPU priority, the display it found, and anything that went wrong
var diagKeywords = []string{
	"priority", "hags", "capture", "refresh rate", "desktop resolution", "desktop format",
	"duplicat", "encoder", "nvenc", "virtual display", "frame rate", "fps", "detecting monitors",
	"display name", "output name", "client connected", "new streaming session", "session started",
	"warning", "error", "fatal", "stutter", "dropped",
	// Sound: which output Apollo recorded from, and whether it could
	"audio", "sink", "speaker", "opus", "wasapi",
}

func apolloLogPath() string { return filepath.Join(apolloConfDir(), "sunshine.log") }

// tailFile reads up to max bytes from the end of a file.
func tailFile(path string, max int64) ([]byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	off := st.Size() - max
	if off < 0 {
		off = 0
	}
	if _, err := f.Seek(off, io.SeekStart); err != nil {
		return nil, err
	}
	return io.ReadAll(f)
}

func (a *App) streamDiagnostics() string {
	var b strings.Builder
	fmt.Fprintf(&b, "Exfil PC %s\n", version)

	a.slowMu.Lock()
	lat, gpus := a.latency, a.gpus
	a.slowMu.Unlock()
	if main := mainGPU(gpus); main != nil {
		fmt.Fprintf(&b, "Graphics: %s (%s)\n", main.Name, main.Vendor)
	}
	switch {
	case lat.hagsErr != nil:
		fmt.Fprintf(&b, "GPU scheduling: couldn't read (%v)\n", lat.hagsErr)
	case lat.hags:
		b.WriteString("GPU scheduling: on\n")
	default:
		b.WriteString("GPU scheduling: off\n")
	}
	// The outputs Apollo can record the PC's sound from: none means silent streams
	if devs, err := sysAudioDevices(); err != nil {
		fmt.Fprintf(&b, "Sound devices: couldn't read (%v)\n", err)
	} else {
		if len(audioOutputs(devs)) == 0 {
			b.WriteString("Sound outputs: none switched on\n")
		}
		for _, d := range devs {
			kind := "Sound output"
			if d.Input {
				kind = "Sound input"
			}
			fmt.Fprintf(&b, "%s: %s %s\n", kind, d.Name, d.ID)
		}
		set := getSettings()
		setting, plan := set.StreamSound, set.soundPlan(devs)
		mode := map[string]string{soundAuto: "automatic", soundDefault: "Windows default"}[setting]
		if mode == "" {
			mode = "picked"
		}
		fmt.Fprintf(&b, "Stream sound (%s): %s; %s\n", mode, plan.label(), getRelay())
		for i, c := range plan.Choices {
			fmt.Fprintf(&b, "  choice %d: %s\n", i+1, strings.Join(audioDeviceNames(c.Devices), ", "))
		}
	}
	conf := readApolloConf()
	for _, k := range []string{"nvenc_realtime_hags", "capture", "encoder", "adapter_name", "output_name", "min_fps_factor", "nvenc_preset", "headless_mode", "audio_sink", "virtual_sink", "keep_sink_default", "auto_capture_sink", "stream_audio", "install_steam_audio_drivers"} {
		if v, ok := conf[k]; ok {
			fmt.Fprintf(&b, "Apollo %s = %s\n", k, v)
		}
	}

	// Each tile on the phone and the picture Apollo will send for it
	if apps, err := readApolloAppsFile(); err == nil {
		b.WriteString("\nTiles:\n")
		for _, app := range apps.apps() {
			img, _ := app["image-path"].(string)
			state := "no picture set"
			if img != "" {
				if st, err := os.Stat(img); err == nil {
					state = fmt.Sprintf("%s (%d KB)", img, st.Size()/1024)
				} else if !filepath.IsAbs(img) {
					state = img + " (Apollo's own)"
				} else {
					state = img + " (file missing)"
				}
				if !strings.EqualFold(filepath.Ext(img), ".png") {
					state += ", not a PNG so Apollo ignores it"
				}
			}
			id, _ := app["exfil-game-id"].(string)
			if id == "" {
				id = "not made by Exfil PC"
			}
			fmt.Fprintf(&b, "  %s [%s]: %s\n", appName(app), id, state)
		}
	} else {
		fmt.Fprintf(&b, "\nTiles: couldn't read Apollo's app list (%v)\n", err)
	}

	raw, err := tailFile(apolloLogPath(), 4<<20)
	if err != nil {
		fmt.Fprintf(&b, "\nApollo's log: couldn't read %s (%v)\n", apolloLogPath(), err)
		return b.String()
	}
	lines := strings.Split(string(bytes.ReplaceAll(raw, []byte("\r"), nil)), "\n")
	// Start from the last stream: the last line where a session began
	start := 0
	for i := len(lines) - 1; i >= 0; i-- {
		l := strings.ToLower(lines[i])
		if strings.Contains(l, "new streaming session") || strings.Contains(l, "client connected") || strings.Contains(l, "detecting monitors") {
			start = i
			if strings.Contains(l, "new streaming session") || strings.Contains(l, "client connected") {
				break
			}
		}
	}
	if start > 0 {
		// The setup just before the session (monitor and encoder probing) matters too
		start -= 120
		if start < 0 {
			start = 0
		}
	}
	b.WriteString("\nFrom Apollo's log, last stream:\n")
	kept := 0
	for _, l := range lines[start:] {
		low := strings.ToLower(l)
		for _, k := range diagKeywords {
			if strings.Contains(low, k) {
				b.WriteString(strings.TrimSpace(l))
				b.WriteString("\n")
				kept++
				break
			}
		}
		if kept >= 250 {
			b.WriteString("(more lines left out)\n")
			break
		}
	}
	if kept == 0 {
		b.WriteString("(nothing about capture or priority found; stream once, then try again)\n")
	}
	return b.String()
}
