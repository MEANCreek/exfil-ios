package main

import (
	"errors"
	"fmt"
	"math"
	"strings"
	"sync"
	"time"
)

// AudioDevice is a sound device Windows has switched on.
type AudioDevice struct {
	ID    string `json:"id"` // Windows' endpoint id: {0.0.0.…}.{guid} plays, {0.0.1.…}.{guid} records
	Name  string `json:"name"`
	Input bool   `json:"input"` // a recording device: a microphone, or a mixer app's finished mix
}

// Stream sound: which device the phone hears.
//
// Apollo (v0.4.6, src/audio.cpp and platform/windows/audio.cpp) can only record
// Windows' default output. With a mixer such as BEACN, games play into channels
// that aren't the default, so the phone hears Windows' sounds and not the game.
// The mixer's finished mix is no help to Apollo either: BEACN offers it as a
// recording device ("LDM Relay" is the headphone mix, "Audience Mix" the
// broadcast one), which Apollo can't open.
//
// So with a mixer (found by itself, see mixers.go) or a picked device, there are
// two ways (soundTarget says which):
//
//   - Direct: when the sound to send is itself an output, such as the mixer's
//     headphones, Apollo is told to record that one. It is Windows' default for as
//     long as the stream runs, so apps that follow the default are heard on the PC
//     and on the phone.
//   - Relay: a recording device or several channels can't be recorded by Apollo. It
//     is told to record Steam's silent speakers, and Exfil PC listens to the mixer
//     and plays it into them. The sound is never played into any other output: into
//     one of the mixer's own channels it would come round again and howl. Apps that
//     follow the default are then only heard on the phone.
//
// When the phone asks for sound on the phone only, Apollo uses Steam's silent
// speakers whatever it was told, so then it is always the relay.
//
// Without either, nothing changes and no setting here is touched.
const audioSinkKey = "audio_sink"

// The output Apollo uses to stream without playing on the PC. It comes with
// Steam, and Apollo installs its driver by itself when Steam is there.
const silentOutputName = "Steam Streaming Speakers"

func isSteamAudio(d AudioDevice) bool {
	return strings.Contains(d.Name, "Steam Streaming")
}

func silentOutput(devs []AudioDevice) (AudioDevice, bool) {
	for _, d := range devs {
		if !d.Input && strings.Contains(d.Name, silentOutputName) {
			return d, true
		}
	}
	return AudioDevice{}, false
}

// soundSources are the devices offered in the menu.
func soundSources(devs []AudioDevice) []AudioDevice {
	out := []AudioDevice{}
	for _, d := range devs {
		if !isSteamAudio(d) {
			out = append(out, d)
		}
	}
	return out
}

func audioOutputs(devs []AudioDevice) []AudioDevice {
	var out []AudioDevice
	for _, d := range devs {
		if !d.Input {
			out = append(out, d)
		}
	}
	return out
}

func findAudioDevice(devs []AudioDevice, id string) (AudioDevice, bool) {
	for _, d := range devs {
		if strings.EqualFold(d.ID, id) {
			return d, true
		}
	}
	return AudioDevice{}, false
}

func audioDeviceNames(devs []AudioDevice) []string {
	names := make([]string, 0, len(devs))
	for _, d := range devs {
		names = append(names, d.Name)
	}
	return names
}

var errAudioStreaming = errors.New("End the stream first, then change where its sound comes from.")

var errNoSilentOutput = errors.New("This needs \"" + silentOutputName + "\", which isn't switched on. It comes with Steam: install Steam, restart the PC, then try again.")

// setStreamSound sets what the phone hears: soundAuto, soundDefault or a device's id.
func (a *App) setStreamSound(setting string) error {
	if !apolloInstalled() {
		return errors.New("Install Apollo first.")
	}
	// Restarting Apollo mid-stream could stop it putting Windows' default back
	if a.isStreaming() {
		return errAudioStreaming
	}
	devs, err := sysAudioDevices()
	if err != nil {
		return err
	}
	plan := planSound(devs, setting)
	if plan.Missing {
		return errors.New("That sound device isn't switched on any more.")
	}
	sink := ""
	if plan.on() {
		target, ok := soundTarget(plan, devs)
		if !ok {
			return errNoSilentOutput
		}
		sink = target.ID
	}
	return a.applySound(plan, sink, func(s *Settings) { s.StreamSound, s.MixerSource = setting, "" })
}

