#!/usr/bin/env bash
#==============================================================================
# Script      : pabert-configurator.sh  ("Pabert configurator")
# Author      : Pabert
# Date        : 2026-12-17
# Description : Menu driven setup of sane defaults on new macOS / Linux machines.
#                 1. Default customizations: Starship prompt, fastfetch at logon
#                    (system wide, same for every user), btop, fzf, autosuggestions
#                    from history, FiraCode Nerd Font, empty /etc/motd, timezone
#                    Europe/Amsterdam and NTP via nl.pool.ntp.org.
#                 2. Install Docker.
#                 3. Install the nightly update script and its schedule (Linux).
#                 4. Refresh the installed configs from GitHub when they changed.
#               Every step checks first whether it is already done, so the
#               script can safely be run again and again (idempotent).
# Usage       : bash pabert-configurator.sh [options] [defaults|docker|nightly]
#               One-liner:
#               bash -c "$(curl -fsSL https://raw.githubusercontent.com/RoRoo1977/pabert-configurator/main/pabert-configurator.sh)"
#               Options: --dry-run  --yes  --no-color  --version  --help
# Log         : pabert-configurator.log (next to the script, or in $HOME when
#               started through the one-liner). Screen output is mirrored to it.
#
# Version history
# v20261215.1 - Initial version: menu, default customizations, Docker, nightly update.
# v20261215.2 - FiraCode instead of Arimo; added btop, fzf, empty /etc/motd, timezone and NTP;
#               nightly-update is now fetched from the private repo (needs a GitHub token)
#               instead of a public copy.
# v20261217.1 - AlmaLinux/Rocky/RHEL: enable EPEL first (btop, fzf); new menu option 4 and
#               action "refresh": compares installed Starship/fastfetch configs with GitHub.
# v20261217.2 - Self update: when run from a file, checks GitHub for a newer version, replaces itself
#               and restarts (PABERT_NO_UPDATE=1 to skip).
# v20261217.3 - chrony without drop-in directory (AlmaLinux 8): managed pool block in chrony.conf.
# v20261217.4 - Nightly update also on dnf systems (AlmaLinux/Rocky/RHEL); author field now "Pabert".
#==============================================================================

# Compatible with bash 3.2 (the bash that ships with macOS): no associative
# arrays, no mapfile, no ${var,,}. Deliberately NOT using "set -e": every step
# handles its own errors so one failure does not abort the whole run.
set -u
set -o pipefail

#------------------------------------------------------------------------------
# 1. Constants and settings
#------------------------------------------------------------------------------
SCRIPT_NAME="pabert-configurator"
DISPLAY_NAME="Pabert configurator"
VERSION="v20261217.4"

# Where the configs and the nightly-update files are pulled from.
# PABERT_BRANCH / PABERT_RAW_BASE can be set to test a branch or a fork.
REPO_OWNER="RoRoo1977"
REPO_NAME="pabert-configurator"
REPO_BRANCH="${PABERT_BRANCH:-main}"
RAW_BASE="${PABERT_RAW_BASE:-https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}}"
# Handy while developing: take configs from a local checkout instead of GitHub.
LOCAL_SRC="${PABERT_LOCAL_DIR:-}"

# System wide location (outside any user's home) for settings every user shares.
SYS_DIR="/etc/pabert"
FETCH_CONF_SYS="${SYS_DIR}/fastfetch.jsonc"
FETCH_HOOK_LINUX="/etc/profile.d/pabert-fastfetch.sh"
FETCH_HOOK_MAC="/etc/zprofile"

# Markers that fence the block we manage inside .bashrc / .zshrc / /etc/zprofile.
MARK_BEGIN="# >>> pabert-configurator >>>"
MARK_END="# <<< pabert-configurator <<<"

# Font (FiraCode Nerd Font; names verified against the font files)
FONT_CASK="font-fira-code-nerd-font"                               # Homebrew cask
FONT_ZIP_URL="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/FiraCode.zip"
FONT_DIR_LINUX="/usr/local/share/fonts/NerdFonts/FiraCode"
FONT_FAMILY="FiraCode Nerd Font Mono"   # family name as fontconfig / terminals see it
FONT_PS_NAME="FiraCodeNFM-Reg"          # PostScript name (used for Terminal.app)
FONT_SIZE=12

# System settings
TIMEZONE="Europe/Amsterdam"
NTP_SERVER="nl.pool.ntp.org"
MOTD_FILE="/etc/motd"
NTP_MARKER="${SYS_DIR}/ntp-server"      # macOS only: remembers what we set (systemsetup needs root to read it)

# Nightly update. The job lives in a PRIVATE repo, so it is fetched through the
# GitHub API with a token (see get_github_token).
NIGHTLY_REPO="RoRoo1977/nightly-update"
NIGHTLY_REF="${PABERT_NIGHTLY_REF:-main}"
NIGHTLY_SCRIPT_DST="/usr/local/bin/nightly-update.sh"
NIGHTLY_ENV="/etc/nightly-update.env"
NIGHTLY_UNIT_DIR="/etc/systemd/system"
SYSTEMD_RUNTIME="${PABERT_SYSTEMD_RUNTIME:-/run/systemd/system}"   # exists when systemd is PID 1
DOCKCHECK_DST="/usr/local/bin/dockcheck.sh"
REGCTL_DST="/usr/local/bin/regctl"

DRY_RUN=0
ASSUME_YES=0
USE_COLOR=1
ACTION=""

# Run-state, filled in by detect_platform / init_user
OS="" ARCH="" PKG="" DISTRO="" DISTRO_LIKE="" OS_PRETTY=""
TARGET_USER="" TARGET_HOME=""
BREW="" BREW_PREFIX=""
TMP_DIR=""
LOG_FILE=""
APT_UPDATED=0
GH_TOKEN_CACHE=""       # GitHub token, kept in memory only, never logged

# Counters used for the summary after each menu action
N_OK=0 N_SKIP=0 N_WARN=0 N_ERR=0

#------------------------------------------------------------------------------
# 2. Colors and symbols
#    Palette is taken from the Tailwind CSS color scale that many web apps use
#    (indigo, violet, emerald, amber, red, sky, slate). 24-bit color is used
#    when the terminal supports it, otherwise the nearest 256-color code.
#------------------------------------------------------------------------------
setup_colors() {
  C_RESET="" C_BOLD="" C_DIM="" C_PRIMARY="" C_ACCENT="" C_OK="" C_WARN=""
  C_ERR="" C_INFO="" C_MUTED="" C_TEXT=""

  # ASCII fallback when the locale is not UTF-8 (e.g. a bare server console).
  case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
    *UTF-8*|*utf-8*|*UTF8*|*utf8*)
      S_OK="✔" S_ERR="✖" S_WARN="▲" S_INFO="●" S_STEP="›" S_SKIP="○" S_DOT="◆"
      B_TL="╭" B_TR="╮" B_BL="╰" B_BR="╯" B_V="│" B_H="─" S_SEP="·" ;;
    *)
      S_OK="+" S_ERR="x" S_WARN="!" S_INFO="i" S_STEP=">" S_SKIP="-" S_DOT="*"
      B_TL="+" B_TR="+" B_BL="+" B_BR="+" B_V="|" B_H="-" S_SEP="|" ;;
  esac

  # No colors when: not a terminal, NO_COLOR is set, TERM=dumb or --no-color.
  if [ "$USE_COLOR" -ne 1 ] || [ ! -t 1 ] || [ -n "${NO_COLOR:-}" ] || [ "${TERM:-dumb}" = "dumb" ]; then
    return 0
  fi

  C_RESET=$'\033[0m'; C_BOLD=$'\033[1m'; C_DIM=$'\033[2m'
  case "${COLORTERM:-}" in
    *truecolor*|*24bit*)
      _c() { printf '\033[38;2;%s;%s;%sm' "$1" "$2" "$3"; }
      C_PRIMARY=$(_c 129 140 248)   # indigo-400   #818cf8
      C_ACCENT=$(_c 167 139 250)    # violet-400   #a78bfa
      C_OK=$(_c 16 185 129)         # emerald-500  #10b981
      C_WARN=$(_c 245 158 11)       # amber-500    #f59e0b
      C_ERR=$(_c 239 68 68)         # red-500      #ef4444
      C_INFO=$(_c 56 189 248)       # sky-400      #38bdf8
      C_MUTED=$(_c 148 163 184)     # slate-400    #94a3b8
      C_TEXT=$(_c 241 245 249)      # slate-100    #f1f5f9
      ;;
    *)
      _c() { printf '\033[38;5;%sm' "$1"; }
      C_PRIMARY=$(_c 105) C_ACCENT=$(_c 141) C_OK=$(_c 36) C_WARN=$(_c 214)
      C_ERR=$(_c 203) C_INFO=$(_c 75) C_MUTED=$(_c 103) C_TEXT=$(_c 255)
      ;;
  esac
}

#------------------------------------------------------------------------------
# 3. Logging and output helpers
#    Every message goes to the screen (colored) and to the log file (plain).
#------------------------------------------------------------------------------
strip_ansi() { sed -E "s/$(printf '\033')\\[[0-9;]*[A-Za-z]//g"; }

# log_plain LEVEL MESSAGE  -> one timestamped line in the log file
log_plain() {
  [ -n "$LOG_FILE" ] || return 0
  printf '%s [%-5s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$1" "$2" >>"$LOG_FILE" 2>/dev/null
  return 0
}

# Section header
step() { printf '\n%s%s%s %s%s%s\n' "$C_PRIMARY" "$S_STEP$S_STEP" "$C_RESET" "$C_BOLD" "$*" "$C_RESET"; log_plain STEP "$*"; }
info() { printf '  %s%s%s %s\n' "$C_INFO" "$S_INFO" "$C_RESET" "$*"; log_plain INFO "$*"; }
ok()   { printf '  %s%s%s %s\n' "$C_OK" "$S_OK" "$C_RESET" "$*"; log_plain OK "$*"; N_OK=$((N_OK + 1)); }
skip() { printf '  %s%s %s (already done)%s\n' "$C_MUTED" "$S_SKIP" "$*" "$C_RESET"; log_plain SKIP "$*"; N_SKIP=$((N_SKIP + 1)); }
warn() { printf '  %s%s%s %s\n' "$C_WARN" "$S_WARN" "$C_RESET" "$*"; log_plain WARN "$*"; N_WARN=$((N_WARN + 1)); }
err()  { printf '  %s%s%s %s\n' "$C_ERR" "$S_ERR" "$C_RESET" "$*"; log_plain ERROR "$*"; N_ERR=$((N_ERR + 1)); }
dry()  { printf '  %s%s dry-run%s %s\n' "$C_ACCENT" "$S_STEP" "$C_RESET" "$*"; log_plain DRY "$*"; }
die()  { err "$*"; cleanup; exit 1; }

