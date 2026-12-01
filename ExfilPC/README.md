# Exfil PC

One program for the gaming PC. It takes a fresh Windows PC to "ready to stream to Exfil" and then works as its status screen.

| It does | How |
|---|---|
| Installs **Apollo**, the streaming host | Downloads the latest `Apollo-x.y.z.exe` from Apollo's GitHub releases and runs it silently (`/S`). Apollo's installer also adds its SudoVDA virtual display driver, firewall rules and the `ApolloService` service. If Sunshine is installed, Exfil PC turns it off, because the two use the same ports. |
| Creates Apollo's login and remembers it | Makes the user `exfil` with a random password, saved encrypted with Windows DPAPI in `%ProgramData%\Exfil PC\settings.json`. Or type an existing login, or reset a forgotten one (`sunshine.exe --creds`). |
| Applies Exfil settings | Writes `max_bitrate` (by stream profile) and, on NVIDIA, `nvenc_preset = 1` into `C:\Program Files\Apollo\config\sunshine.conf`, keeps every other line, backs up the old file, and turns HEVC back on if it was off. Profiles: **Balanced** (50 Mbps cap), **Mobile data** (20 Mbps), **No cap**. |
| Pairs the phone | You type the 4-digit PIN Exfil shows into the app (Apollo's `/api/pin`). Lists paired devices, shows which one is streaming, removes them. |
| Sets up **Tailscale** | Installs the latest MSI from pkgs.tailscale.com (`TS_UNATTENDEDMODE=always`), runs `tailscale up --unattended`, opens the sign-in page, and shows the PC's `100.x` address with a Copy button. |
| Checks the PC | Graphics card and driver age, the Apollo service, virtual display driver, Windows Firewall rules for `sunshine.exe`, and whether the PC goes to sleep when plugged in (a sleeping PC can't be reached). Each problem has a button that fixes it. |
| Repairs the 4:3 / stretched picture | Apollo's FAQ fix: stops Apollo, backs up `HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers\Configuration`, `Connectivity` and `ScaleFactors` to `.reg` files in `%ProgramData%\Exfil PC\backups`, clears their subkeys, starts Apollo again. It also finds and removes per-device "Display Mode Override" sizes that aren't 16:9. |
| Shows the status | "READY TO STREAM" / "SETUP NEEDED" / "STREAMING", the home and Tailscale addresses, and while a phone plays: device, app, upload Mbps, GPU encoder load, time. |

**Set up this PC** runs every needed step in order. The only things left to the person are Windows' own prompts (UAC, the driver prompt), signing in to Tailscale in the browser, and typing the PIN.

## Install it on a PC

1. Copy `ExfilPC.exe` to the PC (`ExfilPC-arm64.exe` for Windows on ARM).
2. Right-click it → **Run as administrator**. It needs admin rights to install programs, change the firewall and service, and fix the registry.
3. Windows SmartScreen will say it's from an unknown publisher because the exe isn't code-signed: **More info → Run anyway**.
4. Press **Set up this PC**, then pair the phone.
5. Optional: **Install Exfil PC on this PC** (top right) copies it to `C:\Program Files\Exfil PC` and adds it to the Start menu.

It needs Windows 10 or 11 with the WebView2 runtime, which Windows 11 and up-to-date Windows 10 already have. Without WebView2 it opens in the default browser instead.

## Updates

Exfil PC checks `https://github.com/MEANCreek/exfil-pc` (the `updateRepo` in `update.go`) for a newer release when it starts and every 6 hours. When there is one, an **Update to vX** button appears at the top. It downloads the exe for that PC, checks it against the release's `SHA256SUMS.txt`, swaps it in for the running exe (the old one is renamed `ExfilPC.exe.old` and deleted at the next start) and restarts. **Tools → Check for updates** checks right away.

To publish a new version (needs the GitHub CLI signed in to MEANCreek):

```bash
./release.sh 0.2.1 "What changed, in a sentence"
```

It runs the tests, builds both exes, and creates the GitHub release with `ExfilPC.exe`, `ExfilPC-arm64.exe`, `ExfilPC.zip` and `SHA256SUMS.txt`. The version must be higher than the last one. New people always download from https://github.com/MEANCreek/exfil-pc/releases/latest/download/ExfilPC.zip

## Build it (on a Mac or anywhere with Go)

Go cross-compiles a Windows exe without any Windows tools:

```bash
cd ExfilPC
```

```bash
GOOS=windows GOARCH=amd64 go build -trimpath -ldflags "-H windowsgui -s -w" -o dist/ExfilPC.exe .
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

`EXFIL_MOCK=ready go run . -browser` starts with everything set up and a phone streaming. PIN `0000` is refused, any other PIN pairs a pretend phone with a 4:3 override to try the repair on.

## How it's built

- **Go**, one self-contained exe (~8 MB), no installer or runtime to ship.
- The window is **WebView2** (`github.com/jchv/go-webview2`, pure Go). The UI is `web/` (HTML/CSS/JS) embedded in the exe, served on `127.0.0.1` at a random port, and every API call must carry a random per-run token.
- `sys_windows.go` talks to Windows (services, registry, firewall via PowerShell/netsh, powercfg, DPAPI). `apollo.go` and `tailscale.go` hold everything about those two programs, with the source each fact came from.
- The Apollo details (paths, service name, API routes, config keys) were read from Apollo's source on GitHub (v0.4.6, Nov 2026).

## Limits and known gaps

- **Not tested on a real Windows PC yet.** See *Test status* below.
- No exe icon or admin manifest yet: it doesn't ask for admin by itself, so it must be started with **Run as administrator**, and it shows a "needs administrator rights" check otherwise.
- Not code-signed, so SmartScreen warns on first run.
- Apollo keeps a single web login session. While Exfil PC is open, signing in to Apollo's own page in a browser and Exfil PC will keep signing each other out. Close one of them.
- Apollo has no stream-stats API, so upload Mbps is the whole PC's network upload and encoder load is the GPU's video-encode engine (Windows performance counters, English names only).
- The phone side of "16:9" is in the Exfil app (it asks for 16:9 in landscape). This app removes what can override it on the PC.

## Test status

| What | Tested? |
|---|---|
| Builds for Windows x64 and ARM64 (cross-compiled on macOS), `go vet` for Windows | Yes |
| Unit tests: `sunshine.conf` merge, settings diff, 16:9 detection, Tailscale JSON, GPU vendor, Apollo asset name | Yes, on macOS |
| Whole UI and setup flow against the pretend PC (fresh install → Set up this PC → pair → unfix override → 4:3 repair) | Yes, in a browser on macOS |
| Anything on real Windows: WebView2 window, Apollo/Tailscale installs, firewall, registry, services, Apollo's API | **No** |
