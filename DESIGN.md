# Claude Doesn't Sleep: design

How the app decides when to keep the Mac awake, and how it does it with as little privilege as possible.

## 1. Goal

Keep a Mac awake **with the lid closed** while Claude Code is working, and for an idle window afterwards, without preventing the screen from locking. A menu bar app arms, disarms and configures it.

Out of scope:
- changing any system setting other than `SleepDisabled` (lock screen, Low Power Mode, sleep timers are never touched);
- re-arming automatically after a reboot;
- network handling (hotspot, reconnecting Remote Control).

## 2. Components

```
┌──────────────────────────── User session ────────────────────────────┐
│                                                                       │
│  Claude Code ──hooks (plugin)──▶ ~/Library/Application Support/       │
│   (1..n sessions)                  ClaudeDoesntSleep/sessions/<id>.json│
│                                              │                        │
│                                              ▼ (directory watch)      │
│  Menu bar app (Swift, user) ◀── IOKit: lid, power, displays, thermal  │
│   - decision policy                                                   │
│   - menu and settings                                                 │
│        │                                                              │
│        │ sudo -n /usr/bin/pmset -a disablesleep 0|1                   │
└────────┼──────────────────────────────────────────────────────────────┘
         ▼
  /etc/sudoers.d/claude-doesnt-sleep        (only these two commands, no password)
  /Library/LaunchDaemons/…boot-reset.plist  (at boot: pmset -a disablesleep 0)
```

| Component | Language | Privileges | Role |
|---|---|---|---|
| `Claude Doesn't Sleep.app` | Swift / SwiftUI (`MenuBarExtra`) | user | all the behaviour |
| Claude Code plugin | `hooks.json` + a small shell script | user | report each session's activity |
| sudoers rule | text | root (installed once) | allow `pmset -a disablesleep 0` and `1` |
| Boot daemon | plist, no script | root (installed once) | reset `SleepDisabled` to 0 at boot |

No code from this project runs as root.

**Why `SleepDisabled`.** Closing the lid puts a MacBook to sleep regardless of power assertions (`caffeinate`), unless an external display is connected. `pmset -a disablesleep 1` is the only switch that overrides it. It needs root and it survives reboots, hence the narrow sudoers rule and the boot daemon.

## 3. Activity signal (plugin)

| Hook | Effect on the session file |
|---|---|
| `UserPromptSubmit`, `PreToolUse`, `PostToolUse` | `state = busy`, `ts = now` |
| `Stop` | `state = idle`, `ts = now` |
| `Notification` (Claude waits for a permission or an answer) | if busy: `state = idle`, `ts = now`; otherwise nothing |
| `SessionEnd` | file deleted |

Every hook also touches `hook-heartbeat`, so the app knows the plugin is installed.

File format, `sessions/<session_id>.json`:

```json
{ "state": "busy", "ts": 1794755375, "pid": 1234 }
```

`pid` is the `claude` process, found by walking up the hook's parents and matching the name it was launched as (`ps -o comm=`, i.e. argv[0]). The kernel process name is not usable: `claude` is a symlink to a file named after the version (`versions/2.1.325`).

The hook script writes only that file (atomically: temporary file, then `mv`), starts nothing else, does not depend on the app, and always exits 0 so it can never block Claude. It costs about 40 ms per call.

**A session is working** when its `claude` process is alive and either:
- `state == busy`, or
- a descendant of its `claude` process is a Bash tool command, including one started with `run_in_background`. Claude Code currently starts them through `~/.claude/shell-snapshots/…`; the app looks for that marker. This is not a documented interface: if it changes, background commands stop counting, nothing else breaks.

A session file whose process is gone is deleted.

## 4. Decision policy

`Policy.decide(inputs) -> decision` is a pure function (`Sources/DoesntSleepCore/Policy.swift`), unit-tested without IOKit.

```
                 arm (menu)
   DISARMED ───────────────────────▶ ARMED
      ▲                               │
      │ disarm / quit                 ├─ active and no guard tripped ─▶ SleepDisabled = 1  (holding)
      └───────────────────────────────┤
                                      └─ otherwise ─▶ SleepDisabled = 0  (released, with the reason)
```