# Pipe target for command output: dimmed on screen, plain in the log.
stream_out() {
  local line
  while IFS= read -r line; do
    line=${line//$'\r'/}
    printf '      %s%s%s\n' "$C_MUTED" "$line" "$C_RESET"
    log_plain OUT "$(printf '%s' "$line" | strip_ansi)"
  done
}

# run "description" command args...
#   Runs a command, shows and logs its output, returns its exit code.
#   In --dry-run mode nothing is executed, the command is only reported.
run() {
  local desc="$1" rc
  shift
  log_plain CMD "$desc :: $*"
  if [ "$DRY_RUN" -eq 1 ]; then dry "$desc"; return 0; fi
  info "$desc"
  "$@" 2>&1 | stream_out
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 0 ] || log_plain ERROR "exit code $rc: $*"
  return "$rc"
}

# sudo_run "description" command args...  -> like run, as root
sudo_run() {
  local desc="$1"
  shift
  if [ "$(id -u)" -eq 0 ]; then run "$desc" "$@"; else run "$desc" sudo "$@"; fi
}

have() { command -v "$1" >/dev/null 2>&1; }

# priv COMMAND...  -> run a command as root without logging (for read-only checks)
priv() { if [ "$(id -u)" -eq 0 ]; then "$@"; else sudo "$@"; fi; }

# Ask a yes/no question (default yes). --yes answers automatically.
confirm() {
  local answer
  [ "$ASSUME_YES" -eq 1 ] && return 0
  printf '  %s?%s %s %s[Y/n]%s ' "$C_ACCENT" "$C_RESET" "$1" "$C_MUTED" "$C_RESET"
  read -r answer </dev/tty || return 1
  case "$answer" in n|N|no|NO) return 1 ;; *) return 0 ;; esac
}

pause() {
  [ "$ASSUME_YES" -eq 1 ] && return 0
  printf '\n  %sPress Enter to return to the menu...%s' "$C_MUTED" "$C_RESET"
  read -r _ </dev/tty || true
}

cleanup() {
  [ -n "$TMP_DIR" ] && [ -d "$TMP_DIR" ] && rm -rf "$TMP_DIR"
  return 0
}

#------------------------------------------------------------------------------
# 4. Platform detection
#------------------------------------------------------------------------------
detect_platform() {
  ARCH=$(uname -m)
  case "$(uname -s)" in
    Darwin)
      OS="macos"
      OS_PRETTY="macOS $(sw_vers -productVersion 2>/dev/null)"
      PKG="brew"
      ;;
    Linux)
      OS="linux"
      DISTRO="unknown"; OS_PRETTY="Linux"
      if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        DISTRO="${ID:-unknown}"; OS_PRETTY="${PRETTY_NAME:-Linux}"; DISTRO_LIKE="${ID_LIKE:-}"
      fi
      if have apt-get; then PKG="apt"
      elif have dnf; then PKG="dnf"
      elif have pacman; then PKG="pacman"
      else PKG=""; fi
      ;;
    *) die "Unsupported operating system: $(uname -s). Only macOS and Linux are supported." ;;
  esac
  case "$ARCH" in
    x86_64|amd64) ARCH_DEB="amd64"; ARCH_GH="amd64" ;;
    aarch64|arm64) ARCH_DEB="aarch64"; ARCH_GH="arm64" ;;
    *) ARCH_DEB="$ARCH"; ARCH_GH="$ARCH" ;;
  esac
}

# Determine for which user the per-user settings (.bashrc/.zshrc, Starship
# config, ble.sh) are applied. When started with sudo that is the person who
# ran sudo, not root.
init_user() {
  if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
    TARGET_USER="$SUDO_USER"
  else
    TARGET_USER="$(id -un)"
  fi
  if [ "$TARGET_USER" = "$(id -un)" ] && [ -n "${HOME:-}" ]; then
    TARGET_HOME="$HOME"
  elif [ "$OS" = "macos" ]; then
    TARGET_HOME=$(dscl . -read "/Users/$TARGET_USER" NFSHomeDirectory 2>/dev/null | awk '{print $2}')
  else
    TARGET_HOME=$(getent passwd "$TARGET_USER" | cut -d: -f6)
  fi
  [ -n "$TARGET_HOME" ] && [ -d "$TARGET_HOME" ] || die "Cannot determine the home directory of '$TARGET_USER'."

  # Homebrew refuses to run as root and must own its prefix.
  if [ "$OS" = "macos" ] && [ "$(id -u)" -eq 0 ]; then
    die "Do not run this script as root or with sudo on macOS (Homebrew refuses root). Run it as your normal user; it asks for your password when needed."
  fi
}

# Hand a file or directory created by root back to the target user.
own_target() {
  [ "$DRY_RUN" -eq 1 ] && return 0
  if [ "$(id -u)" -eq 0 ] && [ "$TARGET_USER" != "root" ]; then
    chown -R "$TARGET_USER" "$@" 2>/dev/null || true
  fi
  return 0
}

# Ask for the sudo password once, up front, so later steps do not stall.
ensure_sudo() {
  [ "$(id -u)" -eq 0 ] && return 0
  [ "$DRY_RUN" -eq 1 ] && return 0
  have sudo || die "sudo is required but not installed. Run this script as root instead."
  if ! sudo -n true 2>/dev/null; then
    info "Administrator rights are needed. Please enter your password."
    sudo -v || die "Could not obtain administrator rights."
  fi
}

#------------------------------------------------------------------------------
# 5. Package helpers
#------------------------------------------------------------------------------
find_brew() {
  BREW=""
  if have brew; then BREW="$(command -v brew)"
  elif [ -x /opt/homebrew/bin/brew ]; then BREW="/opt/homebrew/bin/brew"
  elif [ -x /usr/local/bin/brew ]; then BREW="/usr/local/bin/brew"
  fi
  [ -n "$BREW" ] && BREW_PREFIX="$("$BREW" --prefix 2>/dev/null)"
  return 0
}

ensure_homebrew() {
  find_brew
  if [ -n "$BREW" ]; then skip "Homebrew ($BREW)"; return 0; fi
  info "Homebrew not found, installing it (official installer)."
  download "https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh" "$TMP_DIR/brew-install.sh" || { err "Could not download the Homebrew installer."; return 1; }
  # NONINTERACTIVE=1 avoids the 'press RETURN' prompt; sudo is already cached.
  run "Install Homebrew" env NONINTERACTIVE=1 /bin/bash "$TMP_DIR/brew-install.sh" || { err "Homebrew installation failed."; return 1; }
  find_brew
  if [ -z "$BREW" ]; then
    [ "$DRY_RUN" -eq 1 ] && return 0
    err "Homebrew installed but 'brew' was not found."; return 1
  fi
  ok "Homebrew installed ($BREW)"
}

brew_has_formula() { "$BREW" list --formula "$1" >/dev/null 2>&1; }
brew_has_cask()    { "$BREW" list --cask "$1" >/dev/null 2>&1; }

# Linux package manager wrappers (apt, dnf, pacman)
pkg_installed() {
  case "$PKG" in
    apt) dpkg -s "$1" >/dev/null 2>&1 ;;
    dnf) rpm -q "$1" >/dev/null 2>&1 ;;
    pacman) pacman -Qi "$1" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
apt_update_once() {
  [ "$APT_UPDATED" -eq 0 ] || return 0
  sudo_run "apt-get update" env DEBIAN_FRONTEND=noninteractive apt-get update || warn "apt-get update failed, continuing."
  APT_UPDATED=1
}
pkg_available() {
  case "$PKG" in
    apt) apt_update_once; local cand; cand=$(apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/{print $2}'); [ -n "$cand" ] && [ "$cand" != "(none)" ] ;;
    dnf) dnf -q list --available "$1" >/dev/null 2>&1 ;;
    pacman) pacman -Si "$1" >/dev/null 2>&1 ;;
    *) return 1 ;;
  esac
}
pkg_install() {
  [ -n "$PKG" ] || { err "No supported package manager found (apt, dnf or pacman)."; return 1; }
  case "$PKG" in
    apt)
      apt_update_once
      sudo_run "Install: $*" env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
    dnf)    sudo_run "Install: $*" dnf install -y "$@" ;;
    pacman) sudo_run "Install: $*" pacman -S --noconfirm --needed "$@" ;;
  esac
}

# ensure_cmd COMMAND PACKAGE [PACKAGE-ON-OTHER-DISTROS]
#   Installs a package only when the command is missing.
ensure_cmd() {
  local cmd="$1" pkg="$2" pkg_other="${3:-$2}"
  if have "$cmd"; then return 0; fi
  [ "$PKG" = "apt" ] || pkg="$pkg_other"
  pkg_install "$pkg" || { err "Could not install '$pkg' (needed for '$cmd')."; return 1; }
  [ "$DRY_RUN" -eq 1 ] && return 0
  have "$cmd" || { err "'$cmd' still not found after installing '$pkg'."; return 1; }
}

# download URL DEST   (curl with retries; fails on HTTP errors)
download() {
  local url="$1" dest="$2"
  log_plain CMD "download $url -> $dest"
  if [ "$DRY_RUN" -eq 1 ]; then dry "Download $url"; return 0; fi
  curl -fsSL --retry 3 --connect-timeout 15 -o "$dest" "$url" 2>>"${LOG_FILE:-/dev/null}"
}

#------------------------------------------------------------------------------
# 6. File helpers (idempotent writes with backup)
#------------------------------------------------------------------------------

# Copy one of our repo configs (or a local development copy) to a temp file.
# fetch_repo_file REPO-PATH DEST-TMPFILE
fetch_repo_file() {
  local rel="$1" dest="$2"
  if [ -n "$LOCAL_SRC" ] && [ -r "$LOCAL_SRC/$rel" ]; then
    log_plain INFO "using local copy $LOCAL_SRC/$rel"
    cp "$LOCAL_SRC/$rel" "$dest"
  else
    download "$RAW_BASE/$rel" "$dest" || return 1
  fi
  [ "$DRY_RUN" -eq 1 ] && return 0
  [ -s "$dest" ] || { err "Downloaded file is empty: $rel"; return 1; }
}

# backup_file PATH [sudo]  -> copy next to the original with a timestamp
backup_file() {
  local f="$1" use_sudo="${2:-0}" bak
  [ -e "$f" ] || return 0
  bak="${f}.pabert-bak-$(date +%Y%m%d%H%M%S)"
  if [ "$use_sudo" -eq 1 ]; then sudo_run "Back up $f" cp -p "$f" "$bak"; else run "Back up $f" cp -p "$f" "$bak"; fi
}

# install_if_changed SRC DEST MODE [sudo] [nobackup]
#   Installs SRC at DEST only when DEST is missing or differs. Backs up the old
#   file first (unless the 5th argument is "nobackup").
#   Return: 0 = installed/updated, 2 = already identical, 1 = error.
install_if_changed() {
  local src="$1" dest="$2" mode="$3" use_sudo="${4:-0}" nobackup="${5:-}" existed=0 same=1
  if [ "$DRY_RUN" -eq 0 ]; then
    # Root-owned files (mode 750/600) are only readable with sudo
    if [ "$use_sudo" -eq 1 ]; then priv cmp -s "$src" "$dest" 2>/dev/null; same=$?; else cmp -s "$src" "$dest" 2>/dev/null; same=$?; fi
    [ "$same" -eq 0 ] && return 2
  fi
  [ -e "$dest" ] && existed=1
  [ "$nobackup" = "nobackup" ] && existed=0
  if [ "$use_sudo" -eq 1 ]; then
    [ "$existed" -eq 1 ] && backup_file "$dest" 1
    sudo_run "Install $dest" install -m "$mode" "$src" "$dest" || return 1
  else
    [ "$existed" -eq 1 ] && backup_file "$dest" 0
    run "Install $dest" install -m "$mode" "$src" "$dest" || return 1
    own_target "$dest"
  fi
}

