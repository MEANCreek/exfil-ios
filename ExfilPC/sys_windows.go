//go:build windows

package main

import (
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
	"golang.org/x/sys/windows/svc"
	"golang.org/x/sys/windows/svc/mgr"
)

const createNoWindow = 0x08000000

func sysComputerName() string {
	n, err := os.Hostname()
	if err != nil {
		return "This PC"
	}
	return n
}

func sysWindowsVersion() string {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, `SOFTWARE\Microsoft\Windows NT\CurrentVersion`, registry.QUERY_VALUE)
	if err != nil {
		return "Windows"
	}
	defer k.Close()
	name, _, _ := k.GetStringValue("ProductName")
	disp, _, _ := k.GetStringValue("DisplayVersion")
	build, _, _ := k.GetStringValue("CurrentBuild")
	if b, _ := strconv.Atoi(build); b >= 22000 {
		// ProductName still says "Windows 10" on Windows 11.
		name = strings.Replace(name, "Windows 10", "Windows 11", 1)
	}
	return strings.TrimSpace(name + " " + disp)
}

func sysIsAdmin() bool {
	return windows.GetCurrentProcessToken().IsElevated()
}

func sysExePath() string {
	p, _ := os.Executable()
	return p
}

func sysProgramFiles() string {
	if p := os.Getenv("ProgramW6432"); p != "" {
		return p
	}
	if p := os.Getenv("ProgramFiles"); p != "" {
		return p
	}
	return `C:\Program Files`
}

func sysDataDir() string {
	base := os.Getenv("ProgramData")
	if base == "" {
		base = `C:\ProgramData`
	}
	return filepath.Join(base, "Exfil PC")
}

func hidden(cmd *exec.Cmd) *exec.Cmd {
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: createNoWindow}
	return cmd
}

func sysRun(exe string, args ...string) (string, error) {
	out, err := hidden(exec.Command(exe, args...)).CombinedOutput()
	return string(out), err
}

func sysPowerShell(script string) (string, error) {
	// UTF-8 output so names with accents survive.
	script = "[Console]::OutputEncoding=[Text.Encoding]::UTF8;$ProgressPreference='SilentlyContinue';" + script
	cmd := hidden(exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", script))
	out, err := cmd.Output()
	if err != nil {
		var ee *exec.ExitError
		if errors.As(err, &ee) && len(ee.Stderr) > 0 {
			return string(out), fmt.Errorf("%v: %s", err, strings.TrimSpace(string(ee.Stderr)))
		}
	}
	return string(out), err
}

func sysGPUs() ([]GPU, error) {
	out, err := sysPowerShell(`ConvertTo-Json -Compress -InputObject @(Get-CimInstance Win32_VideoController | ForEach-Object {
  [pscustomobject]@{ name=[string]$_.Name; driverVersion=[string]$_.DriverVersion;
    driverDate= if ($_.DriverDate) { $_.DriverDate.ToString('yyyy-MM-dd') } else { '' } } })`)
	if err != nil {
		return nil, err
	}
	var gpus []GPU
	if err := json.Unmarshal([]byte(strings.TrimSpace(out)), &gpus); err != nil {
		return nil, err
	}
	for i := range gpus {
		gpus[i].Vendor = gpuVendor(gpus[i].Name)
	}
	return gpus, nil
}

func sysService(name string) ServiceInfo {
	m, err := mgr.Connect()
	if err != nil {
		return ServiceInfo{}
	}
	defer m.Disconnect()
	s, err := m.OpenService(name)
	if err != nil {
		return ServiceInfo{}
	}
	defer s.Close()
	st, err := s.Query()
	if err != nil {
		return ServiceInfo{Exists: true}
	}
	return ServiceInfo{Exists: true, Running: st.State == svc.Running || st.State == svc.StartPending}
}

func sysStartService(name string) error {
	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()
	s, err := m.OpenService(name)
	if err != nil {
		return err
	}
	defer s.Close()
	if st, err := s.Query(); err == nil && st.State == svc.Running {
		return nil
	}
	if err := s.Start(); err != nil {
		return err
	}
	return waitService(s, svc.Running)
}

func sysStopService(name string) error {
	m, err := mgr.Connect()
	if err != nil {
		return err
	}
	defer m.Disconnect()
	s, err := m.OpenService(name)
	if err != nil {
		return err
	}
	defer s.Close()
	if st, err := s.Query(); err == nil && st.State == svc.Stopped {
		return nil
	}
	if _, err := s.Control(svc.Stop); err != nil {
		return err
	}
	return waitService(s, svc.Stopped)
}

func waitService(s *mgr.Service, want svc.State) error {
	deadline := time.Now().Add(25 * time.Second)
	for time.Now().Before(deadline) {
		st, err := s.Query()
		if err != nil {
			return err
		}
		if st.State == want {
			return nil
		}
		time.Sleep(400 * time.Millisecond)
	}
	return errors.New("the service didn't respond in time")
}

func sysFileExists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}

