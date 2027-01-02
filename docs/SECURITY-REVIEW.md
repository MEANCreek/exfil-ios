# Security review before the public beta (Dec 4, 2026)

This review covers Exfil for iOS (this repo), Exfil PC (`ExfilPC/`), the public `MEANCreek/exfil-pc` repo and its releases, the winget PR, and the shipped binaries (Exfil PC 0.2.7 and the iOS archive).

## Verdict

Nothing found lets a stranger reach your PC or your data, and no personal info is in anything public except the one item below. Three weaknesses in Exfil PC are fixed in the working tree, not yet released.

## Personal info

| Where | What's visible | Action |
|---|---|---|
| **App Store / TestFlight** | Your Apple developer account is an *individual* account, so the developer/seller name Apple shows testers is your full legal name. | Your call. Only an Organization account (needs a D-U-N-S number / LLC) hides it. Also check App Store Connect → TestFlight → Test Information: the **Feedback Email** and contact details there are shown to testers. Use a dedicated address. |
| Public GitHub `MEANCreek/exfil-pc` | Only README, icon, download page. Commits use the `noreply` address. Profile is empty. | None |
| winget PR | Publisher "Exfil", author "MEANCreek" | None |
| Exfil PC binaries (0.2.7) | No usernames, paths, IPs or emails (`-trimpath`); module path is `github.com/exfil/exfilpc` | None |
| iOS app binary | No usernames, paths, IPs or emails | None |
| This repo (not public) | Commits are authored `Parker Atwell <parkeratwell@Mac.lan>`; a comment in `DiscoveryWorker.m` names your PC. | Matters only if you publish the source (Moonlight is GPLv3, so you'll be asked to). Rewrite authors and scrub before pushing. |

## Exfil PC: what's solid

- The control panel listens on `127.0.0.1` at a random port. Every API call needs a random per-run token, and the Host header is checked, which blocks DNS rebinding. The UI builds the DOM with text only, so nothing it shows can inject script.
- The Apollo password is random and encrypted with DPAPI for the Windows user.
- Apollo is reached only on `localhost`. The config changes are encoder and bitrate settings only; no security setting is loosened.
- Pairing still needs the 4-digit PIN typed on the PC.
- The port 47920 speed test and info service sends only random bytes, the version and the PC's LAN and Tailscale IPs. It is firewalled to the local subnet (Private networks) and Tailscale ranges, and capped at 64 MB and 4 concurrent requests.
- The same port also answers `/exfil/screens` (the PC's screens and small pictures of them), but only over TLS with a client certificate that Apollo has saved for a paired phone with the view permission. It's checked on every request, so unpairing takes effect at once. The phone checks that the PC shows the Apollo certificate it pinned when pairing. Plain HTTP, web pages and unpaired devices get 403.
- Updates are user-initiated, HTTPS from GitHub, and checked against SHA256SUMS.

## Exfil PC: fixed in this pass (unreleased)

1. **Silent admin through the auto-start task.** "Start with Windows" registers a task that runs Exfil PC with admin rights at sign-in, pointing at wherever the exe is. The in-app guide told people to unzip and run from Downloads. Any program running as that user could replace that exe and get admin at the next sign-in without a UAC prompt.
   - Fix: the task is only created when the exe is under Program Files, and is removed otherwise.
   - The iOS guide now sends people to the installer (meancreek.github.io/exfil-pc) instead of the zip.
2. **Over-broad device permissions.** "Give new devices full control" granted Apollo's `_all`, which includes file upload, file download and server commands.
   - Fix: it now grants input, clipboard and launch (`0x07031F00`), the things Exfil uses.
   - Devices already granted keep what they have.
3. The install-self action now says to open the installed copy so auto-start works.

## Remaining risks (not fixed, by priority)

1. **Your GitHub account is the keys to every tester's PC.** Exfil PC updates come from `MEANCreek/exfil-pc` releases and run with admin rights. SHA256SUMS sits in the same release, so it doesn't help if the account is taken over.
   - Make sure the account has 2FA with a passkey or security key, and no SMS fallback.
   - Better: sign SHA256SUMS with an offline ed25519 key whose public half is built into Exfil PC (needs a one-time key you create and keep off GitHub).
2. **Apollo and Tailscale installers are taken from "latest" without a pinned hash.** They come over HTTPS from their official sources, so this is a supply-chain dependency, not a hole. Pinning a version and its SHA256 (or checking Tailscale's Authenticode signature) would close it.
3. Downloads go to a predictable `%TEMP%\ExfilPC` path before an elevated run. Only same-user malware could race it, which is the same boundary as item 1 of the fixes. Low.
4. The speed-test firewall rule allows `100.64.0.0/10` on any network profile. That range is also carrier-grade NAT, so on some public networks strangers could read the PC's LAN and Tailscale IPs. Low.
5. In browser fallback mode (no WebView2), the token-bearing URL lands in browser history. Low.
6. Moonlight/GameStream pairing can be brute-forced by an active attacker on the same network *during* pairing (protocol limitation, upstream). Pair on a network you trust.
7. Not code-signed, so SmartScreen warns. That's expected for a beta, but testers must trust the download page. Only ever link `meancreek.github.io/exfil-pc` in the Reddit post.

## iOS app

- No analytics, tracking or third-party SDKs. The privacy manifest declares no collected data. Network traffic goes only to the user's own PC and Moonlight's test servers (connection test).
- After pairing, PC HTTPS calls (including clipboard) are pinned to the PC's certificate.
- The `/exfil/info` address import is plain HTTP, but a spoofed answer can only point the app at an address whose certificate won't match. Worst case is a failed connection.
- Clipboard is sent and read only when the user taps it. No URL schemes, no file sharing.
- `NSAllowsArbitraryLoads` is required by Moonlight's HTTP server-info calls to arbitrary LAN and Tailscale IPs.

## For your own PC

- PC Workspace (`PCWorkspace/`, not distributed) binds to the Tailscale IP with a 32-byte bearer token checked in constant time. Keep the token out of screenshots.
- Before posting, use a fresh PC name and Tailscale machine name that don't contain your name, if testers will ever see screenshots.