# upsert_block FILE BLOCKFILE [sudo]
#   Makes sure FILE contains exactly the managed block from BLOCKFILE (which
#   includes the begin/end markers). A missing block is appended, a changed one
#   is replaced in place, an identical one is left alone. Text outside the
#   markers is never touched. Returns 0 = changed, 2 = already up to date.
upsert_block() {
  local file="$1" block="$2" use_sudo="${3:-0}" cur new
  cur="$TMP_DIR/cur.$$"; new="$TMP_DIR/new.$$"
  : >"$cur"; : >"$new"

  # Current managed block (if any)
  if [ -f "$file" ]; then
    awk -v b="$MARK_BEGIN" -v e="$MARK_END" '$0==b{p=1} p{print} $0==e{p=0}' "$file" >"$cur"
  fi
  if [ -s "$cur" ] && cmp -s "$cur" "$block"; then return 2; fi

  if [ "$DRY_RUN" -eq 1 ]; then dry "Update managed block in $file"; return 0; fi

  if [ -s "$cur" ]; then
    # Replace the existing block in place
    awk -v b="$MARK_BEGIN" -v e="$MARK_END" -v blk="$block" '
      $0==b { while ((getline l < blk) > 0) print l; skip=1; next }
      $0==e { skip=0; next }
      !skip { print }' "$file" >"$new"
  else
    # Append: keep the file as it is, add a blank line and our block
    [ -f "$file" ] && cat "$file" >"$new"
    [ -s "$new" ] && printf '\n' >>"$new"
    cat "$block" >>"$new"
  fi

  [ -f "$file" ] && backup_file "$file" "$use_sudo"
  if [ "$use_sudo" -eq 1 ]; then
    sudo_run "Write $file" install -m 644 "$new" "$file" || return 1
  else
    # cp keeps the mode and owner of an existing file; new files get 644
    if [ -f "$file" ]; then run "Write $file" cp "$new" "$file" || return 1
    else run "Write $file" install -m 644 "$new" "$file" || return 1; fi
    own_target "$file"
  fi
  return 0
}

#------------------------------------------------------------------------------
# 7. Component checks (read-only; used by menu status and by the actions)
#------------------------------------------------------------------------------
shell_rc_file() {
  if [ "$OS" = "macos" ]; then echo "$TARGET_HOME/.zshrc"; else echo "$TARGET_HOME/.bashrc"; fi
}
has_gui_linux() {
  # XDG_SESSION_TYPE is x11/wayland on a desktop session and "tty" over ssh
  # (DISPLAY alone is not reliable: ssh -X sets it on a headless server).
  case "${XDG_SESSION_TYPE:-}" in x11|wayland) return 0 ;; esac
  have systemctl && systemctl get-default 2>/dev/null | grep -q graphical && return 0
  return 1
}
# Fonts are only useful where a terminal is rendered: macOS, or a Linux desktop.
wants_font() {
  [ "$OS" = "macos" ] && return 0
  [ "${PABERT_FORCE_FONTS:-0}" = "1" ] && return 0
  has_gui_linux
}
# have_tool NAME -> on PATH, or in the Homebrew bin dir (which is not on PATH yet
# right after Homebrew was installed during this run).
have_tool() { have "$1" || { [ -n "$BREW_PREFIX" ] && [ -x "$BREW_PREFIX/bin/$1" ]; }; }

chk_starship()      { have_tool starship; }
chk_starship_conf() { [ -s "$TARGET_HOME/.config/starship.toml" ]; }
chk_fastfetch()     { have_tool fastfetch; }
chk_btop()          { have_tool btop; }
chk_fzf()           { have_tool fzf; }
chk_fetch_conf()    { [ -s "$FETCH_CONF_SYS" ]; }
chk_fetch_hook() {
  if [ "$OS" = "macos" ]; then grep -qF "$MARK_BEGIN" "$FETCH_HOOK_MAC" 2>/dev/null; else [ -s "$FETCH_HOOK_LINUX" ]; fi
}

# --- system settings checks ---
# Current timezone name, from the /etc/localtime symlink (or /etc/timezone).
current_tz() {
  local t
  t=$(readlink /etc/localtime 2>/dev/null | sed -E 's|.*/zoneinfo/||')
  [ -n "$t" ] || t=$(cat /etc/timezone 2>/dev/null)
  printf '%s' "$t"
}
chk_motd()     { [ ! -s "$MOTD_FILE" ]; }          # empty or absent
chk_timezone() { [ "$(current_tz)" = "$TIMEZONE" ]; }

# Which NTP client is running? (prints the unit name; non-zero when none)
ntp_active_unit() {
  local u
  have systemctl || return 1
  for u in chrony chronyd systemd-timesyncd ntp ntpd ntpsec; do
    if systemctl is-active --quiet "$u" 2>/dev/null; then echo "$u"; return 0; fi
  done
  return 1
}
TIMESYNCD_DROPIN="/etc/systemd/timesyncd.conf.d/pabert.conf"
# Where a chrony drop-in has to go, derived from the main chrony.conf of the
# distro (Debian/Ubuntu: confdir, Fedora/RHEL: include/sourcedir). Non-zero when
# chrony is not installed or has no drop-in directory.
chrony_main_conf() {
  local f
  for f in /etc/chrony/chrony.conf /etc/chrony.conf; do [ -f "$f" ] && { echo "$f"; return 0; }; done
  return 1
}
chrony_dropin_path() {
  local main="" f d
  for f in /etc/chrony/chrony.conf /etc/chrony.conf; do [ -f "$f" ] && { main="$f"; break; }; done
  [ -n "$main" ] || return 1
  d=$(awk '$1=="confdir"{print $2; exit}' "$main")
  [ -n "$d" ] && { echo "$d/pabert.conf"; return 0; }
  d=$(awk '$1=="include" && $2 ~ /\*\.conf$/ {sub(/\/[^\/]*$/, "", $2); print $2; exit}' "$main")
  [ -n "$d" ] && { echo "$d/pabert.conf"; return 0; }
  d=$(awk '$1=="sourcedir" && $2 !~ /^\/run/ {print $2; exit}' "$main")
  [ -n "$d" ] && { echo "$d/pabert.sources"; return 0; }
  return 1
}
chk_ntp() {
  local p m
  if [ "$OS" = "macos" ]; then grep -qx "$NTP_SERVER" "$NTP_MARKER" 2>/dev/null; return; fi
  [ -f "$TIMESYNCD_DROPIN" ] && return 0
  p=$(chrony_dropin_path) && [ -f "$p" ] && return 0
  m=$(chrony_main_conf) && grep -qF "$MARK_BEGIN" "$m" 2>/dev/null && return 0
  return 1
}
chk_autosuggest() {
  if [ "$OS" = "macos" ]; then [ -n "$BREW_PREFIX" ] && [ -r "$BREW_PREFIX/share/zsh-autosuggestions/zsh-autosuggestions.zsh" ]
  else [ -r "$TARGET_HOME/.local/share/blesh/ble.sh" ]; fi
}
chk_rc_block()      { grep -qF "$MARK_BEGIN" "$(shell_rc_file)" 2>/dev/null; }
chk_font() {
  if [ "$OS" = "macos" ]; then ls "$TARGET_HOME/Library/Fonts" /Library/Fonts 2>/dev/null | grep -qi 'fira.*code.*nerd'
  else [ -d "$FONT_DIR_LINUX" ] && ls "$FONT_DIR_LINUX" 2>/dev/null | grep -qi '\.ttf'; fi
}
chk_docker() {
  if [ "$OS" = "macos" ]; then [ -d /Applications/Docker.app ] || have docker; else have docker; fi
}
chk_nightly() {
  [ -x "$NIGHTLY_SCRIPT_DST" ] && [ -f "$NIGHTLY_UNIT_DIR/nightly-update.timer" ] && systemctl is-enabled nightly-update.timer >/dev/null 2>&1
}

# status_badge DONE TOTAL -> colored label for the menu
status_badge() {
  local n_done="$1" total="$2"
  if [ "$n_done" -ge "$total" ]; then printf '%s%s applied%s' "$C_OK" "$S_OK" "$C_RESET"
  elif [ "$n_done" -eq 0 ]; then printf '%s%s not set up%s' "$C_MUTED" "$S_SKIP" "$C_RESET"
  else printf '%s%s partial (%s/%s)%s' "$C_WARN" "$S_WARN" "$n_done" "$total" "$C_RESET"; fi
}

status_defaults() {
  local n_done=0 total=7
  chk_starship && chk_starship_conf && n_done=$((n_done + 1))
  chk_fastfetch && chk_fetch_conf && chk_fetch_hook && n_done=$((n_done + 1))
  chk_btop && chk_fzf && n_done=$((n_done + 1))
  chk_autosuggest && n_done=$((n_done + 1))
  chk_rc_block && n_done=$((n_done + 1))
  chk_motd && chk_timezone && chk_ntp && n_done=$((n_done + 1))
  # The font only counts where it applies (not on a headless server)
  if wants_font; then chk_font && n_done=$((n_done + 1)); else n_done=$((n_done + 1)); fi
  status_badge "$n_done" "$total"
}
status_docker() { if chk_docker; then status_badge 1 1; else status_badge 0 1; fi; }
status_nightly() {
  if [ "$OS" != "linux" ]; then printf '%sLinux only%s' "$C_MUTED" "$C_RESET"
  elif chk_nightly; then status_badge 1 1; else status_badge 0 1; fi
}

#------------------------------------------------------------------------------
# 8. Action 1 - Default customizations
#------------------------------------------------------------------------------

# --- 8.0 EPEL (RHEL family) ------------------------------------------------------
# btop, fzf and (on older releases) fastfetch are not in the base repositories
# of AlmaLinux / Rocky / RHEL / CentOS Stream, they come from EPEL.
is_el() {
  [ "$PKG" = "dnf" ] || return 1
  case " $DISTRO $DISTRO_LIKE " in
    *" rhel "*|*" centos "*|*" almalinux "*|*" rocky "*) return 0 ;;
  esac
  return 1
}

setup_epel() {
  is_el || return 0
  step "EPEL repository (extra packages for the RHEL family)"
  if pkg_installed epel-release; then skip "epel-release installed"; return 0; fi
  if pkg_install epel-release; then
    ok "EPEL enabled"
  else
    # On real RHEL epel-release is not in the default repositories.
    warn "Could not install epel-release; btop and fzf may be unavailable. On RHEL install it from https://dl.fedoraproject.org/pub/epel/"
  fi
}

