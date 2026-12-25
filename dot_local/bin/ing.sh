#!/bin/sh
# POSIX sh: must run under dash / busybox ash (curl ... | sh on Alpine has no bash)
set -eu

# Cloud startup scripts and systemd units run without HOME; under `set -u` the
# first use would abort with "HOME: parameter not set".
if [ -z "${HOME:-}" ]; then
  HOME="$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6)"
  [ -n "$HOME" ] || HOME="$(awk -F: -v u="$(id -u)" '$3==u{print $6; exit}' /etc/passwd 2>/dev/null)"
  # no getent and no passwd entry (macOS): ~user asks the directory service
  if [ -z "$HOME" ]; then
    _u="$(id -un)"
    case "$_u" in
      *[!A-Za-z0-9._-]*|"") ;;
      *) _h="$(eval "echo ~$_u")"; case "$_h" in /*) HOME="$_h" ;; esac ;;
    esac
  fi
  [ -n "$HOME" ] || { [ "$(id -u)" -eq 0 ] && HOME=/root; }
  [ -n "$HOME" ] || { echo "[ing] FATAL: HOME is not set and can't be looked up"; exit 1; }
  export HOME
  echo "[ing] HOME was unset — using $HOME"
fi

DEFAULT_GITHUB_USERNAME=rgr4y

# ── Parse flags ──────────────────────────────────────────────────────────────
AUTO=0
PROFILE=""
GITHUB_USERNAME=""

while [ $# -gt 0 ]; do
  case "$1" in
    --auto) AUTO=1; shift ;;
    --tiny) PROFILE="tiny"; shift ;;
    --lite) PROFILE="lite"; shift ;;
    --full) PROFILE="full"; shift ;;
    --user) [ $# -ge 2 ] || { echo "[ing] --user requires an argument"; exit 1; }
            GITHUB_USERNAME="$2"; shift 2 ;;
    -h|--help)
      echo "Usage: ing.sh [--auto] [--tiny|--lite|--full] [--user NAME]"
      echo "  --auto   Non-interactive (no prompts, uses defaults)"
      echo "  --tiny   Embedded profile (no zi, no tmux, no extras)"
      echo "  --lite   Lightweight profile (zi core plugins, no tmux)"
      echo "  --full   Full profile (everything; default in interactive mode)"
      echo "  --user   GitHub username (default: ${DEFAULT_GITHUB_USERNAME})"
      exit 0 ;;
    *) echo "[ing] unknown flag: $1"; exit 1 ;;
  esac
done

# ── Detect constrained hardware (armv6/armv7, opkg/apk) → default tiny ─────
IS_TINY=0
case "$(uname -m 2>/dev/null)" in
  armv6*|armv7*|armhf) IS_TINY=1 ;;
esac
command -v opkg >/dev/null 2>&1 && IS_TINY=1
command -v apk >/dev/null 2>&1 && IS_TINY=1

# ── Detect system capabilities (once, up front) ─────────────────────────────
CAN_INSTALL=0
SUDO=""

if [ "$(id -u)" -eq 0 ]; then
  CAN_INSTALL=1
elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
  CAN_INSTALL=1
  SUDO="sudo"
fi

PM=""
INSTALL=""
_APT_UPDATED=0

if command -v apk >/dev/null 2>&1; then
  PM="apk"
  INSTALL="$SUDO apk add --no-cache"
elif command -v apt-get >/dev/null 2>&1; then
  PM="apt"
  INSTALL="$SUDO apt-get install -y"
elif command -v yum >/dev/null 2>&1; then
  PM="yum"
  INSTALL="$SUDO yum install -y"
elif command -v pacman >/dev/null 2>&1; then
  PM="pacman"
  INSTALL="$SUDO pacman -S --noconfirm"
elif command -v brew >/dev/null 2>&1; then
  PM="brew"
  INSTALL="brew install"
  CAN_INSTALL=1
fi

_try_install() {
  [ "$CAN_INSTALL" -eq 1 ] && [ -n "$PM" ] || return 1
  echo "[ing] installing $1..."
  if [ "$PM" = "apt" ] && [ "$_APT_UPDATED" -eq 0 ]; then
    $SUDO apt-get update -qq
    _APT_UPDATED=1
  fi
  $INSTALL "$1"
}

echo "[ing] system: pm=${PM:-none} sudo=${CAN_INSTALL}"

# read with 10s timeout where the shell supports -t (bash, busybox ash);
# dash has no -t, so it waits indefinitely there.
# shellcheck disable=SC3045  # read -t is guarded by the probe
_ask() {
  if (read -t 0 _x </dev/null) 2>/dev/null || [ $? -eq 1 ]; then
    read -r -t 10 "$1" </dev/tty
  else
    read -r "$1" </dev/tty
  fi
}

# ── Prompts (skipped in --auto) ──────────────────────────────────────────────
if [ "$AUTO" -eq 1 ]; then
  GITHUB_USERNAME="${GITHUB_USERNAME:-$DEFAULT_GITHUB_USERNAME}"
  if [ -z "$PROFILE" ]; then
    [ $IS_TINY -eq 1 ] && PROFILE="tiny" || PROFILE="full"
  fi
else
  if [ -z "$GITHUB_USERNAME" ]; then
    if [ -t 0 ] && [ -r /dev/tty ]; then
      printf "[ing] GitHub username (default: %s): " "$DEFAULT_GITHUB_USERNAME" > /dev/tty
      _ask GITHUB_USERNAME || printf '\n[ing] timed out — using default\n' > /dev/tty
    fi
    GITHUB_USERNAME="${GITHUB_USERNAME:-$DEFAULT_GITHUB_USERNAME}"
  fi

  if [ -z "$PROFILE" ]; then
    _choice=""
    # Preselect tiny on constrained hardware, else full
    if [ $IS_TINY -eq 1 ]; then _default_choice=1; _default_name=tiny
    else _default_choice=3; _default_name=full; fi
    if [ -t 0 ] && [ -r /dev/tty ]; then
      {
        echo "[ing] Choose your setup:"
        echo "  1) Tiny — embedded: no zi, no tmux, no extras"
        echo "  2) Lite — zi core plugins, no tmux"
        echo "  3) Full — everything (recommended for capable systems)"
        printf "[ing] Enter 1-3 (default: %s in 10s): " "$_default_name"
      } > /dev/tty
      _ask _choice || printf '\n[ing] timed out — defaulting to %s\n' "$_default_name" > /dev/tty
    fi
    case "${_choice:-$_default_choice}" in
      1|tiny|TINY|Tiny|bare|BARE|Bare) PROFILE="tiny" ;;
      2|lite|LITE|Lite) PROFILE="lite" ;;
      3|full|FULL|Full) PROFILE="full" ;;
      *) PROFILE="$_default_name" ;;
    esac
  fi
fi

echo "[ing] GitHub → ${GITHUB_USERNAME}"
echo "[ing] Profile → ${PROFILE}"

# ── Gate: git (hard requirement) ─────────────────────────────────────────────
if ! command -v git >/dev/null 2>&1; then
  echo "[ing] git not found — attempting install..."
  if ! _try_install git; then
    echo "[ing] FATAL: can't install git (no package manager or no sudo)"
    echo "[ing] install git manually and re-run"
    exit 1
  fi
fi
echo "[ing] git ✓"

# ── Gate: curl (chezmoi installer + version check; minimal Alpine lacks it) ─
if ! command -v curl >/dev/null 2>&1; then
  if ! _try_install curl; then
    echo "[ing] FATAL: can't install curl (no package manager or no sudo)"
    exit 1
  fi
fi

# ── chezmoi ──────────────────────────────────────────────────────────────────
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac

# measured before chezmoi lands so its own size doesn't count
_free_kb="$(df -Pk "$HOME" 2>/dev/null | awk 'NR==2{print $4}')"
_LOW_DISK=0
[ -n "$_free_kb" ] && [ "$_free_kb" -lt 1048576 ] && _LOW_DISK=1

_install_chezmoi() {
  mkdir -p "$HOME/.local/bin"
  # get.chezmoi.io calls `install -d DIR` / `install -- SRC DIR/`; busybox
  # builds (OpenWrt, slim Alpine) may lack the applet, so shim it on PATH.
  _shim=""
  if ! command -v install >/dev/null 2>&1; then
    _shim="$(mktemp -d)"
    cat > "$_shim/install" <<'SHIM'
#!/bin/sh
[ "$1" = -d ] && { shift; exec mkdir -p "$@"; }
[ "$1" = -- ] && shift
cp "$1" "$2" && chmod 755 "$2/${1##*/}"
SHIM
    chmod 755 "$_shim/install"
    echo "[ing] no 'install' binary — using cp shim"
  fi
  PATH="${_shim:+$_shim:}$PATH" sh -c "$(curl -fsLS https://get.chezmoi.io)" -- -b "$HOME/.local/bin"
  [ -z "$_shim" ] || rm -rf "$_shim"
  # root: system-wide binary instead of /root/.local/bin. OpenWrt's PATH has
  # no /usr/local/bin, so take the first system dir that's actually on PATH.
  if [ "$(id -u)" -eq 0 ]; then
    case ":$PATH:" in
      *:/usr/local/bin:*) _cm_dir=/usr/local/bin ;;
      *) _cm_dir=/usr/bin ;;
    esac
    mv -f "$HOME/.local/bin/chezmoi" "$_cm_dir/chezmoi"
    echo "[ing] chezmoi → $_cm_dir"
  fi
  hash -r
}

