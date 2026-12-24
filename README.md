<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Retouch icon">
</p>

<h1 align="center">Retouch</h1>

<p align="center">
  Control AI agents by hand, from your Mac's trackpad.<br>
  Plus jitouch's multitouch gestures, rebuilt for today's macOS.
</p>

<p align="center">
  <a href="https://github.com/maesil-9/retouch/releases/latest"><b>Download the latest version</b></a>
  · <code>brew install --cask maesil-9/tap/retouch</code><br>
  macOS 14 or later · Apple silicon and Intel · Free and open source
</p>

**English** | [한국어](README.ko.md)

https://github.com/user-attachments/assets/97f1968e-001e-4816-86f2-a5f12113b13c

Retouch gives you a physical way to stay in control of the AI agents working on your Mac.

- **Freeze.** Cover the trackpad with your palm. Agent input stops at once, the screen edges turn red, and you see what the agent just did.
- **Approve or deny.** When an agent asks for permission, draw ✓ or X on the trackpad. Only a hand on the trackpad, or Touch ID, counts. Clicks and keystrokes an agent synthesizes can't approve anything.
- **Point and ask.** Hold three fingers on anything on screen to hand it to Claude Code. Draw ? to bring up your agent and ask.
- **Watch.** Hold four fingers to see the agent's cursor trail and steps. You feel a haptic tap on the trackpad when an agent is waiting for you or finishes, and drawing A takes you to it.

Claude Code, Codex CLI, Grok Build, and Antigravity CLI connect with one button. Retouch can also freeze computer-use agents (Claude, ChatGPT, and others) that move your mouse and type on your keyboard.