# --- 8.1 Starship ------------------------------------------------------------
setup_starship() {
  step "Starship prompt"
  if chk_starship; then
    skip "Starship installed ($(starship --version 2>/dev/null | head -n1))"
  elif [ "$OS" = "macos" ]; then
    run "brew install starship" "$BREW" install starship && ok "Starship installed" || err "Starship installation failed."
  else
    # The official installer works on every distro and gives a current version
    # (distro packages are often old or missing).
    download "https://starship.rs/install.sh" "$TMP_DIR/starship-install.sh" || { err "Could not download the Starship installer."; return 1; }
    sudo_run "Install Starship to /usr/local/bin" sh "$TMP_DIR/starship-install.sh" -y -b /usr/local/bin && ok "Starship installed" || err "Starship installation failed."
  fi

  # Config: ~/.config/starship.toml of the target user, pulled from GitHub
  local tmp="$TMP_DIR/starship.toml" dest="$TARGET_HOME/.config/starship.toml" rc
  fetch_repo_file "configs/starship.toml" "$tmp" || { err "Could not fetch configs/starship.toml"; return 1; }
  [ -d "$TARGET_HOME/.config" ] || { run "Create ~/.config" mkdir -p "$TARGET_HOME/.config" && own_target "$TARGET_HOME/.config"; }
  install_if_changed "$tmp" "$dest" 644 0; rc=$?
  case "$rc" in
    0) ok "Starship config installed: $dest" ;;
    2) skip "Starship config up to date: $dest" ;;
    *) err "Could not install the Starship config." ;;
  esac
}

# --- 8.2 fastfetch at logon, same for every user --------------------------------
install_fastfetch_pkg() {
  if chk_fastfetch; then skip "fastfetch installed"; return 0; fi
  if [ "$OS" = "macos" ]; then
    run "brew install fastfetch" "$BREW" install fastfetch && ok "fastfetch installed" || { err "fastfetch installation failed."; return 1; }
    return 0
  fi
  # Linux: distro package when available, otherwise the project's own release
  if pkg_available fastfetch; then
    pkg_install fastfetch && { ok "fastfetch installed"; return 0; }
    warn "Package install failed, trying the GitHub release instead."
  fi
  local base="https://github.com/fastfetch-cli/fastfetch/releases/latest/download" ext file
  case "$PKG" in apt) ext="deb" ;; dnf) ext="rpm" ;; *) ext="" ;; esac
  if [ -z "$ext" ]; then err "fastfetch is not packaged for this distro and no release package matches."; return 1; fi
  file="$TMP_DIR/fastfetch.$ext"
  download "$base/fastfetch-linux-${ARCH_DEB}.${ext}" "$file" || { err "Could not download fastfetch."; return 1; }
  if [ "$ext" = "deb" ]; then
    sudo_run "Install fastfetch .deb" env DEBIAN_FRONTEND=noninteractive apt-get install -y "$file"
  else
    sudo_run "Install fastfetch .rpm" dnf install -y "$file"
  fi && ok "fastfetch installed" || err "fastfetch installation failed."
}

setup_fastfetch() {
  step "fastfetch at logon (system wide)"
  install_fastfetch_pkg || return 1

  # 1. Config in /etc/pabert, so it is shared by all users and not tied to a home
  local tmp="$TMP_DIR/fastfetch.jsonc" rc
  fetch_repo_file "configs/fastfetch.jsonc" "$tmp" || { err "Could not fetch configs/fastfetch.jsonc"; return 1; }
  sudo_run "Create $SYS_DIR" install -d -m 755 "$SYS_DIR" || return 1
  install_if_changed "$tmp" "$FETCH_CONF_SYS" 644 1; rc=$?
  case "$rc" in
    0) ok "fastfetch config installed: $FETCH_CONF_SYS" ;;
    2) skip "fastfetch config up to date: $FETCH_CONF_SYS" ;;
    *) err "Could not install the fastfetch config."; return 1 ;;
  esac

  # 2. Hook that runs fastfetch at every interactive login
  local hook="$TMP_DIR/fetch-hook" ff_path
  if [ "$OS" = "macos" ] && [ -n "$BREW_PREFIX" ] && [ -x "$BREW_PREFIX/bin/fastfetch" ]; then
    ff_path="$BREW_PREFIX/bin/fastfetch"
  else
    ff_path="$(command -v fastfetch 2>/dev/null)"
  fi
  [ -n "$ff_path" ] || ff_path="${BREW_PREFIX:-/opt/homebrew}/bin/fastfetch"
  if [ "$OS" = "macos" ]; then
    # /etc/zprofile is read by every zsh login shell (Terminal tabs, ssh).
    # Homebrew is not on PATH yet at that point, so the full path is used.
    {
      echo "$MARK_BEGIN"
      echo "# Managed by $DISPLAY_NAME - changes inside this block are overwritten."
      echo "# Shows the same fastfetch screen for every user at logon."
      echo "if [[ -o interactive && -t 1 && -x \"$ff_path\" && -r \"$FETCH_CONF_SYS\" ]]; then"
      echo "  \"$ff_path\" --config \"$FETCH_CONF_SYS\""
      echo "fi"
      echo "$MARK_END"
    } >"$hook"
    upsert_block "$FETCH_HOOK_MAC" "$hook" 1; rc=$?
  else
    # /etc/profile.d is sourced by /etc/profile for every bash login shell.
    {
      echo "# Managed by $DISPLAY_NAME - do not edit, the file is overwritten."
      echo "# Shows the same fastfetch screen for every user at interactive logon."
      echo "# The config lives in $FETCH_CONF_SYS, outside any user's home."
      echo "case \"\$-\" in"
      echo "  *i*)"
      echo "    if [ -t 1 ] && command -v fastfetch >/dev/null 2>&1 && [ -r \"$FETCH_CONF_SYS\" ]; then"
      echo "      fastfetch --config \"$FETCH_CONF_SYS\""
      echo "    fi"
      echo "    ;;"
      echo "esac"
    } >"$hook"
    install_if_changed "$hook" "$FETCH_HOOK_LINUX" 644 1; rc=$?
  fi
  case "$rc" in
    0) ok "Logon hook installed" ;;
    2) skip "Logon hook up to date" ;;
    *) err "Could not install the logon hook." ;;
  esac
}

# --- 8.2b btop and fzf -----------------------------------------------------------
setup_tools() {
  step "Tools: btop and fzf"
  local t
  for t in btop fzf; do
    if have_tool "$t"; then skip "$t installed"; continue; fi
    if [ "$OS" = "macos" ]; then
      run "brew install $t" "$BREW" install "$t" && ok "$t installed" || err "$t installation failed."
    elif pkg_available "$t"; then
      pkg_install "$t" && ok "$t installed" || err "$t installation failed."
    else
      # Older distro releases do not ship every tool; that is not fatal.
      warn "$t is not available in the $PKG repositories of this system, install it manually."
    fi
  done
}

# --- 8.2c System settings: empty motd, timezone, NTP ---------------------------
setup_motd() {
  if [ -L "$MOTD_FILE" ]; then
    warn "$MOTD_FILE is a symlink (dynamic motd), leaving it alone."
  elif chk_motd; then
    skip "$MOTD_FILE is empty or absent"
  else
    backup_file "$MOTD_FILE" 1
    sudo_run "Empty $MOTD_FILE" sh -c ": > '$MOTD_FILE'" && ok "$MOTD_FILE emptied (backup kept)" || err "Could not empty $MOTD_FILE."
  fi
  # Ubuntu prints extra, dynamic messages from this directory; not touched here.
  if [ "$OS" = "linux" ] && [ -d /etc/update-motd.d ] && find /etc/update-motd.d -type f -perm -u+x 2>/dev/null | grep -q .; then
    info "Note: /etc/update-motd.d still prints dynamic login messages (Ubuntu/Debian). Say so if those should go too."
  fi
}

setup_timezone() {
  if chk_timezone; then skip "Timezone is $TIMEZONE"; return 0; fi
  info "Timezone is '$(current_tz)', setting $TIMEZONE"
  if [ "$OS" = "macos" ]; then
    if ! sudo_run "Set timezone" systemsetup -settimezone "$TIMEZONE"; then
      warn "systemsetup failed, linking /etc/localtime instead."
      sudo_run "Link /etc/localtime" ln -sf "/var/db/timezone/zoneinfo/$TIMEZONE" /etc/localtime || { err "Could not set the timezone."; return 1; }
    fi
    ok "Timezone set to $TIMEZONE"
    return 0
  fi
  # Linux: the zone files come from the tzdata package (missing on minimal installs)
  if [ ! -e "/usr/share/zoneinfo/$TIMEZONE" ]; then
    pkg_install tzdata || { err "tzdata is missing and could not be installed."; return 1; }
  fi
  if have timedatectl && [ -d "$SYSTEMD_RUNTIME" ]; then
    sudo_run "timedatectl set-timezone" timedatectl set-timezone "$TIMEZONE" && ok "Timezone set to $TIMEZONE" || err "Could not set the timezone."
  else
    sudo_run "Link /etc/localtime" ln -sf "/usr/share/zoneinfo/$TIMEZONE" /etc/localtime || { err "Could not set the timezone."; return 1; }
    if [ "$DRY_RUN" -eq 0 ]; then printf '%s\n' "$TIMEZONE" >"$TMP_DIR/timezone"; fi
    sudo_run "Write /etc/timezone" install -m 644 "$TMP_DIR/timezone" /etc/timezone && ok "Timezone set to $TIMEZONE" || err "Could not write /etc/timezone."
  fi
}

# Set the NTP pool for chrony. Older chrony (e.g. AlmaLinux 8) has no drop-in
# directory: then a managed block goes into the main chrony.conf instead.
# chrony_set_pool SERVICE
chrony_set_pool() {
  local service="$1" path main blk="$TMP_DIR/chrony-block" cf="$TMP_DIR/ntp-dropin" rc
  if path=$(chrony_dropin_path); then
    printf '# Managed by %s\npool %s iburst\n' "$DISPLAY_NAME" "$NTP_SERVER" >"$cf"
    write_ntp_dropin "$path" "$cf" "$service"; return
  fi
  main=$(chrony_main_conf) || { warn "chrony.conf not found; set 'pool $NTP_SERVER iburst' manually."; return 0; }
  info "chrony has no drop-in directory, using a managed block in $main."
  {
    echo "$MARK_BEGIN"
    echo "# Managed by $DISPLAY_NAME - changes inside this block are overwritten."
    echo "pool $NTP_SERVER iburst"
    echo "$MARK_END"
  } >"$blk"
  upsert_block "$main" "$blk" 1; rc=$?
  case "$rc" in
    0) ok "NTP pool added to $main"
       sudo_run "Restart $service" systemctl restart "$service" || { err "Could not restart $service."; return 1; } ;;
    2) skip "NTP pool in $main up to date" ;;
    *) err "Could not update $main"; return 1 ;;
  esac
}

