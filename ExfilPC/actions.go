package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"
)

var errBusy = errors.New("Exfil PC is already working on something. Wait for it to finish.")

// startJob runs fn in the background, one job at a time. The UI shows its log.
func (a *App) startJob(id, title string, fn func(logf func(string, ...any)) error) error {
	if !termsAgreed() {
		return errTerms
	}
	a.mu.Lock()
	if a.job != nil && a.job.Running {
		a.mu.Unlock()
		return errBusy
	}
	job := &Job{ID: id, Title: title, Running: true, Started: time.Now()}
	a.job = job
	a.mu.Unlock()

	logf := func(format string, args ...any) {
		line := fmt.Sprintf(format, args...)
		logLine(title + ": " + line)
		a.mu.Lock()
		job.Log = append(job.Log, line)
		a.mu.Unlock()
		a.poke(false)
	}
	go func() {
		err := func() (err error) {
			defer func() {
				if r := recover(); r != nil {
					err = fmt.Errorf("unexpected error: %v", r)
				}
			}()
			return fn(logf)
		}()
		a.mu.Lock()
		job.Running = false
		if err != nil {
			job.Error = err.Error()
			logLine(title + ": FAILED: " + err.Error())
		} else {
			job.Log = append(job.Log, "Done.")
		}
		a.mu.Unlock()
		a.poke(true)
	}()
	return nil
}

func (a *App) dismissJob() {
	a.mu.Lock()
	if a.job != nil && !a.job.Running {
		a.job = nil
	}
	a.mu.Unlock()
}

// runAction starts the job for a button in the UI.
func (a *App) runAction(id string) error {
	arg := ""
	if i := strings.IndexByte(id, ':'); i > 0 {
		id, arg = id[:i], id[i+1:]
	}
	switch id {
	// Things that just open something happen right away.
	case "self.elevate":
		// Windows' "allow this app to make changes?" prompt; the new copy takes over
		return sysRelaunchElevated()
	case "open.apollo":
		sysOpenURL(apolloWebURL)
		return nil
	case "open.sound":
		sysOpenURL("ms-settings:sound")
		return nil
	case "gpu.driver":
		a.slowMu.Lock()
		gpus := a.gpus
		a.slowMu.Unlock()
		if g := mainGPU(gpus); g != nil && driverURLs[g.Vendor] != "" {
			sysOpenURL(driverURLs[g.Vendor])
		}
		return nil
	case "open.backups":
		dir := filepath.Join(sysDataDir(), "backups")
		_ = os.MkdirAll(dir, 0o755)
		sysOpenURL(dir)
		return nil
	}

	jobs := map[string]struct {
		title string
		fn    func(logf func(string, ...any)) error
	}{
		"setup":            {"Setting up this PC", a.doSetupAll},
		"apollo.install":   {"Installing Apollo", a.doInstallApollo},
		"apollo.start":     {"Starting Apollo", func(l func(string, ...any)) error { return startApollo(l) }},
		"apollo.restart":   {"Restarting Apollo", func(l func(string, ...any)) error { return restartApollo(l) }},
		"sunshine.stop":    {"Turning off Sunshine", doStopSunshine},
		"vdisplay.install": {"Installing the virtual display driver", doInstallVDisplay},
		"login.create":     {"Creating Apollo login", a.doCreateLogin},
		"login.reset":      {"Resetting Apollo login", a.doResetLogin},
		"tuning.apply":     {"Applying Exfil settings", a.doApplyTuning},
		"firewall.add":     {"Allowing Apollo through the firewall", doFirewall},
		"sleep.fix":        {"Keeping this PC awake", doSleep},
		"ts.install":       {"Installing Tailscale", func(l func(string, ...any)) error { return doTailscale(l, true) }},
		"ts.login":         {"Signing in to Tailscale", func(l func(string, ...any)) error { return doTailscale(l, false) }},
		"display.repair":   {"Repairing the screen shape", a.doDisplayRepair},
		"display.clear":    {"Removing the fixed screen size", func(l func(string, ...any)) error { return a.doClearOverride(l, arg) }},
		"device.unpair":    {"Removing a paired device", func(l func(string, ...any)) error { return a.doUnpair(l, arg) }},
		"device.full":      {"Giving a device full control", func(l func(string, ...any)) error { return a.doFullControl(l, arg) }},
		"self.install":     {"Installing Exfil PC", doInstallSelf},
		"self.update":      {"Updating Exfil PC", a.doUpdate},
		"hags.on":          {"Turning on GPU scheduling", a.doHAGS},
		"gamemode.on":      {"Turning on Game Mode", doGameMode},
		"power.high":       {"Changing the power plan", doPowerPlan},
		"speedtest.allow":  {"Allowing the speed test", doSpeedTestRule},
		"adapter.fix":      {"Turning off network power saving", doAdapterPower},
		"self.check":       {"Checking for updates", a.doCheckUpdate},
	}
	j, ok := jobs[id]
	if !ok {
		return fmt.Errorf("unknown action %q", id)
	}
	return a.startJob(id, j.title, j.fn)
}

