//go:build !windows

package main

import (
	"testing"
	"time"
)

// On the pretend PC: add two tiles, then remove one, and check apps.json each time.
func TestChangeGameTilesOnPretendPC(t *testing.T) {
	mockInstallApollo()
	a := &App{}
	logf := func(f string, v ...any) { t.Logf(f, v...) }

	if err := a.changeGameTiles(logf, []string{"steam-1086940", "bsg-tarkov", "steam-1086940"}, nil); err != nil {
		t.Fatal(err)
	}
	names := func() map[string]map[string]any {
		f, err := readApolloAppsFile()
		if err != nil {
			t.Fatal(err)
		}
		out := map[string]map[string]any{}
		for _, app := range f.apps() {
			if _, dup := out[appName(app)]; dup {
				t.Fatalf("%s is listed twice", appName(app))
			}
			out[appName(app)] = app
		}
		return out
	}
	got := names()
	if got["Desktop"] == nil || got["Baldur's Gate 3"] == nil || got["Escape from Tarkov"] == nil {
		t.Fatalf("after adding: %v", got)
	}
	if p, _ := got["Baldur's Gate 3"]["image-path"].(string); p == "" {
		t.Fatal("Baldur's Gate 3 has no cover")
	}
	for _, g := range detectGames() {
		if (g.ID == "steam-1086940" || g.ID == "bsg-tarkov") != g.OnPhone {
			t.Fatalf("%s onPhone = %v", g.Name, g.OnPhone)
		}
	}

	if err := a.changeGameTiles(logf, nil, []string{"bsg-tarkov"}); err != nil {
		t.Fatal(err)
	}
	got = names()
	if got["Escape from Tarkov"] != nil || got["Baldur's Gate 3"] == nil || got["Desktop"] == nil {
		t.Fatalf("after removing: %v", got)
	}

	a.status.Stream.Active = true
	if err := a.changeGameTiles(logf, []string{"epic-Fortnite"}, nil); err == nil {
		t.Fatal("changed tiles mid-stream")
	}
}

// Picked during a stream: nothing changes until the stream has been over for a
// few seconds, then the tiles are added.
func TestGameTilesPickedDuringStream(t *testing.T) {
	mockInstallApollo()
	before := getSettings().TermsAccepted
	defer setSetting(func(s *Settings) { s.TermsAccepted = before })
	setSetting(func(s *Settings) { s.TermsAccepted = termsVersion() })

	a := &App{kick: make(chan struct{}, 1)}
	onPhone := func(id string) bool {
		for _, g := range detectGames() {
			if g.ID == id {
				return g.OnPhone
			}
		}
		return false
	}
	if onPhone("epic-Fortnite") {
		t.Fatal("Fortnite is already a tile")
	}

	a.status.Stream.Active = true
	a.queueGameTiles([]string{"epic-Fortnite"}, nil)
	a.applyPendingGames()
	if onPhone("epic-Fortnite") || len(a.pendingGames) != 1 {
		t.Fatal("changed tiles mid-stream")
	}

	// Stream just ended: still waits, in case the phone reconnects
	a.status.Stream.Active = false
	a.streamEndedAt = time.Now()
	a.applyPendingGames()
	if len(a.pendingGames) != 1 {
		t.Fatal("didn't wait after the stream ended")
	}

	a.streamEndedAt = time.Now().Add(-10 * time.Second)
	a.applyPendingGames()
	for i := 0; i < 50 && (a.job == nil || a.job.Running); i++ {
		time.Sleep(100 * time.Millisecond)
	}
	if a.job == nil || a.job.Error != "" || !onPhone("epic-Fortnite") || len(a.pendingGames) != 0 {
		t.Fatalf("not added after the stream: job=%+v pending=%v", a.job, a.pendingGames)
	}
}

// A tile made without a picture (as by Exfil PC 0.2.10, or pressed during a
// stream) gets one on its own once no phone is streaming.
func TestMissingPicturesMadeAutomatically(t *testing.T) {
	mockInstallApollo()
	before := getSettings().TermsAccepted
	defer setSetting(func(s *Settings) { s.TermsAccepted = before })
	setSetting(func(s *Settings) { s.TermsAccepted = termsVersion() })

	a := &App{kick: make(chan struct{}, 1)}
	logf := func(f string, v ...any) { t.Logf(f, v...) }
	if err := a.changeGameTiles(logf, []string{"bsg-tarkov"}, nil); err != nil {
		t.Fatal(err)
	}
	// Take the picture away, like the PC Parker tested on
	f, _ := readApolloAppsFile()
	for _, app := range f.apps() {
		if app["exfil-game-id"] == "bsg-tarkov" {
			delete(app, "image-path")
		}
	}
	if _, err := writeApolloAppsFile(f); err != nil {
		t.Fatal(err)
	}
	if !tilesMissingArt() {
		t.Fatal("missing picture not noticed")
	}
	picture := func() string {
		f, _ := readApolloAppsFile()
		for _, app := range f.apps() {
			if app["exfil-game-id"] == "bsg-tarkov" {
				p, _ := app["image-path"].(string)
				return p
			}
		}
		return ""
	}

	a.status.Stream.Active = true
	a.applyPendingArt()
	if picture() != "" || a.artChecked {
		t.Fatal("touched tiles mid-stream")
	}
	a.status.Stream.Active = false
	a.streamEndedAt = time.Now().Add(-10 * time.Second)
	a.applyPendingArt()
	for i := 0; i < 50 && (a.job == nil || a.job.Running); i++ {
		time.Sleep(100 * time.Millisecond)
	}
	if p := picture(); p == "" || !sysFileExists(p) {
		t.Fatalf("no picture made: job=%+v", a.job)
	}
	if tilesMissingArt() {
		t.Fatal("still missing")
	}

	// Pressed during a stream: waits, then remakes them
	a.status.Stream.Active = true
	a.queueArt(true)
	a.applyPendingArt()
	if !a.artPending {
		t.Fatal("ran mid-stream")
	}
	a.status.Stream.Active = false
	a.applyPendingArt()
	for i := 0; i < 50 && (a.job == nil || a.job.Running); i++ {
		time.Sleep(100 * time.Millisecond)
	}
	if a.artPending || a.job == nil || a.job.Error != "" {
		t.Fatalf("queued pictures not made: job=%+v", a.job)
	}
}