# Write a one-line NTP drop-in and restart the client when it changed.
# write_ntp_dropin PATH CONTENT-FILE SERVICE
write_ntp_dropin() {
  local path="$1" content="$2" service="$3" rc
  sudo_run "Create $(dirname "$path")" install -d -m 755 "$(dirname "$path")" || return 1
  install_if_changed "$content" "$path" 644 1 nobackup; rc=$?
  case "$rc" in
    0) ok "NTP drop-in written: $path"
       sudo_run "Restart $service" systemctl restart "$service" || { err "Could not restart $service."; return 1; } ;;
    2) skip "NTP drop-in up to date: $path" ;;
    *) err "Could not write $path"; return 1 ;;
  esac
}

setup_ntp() {
  local cf="$TMP_DIR/ntp-dropin" client path
  if [ "$OS" = "macos" ]; then
    if chk_ntp && priv systemsetup -getnetworktimeserver 2>/dev/null | grep -qi "$NTP_SERVER"; then skip "NTP server is $NTP_SERVER"; return 0; fi
    sudo_run "Set NTP server" systemsetup -setnetworktimeserver "$NTP_SERVER" || { warn "systemsetup failed (macOS may require Full Disk Access for the terminal). Set it under System Settings > General > Date & Time."; return 1; }
    sudo_run "Enable network time" systemsetup -setusingnetworktime on || warn "Could not enable network time."
    [ "$DRY_RUN" -eq 0 ] && printf '%s\n' "$NTP_SERVER" >"$TMP_DIR/ntp-marker"
    sudo_run "Create $SYS_DIR" install -d -m 755 "$SYS_DIR" && sudo_run "Remember NTP setting" install -m 644 "$TMP_DIR/ntp-marker" "$NTP_MARKER"
    ok "NTP server set to $NTP_SERVER"
    return 0
  fi

  if [ ! -d "$SYSTEMD_RUNTIME" ]; then info "No systemd detected, not configuring NTP."; return 0; fi
  client=$(ntp_active_unit)
  case "$client" in
    ntp|ntpd|ntpsec)
      warn "NTP client '$client' is running; not replacing it. Point it to $NTP_SERVER manually."
      return 0 ;;
    chrony|chronyd)
      chrony_set_pool "$client" || return 1
      warn "chrony: the distro's default pool/servers stay active next to $NTP_SERVER."
      return 0 ;;
  esac

  # No client running (or systemd-timesyncd): use systemd-timesyncd, except on
  # dnf systems where chrony is the standard.
  if [ -z "$client" ] && [ "$PKG" = "dnf" ]; then
    pkg_install chrony || { err "Could not install chrony."; return 1; }
    sudo_run "Enable chrony" systemctl enable --now chronyd || { err "Could not start chronyd."; return 1; }
    [ "$DRY_RUN" -eq 1 ] && return 0
    chrony_set_pool chronyd
    return
  fi
  if ! systemctl list-unit-files systemd-timesyncd.service 2>/dev/null | grep -q timesyncd; then
    pkg_install systemd-timesyncd || { err "Could not install systemd-timesyncd."; return 1; }
  fi
  printf '# Managed by %s\n[Time]\nNTP=%s\n' "$DISPLAY_NAME" "$NTP_SERVER" >"$cf"
  write_ntp_dropin "$TIMESYNCD_DROPIN" "$cf" systemd-timesyncd || return 1
  if [ "$(timedatectl show -p NTP --value 2>/dev/null)" = "yes" ]; then
    skip "Network time (NTP) is enabled"
  else
    sudo_run "Enable network time" timedatectl set-ntp true && ok "Network time enabled" || err "Could not enable network time."
  fi
}

setup_system_settings() {
  step "System settings: motd, timezone, NTP"
  setup_motd
  setup_timezone
  setup_ntp
}

# --- 8.3 Autosuggestions from history --------------------------------------------
setup_autosuggest() {
  step "Autosuggestions from history"
  if chk_autosuggest; then skip "Autosuggestions installed"; return 0; fi
  if [ "$OS" = "macos" ]; then
    run "brew install zsh-autosuggestions" "$BREW" install zsh-autosuggestions && ok "zsh-autosuggestions installed" || err "zsh-autosuggestions installation failed."
    return 0
  fi
  # bash has no built-in inline suggestions; ble.sh (Bash Line Editor) adds
  # them (grey text from history, accept with the right arrow key).
  ensure_cmd xz xz-utils xz || return 1
  ensure_cmd tar tar tar || return 1
  local tarball="$TMP_DIR/ble.tar.xz"
  download "https://github.com/akinomyoga/ble.sh/releases/download/nightly/ble-nightly.tar.xz" "$tarball" || { err "Could not download ble.sh."; return 1; }
  run "Unpack ble.sh" tar -xJf "$tarball" -C "$TMP_DIR" || { err "Could not unpack ble.sh."; return 1; }
  run "Install ble.sh for $TARGET_USER" bash "$TMP_DIR/ble-nightly/ble.sh" --install "$TARGET_HOME/.local/share" || { err "ble.sh installation failed."; return 1; }
  own_target "$TARGET_HOME/.local"
  ok "ble.sh installed in $TARGET_HOME/.local/share/blesh"
}

# --- 8.4 Shell rc block (.bashrc on Linux, .zshrc on macOS) ----------------------
setup_shell_rc() {
  step "Shell configuration ($(shell_rc_file))"
  local rc_file block="$TMP_DIR/rc-block" rc
  rc_file="$(shell_rc_file)"

  if [ "$OS" = "linux" ]; then
    local shell_name
    shell_name=$(getent passwd "$TARGET_USER" | cut -d: -f7)
    case "$shell_name" in
      */bash) ;;
      *) warn "Login shell of $TARGET_USER is '${shell_name:-unknown}', not bash: the .bashrc block only works in bash." ;;
    esac
  fi

  if [ "$OS" = "macos" ]; then
    {
      echo "$MARK_BEGIN"
      echo "# Managed by $DISPLAY_NAME - changes inside this block are overwritten."
      echo "# Homebrew (only when it is not on PATH yet)"
      echo "if ! command -v brew >/dev/null 2>&1; then"
      echo "  for _b in /opt/homebrew/bin/brew /usr/local/bin/brew; do"
      echo "    [ -x \"\$_b\" ] && eval \"\$(\"\$_b\" shellenv)\" && break"
      echo "  done; unset _b"
      echo "fi"
      echo "# History: big, shared between tabs, no duplicates"
      echo "HISTSIZE=50000; SAVEHIST=50000"
      echo "setopt HIST_IGNORE_ALL_DUPS HIST_REDUCE_BLANKS SHARE_HISTORY INC_APPEND_HISTORY"
      echo "# fzf: Ctrl-R fuzzy history search, Ctrl-T files, Alt-C directories"
      echo "if command -v fzf >/dev/null 2>&1 && fzf --zsh >/dev/null 2>&1; then source <(fzf --zsh); fi"
      echo "# Inline suggestions from history (accept with the right arrow)"
      echo "ZSH_AUTOSUGGEST_STRATEGY=(history)"
      echo "[ -r \"${BREW_PREFIX:-/opt/homebrew}/share/zsh-autosuggestions/zsh-autosuggestions.zsh\" ] && source \"${BREW_PREFIX:-/opt/homebrew}/share/zsh-autosuggestions/zsh-autosuggestions.zsh\""
      echo "# Starship prompt"
      echo "command -v starship >/dev/null 2>&1 && eval \"\$(starship init zsh)\""
      echo "$MARK_END"
    } >"$block"
  else
    {
      echo "$MARK_BEGIN"
      echo "# Managed by $DISPLAY_NAME - changes inside this block are overwritten."
      echo "if [[ \$- == *i* ]]; then"
      echo "  # History: big, shared between sessions, no duplicates"
      echo "  HISTSIZE=50000; HISTFILESIZE=100000; HISTCONTROL=ignoreboth:erasedups"
      echo "  shopt -s histappend"
      echo "  # ble.sh: inline suggestions from history (accept with the right arrow)."
      echo "  # --noattach here, 'ble-attach' at the end of this block (required order)."
      echo "  [ -r \"\$HOME/.local/share/blesh/ble.sh\" ] && source \"\$HOME/.local/share/blesh/ble.sh\" --noattach"
      echo "  # fzf: Ctrl-R fuzzy history search, Ctrl-T files, Alt-C directories."
      echo "  # With ble.sh its own fzf integration must be used (fzf's plain bindings clash with ble.sh)."
      echo "  if command -v fzf >/dev/null 2>&1; then"
      echo "    if [[ \${BLE_VERSION-} ]]; then"
      echo "      ble-import -d integration/fzf-key-bindings"
      echo "    elif fzf --bash >/dev/null 2>&1; then"
      echo "      eval \"\$(fzf --bash)\""
      echo "    else"
      echo "      for _f in /usr/share/doc/fzf/examples/key-bindings.bash /usr/share/fzf/key-bindings.bash /usr/share/fzf/shell/key-bindings.bash; do"
      echo "        [ -r \"\$_f\" ] && { source \"\$_f\"; break; }"
      echo "      done; unset _f"
      echo "    fi"
      echo "  fi"
      echo "  # Starship prompt"
      echo "  command -v starship >/dev/null 2>&1 && eval \"\$(starship init bash)\""
      echo "  [[ \${BLE_VERSION-} ]] && ble-attach"
      echo "fi"
      echo "$MARK_END"
    } >"$block"
  fi

  if [ "$DRY_RUN" -eq 0 ] && [ ! -f "$rc_file" ]; then
    run "Create $rc_file" touch "$rc_file" && own_target "$rc_file"
  fi
  upsert_block "$rc_file" "$block" 0; rc=$?
  case "$rc" in
    0) ok "Managed block written to $rc_file (a backup of the old file was kept)" ;;
    2) skip "$rc_file already contains the current block" ;;
    *) err "Could not update $rc_file." ;;
  esac
}

