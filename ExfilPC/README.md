# Exfil PC

One program for the gaming PC. It takes a fresh Windows PC to "ready to stream to Exfil" and then works as its status screen.

| It does | How |
|---|---|
| Installs **Apollo**, the streaming host | Downloads the latest `Apollo-x.y.z.exe` from Apollo's GitHub releases and runs it silently (`/S`). Apollo's installer also adds its SudoVDA virtual display driver, firewall rules and the `ApolloService` service. If Sunshine is installed, Exfil PC turns it off, because the two use the same ports. |
| Creates Apollo's login and remembers it | Makes the user `exfil` with a random password, saved encrypted with Windows DPAPI in `%ProgramData%\Exfil PC\settings.json`. Or type an existing login, or reset a forgotten one (`sunshine.exe --creds`). |
| Applies Exfil settings | Writes these keys into `C:\Program Files\Apollo\config\sunshine.conf`, keeps every other line, backs up the old file, and turns HEVC back on if it was off (removes `hevc_mode = 1`): `max_bitrate` by stream profile (removed for No cap), `fec_percentage` (40 on Mobile data, otherwise removed so Apollo's default 20 applies), `ping_timeout = 20000` on every profile (Apollo's default is 10000; cellular hand-offs can go quiet for longer), `system_tray = disabled`, plus the encoder keys below. Profiles: **Balanced** (50 Mbps cap), **Mobile data** (15 Mbps, double repair data), **No cap**. There is no host-side minimum-FEC-packets key: Apollo takes `minRequiredFecPackets` from the phone's RTSP request. |
| Tunes for the lowest latency | Writes the fastest encoder settings for the card Apollo encodes on (checked against Apollo's `src/config.cpp` and docs). NVIDIA: `nvenc_preset = 1`, `nvenc_twopass = disabled`, `nvenc_spatial_aq = disabled`, `nvenc_vbv_increase = 0`, `nvenc_realtime_hags = enabled`, `nvenc_latency_over_power = enabled`. AMD: `amd_usage = ultralowlatency`, `amd_quality = speed`, `amd_preanalysis = disabled`, `amd_vbaq = disabled` (`amd_rc` stays at Apollo's default `vbr_latency`, which its docs recommend). Intel: `qsv_preset = veryfast`. Checks Windows' hardware-accelerated GPU scheduling, Game Mode and power plan, each with a fix button. |
| Speed test for the phone | Plain HTTP on TCP 47920, all interfaces, while Exfil PC runs: `GET /exfil/speedtest/ping` → 204; `GET /exfil/speedtest/download?bytes=N` → N random bytes (capped at 64 MB; 429 when 4 are running). Firewall rule "Exfil PC speed test" allows it from the local subnet (private networks) and Tailscale addresses. |
| PC screens for the phone | TLS on the same port 47920, with Apollo's own certificate, only for phones paired with Apollo that may view streams (403 for anyone else): `GET /exfil/screens` → the screens in Apollo's order; `GET /exfil/screens/picture?id=…` → a small JPEG of one, taken when asked and never saved. |
| Sends a mixer's sound along | With a mixer such as BEACN, picks its headphone output first (then its headphone mix, then its app channels) and points Apollo's `audio_sink` at it, so with *Phone + PC* picked on the phone everything plays in both places. A recording device or several channels, and *Phone* only, go through Steam Streaming Speakers instead: Exfil PC plays the sound into them and Apollo records that. It never switches by itself when that is silent: if another of the mixer's outputs has sound meanwhile, `GET /exfil/sound` (same port as the speed test) offers it, Exfil on the phone asks, and `POST /exfil/sound` switches on a yes. The answer is kept until Stream sound is changed. If something switches Windows' default output away from the one Apollo records during a stream (BEACN's Automatic Windows Default Device Reset does), Exfil PC switches it again, up to 4 times with growing waits, then says what to turn off; after the stream it puts the old default back if Apollo hasn't. |
| Helps find lag | `GET /exfil/link` (same port as the speed test) tells the phone that asks how its traffic gets here: `home`, `direct`, `peer-relay` or `relay` with the DERP region, and whether this PC is on Wi-Fi. Exfil's "Why is it lagging?" uses it. `tailscale status` runs at most every 10 seconds for this. |
| Pairs the phone | You type the 4-digit PIN Exfil shows into the app (Apollo's `/api/pin`). Lists paired devices, shows which one is streaming, removes them. |
| Sets up **Tailscale** | Installs the latest MSI from pkgs.tailscale.com (`TS_UNATTENDEDMODE=always`), runs `tailscale up --unattended`, opens the sign-in page, and shows the PC's `100.x` address with a Copy button. Warns (in its row and under the address) when a device that is sending traffic has no direct address (`CurAddr` empty in `tailscale status --json`), which means it goes through a DERP relay: it names the relay region and suggests UPnP/NAT-PMP or forwarding UDP 41641 on the router. |
| Checks the PC | Graphics card and driver age, the Apollo service, virtual display driver, Windows Firewall rules for `sunshine.exe` (needs an inbound Allow rule for TCP and for UDP, and no inbound Block rule under any name, such as the ones Windows adds when its "allow access?" prompt is cancelled; the fix deletes the blocks and re-adds Apollo's two rules), Energy-Efficient Ethernet or Wi-Fi power saving on the adapter with the default route, and whether the PC goes to sleep when plugged in (a sleeping PC can't be reached). Each problem has a button that fixes it. |
| Repairs the 4:3 / stretched picture | Apollo's FAQ fix: stops Apollo, backs up `HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Configuration`, `Connectivity` and `ScaleFactors` to `.reg` files in `%ProgramData%\Exfil PC\backups`, clears their subkeys, starts Apollo again. It also finds and removes per-device "Display Mode Override" sizes that aren't 16:9. |
| Shows the status | "READY TO STREAM" / "SETUP NEEDED" / "STREAMING", the home and Tailscale addresses, and while a phone plays: device, app, upload Mbps, GPU encoder load, time. |

**Lives in the system tray.** Closing the window keeps Exfil PC running in the tray (so the phone's address lookup and speed test on port 47920 keep working); right-click the icon for Open, Restart Apollo, Start with Windows and Quit. "Start with Windows" is a scheduled task named *Exfil PC* that runs `ExfilPC.exe --tray` at sign-in with admin rights (Windows skips admin apps in the Run key). Exfil PC sets `system_tray = disabled` in `sunshine.conf`, so Apollo's own icon goes away the next time Apollo restarts and only Exfil's shows. Starting Exfil PC again just brings up the running copy's window.

**Set up this PC** runs every needed step in order. The only things left to the person are Windows' own prompts (UAC, the driver prompt), signing in to Tailscale in the browser, and typing the PIN.

## Install it on a PC

1. Download **ExfilPC-Setup.exe** from https://github.com/MEANCreek/exfil-pc/releases/latest and open it. It asks for admin (UAC), installs it to `C:\Program Files\Exfil PC`, adds Start menu and desktop shortcuts and a Settings > Apps entry with an uninstaller, then opens Exfil PC.
2. Windows SmartScreen will say it's from an unknown publisher because it isn't code-signed: **More info > Run anyway**.
3. Press **Set up this PC**, then pair the phone.

The installer is `installer/exfilpc.nsi` (NSIS; `release.sh` builds it). Its icon comes from `go run ./tools/genicon installer/exfilpc.ico`. The plain exe still works on its own too (`ExfilPC.zip`), and **Install Exfil PC on this PC** copies it into Program Files.

It needs Windows 10 or 11 with the WebView2 runtime, which Windows 11 and up-to-date Windows 10 already have. Without WebView2 it opens in the default browser instead.

## Updates

Exfil PC checks `https://github.com/MEANCreek/exfil-pc` (the `updateRepo` in `update.go`) for a newer release when it starts and every 6 hours. When there is one, an **Update to vX** button appears at the top. It downloads the exe for that PC, checks it against the release's `SHA256SUMS.txt`, swaps it in for the running exe (the old one is renamed `ExfilPC.exe.old` and deleted at the next start) and restarts. **Tools → Check for updates** checks right away.

To publish a new version (needs the GitHub CLI signed in to MEANCreek):

```bash
./release.sh 0.2.1 "What changed, in a sentence"
```

It runs the tests, builds the exe and the installer, and creates the GitHub release with `ExfilPC-Setup.exe`, `ExfilPC.exe`, `ExfilPC.zip` and `SHA256SUMS.txt`. The version must be higher than the last one. New people always download from https://github.com/MEANCreek/exfil-pc/releases/latest/download/ExfilPC-Setup.exe

Only x64 (Intel/AMD) PCs are supported: Apollo has no ARM version, and the installer says so on an ARM PC.

## Build it (on a Mac or anywhere with Go)

Go cross-compiles a Windows exe without any Windows tools:

```bash
cd ExfilPC
```

```bash
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-H windowsgui" -o dist/ExfilPC.exe .
```

```bash
go test ./...
```

`.github/workflows/exfil-pc.yml` does the same on a Windows runner and uploads both exes, once the repo is pushed to GitHub.

### Preview on a Mac

On macOS the app runs against a **pretend PC** (`sys_mock.go`) so the UI and every button can be tried without Windows:

```bash
go run . -browser
```

`EXFIL_MOCK=ready go run . -browser` starts with everything set up and a phone streaming. Add `EXFIL_MOCK_FWBLOCK=1` for Windows' `sunshine.exe` Block rules, or `EXFIL_MOCK_RELAY=1` for a phone relayed through DERP. PIN `0000` is refused, any other PIN pairs a pretend phone with a 4:3 override to try the repair on.

## How it's built

- **Go**, one self-contained exe (~8 MB), no installer or runtime to ship.
- The window is **WebView2** (`github.com/jchv/go-webview2`, pure Go). The UI is `web/` (HTML/CSS/JS) embedded in the exe, served on `127.0.0.1` at a random port, and every API call must carry a random per-run token.
- `sys_windows.go` talks to Windows (services, registry, firewall via PowerShell/netsh, powercfg, DPAPI). `apollo.go` and `tailscale.go` hold everything about those two programs, with the source each fact came from.
- The Apollo details (paths, service name, API routes, config keys) were read from Apollo's source on GitHub (v0.4.6, Nov 2026).

## Limits and known gaps

- **Not tested on a real Windows PC yet.** See *Test status* below.
- The exe's icon and version info come from `rsrc_windows_amd64.syso`, made with `go run github.com/tc-hib/go-winres@v0.3.3 make --in winres/winres.json --out rsrc` (config in `winres/`). The exe runs as the user (`asInvoker`) and asks for admin only when it needs it: the This PC row has **Restart as administrator**. Opened from the installer's Finish page it already has admin. (v0.2.2 asked for admin at every launch; Windows Defender's cloud check flagged that build, so 0.2.3 stopped asking up front and stopped stripping debug info with `-s -w`.)
- Not code-signed, so SmartScreen warns on first run.
- Apollo keeps a single web login session. While Exfil PC is open, signing in to Apollo's own page in a browser and Exfil PC will keep signing each other out. Close one of them.
- Apollo has no stream-stats API, so upload Mbps is the whole PC's network upload and encoder load is the GPU's video-encode engine (Windows performance counters, English names only).
- The phone side of "16:9" is in the Exfil app (it asks for 16:9 in landscape). This app removes what can override it on the PC.

## Test status

| What | Tested? |
|---|---|
| Builds for Windows x64 (cross-compiled on macOS), `go vet` for Windows | Yes |
| Unit tests: `sunshine.conf` merge, settings diff, stream profiles (`ping_timeout`, Mobile caps), 16:9 detection, Tailscale JSON and relay detection, firewall allow/block rules, adapter power check, GPU vendor, Apollo asset name | Yes, on macOS |
| Whole UI and setup flow against the pretend PC (fresh install → Set up this PC → pair → unfix override → 4:3 repair) | Yes, in a browser on macOS |
| Anything on real Windows: WebView2 window, Apollo/Tailscale installs, firewall, registry, services, Apollo's API | **No** |
