//go:build windows

package main

import (
	"errors"
	"image"
	"os"
	"path/filepath"
	"unsafe"

	"golang.org/x/sys/windows"
)

var (
	gdi32 = windows.NewLazySystemDLL("gdi32.dll")

	pPrivateExtractIconsW = user32.NewProc("PrivateExtractIconsW")
	pGetIconInfo          = user32.NewProc("GetIconInfo")
	pDestroyIcon          = user32.NewProc("DestroyIcon")
	pGetDC                = user32.NewProc("GetDC")
	pReleaseDC            = user32.NewProc("ReleaseDC")
	pGetDIBits            = gdi32.NewProc("GetDIBits")
	pGetObjectW           = gdi32.NewProc("GetObjectW")
	pDeleteObject         = gdi32.NewProc("DeleteObject")
)

type iconInfo struct {
	fIcon              int32
	xHotspot, yHotspot uint32
	hbmMask, hbmColor  uintptr
}

type winBitmap struct {
	bmType, bmWidth, bmHeight, bmWidthBytes int32
	bmPlanes, bmBitsPixel                   uint16
	bmBits                                  uintptr
}

type bitmapInfo struct {
	biSize                           uint32
	biWidth, biHeight                int32
	biPlanes, biBitCount             uint16
	biCompression, biSizeImage       uint32
	biXPelsPerMeter, biYPelsPerMeter int32
	biClrUsed, biClrImportant        uint32
	colors                           [4]uint32 // room for a colour table GDI may write
}

// sysExeIcon reads the program's largest icon (up to 256 px) as an image.
func sysExeIcon(path string) (image.Image, error) {
	path = iconSource(path)
	if path == "" || !sysFileExists(path) {
		return nil, errors.New("no icon file")
	}
	p, err := windows.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	var hicon uintptr
	var id uint32
	n, _, _ := pPrivateExtractIconsW.Call(uintptr(unsafe.Pointer(p)), 0, 256, 256,
		uintptr(unsafe.Pointer(&hicon)), uintptr(unsafe.Pointer(&id)), 1, 0)
	if n == 0 || n == 0xFFFFFFFF || hicon == 0 {
		return nil, errors.New("no icon in " + filepath.Base(path))
	}
	defer pDestroyIcon.Call(hicon)

	var ii iconInfo
	if r, _, _ := pGetIconInfo.Call(hicon, uintptr(unsafe.Pointer(&ii))); r == 0 {
		return nil, errors.New("GetIconInfo failed")
	}
	if ii.hbmMask != 0 {
		defer pDeleteObject.Call(ii.hbmMask)
	}
	if ii.hbmColor == 0 {
		return nil, errors.New("monochrome icon")
	}
	defer pDeleteObject.Call(ii.hbmColor)

	var bm winBitmap
	if r, _, _ := pGetObjectW.Call(ii.hbmColor, unsafe.Sizeof(bm), uintptr(unsafe.Pointer(&bm))); r == 0 || bm.bmWidth <= 0 || bm.bmHeight <= 0 {
		return nil, errors.New("GetObject failed")
	}
	w, h := int(bm.bmWidth), int(bm.bmHeight)

	color, err := dibPixels(ii.hbmColor, w, h)
	if err != nil {
		return nil, err
	}
	hasAlpha := false
	for i := 3; i < len(color); i += 4 {
		if color[i] != 0 {
			hasAlpha = true
			break
		}
	}
	var mask []byte
	if !hasAlpha && ii.hbmMask != 0 {
		mask, _ = dibPixels(ii.hbmMask, w, h)
	}

	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for i := 0; i < w*h; i++ {
		b, g, r, a := color[i*4], color[i*4+1], color[i*4+2], color[i*4+3]
		if !hasAlpha {
			a = 0xff
			if mask != nil && mask[i*4] != 0 { // white in the mask = see-through
				a = 0
			}
		} else if a > 0 && a < 0xff {
			// GDI gives premultiplied colour; NRGBA wants it straight
			r, g, b = unpremul(r, a), unpremul(g, a), unpremul(b, a)
		}
		img.Pix[i*4], img.Pix[i*4+1], img.Pix[i*4+2], img.Pix[i*4+3] = r, g, b, a
	}
	return img, nil
}

func unpremul(c, a byte) byte {
	v := int(c) * 255 / int(a)
	if v > 255 {
		v = 255
	}
	return byte(v)
}

// dibPixels copies a bitmap out as top-down 32-bit BGRA.
func dibPixels(hbm uintptr, w, h int) ([]byte, error) {
	bi := bitmapInfo{biWidth: int32(w), biHeight: -int32(h), biPlanes: 1, biBitCount: 32}
	bi.biSize = 40
	buf := make([]byte, w*h*4)
	dc, _, _ := pGetDC.Call(0)
	if dc == 0 {
		return nil, errors.New("GetDC failed")
	}
	defer pReleaseDC.Call(0, dc)
	if r, _, _ := pGetDIBits.Call(dc, hbm, 0, uintptr(h), uintptr(unsafe.Pointer(&buf[0])), uintptr(unsafe.Pointer(&bi)), 0); r == 0 {
		return nil, errors.New("GetDIBits failed")
	}
	return buf, nil
}

func sysFontPaths() []string {
	dir := filepath.Join(os.Getenv("WINDIR"), "Fonts")
	return []string{filepath.Join(dir, "bahnschrift.ttf"), filepath.Join(dir, "segoeuib.ttf"), filepath.Join(dir, "segoeui.ttf")}
}
