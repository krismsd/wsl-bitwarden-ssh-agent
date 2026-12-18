# wsl-bitwarden-ssh-agent

Use the [Bitwarden desktop app's SSH agent](https://bitwarden.com/help/ssh-agent/) from WSL, and get a Windows notification when an SSH signature is waiting for you to unlock the vault.

When the vault is locked, Bitwarden either holds a signature request until you unlock it or refuses it, and in both cases it gives you no visible prompt. Long-running jobs like Ansible just sit there and then fail with `Authentication timeout`. This repo bridges the agent into WSL and watches that traffic:

- **After 3 seconds of waiting**, you get a toast with Bitwarden-blue branding, the name of the key being asked for, a progress bar and an **Open Bitwarden** button. Unlock, and the command carries on.
- **If Bitwarden refuses**, you get a red-striped toast telling you to unlock and re-run.
- **If Bitwarden isn't running**, the relay waits for its pipe and the client never gets its key list, so no signature is ever asked for. After 3 seconds of that you get a grey-striped toast telling you to start Bitwarden. It goes away as soon as the agent answers.
- **As soon as a signature succeeds**, the toast is removed from the screen and from Action Center.

## How it works

```
ssh / ansible ──► ~/.ssh/bitwarden-agent.sock ──► socat ──► bitwarden-agent-watch ──► npiperelay.exe ──► \\.\pipe\openssh-ssh-agent (Bitwarden)
                                                                       │
                                                                       └──► bitwarden-agent-toast ──► powershell.exe (WinRT toast)
```

- **`systemd/bitwarden-ssh-agent.service`** is a systemd user service. Its socat process listens on the Unix socket and starts the watcher once per connection.
- **`bin/bitwarden-agent-watch`** (Python, standard library only) passes bytes through unchanged. It only reads the agent protocol framing, to spot sign requests:
  - It learns key names from the identities list the client asks for first.
  - It starts a timer for each request, and shows a toast if no answer arrives before the timer fires: "unlock" for a sign request, "start Bitwarden" for anything else (normally the key list).
  - It toasts when the reply is `SSH_AGENT_FAILURE`.
  - It clears the toast when the reply is a signature, and clears a "start Bitwarden" toast on any reply.
- **`bin/bitwarden-agent-toast`** builds the toast XML and runs it through Windows PowerShell 5.1, so nothing needs installing on Windows.
  - Every toast shares one tag, so a new one replaces the old instead of stacking.
  - A stamp file in `$XDG_RUNTIME_DIR` stops a playbook from producing one toast per connection. While a toast is showing, repeats are held back for 60 seconds. Clearing the toast resets that limit.
- **`assets/make-assets.py`** reads Bitwarden's own icon and white wordmark from the local install's `app.asar` and renders the three banners. A toast can't set a background colour, so the blue comes from a hero image. No Bitwarden artwork ships with this repo.

## Requirements

- WSL 2 with systemd (`[boot] systemd=true` in `/etc/wsl.conf`), and linger enabled for your user (`sudo loginctl enable-linger $USER`). Without linger, your systemd user services only start when a login session registers, and after a WSL restart that doesn't always happen, so the agent silently stays down.
- Bitwarden desktop for Windows, with **Settings → SSH agent** turned on.
- [npiperelay](https://github.com/albertony/npiperelay) on Windows: `winget install albertony.npiperelay`.
- In WSL: `sudo apt install socat python3 python3-pil`. Pillow is only used to draw the banners; without it, toasts appear without one.

## Install

```bash
./install.sh
```

The installer:
- finds `%LOCALAPPDATA%`, `npiperelay.exe` and the Bitwarden install from Windows
- builds the toast images in `%LOCALAPPDATA%\bitwarden-agent-watch`
- copies the scripts to `~/.local/bin`
- writes `~/.config/wsl-bitwarden-ssh-agent/env`
- installs and starts the service
- checks that the agent lists your keys

Then point your shell at the socket, if the installer says it isn't set yet:

```bash
export SSH_AUTH_SOCK="$HOME/.ssh/bitwarden-agent.sock"
```

Re-run `./install.sh` after pulling changes, or after a Bitwarden update to refresh the images. `./install.sh --uninstall` removes everything it installed, except the `SSH_AUTH_SOCK` line in your shell config.

## Configuration

Add these to `~/.config/wsl-bitwarden-ssh-agent/env` (they override the service's defaults), then run `systemctl --user restart bitwarden-ssh-agent`:

| Variable | Default | Meaning |
|---|---|---|
| `BW_AGENT_NOTIFY_AFTER` | `3` | Seconds a request may wait before the toast |
| `BW_AGENT_NOTIFY_COOLDOWN` | `60` | Minimum seconds between repeat toasts while one is showing |

The installer rewrites this file, so re-add any overrides after re-running it.

## Testing

```bash
tests/test-watch.sh   # fake agent + stubbed toast; no Windows or Bitwarden needed
bitwarden-agent-toast waiting "my key"; sleep 5; bitwarden-agent-toast clear   # see the real toast
```

For an end-to-end check, lock Bitwarden and run `ssh` to a host that uses one of its keys. The toast should appear after about 3 seconds and disappear once you unlock.

## Troubleshooting

- **`agent refused operation` or `Authentication timeout`:** the vault is locked. Unlock Bitwarden and re-run.
- **`Error connecting to agent: No such file or directory`** (the socket is missing) **and `systemctl --user` says `Failed to connect to bus`:** your user manager isn't running, usually after a WSL restart without linger. Run `sudo loginctl enable-linger $USER`; the service then starts straight away and after every restart.
- **`ssh` hangs, with a "Start Bitwarden" toast:** Bitwarden isn't running, so the relay is waiting for its pipe. Start it and the command carries on.
- **`communication with agent failed`:** Bitwarden isn't running, or its SSH agent is turned off. Check `journalctl --user -u bitwarden-ssh-agent`.
- **No toast:** check Windows notification settings for *Windows PowerShell*, and Focus Assist / Do Not Disturb.
- **Git:** this doesn't need to be your Git transport. If GitHub is set up over HTTPS with `gh`, Git works even while the vault is locked.

## License

MIT. See [LICENSE](LICENSE). Bitwarden is a trademark of Bitwarden, Inc.; this project is not affiliated with it, and its images are built from your own Bitwarden install rather than shipped here.
