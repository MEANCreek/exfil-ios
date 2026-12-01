//go:build windows

package main

import (
	"os"

	"github.com/jchv/go-webview2"
	"golang.org/x/sys/windows"
)

const isMock = false

// showWindow opens the UI in a WebView2 window and returns when it's closed.
// It returns false if WebView2 isn't available.
func showWindow(url string) bool {
	w := webview2.NewWithOptions(webview2.WebViewOptions{
		AutoFocus: true,
		DataPath:  sysDataDir() + `\webview`,
		WindowOptions: webview2.WindowOptions{
			Title:  "Exfil PC",
			Width:  1180,
			Height: 820,
			IconId: 1, // the Exfil logo (winres/winres.json, RT_GROUP_ICON #1)
			Center: true,
		},
	})
	if w == nil {
		return false
	}
	defer w.Destroy()
	w.SetSize(940, 640, webview2.HintMin)
	w.Navigate(url)
	w.Run()
	os.Exit(0)
	return true
}

func fatal(msg string) {
	t, _ := windows.UTF16PtrFromString("Exfil PC")
	m, _ := windows.UTF16PtrFromString(msg)
	windows.MessageBox(0, m, t, windows.MB_ICONERROR)
	os.Exit(1)
}
