# PC Workspace

This lets you see and control your Windows PC from your iPhone or iPad, and lets Claude (running on your Mac) control the same display with the same tools Yosei gives it: `take_control`, `see`, `elements`, `click`, `act`, `type`, `key`, `scroll`, `drag`, `move`, `open`, `clipboard_get`/`clipboard_set`, `canvas`, `status` and `release_control`.

It has three parts:

| Part | What it does | Runs on |
|---|---|---|
| **Apollo** | Streams the PC and creates a virtual display sized to your device | PC |
| **Moonlight** | Shows that display and sends your touches and keys back to the PC | iPhone / iPad |
| **Tailscale** | A private network so this works away from home, with no ports opened | PC, phone, Mac |
| **PC Workspace** (this folder) | The MCP server Claude connects to | PC |

## 1. Set up Tailscale (PC, Mac, iPhone)

1. Install Tailscale on all three from tailscale.com (on iPhone, from the App Store) and sign in with the same account.
2. On the PC, give it a short name in the Tailscale admin console, e.g. `gaming-pc`.

## 2. Stream the PC to your phone (Apollo + Moonlight)

1. On the PC, install **Apollo** from its GitHub releases page (github.com/ClassicOldSong/Apollo) and open its web UI at `https://localhost:47990`.
2. Turn on its virtual display option so each stream gets a display sized to the phone or iPad.
3. On the iPhone or iPad, install **Moonlight** from the App Store and add the PC by its Tailscale name or `100.x` IP address. Pair it with the PIN Apollo shows.
4. Start the **Desktop** app in Moonlight. You should see a Windows desktop that fits your screen.

## 3. Install PC Workspace (PC)

1. Install Python 3.11 or newer from python.org. Tick **Add python.exe to PATH**.
2. Copy this folder to the PC and double-click `install.bat`.
3. Start a Moonlight stream so the virtual display exists, then double-click `start.bat`.
4. If Windows Firewall asks, allow it on **Private** networks.

`start.bat` prints a command like this one:

```
claude mcp add --transport http --scope user pcworkspace http://100.x.y.z:7703/mcp --header "Authorization: Bearer …"
```

## 4. Connect Claude (Mac)

Run the printed command in Terminal on your Mac, then start a new Claude Code session. Ask something like *"take control of my PC and open Notepad"*.

## How control works

- **Asking first:** the first `take_control` shows an **Allow / Always allow / Deny** prompt on the streamed display, so it appears on your phone. *Always allow* is remembered. To turn it off again, run `start.bat --reset-always-allow`.
- **Banner:** while Claude has control, a small banner in the bottom-right corner has **Pause** and **Stop** buttons. **Ctrl+Alt+P** also pauses and resumes Claude.
- **WAIT:** Windows has only one pointer, so Claude's pointer and keyboard actions answer WAIT for about 1.5 s after you touch the screen. You always win.
- **LOCKED:** Claude can't act on the lock screen or on UAC prompts. Only you can clear them.
- **Protected apps:** if Claude opens a shell, Settings, Task Manager or a password manager, you're asked first. Scripts, installers and shortcuts are never opened by path.

## Settings

The settings live in `%APPDATA%\PCWorkspace\config.json`:

| Key | Default | Meaning |
|---|---|---|
| `monitor` | `"auto"` | Which display Claude can use. `"auto"` picks a virtual display (Apollo's) if there is one, otherwise the primary display. You can also use `"primary"` or a number from `start.bat --list-monitors`. |
| `host` | `"tailscale"` | Which address the server listens on. `"tailscale"` means only your tailnet can reach it. |
| `port` | `7703` | The server's port. |
| `always_allow` | `false` | Skip the Allow prompt. |
| `ocr_lang` | `"en"` | The language `see` with `text: true` reads, using Windows' built-in OCR. |
| `token` | random | The access key Claude sends. To change it, run `start.bat --reset-token` and re-run the `claude mcp add` command. |

## Limits compared with Yosei

- **One shared pointer.** On a Mac, Yosei can click in Claude's own display without moving your pointer. On Windows, Claude's clicks move the real pointer, so you take turns.
- **No `canvas` resizing.** The display size comes from Moonlight's resolution setting.
- **Elevated apps.** To control apps running as administrator, start PC Workspace as administrator.