Retouch is also a ground-up rebuild of [jitouch](https://github.com/JitouchApp/Jitouch) for today's macOS. It carries over jitouch's classic gestures for the trackpad and Magic Mouse, and supports the Magic Trackpad.

The app follows the system language (English or Korean). You can change it in Settings > General > Language.

<p align="center">
  <img src="docs/images/en/settings-agent.png" width="720" alt="Agents pane in Settings">
</p>

## Install

### Homebrew

```bash
brew install --cask maesil-9/tap/retouch
```

Then open Retouch from the Applications folder and follow the first-run guide (step 4 below).

### Download

1. Download `Retouch-<version>.dmg` from [Releases](https://github.com/maesil-9/retouch/releases/latest).
2. Open the DMG and drag Retouch onto the Applications folder on the right.

   <img src="docs/images/en/install.png" width="520" alt="DMG install window">

3. Open Retouch from the Applications folder.
4. Follow the first-run guide.
   - **Allow Accessibility.** This is the only permission Retouch needs. Click the button in the guide to open System Settings, then turn on Retouch there.
   - **Open at Login.** When on, Retouch starts when you log in.
   - **Check trackpad settings.** Points out overlaps with macOS gestures.
   - **Practice.**

   <img src="docs/images/en/onboarding.png" width="520" alt="First-run guide">

Once installed, the Retouch icon (a hand) appears in the menu bar. From its menu you can turn gestures on and off, pause them for 1 hour, freeze agents, open Touch Visualizer and Settings, and quit Retouch.

**Updating.** If you installed with Homebrew, run `brew upgrade --cask retouch` and open Retouch again. Otherwise, choose menu bar icon > Quit Retouch, install the new DMG the same way to replace the old copy, and open Retouch again. Your settings are kept.

## AI agents

Step in on an AI agent from the trackpad while it works, whether it's a computer-use agent (Claude, ChatGPT, and others) operating your screen or a coding agent like Claude Code running commands.

| Gesture | What it does |
|---|---|
| Cover the trackpad with your palm (or ⌃⌥⌘.) | **Freeze.** Blocks agent input, turns the screen edges red, and temporarily suspends identified agent processes |
| Draw ✓ (or Touch ID) | **Resume, Approve.** Lifts the freeze, or accepts the approval request shown in the middle of the screen (including an agent's permission prompt) |
| Draw X | **Deny.** Rejects the approval request |
| With the cursor over a target, hold three fingers down for 1.2 seconds | **Point.** Lets the agent pick up what you pointed at within 30 seconds. Sends it straight to Claude Code sessions with the channel turned on |
| Draw ? | **Ask.** Brings the agent app to the front |
| Hold four fingers down for 0.5 seconds | **Watch.** Shows the agent's cursor trail and steps on screen |

You can freeze from anywhere: your palm, the menu, the keyboard shortcut, or the command line. A MacBook's built-in trackpad sits right below the keyboard, where resting palms land while you type, so there a palm alone doesn't freeze: cover it with your whole hand, fingers included, for 0.5 seconds. Only a ✓ drawn on the trackpad by a person, or Touch ID, can resume. Clicks or keystrokes synthesized by an agent cannot.

When frozen, the screen shows what the agent has done since the last resume (tool calls, clicks, keystrokes). For 10 seconds it also marks where the agent last clicked (orange ring) and where it moved the pointer afterward without clicking (dashed green ring), so you can tell at a glance whether it already clicked or was stopped before clicking.

**Connecting Claude Code.** In Settings > Agents, click Connect next to Claude Code to add Retouch's hooks and MCP server to your Claude Code settings.

- While frozen, Claude Code's tool calls are blocked.
- When Claude Code asks for permission to run a command or edit a file, the request also appears in the approval panel in the middle of the screen, alongside Claude Code's own prompt. Draw ✓ to allow or X to deny. If you answer in the Claude Code window, the panel closes shortly after; after 60 seconds, too, only the panel closes. Clicking "Answer in the agent window" in the panel closes it and takes you to that agent's window. You can turn this off in Settings > Agents.
- The approval panel shows what the agent wants to do in a readable form: commands as they are, file edits as removed and added lines, and web addresses with the host highlighted. It flags things such as running outside the sandbox, overwriting an existing file, or touching a file outside the working folder, and still lists every other argument.
- Calls that match the allow list (patterns like `Bash(npm test:*)`) appear in the approval panel. Draw ✓ to allow; drawing X or letting 60 seconds pass denies. If you click "Don't ask again for the same request" in the panel and then draw ✓, the same request won't be asked again for 10 minutes.
- The approval panel appears on the screen with the pointer. When Retouch doesn't show the panel, for example within 5 seconds of a denial or after more than five ✓s in a minute, it tells you why next to the pointer and leaves the request to Claude Code's own prompt.
- Turn on Approve All Pending at Once in Settings > Agents to show every waiting request in one panel. One ✓ allows them all, and one X denies them all. A ✓ applies only to requests that were on the panel from 1 second before you started drawing.
- Set an Auto-Approve time (up to 7 days) in Settings > Agents to add an auto-approve box to the approval panel. Click it yourself and draw ✓, and every approval request is allowed without asking for that long. When no request is waiting, pick a time under Turn On Auto-Approve in the menu bar; a confirmation panel appears in the middle of the screen, and it turns on once you draw ✓ on the trackpad. The menu bar icon changes while it's on, and it ends when you freeze, choose End Auto-Approve in the menu, or restart Retouch. Even then, requests that match the always-ask list (by default `git push`, `rm`, `sudo`, the keychain, publishing, and touching agent settings or SSH keys) appear in the panel and need a ✓. The exception is `rm` when everything it deletes is inside a temp folder (such as `/tmp`).
- When Claude Code is waiting for you or finishes its task, Retouch lets you know with a trackpad haptic, a notice next to the cursor, and the menu bar icon. Click that agent in the menu, or draw A, to bring up the app it runs in. When several are waiting, draw A again to go to the next one. If you haven't gone after 5 minutes, Retouch reminds you once more.

**Sending straight to a running session (experimental).** Start Claude Code as shown below, and what you point at with Point goes straight into that session. Turn it on in Settings to send Ask to that session as well. Claude Code channels are a research preview feature and may change.

```bash
claude --dangerously-load-development-channels server:retouch
```

**Other agents.** Codex CLI, Grok Build (formerly Cursor), and Antigravity CLI also connect with one button in Settings > Agents. Retouch blocks their tool calls while frozen, lets you approve shell commands that match the allow list from the trackpad, and lets you know when they finish. For Codex CLI to work, after connecting you need to mark the Retouch hook as trusted in `/hooks`. Grok Build connects to the desktop app's agent; its terminal app (`grok`) is not covered.

> **Limits.** Retouch is a safety catch that lets a person instantly stop an agent that makes a mistake or misreads the screen. It is not a security boundary that can contain a program running under your user account, with a shell, that is deliberately trying to get around it. Run untrusted agents under a separate macOS user, in a VM, or in a sandbox.

Retouch cannot freeze browser-extension agents, agents in a remote VM, or agents that operate apps directly through the Accessibility API, because they don't go through the input path.

## Gestures

Retouch's classic gestures come from jitouch. Every gesture can be turned on or off, or assigned a different action, in Settings. You can also set them differently for each app.

<p align="center">
  <img src="docs/images/en/settings-trackpad.png" width="720" alt="Trackpad pane in Settings">
</p>

### Trackpad

| Gesture | Default action |
|---|---|
| With one finger resting, tap to its right with another finger | Next tab |
| With one finger resting, tap to its left | Previous tab |
| With the cursor on a link, tap quickly with three fingers | Open link in new tab |
| With your index finger resting, swipe your middle and ring fingers down | Close tab |
| With your index finger resting, swipe your middle and ring fingers up | Reopen closed tab |
| With your middle and ring fingers resting, double-tap with your index finger | Reload |
| Touch down index, middle, ring, and little fingers in that order, then lift them together | Minimize |
| Touch down little, ring, middle, and index fingers in that order, then lift them together | Zoom |
| With the cursor over a window and your index finger resting, swipe your middle finger down | Move and resize window |
| While pressing down with your index finger, swipe your middle and ring fingers down | Quit app (off by default) |
| Tap with four fingers at once | (Unassigned; set your own) |

### Drawing characters

Draw letters or strokes on the trackpad with two fingers, your index and ring fingers. You can draw A through Z, except I and X. These are on by default:

| Draw | Default action |
|---|---|
| A | Go to the waiting agent |
| B | Open default browser |
| F | Open Finder |
| N | New |
| O | Open |
| S | Save |
| T | New tab |
| Stroke up, stroke down | Copy, paste |
| Stroke from bottom left to top right | Maximize window |
| Stroke from top right to bottom left | Unmaximize window |
| Stroke left, stroke right | Move window to left half, right half |

Every character is drawn in one stroke, without lifting your fingers. A downward stroke stands in for I, and a one-stroke X is ✗ (deny). If your handwriting isn't recognized well, go to Settings > Characters, click that character's cell, choose Train…, and draw it a few times the way you usually do. That shape will then be recognized as the character too. Agent symbols like ✓ can be trained as well; shapes too similar to another character aren't accepted.

<details>
<summary><b>Magic Mouse</b></summary>

| Gesture | Default action |
|---|---|
| With your middle finger resting, tap close to it with your index finger | Next tab |
| With your middle finger resting, tap farther away with your index finger | Previous tab |
| With your middle finger resting, bend your index finger slightly and click in the middle | Open link in new tab |
| With your middle finger resting, swipe your index finger left | Close tab |
| With your middle finger resting, swipe your index finger right | Reload |
| With your index finger resting, swipe your middle finger left | Minimize |
| With your index finger resting, swipe your middle finger right | Zoom |
| With the cursor over a window, rest your index and middle fingers on both edges and move | Move window (lift one finger to resize) |
| Swipe up with your index, middle, and ring fingers | Show Desktop |
| Swipe down with your index, middle, and ring fingers | Mission Control |
| With your middle and ring fingers resting, swipe your index finger left and pause before lifting | Move left a space |
| With your middle and ring fingers resting, swipe your index finger right and pause before lifting | Move right a space |

Quick tab switching and selecting the tab under the cursor, both Safari-only, are experimental and off by default.

</details>

## Turning off and uninstalling

- **Turn off classic gestures only.** Turn off Enable Gestures in the menu bar icon's menu. Agent safety keeps working.
- **Turn everything off.** Choose menu bar icon > Quit Retouch (⌘Q). If agent safety is on, confirm by drawing ✓ on the trackpad within 30 seconds. To turn it back on, open the Retouch app.
- **If the menu bar icon isn't visible.** It may be hidden behind the notch or turned off in System Settings > Menu Bar. Open Retouch from the Applications folder to bring up the Settings window, then choose General > Quit Retouch.
- **Uninstall.**
  1. Quit Retouch.
  2. Move Retouch from the Applications folder to the Trash. Its login item goes away too.
  3. Remove Retouch in System Settings > Privacy & Security > Accessibility.
  4. To also delete settings and logs, delete `~/Library/Application Support/Retouch` and `~/Library/Logs/Retouch`.

  If you installed with Homebrew, `brew uninstall --cask retouch` does steps 1 and 2. Add `--zap` to also do step 4.

Retouch makes no network connections. All settings and logs stay on this Mac.

## Building from source

Retouch is built and tested with Swift 6.4 in Xcode 27.

```bash
git clone https://github.com/maesil-9/retouch.git
cd retouch
swift build
swift test
scripts/build-app.sh
```

`scripts/build-app.sh` creates `build/Retouch.app`.

The module layout, recording-based tests, how to run the core safely, and how to build a release are covered in [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Reporting issues and contributing

- Report bugs and suggestions in [Issues](https://github.com/maesil-9/retouch/issues). It helps to include your macOS version, device (built-in trackpad, Magic Trackpad, Magic Mouse), and Retouch version (Settings > General).
- Report security issues privately through the repository's Security tab, not in a public issue.
- Read [CONTRIBUTING.md](CONTRIBUTING.md) before sending a pull request. By submitting code, you agree that it is distributed under GPL-3.0-or-later, the same license as this repository.

## Acknowledgments

- [jitouch](https://github.com/JitouchApp/Jitouch), created by Supasorn Suwajanakorn and Sukolsak Sakshuwong. Retouch's classic gestures come from jitouch. Retouch is not affiliated with the jitouch authors.
- Character recognition is based on the [$P Point-Cloud Recognizer](https://depts.washington.edu/acelab/proj/dollar/pdollar.html) by Vatavu, Anthony, and Wobbrock.

## License

Copyright © 2026 Green Balloon

Distributed under the [GNU General Public License, version 3 or later](LICENSE) (GPL-3.0-or-later). Copyright notices are in [NOTICE](NOTICE).
