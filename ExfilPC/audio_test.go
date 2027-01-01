//go:build !windows

package main

import (
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestSoundSources(t *testing.T) {
	got := strings.Join(audioDeviceNames(soundSources(beacnPC)), "|")
	if got != "System (BEACN Studio)|Game (BEACN Studio)|Mic Relay (Do Not Use) (BEACN Studio)|LDM Relay (Do Not Use) (BEACN Studio)|Headphones (BEACN Studio)" {
		t.Errorf("menu: %s", got)
	}
	if d, ok := silentOutput(beacnPC); !ok || d.ID != beacnPC[3].ID {
		t.Errorf("silent output: %+v %v", d, ok)
	}
	if _, ok := silentOutput(beacnPC[:2]); ok {
		t.Error("found a silent output that isn't there")
	}
	if d, ok := findAudioDevice(beacnPC, "{0.0.1.00000000}.{DDDD}"); !ok || !d.Input {
		t.Errorf("by id: %+v %v", d, ok)
	}
}

func TestAudioSinkConf(t *testing.T) {
	const id = "{0.0.0.00000000}.{29dd7668-45b2-4846-882d-950f55bf7eb8}"
	in := "sunshine_name = PC\r\nvirtual_sink = Mine\r\n"
	out := mergeConf(in, map[string]string{audioSinkKey: id})
	if got := parseConf(out); got[audioSinkKey] != id || got["virtual_sink"] != "Mine" {
		t.Fatalf("got %v", got)
	}
	if back := mergeConf(out, map[string]string{audioSinkKey: ""}); back != in {
		t.Fatalf("back to default should leave the file as it was, got %q", back)
	}
	// Applying a stream profile must never touch the pick
	if _, managed := desiredConf(profiles[0], nil)[audioSinkKey]; managed {
		t.Fatal("audio_sink must stay out of the tuning keys")
	}
}

func TestSoundCheckPick(t *testing.T) {
	ldm := beacnPC[4]
	if c := soundCheckFor(true, beacnPC, nil, planSound(beacnPC, soundDefault)); c.State != "ok" || !strings.Contains(c.Detail, "default output") {
		t.Errorf("no pick: %+v", c)
	}
	if c := soundCheckFor(true, beacnPC, nil, planSound(beacnPC, ldm.ID)); c.State != "ok" || c.Summary != ldm.Name {
		t.Errorf("picked: %+v", c)
	}
	if c := soundCheckFor(true, beacnPC, nil, planSound(beacnPC, "gone")); c.State != "warn" {
		t.Errorf("missing pick: %+v", c)
	}
	noSteam := []AudioDevice{beacnPC[0], ldm}
	if c := soundCheckFor(true, noSteam, nil, planSound(noSteam, ldm.ID)); c.State != "warn" {
		t.Errorf("no silent output: %+v", c)
	}
	if c := soundCheckFor(true, []AudioDevice{ldm}, nil, planSound([]AudioDevice{ldm}, soundDefault)); c.State != "fail" {
		t.Errorf("no outputs: %+v", c)
	}
}

func outs(names ...string) []AudioDevice {
	var d []AudioDevice
	for _, n := range names {
		d = append(d, AudioDevice{ID: n, Name: n})
	}
	return d
}

func TestFindMixer(t *testing.T) {
	p := planSound(beacnPC, soundAuto)
	var got []string
	for _, c := range p.Choices {
		got = append(got, strings.Join(audioDeviceNames(c.Devices), "+"))
	}
	// The headphone jack first; the microphone's relay never
	want := "Headphones (BEACN Studio)|LDM Relay (Do Not Use) (BEACN Studio)|System (BEACN Studio)+Game (BEACN Studio)"
	if p.Mixer != "BEACN" || strings.Join(got, "|") != want || p.label() != "Headphones (BEACN Studio)" {
		t.Fatalf("BEACN: %s, %s", p.Mixer, strings.Join(got, "|"))
	}
	// However Windows or the maker writes the brand
	if p := planSound(outs("Headphones (Beacn Studio)", "System (Beacn Studio)", "Game (Beacn Studio)"), soundAuto); p.label() != "Headphones (Beacn Studio)" || len(p.Choices) != 2 {
		t.Fatalf("Beacn: %+v", p)
	}
	for _, c := range []struct {
		mixer string
		devs  []AudioDevice
		want  int
	}{
		{"BEACN", outs("System (BEACN Mic)", "Game (BEACN Mic)", "Headphones (BEACN Mic)"), 1},
		{"Elgato Wave Link", outs("Wave Link System (Elgato Virtual Audio)", "Wave Link Game (Elgato Virtual Audio)", "Speakers (Realtek)"), 2},
		{"Astro MixAmp", outs("Speakers (2- ASTRO MixAmp Pro Game)", "Headset Earphone (4- Astro MixAmp Pro Voice)"), 2},
		{"GoXLR", outs("System (TC-Helicon GoXLR)", "Game (TC-Helicon GoXLR)", "Chat (TC-Helicon GoXLR)"), 3},
		{"SteelSeries Sonar", outs("SteelSeries Sonar - Game (SteelSeries Sonar Virtual Audio Device)", "SteelSeries Sonar - Chat (SteelSeries Sonar Virtual Audio Device)"), 2},
		{"Voicemeeter", outs("Voicemeeter Input (VB-Audio Voicemeeter VAIO)", "Voicemeeter Aux Input (VB-Audio Voicemeeter AUX VAIO)"), 2},
		{"", outs("Speakers (Realtek(R) Audio)", "Headphones (USB Audio)"), 0},
		{"", outs("Headphones (BEACN Mic)"), 0},                                    // no channels to miss
		{"", outs("Headset Earphone (Astro MixAmp Pro)"), 0},                       // one output: Apollo hears it already
		{"", outs("Headphones (Elgato Wave:3)", "Speakers (Realtek(R) Audio)"), 0}, // a microphone, not a mixer
	} {
		p := planSound(c.devs, soundAuto)
		n := 0
		if p.on() {
			n = len(p.Choices[0].Devices)
		}
		if p.Mixer != c.mixer || n != c.want {
			t.Errorf("%v: got %+v", audioDeviceNames(c.devs), p)
		}
	}
	if p := planSound(beacnPC, soundDefault); p.on() {
		t.Errorf("Windows default: %+v", p)
	}
}

func TestAutoSoundTarget(t *testing.T) {
	silent, headphones := beacnPC[3], beacnPC[5]
	channels := append(outs("System (GoXLR)", "Game (GoXLR)"), silent)
	for _, c := range []struct {
		name string
		set  Settings
		devs []AudioDevice
		sink string
		want string
	}{
		{"an output is recorded directly", Settings{}, beacnPC, "", headphones.ID},
		{"set up by 0.2.17: moves over", Settings{}, beacnPC, silent.ID, headphones.ID},
		{"already right", Settings{}, beacnPC, headphones.ID, ""},
		{"chosen on Apollo's page: left alone", Settings{}, beacnPC, "{other}", ""},
		{"yes to the mix: needs the relay", Settings{MixerSource: choiceMix}, beacnPC, headphones.ID, silent.ID},
		{"channels need the relay", Settings{}, channels, "", silent.ID},
		{"and that needs Steam", Settings{}, channels[:2], "", ""},
		{"no mixer", Settings{}, append(outs("Speakers (Realtek)"), silent), "", ""},
		{"Windows default only", Settings{StreamSound: soundDefault}, beacnPC, silent.ID, ""},
		{"a picked output", Settings{StreamSound: beacnPC[1].ID}, beacnPC, silent.ID, beacnPC[1].ID},
		{"a picked input", Settings{StreamSound: beacnPC[4].ID}, beacnPC, silent.ID, ""},
	} {
		if got, _ := autoSoundTarget(c.set, c.devs, c.sink); got.ID != c.want {
			t.Errorf("%s: got %q, want %q", c.name, got.ID, c.want)
		}
	}
}

func TestSoundWatchDirect(t *testing.T) {
	w := newSoundWatch(2)
	w.direct = true
	for i := 0; i < 100; i++ {
		// A Windows ding on the recorded output now and then, the mix playing on
		p := []float64{0, 0.2}
		if i%(watchTurns+1) == 0 {
			p[0] = 0.2
		}
		if got := w.turn(p); (got == 1) != (i%(watchTurns+1) == watchTurns) {
			t.Fatalf("turn %d: %d", i, got)
		}
	}
}

func TestRelayMix(t *testing.T) {
	var a, b relayBuffer
	fill := func(b *relayBuffer, v float32, frames int) {
		s := make([]float32, frames*relayChannels)
		for i := range s {
			s[i] = v
		}
		b.add(s)
	}
	dst := make([]float32, 240*relayChannels)
	fill(&a, 0.5, relayPrime-1)
	if a.mixInto(dst); dst[0] != 0 {
		t.Fatal("started before it had enough")
	}
	fill(&a, 0.5, 1)
	fill(&b, 0.75, relayPrime)
	a.mixInto(dst)
	b.mixInto(dst)
	if dst[0] != 1.25 || dst[len(dst)-1] != 1.25 {
		t.Fatalf("sum: %v", dst[0])
	}
	if clampSound(dst); dst[0] != 1 {
		t.Fatalf("too loud: %v", dst[0])
	}
	// A source that stops runs out and waits to be full again
	for i := 0; i < 100; i++ {
		a.mixInto(dst)
	}
	if a.frames() != 0 || a.playing {
		t.Fatalf("didn't drain: %d", a.frames())
	}
	fill(&a, 1, relayMax+1)
	if a.frames() != relayPrime {
		t.Fatalf("should skip ahead: %d", a.frames())
	}
	if p := peakOf([]float32{0.1, -0.7, 0.3}); p < 0.69 || p > 0.71 {
		t.Fatalf("peak %v", p)
	}
}

// A ten-minute stream where the source's clock runs fast or slow. Real devices
// are off by about 0.01%; this is 0.1%, delivered in 10 ms packets.
func TestRelayDrift(t *testing.T) {
	for _, off := range []int{1, 0, -1} {
		var b relayBuffer
		dst := make([]float32, 240*relayChannels)
		started, gaps, most := false, 0, 0
		for i := 0; i < 120000; i++ {
			if i%2 == 0 {
				n := 480
				if i%4 == 0 {
					n += off
				}
				b.addSilence(n)
			}
			b.mixInto(dst)
			started = started || b.playing
			if started && !b.playing {
				gaps++
			}
			most = max(most, b.frames())
		}
		if gaps > 0 || most > 20*relayMS {
			t.Errorf("clock off by %d: %d gaps, up to %d frames waiting", off, gaps, most)
		}
	}
}

// Sound that piled up in a hiccup is delay the phone keeps hearing, unless it's played off.
func TestRelayCatchesUp(t *testing.T) {
	var b relayBuffer
	dst := make([]float32, 240*relayChannels)
	b.addSilence(relayPrime)
	b.mixInto(dst)
	b.addSilence(45 * relayMS) // under relayMax, so it isn't skipped
	most := 0
	for i := 0; i < 4000; i++ { // 20 s
		if i%2 == 0 {
			b.addSilence(480)
		}
		b.mixInto(dst)
		if !b.playing {
			t.Fatalf("ran dry at turn %d", i)
		}
		if i >= 3000 {
			most = max(most, b.frames())
		}
	}
	if most > 15*relayMS {
		t.Errorf("still %d ms waiting after 15 s", most/relayMS)
	}
}

func TestSoundWatch(t *testing.T) {
	const loud = 0.2
	run := func(w *soundWatch, turns int, peaks ...float64) int {
		got := -1
		for i := 0; i < turns; i++ {
			got = w.turn(peaks)
		}
		return got
	}
	if got := run(newSoundWatch(3), 10000, 0, 0, 0); got != -1 {
		t.Errorf("nothing playing: offered %d", got)
	}
	if got := run(newSoundWatch(3), watchTurns-1, 0, loud, loud); got != -1 {
		t.Errorf("a short sound: offered %d", got)
	}
	if got := run(newSoundWatch(3), watchTurns, 0, loud, loud); got != 1 {
		t.Errorf("both others play: offered %d, want the better one", got)
	}
	if got := run(newSoundWatch(3), watchTurns, 0, 0, loud); got != 2 {
		t.Errorf("only the last plays: offered %d", got)
	}
	w := newSoundWatch(3)
	run(w, 1, loud, 0, 0)
	if got := run(w, 1000, 0, loud, loud); got != -1 {
		t.Errorf("muted after it worked: offered %d", got)
	}
	w = newSoundWatch(2)
	run(w, watchTurns, 0, loud)
	if got := run(w, 1, loud, loud); got != -1 {
		t.Errorf("the one in use started playing: still offered %d", got)
	}
}

func TestPreferChoice(t *testing.T) {
	ids := func(p soundPlan) string {
		var s []string
		for _, c := range p.Choices {
			s = append(s, c.ID)
		}
		return strings.Join(s, ",")
	}
	for id, want := range map[string]string{
		"":               "headphones,mix,channels",
		choiceMix:        "mix,headphones,channels",
		choiceChannels:   "channels,headphones,mix",
		"something else": "headphones,mix,channels",
	} {
		if got := ids(Settings{MixerSource: id}.soundPlan(beacnPC)); got != want {
			t.Errorf("%q: %s, want %s", id, got, want)
		}
	}
	if l := (Settings{MixerSource: choiceChannels}).soundPlan(beacnPC).label(); l != "BEACN, all its channels" {
		t.Errorf("label: %s", l)
	}
	if l := (Settings{MixerSource: choiceMix}).soundPlan(beacnPC).label(); l != "LDM Relay (BEACN Studio)" {
		t.Errorf("mix label: %s", l)
	}
	// A picked device ignores it
	if p := (Settings{StreamSound: beacnPC[4].ID, MixerSource: choiceChannels}).soundPlan(beacnPC); len(p.Choices) != 1 || p.label() != beacnPC[4].Name {
		t.Errorf("picked: %+v", p)
	}
}

func TestSoundOfferEndpoint(t *testing.T) {
	t.Setenv("HOME", t.TempDir()) // settings are saved
	settingsMu.Lock()
	old := settings
	settingsMu.Unlock()
	defer func() {
		settingsMu.Lock()
		settings = old
		settingsMu.Unlock()
		updateRelay(func(r *relayInfo) { *r = relayInfo{} })
	}()
	ask := func(method, body string, headers ...string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, "/exfil/sound", strings.NewReader(body))
		if method == "POST" {
			req.Header.Set("Content-Type", "application/json")
		}
		for i := 0; i+1 < len(headers); i += 2 {
			req.Header.Set(headers[i], headers[i+1])
		}
		rec := httptest.NewRecorder()
		newSpeedTest().ServeHTTP(rec, req)
		return rec
	}
	updateRelay(func(r *relayInfo) { *r = relayInfo{} })
	if b := ask("GET", "").Body.String(); !strings.Contains(b, `"offer":null`) {
		t.Errorf("no stream: %s", b)
	}
	updateRelay(func(r *relayInfo) {
		*r = relayInfo{Running: true, From: "Headphones", Offer: &soundOffer{ID: choiceMix, Name: "LDM Relay"}}
	})
	if b := ask("GET", "").Body.String(); !strings.Contains(b, `"from":"Headphones"`) || !strings.Contains(b, `"id":"mix","name":"LDM Relay"`) {
		t.Errorf("offer: %s", b)
	}
	if getSettings().MixerSource != "" {
		t.Error("switched without a yes")
	}
	yes := `{"use":"mix"}`
	if c := ask("POST", yes, "Origin", "http://example.com").Code; c != 403 {
		t.Errorf("from a web page: %d", c)
	}
	if c := ask("POST", yes, "Content-Type", "text/plain").Code; c != 403 {
		t.Errorf("plain post: %d", c)
	}
	if c := ask("POST", `{"use":"channels"}`).Code; c != 409 || getSettings().MixerSource != "" {
		t.Errorf("not on offer: %d", c)
	}
	if c := ask("POST", yes).Code; c != 204 || getSettings().MixerSource != choiceMix {
		t.Errorf("yes: %d, %q", c, getSettings().MixerSource)
	}
	if c := ask("POST", yes).Code; c != 409 {
		t.Errorf("twice: %d", c)
	}
}

