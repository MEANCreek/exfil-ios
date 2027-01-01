//go:build windows

package main

import (
	"errors"
	"fmt"
	"runtime"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
)

// The Windows half of Stream sound: WASAPI, called straight through COM.

var (
	pCoCreateInstance = windows.NewLazySystemDLL("ole32.dll").NewProc("CoCreateInstance")

	avrt                             = windows.NewLazySystemDLL("avrt.dll")
	pAvSetMmThreadCharacteristics    = avrt.NewProc("AvSetMmThreadCharacteristicsW")
	pAvRevertMmThreadCharacteristics = avrt.NewProc("AvRevertMmThreadCharacteristics")

	clsidMMDeviceEnumerator = windows.GUID{Data1: 0xBCDE0395, Data2: 0xE52F, Data3: 0x467C, Data4: [8]byte{0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}}
	iidMMDeviceEnumerator   = windows.GUID{Data1: 0xA95664D2, Data2: 0x9614, Data3: 0x4F35, Data4: [8]byte{0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6}}
	iidAudioClient          = windows.GUID{Data1: 0x1CB9AD4C, Data2: 0xDBFA, Data3: 0x4C32, Data4: [8]byte{0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2}}
	iidAudioCaptureClient   = windows.GUID{Data1: 0xC8ADBD64, Data2: 0xE71E, Data3: 0x48A0, Data4: [8]byte{0xA4, 0xDE, 0x18, 0x5C, 0x39, 0x5C, 0xD3, 0x17}}
	clsidPolicyConfig       = windows.GUID{Data1: 0x870AF99C, Data2: 0x171D, Data3: 0x4F9E, Data4: [8]byte{0xAF, 0x0D, 0xE6, 0x3D, 0xF4, 0x0C, 0x2B, 0xC9}}
	iidPolicyConfig         = windows.GUID{Data1: 0xF8679F50, Data2: 0x850A, Data3: 0x41CF, Data4: [8]byte{0x9C, 0x72, 0x43, 0x0F, 0x29, 0x02, 0x90, 0xC8}}
	iidAudioRenderClient    = windows.GUID{Data1: 0xF294ACFC, Data2: 0x3146, Data3: 0x4483, Data4: [8]byte{0xA7, 0xBF, 0xAD, 0xDC, 0xA7, 0xC2, 0x60, 0xE2}}
)

// Method positions in each interface's table (mmdeviceapi.h, audioclient.h)
const (
	comRelease = 2

	enumGetDefaultAudioEndpoint = 4
	enumGetDevice               = 5

	deviceActivate = 3
	deviceGetID    = 5

	clientInitialize        = 3
	clientGetCurrentPadding = 6
	clientStart             = 10
	clientStop              = 11
	clientGetService        = 14

	captureGetBuffer         = 3
	captureReleaseBuffer     = 4
	captureGetNextPacketSize = 5

	renderGetBuffer     = 3
	renderReleaseBuffer = 4

	policySetDefaultEndpoint = 13
)

const (
	clsctxAll               = 23
	streamLoopback          = 0x00020000
	streamAutoConvert       = 0x80000000
	streamSRCDefaultQuality = 0x08000000
	bufferSilent            = 2
	coinitMultithreaded     = 0
	relayDeviceBuffer       = 200 * 10000 // 200 ms in 100 ns units
)

// comObj is a COM object: a pointer to a pointer to its method table.
type comObj struct {
	vtbl *[32]uintptr
}

// call runs a method. Callers pass pointers to their own variables as uintptr;
// the directive below keeps those on the heap and alive, so that Go can't move
// them while Windows writes to them.
//
//go:uintptrescapes
func (o *comObj) call(method int, args ...uintptr) error {
	all := append([]uintptr{uintptr(unsafe.Pointer(o))}, args...)
	r, _, _ := syscall.SyscallN(o.vtbl[method], all...)
	if int32(r) < 0 {
		return fmt.Errorf("Windows sound error 0x%08x", uint32(r))
	}
	return nil
}