// sysFirewallRules returns the rules with this display name, plus (when
// program is set) every rule tied to that program under any name, such as the
// "sunshine.exe" Block rules Windows creates when someone answers its
// "allow access?" prompt with Cancel.
func sysFirewallRules(displayName, program string) ([]FirewallRule, error) {
	out, err := sysPowerShell(fmt.Sprintf(`$name = '%s'; $prog = '%s'
$rules = @()
if ($name) { $rules += @(Get-NetFirewallRule -DisplayName $name -ErrorAction SilentlyContinue) }
if ($prog) {
  $rules += @(Get-NetFirewallApplicationFilter -All | Where-Object {
    [Environment]::ExpandEnvironmentVariables([string]$_.Program) -ieq $prog } | Get-NetFirewallRule -ErrorAction SilentlyContinue)
}
ConvertTo-Json -Compress -InputObject @($rules | Sort-Object -Property Name -Unique | ForEach-Object {
  $f = $_ | Get-NetFirewallApplicationFilter
  $pf = $_ | Get-NetFirewallPortFilter
  [pscustomobject]@{ Name=[string]$_.DisplayName; ID=[string]$_.Name; Enabled=([string]$_.Enabled -eq 'True');
    Inbound=([string]$_.Direction -eq 'Inbound'); Allow=([string]$_.Action -eq 'Allow'); Action=[string]$_.Action;
    Protocol=[string]$pf.Protocol; Program=[Environment]::ExpandEnvironmentVariables([string]$f.Program) } })`,
		psQuote(displayName), psQuote(program)))
	if err != nil {
		return nil, err
	}
	var rules []FirewallRule
	err = json.Unmarshal([]byte(strings.TrimSpace(out)), &rules)
	return rules, err
}

// sysRemoveFirewallRules deletes rules by their unique name (FirewallRule.ID).
func sysRemoveFirewallRules(ids []string) error {
	if len(ids) == 0 {
		return nil
	}
	q := make([]string, len(ids))
	for i, id := range ids {
		q[i] = "'" + psQuote(id) + "'"
	}
	out, err := sysPowerShell("Remove-NetFirewallRule -Name " + strings.Join(q, ",") + " -ErrorAction Stop")
	if err != nil {
		return fmt.Errorf("couldn't remove firewall rules: %v %s", err, strings.TrimSpace(out))
	}
	return nil
}

func sysAddFirewallRules(name, program string) error {
	// The same two rules Apollo's own installer adds (scripts\add-firewall-rule.bat).
	for _, proto := range []string{"tcp", "udp"} {
		out, err := sysRun("netsh", "advfirewall", "firewall", "add", "rule", "name="+name, "dir=in", "action=allow",
			"protocol="+proto, "program="+program, "enable=yes")
		if err != nil {
			return fmt.Errorf("netsh: %v %s", err, strings.TrimSpace(out))
		}
	}
	return nil
}