func TestDefaultKeeper(t *testing.T) {
	now := time.Now()
	var k defaultKeeper
	// Something that always takes the default back: a few tries, further and further apart, then the warning
	var pins []int
	warned := -1
	for s := 0; s < 300 && warned < 0; s++ {
		pin, giveUp := k.missing(now.Add(time.Duration(s) * time.Second))
		if pin {
			pins = append(pins, s)
			k.held(time.Second)
		}
		if giveUp {
			warned = s
		}
	}
	if len(pins) != keeperTries || pins[0] != 4 || pins[3]-pins[2] <= pins[1]-pins[0] || warned < pins[3] {
		t.Errorf("pins at %v, warned at %d", pins, warned)
	}
	k.held(keeperHeld)
	if k.tries != 0 {
		t.Error("a new loss after a long hold should start over")
	}

	// Afterwards: back to the old default, but never during a stream or a short gap
	k = defaultKeeper{before: "old"}
	if k.putBack(now, false) || k.putBack(now.Add(keeperIdle-time.Second), false) {
		t.Error("too early")
	}
	if k.putBack(now.Add(keeperIdle), true) || k.putBack(now.Add(keeperIdle+time.Second), false) {
		t.Error("a stream in between should start the wait over")
	}
	if !k.putBack(now.Add(2*keeperIdle+time.Second), false) {
		t.Error("should put it back")
	}
	if (&defaultKeeper{}).putBack(now.Add(time.Hour), false) {
		t.Error("nothing was replaced")
	}
}

func TestKeepAndRestoreDefault(t *testing.T) {
	old, silent := mockDefaultOutput, beacnPC[3]
	defer func() { mockDefaultOutput = old }()
	var k defaultKeeper
	k.keepDefault(silent)
	if mockDefaultOutput != silent.ID || k.before != old {
		t.Fatalf("keep: %s, before %s", mockDefaultOutput, k.before)
	}
	k.restore()
	if mockDefaultOutput != old || k.before != "" {
		t.Fatalf("restore: %s", mockDefaultOutput)
	}
	// Someone picked another output meanwhile: leave it
	k.keepDefault(silent)
	mockDefaultOutput = "picked"
	k.restore()
	if mockDefaultOutput != "picked" {
		t.Fatalf("overrode a pick: %s", mockDefaultOutput)
	}
}

func TestKeeperTwoSwitches(t *testing.T) {
	old := mockDefaultOutput
	defer func() { mockDefaultOutput = old }()
	var k defaultKeeper
	k.keepDefault(beacnPC[5])
	k.keepDefault(beacnPC[3]) // a yes on the phone moved it on
	if k.restore(); mockDefaultOutput != old {
		t.Fatalf("restored %s, want the person's own %s", mockDefaultOutput, old)
	}
}
