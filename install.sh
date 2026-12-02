#!/usr/bin/env bash
# Install (or update) the Bitwarden SSH agent bridge for WSL.  ./install.sh [--uninstall]
#
# Re-run after pulling changes or updating Bitwarden (to refresh the toast images).
set -euo pipefail

repo=$(cd "$(dirname "$0")" && pwd)
bin=$HOME/.local/bin
unit_dir=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
config_dir=${XDG_CONFIG_HOME:-$HOME/.config}/wsl-bitwarden-ssh-agent
unit=bitwarden-ssh-agent.service
scripts=(bitwarden-agent-watch bitwarden-agent-toast)
powershell=/mnt/c/WINDOWS/System32/WindowsPowerShell/v1.0/powershell.exe

say() { printf '\033[1m==>\033[0m %s\n' "$*"; }
die() { printf '\033[31merror:\033[0m %s\n' "$*" >&2; exit 1; }

if [[ ${1:-} == --uninstall ]]; then
  say "Stopping and removing $unit"
  systemctl --user disable --now "$unit" 2>/dev/null || true
  rm -f "$unit_dir/$unit" "$HOME/.ssh/bitwarden-agent.sock"
  systemctl --user daemon-reload
  for s in "${scripts[@]}"; do rm -f "$bin/$s"; done
  if [[ -r $config_dir/env ]]; then
    # shellcheck source=/dev/null
    . "$config_dir/env"
    [[ -n ${BW_AGENT_ASSETS_DIR:-} ]] && rm -rf "$BW_AGENT_ASSETS_DIR"
  fi
  rm -rf "$config_dir"
  say "Done. Remove the SSH_AUTH_SOCK line from your shell rc yourself."
  exit 0
fi

# --- Prerequisites ------------------------------------------------------------
grep -qi microsoft /proc/version || die "this is for WSL"
[[ -x $powershell ]] || die "Windows PowerShell not found at $powershell"
systemctl --user show-environment >/dev/null 2>&1 \
  || die "systemd user session not running (set [boot] systemd=true in /etc/wsl.conf)"
# Without linger, the user manager (and so this service) only starts when a login
# session registers, which WSL doesn't always do after a restart.
[[ $(loginctl show-user "$USER" -p Linger --value 2>/dev/null) == yes ]] \
  || say "Linger is off: the agent may not come back after WSL restarts. Fix: sudo loginctl enable-linger $USER"
missing=()
for cmd in socat python3 iconv base64 wslpath; do command -v "$cmd" >/dev/null || missing+=("$cmd"); done
((${#missing[@]} == 0)) || die "missing commands: ${missing[*]} (e.g. sudo apt install socat python3)"
python3 -c 'import PIL' 2>/dev/null || say "Pillow not installed (sudo apt install python3-pil): toasts will have no banner"

# --- Windows side: one PowerShell call for every path we need -------------------
say "Looking up Windows paths"
mapfile -t win < <(cd /mnt/c && "$powershell" -NoProfile -NonInteractive -Command '
  [Environment]::GetFolderPath("LocalApplicationData")
  $env:WINDIR
  $bw = @("$env:ProgramFiles\Bitwarden\resources\app.asar",
          "$env:LOCALAPPDATA\Programs\Bitwarden\resources\app.asar") | Where-Object { Test-Path $_ } | Select-Object -First 1
  "$bw"
  $npr = Get-Command npiperelay.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
  if (-not $npr) { $npr = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages\albertony.npiperelay_*\npiperelay.exe" -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName }
  "$npr"
  (Get-Process Bitwarden -ErrorAction SilentlyContinue | Measure-Object).Count
' 2>/dev/null | tr -d '\r')
local_appdata=${win[0]:-}; windir=${win[1]:-}; asar_win=${win[2]:-}; npr_win=${win[3]:-}; bw_running=${win[4]:-0}

[[ -n $local_appdata ]] || die "couldn't read %LOCALAPPDATA% from Windows"
[[ -n $npr_win ]] || die "npiperelay.exe not found: run 'winget install albertony.npiperelay' in Windows, then re-run"
npiperelay=$(wslpath -u "$npr_win")
((bw_running > 0)) || say "Bitwarden desktop isn't running: start it and enable Settings > SSH agent"

# --- Toast images ------------------------------------------------------------------
assets_win="$local_appdata\\bitwarden-agent-watch"
assets_dir=$(wslpath -u "$assets_win")
assets_uri="file:///${assets_win//\\//}"
mkdir -p "$assets_dir"
if [[ -n $asar_win ]]; then
  say "Building toast images in $assets_win"
  font=$(wslpath -u "$windir")/Fonts/segoeuib.ttf
  [[ -r $font ]] || font=''
  python3 -I "$repo/assets/make-assets.py" "$(wslpath -u "$asar_win")" "$assets_dir" ${font:+"$font"}
else
  say "Bitwarden install not found: toasts will have no images"
fi

# --- Install -------------------------------------------------------------------------
say "Installing scripts to $bin"
mkdir -p "$bin" "$unit_dir" "$config_dir" "$HOME/.ssh"
for s in "${scripts[@]}"; do install -m 755 "$repo/bin/$s" "$bin/$s"; done

say "Writing $config_dir/env"
cat > "$config_dir/env" <<EOF
# Written by $repo/install.sh. Re-run it rather than editing paths here;
# timings (BW_AGENT_NOTIFY_AFTER, BW_AGENT_NOTIFY_COOLDOWN) may be overridden below.
NPIPERELAY=$npiperelay
BW_AGENT_ASSETS=$assets_uri
BW_AGENT_ASSETS_DIR=$assets_dir
EOF

say "Installing and (re)starting $unit"
install -m 644 "$repo/systemd/$unit" "$unit_dir/$unit"
systemctl --user daemon-reload
systemctl --user enable "$unit" >/dev/null 2>&1
systemctl --user restart "$unit"
sleep 1
systemctl --user is-active --quiet "$unit" || die "$unit failed to start: journalctl --user -u $unit"

# --- Check ---------------------------------------------------------------------------
sock=$HOME/.ssh/bitwarden-agent.sock
if keys=$(SSH_AUTH_SOCK=$sock timeout 10 ssh-add -l 2>&1); then
  say "Agent reachable. Keys:"; printf '    %s\n' "$keys"
else
  say "Agent not answering yet ($keys). Is Bitwarden running with the SSH agent enabled?"
fi

line='export SSH_AUTH_SOCK="$HOME/.ssh/bitwarden-agent.sock"'
grep -qsF "$line" "$HOME/.bashrc" "$HOME/.zshrc" "$HOME/.profile" \
  || say "Add this to your shell rc:  $line"