**Active** means:
- at least one session is working (holds indefinitely), or
- the idle window has not run out, or it has no limit. It starts from the latest of: arming, the lid last seen open, the last time a session was seen working, an idle session's last update. Starting from the end of the work matters: a 40-minute command must not be followed by immediate sleep.

**Max unattended**: never hold more than this long after the last sign of life from Claude (any hook) or from the user (arming, lid open). It cuts background commands and the idle window, so a forgotten dev server cannot keep the Mac awake all night.

**Battery and AC.** Both settings are chosen separately for each power source (`PowerProfile`), and the controller passes the ones for the current source to the policy, so unplugging applies the battery values at once.

| | Battery | AC |
|---|---|---|
| Idle window | 5 min to 4 h, default 30 min | same or no limit, default 1 h |
| Max unattended | 1 h to 24 h, default 2 h | same or no limit, default 8 h |

No limit is offered on AC only. An idle window with no limit holds while armed, still within max unattended. Settings stored before 0.2.0 (one value of each) are copied to both columns.

**Guards**, any one releases the Mac:

| Guard | Condition | Clears when |
|---|---|---|
| Battery | on battery and below the floor (20 % by default) | plugged in, or floor + 5 % (hysteresis) |
| Heat | `thermalState` serious or critical | back to nominal or fair |

**Releasing** means `SleepDisabled = 0`. The app never forces sleep: macOS then applies the user's own sleep settings.

**Ownership:** the app only resets `SleepDisabled` if it set it. If something else set it to 1, the menu says so and the app leaves it alone.

**Re-evaluation** happens on events, plus a 15 s timer:
- a change in the `sessions/` directory;
- lid opened or closed (IOKit clamshell notification);
- power source change;
- `thermalState` change;
- display added or removed, display wake, system wake.

`SleepDisabled` is read from IOKit (`IOPMrootDomain`), not from `pmset -g`, which only prints the line when the value is 1.

## 5. Screen with the lid closed

When the lid closes while holding, and no external display is connected, the app re-reads the lid state, then runs `pmset displaysleepnow` (no root needed). The re-check avoids blacking out a screen that was just reopened. Turning the display off triggers the user's own lock-screen setting, which the app never reads or changes.

## 6. Lifecycle and crash recovery

One user LaunchAgent does both jobs:
- `RunAtLoad` when "Launch at login" is on (default);
- `KeepAlive = { SuccessfulExit = false }`: launchd relaunches the app only after an abnormal exit. Quit exits with 0.

When the app is opened by hand, it writes the LaunchAgent and hands itself over to launchd, so it always runs supervised. If the app was moved, the stale job is unloaded and reloaded with the new path.

The armed state is stored with the boot time and a clean-exit flag:

| On launch | Behaviour |
|---|---|
| same boot, no clean exit (a crash) | resume armed; `SleepDisabled` unchanged |
| clean exit, or a different boot | start disarmed; reset `SleepDisabled` if the app had set it |
| 3 crashes in 10 min | start disarmed and show the problem icon |

SIGTERM (logout, `launchctl bootout`) is handled like Quit: disarm, reset, clean exit.

## 7. Interface

Menu bar: the character in monochrome pixel art (template image, 16 or 24 pt), drawn in a single file (`PixelArt.swift`) so it can be replaced. In colour inside the menu.

The character is a 16×16 grid. Scaled to 24 pt, each art pixel would be 1.5 pt, which is blurred on a standard 1x screen, so the 24 pt menu bar icon has its own artwork, redrawn on a 24×24 grid (1 pt per cell).

| State | Icon |
|---|---|
| Holding the Mac | holding a steaming mug |
| Armed, not holding (idle window over, or max unattended reached) | mug put down on the floor, character looking at it |
| Disarmed | empty hands, eyes closed, "z" |
| Problem: low battery, heat, `pmset` or sudoers failure, `SleepDisabled` mismatch, crash loop, hooks never seen | X eyes, "!" (red in colour) |
| Update available (added to any state above) | small up arrow in the top-left corner, the only corner free in every state (blue in colour) |

App icon (Finder, Dock): the same character in colour, holding a steaming mug, on a dark rounded square. `make-icon` renders it from `PixelArt.swift` at build time.

Settings (stored in `UserDefaults`): idle window and max unattended (battery and AC, side by side, the column in use marked with a dot), battery floor, menu bar icon size, launch at login. Every setting has an ⓘ that opens its explanation on click (hover tooltips are not shown in a menu bar extra panel).

