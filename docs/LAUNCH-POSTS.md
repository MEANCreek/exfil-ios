# Getting testers

Three public TestFlight groups, so you can see where testers come from:
- **X:** https://testflight.apple.com/join/72W2zUvR
- **Reddit (and other posts):** https://testflight.apple.com/join/tVa1K2BH
- **Website (download page and README):** https://testflight.apple.com/join/2P3PWhw3
- **Friends (Discord):** https://testflight.apple.com/join/KvTHMxN2

TestFlight only gives a group the builds you add to it, so add each new build to all four groups.

## 1. Make a public TestFlight link (do this first)

Testers can't join without it.

1. Open App Store Connect → Exfil → TestFlight.
2. Under **External Testing**, click **+** and make a group called "Public beta".
3. Add build 26 to the group. The first build sent to external testers goes through Beta App Review, which usually takes about a day. Paste the text from `docs/TESTFLIGHT.md` when it asks.
4. Once it's approved, open the group, turn on **Public Link**, and set a tester limit (100 is a good start). Copy the `testflight.apple.com/join/...` link.

Before going public, check **Test Information → Feedback Email**. Testers can see it, so use an address that doesn't show your name.

## 2. Where to post, in order

| Where | Why | Rules to check |
|---|---|---|
| r/MoonlightStreaming | The people most likely to try it, and they already run Sunshine or Apollo | Usually fine with project posts. Read the sidebar first. |
| Apollo's Discord (linked from github.com/ClassicOldSong/Apollo) | Apollo users, and Exfil is built around Apollo | Post in the showcase or projects channel, not general |
| r/TestFlight | Made for sharing public betas | One post, with a link and a short description |
| r/EscapefromTarkov | The biggest audience | Wait for the mods to answer your modmail. Self-promotion is removed without approval. |
| r/iPhoneDuo, or whatever the Duo community uses | The Duo video speaks for itself here | Check rules |

Post to one subreddit a day, not all at once. Answer every comment in the first hour. That's what keeps a post visible.

Attach the video as a **native Reddit video**, not a link:
- Main video: `build/broll/duo/exfil-duo-montage.mp4` (38 MB, 32 s)
- Smaller copy: `build/broll/duo/exfil-duo-montage-preview.mp4` (14 MB)

Before recording or posting screenshots, rename the PC so it doesn't show your name.

---

## 3. r/MoonlightStreaming

**Title:** I made Exfil, a Moonlight-based iPhone client for playing mouse-and-keyboard games (looking for TestFlight testers)

**Body:**

I wanted to play Tarkov from my phone when I'm away from my PC. Stock Moonlight works, but mouse-and-keyboard shooters on a touchscreen are rough, so I built Exfil on top of Moonlight for iOS.

What it adds:
- **Trackpad mode and on-screen combat controls**, plus keybinds you can drag anywhere and resize
- **Bluetooth controller → mouse and keyboard**, for games with no controller support
- **iPhone Duo support:** unfolded it fills the big screen in 16:9. Held upright it works like a laptop, with the game on top and a trackpad and keys underneath. It resizes the PC's screen when you fold or rotate (Apollo's virtual display).
- **Home and away handled for you:** on home Wi-Fi it connects to the PC directly. Away from home it goes over Tailscale with a lighter stream for cellular.
- **Connection monitor:** latency, FPS and packet loss in the corner

On home Wi-Fi I get about 32 ms at 60 fps with no packet loss.

**PC side:** it works with any Apollo or Sunshine setup. You can set that up yourself (the app walks you through it), or use the optional free Windows app, Exfil PC, which installs Apollo and Tailscale and pairs your phone: https://meancreek.github.io/exfil-pc

**Fair play:** every button sends exactly one key or click, the one you'd press yourself. There are no macros, no rapid fire, no recoil help and no aim assist, and nothing reads or touches the game.

**Beta:** https://testflight.apple.com/join/tVa1K2BH

It's free, has no accounts and no tracking. I'd love to hear what breaks, what's confusing, and which games you try it with.

---

## 4. r/EscapefromTarkov (only after mods approve)

**Title:** I made a free iPhone app to play Tarkov on my phone when I'm away from my PC. Looking for beta testers.

**Body:**

It's remote play, not a mobile Tarkov. Your own PC runs the game, and your phone shows the stream and sends your input. It's the same idea as Steam Link or Moonlight, but built around Tarkov's controls:

- Combat controls for shooting, aiming, leaning, inventory and so on, which you can move and resize
- A trackpad mode for looting and menus, and pinch to zoom on the map and inventory
- Works with a Bluetooth controller, translated into mouse and keyboard
- Works from home or away over Tailscale, with a lighter stream on cellular

Setup is one free Windows app: https://meancreek.github.io/exfil-pc
iPhone beta: https://testflight.apple.com/join/tVa1K2BH

**About bans, since everyone will ask:** Exfil never touches the game's files or memory. Every button sends exactly the one key or click you'd press on your keyboard. There are no macros, no rapid fire, no recoil help and no aim assist, and there never will be. It's the same kind of input as Parsec or Steam Link. I can't speak for BattlEye, so I've asked BSG support directly and will post their answer here.

