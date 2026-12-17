# Pabert configurator

Menu driven setup of sane defaults on a new macOS or Linux machine. Every step
checks first whether it is already done, so it is safe to run again.

## One command

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/RoRoo1977/pabert-configurator/main/pabert-configurator.sh)"
```

Run it as your normal user. It asks for your password (sudo) when needed.
Do not run it as root on macOS (Homebrew refuses root).

Without arguments you get the menu. With arguments it runs one action directly:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/RoRoo1977/pabert-configurator/main/pabert-configurator.sh)" pabert --dry-run defaults
```

| Option | Meaning |
|---|---|
| `defaults` / `docker` / `nightly` / `refresh` | run that action without the menu |
| `--dry-run` | show what would be done, change nothing |
| `--yes`, `-y` | do not ask for confirmation |
| `--no-color` | plain output (also honours `NO_COLOR`) |

## Menu

1. **Default customizations**
   - **Starship** prompt with `configs/starship.toml` -> `~/.config/starship.toml`
   - **fastfetch** shown at logon for every user, same output for everybody.
     The config lives outside any home directory: `/etc/pabert/fastfetch.jsonc`.
     Linux: hook in `/etc/profile.d/pabert-fastfetch.sh`. macOS: block in `/etc/zprofile`.
   - **btop** and **fzf** (fuzzy Ctrl-R history search, Ctrl-T files, Alt-C directories; wired into the shell block)
   - **Autosuggestions from history**: `zsh-autosuggestions` on macOS, [ble.sh](https://github.com/akinomyoga/ble.sh) on Linux (bash)
   - **Shell config**: a managed block in `~/.zshrc` (macOS) or `~/.bashrc` (Linux) with history settings, autosuggestions and the Starship init
   - **System settings**: empty `/etc/motd`, timezone `Europe/Amsterdam`, NTP via `nl.pool.ntp.org`
     (systemd-timesyncd, or chrony when that is what the machine runs; `systemsetup` on macOS)
   - **FiraCode Nerd Font**: installed, and selected in Terminal.app / GNOME Terminal when possible.
     Skipped on headless Linux servers (the font is drawn by the terminal on *your* computer).
2. **Install Docker**: Docker Desktop via Homebrew on macOS; on Linux the official repository (through get.docker.com, or pacman), service enabled, your user added to the `docker` group.
3. **Install nightly update script and schedule** (Linux, apt or dnf + systemd): dockcheck container updates, `apt dist-upgrade` or `dnf upgrade`, silent Pushover message, reboot only if needed, every night at 04:00. Asks for the Pushover keys and stores them in `/etc/nightly-update.env` (chmod 600, never in git).
   The job comes from the public repository [pabert-nightly-update](https://github.com/RoRoo1977/pabert-nightly-update); no token needed.
4. **Check versions**: compares the installed Starship and fastfetch configs with the ones on GitHub, shows the differences and replaces the changed ones after confirmation (old file is backed up). Only files this script installed are touched.

## Self update

When the script runs from a file, it compares its version with the one on GitHub at startup. If a newer one exists it asks to update, replaces itself (the old one is kept as `<script>.pabert-bak`) and restarts with the same arguments. The one-liner is always current, so it skips the check. No network, no problem: the check is silent. Skip it with `PABERT_NO_UPDATE=1`.

## How changes are made

- Homebrew is used on macOS (installed first when missing). apt, dnf or pacman on Linux.
- Files outside the managed markers are never touched. The script owns only the block between
  `# >>> pabert-configurator >>>` and `# <<< pabert-configurator <<<`.
- Before an existing file is changed a backup `<file>.pabert-bak-<timestamp>` is made.
- Output goes to the screen and to `pabert-configurator.log` (next to the script, or in
  `$HOME` when started through the one-liner).

## Repository layout

```
pabert-configurator.sh      the script
configs/starship.toml       pulled to ~/.config/starship.toml
configs/fastfetch.jsonc     pulled to /etc/pabert/fastfetch.jsonc
```

Change a config: edit the file in `configs/`, commit, push, run the script again.
It notices the difference and updates the installed copy (with a backup).

## Testing

`--dry-run` shows every step without changing anything. For development,
`PABERT_LOCAL_DIR=/path/to/checkout` takes the configs from a local copy instead of GitHub,
and `PABERT_BRANCH=<branch>` pulls from another branch.

## Version history

- v20261215.1 - Initial version: menu, default customizations, Docker, nightly update.
- v20261215.2 - FiraCode instead of Arimo; btop, fzf, empty motd, timezone and NTP; nightly-update now comes from the private repo.
- v20261217.1 - AlmaLinux/Rocky/RHEL: EPEL is enabled first (btop, fzf); new option 4 / action `refresh` to pull changed configs from GitHub.
- v20261217.2 - Self update: newer version on GitHub is picked up and the script restarts itself.
- v20261217.3 - chrony without drop-in directory (older RHEL family): the NTP pool goes in a managed block in chrony.conf.
- v20261217.4 - Nightly update also on dnf systems (AlmaLinux/Rocky/RHEL).
- v20261217.5 - nightly-update moved to the public repo `pabert-nightly-update`; the GitHub token is no longer needed.
- v20261217.6 - Menu option 4 renamed to "Check versions".
