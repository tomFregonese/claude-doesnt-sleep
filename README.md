# Claude Doesn't Sleep

A small macOS menu bar app that keeps your Mac awake **with the lid closed** while Claude Code is working, and lets it sleep again once Claude has been idle for a while.

> Status: early draft (0.2.0). Tested on an M1 Pro MacBook Pro, macOS 27. Expect rough edges.

Closing the lid normally puts a MacBook to sleep, whatever `caffeinate` says. The only switch that overrides it is the system-wide `SleepDisabled` setting (`pmset -a disablesleep 1`). Claude Doesn't Sleep turns that setting on only while Claude Code needs it, and turns it back off afterwards.

## What it does

- **Armed from the menu bar.** Nothing happens until you switch it on, and it never re-arms itself after a reboot.
- **Follows Claude Code.** A Claude Code plugin reports each session's activity:
  - a turn in progress keeps the Mac awake, however long it runs;
  - so does a command running in the background;
  - once every session is idle and its commands have finished, an **idle window** starts, after which the Mac may sleep.
- **Max unattended limit.** Never holds the Mac more than a set time after the last sign of life from Claude or from you. This stops a forgotten background command, such as a dev server, from keeping the Mac awake all night.
- **Battery and AC settings.** The idle window and the max unattended limit are set separately on battery and on AC:

  | | On battery | On AC |
  |---|---|---|
  | Idle window | 5 min to 4 h (default 30 min) | same, or no limit (default 1 h) |
  | Max unattended | 1 h to 24 h (default 2 h) | same, or no limit (default 8 h) |

  Unplugging applies the battery settings at once. Click ⓘ next to a setting in the menu for details.
- **Several sessions.** The Mac stays awake while any session is active.
- **Arming and opening the lid** both restart the idle window.
- **Turns the screen off** when the lid closes, unless an external display is connected. Your lock-screen setting then applies as usual: the app never changes it.
- **Safety guards** release the Mac when:
  - the battery drops below a floor (20 % by default; it re-engages when plugged in or 5 % above the floor);
  - macOS reports serious or critical thermal pressure.
- **Recovers from crashes.** launchd relaunches the app after a crash, and it resumes where it was. After three crashes in ten minutes it gives up and disarms. Quitting always disarms.

Menu bar icon:

| Icon | Meaning |
|---|---|
| Character holding a steaming cup | Keeping the Mac awake |
| Cup put down on the floor, character looking at it | Armed, not holding (idle window over, or max unattended reached): the Mac may sleep |
| Empty hands, "z" | Off |
| X eyes, "!" | Something needs attention (battery, heat, setup…): open the menu |
| Small up arrow, top left (on any of the above) | A new version is available: open the menu and click **Update** |

## Install

1. Download `ClaudeDoesntSleep-<version>.zip` from the [releases](https://github.com/tomFregonese/claude-doesnt-sleep/releases), unzip it, and move **Claude Doesn't Sleep.app** to `/Applications`. **Keep it there**: it is the app itself (it lives in the menu bar), not an installer, and launch at login points to it.
2. The app is not notarized by Apple, so the first launch is blocked:
   - macOS says it "could not verify" the app: click **Done** (not *Move to Trash*);
   - open **System Settings → Privacy & Security**, scroll to **Security**, click **Open Anyway** next to *Claude Doesn't Sleep* and confirm;
   - open the app again and click **Open**. This is needed only once.
3. Install the Claude Code plugin:
   ```
   /plugin marketplace add tomFregonese/claude-doesnt-sleep
   /plugin install claude-doesnt-sleep@claude-doesnt-sleep
   ```
4. Switch **Keep awake with the lid closed** on. The first time, macOS asks for your administrator password to install two small system files (below).

## Updates

The app checks this repository's releases once a day (a single request to GitHub; nothing about you or your Mac is sent). When a new version is out, a small arrow appears on the menu bar icon and the menu shows **Update to x.y.z**: one click downloads it, checks it is this app with an intact signature, replaces the app in place and relaunches it, still armed if it was. **Check** in the menu looks right away.

The Claude Code plugin is updated by Claude Code from its marketplace. To update it right away, run `/plugin`, open **Marketplaces** and update **claude-doesnt-sleep**.

## What it installs

| Path | Why |
|---|---|
| `/etc/sudoers.d/claude-doesnt-sleep` | Lets your user run exactly `pmset -a disablesleep 0` and `pmset -a disablesleep 1` without a password. Nothing else. |
| `/Library/LaunchDaemons/io.github.tomfregonese.claude-doesnt-sleep.boot-reset.plist` | At boot, runs `pmset -a disablesleep 0`. `SleepDisabled` survives reboots, so a Mac that restarts while armed would otherwise never sleep at the login screen. |
| `~/Library/LaunchAgents/io.github.tomfregonese.claude-doesnt-sleep.plist` | Launch at login (optional) and relaunch after a crash. |
| `~/Library/Application Support/ClaudeDoesntSleep/` | Per-session activity files written by the plugin. |

None of the app's own code runs as root.

## Uninstall

Click **Uninstall…** in the menu. It resets `SleepDisabled` if the app had set it, removes the files above and the app's settings (one administrator prompt) and quits. Then delete the app, and remove the plugin in Claude Code:

```
/plugin uninstall claude-doesnt-sleep@claude-doesnt-sleep
/plugin marketplace remove claude-doesnt-sleep
```

## Troubleshooting

The app logs every change it makes (holding, releasing, guards) to the system log:

```
/usr/bin/log show --last 1h --predicate 'subsystem == "io.github.tomfregonese.claude-doesnt-sleep"'
```

## Build from source

Requires Xcode (or the Command Line Tools) and macOS 14+.

```
swift test                 # unit tests for the decision logic
scripts/build-app.sh       # dist/Claude Doesn't Sleep.app and a release zip
```

## Limits

- Keeping a closed laptop awake in a bag makes it warm and drains the battery. The thermal and battery guards help, but don't rely on them alone.
- The whole Mac stays awake, not just Claude Code.
- Background command detection relies on how Claude Code currently starts Bash tool commands. This is not a documented interface, so it may break in a future version.

## Observed, not guaranteed: messages while the Mac sleeps

Once the app has let the Mac sleep, a Remote Control message sent from your phone may still get through. macOS keeps some network connections alive during sleep (TCP keep-alive) and briefly wakes the Mac without turning on the screen ("dark wake"), on network traffic and for maintenance roughly every 15 minutes. If the message reaches Claude Code during such a wake, the plugin reports activity and the app keeps the Mac awake while Claude works.

This was seen on a MacBook Pro on Wi-Fi with macOS 27. It is Apple's behaviour, not a feature of this app. It is undocumented, depends on the network, and a message may be delayed until the next maintenance wake or not arrive until you open the lid. To be sure Remote Control works, keep the app holding the Mac.

## License

MIT. Claude and Claude Code are trademarks of Anthropic; this project is not affiliated with Anthropic.
