# Asking Battlestate about remote play, and testing safely

## 1. The support ticket

Send this from the Tarkov account you play on, through Battlestate's official support site (support.escapefromtarkov.com, or the Support link in the launcher). Pick a general question or "Other" category, not a ban appeal.

**Subject:** Is playing through game streaming (Moonlight / Apollo) allowed?

**Message:**

> Hi,
>
> I'd like to play Escape from Tarkov on my own gaming PC while I'm away from it, by streaming it to my phone. I want to make sure this is allowed before I do.
>
> How it works:
> - The game runs normally on my own Windows PC, with nothing changed or added to it.
> - A streaming host (Apollo, an open-source fork of Sunshine) captures the screen and sends the video to my phone, like Parsec or Steam Link.
> - The phone sends back ordinary keyboard and mouse input, which the streaming host passes to Windows. Each button sends one key or click when I press it, and on-screen sticks or a scroll slider move the mouse or scroll wheel only while I hold them, like a controller. There are no macros, scripts, rapid fire or recoil compensation.
> - Nothing reads or changes the game's files or memory.
>
> Is playing this way allowed under the license agreement, and is there any risk that BattlEye flags the streamed input?
>
> Thank you!

Things to leave out: the app's name and link (it reads like advertising and slows the reply), and anything personal beyond what the form requires.

When they answer:
- Screenshot the reply, with your account name, email and ticket number cropped out.
- If it's a yes, quote it in your posts and add it to the Fair play section of the download page.
- If it's a no, or "we can't comment", say so honestly in your posts. Exfil still works for other games.

## 2. Testing it yourself, in small steps

The aim is to find out whether BattlEye reacts to streamed input, without staking your main account on a long session.

1. **Check BattlEye is happy before raiding.** Start Tarkov from the stream and sit in the menus and hideout for 10 minutes. Move the mouse, open the stash and flea market, and use a few keybinds.
2. **Offline or PvE raids next.** BattlEye runs here too, so it's a real test with nothing at stake. Use every control type: touch combat buttons, the trackpad, keybinds and a controller.
3. **Then one short online raid.** Bring a cheap kit and play 10 to 15 minutes. Use the same mix of controls.
4. **Build up slowly.** Do a few more short raids over a couple of days before long sessions.

What to watch for:
- **A BattlEye kick message** (for example "Client not responding" or a "Query timeout"). That's a warning, not a ban. Stop, note the exact message and what you were doing, and tell me. It's usually something on the PC that can be fixed, not Exfil's input.
- **Error 229 or "account blocked"** means a ban. Stop and appeal through Battlestate support right away. This is very unlikely from streaming, but it's why you test in small steps first.

Keep a short log (date, mode, minutes played, controls used, any messages). That becomes your evidence in posts: "X hours across Y raids, no kicks".
