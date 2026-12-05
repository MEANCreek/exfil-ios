//go:build windows

package main

// Exfil PC lives in the system tray: closing the window hides it, and a
// scheduled task starts it hidden (--tray) when the user signs in, so the
// phone's /exfil/info and the speed test keep working. Apollo's own tray icon
// is turned off (system_tray = disabled) so there's one icon, Exfil's.
//
// Everything here runs on the UI thread: the tray's hidden window and the
// WebView2 window share one message loop.

import (
	"encoding/xml"
	"errors"
	"fmt"
	"os"
	"os/user"
	"path/filepath"
	"runtime"
	"strings"
	"time"
	"unicode/utf16"
	"unsafe"

	"github.com/jchv/go-webview2"
	"golang.org/x/sys/windows"
)

var (
	user32  = windows.NewLazySystemDLL("user32.dll")
	shell32 = windows.NewLazySystemDLL("shell32.dll")

	pRegisterClassExW            = user32.NewProc("RegisterClassExW")
	pCreateWindowExW             = user32.NewProc("CreateWindowExW")
	pDefWindowProcW              = user32.NewProc("DefWindowProcW")
	pCallWindowProcW             = user32.NewProc("CallWindowProcW")
	pSetWindowLongPtrW           = user32.NewProc("SetWindowLongPtrW")
	pGetMessageW                 = user32.NewProc("GetMessageW")
	pTranslateMessage            = user32.NewProc("TranslateMessage")
	pDispatchMessageW            = user32.NewProc("DispatchMessageW")
	pPostMessageW                = user32.NewProc("PostMessageW")
	pFindWindowW                 = user32.NewProc("FindWindowW")
	pRegisterWindowMessageW      = user32.NewProc("RegisterWindowMessageW")
	pCreatePopupMenu             = user32.NewProc("CreatePopupMenu")
	pAppendMenuW                 = user32.NewProc("AppendMenuW")
	pSetMenuDefaultItem          = user32.NewProc("SetMenuDefaultItem")
	pTrackPopupMenu              = user32.NewProc("TrackPopupMenu")
	pDestroyMenu                 = user32.NewProc("DestroyMenu")
	pSetForegroundWindow         = user32.NewProc("SetForegroundWindow")
	pGetCursorPos                = user32.NewProc("GetCursorPos")
	pLoadImageW                  = user32.NewProc("LoadImageW")
	pGetSystemMetrics            = user32.NewProc("GetSystemMetrics")
	pShowWindow                  = user32.NewProc("ShowWindow")
	pIsWindowVisible             = user32.NewProc("IsWindowVisible")
	pIsIconic                    = user32.NewProc("IsIconic")
	pShellNotifyIconW            = shell32.NewProc("Shell_NotifyIconW")
	pChangeWindowMessageFilterEx = user32.NewProc("ChangeWindowMessageFilterEx")
)

const (
	trayClass = "ExfilPCTray"
	taskName  = "Exfil PC"

	wmNull      = 0x0000
	wmClose     = 0x0010
	wmCommand   = 0x0111
	wmLButtonUp = 0x0202
	wmRButtonUp = 0x0205
	wmTray      = 0x8000 + 1 // WM_APP+1: tray icon events
	wmShowUI    = 0x8000 + 2 // WM_APP+2: another copy of Exfil PC asked us to show

	nimAdd     = 0
	nimModify  = 1
	nimDelete  = 2
	nifMessage = 0x1
	nifIcon    = 0x2
	nifTip     = 0x4
	nifInfo    = 0x10
	niifUser   = 0x4

	mfString    = 0x0
	mfChecked   = 0x8
	mfSeparator = 0x800

	menuOpen      = 1
	menuRestart   = 2
	menuAutostart = 3
	menuQuit      = 4
)

type notifyIconData struct {
	CbSize           uint32
	HWnd             uintptr
	UID              uint32
	UFlags           uint32
	UCallbackMessage uint32
	HIcon            uintptr
	SzTip            [128]uint16
	DwState          uint32
	DwStateMask      uint32
	SzInfo           [256]uint16
	UVersion         uint32
	SzInfoTitle      [64]uint16
	DwInfoFlags      uint32
	GuidItem         windows.GUID
	HBalloonIcon     uintptr
}