if ! command -v chezmoi >/dev/null 2>&1; then
  echo "[ing] chezmoi not found — installing..."
  _install_chezmoi
else
  _chezmoi_bin="$(command -v chezmoi)"
  if find "$_chezmoi_bin" -mtime +365 -print -quit 2>/dev/null | grep -q .; then
    _cur="$(chezmoi --version 2>/dev/null | grep -o 'v[0-9][0-9.]*' | head -1)"
    _lat="$(curl -fsL https://api.github.com/repos/twpayne/chezmoi/releases/latest 2>/dev/null \
            | grep -o '"tag_name": *"[^"]*"' | head -1 | grep -o 'v[0-9][0-9.]*')" || true
    if [ -n "$_lat" ] && [ "$_cur" != "$_lat" ]; then
      echo "[ing] chezmoi ${_cur} → ${_lat} — upgrading..."
      _install_chezmoi
    else
      echo "[ing] chezmoi ${_cur:-unknown} is latest"
    fi
  else
    echo "[ing] chezmoi up to date ($(chezmoi --version 2>&1 | head -1))"
  fi
fi
echo "[ing] chezmoi ✓"

# ── Gate: zsh (install early so we can exec into it) ────────────────────────
HAS_ZSH=0

if command -v zsh >/dev/null 2>&1; then
  HAS_ZSH=1
else
  echo "[ing] zsh not found — attempting install..."
  if _try_install zsh && command -v zsh >/dev/null 2>&1; then
    HAS_ZSH=1
  else
    echo "[ing] WARNING: can't install zsh — shell customization skipped"
  fi
fi

if [ "$HAS_ZSH" -eq 1 ]; then
  echo "[ing] zsh ✓"
  ZSH_PATH="$(command -v zsh)"
  if [ "${SHELL:-}" != "$ZSH_PATH" ]; then
    # busybox has no chsh; Alpine ships it in shadow
    command -v chsh >/dev/null 2>&1 || _try_install shadow || true
    if [ "$CAN_INSTALL" -eq 1 ] && command -v chsh >/dev/null 2>&1; then
      # busybox may lack whoami; id -un is POSIX
      if $SUDO chsh -s "$ZSH_PATH" "$(id -un)"; then
        echo "[ing] default shell → zsh"
      else
        echo "[ing] WARNING: chsh failed — run manually: chsh -s $ZSH_PATH"
      fi
    else
      echo "[ing] no sudo — run manually: chsh -s $ZSH_PATH"
    fi
  fi
fi

# ── sshd: accept LC_* (agents ssh in with LC_CLAUDE_CODE → ~/.zshenv hands
# them bash). Debian/macOS ship `AcceptEnv LANG LC_*`; upstream OpenSSH
# (e.g. OpenWrt's package) accepts nothing. OpenSSH only; dropbear skipped.
_sshd_acceptenv() {
  # root or passwordless sudo (CAN_INSTALL alone is also true for linuxbrew)
  [ "$(uname -s)" = Linux ] && { [ "$(id -u)" -eq 0 ] || [ -n "$SUDO" ]; } || return 0
  _sshd="$(command -v sshd 2>/dev/null || true)"
  [ -n "$_sshd" ] || { [ -x /usr/sbin/sshd ] && _sshd=/usr/sbin/sshd; } || return 0
  _cfg=/etc/ssh/sshd_config
  [ -f "$_cfg" ] || return 0
  if ! _eff="$($SUDO "$_sshd" -T 2>/dev/null)"; then
    echo "[ing] sshd -T failed — leaving AcceptEnv alone"; return 0
  fi
  if printf '%s\n' "$_eff" | grep -qi -E '^acceptenv (LC_\*|LC_CLAUDE_CODE)$'; then
    echo "[ing] sshd AcceptEnv LC_* ✓"; return 0
  fi

  _line='AcceptEnv LANG LC_*'
  _dropin=/etc/ssh/sshd_config.d/10-ing-acceptenv.conf
  if grep -q -E '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' "$_cfg" \
     && [ -d /etc/ssh/sshd_config.d ]; then
    _undo="$SUDO rm -f $_dropin"
    printf '# ing.sh: locale + LC_CLAUDE_CODE passthrough\n%s\n' "$_line" \
      | $SUDO tee "$_dropin" >/dev/null
  else
    # global keyword: must land before the first Match block
    $SUDO cp -p "$_cfg" "$_cfg.bak-ing"
    _undo="$SUDO cp -p $_cfg.bak-ing $_cfg"
    _tmp="$(mktemp)"
    awk -v l="$_line" '!d && /^[[:space:]]*Match[[:space:]]/ {print "# ing.sh: locale + LC_CLAUDE_CODE passthrough"; print l; d=1}
                       {print} END {if (!d) {print "# ing.sh: locale + LC_CLAUDE_CODE passthrough"; print l}}' \
      "$_cfg" > "$_tmp"
    $SUDO sh -c "cat '$_tmp' > '$_cfg'"
    rm -f "$_tmp"
  fi
  if ! $SUDO "$_sshd" -t; then
    $_undo; echo "[ing] WARNING: sshd -t rejected AcceptEnv — reverted"; return 0
  fi

  # Reload for new connections; existing sessions are untouched.
  _pid="$(printf '%s\n' "$_eff" | awk 'tolower($1)=="pidfile"{print $2}')"
  if [ -n "$_pid" ] && [ -s "$_pid" ] && $SUDO kill -HUP "$(cat "$_pid")" 2>/dev/null; then
    echo "[ing] sshd AcceptEnv LC_* added, sshd reloaded ✓"
  else
    echo "[ing] sshd AcceptEnv LC_* added — reload sshd to apply"
  fi
}
_sshd_acceptenv

# ── chezmoi apply (dotfiles only — skip heavy package scripts) ──────────────
# Clone transport. A forwarded agent that GitHub accepts → ssh. Otherwise https;
# if git lacks its https helper (OpenWrt splits it into git-http), chezmoi's
# builtin go-git clones https with no helper at all.
_SSH_INIT=""
if [ -n "${SSH_AUTH_SOCK:-}" ] && command -v ssh >/dev/null 2>&1; then
  mkdir -p "$HOME/.ssh"
  case "$(readlink "$(command -v ssh)" 2>/dev/null)" in
    # dropbear dbclient: -y accepts GitHub's host key on first connect
    *dropbear*|*dbclient*) GIT_SSH_COMMAND="ssh -y" ;;
    *) GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new -o BatchMode=yes" ;;
  esac
  # simple: git won't add `-o SendEnv=GIT_PROTOCOL`, which dbclient rejects
  export GIT_SSH_COMMAND GIT_SSH_VARIANT=simple
  _to=""; command -v timeout >/dev/null 2>&1 && _to="timeout 15"
  if $_to $GIT_SSH_COMMAND -T git@github.com </dev/null 2>&1 | grep -q "successfully authenticated"; then
    _SSH_INIT="--ssh"
    echo "[ing] forwarded ssh agent accepted by GitHub — cloning over ssh"
  else
    unset GIT_SSH_COMMAND GIT_SSH_VARIANT
  fi
