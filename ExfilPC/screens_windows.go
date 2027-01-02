//go:build windows

package main

import (
	"errors"
	"fmt"
	"image"
	"strings"
	"unsafe"

	"golang.org/x/sys/windows"
)

// The Windows half of the screen picker.

var (
	pCreateDXGIFactory1 = windows.NewLazySystemDLL("dxgi.dll").NewProc("CreateDXGIFactory1")
	iidDXGIFactory1     = windows.GUID{Data1: 0x770AAE78, Data2: 0xF26F, Data3: 0x4DBA, Data4: [8]byte{0xA8, 0x29, 0x25, 0x3C, 0x83, 0xD1, 0xB3, 0x87}}

	pEnumDisplayDevicesW         = user32.NewProc("EnumDisplayDevicesW")
	pGetDisplayConfigBufferSizes = user32.NewProc("GetDisplayConfigBufferSizes")
	pQueryDisplayConfig          = user32.NewProc("QueryDisplayConfig")
	pDisplayConfigGetDeviceInfo  = user32.NewProc("DisplayConfigGetDeviceInfo")

	pCreateCompatibleDC     = gdi32.NewProc("CreateCompatibleDC")
	pDeleteDC               = gdi32.NewProc("DeleteDC")
	pCreateCompatibleBitmap = gdi32.NewProc("CreateCompatibleBitmap")
	pSelectObject           = gdi32.NewProc("SelectObject")
	pSetStretchBltMode      = gdi32.NewProc("SetStretchBltMode")
	pStretchBlt             = gdi32.NewProc("StretchBlt")
)

// Method positions in each interface's table (dxgi.h)
const (
	factoryEnumAdapters1 = 12
	adapterEnumOutputs   = 7
	outputGetDesc        = 7
)

type winRect struct{ left, top, right, bottom int32 }

type dxgiOutputDesc struct {
	name     [32]uint16
	desktop  winRect
	attached int32
	rotation uint32
	monitor  uintptr
}

// sysScreens lists the screens in the order Apollo numbers them, which is the
// order DXGI gives them in: each graphics card's outputs that the desktop is on
// (display_names in Apollo's src/platform/windows/display_base.cpp).
func sysScreens() ([]Screen, error) {
	var factory *comObj
	if r, _, _ := pCreateDXGIFactory1.Call(uintptr(unsafe.Pointer(&iidDXGIFactory1)), uintptr(unsafe.Pointer(&factory))); int32(r) < 0 {
		return nil, fmt.Errorf("couldn't ask Windows for the screens: 0x%08x", uint32(r))
	}
	defer factory.release()
	adapters, names := displayAdapters(), monitorNames()
	var screens []Screen
	for i := uintptr(0); ; i++ {
		var card *comObj
		if factory.call(factoryEnumAdapters1, i, uintptr(unsafe.Pointer(&card))) != nil {
			return screens, nil // no more cards
		}
		for j := uintptr(0); ; j++ {
			var out *comObj
			if card.call(adapterEnumOutputs, j, uintptr(unsafe.Pointer(&out))) != nil {
				break
			}
			var d dxgiOutputDesc
			err := out.call(outputGetDesc, uintptr(unsafe.Pointer(&d)))
			out.release()
			if err != nil || d.attached == 0 {
				continue
			}
			id := windows.UTF16ToString(d.name[:])
			screens = append(screens, Screen{
				ID: id, Number: len(screens) + 1, Name: names[id],
				Width: int(d.desktop.right - d.desktop.left), Height: int(d.desktop.bottom - d.desktop.top),
				// The main screen is the one whose corner is the desktop's 0,0
				Primary: d.desktop.left == 0 && d.desktop.top == 0,
				Virtual: strings.Contains(strings.ToLower(adapters[id]), "virtual"),
				x:       int(d.desktop.left), y: int(d.desktop.top),
			})
		}
		card.release()
	}
}

type displayDevice struct {
	size   uint32
	name   [32]uint16
	text   [128]uint16
	flags  uint32
	id     [128]uint16
	regKey [128]uint16
}

// displayAdapters maps \\.\DISPLAY1 to what drives it, like "SudoMaker Virtual
// Display Adapter".
func displayAdapters() map[string]string {
	m := map[string]string{}
	for i := uintptr(0); ; i++ {
		var d displayDevice
		d.size = uint32(unsafe.Sizeof(d))
		if r, _, _ := pEnumDisplayDevicesW.Call(0, i, uintptr(unsafe.Pointer(&d)), 0); r == 0 {
			return m
		}
		m[windows.UTF16ToString(d.name[:])] = windows.UTF16ToString(d.text[:])
	}
}