func (o *comObj) release() {
	if o != nil {
		_, _, _ = syscall.SyscallN(o.vtbl[comRelease], uintptr(unsafe.Pointer(o)))
	}
}

type waveFormat struct {
	Tag, Channels              uint16
	SamplesPerSec, BytesPerSec uint32
	BlockAlign, Bits, Extra    uint16
}

func defaultOutputID(enum *comObj) (string, error) {
	var dev *comObj
	// eRender, eConsole: the one Apollo records
	if err := enum.call(enumGetDefaultAudioEndpoint, 0, 0, uintptr(unsafe.Pointer(&dev))); err != nil {
		return "", err
	}
	defer dev.release()
	var id *uint16
	if err := dev.call(deviceGetID, uintptr(unsafe.Pointer(&id))); err != nil {
		return "", err
	}
	defer windows.CoTaskMemFree(unsafe.Pointer(id))
	return windows.UTF16PtrToString(id), nil
}

// openSound opens a device in shared mode and returns its client and the
// service that reads (capture) or writes (render) its buffer.
func openSound(enum *comObj, id string, flags uint32, service *windows.GUID) (client, svc *comObj, err error) {
	wid, err := windows.UTF16PtrFromString(id)
	if err != nil {
		return nil, nil, err
	}
	var dev *comObj
	if err := enum.call(enumGetDevice, uintptr(unsafe.Pointer(wid)), uintptr(unsafe.Pointer(&dev))); err != nil {
		return nil, nil, err
	}
	defer dev.release()
	if err := dev.call(deviceActivate, uintptr(unsafe.Pointer(&iidAudioClient)), clsctxAll, 0, uintptr(unsafe.Pointer(&client))); err != nil {
		return nil, nil, err
	}
	f := waveFormat{Tag: 3 /* float */, Channels: relayChannels, SamplesPerSec: relayRate,
		BytesPerSec: relayRate * relayChannels * 4, BlockAlign: relayChannels * 4, Bits: 32}
	err = client.call(clientInitialize, 0 /* shared */, uintptr(flags|streamAutoConvert|streamSRCDefaultQuality),
		relayDeviceBuffer, 0, uintptr(unsafe.Pointer(&f)), 0)
	if err == nil {
		err = client.call(clientGetService, uintptr(unsafe.Pointer(service)), uintptr(unsafe.Pointer(&svc)))
	}
	if err != nil {
		client.release()
		return nil, nil, err
	}
	return client, svc, nil
}

type relaySource struct {
	dev             AudioDevice
	client, capture *comObj
	choice          int
	buf             relayBuffer
}

func openSource(enum *comObj, d AudioDevice) (*relaySource, error) {
	var flags uint32
	if !d.Input {
		flags = streamLoopback // listen to what an output is playing
	}
	client, capture, err := openSound(enum, d.ID, flags, &iidAudioCaptureClient)
	if err != nil {
		if d.Input && strings.Contains(err.Error(), "80070005") {
			return nil, errors.New("Windows is blocking " + d.Name + ": in Settings > Privacy & security > Microphone, let desktop apps use the microphone")
		}
		return nil, fmt.Errorf("couldn't listen to %s: %w", d.Name, err)
	}
	if err := client.call(clientStart); err != nil {
		capture.release()
		client.release()
		return nil, fmt.Errorf("couldn't listen to %s: %w", d.Name, err)
	}
	return &relaySource{dev: d, client: client, capture: capture}, nil
}

func (s *relaySource) close() {
	_ = s.client.call(clientStop)
	s.capture.release()
	s.client.release()
}