fi
_BUILTIN_GIT=""
if [ -z "$_SSH_INIT" ] && [ ! -x "$(git --exec-path)/git-remote-https" ]; then
  _BUILTIN_GIT="useBuiltinGit: true"
  echo "[ing] git has no https helper — using chezmoi builtin git"
fi

CHEZMOI_DATA="$HOME/.config/chezmoi/chezmoi.yaml"
mkdir -p "$(dirname "$CHEZMOI_DATA")"
cat > "$CHEZMOI_DATA" <<EOF
${_BUILTIN_GIT}
data:
  profile: ${PROFILE}
EOF

_DOTFILES_CHANGED=0
if [ -d "$HOME/.local/share/chezmoi/.git" ]; then
  if _cm_out="$(chezmoi update --exclude=scripts 2>&1)"; then
    [ -z "$_cm_out" ] || _DOTFILES_CHANGED=1
  else
    echo "[ing] WARNING: chezmoi update failed (ssh remote without agent?): $_cm_out"
  fi
else
  # shellcheck disable=SC2086  # _SSH_INIT is empty or a single flag
  chezmoi init $_SSH_INIT "$GITHUB_USERNAME"
  chezmoi apply --exclude=scripts
  _DOTFILES_CHANGED=1
fi
echo "[ing] dotfiles deployed ✓"