type wndClassEx struct {
	Size       uint32
	Style      uint32
	WndProc    uintptr
	ClsExtra   int32
	WndExtra   int32
	Instance   uintptr
	Icon       uintptr
	Cursor     uintptr
	Background uintptr
	MenuName   *uint16
	ClassName  *uint16
	IconSm     uintptr
}

type winMsg struct {
	HWnd    uintptr
	Message uint32
	WParam  uintptr
	LParam  uintptr
	Time    uint32
	Pt      struct{ X, Y int32 }
	Private uint32
}

var ui struct {
	app            *App
	url            string
	tray           uintptr
	icon           uintptr
	taskbarCreated uintptr
	view           webview2.WebView
	viewHwnd       uintptr
	viewProc       uintptr
	wantShow       bool
}

// runUI shows Exfil PC in the tray, plus its window unless hidden. It returns
// false only if the window was wanted and WebView2 isn't available; otherwise
// it runs until the user picks Quit.
func runUI(url string, hidden bool, app *App) bool {
	runtime.LockOSThread()
	ui.url, ui.app = url, app
	if !hidden && !createView() {
		return false
	}
	createTray()
	go hideApolloTray()
	go func() {
		if !getSettings().NoAutostart {
			if err := setAutostart(true); err != nil {
				logLine("Couldn't set Exfil PC to start with Windows: " + err.Error())
			}
		}
	}()

	// Until there's a window, pump messages for the tray ourselves
	for ui.view == nil {
		var m winMsg
		if r, _, _ := pGetMessageW.Call(uintptr(unsafe.Pointer(&m)), 0, 0, 0); int32(r) <= 0 {
			quit()
		}
		pTranslateMessage.Call(uintptr(unsafe.Pointer(&m)))
		pDispatchMessageW.Call(uintptr(unsafe.Pointer(&m)))
		if ui.wantShow {
			ui.wantShow = false
			if !createView() {
				sysOpenURL(url) // no WebView2: the browser it is
			}
		}
	}
	ui.view.Run() // also delivers the tray's messages
	quit()
	return true
}

// createView makes the WebView2 window. Closing it only hides it.
func createView() bool {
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
	w.SetSize(940, 640, webview2.HintMin)
	w.Navigate(ui.url)
	ui.view = w
	ui.viewHwnd = uintptr(w.Window())
	const gwlpWndProc = ^uintptr(3) // -4
	ui.viewProc, _, _ = pSetWindowLongPtrW.Call(ui.viewHwnd, gwlpWndProc, windows.NewCallback(viewProc))
	return true
}

func viewProc(hwnd, msg, wp, lp uintptr) uintptr {
	if msg == wmClose {
		pShowWindow.Call(hwnd, 0) // SW_HIDE
		if s := getSettings(); !s.TrayHintShown {
			setSetting(func(s *Settings) { s.TrayHintShown = true })
			trayBalloon("Exfil PC is still running", "It stays here so your phone can always reach this PC. Right-click the icon to quit.")
		}
		return 0
	}
	r, _, _ := pCallWindowProcW.Call(ui.viewProc, hwnd, msg, wp, lp)
	return r
}

func showView() {
	if ui.view == nil {
		ui.wantShow = true // runUI's loop makes it after this message
		return
	}
	if r, _, _ := pIsIconic.Call(ui.viewHwnd); r != 0 {
		pShowWindow.Call(ui.viewHwnd, 9) // SW_RESTORE
	} else {
		pShowWindow.Call(ui.viewHwnd, 5) // SW_SHOW
	}
	pSetForegroundWindow.Call(ui.viewHwnd)
}

// windowShowing says whether the Exfil PC window is on screen.
func windowShowing() bool {
	if ui.viewHwnd == 0 {
		return false
	}
	r, _, _ := pIsWindowVisible.Call(ui.viewHwnd)
	return r != 0
}

func quit() {
	removeTray()
	os.Exit(0)
}

// ---------------------------------------------------------------- tray icon

