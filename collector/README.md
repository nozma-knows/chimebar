# Chimebar collector

The former `agentpulse.mjs` command remains supported. The collector keeps its original storage directory, socket and startup hooks. Use `chimebar.mjs` with version 0.4.3 or later.

Send local T3 Code, Claude Code and Codex status to your approved Macs. Run this as the same ordinary user as your agents, with Node.js 22.23.3 (22.x) or Node.js 24 or later. The release ZIP includes its WebSocket dependency. From a source checkout, first run `npm ci --omit=dev --ignore-scripts` in this directory.

Version 0.5.0 watches T3 and Codex database changes and Claude session registrations. When the local index identifies a fresh top-level T3 run, the collector can send it while the CLI confirms the link. Filesystems without watch support still get a full check every six seconds while busy or twelve seconds when idle.

## Optional agents in v0.5.0

Install a hook on the machine that actually runs the agent. From the collector directory, choose one of `cursor`, `gemini`, `opencode` or `copilot`. Use the default per-user config locations on macOS or Linux. For example, to connect Gemini CLI, restart it after running these commands.

```sh
node hooks.mjs install gemini
node hooks.mjs status
```

Start a new task and run `node chimebar.mjs check` on Linux. With sync enabled, use a v1.1 or newer Mac to see these sessions. Earlier Macs still receive the original three sources. To disconnect, run `node hooks.mjs remove gemini` and restart Gemini CLI. Removing the collector or closing Chimebar doesn't remove hooks. You can also run the same removal command using `node ~/.local/share/chimebar/hooks.mjs remove gemini`.

