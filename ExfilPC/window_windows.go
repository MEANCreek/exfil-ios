//go:build windows

package main

import (
	"os"

	"golang.org/x/sys/windows"
)

const isMock = false

func fatal(msg string) {
	t, _ := windows.UTF16PtrFromString("Exfil PC")
	m, _ := windows.UTF16PtrFromString(msg)
	windows.MessageBox(0, m, t, windows.MB_ICONERROR)
	os.Exit(1)
}
