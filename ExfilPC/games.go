package main

// Game tiles: Exfil PC finds the games installed on this PC (Steam, Epic and
// Battlestate's launcher) and adds each one the person picks to Apollo's app
// list, with its cover art. The phone then shows a tile per game, knows which
// game it's streaming, and can match its look to it.
//
// Launchers: a tile only has to say which game it is; it doesn't have to
// start the game itself. Steam and Epic tiles start the game directly
// (through the store's own link). Tarkov's tile opens the BSG Launcher,
// where one tap on Play starts the game. Every tile is "detached", so the
// stream keeps going while the launcher hands over to the game.

import (
	"bufio"
	"bytes"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	_ "image/jpeg"
	"image/png"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

// Game is one game found on this PC.
type Game struct {
	ID      string `json:"id"`    // "steam-1086940", "epic-Fortnite", "bsg-tarkov"
	Name    string `json:"name"`  // as the tile will say
	Store   string `json:"store"` // Steam, Epic, Battlestate
	Note    string `json:"note,omitempty"`
	HasArt  bool   `json:"hasArt"`
	OnPhone bool   `json:"onPhone"` // already a tile in Apollo

	launch string // URL or exe path Apollo runs (detached)
	cover  string // source image for the tile, if any
	// iconFrom is a program whose icon makes the tile when there's no cover
	iconFrom string
}

// InstalledApp is one entry from Windows' installed programs list.
type InstalledApp struct {
	Name     string
	Location string
	Icon     string
}

// ---------------------------------------------------------------- finding games

func detectGames() []Game {
	var games []Game
	games = append(games, steamGames(sysSteamPath())...)
	games = append(games, epicGames(sysEpicManifestDir())...)
	games = append(games, bsgGames(sysInstalledApps())...)

	tiles := map[string]bool{}
	if apps, err := readApolloAppsFile(); err == nil {
		for _, a := range apps.apps() {
			tiles[strings.ToLower(appName(a))] = true
		}
	}
	seen := map[string]bool{}
	out := games[:0]
	for _, g := range games {
		key := strings.ToLower(g.Name)
		if seen[key] {
			continue
		}
		seen[key] = true
		g.OnPhone = tiles[key]
		out = append(out, g)
	}
	sort.SliceStable(out, func(i, j int) bool { return strings.ToLower(out[i].Name) < strings.ToLower(out[j].Name) })
	return out
}

// Steam: libraryfolders.vdf lists the library folders; each has
// steamapps/appmanifest_<id>.acf per installed app.

var vdfPair = regexp.MustCompile(`^\s*"([^"]+)"\s+"((?:[^"\\]|\\.)*)"`)

// vdfValues returns every "key" "value" pair in a VDF/ACF file, in order.
func vdfValues(text string) [][2]string {
	var out [][2]string
	sc := bufio.NewScanner(strings.NewReader(text))
	sc.Buffer(make([]byte, 1<<20), 1<<20)
	for sc.Scan() {
		if m := vdfPair.FindStringSubmatch(sc.Text()); m != nil {
			out = append(out, [2]string{strings.ToLower(m[1]), strings.ReplaceAll(m[2], `\\`, `\`)})
		}
	}
	return out
}

// Not games: Steam's runtimes, redistributables and tools
var steamSkipIDs = map[string]bool{
	"228980": true, "1070560": true, "1391110": true, "1628350": true, "1493710": true,
	"1826330": true, "2180100": true, "2348590": true, "1161040": true, "250820": true,
}
var steamSkipWords = []string{"redistributable", "runtime", "proton", "sdk", "dedicated server", "soundtrack", "steamvr", "benchmark", "wallpaper engine"}

func steamGames(steamDir string) []Game {
	if steamDir == "" {
		return nil
	}
	libs := []string{steamDir}
	if b, err := os.ReadFile(filepath.Join(steamDir, "steamapps", "libraryfolders.vdf")); err == nil {
		for _, kv := range vdfValues(string(b)) {
			if kv[0] == "path" && !strings.EqualFold(filepath.Clean(kv[1]), filepath.Clean(steamDir)) {
				libs = append(libs, kv[1])
			}
		}
	}
	var games []Game
	for _, lib := range libs {
		manifests, _ := filepath.Glob(filepath.Join(lib, "steamapps", "appmanifest_*.acf"))
		for _, m := range manifests {
			b, err := os.ReadFile(m)
			if err != nil {
				continue
			}
			var id, name string
			for _, kv := range vdfValues(string(b)) {
				switch kv[0] {
				case "appid":
					if id == "" {
						id = kv[1]
					}
				case "name":
					if name == "" {
						name = kv[1]
					}
				}
			}
			if id == "" || name == "" || steamSkipIDs[id] || hasAny(strings.ToLower(name), steamSkipWords) {
				continue
			}
			g := Game{ID: "steam-" + id, Name: name, Store: "Steam", launch: "steam://rungameid/" + id}
			g.cover = steamCover(steamDir, id)
			g.HasArt = g.cover != ""
			games = append(games, g)
		}
	}
	return games
}

// steamCover finds the tall library art Steam keeps for an installed game.
// Older clients: librarycache/<id>_library_600x900.jpg; newer ones keep it
// under librarycache/<id>/ (sometimes in a hashed subfolder).
func steamCover(steamDir, id string) string {
	cache := filepath.Join(steamDir, "appcache", "librarycache")
	for _, p := range []string{
		filepath.Join(cache, id+"_library_600x900.jpg"),
		filepath.Join(cache, id, "library_600x900.jpg"),
	} {
		if sysFileExists(p) {
			return p
		}
	}
	if m, _ := filepath.Glob(filepath.Join(cache, id, "*", "library_600x900.jpg")); len(m) > 0 {
		return m[0]
	}
	// No tall cover downloaded: the wide header still makes a good card
	for _, p := range []string{
		filepath.Join(cache, id+"_header.jpg"),
		filepath.Join(cache, id, "header.jpg"),
	} {
		if sysFileExists(p) {
			return p
		}
	}
	if m, _ := filepath.Glob(filepath.Join(cache, id, "*", "header.jpg")); len(m) > 0 {
		return m[0]
	}
	return ""
}

// Epic: one JSON .item file per installed game.
func epicGames(manifestDir string) []Game {
	if manifestDir == "" {
		return nil
	}
	items, _ := filepath.Glob(filepath.Join(manifestDir, "*.item"))
	var games []Game
	for _, it := range items {
		b, err := os.ReadFile(it)
		if err != nil {
			continue
		}
		var m struct {
			DisplayName, AppName, CatalogNamespace, CatalogItemId string
			InstallLocation, LaunchExecutable                     string
			AppCategories                                         []string
		}
		if json.Unmarshal(b, &m) != nil || m.DisplayName == "" || m.AppName == "" {
			continue
		}
		game := len(m.AppCategories) == 0
		for _, c := range m.AppCategories {
			if c == "games" {
				game = true
			}
		}
		if !game || hasAny(strings.ToLower(m.DisplayName), steamSkipWords) {
			continue
		}
		launch := fmt.Sprintf("com.epicgames.launcher://apps/%s%%3A%s%%3A%s?action=launch&silent=true", m.CatalogNamespace, m.CatalogItemId, m.AppName)
		g := Game{ID: "epic-" + m.AppName, Name: m.DisplayName, Store: "Epic", launch: launch}
		if m.InstallLocation != "" && m.LaunchExecutable != "" {
			g.iconFrom = filepath.Join(m.InstallLocation, m.LaunchExecutable)
		}
		games = append(games, g)
	}
	return games
}

// Battlestate: Tarkov and Arena start from the BSG Launcher, which has no
// way to start a game by itself. Their tiles open the launcher and the person
// presses Play. Exfil PC deliberately doesn't press it for them: nothing here
// automates anything in or around a game with anti-cheat.
func bsgGames(apps []InstalledApp) []Game {
	launcher := ""
	var tarkov, arena bool
	var tarkovIcon, arenaIcon string
	for _, a := range apps {
		n := strings.ToLower(a.Name)
		switch {
		case strings.Contains(n, "bsglauncher") || strings.Contains(n, "bsg launcher") || strings.Contains(n, "battlestate games launcher"):
			if a.Location != "" {
				launcher = filepath.Join(a.Location, "BsgLauncher.exe")
			}
		case strings.Contains(n, "arena") && strings.Contains(n, "tarkov"):
			arena = true
			arenaIcon = a.Icon
		case strings.Contains(n, "escape from tarkov") || strings.Contains(n, "escapefromtarkov"):
			tarkov = true
			tarkovIcon = a.Icon
			if tarkovIcon == "" && a.Location != "" {
				tarkovIcon = filepath.Join(a.Location, "EscapeFromTarkov.exe")
			}
		}
	}
	if launcher == "" || !sysFileExists(launcher) {
		for _, p := range []string{`C:\Battlestate Games\BsgLauncher\BsgLauncher.exe`, filepath.Join(sysProgramFiles(), "Battlestate Games", "BsgLauncher", "BsgLauncher.exe")} {
			if sysFileExists(p) {
				launcher = p
				break
			}
		}
	}
	if launcher == "" || !sysFileExists(launcher) {
		return nil
	}
	note := "Opens the BSG Launcher. Press Play there to start the game."
	var games []Game
	if tarkov || !arena {
		games = append(games, Game{ID: "bsg-tarkov", Name: "Escape from Tarkov", Store: "Battlestate", Note: note, launch: launcher, iconFrom: firstNonEmpty(tarkovIcon, launcher)})
	}
	if arena {
		games = append(games, Game{ID: "bsg-arena", Name: "Escape from Tarkov: Arena", Store: "Battlestate", Note: note, launch: launcher, iconFrom: firstNonEmpty(arenaIcon, launcher)})
	}
	return games
}

func hasAny(s string, words []string) bool {
	for _, w := range words {
		if strings.Contains(s, w) {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------- Apollo's app list

// apolloAppsFile is Apollo's apps.json (or the file sunshine.conf points to).
type apolloAppsFile map[string]any

func apolloAppsPath() string {
	if p := strings.TrimSpace(readApolloConf()["file_apps"]); p != "" {
		if !filepath.IsAbs(p) {
			p = filepath.Join(apolloConfDir(), p)
		}
		return p
	}
	return filepath.Join(apolloConfDir(), "apps.json")
}

func readApolloAppsFile() (apolloAppsFile, error) {
	b, err := os.ReadFile(apolloAppsPath())
	if err != nil {
		return nil, err
	}
	var f apolloAppsFile
	if err := json.Unmarshal(b, &f); err != nil {
		return nil, fmt.Errorf("Apollo's app list can't be read: %w", err)
	}
	return f, nil
}

func (f apolloAppsFile) apps() []map[string]any {
	raw, _ := f["apps"].([]any)
	out := make([]map[string]any, 0, len(raw))
	for _, r := range raw {
		if m, ok := r.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

func (f apolloAppsFile) setApps(apps []map[string]any) {
	raw := make([]any, len(apps))
	for i, a := range apps {
		raw[i] = a
	}
	f["apps"] = raw
}

func appName(a map[string]any) string { s, _ := a["name"].(string); return s }

func writeApolloAppsFile(f apolloAppsFile) (backup string, err error) {
	path := apolloAppsPath()
	if old, err := os.ReadFile(path); err == nil {
		dir := filepath.Join(sysDataDir(), "backups")
		_ = os.MkdirAll(dir, 0o755)
		backup = filepath.Join(dir, "apps-"+time.Now().Format("20060102-150405")+".json")
		if err := os.WriteFile(backup, old, 0o644); err != nil {
			return "", err
		}
	}
	b, err := json.MarshalIndent(f, "", "    ")
	if err != nil {
		return "", err
	}
	tmp := path + ".exfil-tmp"
	if err := os.WriteFile(tmp, b, 0o644); err != nil {
		return "", err
	}
	return backup, os.Rename(tmp, path)
}

func newUUID() string {
	b := make([]byte, 16)
	_, _ = rand.Read(b)
	b[6] = b[6]&0x0f | 0x40
	b[8] = b[8]&0x3f | 0x80
	h := strings.ToUpper(hex.EncodeToString(b))
	return h[0:8] + "-" + h[8:12] + "-" + h[12:16] + "-" + h[16:20] + "-" + h[20:]
}

// tileCover converts a game's art to the PNG Apollo wants, next to its config.
func tileCover(g Game) string {
	img := coverImage(g)
	if img == nil {
		return ""
	}
	out, err := saveTileCover(g, img)
	if err != nil {
		return ""
	}
	return out
}

// saveTileCover writes the picture where Apollo reads tile pictures from.
func saveTileCover(g Game, img image.Image) (string, error) {
	dir := filepath.Join(apolloConfDir(), "covers")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return "", err
	}
	out := filepath.Join(dir, "exfil-"+safeFileName(g.ID)+".png")
	f, err := os.Create(out)
	if err != nil {
		return "", err
	}
	if err := png.Encode(f, img); err != nil {
		f.Close()
		return "", err
	}
	return out, f.Close()
}

// coverImage is the game's cover picture, or else a card made from its
// program's icon, or nil.
func coverImage(g Game) image.Image {
	img, _ := coverImageWhy(g)
	return img
}

// coverImageWhy also says, in plain words, why there's no picture.
func coverImageWhy(g Game) (image.Image, string) {
	why := ""
	if g.cover != "" {
		if in, err := os.Open(g.cover); err == nil {
			img, _, err := image.Decode(in)
			in.Close()
			if err == nil {
				if b := img.Bounds(); b.Dx() > b.Dy() {
					return widePoster(img, g.Name), "" // a wide header: put it on a card
				}
				return img, ""
			}
			why = "Its cover picture couldn't be read"
		} else {
			why = "Its cover picture couldn't be opened"
		}
	}
	if g.iconFrom != "" {
		icon, err := sysExeIcon(g.iconFrom)
		if err == nil {
			return iconPoster(icon, g.Name), ""
		}
		why = "Couldn't read the game's icon: " + err.Error()
	}
	if why == "" {
		switch g.Store {
		case "Steam":
			why = "Steam hasn't downloaded this game's library picture. Open the game's page in your Steam library once, then press Update pictures."
		default:
			why = "No picture or program icon found for it"
		}
	}
	return nil, why
}

var (
	artMu    sync.Mutex
	artCache = map[string][]byte{}
)

// gameArtPNG is the tile picture for one detected game, made once and kept.
func gameArtPNG(id string) ([]byte, string) {
	artMu.Lock()
	if b, ok := artCache[id]; ok {
		artMu.Unlock()
		return b, ""
	}
	artMu.Unlock()
	for _, g := range detectGames() {
		if g.ID != id {
			continue
		}
		img, why := coverImageWhy(g)
		if img == nil {
			return nil, why
		}
		var buf bytes.Buffer
		if png.Encode(&buf, img) != nil {
			return nil, "Couldn't make the picture"
		}
		artMu.Lock()
		artCache[id] = buf.Bytes()
		artMu.Unlock()
		return buf.Bytes(), ""
	}
	return nil, "Game not found"
}

func firstNonEmpty(s ...string) string {
	for _, v := range s {
		if v != "" {
			return v
		}
	}
	return ""
}

var unsafeChars = regexp.MustCompile(`[^A-Za-z0-9._-]+`)

func safeFileName(s string) string { return unsafeChars.ReplaceAllString(s, "_") }

// gameTile is the Apollo entry for a game.
func gameTile(g Game) map[string]any {
	t := map[string]any{
		"name":          g.Name,
		"uuid":          newUUID(),
		"detached":      []any{g.launch},
		"auto-detach":   "true",
		"wait-all":      "true",
		"exit-timeout":  "5",
		"exfil-game-id": g.ID, // lets Exfil PC tell its own tiles apart
	}
	if img := tileCover(g); img != "" {
		t["image-path"] = img
	}
	if !strings.Contains(g.launch, "://") {
		t["working-dir"] = filepath.Dir(g.launch)
	}
	return t
}

// changeGameTiles adds tiles for the games in add and removes the tiles Exfil
// PC made for the games in remove, then restarts Apollo so the phone sees them.
func (a *App) changeGameTiles(logf func(string, ...any), add, remove []string) error {
	return a.changeGameTilesArt(logf, add, remove, false)
}

// changeGameTilesArt is changeGameTiles; with redoArt it also remakes the
// picture of every tile that is one of this PC's games, saying how each went.
func (a *App) changeGameTilesArt(logf func(string, ...any), add, remove []string, redoArt bool) error {
	if !apolloInstalled() {
		return errors.New("Apollo isn't installed yet. Press Set up this PC first.")
	}
	if a.isStreaming() {
		return errors.New("A phone is streaming. Change the game tiles when it's done, because Apollo has to restart.")
	}
	f, err := readApolloAppsFile()
	if errors.Is(err, os.ErrNotExist) {
		f = apolloAppsFile{"env": map[string]any{}, "apps": []any{map[string]any{"name": "Desktop", "image-path": "desktop.png"}}}
	} else if err != nil {
		return err
	}
	found := map[string]Game{}
	byName := map[string]Game{}
	for _, g := range detectGames() {
		found[g.ID] = g
		byName[strings.ToLower(g.Name)] = g
	}
	drop := map[string]bool{}
	for _, id := range remove {
		drop[id] = true
	}
	apps := f.apps()
	kept := apps[:0]
	for _, app := range apps {
		id, _ := app["exfil-game-id"].(string)
		if id != "" && drop[id] {
			logf("Removing %s", appName(app))
			continue
		}
		kept = append(kept, app)
	}
	have := map[string]bool{}
	for _, app := range kept {
		have[strings.ToLower(appName(app))] = true
		// Tiles added before Exfil PC made art from program icons: give them a
		// picture now (Apollo restarts below anyway). A fresh uuid makes it a new
		// app to the phone, which then fetches the picture instead of keeping
		// the blank one it saved.
		id, _ := app["exfil-game-id"].(string)
		g, ok := found[id]
		if !ok && redoArt {
			// A tile made some other way (Apollo's own page, an older Exfil PC)
			g, ok = byName[strings.ToLower(appName(app))]
		}
		img, _ := app["image-path"].(string)
		missing := img == "" || !sysFileExists(img)
		if !ok || !(redoArt || (id != "" && missing)) {
			continue
		}
		pic, why := coverImageWhy(g)
		if pic == nil {
			logf("No picture for %s: %s", appName(app), why)
			continue
		}
		out, err := saveTileCover(g, pic)
		if err != nil {
			logf("Couldn't save the picture for %s: %v", appName(app), err)
			continue
		}
		logf("Picture ready for %s", appName(app))
		app["image-path"] = out
		app["uuid"] = newUUID()
	}
	added := 0
	for _, id := range add {
		g, ok := found[id]
		if !ok || have[strings.ToLower(g.Name)] {
			continue
		}
		logf("Adding %s", g.Name)
		kept = append(kept, gameTile(g))
		have[strings.ToLower(g.Name)] = true
		added++
	}
	f.setApps(kept)
	backup, err := writeApolloAppsFile(f)
	if err != nil {
		return fmt.Errorf("couldn't save Apollo's app list: %w", err)
	}
	if backup != "" {
		logf("Old app list backed up to %s", backup)
	}
	if err := restartApollo(logf); err != nil {
		return err
	}
	logf("The phone shows the new tiles the next time it opens this PC")
	return nil
}

// queueGameTiles remembers tiles picked during a stream, to add or remove once
// it ends. A later pick for the same game replaces the earlier one.
func (a *App) queueGameTiles(add, remove []string) {
	a.mu.Lock()
	if a.pendingGames == nil {
		a.pendingGames = map[string]bool{}
	}
	for _, id := range add {
		a.pendingGames[id] = true
	}
	for _, id := range remove {
		a.pendingGames[id] = false
	}
	n := len(a.pendingGames)
	a.mu.Unlock()
	logLine(fmt.Sprintf("Game tiles: %d change%s waiting for the stream to end", n, plural(n)))
	a.poke(false)
}

// applyPendingGames makes the waiting tile changes once no phone has been
// streaming for a few seconds (so a quick reconnect isn't cut off).
func (a *App) applyPendingGames() {
	a.mu.Lock()
	ready := len(a.pendingGames) > 0 && !a.status.Stream.Active &&
		!a.streamEndedAt.IsZero() && time.Since(a.streamEndedAt) >= 8*time.Second &&
		(a.job == nil || !a.job.Running)
	if !ready {
		a.mu.Unlock()
		return
	}
	var add, remove []string
	for id, on := range a.pendingGames {
		if on {
			add = append(add, id)
		} else {
			remove = append(remove, id)
		}
	}
	a.pendingGames = nil
	a.mu.Unlock()

	title := "Adding the game tiles you picked during the stream"
	if len(add) == 0 {
		title = "Removing the game tiles you picked during the stream"
	}
	if err := a.startJob("games", title, func(l func(string, ...any)) error { return a.changeGameTiles(l, add, remove) }); err != nil {
		// Busy or not set up yet: put them back and try again on the next check
		a.queueGameTiles(add, remove)
	}
}

// tilesMissingArt says whether a tile Exfil PC made has no picture though
// one can be made for its game.
func tilesMissingArt() bool {
	f, err := readApolloAppsFile()
	if err != nil {
		return false
	}
	var found map[string]Game
	for _, app := range f.apps() {
		id, _ := app["exfil-game-id"].(string)
		img, _ := app["image-path"].(string)
		if id == "" || (img != "" && sysFileExists(img)) {
			continue
		}
		if found == nil {
			found = map[string]Game{}
			for _, g := range detectGames() {
				found[g.ID] = g
			}
		}
		if g, ok := found[id]; ok {
			if pic, _ := coverImageWhy(g); pic != nil {
				return true
			}
		}
	}
	return false
}

// queueArt makes the tile pictures as soon as no phone is streaming.
func (a *App) queueArt(redo bool) {
	a.mu.Lock()
	a.artPending = true
	a.artRedo = a.artRedo || redo
	a.mu.Unlock()
	logLine("Game pictures: waiting for the stream to end")
	a.poke(false)
}

// applyPendingArt makes waiting tile pictures, like applyPendingGames. It
// also checks once per run for tiles without one, so pictures appear after
// an update without anyone pressing anything.
func (a *App) applyPendingArt() {
	a.mu.Lock()
	idle := !a.status.Stream.Active && !a.streamEndedAt.IsZero() &&
		time.Since(a.streamEndedAt) >= 8*time.Second &&
		(a.job == nil || !a.job.Running) && len(a.pendingGames) == 0
	check := idle && !a.artChecked && !a.artPending
	if check {
		a.artChecked = true
	}
	a.mu.Unlock()
	if !idle || !apolloInstalled() || !termsAgreed() {
		return
	}
	if check && tilesMissingArt() {
		a.mu.Lock()
		a.artPending = true
		a.mu.Unlock()
	}
	a.mu.Lock()
	if !a.artPending {
		a.mu.Unlock()
		return
	}
	redo := a.artRedo
	a.artPending, a.artRedo = false, false
	a.mu.Unlock()
	if err := a.startJob("games", "Updating game pictures", func(l func(string, ...any)) error { return a.changeGameTilesArt(l, nil, nil, redo) }); err != nil {
		a.mu.Lock()
		a.artPending = true
		a.artRedo = a.artRedo || redo
		a.mu.Unlock()
	}
}

func (a *App) isStreaming() bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.status.Stream.Active
}