| Integration | Default configuration | Observed events |
| --- | --- | --- |
| [Cursor](https://cursor.com/docs/agent/hooks) | `~/.cursor/hooks.json` | Prompt submitted and stop with completed, error or aborted status |
| [Gemini CLI](https://geminicli.com/docs/hooks/reference/) | `~/.gemini/settings.json` | Turn start and finish, tool permission requests, tool return and session end |
| [OpenCode](https://opencode.ai/docs/plugins/) | `~/.config/opencode/plugins/chimebar.js` | Busy, idle, errors, questions and permission requests |
| [GitHub Copilot CLI](https://docs.github.com/en/copilot/reference/hooks-reference) | `~/.copilot/hooks/chimebar.json` | Prompt submitted, agent stop and session end |

Hooks are optional. The installer merges supported JSON and leaves unrelated settings in place. It refuses malformed JSON, symlinked config files and conflicting plugins. JSON formatting may change. Custom config roots and tools with hooks disabled are unsupported. Reconnect if you move Node. A running process can cache hooks until it restarts.

Some tools include prompts, responses and tool input in hook payloads. The helper processes these in memory, never logs them and only writes session identifiers, project basename, source, phase and timing. It never approves actions or sends network requests. While installed it can write even if Chimebar is closed. Each session has one private status file under `~/.local/share/chimebar/events`. The helper prunes files older than six hours when a new session appears. Finished rows disappear after 15 minutes and active rows expire after six hours without events. Interrupted processes and missing events can leave status incomplete. Only approved sync peers receive these summaries, through the normal encrypted channel.

## Install from a Mac

Chimebar v1.1.0 includes collector v0.5.0. From a signed-in Mac with existing SSH access, use **Manage Machines… → Add or Manage VM…**. The [in-app guide](../README.md#add-or-manage-a-linux-workspace) describes checks, approval, updates and removal. Managed releases live under `~/.agentpulse/releases/`. The same commands below work from the managed version directory. Use the manual path if your SSH setup requires interactive login.

## Connect a Linux VM

1. Sign in on at least one Mac running Chimebar. Keep it available for approval.
2. Copy the collector ZIP to a trusted VM and unzip it. Open a terminal in the extracted directory.

```sh
node --version
node chimebar.mjs check
node chimebar.mjs login "Linux VM"
```

3. Open the URL printed by the collector on a trusted device. Sign in to the same account, choose **Get one-time code** and paste the result only into the original terminal within two minutes. Keep the URL, code and configuration private.
4. Right-click the Mac’s Chimebar icon and choose **Review Device Request…**. Compare the eight characters on both devices. Approve only your matching request within ten minutes.
5. Run `node chimebar.mjs background`. You can disconnect SSH once the command returns. No inbound port is needed for monitoring. The machine needs outbound HTTPS and WebSocket access to the configured Chimebar account Worker.

For foreground monitoring on macOS, Linux or Windows PowerShell, use `node chimebar.mjs start` and keep the terminal open. Background controls are Linux-only. Use native executables on PATH for Windows. The collector has been tested on Linux ARM64 and Apple silicon macOS. Windows has not been tested. A separate Linux distribution inside WSL needs its own collector if your agents run there.

## Run without an open SSH session

On Linux, use these commands in the extracted folder as your paired user.

```sh
node chimebar.mjs background
node chimebar.mjs status
node chimebar.mjs stop
```

The background process runs independently of the SSH terminal. Running `background` again checks the existing process. `status` reports the process ID, connection state and local source counts. **Connecting** means the process is up but the relay is not connected yet. **Connected** with zero sessions means the collector is online and currently sees no recent or active sessions. If a host terminates all processes at logout, use its service manager instead.

Stopping the workspace or rebooting ends the process. Run `background` again after the workspace starts, or opt in to automatic startup below. The `background` command alone leaves startup settings untouched. The control socket at `~/.agentpulse/collector.sock` is private to your user.

## Automatic startup on Coder

On a paired Linux workspace, run `node chimebar.mjs enable` in the extracted folder. The SSH installer built with `--autostart` does this for you. Keep the folder in persistent storage. This uses the paired user’s home directory, Bash, Linux procfs and the Node executable found during setup. No administrator access is needed.

- The installer adds a marked block to `~/personalize`. If the [workspace template supports this hook](https://coder.com/docs/workspaces/workspace-dotfiles#personalize-script), Coder launches the collector at workspace startup, even without SSH.
- A second marked block in `~/.bashrc` covers templates without that hook. Monitoring then starts when a shell first reads that file. A headless tool can bypass Bash. If you need monitoring before any shell opens, ask your template administrator to enable the personalize module or run the following in a [Coder startup script](https://coder.com/docs/templates/extending-templates#run-scripts-on-workspace-lifecycle-events) as the workspace user.

```sh
if [ -x "$HOME/.agentpulse/startup.sh" ]; then
  "$HOME/.agentpulse/startup.sh" coder || true
fi
```

Run `node chimebar.mjs status` after a restart. **Coder startup** means the startup command ran. **Bash fallback** means a shell launched it. **Manual start** is expected immediately after installation. The connection state is separate. The collector does not wake a stopped VM or keep it running. Both the pairing and installed folder must survive restarts.

`stop` pauses publishing until the next workspace start or an explicit `background`. `disable` removes the startup blocks and launcher, leaving a running collector alone. Use both to turn off monitoring without losing your pairing. The SSH installer accepts the same commands, with `start` for background mode. On upgrade, run `enable` in the new directory to update the launcher. Use only one startup mechanism per account.

The installer skips linked or unsafe files and reports any hooks it cannot install. It preserves text outside its blocks and skips manually edited blocks on removal. If your template replaces dotfiles, re-enable startup after restoring them.

## T3 environments on a VM

Selecting a VM in T3 on a Mac runs the work on that VM. Use the same VM account as the T3 server. The collector checks `T3CODE_HOME` (default `~/.t3`) and reads the local T3 index. For desktop-managed SSH it uses the installed runtime that matches the active server version under `runtime/versions`, then falls back to `bin/t3` or the CLI on PATH. It never launches a server or runs the SSH bootstrap script.

Run `node chimebar.mjs check` while a thread is working. The local **T3 Code** line reports the CLI source, project coverage and session count. An index error means this account cannot read the expected T3 metadata. **CLI not found** means the index exists but the CLI is missing. If projects load and the count is zero, check which T3 environment owns the run. Opening an environment without running an agent does not add a session. Diagnostics stay in the terminal.

To update, stop the old foreground collector with Ctrl+C or use `node chimebar.mjs stop` for a background collector. Extract the new ZIP into a separate directory and run `node chimebar.mjs background` there on Linux. Keep the same VM user. Existing approval is reused from `~/.agentpulse/collector.json`. Do not log out or start a second copy.

## Stop or disconnect

Use `node chimebar.mjs stop` on Linux or Ctrl+C in a foreground terminal. Stopping keeps your pairing. Devices disappear from other dashboards after about 150 seconds without an update. Run `node chimebar.mjs logout` to revoke this collector and delete its local credentials. If you lose the VM, use **Account & Devices… → Remove** on a Mac. Signing out the last approved Mac also revokes collectors.

For automatic restarts on Linux systems with systemd, stop any detached instance first and run one foreground instance under the user service manager. An example systemd user unit is included. Edit both paths in the unit first, including the location of the Node executable. Copy it to `~/.config/systemd/user/agentpulse.service`, run `systemctl --user daemon-reload` and `systemctl --user enable --now agentpulse.service`. To undo, run `systemctl --user disable --now agentpulse.service`, remove only that unit and reload the user manager. No service is installed automatically.

## Limits and privacy

- The check command reads only local activity and prints counts and available sources. No chat history is imported. Existing CLI output can contain extra fields, which the collector discards. T3 needs its running server, local projection and CLI. Claude needs `claude agents --json --all`. Codex needs compatible local SQLite indexes. Missing or incompatible sources are omitted. An empty check can mean the agents run under another user or on another host.
- The collector publishes up to 100 active and recently finished sessions. Encrypted data includes labels, project names, IDs, source, status, timing and validated T3 environment IDs. A device name and registration metadata are visible to the account service. Time-based expiry needs a reasonably accurate host clock.
- The Worker restricts collectors to publishing, checking their own enrollment and removing themselves. They receive a group encryption key. Use only trusted machines and protect `~/.agentpulse/collector.json` as a password. Unix permissions are restricted to the current user. On Windows use a private profile with appropriate ACLs. Revocation blocks future connections and does not rotate the group key.
- The collector never runs remote commands. To continue work, set up T3 Connect, Claude Remote Control, a trusted SSH route to Codex, or a private Screen Sharing connection separately. The collector does not install or configure those tools.

Run `npm test` for offline fixtures, detached lifecycle and reversible startup tests on Unix and an authenticated loopback WebSocket test.

## License

The collector is licensed under Apache-2.0. The source repository and distribution ZIP include LICENSE and NOTICE. The bundled ws dependency retains its own license.
