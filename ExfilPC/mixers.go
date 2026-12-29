package main

import "strings"

// Finding a mixer by the names its sound devices have in Windows.
//
// Mixers split sound into channels (Game, Chat, Music, …), each its own output,
// and only one of those can be Windows' default. Apollo hears just that one.

// soundAuto and soundDefault are the values of Settings.StreamSound that aren't a device id.
const (
	soundAuto    = ""        // a mixer if there is one, else Windows' default
	soundDefault = "default" // always Windows' default
)

type mixerKind struct {
	Name  string
	Match []string // any of these in a device's name, lower case
	// Headphones: the mixer plays its headphone mix into an output whose name
	// starts with "Headphones". HeadphoneMix is in the name of a recording device with the same
	// mix. Only where they're known. Broadcast mixes don't count: they include the
	// microphone, and the phone would play your own voice back.
	Headphones   bool
	HeadphoneMix string
}

var mixerKinds = []mixerKind{
	// The Studio's jack is "Headphones (BEACN Studio)". support.beacn.com: "LDM
	// Relay" is the Listening Device Mix, a recording device.
	{Name: "BEACN", Match: []string{"beacn"}, Headphones: true, HeadphoneMix: "ldm"},
	{Name: "Elgato Wave Link", Match: []string{"wave link", "elgato virtual audio"}},
	{Name: "Astro MixAmp", Match: []string{"mixamp"}},
	{Name: "GoXLR", Match: []string{"goxlr"}},
	{Name: "SteelSeries Sonar", Match: []string{"steelseries sonar", "sonar -"}},
	{Name: "Voicemeeter", Match: []string{"voicemeeter"}},
	{Name: "RØDE", Match: []string{"rodecaster", "rødecaster", "rode unify", "røde unify", "streamer x"}},
}

// soundPlan is what a stream should carry besides Windows' default output.
type soundPlan struct {
	Mixer string // the mixer found, "" when the person picked a device
	// Choices are different ways to hear the same sound. The phone hears the
	// first; the rest are only offered to it (see soundWatch), never used unasked
	// and never two at once. None: just Windows' default.
	Choices []soundChoice
	Missing bool // the picked device isn't switched on
}

// soundChoice is one way to hear the sound. Its devices are mixed together.
type soundChoice struct {
	ID      string // Settings.MixerSource; "" for a picked device
	Label   string
	Devices []AudioDevice
}

// The ids of a mixer's choices, best first.
const (
	choiceHeadphones = "headphones"
	choiceMix        = "mix"
	choiceChannels   = "channels"
)

func (p soundPlan) on() bool { return len(p.Choices) > 0 }

func (p soundPlan) label() string {
	if !p.on() {
		return "Windows' default output"
	}
	return p.Choices[0].Label
}

// prefer puts the choice the person said yes to first. If its devices aren't
// there any more, the best of what is there stays first.
func (p soundPlan) prefer(id string) soundPlan {
	for i, c := range p.Choices {
		if id != "" && c.ID == id {
			rest := append(append([]soundChoice{}, p.Choices[:i]...), p.Choices[i+1:]...)
			p.Choices = append([]soundChoice{c}, rest...)
			break
		}
	}
	return p
}

// soundPlan is what these settings come to with these devices.
func (s Settings) soundPlan(devs []AudioDevice) soundPlan {
	return planSound(devs, s.StreamSound).prefer(s.MixerSource)
}

func planSound(devs []AudioDevice, setting string) soundPlan {
	switch setting {
	case soundAuto:
		return findMixer(devs)
	case soundDefault:
		return soundPlan{}
	}
	d, ok := findAudioDevice(soundSources(devs), setting)
	if !ok {
		return soundPlan{Missing: true}
	}
	return soundPlan{Choices: []soundChoice{{Label: d.Name, Devices: []AudioDevice{d}}}}
}

func findMixer(devs []AudioDevice) soundPlan {
	for _, k := range mixerKinds {
		var headphones, mix, channels []AudioDevice
		for _, d := range soundSources(devs) {
			name := strings.ToLower(d.Name)
			if !containsAny(name, k.Match) {
				continue
			}
			switch {
			case d.Input:
				if k.HeadphoneMix != "" && strings.Contains(name, k.HeadphoneMix) && mix == nil {
					mix = []AudioDevice{d}
				}
			case strings.HasPrefix(name, "headphones"):
				// Repeats what the channels carry, so it's never mixed with them
				if k.Headphones && headphones == nil {
					headphones = []AudioDevice{d}
				}
			case strings.HasPrefix(name, "mic"): // a microphone's relay isn't app sound
			default:
				channels = append(channels, d)
			}
		}
		// One channel alone is just an ordinary output, which Apollo hears by itself
		if len(channels) < 2 {
			channels = nil
		}
		if mix == nil && channels == nil {
			continue
		}
		p := soundPlan{Mixer: k.Name}
		for _, c := range []soundChoice{
			{ID: choiceHeadphones, Devices: headphones},
			{ID: choiceMix, Devices: mix},
			{ID: choiceChannels, Label: k.Name + ", all its channels", Devices: channels},
		} {
			if c.Devices == nil {
				continue
			}
			if c.Label == "" {
				// BEACN's "Do Not Use" is about playing into it, and confuses in a question
				c.Label = strings.ReplaceAll(c.Devices[0].Name, " (Do Not Use)", "")
			}
			p.Choices = append(p.Choices, c)
		}
		return p
	}
	return soundPlan{}
}

func containsAny(s string, subs []string) bool {
	for _, sub := range subs {
		if strings.Contains(s, sub) {
			return true
		}
	}
	return false
}