// ---------------------------------------------------------------- individual steps

func startApollo(logf func(string, ...any)) error {
	if err := repairApolloState(logf); err != nil {
		logf("%v", err)
	}
	logf("Starting the Apollo service")
	if err := sysStartService(apolloServiceName); err != nil {
		return err
	}
	return waitForApolloWeb(logf)
}

func restartApollo(logf func(string, ...any)) error {
	logf("Stopping Apollo")
	if err := sysStopService(apolloServiceName); err != nil {
		logf("Stop: %v", err)
	}
	sysKillProcess("sunshine.exe")
	time.Sleep(time.Second)
	return startApollo(logf)
}

func waitForApolloWeb(logf func(string, ...any)) error {
	probe := newApolloAPI()
	for i := 0; i < 30; i++ {
		if probe.webReachable() {
			logf("Apollo is running")
			return nil
		}
		time.Sleep(500 * time.Millisecond)
	}
	logf("Apollo started but its web page isn't answering yet; give it a moment")
	return nil
}

func doStopSunshine(logf func(string, ...any)) error {
	if !sysService(sunshineServiceName).Exists {
		return nil
	}
	logf("Stopping Sunshine and turning off its automatic start")
	_ = sysStopService(sunshineServiceName)
	if out, err := sysRun("sc", "config", sunshineServiceName, "start=", "disabled"); err != nil {
		return fmt.Errorf("couldn't disable Sunshine: %v %s", err, strings.TrimSpace(out))
	}
	return nil
}

func (a *App) doInstallApollo(logf func(string, ...any)) error {
	if err := doStopSunshine(logf); err != nil {
		return err
	}
	if err := apolloInstall(logf); err != nil {
		return err
	}
	return startApollo(logf)
}

func doInstallVDisplay(logf func(string, ...any)) error {
	script := filepath.Join(apolloDir(), "drivers", "sudovda", "install.bat")
	if !sysFileExists(script) {
		return errors.New("Apollo's driver installer isn't there. Reinstall Apollo.")
	}
	logf("Installing SudoVDA. Windows may ask you to allow a driver from SudoMaker.")
	out, err := sysRun("cmd.exe", "/c", script)
	if strings.TrimSpace(out) != "" {
		logf("%s", lastLines(out, 4))
	}
	if err != nil {
		return err
	}
	return restartApollo(logf)
}

func (a *App) doCreateLogin(logf func(string, ...any)) error {
	if apolloHasLogin() {
		return errors.New("Apollo already has a login. Use Enter login or Reset login.")
	}
	user, pass := "exfil", randomPassword()
	logf("Creating the login \"%s\" with a random password", user)
	if err := a.api.createLogin(user, pass); err != nil {
		return err
	}
	if err := storeApolloCreds(user, pass); err != nil {
		return fmt.Errorf("Apollo login made, but saving it failed: %w", err)
	}
	logf("Saved. You don't need to make an Apollo account: Exfil PC made one and signs in for you.")
	logf("If Apollo opened its own page in your browser asking you to sign in, just close it. (To use that page anyway: username exfil, password under Apollo login → Show password.)")
	return nil
}

func (a *App) doResetLogin(logf func(string, ...any)) error {
	user, pass := "exfil", randomPassword()
	logf("Writing a new login with Apollo's --creds command")
	out, err := sysRun(apolloExe(), "--creds", user, pass)
	if err != nil {
		return fmt.Errorf("Apollo refused: %v %s", err, lastLines(out, 3))
	}
	if err := storeApolloCreds(user, pass); err != nil {
		return err
	}
	a.api.setCreds(user, pass)
	return restartApollo(logf)
}

