package main

// Tile art for games that have no cover picture (Epic games, the BSG
// launcher, Steam games whose library art isn't downloaded): the game's own
// program icon, large, on an Exfil-coloured card with the game's name under
// it. Apollo serves the picture to the phone like any other cover, so the
// iOS app shows it on the game's tile with no change there.

import (
	"image"
	"image/color"
	"os"
	"strings"

	"golang.org/x/image/draw"
	"golang.org/x/image/font"
	"golang.org/x/image/font/opentype"
	"golang.org/x/image/math/fixed"
)

const (
	posterW = 600
	posterH = 900
)

// iconPoster draws the card. icon may be nil (name only).
func iconPoster(icon image.Image, name string) image.Image {
	dst := image.NewRGBA(image.Rect(0, 0, posterW, posterH))
	// Olive gradient, the same colours as Exfil's backgrounds
	top, bottom := color.RGBA{0x2c, 0x2e, 0x22, 0xff}, color.RGBA{0x0c, 0x0d, 0x0a, 0xff}
	for y := 0; y < posterH; y++ {
		t := float64(y) / float64(posterH-1)
		c := color.RGBA{
			uint8(float64(top.R)*(1-t) + float64(bottom.R)*t),
			uint8(float64(top.G)*(1-t) + float64(bottom.G)*t),
			uint8(float64(top.B)*(1-t) + float64(bottom.B)*t), 0xff}
		for x := 0; x < posterW; x++ {
			dst.SetRGBA(x, y, c)
		}
	}
	if icon != nil {
		const size = 320
		r := image.Rect((posterW-size)/2, 190, (posterW+size)/2, 190+size)
		draw.CatmullRom.Scale(dst, r, icon, icon.Bounds(), draw.Over, nil)
	}
	drawPosterName(dst, name, 600)
	return dst
}

// widePoster puts a wide picture (a Steam header) across a tall card, with
// the name under it.
func widePoster(pic image.Image, name string) image.Image {
	dst := iconPoster(nil, "").(*image.RGBA)
	b := pic.Bounds()
	w := posterW
	h := b.Dy() * w / b.Dx()
	top := 230
	draw.CatmullRom.Scale(dst, image.Rect(0, top, w, top+h), pic, b, draw.Over, nil)
	drawPosterName(dst, name, top+h+60)
	return dst
}

// drawPosterName writes the name centred from baseline y, wrapped to three
// lines, in the PC's own Bahnschrift (Segoe UI if it's missing). Without
// either font the card just has no name.
func drawPosterName(dst *image.RGBA, name string, y int) {
	if strings.TrimSpace(name) == "" {
		return
	}
	face := posterFace(56)
	if face == nil {
		return
	}
	defer face.Close()
	d := &font.Drawer{Dst: dst, Src: image.NewUniform(color.RGBA{0xd6, 0xcc, 0xab, 0xff}), Face: face}
	lines := wrapWords(strings.ToUpper(name), func(s string) int { return d.MeasureString(s).Ceil() }, posterW-80)
	if len(lines) > 3 {
		lines = append(lines[:2], lines[2]+"…")
	}
	lineH := face.Metrics().Height.Ceil() + 4
	for i, ln := range lines {
		w := d.MeasureString(ln).Ceil()
		d.Dot = fixed.P((posterW-w)/2, y+i*lineH+face.Metrics().Ascent.Ceil())
		d.DrawString(ln)
	}
}

func wrapWords(s string, width func(string) int, max int) []string {
	var lines []string
	cur := ""
	for _, w := range strings.Fields(s) {
		next := w
		if cur != "" {
			next = cur + " " + w
		}
		if cur != "" && width(next) > max {
			lines = append(lines, cur)
			cur = w
		} else {
			cur = next
		}
	}
	if cur != "" {
		lines = append(lines, cur)
	}
	return lines
}

func posterFace(size float64) font.Face {
	for _, p := range sysFontPaths() {
		b, err := os.ReadFile(p)
		if err != nil {
			continue
		}
		f, err := opentype.Parse(b)
		if err != nil {
			continue
		}
		face, err := opentype.NewFace(f, &opentype.FaceOptions{Size: size, DPI: 72, Hinting: font.HintingFull})
		if err == nil {
			return face
		}
	}
	return nil
}

// iconSource strips the ",index" Windows adds to icon paths
// ("C:\Games\x.exe,0") and surrounding quotes.
func iconSource(p string) string {
	p = strings.Trim(strings.TrimSpace(p), `"`)
	if i := strings.LastIndex(p, ","); i > 0 && !strings.ContainsAny(p[i:], `\/`) {
		p = strings.Trim(p[:i], `"`)
	}
	return p
}