It's a passion project, free with no ads or accounts. Feedback welcome, especially on the control layout.

---

## 5. r/TestFlight

**Title:** [iOS] Exfil: stream your gaming PC to your iPhone, built for mouse-and-keyboard games

**Body:**

Exfil is a Moonlight-based game streaming app with a trackpad mode, on-screen combat controls, controller-to-mouse-and-keyboard, and full iPhone Duo support. It needs a Windows PC running Apollo or Sunshine. The free Exfil PC app sets that up: https://meancreek.github.io/exfil-pc

TestFlight: https://testflight.apple.com/join/tVa1K2BH

---

## 6. Discord (Apollo, Moonlight or Tarkov servers)

> **Exfil**, an iPhone game-streaming client built on Moonlight for mouse-and-keyboard games. It has a trackpad mode, movable combat controls and keybinds, controller → M&K, and full iPhone Duo support. It uses Apollo's virtual display to fit the phone exactly. It works with any Apollo or Sunshine PC; an optional Windows helper sets it all up.
> PC setup: https://meancreek.github.io/exfil-pc · iOS beta: https://testflight.apple.com/join/tVa1K2BH
> Looking for testers. All feedback welcome.

## 7. X (Twitter)

Post it as a thread from your own account. Attach the Duo video (`build/broll/duo/exfil-duo-montage.mp4`) to the first post as a native video, not a link. Each post below fits X's 280-character limit, counting a link as 23 characters.

**1/**

> I wanted to play Tarkov when I'm away from my PC, so I built Exfil: an iPhone app that streams your own gaming PC, with controls made for mouse-and-keyboard shooters.
>
> Free beta below. #EscapefromTarkov #Tarkov

**2/**

> What it does:
> • Combat buttons for fire, aim, lean and reload, which you can move and resize
> • A trackpad for loot and menus
> • Keybinds for any key
> • Xbox or PlayStation controller as mouse and keyboard
> • Works at home or away over Tailscale

**3/**

> It was made on an iPhone Duo. Unfolded, Tarkov fills the big screen. Held upright it's a little laptop: game on top, trackpad and keys below. Fold or rotate it and the PC's screen resizes to match.

**4/**

> Fair play: every button sends the one key or click you press. No macros, rapid fire, recoil help or aim assist, and nothing touches the game. It's remote play, like Parsec or Steam Link.

**5/**

> Setup: a free Windows app installs everything and pairs your phone, or set up Apollo yourself.
>
> PC: meancreek.github.io/exfil-pc
> iPhone beta: https://testflight.apple.com/join/72W2zUvR
>
> Tell me what breaks.

Tips:
- Pin the thread to your profile.
- Reply to every question in the first hour or two. Replies keep it in people's feeds.
- Add a 30-second clip of one real raid later, as its own post quoting this thread. That's the clip Tarkov players will share.
- Don't reply to big streamers' posts with the link. It reads as spam and gets hidden. Quote-posting your own thread is fine.
- Add a 6th post: "It's open source, built on Moonlight: github.com/MEANCreek/exfil-ios"

**Short version (Bluesky, Threads):**

> I built Exfil: play your PC games on your iPhone with real mouse-and-keyboard controls. It's built on Moonlight and made for the iPhone Duo. Free beta: https://testflight.apple.com/join/72W2zUvR

---

## Questions people will ask

- **"Where's the source?"** github.com/MEANCreek/exfil-ios (GPLv3, built on Moonlight). Update it with each TestFlight build.
- **"Will I get banned?"** Don't promise. Say: "Exfil never touches the game. Every button is one key or click you'd press yourself, with no macros, rapid fire, recoil help or aim assist. It's the same kind of input as Parsec or Steam Link. Anti-cheat is up to each game, and I've asked BSG directly." Link the Fair play section of meancreek.github.io/exfil-pc. Once BSG answers, quote their reply (with no ticket number or personal details).
- **"Android?"** Not planned. It's iOS only.
- **"Why does Windows warn about Exfil PC?"** It isn't code-signed yet, because signing costs hundreds of dollars a year. The download page shows how to get past each warning.

## 8. Discord

```
**Exfil beta is open** 🎮

Exfil streams your own gaming PC to your iPhone, with controls built for mouse-and-keyboard games like Tarkov: combat buttons you can move and resize, keybinds, a trackpad for looting, and Xbox or PlayStation controller support. It's built for iPhone Duo but works on any recent iPhone or iPad.

**1. Set up your PC:** https://meancreek.github.io/exfil-pc
The free Exfil PC app installs everything and pairs your phone. Already run Apollo or Sunshine? You can skip it.

**2. Get the iPhone beta:** https://testflight.apple.com/join/KvTHMxN2

**Fair play:** every button sends the one key or click you press. No macros, rapid fire, recoil help or aim assist, and nothing touches the game.

Open source: <https://github.com/MEANCreek/exfil-ios>

Post bugs, questions and ideas here. Screenshots help a lot!
```