// applySound tells Apollo which output to record and restarts it.
func (a *App) applySound(plan soundPlan, sink string, change func(*Settings)) error {
	return a.startJob("audio", "Setting up the stream's sound", func(logf func(string, ...any)) error {
		if a.isStreaming() {
			return errAudioStreaming
		}
		logf("The phone will hear: %s", plan.label())
		if readApolloConf()[audioSinkKey] == sink {
			setSetting(change)
			return nil
		}
		backup, err := writeApolloConf(map[string]string{audioSinkKey: sink})
		if err != nil {
			return err
		}
		if backup != "" {
			logf("Old settings saved to %s", backup)
		}
		setSetting(change)
		return restartApollo(logf)
	})
}

// soundTarget is the output Apollo should record for a plan that's on: the
// chosen output itself, or the silent one with the relay playing into it. It
// isn't ok when that needs the silent output and there is none.
func soundTarget(plan soundPlan, devs []AudioDevice) (AudioDevice, bool) {
	if c := plan.Choices[0].Devices; len(c) == 1 && !c[0].Input {
		return c[0], true
	}
	return silentOutput(devs)
}

// planTarget is soundTarget for a plan that may be off.
func planTarget(plan soundPlan, devs []AudioDevice) (AudioDevice, bool) {
	if !plan.on() {
		return AudioDevice{}, false
	}
	return soundTarget(plan, devs)
}

// autoSound sets Apollo up when a mixer is found, and again between streams when
// what it should record has changed (the person said yes to another output). It
// leaves an output someone chose on Apollo's own page alone, and doesn't undo
// itself when the mixer is unplugged: undoing it would restart Apollo each time.
func (a *App) autoSound() {
	set := getSettings()
	if set.StreamSound == soundDefault || !apolloInstalled() || !termsAgreed() || a.isStreaming() {
		return
	}
	devs, err := sysAudioDevices()
	if err != nil {
		return
	}
	target, ok := autoSoundTarget(set, devs, readApolloConf()[audioSinkKey])
	if !ok {
		return
	}
	a.mu.Lock()
	tried := a.autoSoundTried[target.ID]
	busy := a.job != nil && a.job.Running
	if !busy && !tried {
		if a.autoSoundTried == nil {
			a.autoSoundTried = map[string]bool{}
		}
		a.autoSoundTried[target.ID] = true
	}
	a.mu.Unlock()
	if tried || busy {
		return
	}
	plan := set.soundPlan(devs)
	logLine("Stream sound: Apollo will record " + target.Name)
	_ = a.applySound(plan, target.ID, func(*Settings) {})
}

// autoSoundTarget says what Apollo should be switched to recording, if anything.
func autoSoundTarget(set Settings, devs []AudioDevice, sink string) (AudioDevice, bool) {
	plan := set.soundPlan(devs)
	if !plan.on() {
		return AudioDevice{}, false
	}
	target, ok := soundTarget(plan, devs)
	if !ok || strings.EqualFold(sink, target.ID) || !(sink == "" || ourSink(plan, devs, sink)) {
		return AudioDevice{}, false
	}
	return target, true
}