// withSound runs f on its own thread with Windows' list of sound devices.
func withSound(f func(enum *comObj) error) error {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	if err := windows.CoInitializeEx(0, coinitMultithreaded); err != nil && err != syscall.Errno(1) { // S_FALSE: already set up
		return fmt.Errorf("couldn't start Windows sound: %w", err)
	}
	defer windows.CoUninitialize()

	var enum *comObj
	if r, _, _ := pCoCreateInstance.Call(uintptr(unsafe.Pointer(&clsidMMDeviceEnumerator)), 0, clsctxAll,
		uintptr(unsafe.Pointer(&iidMMDeviceEnumerator)), uintptr(unsafe.Pointer(&enum))); int32(r) < 0 {
		return fmt.Errorf("couldn't reach Windows sound: 0x%08x", uint32(r))
	}
	defer enum.release()
	return f(enum)
}

func sysDefaultOutput() (id string, err error) {
	err = withSound(func(enum *comObj) error {
		id, err = defaultOutputID(enum)
		return err
	})
	return id, err
}

// sysSetDefaultOutput makes an output Windows' default for every role, the way
// Apollo does it (src/platform/windows/PolicyConfig.h): Windows has no official
// way to do this.
func sysSetDefaultOutput(id string) error {
	return withSound(func(*comObj) error {
		wid, err := windows.UTF16PtrFromString(id)
		if err != nil {
			return err
		}
		var policy *comObj
		if r, _, _ := pCoCreateInstance.Call(uintptr(unsafe.Pointer(&clsidPolicyConfig)), 0, clsctxAll,
			uintptr(unsafe.Pointer(&iidPolicyConfig)), uintptr(unsafe.Pointer(&policy))); int32(r) < 0 {
			return fmt.Errorf("couldn't reach Windows' sound settings: 0x%08x", uint32(r))
		}
		defer policy.release()
		for role := uintptr(0); role < 3; role++ { // eConsole, eMultimedia, eCommunications
			if err := policy.call(policySetDefaultEndpoint, uintptr(unsafe.Pointer(wid)), role); err != nil {
				return err
			}
		}
		return nil
	})
}

// sysRelaySound plays the first choice into the silent output, and listens to the
// others only to offer them to the phone (see soundWatch), for as long as that is Windows' default output. It returns errNotDefault when it
// isn't, and nil when the stream ended or stop said so.
//
// With direct set to an output's id, Apollo records that output by itself. Then
// nothing is played, only listened, for as long as that one is the default.
func sysRelaySound(choices []soundChoice, direct string, stop func() bool) error {
	return withSound(func(enum *comObj) error { return relaySound(enum, choices, direct, stop) })
}