_preinstall_zi_plugins() {
  [ "$HAS_ZSH" -eq 1 ] || return 0
  [ -f "$HOME/.zshrc.zi.zsh" ] || return 0

  _zi_log="$HOME/.zi-preinstall.log"
  _zi_lock="$HOME/.zi-preinstall.lock"

  (
    trap '' HUP
    if ! mkdir "$_zi_lock" 2>/dev/null; then
      exit 0
    fi
    trap 'rmdir "$_zi_lock"' EXIT

    export GIT_TERMINAL_PROMPT=0
    zsh -f "$HOME/.zshrc.zi.zsh"
  ) >"$_zi_log" 2>&1 &
}

_preinstall_zi_plugins

# ── Cleanup + banner ────────────────────────────────────────────────────────
printf '\n'
cat <<'FART'
[0;1;35;95moo[0;1;31;91moo[0m            [0;1;33;93moo[0;1;32;92moo[0m   [0;1;34;94m.[0;1;35;95mo8[0;1;31;91m8o[0;1;33;93m.[0m                            [0;1;36;96m.[0m   
[0;1;31;91m`8[0;1;33;93m88[0m            [0;1;32;92m`8[0;1;36;96m88[0m   [0;1;35;95m8[0;1;31;91m88[0m [0;1;33;93m`[0;1;32;92m"[0m                          [0;1;36;96m.[0;1;34;94mo8[0m   
 [0;1;33;93m8[0;1;32;92m88[0m   [0;1;34;94m.[0;1;35;95moo[0;1;31;91moo[0;1;33;93mo.[0m   [0;1;36;96m8[0;1;34;94m88[0m  [0;1;31;91mo8[0;1;33;93m88[0;1;32;92moo[0m       [0;1;31;91m.[0;1;33;93moo[0;1;32;92moo[0;1;36;96m.[0m   [0;1;35;95moo[0;1;31;91moo[0m [0;1;33;93md[0;1;32;92m8b[0m [0;1;36;96m.[0;1;34;94mo8[0;1;35;95m88[0;1;31;91moo[0m 
 [0;1;32;92m8[0;1;36;96m88[0m  [0;1;35;95md8[0;1;31;91m8'[0m [0;1;33;93m`[0;1;32;92m88[0;1;36;96mb[0m  [0;1;34;94m8[0;1;35;95m88[0m   [0;1;33;93m8[0;1;32;92m88[0m        [0;1;33;93m`P[0m  [0;1;36;96m)8[0;1;34;94m8b[0m  [0;1;31;91m`8[0;1;33;93m88[0;1;32;92m""[0;1;36;96m8P[0m   [0;1;35;95m8[0;1;31;91m88[0m   
 [0;1;36;96m8[0;1;34;94m88[0m  [0;1;31;91m88[0;1;33;93m8[0m   [0;1;36;96m88[0;1;34;94m8[0m  [0;1;35;95m8[0;1;31;91m88[0m   [0;1;32;92m8[0;1;36;96m88[0m         [0;1;32;92m.[0;1;36;96moP[0;1;34;94m"8[0;1;35;95m88[0m   [0;1;33;93m8[0;1;32;92m88[0m       [0;1;31;91m8[0;1;33;93m88[0m   
 [0;1;34;94m8[0;1;35;95m88[0m  [0;1;33;93m88[0;1;32;92m8[0m   [0;1;34;94m88[0;1;35;95m8[0m  [0;1;31;91m8[0;1;33;93m88[0m   [0;1;36;96m8[0;1;34;94m88[0m    [0;1;33;93m.o[0;1;32;92m.[0m [0;1;36;96md8[0;1;34;94m([0m  [0;1;35;95m8[0;1;31;91m88[0m   [0;1;32;92m8[0;1;36;96m88[0m       [0;1;33;93m8[0;1;32;92m88[0m [0;1;36;96m.[0m 
[0;1;35;95mo8[0;1;31;91m88[0;1;33;93mo[0m [0;1;32;92m`Y[0;1;36;96m8b[0;1;34;94mod[0;1;35;95m8P[0;1;31;91m'[0m [0;1;33;93mo8[0;1;32;92m88[0;1;36;96mo[0m [0;1;34;94mo8[0;1;35;95m88[0;1;31;91mo[0m   [0;1;32;92mY8[0;1;36;96mP[0m [0;1;34;94m`Y[0;1;35;95m88[0;1;31;91m8"[0;1;33;93m"8[0;1;32;92mo[0m [0;1;36;96md8[0;1;34;94m88[0;1;35;95mb[0m      [0;1;32;92m"[0;1;36;96m88[0;1;34;94m8"[0m 
FART

printf '\n'

rm -f "$HOME/.ing-bootstrap.done"
rm -f "$HOME/.zlogin"

# ── Package scripts (async if interactive, sync otherwise) ──────────────────
# install.linux.sh and the fnm installer are bash scripts.
_run_scripts() {
  DEBIAN_FRONTEND=noninteractive chezmoi apply || echo "[ing] WARNING: chezmoi apply failed"
  _cleanup_chezmoi
}

# <1GB free: chezmoi (~40MB) is bootstrap-only; re-running ing.sh reinstalls it.
_cleanup_chezmoi() {
  [ "$_LOW_DISK" -eq 1 ] || return 0
  _cm="$(command -v chezmoi)" || return 0
  rm -f "$_cm" && echo "[ing] low disk (${_free_kb}KB free) — removed $_cm"
}

if ! command -v bash >/dev/null 2>&1 && ! _try_install bash; then
  echo "[ing] WARNING: no bash and can't install it — skipping package scripts"
  _cleanup_chezmoi
elif [ -t 0 ]; then
  echo "[ing] installing packages in background (log: ~/.ing-install.log)..."
  ( trap '' HUP; _run_scripts ) >"$HOME/.ing-install.log" 2>&1 &
else
  echo "[ing] installing packages..."
  _run_scripts
fi

# ── Launch shell ────────────────────────────────────────────────────────────
_parent_comm="$(ps -p "$PPID" -o comm= 2>/dev/null || true)"
_zsh_already_active=0
case "$_parent_comm" in *zsh*) _zsh_already_active=1 ;; esac

if [ -n "${SSH_TTY:-}" ] && [ -z "${TMUX:-}" ] && [ "$_zsh_already_active" -eq 0 ]; then
  echo "[ing] bootstrap complete; disconnecting so you can reconnect..."
  sleep 1
  kill -HUP "$PPID"
  exit 0
fi

if [ "$HAS_ZSH" -eq 1 ] && [ "${_DOTFILES_CHANGED:-0}" -eq 1 ]; then
  if [ "$_zsh_already_active" -eq 1 ]; then
    echo "[ing] zsh already running — run 'source ~/.zshrc' to reload config"
  elif [ -t 1 ] && [ -r /dev/tty ]; then
    # Under `curl ... | sh` stdin is the script. A zsh that inherits it would run
    # whatever is left of the pipe and exit, so hand it the terminal instead.
    echo "[ing] launching fresh zsh..."
    exec zsh -l </dev/tty
  fi
fi