// saveLogin checks and stores a login the person typed.
func (a *App) saveLogin(user, pass string) error {
	probe := newApolloAPI()
	probe.setCreds(user, pass)
	if err := probe.login(); err != nil {
		return err
	}
	if err := storeApolloCreds(user, pass); err != nil {
		return err
	}
	a.api.setCreds(user, pass)
	a.poke(false)
	return nil
}

func (a *App) doApplyTuning(logf func(string, ...any)) error {
	a.slowMu.Lock()
	gpus := a.gpus
	a.slowMu.Unlock()
	prof := profileByID(getSettings().Profile)
	set := desiredConf(prof, gpus)
	if readApolloConf()["hevc_mode"] == "1" {
		set["hevc_mode"] = "" // back to Apollo's default: offer HEVC when the card can
	}
	logf("Profile: %s", prof.Title)
	backup, err := writeApolloConf(set)
	if err != nil {
		return err
	}
	if backup != "" {
		logf("Old settings saved to %s", backup)
	}
	return restartApollo(logf)
}

func doFirewall(logf func(string, ...any)) error {
	rules, err := sysFirewallRules("Apollo", apolloExe())
	if err != nil {
		logf("Couldn't read the current rules (%v); adding Apollo's rules anyway", err)
	}
	if blocks := countRules(rules, apolloExe()).Blocks; len(blocks) > 0 {
		logf("Removing rules that block sunshine.exe: %s", ruleNames(blocks))
	}
	if ids := firewallFixIDs(rules, "Apollo", apolloExe()); len(ids) > 0 {
		if err := sysRemoveFirewallRules(ids); err != nil {
			return err
		}
	}
	logf("Adding inbound rules \"Apollo\" for sunshine.exe (TCP and UDP)")
	return sysAddFirewallRules("Apollo", apolloExe())
}

func doSleep(logf func(string, ...any)) error {
	logf("Setting sleep to Never when plugged in (the screen can still turn off)")
	return sysSetSleepTimeoutAC(0)
}

func doTailscale(logf func(string, ...any), install bool) error {
	if install || !tailscaleInstalled() {
		if err := tailscaleInstall(logf); err != nil {
			return err
		}
	}
	return tailscaleLogin(logf)
}

func (a *App) doDisplayRepair(logf func(string, ...any)) error {
	// Apollo's FAQ fix for "Resolution can't match client side request anymore".
	logf("Stopping Apollo (and any stream)")
	_ = sysStopService(apolloServiceName)
	sysKillProcess("sunshine.exe")
	time.Sleep(time.Second)

	dir := filepath.Join(sysDataDir(), "backups", "display-"+time.Now().Format("20060102-150405"))
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	for _, k := range displayCacheKeys {
		name := k[strings.LastIndexByte(k, '\\')+1:]
		file := filepath.Join(dir, name+".reg")
		if n, _ := sysRegistrySubkeyCount(k); n == 0 {
			logf("%s: nothing remembered", name)
			continue
		}
		if err := sysRegistryExport(k, file); err != nil {
			return fmt.Errorf("backup of %s failed, nothing was deleted: %w", name, err)
		}
		logf("Backed up %s", name)
	}
	for _, k := range displayCacheKeys {
		name := k[strings.LastIndexByte(k, '\\')+1:]
		if err := sysRegistryClearSubkeys(k); err != nil {
			logf("%s: %v", name, err)
		} else {
			logf("Cleared %s", name)
		}
	}
	logf("Backup folder: %s (double-click a .reg file to restore it)", dir)
	if err := startApollo(logf); err != nil {
		return err
	}
	logf("Now, on the phone: hold it unfolded in landscape. If Desktop still shows as running in Exfil, press and hold it, choose Quit App, then tap Desktop. In the game, choose 16:9.")
	return nil
}

func (a *App) doClearOverride(logf func(string, ...any), uuid string) error {
	clients, err := a.api.clients()
	if err != nil {
		return err
	}
	for _, c := range clients {
		if c.UUID == uuid {
			logf("Removing %s's fixed size (%s)", c.Name, c.DisplayMode)
			return a.api.clearDisplayMode(c)
		}
	}
	return errors.New("that device isn't paired any more")
}