func psQuote(s string) string { return strings.ReplaceAll(s, "'", "''") }

func sysRegistrySubkeyCount(hklmPath string) (int, error) {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, hklmPath, registry.ENUMERATE_SUB_KEYS|registry.QUERY_VALUE)
	if err != nil {
		if errors.Is(err, registry.ErrNotExist) {
			return 0, nil
		}
		return 0, err
	}
	defer k.Close()
	names, err := k.ReadSubKeyNames(-1)
	return len(names), err
}

func sysRegistryExport(hklmPath, file string) error {
	out, err := sysRun("reg", "export", `HKLM\`+hklmPath, file, "/y")
	if err != nil {
		return fmt.Errorf("reg export: %v %s", err, strings.TrimSpace(out))
	}
	return nil
}

func sysRegistryClearSubkeys(hklmPath string) error {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, hklmPath, registry.ENUMERATE_SUB_KEYS)
	if err != nil {
		if errors.Is(err, registry.ErrNotExist) {
			return nil
		}
		return err
	}
	names, err := k.ReadSubKeyNames(-1)
	k.Close()
	if err != nil {
		return err
	}
	var firstErr error
	for _, n := range names {
		// reg delete removes a key and everything below it.
		if out, err := sysRun("reg", "delete", `HKLM\`+hklmPath+`\`+n, "/f"); err != nil && firstErr == nil {
			firstErr = fmt.Errorf("reg delete %s: %v %s", n, err, strings.TrimSpace(out))
		}
	}
	return firstErr
}

func sysKillProcess(image string) {
	_, _ = sysRun("taskkill", "/F", "/IM", image)
}

func sysOpenURL(url string) {
	verb, _ := windows.UTF16PtrFromString("open")
	target, _ := windows.UTF16PtrFromString(url)
	_ = windows.ShellExecute(0, verb, target, nil, nil, windows.SW_SHOWNORMAL)
}

func sysDevicePresent(friendlyNameContains string) bool {
	out, err := sysPowerShell(fmt.Sprintf(`@(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -like '*%s*' -and $_.Status -eq 'OK' }).Count`, psQuote(friendlyNameContains)))
	if err != nil {
		return false
	}
	n, _ := strconv.Atoi(strings.TrimSpace(out))
	return n > 0
}

var hexRe = regexp.MustCompile(`0x[0-9a-fA-F]{8}`)

func sysSleepTimeoutAC() (int, error) {
	out, err := sysRun("powercfg", "/query", "SCHEME_CURRENT", "SUB_SLEEP", "STANDBYIDLE")
	if err != nil {
		return 0, err
	}
	// The labels are translated on non-English Windows, but the order is fixed:
	// min, max, increment, current AC, current DC.
	hexes := hexRe.FindAllString(out, -1)
	if len(hexes) < 2 {
		return 0, errors.New("couldn't read the sleep setting")
	}
	v, err := strconv.ParseUint(hexes[len(hexes)-2][2:], 16, 32)
	return int(v) / 60, err
}

func sysSetSleepTimeoutAC(minutes int) error {
	out, err := sysRun("powercfg", "/change", "standby-timeout-ac", strconv.Itoa(minutes))
	if err != nil {
		return fmt.Errorf("powercfg: %v %s", err, strings.TrimSpace(out))
	}
	return nil
}

func sysProtect(secret []byte) ([]byte, error) {
	if len(secret) == 0 {
		return nil, nil
	}
	in := windows.DataBlob{Size: uint32(len(secret)), Data: &secret[0]}
	var out windows.DataBlob
	if err := windows.CryptProtectData(&in, nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out); err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	return append([]byte(nil), unsafe.Slice(out.Data, out.Size)...), nil
}

func sysUnprotect(blob []byte) ([]byte, error) {
	if len(blob) == 0 {
		return nil, nil
	}
	in := windows.DataBlob{Size: uint32(len(blob)), Data: &blob[0]}
	var out windows.DataBlob
	if err := windows.CryptUnprotectData(&in, nil, nil, 0, nil, windows.CRYPTPROTECT_UI_FORBIDDEN, &out); err != nil {
		return nil, err
	}
	defer windows.LocalFree(windows.Handle(unsafe.Pointer(out.Data)))
	return append([]byte(nil), unsafe.Slice(out.Data, out.Size)...), nil
}

// sysStreamCounters reads how many bytes this PC's network hardware has sent.
// It runs every 2 s during a stream, so it must stay cheap: it used to start
// PowerShell and read the GPU Engine performance counters, and collecting those
// walks every process's GPU queues, which made the PC's own mouse and the
// stream hitch (the same stutter Task Manager's GPU tab causes). This is one
// iphlpapi call per adapter, no process and no GPU query.
func sysStreamCounters() StreamCounters {
	c := StreamCounters{EncoderPercent: -1}
	ifs, err := net.Interfaces()
	if err != nil {
		return c
	}
	for _, ifc := range ifs {
		if ifc.Flags&net.FlagUp == 0 || ifc.Flags&net.FlagLoopback != 0 {
			continue
		}
		row := windows.MibIfRow2{InterfaceIndex: uint32(ifc.Index)}
		if windows.GetIfEntry2Ex(windows.MibIfEntryNormal, &row) != nil {
			continue
		}
		// Real network hardware only: Tailscale's adapter carries the same
		// bytes again on top of the Wi-Fi or Ethernet one
		if row.InterfaceAndOperStatusFlags&0x01 == 0 { // HardwareInterface
			continue
		}
		c.SentBytes += row.OutOctets
	}
	return c
}

// sysInProgramFiles says whether this exe sits under Program Files, which only
// administrators can change.
func sysInProgramFiles() bool {
	dir := strings.ToLower(filepath.Clean(sysProgramFiles())) + `\`
	return strings.HasPrefix(strings.ToLower(filepath.Clean(sysExePath())), dir)
}

// sysInstallSelf copies this exe into Program Files and adds a Start menu shortcut.
func sysInstallSelf() (string, error) {
	src := sysExePath()
	dir := filepath.Join(sysProgramFiles(), "Exfil PC")
	dst := filepath.Join(dir, "ExfilPC.exe")
	if !strings.EqualFold(filepath.Clean(src), filepath.Clean(dst)) {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return "", err
		}
		if err := copyFile(src, dst); err != nil {
			return "", err
		}
	}
	lnk := filepath.Join(os.Getenv("ProgramData"), `Microsoft\Windows\Start Menu\Programs\Exfil PC.lnk`)
	_, err := sysPowerShell(fmt.Sprintf(`$s=(New-Object -ComObject WScript.Shell).CreateShortcut('%s'); $s.TargetPath='%s'; $s.WorkingDirectory='%s'; $s.Description='Set up this PC for Exfil'; $s.Save()`,
		psQuote(lnk), psQuote(dst), psQuote(dir)))
	return dst, err
}

func copyFile(src, dst string) error {
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	tmp := dst + ".new"
	out, err := os.Create(tmp)
	if err != nil {
		return err
	}
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	if err := out.Close(); err != nil {
		return err
	}
	return os.Rename(tmp, dst)
}

// sysRunInstaller runs a downloaded installer and waits for it.
func sysRunInstaller(path string, args ...string) error {
	var cmd *exec.Cmd
	if strings.HasSuffix(strings.ToLower(path), ".msi") {
		cmd = exec.Command("msiexec", append([]string{"/i", path}, args...)...)
	} else {
		cmd = exec.Command(path, args...)
	}
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("installer failed: %v %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

// sysStartDetached runs a program without waiting (used for `tailscale up`).
func sysStartDetached(exe string, args ...string) error {
	return hidden(exec.Command(exe, args...)).Start()
}

func apolloTransport(cfg *tls.Config) http.RoundTripper {
	return &http.Transport{TLSClientConfig: cfg, Proxy: nil}
}

// sysReplaceSelfAndRestart swaps newExe in for the running exe and starts it.
// Windows won't overwrite a running exe but does allow renaming it, so the old
// one becomes ExfilPC.exe.old (deleted by the next start).
func sysReplaceSelfAndRestart(newExe string) error {
	cur := sysExePath()
	old := cur + ".old"
	_ = os.Remove(old)
	if err := os.Rename(cur, old); err != nil {
		return fmt.Errorf("couldn't move the old version aside: %w", err)
	}
	if err := copyFile(newExe, cur); err != nil {
		_ = os.Rename(old, cur) // put the old one back
		return fmt.Errorf("couldn't put the new version in place: %w", err)
	}
	_ = os.Remove(newExe)
	if err := exec.Command(cur, restartArgs()...).Start(); err != nil {
		return fmt.Errorf("installed, but couldn't restart. Open Exfil PC again: %w", err)
	}
	logLine("updated; restarting")
	removeTray()
	os.Exit(0)
	return nil
}

// sysCleanupOldExe removes the exe left behind by an update.
func sysCleanupOldExe() {
	old := sysExePath() + ".old"
	for i := 0; i < 10; i++ {
		if err := os.Remove(old); err == nil || os.IsNotExist(err) {
			return
		}
		time.Sleep(time.Second) // the old process may still be exiting
	}
}

// ---------------------------------------------------------------- latency settings

const graphicsDriversKey = `SYSTEM\CurrentControlSet\Control\GraphicsDrivers`

// sysHAGS reports Hardware-accelerated GPU scheduling (Settings → Display →
// Graphics). HwSchMode 2 = on, 1 = off; missing means Windows' default (off).
func sysHAGS() (bool, error) {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, graphicsDriversKey, registry.QUERY_VALUE)
	if err != nil {
		return false, err
	}
	defer k.Close()
	v, _, err := k.GetIntegerValue("HwSchMode")
	if errors.Is(err, registry.ErrNotExist) {
		return false, nil
	}
	return v == 2, err
}

func sysSetHAGS(on bool) error {
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, graphicsDriversKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	v := uint32(1)
	if on {
		v = 2
	}
	return k.SetDWordValue("HwSchMode", v)
}

const gameBarKey = `Software\Microsoft\GameBar`

// sysGameMode reports Game Mode (Settings → Gaming). AutoGameModeEnabled
// missing means on, Windows' default.
func sysGameMode() (bool, error) {
	k, err := registry.OpenKey(registry.CURRENT_USER, gameBarKey, registry.QUERY_VALUE)
	if errors.Is(err, registry.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return false, err
	}
	defer k.Close()
	v, _, err := k.GetIntegerValue("AutoGameModeEnabled")
	if errors.Is(err, registry.ErrNotExist) {
		return true, nil
	}
	return v != 0, err
}

func sysSetGameMode(on bool) error {
	k, _, err := registry.CreateKey(registry.CURRENT_USER, gameBarKey, registry.SET_VALUE)
	if err != nil {
		return err
	}
	defer k.Close()
	v := uint32(0)
	if on {
		v = 1
	}
	return k.SetDWordValue("AutoGameModeEnabled", v)
}

var powerSchemeRe = regexp.MustCompile(`([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\(([^)]*)\)`)

// sysPowerScheme returns the active power plan's GUID and name.
func sysPowerScheme() (string, string, error) {
	out, err := sysRun("powercfg", "/getactivescheme")
	if err != nil {
		return "", "", fmt.Errorf("powercfg: %v", err)
	}
	m := powerSchemeRe.FindStringSubmatch(out)
	if m == nil {
		return "", "", fmt.Errorf("couldn't read the power plan: %s", strings.TrimSpace(out))
	}
	return strings.ToLower(m[1]), m[2], nil
}

// sysSetPowerScheme makes guid the active plan. If Windows hides that plan
// (PCs with Modern Standby only list Balanced), it adds a copy and uses that.
func sysSetPowerScheme(guid string) error {
	if _, err := sysRun("powercfg", "/setactive", guid); err == nil {
		return nil
	}
	out, err := sysRun("powercfg", "-duplicatescheme", guid)
	if err != nil {
		return fmt.Errorf("Windows doesn't offer that power plan on this PC: %s", strings.TrimSpace(out))
	}
	m := powerSchemeRe.FindStringSubmatch(out)
	if m == nil {
		return fmt.Errorf("powercfg: %s", strings.TrimSpace(out))
	}
	if out, err := sysRun("powercfg", "/setactive", m[1]); err != nil {
		return fmt.Errorf("powercfg: %v %s", err, strings.TrimSpace(out))
	}
	return nil
}

// eeeKeywords are adapter properties that make Ethernet nap between packets
// (IEEE 802.3az and vendor "green" modes). A value of 0 turns each of them off.
var eeeKeywords = []string{"*EEE", "EEE", "EEELinkAdvertisement", "AdvancedEEE", "EnableGreenEthernet", "GreenEthernet", "*GreenEthernet"}

// Power plan: Wireless Adapter Settings > Power Saving Mode.
const (
	wifiPowerSub     = "19cbb8fa-5279-450e-9fac-8a3d5fedd0c1"
	wifiPowerSetting = "12bbebe6-58d6-4636-95bb-3217ef867c1a"
)

var powerIndexRe = regexp.MustCompile(`:\s*0x([0-9a-fA-F]{8})`)

func sysAdapterPower() (AdapterPower, error) {
	q := make([]string, len(eeeKeywords))
	for i, k := range eeeKeywords {
		q[i] = "'" + psQuote(k) + "'"
	}
	out, err := sysPowerShell(`$r = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object { $_.RouteMetric + $_.InterfaceMetric } | Select-Object -First 1
if (-not $r) { throw 'no network adapter has a default route' }
$a = Get-NetAdapter -InterfaceIndex $r.ifIndex
$kw = @(` + strings.Join(q, ",") + `)
$eee = @(Get-NetAdapterAdvancedProperty -Name $a.Name -AllProperties -ErrorAction SilentlyContinue | Where-Object {
  $kw -contains $_.RegistryKeyword -and ([string]$_.RegistryValue) -ne '0' } | ForEach-Object {
  [pscustomobject]@{ Keyword=[string]$_.RegistryKeyword; Name=[string]$_.DisplayName } })
ConvertTo-Json -Compress -Depth 3 -InputObject ([pscustomobject]@{ Name=[string]$a.Name; Desc=[string]$a.InterfaceDescription;
  Wireless=([string]$a.PhysicalMediaType -match '802\.11' -or [string]$a.NdisPhysicalMedium -eq '9'); EEE=$eee })`)
	if err != nil {
		return AdapterPower{WifiPowerSave: -1}, err
	}
	var ap AdapterPower
	if err := json.Unmarshal([]byte(strings.TrimSpace(out)), &ap); err != nil {
		return AdapterPower{WifiPowerSave: -1}, err
	}
	ap.WifiPowerSave = -1
	if ap.Wireless {
		// Lists the AC index, then the DC index; labels are localized, the hex isn't.
		if out, err := sysRun("powercfg", "/query", "SCHEME_CURRENT", wifiPowerSub, wifiPowerSetting); err == nil {
			if m := powerIndexRe.FindStringSubmatch(out); m != nil {
				if v, err := strconv.ParseInt(m[1], 16, 32); err == nil {
					ap.WifiPowerSave = int(v)
				}
			}
		}
	}
	return ap, nil
}

// sysFixAdapterPower turns off the given adapter properties (the adapter
// restarts, dropping the network for a few seconds) and, for Wi-Fi, sets the
// power plan's wireless power saving to Maximum Performance when plugged in.
func sysFixAdapterPower(ap AdapterPower) error {
	for _, p := range ap.EEE {
		out, err := sysPowerShell(fmt.Sprintf(`Set-NetAdapterAdvancedProperty -Name '%s' -RegistryKeyword '%s' -RegistryValue 0 -ErrorAction Stop`,
			psQuote(ap.Name), psQuote(p.Keyword)))
		if err != nil {
			return fmt.Errorf("couldn't turn off %s: %v %s", p.Name, err, strings.TrimSpace(out))
		}
	}
	if ap.Wireless && ap.WifiPowerSave > 0 {
		if out, err := sysRun("powercfg", "/setacvalueindex", "SCHEME_CURRENT", wifiPowerSub, wifiPowerSetting, "0"); err != nil {
			return fmt.Errorf("powercfg: %v %s", err, strings.TrimSpace(out))
		}
		if out, err := sysRun("powercfg", "/setactive", "SCHEME_CURRENT"); err != nil {
			return fmt.Errorf("powercfg: %v %s", err, strings.TrimSpace(out))
		}
	}
	return nil
}

// sysAddPortRule allows inbound TCP on port from the home network (private
// profile, local subnet) and from Tailscale addresses on any profile.
func sysAddPortRule(name string, port int) error {
	rules := [][]string{
		{"profile=private", "remoteip=LocalSubnet"},
		{"profile=any", "remoteip=100.64.0.0/10,fd7a:115c:a1e0::/48"},
	}
	for _, r := range rules {
		args := append([]string{"advfirewall", "firewall", "add", "rule", "name=" + name, "dir=in", "action=allow",
			"protocol=TCP", "localport=" + strconv.Itoa(port), "enable=yes"}, r...)
		if out, err := sysRun("netsh", args...); err != nil {
			return fmt.Errorf("netsh: %v %s", err, strings.TrimSpace(out))
		}
	}
	return nil
}

// sysRelaunchElevated reopens Exfil PC with administrator rights (Windows shows
// its UAC prompt) and closes this copy. Saying No leaves this copy running.
func sysRelaunchElevated() error {
	verb, _ := windows.UTF16PtrFromString("runas")
	exe, _ := windows.UTF16PtrFromString(sysExePath())
	args, _ := windows.UTF16PtrFromString(strings.Join(os.Args[1:], " "))
	dir, _ := windows.UTF16PtrFromString(filepath.Dir(sysExePath()))
	if err := windows.ShellExecute(0, verb, exe, args, dir, windows.SW_SHOWNORMAL); err != nil {
		if errors.Is(err, windows.ERROR_CANCELLED) {
			return errors.New("Windows didn't get permission. Press the button again and choose Yes.")
		}
		return err
	}
	logLine("restarting as administrator")
	go func() {
		time.Sleep(300 * time.Millisecond) // let the button's answer reach the window
		os.Exit(0)
	}()
	return nil
}

// ---------------------------------------------------------------- games

// sysSteamPath is where Steam is installed, or "".
func sysSteamPath() string {
	if k, err := registry.OpenKey(registry.CURRENT_USER, `Software\Valve\Steam`, registry.QUERY_VALUE); err == nil {
		p, _, _ := k.GetStringValue("SteamPath")
		k.Close()
		if p != "" && sysFileExists(p) {
			return filepath.Clean(p)
		}
	}
	if k, err := registry.OpenKey(registry.LOCAL_MACHINE, `SOFTWARE\WOW6432Node\Valve\Steam`, registry.QUERY_VALUE); err == nil {
		p, _, _ := k.GetStringValue("InstallPath")
		k.Close()
		if p != "" && sysFileExists(p) {
			return filepath.Clean(p)
		}
	}
	if p := filepath.Join(os.Getenv("ProgramFiles(x86)"), "Steam"); sysFileExists(p) {
		return p
	}
	return ""
}

// sysEpicManifestDir holds one .item file per game the Epic launcher installed.
func sysEpicManifestDir() string {
	return filepath.Join(os.Getenv("ProgramData"), "Epic", "EpicGamesLauncher", "Data", "Manifests")
}

// sysInstalledApps reads Windows' installed programs list (both registry
// views, machine and user).
func sysInstalledApps() []InstalledApp {
	var out []InstalledApp
	read := func(root registry.Key, path string) {
		k, err := registry.OpenKey(root, path, registry.ENUMERATE_SUB_KEYS|registry.QUERY_VALUE)
		if err != nil {
			return
		}
		defer k.Close()
		names, _ := k.ReadSubKeyNames(-1)
		for _, n := range names {
			sk, err := registry.OpenKey(k, n, registry.QUERY_VALUE)
			if err != nil {
				continue
			}
			disp, _, _ := sk.GetStringValue("DisplayName")
			loc, _, _ := sk.GetStringValue("InstallLocation")
			icon, _, _ := sk.GetStringValue("DisplayIcon")
			sk.Close()
			if disp == "" {
				disp = n
			}
			out = append(out, InstalledApp{Name: disp, Location: strings.Trim(loc, `"`), Icon: icon})
		}
	}
	const un = `SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall`
	read(registry.LOCAL_MACHINE, un)
	read(registry.LOCAL_MACHINE, `SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall`)
	read(registry.CURRENT_USER, un)
	return out
}

