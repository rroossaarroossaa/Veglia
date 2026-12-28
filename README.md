<p align="center">
  <img src="assets/icon-256.png" width="160" alt="Veglia icon">
</p>

<h1 align="center">Veglia</h1>

<p align="center">
  A candle in your menu bar that keeps the Mac awake while <b>Claude Code</b>, <b>Codex</b>, <b>Gemini CLI</b> or any other coding agent is working.<br>
  Lights itself when an agent starts, goes out when it stops. Nothing to click.
</p>

<p align="center">
  <img src="assets/menubar-states-en.png" width="560" alt="Menu bar candle: filled while watching, outline while resting">
</p>

---

## Why

You start a long agent session, walk away from the laptop, and keep talking to it from your phone. Five minutes later the display goes dark, one minute after that the MacBook falls asleep, and the session goes silent.

Veglia (Italian for *vigil*, a night kept awake by candlelight) watches for a running agent and asks macOS not to sleep for exactly as long as the session is open, even while it silently waits for your next message. The display still dims and locks as usual, so battery is spared. When the session ends, the candle goes out and the Mac may sleep again.

## What it does

- **Detects coding agents by itself.** Checks the process list every five seconds. Out of the box it knows Claude Code, Codex CLI, Gemini CLI, GitHub Copilot CLI, Cursor Agent, Aider, OpenCode, Amp, Goose, Qwen Code, Kimi CLI, Grok CLI, Continue, Kiro, Crush and Cline. Untick any of them under *Watch agents*. An agent counts while it is open in a terminal; background helpers without one do not, so they cannot keep the Mac up all night.
- **Watches other apps too.** Tick DaVinci, Blender, Final Cut or anything else under *Watch apps*: while any ticked app is running, the Mac stays awake. Handy for renders and exports.
- **Optional: while a terminal is open.** Off by default, because many people keep a terminal open all day.
- **Shows who is holding the Mac.** The menu says *Claude Code, Blender are running — the Mac stays awake · 40 min*.
- **Optional: keep the display on.** Off by default; the screen goes dark, the Mac keeps working.
- **Warns about the battery.** Without a charger, at 40, 30, 20 and 15%: a notification and a sound on the Mac and, if you set it up, a message from your own Telegram bot or a run of your own script.
- **Optional: work with the lid closed.** Installs a tiny system helper (asks for an administrator password once) so a closed MacBook keeps running while a session is active, and sleeps normally once it ends. Read the warning below.
- **Stay awake always**, for when you just want a plain caffeine switch.
- **Launch at login.**
- **20 languages**, picked from the system or from the *Language* menu.

## Install

**From the terminal, one line:**

```sh
curl -fsSL https://raw.githubusercontent.com/rroossaarroossaa/Veglia/main/install.sh | sh
```

It downloads the latest release into */Applications*, clears the quarantine flag so macOS opens it without the "unidentified developer" dialog, and launches it. Run it again to upgrade.

**With Homebrew:**

```sh
brew install --cask rroossaarroossaa/tap/veglia
```

The first launch needs your permission, see below.

**By hand:** download `Veglia.zip` from the [latest release](../../releases/latest), unzip, drag `Veglia.app` into *Applications*, then allow the first launch as described below.

**First launch.** Veglia is not signed with a paid Apple certificate, so macOS blocks the first launch if you installed it by hand or with Homebrew. To allow it:

1. Open Veglia and close the warning (*Done*, not *Move to Trash*).
2. Open *System Settings → Privacy & Security*, scroll down to the message about Veglia and click *Open Anyway*.
3. Confirm with your password or Touch ID.

On macOS 14 and older there is a shortcut: right-click the app, choose *Open*, then *Open* again. Either way it happens once per version.

A candle appears in the menu bar. That is the whole interface.

Built for macOS 12 and newer, for Apple silicon (M1 and later) and Intel. So far it has been run only on macOS 27 on Apple silicon, the Intel build through Rosetta. If it misbehaves on an older system or a real Intel Mac, please [open an issue](../../issues). *Launch at login* needs macOS 13.