// ourSink: is this an output Exfil PC would have told Apollo to record?
func ourSink(plan soundPlan, devs []AudioDevice, sink string) bool {
	if silent, ok := silentOutput(devs); ok && strings.EqualFold(sink, silent.ID) {
		return true
	}
	for _, c := range plan.Choices {
		if len(c.Devices) == 1 && !c.Devices[0].Input && strings.EqualFold(sink, c.Devices[0].ID) {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------- relay

// relayInfo is what the relay last did, for the window and the diagnostics.
type relayInfo struct {
	Running bool
	From    string  // the devices the phone hears
	Heard   bool    // anything louder than silence since it started
	Peak    float64 // loudest sample since it started, 1 = full scale
	Err     string
	Offer   *soundOffer
}

var (
	relayMu    sync.Mutex
	relayState relayInfo
)

func getRelay() relayInfo {
	relayMu.Lock()
	defer relayMu.Unlock()
	return relayState
}

func updateRelay(f func(*relayInfo)) {
	relayMu.Lock()
	defer relayMu.Unlock()
	f(&relayState)
}

const quietPeak = 0.0005 // about -66 dB

// Turns of listening, and how many of them another choice must make sound in
// before the phone is asked: three seconds' worth, so a single ding doesn't ask.
const (
	watchTurn  = 250 * time.Millisecond
	watchTurns = 12
)

// soundWatch notices when the choice in use (the first) is silent while another
// one plays. It never switches: the phone asks the person first. With nothing
// playing anywhere there is nothing to ask. Once the choice in use has made
// sound it works, so quiet after that is a pause, or something muted on purpose.
//
// When Apollo records the first choice directly, apps that follow Windows' default
// play there too, so a sound says nothing about the mixer. Then the wait only
// starts over.
type soundWatch struct {
	direct bool
	works  bool
	turns  []int // turns each choice has made sound in
}

func newSoundWatch(choices int) *soundWatch { return &soundWatch{turns: make([]int, choices)} }

// turn takes the loudest sample of each choice this turn and returns the choice
// to offer, or -1.
func (w *soundWatch) turn(peaks []float64) int {
	if w.direct && peaks[0] > quietPeak {
		clear(w.turns)
		return -1
	}
	for i, p := range peaks {
		if p > quietPeak {
			w.turns[i]++
			w.works = w.works || i == 0
		}
	}
	if w.works {
		return -1
	}
	for i, n := range w.turns {
		if i > 0 && n >= watchTurns {
			return i
		}
	}
	return -1
}

// soundOffer is another choice that has sound while the one in use is silent.
type soundOffer struct {
	ID   string `json:"id"`
	Name string `json:"name"`
}

// PhoneSound is what GET /exfil/sound returns. Offer is null unless the phone
// should ask the person about switching.
type PhoneSound struct {
	From  string      `json:"from"` // what the phone hears now, "" when Exfil PC sends nothing along
	Offer *soundOffer `json:"offer"`
}

func phoneSound() PhoneSound {
	r := getRelay()
	if !r.Running {
		return PhoneSound{}
	}
	return PhoneSound{From: r.From, Offer: r.Offer}
}

// acceptSoundOffer switches to the offered choice, after the person said yes on
// the phone, and keeps it for later streams. Only what is on offer right now can
// be picked this way.
func acceptSoundOffer(id string) bool {
	accepted := ""
	updateRelay(func(r *relayInfo) {
		if r.Running && r.Offer != nil && r.Offer.ID == id {
			accepted, r.Offer = r.Offer.Name, nil
		}
	})
	if accepted == "" {
		return false
	}
	logLine("stream sound: the phone said yes to " + accepted)
	setSetting(func(s *Settings) { s.MixerSource = id }) // the relay notices and starts over with it
	return true
}

func relayHeard(peak float64) {
	updateRelay(func(r *relayInfo) {
		r.Peak = math.Max(r.Peak, peak)
		r.Heard = r.Heard || peak > quietPeak
	})
}

func (r relayInfo) String() string {
	switch {
	case r.Err != "":
		return "problem: " + r.Err
	case r.Running && r.Heard:
		return fmt.Sprintf("running, sound heard from %s (peak %.3f)", r.From, r.Peak)
	case r.Running:
		s := "running, only silence so far from " + r.From
		if r.Offer != nil {
			s += "; asking the phone about " + r.Offer.Name
		}
		return s
	case r.Heard:
		return fmt.Sprintf("not running now; last time it heard sound from %s (peak %.3f)", r.From, r.Peak)
	}
	return "not running"
}

// errNotDefault: the silent output isn't Windows' default, so Apollo isn't
// recording it. That's normal between streams.
var errNotDefault = errors.New("the silent output isn't Windows' default")

// defaultKeeper decides when to make the output Apollo should record (soundTarget)
// Windows' default again
// after something (BEACN's Automatic Windows Default Device Reset) took it away
// during a stream. Apollo does that itself too (keep_sink_default), but it isn't
// listening for changes while it reopens its recording, so a reset that lands
// just then leaves it recording the wrong output for the rest of the stream.
//
// Each switch makes the sound skip, so the waits grow and it stops after
// keeperTries: whatever keeps taking the default has to be turned off.
type defaultKeeper struct {
	lost   time.Time // since when that output hasn't been the default
	tries  int
	pinned string    // the output we made the default
	before string    // the default that replaced, to put back if Apollo doesn't
	idle   time.Time // since when no stream has run, while before is set
}

const (
	keeperFirst = 4 * time.Second // Apollo gets to go first, at the start too
	keeperTries = 4
	keeperHeld  = time.Minute      // held this long, the next loss is a new one
	keeperIdle  = 20 * time.Second // Apollo puts the default back well before this
)

// missing is called each turn of a stream without that output as default.
func (k *defaultKeeper) missing(now time.Time) (pin, giveUp bool) {
	if k.lost.IsZero() {
		k.lost = now
	}
	due := now.Sub(k.lost) >= keeperFirst<<k.tries
	if k.tries >= keeperTries {
		return false, now.Sub(k.lost) >= keeperFirst
	}
	if due {
		k.tries++
		k.lost = time.Time{}
	}
	return due, false
}

// held is called when that output was the default for that long.
func (k *defaultKeeper) held(d time.Duration) {
	k.lost = time.Time{}
	if d >= keeperHeld {
		k.tries = 0
	}
}

// putBack says whether the stream is long over and the default we replaced is
// still ours to put back. Without this the PC could stay silent.
func (k *defaultKeeper) putBack(now time.Time, streaming bool) bool {
	if k.before == "" || streaming {
		k.idle = time.Time{}
		return false
	}
	if k.idle.IsZero() {
		k.idle = now
	}
	return now.Sub(k.idle) >= keeperIdle
}

// keepDefault makes target the default, remembering the old one.
func (k *defaultKeeper) keepDefault(target AudioDevice) {
	old, err := sysDefaultOutput()
	if err == nil && strings.EqualFold(old, target.ID) {
		return // Apollo was quicker
	}
	if err == nil {
		err = sysSetDefaultOutput(target.ID)
	}
	if err != nil {
		logLine("stream sound: couldn't switch the default output: " + err.Error())
		return
	}
	// Moving from one of ours to another: the one to put back is still the first
	if k.before == "" || !strings.EqualFold(old, k.pinned) {
		k.before = old
	}
	k.pinned = target.ID
	logLine(fmt.Sprintf("stream sound: switched the default output from %s to %s", old, target.Name))
}

// restore puts back the default from before, unless Apollo or the person has.
func (k *defaultKeeper) restore() {
	now, err := sysDefaultOutput()
	if err == nil && strings.EqualFold(now, k.pinned) {
		if err = sysSetDefaultOutput(k.before); err == nil {
			logLine("stream sound: the stream is over, put the default output back to " + k.before)
		}
	}
	if err != nil {
		logLine("stream sound: couldn't put the default output back: " + err.Error())
	}
	k.before, k.pinned, k.idle = "", "", time.Time{}
}

func revertedMessage(mixer string) string {
	msg := "Something keeps switching Windows' default output back during the stream, so the phone only hears that output."
	if mixer == "BEACN" {
		msg += " In the BEACN app, turn off Automatic Windows Default Device Reset."
	}
	return msg
}

// soundRelay runs for as long as Exfil PC does. sysRelaySound returns at once
// unless the output it's for is Windows' default, which is so only during a
// stream for the silent one. For a direct output, a stream has to be running too.
func (a *App) soundRelay() {
	lastErr := ""
	var keep defaultKeeper
	watched := "" // the output Apollo recorded directly in this stream
	for ; ; time.Sleep(500 * time.Millisecond) {
		set := getSettings()
		var err error
		var plan soundPlan
		var target AudioDevice
		var ready bool
		if set.StreamSound != soundDefault {
			var devs []AudioDevice
			if devs, err = sysAudioDevices(); err == nil {
				if plan = set.soundPlan(devs); plan.on() {
					target, ready = soundTarget(plan, devs)
					if _, ok := silentOutput(devs); !ok {
						plan.Choices = plan.Choices[:1] // the others may need it, so don't offer them
					}
					ready = ready && ourSink(plan, devs, readApolloConf()[audioSinkKey])
				}
			}
		}
		if ready {
			changed := func() bool {
				now := getSettings()
				return now.StreamSound != set.StreamSound || now.MixerSource != set.MixerSource
			}
			started := time.Now()
			err = sysRelaySound(plan.Choices, "", func() bool { return changed() || keep.putBack(time.Now(), a.isStreaming()) })
			if err == errNotDefault && a.isStreaming() && !isSteamAudio(target) {
				err = sysRelaySound(plan.Choices, target.ID, func() bool { return changed() || !a.isStreaming() })
				if err != errNotDefault {
					watched = target.ID
				}
			}
			if err != errNotDefault {
				keep.held(time.Since(started))
			}
		}
		if err == errNotDefault {
			err = nil
			if !a.isStreaming() {
				keep.lost, keep.tries, watched = time.Time{}, 0, ""
			} else if now, _ := sysDefaultOutput(); watched != "" && watched != target.ID && strings.EqualFold(now, watched) {
				// The person said yes to one that needs the relay: straight away, once
				keep.keepDefault(target)
				watched = ""
			} else if pin, giveUp := keep.missing(time.Now()); pin {
				keep.keepDefault(target)
			} else if giveUp {
				err = errors.New(revertedMessage(plan.Mixer))
			}
		}
		if keep.putBack(time.Now(), a.isStreaming()) {
			keep.restore()
		}
		msg := ""
		if err != nil {
			msg = err.Error()
		}
		if msg != lastErr && msg != "" {
			logLine("stream sound: " + msg)
		}
		lastErr = msg
		updateRelay(func(r *relayInfo) { r.Running, r.Err, r.Offer = false, msg, nil })
	}
}

// Sound passes through as 48 kHz stereo floats, which Windows converts to and from.
const (
	relayRate     = 48000
	relayChannels = 2
	relayMS       = relayRate / 1000
	relayQueue    = 20 * relayMS // kept waiting in the output, so a late turn doesn't click
	relayPrime    = 12 * relayMS // a source starts once it has this much
	relaySpare    = 4 * relayMS  // the least a source should have left after a turn
	relayMax      = 60 * relayMS
	relayLook     = relayRate / 2 // how long it looks before judging what's left over
)

// relayBuffer holds one source's sound until the output wants it. Everything in
// it is delay the phone hears, so what counts is the least it had left lately:
// more than relaySpare there is never needed and is played off, one frame more a
// turn, which nobody hears. The same keeps it level while the two devices' clocks
// run at slightly different speeds, which would slowly fill it up or run it dry.
type relayBuffer struct {
	samples []float32 // interleaved
	playing bool
	least   int // fewest frames left after a turn, since it last judged
	looked  int // frames played since then
	adjust  int // frames still to play off (or, below zero, to stretch)
}

func (b *relayBuffer) frames() int { return len(b.samples) / relayChannels }

func (b *relayBuffer) add(s []float32) {
	b.samples = append(b.samples, s...)
	b.trim()
}

func (b *relayBuffer) addSilence(frames int) {
	b.samples = append(b.samples, make([]float32, frames*relayChannels)...)
	b.trim()
}

func (b *relayBuffer) trim() {
	if b.frames() > relayMax { // a hiccup: skip ahead rather than stay late
		b.drop(b.frames() - relayPrime)
	}
}

func (b *relayBuffer) drop(frames int) {
	b.samples = b.samples[:copy(b.samples, b.samples[frames*relayChannels:])]
}

// mixInto adds this source's next frames onto dst. What it doesn't have stays silent.
func (b *relayBuffer) mixInto(dst []float32) {
	if !b.playing {
		if b.frames() < relayPrime {
			return
		}
		b.playing = true
		b.least, b.looked, b.adjust = relayMax, 0, 0
	}
	want := len(dst) / relayChannels
	if want < 2 {
		return
	}
	stretch := b.adjust < 0 && b.frames() >= want
	if stretch {
		b.adjust++
	} else if b.adjust > 0 && b.frames() > want {
		b.drop(1)
		b.adjust--
	}
	n := min(want, b.frames())
	for i, v := range b.samples[:n*relayChannels] {
		dst[i] += v
	}
	if stretch {
		n-- // the last frame plays again next turn
	}
	b.drop(n)
	if b.frames() == 0 {
		b.playing = false
	}
	b.least = min(b.least, b.frames())
	if b.looked += want; b.looked >= relayLook {
		b.adjust = 0
		if extra := b.least - relaySpare; extra > relayMS || extra < -relaySpare/2 {
			b.adjust = extra
		}
		b.least, b.looked = relayMax, 0
	}
}

func clampSound(s []float32) {
	for i, v := range s {
		s[i] = max(-1, min(1, v))
	}
}

func peakOf(s []float32) float64 {
	var p float32
	for _, v := range s {
		p = max(p, v, -v)
	}
	return float64(p)
}