// sysAudioDevices lists the sound devices Windows has switched on: outputs
// (speakers, headsets, a monitor's or TV's speakers), then inputs. Apollo
// captures the PC's sound from an output; with none, the phone gets a picture
// but no sound.
func sysAudioDevices() ([]AudioDevice, error) {
	outs, err := audioEndpoints("Render", "{0.0.0.00000000}.", false)
	if err != nil {
		return nil, err
	}
	// No inputs at all is normal, so trouble reading them isn't an error
	ins, _ := audioEndpoints("Capture", "{0.0.1.00000000}.", true)
	return append(outs, ins...), nil
}

func audioEndpoints(kind, prefix string, input bool) ([]AudioDevice, error) {
	base := `SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\` + kind
	k, err := registry.OpenKey(registry.LOCAL_MACHINE, base, registry.ENUMERATE_SUB_KEYS)
	if err != nil {
		return nil, err
	}
	defer k.Close()
	ids, err := k.ReadSubKeyNames(-1)
	if err != nil {
		return nil, err
	}
	var outs []AudioDevice
	for _, id := range ids {
		dk, err := registry.OpenKey(registry.LOCAL_MACHINE, base+`\`+id, registry.QUERY_VALUE)
		if err != nil {
			continue
		}
		state, _, err := dk.GetIntegerValue("DeviceState")
		dk.Close()
		if err != nil || state != 1 { // DEVICE_STATE_ACTIVE
			continue
		}
		name := "Sound device"
		if pk, err := registry.OpenKey(registry.LOCAL_MACHINE, base+`\`+id+`\Properties`, registry.QUERY_VALUE); err == nil {
			// PKEY_Device_DeviceDesc ("Speakers", "Headphones", …) and the device's own name
			desc, _, _ := pk.GetStringValue("{a45c254e-df1c-4efd-8020-67d146a850e0},2")
			dev, _, _ := pk.GetStringValue("{b3f8fa53-0004-438e-9003-51a46e139bfc},6")
			pk.Close()
			switch {
			case desc != "" && dev != "":
				name = desc + " (" + dev + ")"
			case desc != "":
				name = desc
			case dev != "":
				name = dev
			}
		}
		// The registry key is the endpoint id without its playback or recording prefix
		outs = append(outs, AudioDevice{ID: prefix + id, Name: name, Input: input})
	}
	return outs, nil
}