func createTray() {
	var inst windows.Handle
	_ = windows.GetModuleHandleEx(0, nil, &inst)
	cls, _ := windows.UTF16PtrFromString(trayClass)
	wc := wndClassEx{Instance: uintptr(inst), ClassName: cls, WndProc: windows.NewCallback(trayProc)}
	wc.Size = uint32(unsafe.Sizeof(wc))
	pRegisterClassExW.Call(uintptr(unsafe.Pointer(&wc)))
	// A plain hidden top-level window (not message-only) so FindWindow and
	// "TaskbarCreated" reach it
	ui.tray, _, _ = pCreateWindowExW.Call(0, uintptr(unsafe.Pointer(cls)), uintptr(unsafe.Pointer(cls)), 0, 0, 0, 0, 0, 0, 0, uintptr(inst), 0)

	cx, _, _ := pGetSystemMetrics.Call(49)                           // SM_CXSMICON
	cy, _, _ := pGetSystemMetrics.Call(50)                           // SM_CYSMICON
	ui.icon, _, _ = pLoadImageW.Call(uintptr(inst), 1, 1, cx, cy, 0) // icon #1, IMAGE_ICON
	tc, _ := windows.UTF16PtrFromString("TaskbarCreated")
	ui.taskbarCreated, _, _ = pRegisterWindowMessageW.Call(uintptr(unsafe.Pointer(tc)))
	// Exfil PC runs as admin, and Windows drops messages from the (non-admin)
	// taskbar unless they're allowed
	for _, m := range []uintptr{ui.taskbarCreated, wmTray} {
		pChangeWindowMessageFilterEx.Call(ui.tray, m, 1, 0) // MSGFLT_ALLOW
	}
	addTrayIcon()
}

func trayData() notifyIconData {
	d := notifyIconData{HWnd: ui.tray, UID: 1}
	d.CbSize = uint32(unsafe.Sizeof(d))
	return d
}

func addTrayIcon() {
	d := trayData()
	d.UFlags = nifMessage | nifIcon | nifTip
	d.UCallbackMessage = wmTray
	d.HIcon = ui.icon
	copy(d.SzTip[:127], utf16.Encode([]rune("Exfil PC")))
	pShellNotifyIconW.Call(nimAdd, uintptr(unsafe.Pointer(&d)))
}

func removeTray() {
	if ui.tray == 0 {
		return
	}
	d := trayData()
	pShellNotifyIconW.Call(nimDelete, uintptr(unsafe.Pointer(&d)))
}

func trayBalloon(title, text string) {
	d := trayData()
	d.UFlags = nifInfo
	d.DwInfoFlags = niifUser
	copy(d.SzInfoTitle[:63], utf16.Encode([]rune(title)))
	copy(d.SzInfo[:255], utf16.Encode([]rune(text)))
	pShellNotifyIconW.Call(nimModify, uintptr(unsafe.Pointer(&d)))
}

func trayProc(hwnd, msg, wp, lp uintptr) uintptr {
	switch {
	case msg == wmTray:
		switch lp & 0xFFFF {
		case wmLButtonUp:
			showView()
		case wmRButtonUp:
			trayMenu(hwnd)
		}
		return 0
	case msg == wmShowUI:
		showView()
		return 0
	case ui.taskbarCreated != 0 && msg == ui.taskbarCreated:
		addTrayIcon() // Explorer restarted
		return 0
	}
	r, _, _ := pDefWindowProcW.Call(hwnd, msg, wp, lp)
	return r
}

func trayMenu(hwnd uintptr) {
	m, _, _ := pCreatePopupMenu.Call()
	add := func(flags, id uintptr, text string) {
		p, _ := windows.UTF16PtrFromString(text)
		pAppendMenuW.Call(m, flags, id, uintptr(unsafe.Pointer(p)))
	}
	add(mfString, menuOpen, "Open Exfil PC")
	add(mfString, menuRestart, "Restart Apollo")
	add(mfSeparator, 0, "")
	auto := uintptr(mfString)
	if !getSettings().NoAutostart {
		auto |= mfChecked
	}
	add(auto, menuAutostart, "Start with Windows")
	add(mfSeparator, 0, "")
	add(mfString, menuQuit, "Quit Exfil PC")
	pSetMenuDefaultItem.Call(m, menuOpen, 0)

	var pt struct{ X, Y int32 }
	pGetCursorPos.Call(uintptr(unsafe.Pointer(&pt)))
	pSetForegroundWindow.Call(hwnd) // so the menu closes when clicking elsewhere
	const tpmReturnCmd, tpmRightButton = 0x100, 0x2
	cmd, _, _ := pTrackPopupMenu.Call(m, tpmReturnCmd|tpmRightButton, uintptr(pt.X), uintptr(pt.Y), 0, hwnd, 0)
	pPostMessageW.Call(hwnd, wmNull, 0, 0)
	pDestroyMenu.Call(m)

	switch cmd {
	case menuOpen:
		showView()
	case menuRestart:
		if ui.app != nil {
			_ = ui.app.runAction("apollo.restart")
		}
		showView() // shows the progress
	case menuAutostart:
		on := getSettings().NoAutostart // flip it
		setSetting(func(s *Settings) { s.NoAutostart = !on })
		go func() {
			if err := setAutostart(on); err != nil {
				logLine("Start with Windows: " + err.Error())
			}
		}()
	case menuQuit:
		quit()
	}
}