# --- 8.5 Nerd Font (FiraCode) -----------------------------------------------------
setup_font() {
  step "Nerd Font: FiraCode"
  if ! wants_font; then
    info "Headless Linux server: fonts are drawn by the terminal on your own computer, so nothing is installed here."
    info "Run this script on your workstation (or set PABERT_FORCE_FONTS=1 to install anyway)."
    return 0
  fi

  # --- install ---
  if chk_font; then
    skip "FiraCode Nerd Font installed"
  elif [ "$OS" = "macos" ]; then
    run "brew install --cask $FONT_CASK" "$BREW" install --cask "$FONT_CASK" && ok "FiraCode Nerd Font installed" || { err "Font installation failed."; return 1; }
  else
    ensure_cmd unzip unzip unzip || return 1
    ensure_cmd fc-cache fontconfig fontconfig || return 1
    download "$FONT_ZIP_URL" "$TMP_DIR/FiraCode.zip" || { err "Could not download FiraCode.zip."; return 1; }
    run "Unpack font" unzip -oq "$TMP_DIR/FiraCode.zip" -d "$TMP_DIR/font" || { err "Could not unpack FiraCode.zip."; return 1; }
    sudo_run "Create $FONT_DIR_LINUX" install -d -m 755 "$FONT_DIR_LINUX" || return 1
    if [ "$DRY_RUN" -eq 1 ]; then
      dry "Copy *.ttf to $FONT_DIR_LINUX"
    else
      local f
      for f in "$TMP_DIR"/font/*.ttf; do
        sudo_run "Install $(basename "$f")" install -m 644 "$f" "$FONT_DIR_LINUX/" || { err "Could not copy $f"; return 1; }
      done
    fi
    sudo_run "Refresh font cache" fc-cache -f && ok "FiraCode Nerd Font installed in $FONT_DIR_LINUX" || err "fc-cache failed."
  fi

  # --- select as terminal font (best effort, depends on the terminal) ---
  if [ "$OS" = "macos" ]; then select_font_macos; else select_font_gnome; fi
}

select_font_macos() {
  if pgrep -x iTerm2 >/dev/null 2>&1; then
    info "iTerm2 detected: set the font in Settings > Profiles > Text > Font > '$FONT_FAMILY'."
  fi
  if ! pgrep -x Terminal >/dev/null 2>&1; then
    info "Terminal.app is not running, not touching its settings. Set the font there with: Settings > Profiles > Text > Change > '$FONT_FAMILY'."
    return 0
  fi
  local current
  current=$(osascript -e 'tell application "Terminal" to get font name of default settings' 2>/dev/null)
  if [ "$current" = "$FONT_PS_NAME" ]; then skip "Terminal.app already uses $FONT_PS_NAME"; return 0; fi
  # Changes the profile that new Terminal windows use.
  run "Set Terminal.app default profile font to $FONT_FAMILY $FONT_SIZE" osascript \
    -e "tell application \"Terminal\" to set font name of default settings to \"$FONT_PS_NAME\"" \
    -e "tell application \"Terminal\" to set font size of default settings to $FONT_SIZE" \
    && ok "Terminal.app font set (open a new window to see it; verify under Settings > Profiles)" \
    || warn "Could not set the Terminal.app font automatically. Set '$FONT_FAMILY' manually under Settings > Profiles > Text."
}

select_font_gnome() {
  if ! have gsettings || ! have gnome-terminal; then
    info "GNOME Terminal not found: select '$FONT_FAMILY' in your terminal's preferences."
    return 0
  fi
  local uuid schema current
  uuid=$(gsettings get org.gnome.Terminal.ProfilesList default 2>/dev/null | tr -d "'")
  if [ -z "$uuid" ]; then
    warn "No GNOME desktop session reachable from this shell. Select '$FONT_FAMILY' in the terminal preferences."
    return 0
  fi
  schema="org.gnome.Terminal.Legacy.Profile:/org/gnome/terminal/legacy/profiles:/:${uuid}/"
  current=$(gsettings get "$schema" font 2>/dev/null)
  if [ "$current" = "'$FONT_FAMILY $FONT_SIZE'" ]; then skip "GNOME Terminal already uses $FONT_FAMILY"; return 0; fi
  run "Select $FONT_FAMILY in GNOME Terminal" sh -c "gsettings set '$schema' use-system-font false && gsettings set '$schema' font '$FONT_FAMILY $FONT_SIZE'" \
    && ok "GNOME Terminal font set" || warn "Could not set the GNOME Terminal font; select '$FONT_FAMILY' manually."
}

# --- 8.6 Run everything ---------------------------------------------------------
action_defaults() {
  N_OK=0 N_SKIP=0 N_WARN=0 N_ERR=0
  step "Default customizations on $OS_PRETTY for user $TARGET_USER"
  info "Installs/configures: Starship, fastfetch (system wide), btop, fzf, history autosuggestions, shell config, empty motd, timezone and NTP, FiraCode Nerd Font."
  info "Existing files are backed up (*.pabert-bak-<timestamp>) before they are changed."
  confirm "Continue?" || { info "Cancelled."; return 0; }
  ensure_sudo

  if [ "$OS" = "macos" ]; then
    step "Homebrew"
    ensure_homebrew || { err "Homebrew is required on macOS, stopping."; summary; return 1; }
  else
    [ -n "$PKG" ] || { err "No supported package manager (apt, dnf, pacman) found."; summary; return 1; }
    ensure_cmd curl curl curl || { summary; return 1; }
    setup_epel
  fi

  setup_starship
  setup_fastfetch
  setup_tools
  setup_autosuggest
  setup_shell_rc
  setup_system_settings
  setup_font
  summary
  info "Open a new terminal (or log out and in) to see the result."
}

#------------------------------------------------------------------------------
# 8b. Action 4 - Refresh configs
#     Compares the installed configs with the current ones on GitHub and
#     installs the ones that changed. Only touches files this script installed.
#------------------------------------------------------------------------------

# refresh_one LABEL REPO-PATH DEST MODE USE_SUDO
refresh_one() {
  local label="$1" rel="$2" dest="$3" mode="$4" use_sudo="$5" tmp rc cur
  tmp="$TMP_DIR/refresh.$(basename "$rel")"
  if [ "$DRY_RUN" -eq 1 ]; then dry "Compare $dest with $rel on GitHub"; return 0; fi
  if [ ! -e "$dest" ]; then
    info "$label is not installed ($dest), run option 1 first."
    return 0
  fi
  fetch_repo_file "$rel" "$tmp" || { err "Could not fetch $rel"; return 1; }
  local same=1
  if [ "$use_sudo" -eq 1 ]; then priv cmp -s "$tmp" "$dest" && same=0; else cmp -s "$tmp" "$dest" && same=0; fi
  if [ "$same" -eq 0 ]; then skip "$label is up to date"; return 0; fi

  info "$label differs from the version online:"
  cur="$TMP_DIR/refresh.current"
  if [ "$use_sudo" -eq 1 ]; then priv cat "$dest" >"$cur" 2>/dev/null; else cat "$dest" >"$cur" 2>/dev/null; fi
  diff -u --label "installed" --label "online" "$cur" "$tmp" 2>/dev/null | head -n 60 | stream_out
  confirm "Replace the installed $label with the online version? (old one is backed up)" || { info "Left $label as it is."; return 0; }
  install_if_changed "$tmp" "$dest" "$mode" "$use_sudo"; rc=$?
  case "$rc" in
    0) ok "$label updated: $dest" ;;
    2) skip "$label is up to date" ;;
    *) err "Could not update $label." ;;
  esac
}

action_refresh() {
  N_OK=0 N_SKIP=0 N_WARN=0 N_ERR=0
  step "Refresh configs from GitHub ($REPO_OWNER/$REPO_NAME, branch $REPO_BRANCH)"
  info "Checks whether the Starship and fastfetch configs online differ from the installed ones."
  have curl || { err "curl is required."; summary; return 1; }
  [ -n "$LOCAL_SRC" ] || ensure_sudo
  refresh_one "Starship config" "configs/starship.toml" "$TARGET_HOME/.config/starship.toml" 644 0
  refresh_one "fastfetch config" "configs/fastfetch.jsonc" "$FETCH_CONF_SYS" 644 1
  summary
}

#------------------------------------------------------------------------------
# 9. Action 2 - Docker
#------------------------------------------------------------------------------
in_docker_group() { id -nG "$TARGET_USER" 2>/dev/null | tr ' ' '\n' | grep -qx docker; }

action_docker() {
  N_OK=0 N_SKIP=0 N_WARN=0 N_ERR=0
  step "Docker on $OS_PRETTY"
  confirm "Install Docker (if not present) and enable it?" || { info "Cancelled."; return 0; }
  ensure_sudo

  if [ "$OS" = "macos" ]; then
    ensure_homebrew || { err "Homebrew is required on macOS."; summary; return 1; }
    if [ -d /Applications/Docker.app ] || brew_has_cask docker 2>/dev/null; then
      skip "Docker Desktop installed"
    else
      run "brew install --cask docker" "$BREW" install --cask docker && ok "Docker Desktop installed" || err "Docker Desktop installation failed."
    fi
    info "Start Docker Desktop once from Applications to finish the setup (it asks for permissions)."
    summary; return 0
  fi

  [ -n "$PKG" ] || { err "No supported package manager (apt, dnf, pacman) found."; summary; return 1; }
  ensure_cmd curl curl curl || { summary; return 1; }

  if have docker; then
    skip "Docker installed ($(docker --version 2>/dev/null))"
  elif [ "$PKG" = "pacman" ]; then
    pkg_install docker docker-compose && ok "Docker installed" || err "Docker installation failed."
  else
    # Docker's own convenience script sets up the official repository for
    # Debian, Ubuntu, Fedora, RHEL/CentOS and installs engine, CLI, buildx
    # and the compose plugin.
    download "https://get.docker.com" "$TMP_DIR/get-docker.sh" || { err "Could not download the Docker installer."; summary; return 1; }
    sudo_run "Install Docker (get.docker.com)" sh "$TMP_DIR/get-docker.sh" && ok "Docker installed" || err "Docker installation failed."
  fi

  # Start now and at boot
  if have systemctl && [ -d "$SYSTEMD_RUNTIME" ]; then
    if systemctl is-enabled docker >/dev/null 2>&1 && systemctl is-active docker >/dev/null 2>&1; then
      skip "Docker service enabled and running"
    else
      sudo_run "Enable and start the Docker service" systemctl enable --now docker && ok "Docker service enabled" || err "Could not enable the Docker service."
    fi
  else
    warn "systemd not detected: start the Docker service yourself."
  fi

  # Let the user run docker without sudo (root-equivalent! same as docker group anywhere)
  if [ "$TARGET_USER" = "root" ]; then
    skip "Running as root, no docker group needed"
  elif in_docker_group; then
    skip "$TARGET_USER is in the docker group"
  else
    sudo_run "Add $TARGET_USER to the docker group" usermod -aG docker "$TARGET_USER" && ok "$TARGET_USER added to the docker group (log out and in again to use it)" || err "Could not add $TARGET_USER to the docker group."
  fi
  summary
}

#------------------------------------------------------------------------------
# 10. Action 3 - Nightly update script and schedule (Linux, apt or dnf + systemd)
#------------------------------------------------------------------------------
# --- Private repo access ---------------------------------------------------------
# The nightly-update job lives in a private repository, so it is fetched through
# the GitHub API with a token. The token is looked up in this order:
#   1. PABERT_GITHUB_TOKEN or GITHUB_TOKEN in the environment
#   2. the GitHub CLI, when installed and logged in (gh auth token)
#   3. asked for interactively (input is hidden)
# It lives only in memory (GH_TOKEN_CACHE): never written to the log or to disk,
# and handed to curl through stdin so it does not show up in the process list.
# A fine-grained token with "Contents: Read-only" on the nightly-update repo is enough.
get_github_token() {
  [ -n "$GH_TOKEN_CACHE" ] && return 0
  GH_TOKEN_CACHE="${PABERT_GITHUB_TOKEN:-${GITHUB_TOKEN:-}}"
  if [ -z "$GH_TOKEN_CACHE" ] && have gh && gh auth status >/dev/null 2>&1; then
    GH_TOKEN_CACHE="$(gh auth token 2>/dev/null)"
    [ -n "$GH_TOKEN_CACHE" ] && log_plain INFO "using the token of the GitHub CLI"
  fi
  if [ -z "$GH_TOKEN_CACHE" ] && [ "$ASSUME_YES" -eq 0 ] && [ -r /dev/tty ]; then
    info "The nightly-update job is in a private repository ($NIGHTLY_REPO)."
    info "Create a fine-grained token with read-only 'Contents' access to that repo: https://github.com/settings/personal-access-tokens/new"
    printf '  %s?%s GitHub token (input hidden): ' "$C_ACCENT" "$C_RESET"
    read -r -s GH_TOKEN_CACHE </dev/tty; echo
  fi
  [ -n "$GH_TOKEN_CACHE" ]
}

# fetch_private_file PATH-IN-REPO DEST
#   PABERT_NIGHTLY_LOCAL_DIR=<checkout> takes the file from a local checkout (development/testing).
fetch_private_file() {
  local path="$1" dest="$2" code
  if [ -n "${PABERT_NIGHTLY_LOCAL_DIR:-}" ] && [ -r "$PABERT_NIGHTLY_LOCAL_DIR/$path" ]; then
    log_plain INFO "using local copy $PABERT_NIGHTLY_LOCAL_DIR/$path"
    cp "$PABERT_NIGHTLY_LOCAL_DIR/$path" "$dest"; return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then dry "Fetch $path from private repo $NIGHTLY_REPO"; return 0; fi
  get_github_token || { err "No GitHub token available for the private repo $NIGHTLY_REPO (set PABERT_GITHUB_TOKEN, or run 'gh auth login')."; return 1; }
  log_plain CMD "fetch $NIGHTLY_REPO/$path (ref $NIGHTLY_REF) with a token"
  code=$(printf 'header = "Authorization: Bearer %s"\n' "$GH_TOKEN_CACHE" | curl -sSL --config - \
    -H "Accept: application/vnd.github.raw+json" -H "X-GitHub-Api-Version: 2022-11-28" \
    --retry 2 --connect-timeout 15 -o "$dest" -w '%{http_code}' \
    "https://api.github.com/repos/$NIGHTLY_REPO/contents/$path?ref=$NIGHTLY_REF" 2>>"$LOG_FILE")
  case "$code" in
    200) [ -s "$dest" ] || { err "Empty file received for $path"; return 1; } ;;
    401) err "GitHub rejected the token (expired or invalid)."; GH_TOKEN_CACHE=""; return 1 ;;
    403) err "GitHub refused access (token without permission or rate limited)."; return 1 ;;
    404) err "$path not found in $NIGHTLY_REPO, or the token has no access to that repo."; return 1 ;;
    *)   err "GitHub answered HTTP $code for $path."; return 1 ;;
  esac
}

# Read one KEY from the env file ('' when missing). Needs root to read it.
env_value() {
  priv cat "$NIGHTLY_ENV" 2>/dev/null | sed -n "s/^$1=//p" | head -n1 | tr -d "'\""
}

action_nightly() {
  N_OK=0 N_SKIP=0 N_WARN=0 N_ERR=0
  step "Nightly update script and schedule"
  if [ "$OS" != "linux" ]; then
    err "The nightly update job is Linux only (apt or dnf, plus systemd). It is not available on macOS yet."
    summary; return 1
  fi
  if [ "$PKG" != "apt" ] && [ "$PKG" != "dnf" ]; then
    err "The nightly update script supports apt (Debian/Ubuntu) and dnf (AlmaLinux/Rocky/RHEL/Fedora) only (found: ${PKG:-none})."
    summary; return 1
  fi
  if [ ! -d "$SYSTEMD_RUNTIME" ]; then
    err "systemd is required for the timer but was not detected."
    summary; return 1
  fi
  info "Installs: dockcheck + regctl + jq, /usr/local/bin/nightly-update.sh, systemd timer (daily 04:00)."
  info "Containers are updated through dockcheck as user '$TARGET_USER', then the OS update ($PKG), then a reboot only if needed."
  info "The job itself is fetched from the private repository $NIGHTLY_REPO, so a GitHub token with read access is needed."
  confirm "Continue?" || { info "Cancelled."; return 0; }
  ensure_sudo

  # --- Docker is the prerequisite for the container part ---
  if ! have docker; then
    warn "Docker is not installed. The nightly job needs it to update containers."
    if confirm "Install Docker first (menu option 2)?"; then action_docker; N_OK=0 N_SKIP=0 N_WARN=0 N_ERR=0; fi
    have docker || [ "$DRY_RUN" -eq 1 ] || { err "Docker is still not installed, stopping."; summary; return 1; }
  fi
  if [ "$DRY_RUN" -eq 0 ] && [ "$TARGET_USER" != "root" ] && ! in_docker_group; then
    warn "$TARGET_USER is not in the docker group: dockcheck will fail until you run 'sudo usermod -aG docker $TARGET_USER'."
  fi

  # --- Dependencies ---
  step "Dependencies (curl, jq, regctl, dockcheck)"
  ensure_cmd curl curl curl || { summary; return 1; }
  ensure_cmd jq jq jq || { summary; return 1; }
  # needs-restarting (reboot check) lives in dnf-utils
  [ "$PKG" = "dnf" ] && { ensure_cmd needs-restarting dnf-utils dnf-utils || { summary; return 1; }; }

  if [ -x "$REGCTL_DST" ] || have regctl; then
    skip "regctl installed"
  else
    download "https://github.com/regclient/regclient/releases/latest/download/regctl-linux-${ARCH_GH}" "$TMP_DIR/regctl" || { err "Could not download regctl."; summary; return 1; }
    sudo_run "Install regctl" install -m 755 "$TMP_DIR/regctl" "$REGCTL_DST" && ok "regctl installed" || err "regctl installation failed."
  fi

  if [ -x "$DOCKCHECK_DST" ] || have dockcheck.sh; then
    skip "dockcheck installed"
  else
    download "https://raw.githubusercontent.com/mag37/dockcheck/main/dockcheck.sh" "$TMP_DIR/dockcheck.sh" || { err "Could not download dockcheck."; summary; return 1; }
    # Owned by the user it runs as, because the nightly job passes -u (self-update).
    sudo_run "Install dockcheck" install -m 755 -o "$TARGET_USER" "$TMP_DIR/dockcheck.sh" "$DOCKCHECK_DST" && ok "dockcheck installed" || err "dockcheck installation failed."
  fi
  local dockcheck_path="$DOCKCHECK_DST"
  [ -x "$DOCKCHECK_DST" ] || dockcheck_path="$(command -v dockcheck.sh 2>/dev/null || echo "$DOCKCHECK_DST")"

  # --- Pushover keys / env file ---
  step "Notification settings ($NIGHTLY_ENV)"
  local token="" puser=""
  if [ "$DRY_RUN" -eq 0 ] && priv test -f "$NIGHTLY_ENV" 2>/dev/null; then
    token=$(env_value PUSHOVER_TOKEN); puser=$(env_value PUSHOVER_USER)
  fi
  if [ -n "$token" ] && [ -n "$puser" ]; then
    skip "Pushover keys already present in $NIGHTLY_ENV (kept as they are)"
  else
    info "The nightly job sends a silent Pushover message with the result. Leave empty to skip (the timer is then not enabled)."
    if [ "$DRY_RUN" -eq 1 ]; then
      dry "Ask for Pushover app token and user key"
    elif [ "$ASSUME_YES" -eq 1 ]; then
      token="${PUSHOVER_TOKEN:-}"; puser="${PUSHOVER_USER:-}"
    else
      printf '  %s?%s Pushover app token: ' "$C_ACCENT" "$C_RESET"; read -r -s token </dev/tty; echo
      printf '  %s?%s Pushover user key : ' "$C_ACCENT" "$C_RESET"; read -r -s puser </dev/tty; echo
    fi
    case "$token$puser" in
      *\'*|*\"*|*' '*) err "Keys may not contain quotes or spaces."; token=""; puser="" ;;
    esac
    if [ "$DRY_RUN" -eq 1 ]; then
      dry "Write $NIGHTLY_ENV (chmod 600)"
    else
      local envtmp="$TMP_DIR/nightly-update.env"
      {
        echo "# Written by $DISPLAY_NAME. Sourced by /usr/local/bin/nightly-update.sh. Never put this in git."
        echo "PUSHOVER_TOKEN='$token'"
        echo "PUSHOVER_USER='$puser'"
        echo "DOCKCHECK='$dockcheck_path'"
        echo "DC_USER='$TARGET_USER'"
      } >"$envtmp"
      sudo_run "Write $NIGHTLY_ENV" install -m 600 -o root "$envtmp" "$NIGHTLY_ENV" && ok "$NIGHTLY_ENV written (chmod 600)" || err "Could not write $NIGHTLY_ENV."
    fi
  fi

  # --- Script, service and timer ---
  step "Script and systemd units"
  local f rc changed=0 dst mode
  for f in nightly-update.sh nightly-update.service nightly-update.timer; do
    fetch_private_file "files/$f" "$TMP_DIR/$f" || { err "Could not fetch $f from the private repo."; summary; return 1; }
    case "$f" in
      *.sh) dst="$NIGHTLY_SCRIPT_DST"; mode=750 ;;
      *)    dst="$NIGHTLY_UNIT_DIR/$f"; mode=644 ;;
    esac
    install_if_changed "$TMP_DIR/$f" "$dst" "$mode" 1 nobackup; rc=$?
    case "$rc" in
      0) ok "Installed $dst"; changed=1 ;;
      2) skip "$dst up to date" ;;
      *) err "Could not install $dst" ;;
    esac
  done
  [ "$changed" -eq 1 ] && { sudo_run "systemd daemon-reload" systemctl daemon-reload || err "daemon-reload failed."; }

  # --- Enable the timer (only with notification keys present) ---
  token=""; [ "$DRY_RUN" -eq 0 ] && token=$(env_value PUSHOVER_TOKEN)
  if [ "$DRY_RUN" -eq 1 ]; then
    dry "Enable nightly-update.timer"
  elif [ -z "$token" ]; then
    warn "No Pushover token: timer NOT enabled. Fill in $NIGHTLY_ENV and run: sudo systemctl enable --now nightly-update.timer"
  elif systemctl is-enabled nightly-update.timer >/dev/null 2>&1 && systemctl is-active nightly-update.timer >/dev/null 2>&1; then
    skip "nightly-update.timer enabled and active"
  else
    sudo_run "Enable nightly-update.timer" systemctl enable --now nightly-update.timer && ok "Timer enabled" || err "Could not enable the timer."
  fi
  have systemctl && info "Next run: $(systemctl list-timers nightly-update.timer --no-legend 2>/dev/null | awk '{print $1, $2, $3}' | head -n1)"
  info "Run it now with: sudo systemctl start nightly-update.service   (logs: /var/log/nightly-update/)"
  summary
}

#------------------------------------------------------------------------------
# 11. Summary and menu
#------------------------------------------------------------------------------
summary() {
  printf '\n  %s%s%s done: %s%s ok%s  %s%s skipped%s  %s%s warnings%s  %s%s errors%s\n' \
    "$C_PRIMARY" "$S_DOT" "$C_RESET" \
    "$C_OK" "$N_OK" "$C_RESET" "$C_MUTED" "$N_SKIP" "$C_RESET" \
    "$C_WARN" "$N_WARN" "$C_RESET" "$C_ERR" "$N_ERR" "$C_RESET"
  log_plain INFO "summary: ok=$N_OK skipped=$N_SKIP warnings=$N_WARN errors=$N_ERR"
  printf '  %sLog: %s%s\n' "$C_MUTED" "$LOG_FILE" "$C_RESET"
}

# box_row PLAIN COLORED -> one row of the banner box, padded to the box width.
# PLAIN is the same text without color codes (used only to measure the width).
BOX_W=62
box_row() {
  local plain="$1" colored="$2" pad
  pad=$((BOX_W - ${#plain}))
  [ "$pad" -lt 0 ] && pad=0
  printf '  %s%s%s%s%*s%s%s%s\n' "$C_PRIMARY" "$B_V" "$C_RESET" "$colored" "$pad" "" "$C_PRIMARY" "$B_V" "$C_RESET"
}

draw_menu() {
  [ -t 1 ] && [ "${TERM:-dumb}" != "dumb" ] && clear
  local line="" i=0 sep="$S_SEP" row1 row2
  while [ "$i" -lt "$BOX_W" ]; do line="$line$B_H"; i=$((i + 1)); done

  row1="  $S_DOT $DISPLAY_NAME   $VERSION"
  row2="  $OS_PRETTY $sep $ARCH $sep user $TARGET_USER"
  row2="${row2:0:$((BOX_W - 1))}"      # never let a long distro name break the box

  printf '\n  %s%s%s%s%s\n' "$C_PRIMARY" "$B_TL" "$line" "$B_TR" "$C_RESET"
  box_row "$row1" "  ${C_ACCENT}${S_DOT}${C_RESET} ${C_BOLD}${C_TEXT}${DISPLAY_NAME}${C_RESET}   ${C_MUTED}${VERSION}${C_RESET}"
  box_row "$row2" "${C_MUTED}${row2}${C_RESET}"
  printf '  %s%s%s%s%s\n\n' "$C_PRIMARY" "$B_BL" "$line" "$B_BR" "$C_RESET"

  printf '   %s1%s  %sDefault customizations%s   %sStarship, fastfetch, autosuggest, font%s\n       %s\n\n' "$C_ACCENT$C_BOLD" "$C_RESET" "$C_TEXT" "$C_RESET" "$C_MUTED" "$C_RESET" "$(status_defaults)"
  printf '   %s2%s  %sInstall Docker%s\n       %s\n\n' "$C_ACCENT$C_BOLD" "$C_RESET" "$C_TEXT" "$C_RESET" "$(status_docker)"
  printf '   %s3%s  %sInstall nightly update script and schedule%s\n       %s\n\n' "$C_ACCENT$C_BOLD" "$C_RESET" "$C_TEXT" "$C_RESET" "$(status_nightly)"
  printf '   %s4%s  %sRefresh configs%s   %sPull newer Starship / fastfetch configs from GitHub%s\n\n' "$C_ACCENT$C_BOLD" "$C_RESET" "$C_TEXT" "$C_RESET" "$C_MUTED" "$C_RESET"
  printf '   %sq%s  %sQuit%s\n\n' "$C_MUTED$C_BOLD" "$C_RESET" "$C_MUTED" "$C_RESET"
  [ "$DRY_RUN" -eq 1 ] && printf '   %s%s DRY RUN: nothing will be changed%s\n\n' "$C_WARN" "$S_WARN" "$C_RESET"
}

main_menu() {
  [ -r /dev/tty ] || die "No terminal available for the menu. Pass an action instead: defaults | docker | nightly | refresh"
  local choice
  while true; do
    draw_menu
    printf '  %sChoose an option [1-4, q]:%s ' "$C_PRIMARY" "$C_RESET"
    read -r choice </dev/tty || break
    case "$choice" in
      1) action_defaults; pause ;;
      2) action_docker;   pause ;;
      3) action_nightly;  pause ;;
      4) action_refresh;  pause ;;
      q|Q|0|quit|exit) break ;;
      *) warn "Unknown option '$choice'."; sleep 1 ;;
    esac
  done
  printf '\n  %sBye.%s\n\n' "$C_MUTED" "$C_RESET"
}

usage() {
  cat <<EOF
$DISPLAY_NAME $VERSION

Usage: $SCRIPT_NAME.sh [options] [action]

Actions (without an action the menu is shown):
  defaults   Starship, fastfetch at logon, autosuggestions, FiraCode Nerd Font, btop, fzf, motd, timezone, NTP
  docker     Install Docker
  nightly    Install the nightly update script and schedule (Linux)
  refresh    Compare the installed configs with GitHub and update changed ones

Options:
  --dry-run    Show what would be done, change nothing
  --yes, -y    Do not ask for confirmation
  --no-color   Plain output
  --version    Show the version
  --help, -h   Show this help

Environment: NO_COLOR, PABERT_BRANCH, PABERT_LOCAL_DIR (local checkout for the
configs), PABERT_FORCE_FONTS=1 (install fonts on a headless Linux server),
PABERT_NO_UPDATE=1 (skip the check for a newer script version),
PUSHOVER_TOKEN / PUSHOVER_USER and PABERT_GITHUB_TOKEN (with --yes, for the nightly action).

The nightly action downloads its files from a private GitHub repository: it uses
PABERT_GITHUB_TOKEN / GITHUB_TOKEN, else the GitHub CLI login, else asks for a token.
EOF
}

#------------------------------------------------------------------------------
# 11b. Self update
#      When the script runs from a real file (not the curl one-liner, which is
#      always current), compare its VERSION with the one on GitHub. When newer:
#      replace this file and restart with the same arguments. Silent when
#      offline. Skip with PABERT_NO_UPDATE=1 or when PABERT_LOCAL_DIR is set.
#------------------------------------------------------------------------------

# ver_newer REMOTE LOCAL -> 0 when REMOTE is strictly newer. Format: vYYYYMMDD.N
ver_newer() {
  local r="${1#v}" l="${2#v}" rd ld rn ln
  rd="${r%%.*}"; rn="${r#*.}"; ld="${l%%.*}"; ln="${l#*.}"
  case "$rd$rn$ld$ln" in *[!0-9]*|"") return 1 ;; esac
  [ "$rd" -gt "$ld" ] && return 0
  [ "$rd" -eq "$ld" ] && [ "$rn" -gt "$ln" ] && return 0
  return 1
}

# self_update SCRIPT-PATH ARGS...
self_update() {
  local self="$1" new remote_ver
  shift
  [ "${PABERT_NO_UPDATE:-0}" = "1" ] && return 0
  [ "${PABERT_UPDATED:-0}" = "1" ] && return 0     # just restarted after an update
  [ -n "$LOCAL_SRC" ] && return 0
  [ -f "$self" ] || return 0                      # one-liner: always the latest already
  have curl || return 0

  new="$TMP_DIR/self-update.sh"
  curl -fsSL --connect-timeout 5 --max-time 20 -o "$new" "$RAW_BASE/$SCRIPT_NAME.sh" 2>>"$LOG_FILE" || { log_plain INFO "update check skipped: GitHub not reachable"; return 0; }
  remote_ver=$(grep -m1 '^VERSION="' "$new" 2>/dev/null | cut -d'"' -f2)
  [ -n "$remote_ver" ] || { log_plain WARN "update check: no VERSION found online"; return 0; }
  ver_newer "$remote_ver" "$VERSION" || { log_plain INFO "update check: $VERSION is current (online: $remote_ver)"; return 0; }

  info "A newer version is available: $remote_ver (this is $VERSION)."
  if [ "$DRY_RUN" -eq 1 ]; then dry "Would update $self and restart"; return 0; fi
  confirm "Update $self and restart?" || { info "Continuing with $VERSION."; return 0; }

  bash -n "$new" 2>>"$LOG_FILE" || { warn "The downloaded version has a syntax error, not updating."; return 0; }
  [ -w "$self" ] && [ -w "$(dirname "$self")" ] || { warn "No write permission on $self, update it manually."; return 0; }
  cp -p "$self" "$self.pabert-bak" 2>/dev/null
  chmod --reference="$self" "$new" 2>/dev/null || chmod 755 "$new"
  cp -p "$new" "$self.pabert-new" && mv -f "$self.pabert-new" "$self" || { err "Could not replace $self."; rm -f "$self.pabert-new"; return 0; }
  ok "Updated to $remote_ver (previous version kept as $self.pabert-bak). Restarting..."
  cleanup
  PABERT_UPDATED=1 exec bash "$self" "$@"
}

#------------------------------------------------------------------------------
# 12. Main
#------------------------------------------------------------------------------
main() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --dry-run) DRY_RUN=1 ;;
      --yes|-y) ASSUME_YES=1 ;;
      --no-color) USE_COLOR=0 ;;
      --version) echo "$DISPLAY_NAME $VERSION"; exit 0 ;;
      --help|-h) usage; exit 0 ;;
      defaults|docker|nightly|refresh) ACTION="$arg" ;;
      *) echo "Unknown argument: $arg (try --help)" >&2; exit 2 ;;
    esac
  done

  setup_colors

  # Log file named like the script. Next to the script when it is a real file
  # in a writable folder, otherwise in the home directory (one-liner usage).
  local src_dir=""
  if [ -f "${BASH_SOURCE[0]:-}" ]; then src_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; fi
  if [ -n "$src_dir" ] && [ -w "$src_dir" ]; then LOG_FILE="$src_dir/$SCRIPT_NAME.log"; else LOG_FILE="${HOME:-/tmp}/$SCRIPT_NAME.log"; fi
  : >>"$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/$SCRIPT_NAME.log"

  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pabert.XXXXXX")" || { echo "Cannot create a temp directory." >&2; exit 1; }
  trap cleanup EXIT
  trap 'printf "\n"; warn "Interrupted."; cleanup; exit 130' INT TERM

  self_update "${BASH_SOURCE[0]:-}" "$@"

  detect_platform
  init_user
  [ "$OS" = "macos" ] && find_brew

  log_plain INFO "===== $DISPLAY_NAME $VERSION started: $OS_PRETTY $ARCH user=$TARGET_USER dry_run=$DRY_RUN action=${ACTION:-menu} ====="

  case "$ACTION" in
    defaults) action_defaults ;;
    docker)   action_docker ;;
    nightly)  action_nightly ;;
    refresh)  action_refresh ;;
    *)        main_menu ;;
  esac
  log_plain INFO "===== finished ====="
}

# Set PABERT_SOURCE_ONLY=1 to load the functions without running (used for testing).
[ "${PABERT_SOURCE_ONLY:-0}" = "1" ] || main "$@"
