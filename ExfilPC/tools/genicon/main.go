// genicon draws the Exfil PC logo (the chevron mark from web/index.html) for
// the exe and installer icons: a 256×256 PNG, or a multi-size .ico.
//
//	go run ./tools/genicon winres/icon.png
//	go run ./tools/genicon installer/exfilpc.ico
package main

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/png"
	"math"
	"os"
)

type rgba struct{ r, g, b, a float64 }

func over(dst, src rgba) rgba {
	a := src.a + dst.a*(1-src.a)
	if a == 0 {
		return rgba{}
	}
	mix := func(s, d float64) float64 { return (s*src.a + d*dst.a*(1-src.a)) / a }
	return rgba{mix(src.r, dst.r), mix(src.g, dst.g), mix(src.b, dst.b), a}
}

func segDist(px, py, ax, ay, bx, by float64) float64 {
	dx, dy := bx-ax, by-ay
	t := math.Max(0, math.Min(1, ((px-ax)*dx+(py-ay)*dy)/(dx*dx+dy*dy)))
	return math.Hypot(px-(ax+t*dx), py-(ay+t*dy))
}

func roundRectDist(px, py, x, y, w, h, r float64) float64 {
	cx, cy := x+w/2, y+h/2
	qx := math.Abs(px-cx) - (w/2 - r)
	qy := math.Abs(py-cy) - (h/2 - r)
	return math.Hypot(math.Max(qx, 0), math.Max(qy, 0)) + math.Min(math.Max(qx, qy), 0) - r
}

// sample returns the logo's colour at (x, y) in its 64×64 design units.
func sample(x, y float64) rgba {
	khaki := rgba{0xc4 / 255.0, 0xb5 / 255.0, 0x85 / 255.0, 1}
	var c rgba
	d := roundRectDist(x, y, 2, 2, 60, 60, 12)
	if d <= 0 {
		c = over(c, rgba{0x23 / 255.0, 0x26 / 255.0, 0x1b / 255.0, 1})
	}
	if math.Abs(d) <= 0.75 { // hairline border
		k := khaki
		k.a = 0.35
		c = over(c, k)
	}
	chevron := func(base float64, alpha float64) {
		if segDist(x, y, 14, base, 32, base-16) <= 3 || segDist(x, y, 32, base-16, 50, base) <= 3 {
			k := khaki
			k.a = alpha
			c = over(c, k)
		}
	}
	chevron(40, 1)
	chevron(52, 0.55)
	if math.Hypot(x-32, y-12) <= 4 {
		c = over(c, rgba{0x78 / 255.0, 1, 0x6e / 255.0, 1})
	}
	return c
}

func render(size int) *image.NRGBA {
	const ss = 4 // 4×4 supersampling for smooth edges
	img := image.NewNRGBA(image.Rect(0, 0, size, size))
	for py := 0; py < size; py++ {
		for px := 0; px < size; px++ {
			var r, g, b, a float64
			for sy := 0; sy < ss; sy++ {
				for sx := 0; sx < ss; sx++ {
					x := (float64(px) + (float64(sx)+0.5)/ss) * 64 / float64(size)
					y := (float64(py) + (float64(sy)+0.5)/ss) * 64 / float64(size)
					c := sample(x, y)
					r, g, b, a = r+c.r*c.a, g+c.g*c.a, b+c.b*c.a, a+c.a
				}
			}
			if a == 0 {
				continue
			}
			n := float64(ss * ss)
			img.SetNRGBA(px, py, color.NRGBA{uint8(r / a * 255), uint8(g / a * 255), uint8(b / a * 255), uint8(a / n * 255)})
		}
	}
	return img
}

// dib is an icon image in the classic BMP layout (32-bit BGRA, bottom-up, plus
// the 1-bit AND mask), which every Windows tool reads.
func dib(img *image.NRGBA) []byte {
	n := img.Bounds().Dx()
	var buf bytes.Buffer
	hdr := struct {
		Size                      uint32
		Width, Height             int32
		Planes, BitCount          uint16
		Compression, SizeImage    uint32
		XPels, YPels, Used, Imprt uint32
	}{40, int32(n), int32(2 * n), 1, 32, 0, 0, 0, 0, 0, 0}
	binary.Write(&buf, binary.LittleEndian, hdr)
	for y := n - 1; y >= 0; y-- {
		for x := 0; x < n; x++ {
			c := img.NRGBAAt(x, y)
			buf.Write([]byte{c.B, c.G, c.R, c.A})
		}
	}
	maskRow := ((n + 31) / 32) * 4
	buf.Write(make([]byte, maskRow*n)) // all zero: alpha decides
	return buf.Bytes()
}

func writeICO(path string) error {
	sizes := []int{16, 24, 32, 48, 64, 256}
	var images [][]byte
	for _, n := range sizes {
		img := render(n)
		if n == 256 {
			var p bytes.Buffer
			if err := png.Encode(&p, img); err != nil {
				return err
			}
			images = append(images, p.Bytes())
		} else {
			images = append(images, dib(img))
		}
	}
	var out bytes.Buffer
	binary.Write(&out, binary.LittleEndian, []uint16{0, 1, uint16(len(sizes))})
	offset := 6 + 16*len(sizes)
	for i, n := range sizes {
		dim := byte(n)
		if n == 256 {
			dim = 0
		}
		out.Write([]byte{dim, dim, 0, 0})
		binary.Write(&out, binary.LittleEndian, []uint16{1, 32})
		binary.Write(&out, binary.LittleEndian, []uint32{uint32(len(images[i])), uint32(offset)})
		offset += len(images[i])
	}
	for _, b := range images {
		out.Write(b)
	}
	return os.WriteFile(path, out.Bytes(), 0o644)
}

func main() {
	path := os.Args[1]
	if len(path) > 4 && path[len(path)-4:] == ".ico" {
		if err := writeICO(path); err != nil {
			panic(err)
		}
		return
	}
	f, err := os.Create(path)
	if err != nil {
		panic(err)
	}
	defer f.Close()
	if err := png.Encode(f, render(256)); err != nil {
		panic(err)
	}
}
