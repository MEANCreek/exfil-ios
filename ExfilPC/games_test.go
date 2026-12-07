package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func write(t *testing.T, path, text string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestVDFValues(t *testing.T) {
	got := vdfValues("\"AppState\"\n{\n\t\"appid\"\t\t\"1086940\"\n\t\"name\"\t\t\"Baldur's \\\"Gate\\\" 3\"\n}\n")
	if len(got) != 2 || got[0] != [2]string{"appid", "1086940"} || got[1][0] != "name" {
		t.Fatalf("got %q", got)
	}
}

func steamLibrary(t *testing.T) string {
	steam := t.TempDir()
	lib2 := t.TempDir()
	vdf := fmt.Sprintf("\"libraryfolders\"\n{\n\t\"0\"\n\t{\n\t\t\"path\"\t\t\"%s\"\n\t}\n\t\"1\"\n\t{\n\t\t\"path\"\t\t\"%s\"\n\t}\n}\n",
		strings.ReplaceAll(steam, `\`, `\\`), strings.ReplaceAll(lib2, `\`, `\\`))
	write(t, filepath.Join(steam, "steamapps", "libraryfolders.vdf"), vdf)
	acf := func(dir, id, name string) {
		write(t, filepath.Join(dir, "steamapps", "appmanifest_"+id+".acf"),
			fmt.Sprintf("\"AppState\"\n{\n\t\"appid\"\t\t\"%s\"\n\t\"name\"\t\t\"%s\"\n}\n", id, name))
	}
	acf(steam, "1086940", "Baldur's Gate 3")
	acf(steam, "228980", "Steamworks Common Redistributables")
	acf(lib2, "2440510", "Forza Motorsport")
	return steam
}

func TestSteamGamesSkipsToolsAndReadsEveryLibrary(t *testing.T) {
	games := steamGames(steamLibrary(t))
	names := map[string]Game{}
	for _, g := range games {
		names[g.Name] = g
	}
	if len(games) != 2 {
		t.Fatalf("want 2 games, got %+v", games)
	}
	bg := names["Baldur's Gate 3"]
	if bg.ID != "steam-1086940" || bg.launch != "steam://rungameid/1086940" {
		t.Fatalf("Baldur's Gate 3: %+v", bg)
	}
	if _, ok := names["Forza Motorsport"]; !ok {
		t.Fatal("missed the second library")
	}
}

func TestEpicGamesKeepsOnlyGames(t *testing.T) {
	dir := t.TempDir()
	write(t, filepath.Join(dir, "a.item"), `{"DisplayName":"Fortnite","AppName":"Fortnite","CatalogNamespace":"fn","CatalogItemId":"4fe7","AppCategories":["public","games","applications"]}`)
	write(t, filepath.Join(dir, "b.item"), `{"DisplayName":"Unreal Engine","AppName":"UE_5","CatalogNamespace":"ue","CatalogItemId":"x","AppCategories":["engines"]}`)
	write(t, filepath.Join(dir, "c.item"), `not json`)
	games := epicGames(dir)
	if len(games) != 1 || games[0].Name != "Fortnite" {
		t.Fatalf("got %+v", games)
	}
	if want := "com.epicgames.launcher://apps/fn%3A4fe7%3AFortnite?action=launch&silent=true"; games[0].launch != want {
		t.Fatalf("launch %q", games[0].launch)
	}
}

func TestBSGTilesOpenTheLauncher(t *testing.T) {
	dir := t.TempDir()
	exe := filepath.Join(dir, "BsgLauncher.exe")
	write(t, exe, "")
	games := bsgGames([]InstalledApp{{Name: "BsgLauncher", Location: dir}, {Name: "EscapeFromTarkov"}, {Name: "Escape from Tarkov: Arena"}})
	if len(games) != 2 {
		t.Fatalf("want Tarkov and Arena, got %+v", games)
	}
	for _, g := range games {
		if g.launch != exe || g.Note == "" {
			t.Fatalf("%s: %+v", g.Name, g)
		}
	}
	if got := bsgGames([]InstalledApp{{Name: "EscapeFromTarkov"}}); len(got) != 0 && !sysFileExists(`C:\Battlestate Games\BsgLauncher\BsgLauncher.exe`) {
		t.Fatalf("no launcher, but got %+v", got)
	}
}

func TestGameTileIsDetached(t *testing.T) {
	url := gameTile(Game{ID: "steam-1", Name: "X", launch: "steam://rungameid/1"})
	if url["auto-detach"] != "true" || url["exfil-game-id"] != "steam-1" || url["working-dir"] != nil {
		t.Fatalf("url tile: %v", url)
	}
	if d, _ := url["detached"].([]any); len(d) != 1 || d[0] != "steam://rungameid/1" {
		t.Fatalf("detached: %v", url["detached"])
	}
	exe := gameTile(Game{ID: "bsg-tarkov", Name: "Escape from Tarkov", launch: filepath.Join("games", "BsgLauncher", "BsgLauncher.exe")})
	if exe["working-dir"] != filepath.Join("games", "BsgLauncher") {
		t.Fatalf("exe tile: %v", exe)
	}
	if exe["uuid"] == url["uuid"] {
		t.Fatal("tiles share a uuid")
	}
}
