# Exfil for iPhone, iPhone Duo and iPad

Exfil streams your own gaming PC to your iPhone, with controls made for mouse-and-keyboard shooters like Escape from Tarkov:

- Combat buttons you can move and resize, keybinds for any key, and a trackpad mode
- An Xbox or PlayStation controller played as mouse and keyboard, with a button map
- Built for iPhone Duo: the PC's screen resizes as you fold, unfold and rotate
- Home and away: straight to the PC on home Wi-Fi, over Tailscale everywhere else

Your PC needs [Apollo](https://github.com/ClassicOldSong/Apollo) or [Sunshine](https://github.com/LizardByte/Sunshine). The free Exfil PC app sets everything up: [meancreek.github.io/exfil-pc](https://meancreek.github.io/exfil-pc).

## Fair play

Every button sends the one key or click you press. Sticks and the scroll slider move the mouse or scroll only while you hold them. Exfil has no macros, rapid fire, recoil help or aim assist, and never reads or changes a game's files or memory.

## Based on Moonlight

Exfil is a modified version of [Moonlight for iOS](https://github.com/moonlight-stream/moonlight-ios), the open-source GameStream client. Thank you to the Moonlight developers and contributors.

Changes from Moonlight include the combat controls, keybinds, trackpad and portrait layouts, controller-as-mouse-and-keyboard mode, iPhone Duo support, automatic home and away connections, the connection monitor, and the setup guides. The Apple TV target is unchanged and unsupported.

Exfil is not affiliated with Moonlight, Battlestate Games, Microsoft or Sony.

## License

GPLv3, like Moonlight. See [LICENSE.txt](LICENSE.txt). The Rajdhani font is under the SIL Open Font License (`Limelight/Fonts/Rajdhani-OFL.txt`) and Roboto under the Apache License 2.0.

## Building

1. Install Xcode.
2. Clone with submodules:
   ```
   git clone --recursive https://github.com/MEANCreek/exfil-ios.git
   ```
3. Open `Moonlight.xcodeproj`, pick the **Moonlight** scheme, and set your own team and bundle identifier under **Signing & Capabilities**.

## Privacy

Exfil collects nothing. See [docs/PRIVACY.md](docs/PRIVACY.md).

## Terms of use

Using Exfil means agreeing to its terms, including that you follow each game's rules and that Exfil isn't responsible for bans. See [docs/TERMS.md](docs/TERMS.md).