// ---------------------------------------------------------------- one copy at a time

// signalRunningCopy looks for an Exfil PC that's already running and, if
// there is one, asks it to show its window (unless show is false). True means
// this copy should exit. After an update the old copy is still on its way
// out, so wait for it instead.
func signalRunningCopy(show, afterUpdate bool) bool {
	cls, _ := windows.UTF16PtrFromString(trayClass)
	deadline := time.Now().Add(10 * time.Second)
	for {
		h, _, _ := pFindWindowW.Call(uintptr(unsafe.Pointer(cls)), 0)
		if h == 0 {
			return false
		}
		if !afterUpdate || time.Now().After(deadline) {
			if show {
				pPostMessageW.Call(h, wmShowUI, 0, 0)
			}
			return true
		}
		time.Sleep(200 * time.Millisecond)
	}
}

// restartArgs are the arguments for the new copy after an update: hidden if
// the window is hidden now.
func restartArgs() []string {
	args := []string{"--updated"}
	if !windowShowing() {
		args = append(args, "--tray")
	}
	return args
}

// ---------------------------------------------------------------- start with Windows

// setAutostart adds or removes a scheduled task that starts Exfil PC in the
// tray at sign-in. A task, not the Run key, because Exfil PC runs as admin
// and Windows skips admin apps in the Run key. It also runs on battery.
func setAutostart(on bool) error {
	if on && !sysInProgramFiles() {
		// The task runs with admin rights at every sign-in. From a folder the
		// user can write to (Downloads), any program could swap the exe and get
		// admin silently, so only an installed copy may start with Windows.
		_ = setAutostart(false)
		return errors.New("only an installed copy can start with Windows: use ExfilPC-Setup.exe")
	}
	if !on {
		out, err := sysRun("schtasks", "/delete", "/tn", taskName, "/f")
		if err != nil && !strings.Contains(strings.ToLower(out), "cannot find") {
			return fmt.Errorf("%v: %s", err, strings.TrimSpace(out))
		}
		return nil
	}
	u, err := user.Current()
	if err != nil {
		return err
	}
	esc := func(s string) string {
		var b strings.Builder
		_ = xml.EscapeText(&b, []byte(s))
		return b.String()
	}
	task := fmt.Sprintf(`<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.2" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo><Description>Starts Exfil PC in the system tray when you sign in, so your phone can always reach this PC.</Description></RegistrationInfo>
  <Triggers><LogonTrigger><Enabled>true</Enabled><UserId>%[1]s</UserId></LogonTrigger></Triggers>
  <Principals><Principal id="Author"><UserId>%[1]s</UserId><LogonType>InteractiveToken</LogonType><RunLevel>HighestAvailable</RunLevel></Principal></Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <ExecutionTimeLimit>PT0S</ExecutionTimeLimit>
    <Priority>4</Priority>
  </Settings>
  <Actions Context="Author"><Exec><Command>%[2]s</Command><Arguments>--tray</Arguments></Exec></Actions>
</Task>
`, esc(u.Username), esc(sysExePath()))
	// schtasks wants the file in UTF-16 with a byte order mark
	u16 := utf16.Encode([]rune(string(rune(0xFEFF)) + task))
	buf := make([]byte, len(u16)*2)
	for i, c := range u16 {
		buf[2*i], buf[2*i+1] = byte(c), byte(c>>8)
	}
	path := filepath.Join(os.TempDir(), "exfilpc-task.xml")
	if err := os.WriteFile(path, buf, 0o600); err != nil {
		return err
	}
	defer os.Remove(path)
	out, err := sysRun("schtasks", "/create", "/tn", taskName, "/xml", path, "/f")
	if err != nil {
		return fmt.Errorf("%v: %s", err, strings.TrimSpace(out))
	}
	return nil
}