Every change of state and of `SleepDisabled` is logged with `os.Logger`, subsystem `io.github.tomfregonese.claude-doesnt-sleep`.

## 8. Updates and releases

`Updater` fetches `api.github.com/repos/tomFregonese/claude-doesnt-sleep/releases` at launch and every 24 h, with a generic User-Agent. `Release.newest` (pure, unit-tested) picks the newest non-draft release whose zip is an asset of this repository. Installing:
1. downloads the zip with `URLSession` (no quarantine attribute, so Gatekeeper does not block again);
2. unzips it with `ditto` in a temporary folder;
3. checks the bundle identifier, the version and `codesign --verify --deep --strict`;
4. moves the running bundle aside, moves the new one in its place (rolls back on failure);
5. sets `restartingForUpdate` and exits with a non-zero code, so launchd relaunches the new binary; the armed state is resumed and not counted as a crash.

**Publishing a version:**
1. bump `VERSION` in `scripts/build-app.sh`, and `version` in `plugin/.claude-plugin/plugin.json` if the plugin changed;
2. `scripts/build-app.sh`;
3. tag `vX.Y.Z` and create the GitHub release with `dist/ClaudeDoesntSleep-X.Y.Z.zip` attached.

## 9. Files written

| File | Written by | When |
|---|---|---|
| `/etc/sudoers.d/claude-doesnt-sleep` | the app, through an administrator prompt, after `visudo -cf` | first arming |
| `/Library/LaunchDaemons/io.github.tomfregonese.claude-doesnt-sleep.boot-reset.plist` | same | same |
| `~/Library/LaunchAgents/io.github.tomfregonese.claude-doesnt-sleep.plist` | the app (no root) | first launch |
| `~/Library/Application Support/ClaudeDoesntSleep/` | the plugin hooks | every hook call |
| `~/Library/Preferences/io.github.tomfregonese.claude-doesnt-sleep.plist` | macOS (`UserDefaults`) | settings change |

sudoers rule (`<user>` is the user who installs):

```
<user> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
```

**Uninstall** (menu): resets `SleepDisabled` if the app set it, unloads and removes the boot daemon and the sudoers rule (one administrator prompt), removes the data folder, the settings and the LaunchAgent, then quits. The plugin is removed with `/plugin`.

## 10. Sources

```
claude-doesnt-sleep/
├── Package.swift                   # Swift package, macOS 14+
├── Sources/DoesntSleepCore/        # pure logic: Policy, PowerProfile, SessionFile, PixelArt, Release
├── Sources/MakeIcon/               # build tool: renders the app icon from the pixel art
├── Sources/ClaudeDoesntSleep/      # the app: probes, watchers, controller, menu, privileged setup
├── Tests/DoesntSleepCoreTests/     # unit tests of the pure logic
├── plugin/                         # Claude Code plugin (.claude-plugin/plugin.json, hooks/)
├── .claude-plugin/marketplace.json # lets /plugin install it from this repository
└── scripts/
    ├── build-app.sh                # universal .app (with its icon) + release zip
    └── observe.sh                  # read-only field-test logger (lid, SleepDisabled, power, sessions)
```

## 11. Testing

Unit tests cover the policy: idle window (including after long commands and with no limit), battery and AC settings (unplugging, choices, migration), several sessions, dead processes, battery guard and hysteresis, heat, lid, max unattended, and the icon artwork.

Unit tests also cover release parsing (version order, drafts, foreign download URLs).

Hardware behaviour cannot be tested in a virtual machine (no lid, no battery). Manual checks on a MacBook, with `scripts/observe.sh` (a gap between timestamps means the Mac slept):

| Check | Expected |
|---|---|
| lid closed on AC, then on battery, while Claude works | no gap |
| reopening | screen on at once, Mac locked per the user's setting |
| idle window expiry, lid closed | `SleepDisabled` back to 0; on battery the Mac sleeps |
| battery below the floor | released, problem icon; held again when plugged in |
| background command after Claude's turn ended | held until it ends, then the idle window |
| two sessions | held while either works |
| disarm, quit, uninstall | original state restored |
| Remote Control from a phone, lid closed | messages arrive while held |