func (a *App) doUnpair(logf func(string, ...any), uuid string) error {
	logf("Removing the device from Apollo")
	return a.api.unpair(uuid)
}

func doInstallSelf(logf func(string, ...any)) error {
	dst, err := sysInstallSelf()
	if err != nil {
		return err
	}
	logf("Installed to %s and added to the Start menu as Exfil PC", dst)
	logf("Quit this copy and open Exfil PC from the Start menu: only the installed copy starts with Windows.")
	return nil
}

// doSetupAll does every needed step in order, skipping what's already done.
func (a *App) doSetupAll(logf func(string, ...any)) error {
	step := func(name string, fn func(func(string, ...any)) error) error {
		logf("— %s", name)
		return fn(logf)
	}
	if sysService(sunshineServiceName).Running && apolloInstalled() {
		if err := step("Turning off Sunshine", doStopSunshine); err != nil {
			return err
		}
	}
	if !apolloInstalled() {
		if err := step("Installing Apollo", a.doInstallApollo); err != nil {
			return err
		}
	}
	if !sysService(apolloServiceName).Running {
		if err := step("Starting Apollo", startApollo); err != nil {
			return err
		}
	}
	a.refreshSlow()
	a.slowMu.Lock()
	fw := a.firewall
	sleepMin, sleepErr := a.sleepMin, a.sleepErr
	a.slowMu.Unlock()
	if !countRules(fw, apolloExe()).ok() {
		if err := step("Allowing Apollo through the firewall", doFirewall); err != nil {
			return err
		}
	}
	lat := readLatencyFacts()
	if lat.powerErr == nil && !fastPowerPlan(lat.powerGUID, lat.powerName) {
		if err := step("Setting the power plan to High performance", func(l func(string, ...any)) error { return doPowerPlan(l) }); err != nil {
			logf("Skipped: %v", err)
		}
		// The new plan has its own sleep setting
		sleepMin, sleepErr = sysSleepTimeoutAC()
	}
	if lat.gameErr == nil && !lat.gameMode {
		if err := step("Turning on Game Mode", doGameMode); err != nil {
			logf("Skipped: %v", err)
		}
	}
	if lat.hagsErr == nil && !lat.hags {
		if err := step("Turning on GPU scheduling", a.doHAGS); err != nil {
			logf("Skipped: %v", err)
		}
	}
	if countEnabledInbound(lat.speedRules) < 2 {
		if err := step("Allowing the phone's speed test through the firewall", doSpeedTestRule); err != nil {
			logf("Skipped: %v", err)
		}
	}
	if sleepErr == nil && sleepMin != 0 {
		if err := step("Keeping this PC awake", doSleep); err != nil {
			logf("Skipped: %v", err)
		}
	}
	if !apolloHasLogin() {
		if err := step("Creating Apollo login", a.doCreateLogin); err != nil {
			return err
		}
	}
	a.slowMu.Lock()
	gpus := a.gpus
	a.slowMu.Unlock()
	if len(tuningDiff(readApolloConf(), desiredConf(profileByID(getSettings().Profile), gpus))) > 0 {
		if err := step("Applying Exfil settings", a.doApplyTuning); err != nil {
			return err
		}
	}
	if !tailscaleInstalled() {
		if err := step("Installing Tailscale", func(l func(string, ...any)) error { return doTailscale(l, true) }); err != nil {
			logf("Tailscale: %v (you can try again from its row)", err)
		}
	} else if st, err := tailscaleStatus(); err == nil && st.BackendState != "Running" {
		if err := step("Signing in to Tailscale", func(l func(string, ...any)) error { return doTailscale(l, false) }); err != nil {
			logf("Tailscale: %v", err)
		}
	}
	logf("If a browser tab from Apollo asks you to sign in, close it. Everything is done from here.")
	a.mu.Lock()
	restart := a.hagsRestart
	a.mu.Unlock()
	if restart {
		logf("Restart the PC when it suits you: GPU scheduling turns on at the next start.")
	}
	logf("Last step: pair your phone. In Exfil, tap this PC and type the PIN it shows into Pair a phone.")
	return nil
}

func lastLines(s string, n int) string {
	lines := strings.Split(strings.TrimSpace(strings.ReplaceAll(s, "\r\n", "\n")), "\n")
	if len(lines) > n {
		lines = lines[len(lines)-n:]
	}
	return strings.Join(lines, " / ")
}