func relaySound(enum *comObj, choices []soundChoice, direct string, stop func() bool) error {
	devs, err := sysAudioDevices()
	if err != nil {
		return err
	}
	silent, ok := silentOutput(devs)
	if !ok && direct == "" {
		return errNotDefault
	}
	recorded := silent.ID // by Apollo
	if direct != "" {
		recorded = direct
	}
	active := func() bool {
		id, err := defaultOutputID(enum)
		return err == nil && strings.EqualFold(id, recorded)
	}
	if !active() {
		return errNotDefault // Apollo isn't recording it
	}

	var sources []*relaySource
	defer func() {
		for _, s := range sources {
			s.close()
		}
	}()
	var openErr error
	for i, c := range choices {
		for _, d := range c.Devices {
			s, err := openSource(enum, d)
			if err != nil {
				openErr = err
				logLine("stream sound: " + err.Error())
				continue
			}
			s.choice = i
			sources = append(sources, s)
		}
	}
	if len(sources) == 0 {
		return openErr
	}
	var out, render *comObj
	if direct == "" {
		if out, render, err = openSound(enum, silent.ID, 0, &iidAudioRenderClient); err != nil {
			return fmt.Errorf("couldn't play into %s: %w", silent.Name, err)
		}
		defer out.release()
		defer render.release()
		if err := out.call(clientStart); err != nil {
			return err
		}
		defer func() { _ = out.call(clientStop) }()
	}

	// So little is kept waiting that a busy game mustn't hold this thread up
	var task uint32
	if h, _, _ := pAvSetMmThreadCharacteristics.Call(uintptr(unsafe.Pointer(windows.StringToUTF16Ptr("Pro Audio"))),
		uintptr(unsafe.Pointer(&task))); h != 0 {
		defer func() { _, _, _ = pAvRevertMmThreadCharacteristics.Call(h) }()
	}

	updateRelay(func(r *relayInfo) { *r = relayInfo{Running: true, From: choices[0].Label} })
	how := "sending "
	if direct != "" {
		how = "Apollo records "
	}
	logLine("stream sound: " + how + choices[0].Label)
	defer func() { logLine("stream sound: stopped, " + getRelay().String()) }()

	watch, peaks := newSoundWatch(len(choices)), make([]float64, len(choices))
	watch.direct = direct != ""
	checked := time.Now()
	for {
		if time.Since(checked) > watchTurn {
			if stop() || !active() {
				return nil
			}
			checked = time.Now()
			var offer *soundOffer
			if i := watch.turn(peaks); i > 0 {
				offer = &soundOffer{ID: choices[i].ID, Name: choices[i].Label}
			}
			clear(peaks)
			if old := getRelay().Offer; offer != nil && (old == nil || *old != *offer) {
				logLine("stream sound: " + choices[0].Label + " is silent but " + offer.Name + " isn't; the phone can ask about switching")
			}
			updateRelay(func(r *relayInfo) { r.Offer = offer })
		}
		// A device that stopped is closed here, so it isn't closed twice
		alive := sources[:0]
		var readErr error
		for _, s := range sources {
			peak, err := readSound(s.capture, &s.buf)
			if err != nil {
				readErr = fmt.Errorf("%s stopped: %w", s.dev.Name, err)
				s.close()
				continue
			}
			peaks[s.choice] = max(peaks[s.choice], peak)
			if s.choice == 0 {
				relayHeard(peak)
			}
			alive = append(alive, s)
		}
		sources = alive
		if readErr != nil {
			return readErr // the next turn opens what's left
		}
		if direct == "" {
			if err := writeSound(out, render, sources); err != nil {
				return fmt.Errorf("%s stopped: %w", silent.Name, err)
			}
		}
		time.Sleep(5 * time.Millisecond)
	}
}

// readSound moves what the device has into buf and returns how loud it was.
func readSound(capture *comObj, buf *relayBuffer) (peak float64, err error) {
	for {
		var next uint32
		if err := capture.call(captureGetNextPacketSize, uintptr(unsafe.Pointer(&next))); err != nil {
			return peak, err
		}
		if next == 0 {
			return peak, nil
		}
		var data *float32
		var frames, flags uint32
		if err := capture.call(captureGetBuffer, uintptr(unsafe.Pointer(&data)), uintptr(unsafe.Pointer(&frames)),
			uintptr(unsafe.Pointer(&flags)), 0, 0); err != nil {
			return peak, err
		}
		if frames > 0 {
			if flags&bufferSilent != 0 || data == nil {
				buf.addSilence(int(frames))
			} else {
				s := unsafe.Slice(data, int(frames)*relayChannels)
				peak = max(peak, peakOf(s))
				buf.add(s)
			}
		}
		if err := capture.call(captureReleaseBuffer, uintptr(frames)); err != nil {
			return peak, err
		}
	}
}

// writeSound tops the output up to relayQueue frames from the first choice.
func writeSound(out, render *comObj, sources []*relaySource) error {
	var queued uint32
	if err := out.call(clientGetCurrentPadding, uintptr(unsafe.Pointer(&queued))); err != nil {
		return err
	}
	n := relayQueue - int(queued)
	if n <= 0 {
		return nil
	}
	var data *float32
	if err := render.call(renderGetBuffer, uintptr(n), uintptr(unsafe.Pointer(&data))); err != nil {
		return err
	}
	dst := unsafe.Slice(data, n*relayChannels)
	clear(dst)
	for _, s := range sources {
		if s.choice == 0 {
			s.buf.mixInto(dst)
		}
	}
	clampSound(dst)
	return render.call(renderReleaseBuffer, uintptr(n), 0)
}