## Battery warnings

While Veglia keeps the Mac awake without a charger, it warns once each at 40, 30, 20 and 15%. Plug the charger in and the count starts again. All of this is in *Menu → Battery warnings*:

- **This Mac:** a notification and a sound. Always on.
- **Telegram bot:** create a bot with [@BotFather](https://t.me/BotFather), send it any message, then enter its token and your chat ID. Veglia keeps them only if a test message arrives. The token is stored in the macOS Keychain, never in a file or a log. After an update macOS may ask you to allow access to it again.
- **Your own script:** gets the percentage as the first argument, and `low` or `sleep` as the second.

**Until you set up Telegram or a script, Veglia sends nothing anywhere.** With a bot set up, it sends only the warning text, only to that bot. If the network is down, the warning on the Mac still comes. (The Telegram part has been tested only against a local stand-in for its API.)

## Working with the lid closed

Closing the lid puts a MacBook to sleep no matter what apps ask for. The only way around it is a system setting that only an administrator can change, so Veglia offers it as an explicit opt-in:

*Menu → Work with the lid closed → read the warning → Turn on → enter your password once.*

Veglia installs a small `launchd` daemon (`com.rosathings.veglia.lid`) that watches a flag file in `~/Library/Application Support/Veglia/`. Veglia writes the flag, with its process number, only while it is actively holding the Mac awake and removes it when the session ends or when Veglia quits. The daemon runs `pmset -a disablesleep 1` while that process is alive and `0` otherwise. So a closed Mac keeps working during a session, sleeps normally afterwards, and is not left awake if Veglia crashes.

**Low battery.** At 15% without a charger, a closed Mac gets one last warning and goes to sleep a minute later. Your session goes silent until you plug it in or open the lid. (Tested so far with a simulated battery.)

**Upgrading from 0.4 or older:** turn the mode off and on once, so that the new helper is installed.

**Please read this part.** A closed laptop that keeps working gets warm. Do not put it in a bag or under a pillow. The battery drains as if the lid were open. Turn the mode off with one click when you do not need it.

To remove the helper by hand:

```sh
sudo launchctl bootout system/com.rosathings.veglia.lid
sudo rm /Library/LaunchDaemons/com.rosathings.veglia.lid.plist /Library/PrivilegedHelperTools/veglia-lid.sh
sudo pmset -a disablesleep 0
```

## How it works

Veglia is a small AppKit app in a few Swift files. While watching, it holds an IOKit power assertion (`PreventUserIdleSystemSleep`, plus `PreventUserIdleDisplaySleep` if you asked to keep the display on), the same mechanism the system `caffeinate` tool uses. `pmset -g assertions` shows it as *Veglia*. Nothing runs in the background besides a five-second timer that calls `ps` and reads the battery.

An agent counts as running when a process whose name matches one of the known agents is alive and has a terminal. Agents inside an editor or a desktop app have none; tick that app under *Watch apps* instead. Node and Python based CLIs are recognised by the script name, so `node …/gemini.js` is Gemini CLI. To add an agent, append a line to `known` in `Sources/AgentScan.swift`.

## Build from source

No Xcode project, no dependencies. You need the Xcode command line tools and Google Chrome (the icons are rendered from SVG in `icons/` by headless Chrome).

```sh
./build.sh             # build/Veglia.app, for both processors
./build.sh --install   # the same, then replace ~/Applications/Veglia.app and launch it
./tests/run.sh         # tests with a fake battery and a fake Telegram
```

The script renders the icons, compiles `Sources/*.swift` with `swiftc` for Apple silicon and Intel, assembles the app and signs it ad hoc.

## Support

Veglia is free. If it saved your night, you can [buy me a coffee on Ko-fi](https://ko-fi.com/rosabosa).

Made by [Rosa Things](https://github.com/rroossaarroossaa). MIT license.
