//go:build !windows

package main

import (
	"image"
	"image/color"
	"time"
)

// Two monitors and the screen Apollo makes for a stream.
func sysScreens() ([]Screen, error) {
	return []Screen{
		{ID: `\\.\DISPLAY1`, Number: 1, Name: "DELL U2720Q", Width: 3840, Height: 2160, Primary: true},
		{ID: `\\.\DISPLAY2`, Number: 2, Name: "LG ULTRAGEAR", Width: 1440, Height: 2560, x: 3840},
		{ID: `\\.\DISPLAY9`, Number: 3, Width: 2622, Height: 1206, Virtual: true, x: 5280},
	}, nil
}

// sysScreenImage draws a pretend desktop: a window over a gradient, in a
// different place each second.
func sysScreenImage(s Screen, w, h int) (image.Image, error) {
	img := image.NewRGBA(image.Rect(0, 0, w, h))
	left := w/10 + int(time.Now().Unix()%10)*w/40
	window := image.Rect(left, h/5, left+w/2, h*7/10)
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			c := color.RGBA{uint8(40 * s.Number), uint8(60 + 120*y/h), uint8(90 + 120*x/w), 255}
			switch p := image.Pt(x, y); {
			case y > h*19/20:
				c = color.RGBA{20, 22, 28, 255}
			case p.In(window) && y < h/5+h/20:
				c = color.RGBA{70, 74, 84, 255}
			case p.In(window):
				c = color.RGBA{236, 238, 242, 255}
			}
			img.SetRGBA(x, y, c)
		}
	}
	return img, nil
}
