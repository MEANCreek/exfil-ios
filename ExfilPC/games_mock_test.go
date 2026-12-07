//go:build !windows

package main

import "testing"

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