// From wingdi.h
type (
	displayPath struct { // DISPLAYCONFIG_PATH_INFO
		sourceAdapter windows.LUID
		sourceID      uint32
		_             [2]uint32 // mode, status
		targetAdapter windows.LUID
		targetID      uint32
		_             [9]uint32 // mode, technology, rotation, scaling, refresh rate, scan lines, available, status
		flags         uint32
	}
	displayMode struct { // DISPLAYCONFIG_MODE_INFO
		_ [8]uint64
	}
	displayInfoHeader struct {
		kind, size uint32
		adapter    windows.LUID
		id         uint32
	}
	displaySourceName struct {
		displayInfoHeader
		name [32]uint16
	}
	displayTargetName struct {
		displayInfoHeader
		flags, technology uint32
		maker, product    uint16
		connector         uint32
		name              [64]uint16
		path              [128]uint16
	}
)

// monitorNames maps \\.\DISPLAY1 to the monitor's own name. Whatever Windows
// doesn't know is left out.
func monitorNames() map[string]string {
	const activePaths = 2
	m := map[string]string{}
	var np, nm uint32
	if r, _, _ := pGetDisplayConfigBufferSizes.Call(activePaths, uintptr(unsafe.Pointer(&np)), uintptr(unsafe.Pointer(&nm))); r != 0 || np == 0 || nm == 0 {
		return m
	}
	paths, modes := make([]displayPath, np), make([]displayMode, nm)
	if r, _, _ := pQueryDisplayConfig.Call(activePaths, uintptr(unsafe.Pointer(&np)), uintptr(unsafe.Pointer(&paths[0])),
		uintptr(unsafe.Pointer(&nm)), uintptr(unsafe.Pointer(&modes[0])), 0); r != 0 {
		return m
	}
	for _, p := range paths[:min(int(np), len(paths))] {
		src := displaySourceName{displayInfoHeader: displayInfoHeader{kind: 1, adapter: p.sourceAdapter, id: p.sourceID}}
		src.size = uint32(unsafe.Sizeof(src))
		dst := displayTargetName{displayInfoHeader: displayInfoHeader{kind: 2, adapter: p.targetAdapter, id: p.targetID}}
		dst.size = uint32(unsafe.Sizeof(dst))
		if r, _, _ := pDisplayConfigGetDeviceInfo.Call(uintptr(unsafe.Pointer(&src))); r != 0 {
			continue
		}
		if r, _, _ := pDisplayConfigGetDeviceInfo.Call(uintptr(unsafe.Pointer(&dst))); r != 0 {
			continue
		}
		id, name := windows.UTF16ToString(src.name[:]), windows.UTF16ToString(dst.name[:])
		if m[id] == "" && name != "" { // mirrored monitors share one: the first will do
			m[id] = name
		}
	}
	return m
}

// Windows checks these sizes, so a wrong one should fail the build, not the phone.
var (
	_ = [1]struct{}{}[unsafe.Sizeof(dxgiOutputDesc{})-96]
	_ = [1]struct{}{}[unsafe.Sizeof(displayDevice{})-840]
	_ = [1]struct{}{}[unsafe.Sizeof(displayPath{})-72]
	_ = [1]struct{}{}[unsafe.Sizeof(displayMode{})-64]
	_ = [1]struct{}{}[unsafe.Sizeof(displaySourceName{})-84]
	_ = [1]struct{}{}[unsafe.Sizeof(displayTargetName{})-420]
)

// sysScreenImage copies a screen, scaled to w×h. It fails while Windows is
// locked or showing an administrator prompt.
func sysScreenImage(s Screen, w, h int) (image.Image, error) {
	const (
		halftone = 4
		srcCopy  = 0x00CC0020
	)
	desktop, _, _ := pGetDC.Call(0)
	if desktop == 0 {
		return nil, errors.New("GetDC failed")
	}
	defer pReleaseDC.Call(0, desktop)
	mem, _, _ := pCreateCompatibleDC.Call(desktop)
	if mem == 0 {
		return nil, errors.New("CreateCompatibleDC failed")
	}
	defer pDeleteDC.Call(mem)
	bmp, _, _ := pCreateCompatibleBitmap.Call(desktop, uintptr(w), uintptr(h))
	if bmp == 0 {
		return nil, errors.New("CreateCompatibleBitmap failed")
	}
	defer pDeleteObject.Call(bmp)
	old, _, _ := pSelectObject.Call(mem, bmp)
	_, _, _ = pSetStretchBltMode.Call(mem, halftone)
	ok, _, _ := pStretchBlt.Call(mem, 0, 0, uintptr(w), uintptr(h),
		desktop, uintptr(s.x), uintptr(s.y), uintptr(s.Width), uintptr(s.Height), srcCopy)
	_, _, _ = pSelectObject.Call(mem, old) // GetDIBits wants it back out
	if ok == 0 {
		return nil, errors.New("StretchBlt failed")
	}
	pix, err := dibPixels(bmp, w, h)
	if err != nil {
		return nil, err
	}
	return bgraImage(pix, w, h), nil
}
