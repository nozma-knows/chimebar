# Chimebar

Monitor T3 Code, Claude Code and Codex from your Mac menu bar. Connect Gemini CLI, OpenCode, Copilot CLI and Cursor (preview) in Settings. See which sessions are working, which need a reply and which just finished. Click a session to reopen it or see the available ways to continue.

**[Download Chimebar for Mac](https://github.com/Milbo-LLC/chimebar/releases/download/v1.3.0/Chimebar-1.3.0-Installer.dmg)** · [All releases](https://github.com/Milbo-LLC/chimebar/releases) · [Setup guide](https://chimebar.com/setup.html)

Open the signed and notarized disk image, drag Chimebar into Applications and open it from there. Look for the three bars in the menu bar. Requires macOS 14 or later on Apple silicon or Intel.

The Mac app and Linux collector are open source under [Apache 2.0](LICENSE). Local monitoring is free and needs no account. Optional encrypted sync is free during the beta, with room for 25 groups. No card or subscription is required.

<img src="docs/dashboard.png" width="392" alt="Chimebar with demo sessions grouped by machine and status">

**Upgrading from AgentPulse?** Quit AgentPulse before opening Chimebar. The apps share the same identity, settings and pairing files. Keep only one copy enabled at login. Existing Linux collectors can stay connected.

## Build and try it

You need macOS 14 or later, Xcode with command-line tools, Python 3 and Node.js 22.23.3 on the 22.x line or Node.js 24+. The build resolves [Sparkle](https://github.com/sparkle-project/Sparkle) and packages the collector with [ws](https://github.com/websockets/ws) from the lockfiles.

```sh
./scripts/build.sh
open -g dist/Chimebar.app
```

This produces a locally signed universal app. Quit any existing copy before replacing it. Local builds use manual updates. For a preview with sample data, quit the live app and run `open -g dist/Chimebar.app --args --demo`. Demo mode skips account connection, agent discovery, external navigation and alerts.

1. Open Chimebar. If a session is already visible, choose **Open Dashboard** to jump straight in. Otherwise, try the example. Watch the three counts change as a task runs, requests input and finishes. The example stays in the guide.
2. Choose **Check My Apps** to review local tools, or **More agents** inside Sources to connect an optional tool. Start a task in any one supported tool. Keep the automatic layout or choose a different style under **Settings → General**. Preview a sound with the play button. To test a banner, turn on an alert, allow notifications and select **Send test**. Local monitoring needs no sign-in.
3. Click the menu bar logo to see the dashboard. Right-click for settings. Use **Display** to stack groups such as machine, project and status. The checkmark counts unseen completions from the last 15 minutes. Open a completed thread or right-click its row and choose **Mark as Seen** to clear that finish on this Mac. New turns on the same thread still appear.
4. Click a session to return to it. Support varies by provider. A remote link still requires access to the original workspace.

## More agents in v1.1

In the packaged Direct app, go to **Settings → Sources → More agents**. Click **Connect** beside Cursor, Gemini CLI, OpenCode or GitHub Copilot CLI. Restart the agent and submit a new task. **Disconnect** removes Chimebar’s hook. This requires Node.js 22 or later in a standard Homebrew, macOS installer or `~/.local/bin` location.

Hooks record status, IDs, project names and timing. Incoming events can contain messages, which the helper discards. An installed hook continues recording locally when the app is closed. Review [event coverage, privacy, VM setup and removal](collector/README.md#optional-agents-in-v050). On paired machines, install the hook where the agent runs and update the viewing Mac to v1.1.

Click **Resume…** on a finished Gemini, Copilot or OpenCode session to review and copy a command for the original project on the originating machine. Chimebar never runs it automatically. Cursor and active sessions show details and a copyable ID.

## Mac App Store edition

The sandboxed edition uses a separate app identity, settings and login. It never launches a command-line agent. Choose each provider’s folder in Settings and grant read-only access. Use Shift–Command–G in the picker for a hidden folder.

| Source | Folder | What Chimebar reads |
| --- | --- | --- |
| T3 Code | `~/.t3/userdata` | Local project, thread and run state |
| Codex | `~/.codex` | Turn metadata |
| Claude Code | `~/.claude/sessions` | Session registrations with an explicit status |
| Optional agents | `~/.local/share/chimebar/events` | Shared folder for status files from separately installed hooks |

For optional agents in the sandboxed edition, [install the helper separately](collector/README.md#optional-agents-in-v050), then use **Sources → More agents → Choose Events Folder**. Disconnecting the folder ends read access. Use the helper to remove the hooks.

Disconnect a source to forget the grant. Run one edition at a time to avoid duplicate notifications. Terminal actions are copy-only, the VM installer is omitted and updates come through Apple. The Store edition uses StoreKit for subscriptions. Both editions can monitor local sessions without signing in.

```sh
./scripts/build-store.sh --local
dist/store-local/Chimebar.app/Contents/MacOS/Chimebar --demo --smoke-test
dist/store-local/Chimebar.app/Contents/MacOS/Chimebar --smoke-test
```

A local signature can test the sandbox and UI. Store distribution requires a matching provisioning profile, application and installer certificates. The packaging script does not upload anything.

## Dashboard and alerts

The mark in the menu bar, overlay and dashboard follows the combined activity on all connected machines. The waveform moves continuously while any session is running. Input requests and failures show a bell. If another session is running, the bell turns into a moving waveform that stays amber on the dashboard and pill until the request or failure clears. When only recent results remain, a successful completion shows a checkmark. Otherwise the mark returns to three chimes. Animation pauses when displays sleep or Reduce Motion is enabled. The menu bar stays monochrome.

In **Settings → Connections → Saved chats**, paste a private ChatGPT or Claude Code link and give it a name. Press Return in the URL field to move to the name, then Return again to save. The **Paste** button reads the clipboard only when clicked. Sharing starts off.

Click the dashboard gear to open **Settings → Notifications**. Both alerts start off. **Needs attention** plays Chime for input requests and failed runs. **Completed** plays the softer Bloom chime when a run finishes. Use the switch to enable each alert. Use the sound menu to change its tone, choose the macOS default or select **Silent** to keep banners without audio. Earlier mutes are preserved.

Press the play button to hear a sound locally, even when the alert is off. **Choose Audio File…** accepts a mono or stereo WAV or AIFF shorter than 30 seconds. Chimebar saves a PCM copy in this Mac’s `~/Library/Sounds` until you change the tone. The original stays untouched. Sound choices and files stay on this Mac.

Click an input, failure or completion notification to open its thread, just like clicking the session in the dashboard. Sessions without a direct link show available details or connection options. Chimebar keeps up to 128 one-way thread fingerprints locally for up to 24 hours so a click can find the same session after a restart. The session still needs to be available. Test notifications open notification settings.

**Private** hides session, machine and project names. **Detailed** includes them. Selecting the style changes the example and future completion banners. The first time you enable an alert, choose **Allow** in the macOS prompt. If notifications are blocked, enabling an alert opens Chimebar’s system settings. You can also click **Open Settings**. Turn on **Allow Notifications** under **Notifications → Chimebar** and return to the app. Your selections are saved. Use **Send test** to check delivery with the selected sound for each enabled alert. Chimebar copies each built-in chime to `~/Library/Sounds` on first use so macOS can play it. If alerts stay silent, check sounds and Focus. To hear only requests and failures, leave completion banners off or disable their sound. Click **Dashboard** in the sidebar to return.

## What's included

This repository contains the Mac app, local monitoring, dashboard, alerts, portable collector and client-side sync and account code. Local monitoring works without an account. The optional Chimebar hosted service handles sign-in, device approval, encrypted activity delivery and subscription access. Its server implementation and deployment tools are maintained separately. To use the current sync beta from source, build with `AGENTPULSE_CHANNEL=production ./scripts/build.sh` and follow [setup on your Mac](https://chimebar.com/setup.html). Without that flag, local builds use the earlier service, which only accepts new devices for existing groups. Existing pairings stay on their original service. Keep an approved Mac connected to the earlier service until you are ready to move all your devices. Removing its last Mac closes that group.

| Source | What Chimebar checks |
| --- | --- |
| T3 Code | Project and thread status from the CLI, plus the local index for run clocks, discovery and deduplication |
| Claude Code | Active CLI sessions reported by `claude agents --json --all` |
| Codex | Local thread and turn metadata in compatible SQLite indexes |

Chimebar watches for session metadata changes on each machine. A new T3 run can appear before its link is ready. Full checks every four to eight seconds on Mac and six to twelve seconds on the VM cover missed events. Update the machine running the agent to get faster detection.

The app does not query chat message tables. CLI output and session titles can contain private information. Timing and state depend on available metadata. A sleeping machine or a short turn between polls can leave gaps.

## Add or manage a Linux workspace

Open **Settings → Machines** and sign in to sync. Use **Copy Setup Link** to get Chimebar on another Mac. Sign in there with the same account, compare the codes and approve the request from a trusted Mac. **Set Up Access** configures how to reopen remote sessions separately.

For Linux, choose **Add or Manage VM** in Direct on a Mac with working SSH access. Select a saved host or paste a simple command like `ssh user@host`. Check the connection, install the background helper and pair the workspace. Once approved, use **Check Agents** to add or remove individual optional hooks on that VM. Restart the affected tool. Disconnect hooks before removing the helper if you want to remove both. Autostart is optional. See the [collector guide](collector/README.md) for manual setup, removal and Linux requirements.

The collector can check sources locally with `node chimebar.mjs check`. Cross-machine monitoring needs a paired account. Chimebar sends encrypted activity metadata, including session titles, projects, identifiers and status. The service sees device names, account and connection metadata. Approve only requests you initiated and compare both fingerprints. Keep pairing files and account credentials private.

## Test and package

```sh
swift test
(cd collector && npm ci --ignore-scripts && npm test)
dist/Chimebar.app/Contents/MacOS/Chimebar --demo --smoke-test
./scripts/build-dmg.sh
./scripts/verify-dmg.sh
```

The disk image scripts require Python 3.9+ and install packaging tools in an isolated virtual environment. The app is ad hoc signed for development. Tests with the hosted service and Apple distribution credentials run separately.

See [Contributing](CONTRIBUTING.md) for guidance on adding a provider or reporting a bug.

## License

The Chimebar Mac app and portable collector are licensed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE) for attribution. The hosted service and its server implementation are separate. Third-party components retain their own licenses.

## Display modes in 1.3.0

In **Settings → General**, choose **Follow main display** or select a screen. Chimebar shows one overlay and remembers each display’s style. If a selected display disconnects, Chimebar uses the main screen until it reconnects.

- **Docked** (default) attaches to the top center of the screen. On a MacBook with a notch, the counts sit on either side of the camera. Flat displays use a compact bar with no gap. Hover to peek or click to pin the dashboard.
- **Floating pill** lets you drag the overlay anywhere. Chimebar remembers its position.
- **Menu bar only** hides the overlay. Click the menu bar item to open the dashboard.

When the notch shows counts, the separate menu bar shortcut shows only the Chimebar icon. The full counts return when the notch overlay hides. On flat screens, Chimebar temporarily uses a floating pill if the display is narrow or its own status item is too close to the center. Chimebar cannot detect every app’s menu layout. To reach a covered item, hold Option as you move onto the bar or right-click and choose **Reveal Menu Bar for 10 Seconds**. Click the menu bar icon to reopen sooner.

Existing floating positions and menu bar preferences are preserved. Choose **Docked** to restore the default on the selected display.

## Test onboarding with Chimebar Dev

Run these commands from the project root with Xcode installed. Quit just the Dev copy before rebuilding it.

```sh
./scripts/build.sh --dev
open "dist/dev/Chimebar Dev.app"
```

To try Docked with sample sessions, quit Dev and run `open "dist/dev/Chimebar Dev.app" --args --preview-docked`. For the camera layout, quit Dev and change the last argument to `--preview-notch`. On a flat screen the simulator places a camera gap at the physical top edge. You can also toggle **Notch** in the Dev toolbar and choose **Load Example Data**, then close Settings. Use **Simulate Notch** in the Dev right-click menu to turn simulation off.

The **Dev** menu bar item can run alongside Chimebar. Use the toolbar in Getting Started or Settings, or right-click Dev. **Empty** shows the app with no sources. **Load Example Data** adds sample sessions across two Macs. **Use Real Agents** monitors local tools until you change modes. Only **Reset & Restart** clears Dev preferences and imported sounds and opens the first step again. It asks before clearing anything.

Dev uses its own bundle ID and storage. Sign-in, sync, updates and session launches are disabled. Login items, hook changes and notifications are simulated. Sound previews are audible. Use the signed release on a clean Mac to check installer, permissions and cloud behavior.

With Dev built, run `./scripts/test-dev.sh` to run the macOS UI test in a separate disposable copy. Add `--with-t3` to include real detection on a Mac with at least one local T3 project. Xcode may ask for UI testing permission. Leave the desktop free while the test runs.
