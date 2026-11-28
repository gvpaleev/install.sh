#!/usr/bin/env bash
#
# install.sh - install a base set of admin utilities on Debian/Ubuntu (Linux amd64).
#
# Quick start:
#   curl -fsSL https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh | sudo bash
#
# See README.md for options and examples.
#
set -Eeuo pipefail

PROG="install.sh"
SCRIPT_URL="https://raw.githubusercontent.com/gvpaleev/install.sh/trunk/install.sh"
NVM_INSTALL_URL="https://raw.githubusercontent.com/nvm-sh/nvm/v0.41.0/install.sh"
DENO_INSTALL_URL="https://deno.land/install.sh"
VSCODE_SERVER_API="https://update.code.visualstudio.com/api/update/server-linux-x64/stable/latest"

DEFAULT_PACKAGES=(
  jq
  wget
  git
  vim
  neovim
  htop
  tmux
  unzip
  zip
  net-tools
  dnsutils
  traceroute
  ncdu
  zsh
  # runtime libraries for node (libatomic), deno and the VS Code Server
  ca-certificates
  libatomic1
  libstdc++6
)

# Tools that are not shipped as Debian/Ubuntu packages and are installed with
# their own installers, in the home directory of the invoking user.
# The order matters: oh-my-zsh creates ~/.zshrc, nvm then patches the profile
# of the login shell.
DEFAULT_EXTRAS=(
  oh-my-zsh
  nvm
  node-lts
  lazynvim
  deno
  opencode
  vscode-server
)

APT_OPTS=(
  -o Acquire::Retries=3
  -o DPkg::Lock::Timeout=120
  -o Dpkg::Options::=--force-confdef
  -o Dpkg::Options::=--force-confold
)

DRY_RUN=0
SKIP_UPDATE=0
VERBOSE=0
USE_DEFAULTS=0
EXTRAS_ENABLED=1
CHSH=1
YES=0
INTERACTIVE=1
MENU_SELECTED=0
APT_UPDATED=0

PACKAGES=()
EXTRA_PACKAGES=()
REQUESTED_EXTRAS=()
ALREADY_INSTALLED=()
TO_INSTALL=()
UNAVAILABLE=()
INSTALLED_NOW=()
FAILED=()
SKIPPED_SOURCES=()
EXTRAS_SELECTED=()
INSTALLED_EXTRAS=()
ALREADY_EXTRAS=()
FAILED_EXTRAS=()
SELECTED_PACKAGES=()
SELECTED_EXTRAS=()
MENU_WHIP=()
MENU_INDEX_TAGS=()
MENU_TAGS=()

SYSTEM_LABEL=""
TUI_OUTPUT=""
TUI_ERROR=""
TUI_STATUS=0

TARGET_USER=""
TARGET_HOME=""
TARGET_SHELL=""

APT_LAST_ERROR=""

if [[ -t 2 ]]; then
  C_RESET=$'\033[0m'
  C_INFO=$'\033[1;34m'
  C_OK=$'\033[1;32m'
  C_WARN=$'\033[1;33m'
  C_ERR=$'\033[1;31m'
else
  C_RESET=''
  C_INFO=''
  C_OK=''
  C_WARN=''
  C_ERR=''
fi

log() { printf '%s[%s]%s %s\n' "$C_INFO" "$PROG" "$C_RESET" "$*" >&2; }
ok() { printf '%s[%s]%s %s\n' "$C_OK" "$PROG" "$C_RESET" "$*" >&2; }
warn() { printf '%s[%s]%s %s\n' "$C_WARN" "$PROG" "$C_RESET" "$*" >&2; }
err() { printf '%s[%s]%s %s\n' "$C_ERR" "$PROG" "$C_RESET" "$*" >&2; }

# Spinner for the long steps: shows what is happening and how long it takes.
SPINNER_PID=""
SPINNER_FILE=""
SPINNER_DEPTH=0

spinner_loop() {
  trap 'exit 0' TERM INT
  set +e
  # shellcheck disable=SC1003  # the backslash is a literal frame
  local frames='|/-\'
  local index=0
  local started=$SECONDS
  while :; do
    printf '\r\033[K%s %s (%ss)' "${frames:index++%4:1}" \
      "$(cat "$SPINNER_FILE" 2>/dev/null)" "$((SECONDS - started))" >&2
    sleep 0.2 2>/dev/null || sleep 1
  done
}

spinner_text() {
  if [[ -n $SPINNER_FILE ]]; then
    printf '%s' "$1" >"$SPINNER_FILE"
  fi
}

spinner_start() {
  local text=$1
  SPINNER_DEPTH=$((SPINNER_DEPTH + 1))

  if [[ ! -t 2 ]]; then
    log "$text"
    return 0
  fi
  if ((SPINNER_DEPTH > 1)); then
    spinner_text "$text"
    return 0
  fi

  # The description is printed first, so it stays visible even if the spinner
  # cannot be drawn on this terminal.
  printf '%s[%s]%s %s' "$C_INFO" "$PROG" "$C_RESET" "$text" >&2

  SPINNER_FILE=$(mktemp)
  printf '%s' "$text" >"$SPINNER_FILE"
  (spinner_loop) &
  SPINNER_PID=$!
  disown "$SPINNER_PID" 2>/dev/null || true

  sleep 0.3
  if ! kill -0 "$SPINNER_PID" 2>/dev/null; then
    # the spinner died, keep the description as a normal line
    SPINNER_PID=""
    if [[ -n $SPINNER_FILE ]]; then
      rm -f "$SPINNER_FILE"
      SPINNER_FILE=""
    fi
    printf '\n' >&2
    log "$text"
  fi
}

spinner_stop() {
  if ((SPINNER_DEPTH > 0)); then
    SPINNER_DEPTH=$((SPINNER_DEPTH - 1))
  fi
  if ((SPINNER_DEPTH > 0)); then
    return 0
  fi
  if [[ -n $SPINNER_PID ]]; then
    kill "$SPINNER_PID" 2>/dev/null || true
    wait "$SPINNER_PID" 2>/dev/null || true
    SPINNER_PID=""
    if [[ -n $SPINNER_FILE ]]; then
      rm -f "$SPINNER_FILE"
      SPINNER_FILE=""
    fi
    printf '\r\033[K'
  fi
}

die() {
  err "$*"
  exit 1
}

platform_die() {
  err "$*"
  exit 3
}

# shellcheck disable=SC2329  # invoked via the ERR trap below
on_error() {
  local exit_code=$1 line=$2 command=$3
  spinner_stop
  err "Command failed with exit code ${exit_code} at line ${line}: ${command}"
}
trap 'on_error $? "$LINENO" "$BASH_COMMAND"' ERR
trap 'spinner_stop' EXIT

have() {
  command -v "$1" >/dev/null 2>&1
}

usage() {
  cat <<EOF
$PROG - install base admin utilities on Proxmox VE or Debian 13 (Linux amd64)

Usage:
  $PROG [options] [tool ...]

Without arguments and without --yes the script shows a checklist and installs
only what you select.

Positional arguments are the tools to install: a package name (jq, neovim) or
an extra name (${DEFAULT_EXTRAS[*]}). Only the listed tools are installed.

Supported systems:
  Proxmox VE, Debian 13

Default packages:
  ${DEFAULT_PACKAGES[*]}

Extras (installed with their own installers, in the home of the invoking user):
  ${DEFAULT_EXTRAS[*]}

Options:
  -h, --help         Show this help and exit
      --list         Print the default package list (one per line) and exit
  -n, --dry-run      Show the install plan without changing the system
      --skip-update  Do not run apt-get update
      --defaults     Install the default set plus the given packages
  -v, --verbose      Stream full apt-get output
  -y, --yes          Do not show the menu, install the default set
      --no-extras    Skip the extras (${DEFAULT_EXTRAS[*]})
      --extras LIST  Install only the listed extras (comma separated)
      --no-chsh      Do not make zsh the default shell of the target user

Examples:
  # interactive checklist
  curl -fsSL $SCRIPT_URL | sudo bash

  # specific tools: packages and extras
  curl -fsSL $SCRIPT_URL | sudo bash -s -- neovim lazynvim deno

  # default set without the menu
  curl -fsSL $SCRIPT_URL | sudo bash -s -- --yes

  # default set plus nginx
  curl -fsSL $SCRIPT_URL | sudo bash -s -- --defaults nginx

Exit codes:
  0  success (or nothing to do)
  1  runtime error, failed or unavailable packages
  2  usage error
  3  unsupported platform
EOF
}

check_bash() {
  if ((BASH_VERSINFO[0] < 4)); then
    die "bash 4 or newer is required (found ${BASH_VERSION:-unknown})"
  fi
}

# Reads a single key of /etc/os-release without sourcing the file, so the
# environment of the script is not touched.
os_release_field() {
  local key=$1 value
  if [[ ! -r /etc/os-release ]]; then
    return 0
  fi
  value=$(sed -n "s/^${key}=//p" /etc/os-release | head -1)
  value=${value#\"}
  value=${value%\"}
  printf '%s' "$value"
}

# Only Proxmox VE and Debian 13 are supported.
detect_system() {
  local id version_id codename pretty pve_version

  if [[ -f /etc/pve/version ]]; then
    pve_version=$(cut -d/ -f2 /etc/pve/version 2>/dev/null | head -1)
    SYSTEM_LABEL="Proxmox VE${pve_version:+ ${pve_version}}"
    return 0
  fi
  if have pveversion; then
    pve_version=$(pveversion 2>/dev/null | head -1 | cut -d/ -f2)
    SYSTEM_LABEL="Proxmox VE${pve_version:+ ${pve_version}}"
    return 0
  fi

  id=$(os_release_field ID)
  version_id=$(os_release_field VERSION_ID)
  codename=$(os_release_field VERSION_CODENAME)
  pretty=$(os_release_field PRETTY_NAME)

  if [[ $id == "debian" && $version_id == "13" ]]; then
    SYSTEM_LABEL="Debian 13${codename:+ (${codename})}"
    return 0
  fi

  SYSTEM_LABEL="${pretty:-unknown system}"
  return 1
}

check_platform() {
  local arch

  if [[ $(uname -s) != Linux ]]; then
    platform_die "Unsupported OS: $(uname -s) (only Linux is supported)"
  fi

  if ! detect_system; then
    platform_die "Unsupported host: ${SYSTEM_LABEL}. Supported systems: Proxmox VE, Debian 13"
  fi
  log "Detected system: ${SYSTEM_LABEL}"

  arch=$(uname -m)
  case $arch in
    x86_64 | amd64) ;;
    *) platform_die "Unsupported architecture: ${arch} (only amd64/x86_64 is supported)" ;;
  esac
  if ! have apt-get || ! have apt-cache || ! have dpkg-query; then
    platform_die "apt-get, apt-cache and dpkg-query are required (Debian/Ubuntu based system)"
  fi
}

ensure_root() {
  if ((EUID == 0)); then
    return 0
  fi
  if have sudo && [[ -n ${BASH_SOURCE[0]:-} && -f ${BASH_SOURCE[0]} ]]; then
    log "Root privileges required, re-running with sudo"
    exec sudo bash "${BASH_SOURCE[0]}" "$@"
  fi
  err "Root privileges required"
  err "Run the script as root, for example:"
  err "  curl -fsSL $SCRIPT_URL | sudo bash"
  exit 1
}

parse_args() {
  while (($# > 0)); do
    case $1 in
      -h | --help)
        usage
        exit 0
        ;;
      --list)
        printf '%s\n' "${DEFAULT_PACKAGES[@]}"
        printf 'extras: %s\n' "${DEFAULT_EXTRAS[*]}" >&2
        exit 0
        ;;
      -n | --dry-run)
        DRY_RUN=1
        ;;
      --skip-update)
        SKIP_UPDATE=1
        ;;
      --defaults)
        USE_DEFAULTS=1
        ;;
      --no-extras)
        EXTRAS_ENABLED=0
        ;;
      --extras)
        shift
        if (($# == 0)); then
          err "--extras requires a list of extras"
          usage >&2
          exit 2
        fi
        IFS=',' read -r -a EXTRAS_SELECTED <<<"$1"
        ;;
      --no-chsh)
        CHSH=0
        ;;
      -y | --yes)
        YES=1
        ;;
      -v | --verbose)
        VERBOSE=1
        ;;
      --)
        shift
        EXTRA_PACKAGES+=("$@")
        break
        ;;
      -*)
        err "Unknown option: $1"
        usage >&2
        exit 2
        ;;
      *)
        EXTRA_PACKAGES+=("$1")
        if is_known_extra "$1"; then
          REQUESTED_EXTRAS+=("$1")
        fi
        ;;
    esac
    shift
  done
}

build_package_list() {
  local -a merged=()
  local -A seen=()
  local pkg

  if ((MENU_SELECTED)); then
    PACKAGES=("${SELECTED_PACKAGES[@]}")
    return 0
  fi

  if ((${#EXTRA_PACKAGES[@]} > 0)); then
    # the tools are named explicitly: only the apt ones are installed here,
    # the extras are collected separately
    for pkg in "${EXTRA_PACKAGES[@]}"; do
      if is_known_extra "$pkg"; then
        continue
      fi
      merged+=("$pkg")
    done
    if ((USE_DEFAULTS)); then
      merged=("${DEFAULT_PACKAGES[@]}" "${merged[@]}")
    fi
  else
    merged=("${DEFAULT_PACKAGES[@]}")
  fi

  PACKAGES=()
  for pkg in "${merged[@]}"; do
    [[ -n $pkg ]] || continue
    if [[ -n ${seen[$pkg]:-} ]]; then
      continue
    fi
    seen[$pkg]=1
    PACKAGES+=("$pkg")
  done

  if ((${#PACKAGES[@]} == 0)); then
    die "No packages to install"
  fi
}

# The extras to install: the ones named as arguments, plus the ones given with
# --extras. Without any argument the whole default set is used.
build_extras_list() {
  local -a extras=()
  local -A seen=()
  local item

  if ((${#REQUESTED_EXTRAS[@]} > 0)); then
    extras=("${REQUESTED_EXTRAS[@]}")
  fi
  if ((${#EXTRAS_SELECTED[@]} > 0)); then
    extras+=("${EXTRAS_SELECTED[@]}")
  fi
  if ((USE_DEFAULTS)); then
    extras+=("${DEFAULT_EXTRAS[@]}")
  fi
  if ((${#EXTRA_PACKAGES[@]} == 0 && ${#EXTRAS_SELECTED[@]} == 0 && USE_DEFAULTS == 0)); then
    extras=("${DEFAULT_EXTRAS[@]}")
  fi

  EXTRAS_SELECTED=()
  for item in "${extras[@]}"; do
    [[ -n $item ]] || continue
    if [[ -n ${seen[$item]:-} ]]; then
      continue
    fi
    seen[$item]=1
    EXTRAS_SELECTED+=("$item")
  done
}

is_installed() {
  local pkg=$1 status
  status=$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)
  if [[ $status == "install ok installed" ]]; then
    return 0
  fi
  # Virtual package: e.g. "dnsutils" is provided by "bind9-dnsutils" on
  # Debian trixie, so dpkg knows nothing about the name itself.
  dpkg-query -W -f='${Package}\t${Status}\t${Provides}\n' 2>/dev/null |
    awk -F'\t' -v wanted="$pkg" '
      $2 == "install ok installed" {
        count = split($3, items, ",")
        for (i = 1; i <= count; i++) {
          name = items[i]
          sub(/[ \t]*\(.*/, "", name)
          gsub(/^[ \t]+|[ \t]+$/, "", name)
          if (name == wanted) {
            found = 1
          }
        }
      }
      END { exit(found ? 0 : 1) }'
}

is_available() {
  apt-cache show --no-all-versions "$1" >/dev/null 2>&1
}

apt_index_is_empty() {
  local lists_dir=/var/lib/apt/lists
  local entry
  if [[ ! -d $lists_dir ]]; then
    return 0
  fi
  for entry in "$lists_dir"/*_Packages*; do
    if [[ -f $entry ]]; then
      return 1
    fi
  done
  return 0
}

classify_installed() {
  local pkg
  ALREADY_INSTALLED=()
  TO_INSTALL=()

  for pkg in "${PACKAGES[@]}"; do
    if is_installed "$pkg"; then
      ALREADY_INSTALLED+=("$pkg")
    else
      TO_INSTALL+=("$pkg")
    fi
  done
}

split_available() {
  local pkg
  local -a available=()
  UNAVAILABLE=()

  if ((${#TO_INSTALL[@]} == 0)); then
    return 0
  fi

  for pkg in "${TO_INSTALL[@]}"; do
    if is_available "$pkg"; then
      available+=("$pkg")
    else
      UNAVAILABLE+=("$pkg")
    fi
  done

  if ((${#available[@]} > 0)); then
    TO_INSTALL=("${available[@]}")
  else
    TO_INSTALL=()
  fi
}

normalize_extras() {
  local -a normalized=()
  local item
  for item in "${EXTRAS_SELECTED[@]}"; do
    item=${item//[[:space:]]/}
    if [[ -z $item ]]; then
      continue
    fi
    normalized+=("$item")
  done
  EXTRAS_SELECTED=()
  if ((${#normalized[@]} > 0)); then
    EXTRAS_SELECTED=("${normalized[@]}")
  fi

  normalized=()
  for item in "${REQUESTED_EXTRAS[@]}"; do
    item=${item//[[:space:]]/}
    if [[ -z $item ]]; then
      continue
    fi
    normalized+=("$item")
  done
  REQUESTED_EXTRAS=()
  if ((${#normalized[@]} > 0)); then
    REQUESTED_EXTRAS=("${normalized[@]}")
  fi
}

list_contains() {
  local needle=$1 item
  shift
  for item in "$@"; do
    if [[ $item == "$needle" ]]; then
      return 0
    fi
  done
  return 1
}

# Adds an extra to the list of installed ones, without duplicates.
mark_extra_installed() {
  local item=$1
  if ! list_contains "$item" "${INSTALLED_EXTRAS[@]}"; then
    INSTALLED_EXTRAS+=("$item")
  fi
}

is_known_extra() {
  list_contains "$1" "${DEFAULT_EXTRAS[@]}"
}

have_tty() {
  [[ -t 1 && -r /dev/tty ]]
}

# The checklist needs a terminal with a known size, otherwise whiptail and
# dialog refuse to draw anything.
tui_is_usable() {
  local columns
  if ! have_tty; then
    return 1
  fi
  columns=$(stty size </dev/tty 2>/dev/null | awk '{print $2}')
  if [[ -z $columns || $columns -le 0 ]]; then
    return 1
  fi
  return 0
}

# whiptail is needed for the interactive checklist.
ensure_tui_dependencies() {
  if have whiptail; then
    return 0
  fi
  if ((SKIP_UPDATE == 0)); then
    if ! apt_update --soft; then
      warn "Could not refresh the package index, trying to install the menu anyway"
    fi
  fi
  spinner_start "Installing the menu dependency (whiptail)"
  if apt_run install -y -q --no-install-recommends whiptail; then
    spinner_stop
    return 0
  fi
  spinner_stop
  report_apt_failure
  warn "Could not install whiptail, falling back to the text menu"
  return 1
}

build_menu_items() {
  local item
  MENU_WHIP=()
  MENU_INDEX_TAGS=()

  # Nothing is selected by default: the user picks what is needed.
  for item in "${DEFAULT_PACKAGES[@]}"; do
    MENU_WHIP+=("$item" "${item}  (apt)" "0")
    MENU_INDEX_TAGS+=("$item")
  done

  if ((EXTRAS_ENABLED)); then
    for item in "${DEFAULT_EXTRAS[@]}"; do
      if ((${#EXTRAS_SELECTED[@]} > 0)) && ! list_contains "$item" "${EXTRAS_SELECTED[@]}"; then
        continue
      fi
      MENU_WHIP+=("$item" "${item}  (extra)" "0")
      MENU_INDEX_TAGS+=("$item")
    done
  fi
}

# whiptail draws the screen on stdout and writes the selected tags
# to stderr (the other way round when stdout is a terminal), so the tags are
# picked out by matching the known items.
filter_known_tags() {
  local line
  while IFS= read -r line; do
    line=${line%$'\r'}
    if [[ -n $line ]] && list_contains "$line" "${MENU_INDEX_TAGS[@]}"; then
      printf '%s\n' "$line"
    fi
  done
}

run_tui_checklist() {
  local text="Select the packages to install (SPACE toggles, ENTER confirms)"
  local tags_file err_file
  TUI_OUTPUT=""
  TUI_ERROR=""
  TUI_STATUS=127

  tags_file=$(mktemp)
  err_file=$(mktemp)

  if have whiptail; then
    # whiptail draws the interface on stdout (the terminal) and writes the
    # selected items to fd 3, so they can be read from a file.
    whiptail --title "$PROG" --separate-output --output-fd 3 --checklist "$text" 24 78 22 "${MENU_WHIP[@]}" \
      3>"$tags_file" 2>"$err_file"
    TUI_STATUS=$?
  fi

  if ((TUI_STATUS == 0)); then
    TUI_OUTPUT=$(filter_known_tags <"$tags_file")
    if [[ -z $TUI_OUTPUT ]]; then
      TUI_OUTPUT=$(filter_known_tags <"$err_file")
    fi
  elif [[ -s $err_file ]]; then
    # the menu itself failed, this is not a plain cancel
    TUI_ERROR=$(head -3 "$err_file")
    TUI_STATUS=2
  fi

  rm -f "$tags_file" "$err_file"
  return 0
}

# Fallback without whiptail: a numbered list read from /dev/tty.
text_menu() {
  local answer="" index=0 item
  local -a tokens=()
  local token start end i number

  printf '\n' >&2
  log "Select the packages to install:"
  printf '\n' >&2
  for item in "${DEFAULT_PACKAGES[@]}"; do
    index=$((index + 1))
    printf '  %2d) %s (apt)\n' "$index" "$item" >&2
  done
  if ((EXTRAS_ENABLED)); then
    for item in "${DEFAULT_EXTRAS[@]}"; do
      if ((${#EXTRAS_SELECTED[@]} > 0)) && ! list_contains "$item" "${EXTRAS_SELECTED[@]}"; then
        continue
      fi
      index=$((index + 1))
      printf '  %2d) %s (extra)\n' "$index" "$item" >&2
    done
  fi
  printf '\n' >&2

  if [[ ! -r /dev/tty ]]; then
    return 2
  fi

  printf 'Enter numbers or ranges (e.g. 1,3-5,18), Enter = none, q = quit: ' >/dev/tty
  if ! IFS= read -r -t 900 answer </dev/tty; then
    warn "No answer from the terminal"
    return 2
  fi

  case ${answer// /} in
    "" | q | Q)
      if [[ -z ${answer// /} ]]; then
        # nothing selected
        MENU_TAGS=()
        return 0
      fi
      return 1
      ;;
  esac

  read -r -a tokens <<<"${answer//,/ }"
  MENU_TAGS=()
  for token in "${tokens[@]}"; do
    if [[ $token =~ ^[0-9]+$ ]]; then
      number=$token
    elif [[ $token =~ ^[0-9]+-[0-9]+$ ]]; then
      start=${token%%-*}
      end=${token##*-}
      if ((start > end)); then
        warn "Ignoring an invalid range: ${token}"
        continue
      fi
      for ((i = start; i <= end; i++)); do
        if ((i >= 1 && i <= ${#MENU_INDEX_TAGS[@]})); then
          MENU_TAGS+=("${MENU_INDEX_TAGS[$((i - 1))]}")
        else
          warn "Ignoring an unknown number: ${i}"
        fi
      done
      continue
    else
      warn "Ignoring an unknown value: ${token}"
      continue
    fi
    if ((number >= 1 && number <= ${#MENU_INDEX_TAGS[@]})); then
      MENU_TAGS+=("${MENU_INDEX_TAGS[$((number - 1))]}")
    else
      warn "Ignoring an unknown number: ${number}"
    fi
  done
  return 0
}

apply_selection() {
  local -a tags=("$@")
  local item
  SELECTED_PACKAGES=()
  SELECTED_EXTRAS=()

  for item in "${DEFAULT_PACKAGES[@]}"; do
    if list_contains "$item" "${tags[@]}"; then
      SELECTED_PACKAGES+=("$item")
    fi
  done
  for item in "${DEFAULT_EXTRAS[@]}"; do
    if list_contains "$item" "${tags[@]}"; then
      SELECTED_EXTRAS+=("$item")
    fi
  done
}

# 0 = the user chose something, 1 = cancelled, 2 = no terminal (keep defaults)
select_packages() {
  local -a tags=()

  if ! have_tty; then
    log "No terminal detected, installing the default set"
    return 2
  fi

  ensure_tui_dependencies
  build_menu_items

  if tui_is_usable && have whiptail; then
    run_tui_checklist
    case $TUI_STATUS in
      0)
        if [[ -n $TUI_OUTPUT ]]; then
          mapfile -t tags <<<"$TUI_OUTPUT"
        fi
        apply_selection "${tags[@]}"
        return 0
        ;;
      1 | 255)
        return 1
        ;;
      *)
        warn "The menu could not be displayed${TUI_ERROR:+: ${TUI_ERROR}}"
        ;;
    esac
  elif ! have_tty; then
    warn "The terminal size is unknown, falling back to the text menu"
  fi

  text_menu
  case $? in
    0)
      apply_selection "${MENU_TAGS[@]}"
      return 0
      ;;
    1)
      return 1
      ;;
    *)
      return 2
      ;;
  esac
}

# The extras live in the home directory of the user who invoked the script,
# not in the home of root.
resolve_target_user() {
  local user=${SUDO_USER:-}
  if [[ -z $user || $user == root ]]; then
    user=$(id -un)
  fi
  TARGET_USER=$user
  TARGET_HOME=$(awk -F: -v u="$user" '$1 == u {print $6; exit}' /etc/passwd)
  TARGET_SHELL=$(awk -F: -v u="$user" '$1 == u {print $7; exit}' /etc/passwd)
  if [[ -z $TARGET_HOME ]]; then
    TARGET_HOME=$HOME
  fi
  if [[ -z $TARGET_SHELL ]]; then
    TARGET_SHELL=/bin/sh
  fi
}

run_as_target() {
  local cmd=$1
  if [[ $TARGET_USER == "$(id -un)" ]]; then
    HOME="$TARGET_HOME" SHELL="$TARGET_SHELL" bash -c "$cmd"
    return $?
  fi
  if have sudo; then
    sudo -u "$TARGET_USER" -H env "HOME=$TARGET_HOME" "SHELL=$TARGET_SHELL" bash -c "$cmd"
    return $?
  fi
  su -s /bin/bash "$TARGET_USER" -c "$cmd"
}

extras_run() {
  local name=$1 cmd=$2 text=$3
  local log_file

  if ((VERBOSE)); then
    run_as_target "$cmd"
    return $?
  fi

  log_file=$(mktemp)
  spinner_start "$text"
  if run_as_target "$cmd" >"$log_file" 2>&1; then
    spinner_stop
    rm -f "$log_file"
    return 0
  fi
  spinner_stop
  err "Installation of ${name} failed:"
  tail -n 20 "$log_file" >&2
  rm -f "$log_file"
  return 1
}

install_oh_my_zsh() {
  if [[ -d $TARGET_HOME/.oh-my-zsh ]]; then
    ok "oh-my-zsh is already installed for ${TARGET_USER}"
    return 0
  fi
  if ! have zsh; then
    warn "zsh is not installed, skipping oh-my-zsh"
    return 1
  fi
  if extras_run "oh-my-zsh" 'curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh | sh -s -- --unattended' \
    "Installing oh-my-zsh for ${TARGET_USER}"; then
    mark_extra_installed "oh-my-zsh"
    return 0
  fi
  return 1
}

install_opencode() {
  if [[ -x $TARGET_HOME/.opencode/bin/opencode ]]; then
    ok "opencode is already installed for ${TARGET_USER}"
    ALREADY_EXTRAS+=("opencode")
    return 0
  fi
  if extras_run "opencode" 'curl -fsSL https://opencode.ai/v2/install | bash' \
    "Installing opencode for ${TARGET_USER}"; then
    mark_extra_installed "opencode"
    ensure_path_line ".opencode/bin" "opencode"
    return 0
  fi
  return 1
}

install_nvm() {
  if [[ -s $TARGET_HOME/.nvm/nvm.sh ]]; then
    ok "nvm is already installed for ${TARGET_USER}"
    ALREADY_EXTRAS+=("nvm")
    ensure_nvm_profile
    return 0
  fi
  if extras_run "nvm" "curl -o- ${NVM_INSTALL_URL} | bash" \
    "Installing nvm for ${TARGET_USER}"; then
    mark_extra_installed "nvm"
    ensure_nvm_profile
    return 0
  fi
  return 1
}

# nvm patches the profile of the login shell only, so login shells that do not
# read it (and scripts run over ssh) would not find node.
ensure_nvm_profile() {
  local profile="$TARGET_HOME/.profile"
  if [[ ! -f $profile ]]; then
    return 0
  fi
  if grep -q 'NVM_DIR' "$profile"; then
    return 0
  fi
  cat >>"$profile" <<'PROFILE'

# nvm, loaded for login shells as well
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
PROFILE
  ok "Added nvm to ${profile}"
}

install_node_lts() {
  local nvm_ls
  if [[ ! -s $TARGET_HOME/.nvm/nvm.sh ]]; then
    warn "nvm is not installed, installing it first"
    install_nvm || return 1
  fi
  # shellcheck disable=SC2016  # $HOME must stay literal for the target shell
  nvm_ls=$(run_as_target 'source "$HOME/.nvm/nvm.sh" >/dev/null 2>&1 && nvm ls --no-colors 2>/dev/null' 2>/dev/null || true)
  if [[ $nvm_ls == *"lts/"* ]]; then
    ok "Node.js LTS is already installed for ${TARGET_USER}"
    ALREADY_EXTRAS+=("node-lts")
    return 0
  fi
  log "Installing Node.js LTS for ${TARGET_USER}"
  # shellcheck disable=SC2016  # $HOME must stay literal for the target shell
  if extras_run "node-lts" 'source "$HOME/.nvm/nvm.sh" && nvm install --lts && nvm alias default "lts/*"' \
    "Installing Node.js LTS for ${TARGET_USER}"; then
    mark_extra_installed "node-lts"
    ensure_nvm_profile
    return 0
  fi
  return 1
}

install_deno() {
  if [[ -x $TARGET_HOME/.deno/bin/deno ]]; then
    ok "deno is already installed for ${TARGET_USER}"
    ALREADY_EXTRAS+=("deno")
    return 0
  fi
  if extras_run "deno" "curl -fsSL ${DENO_INSTALL_URL} | sh -s -- -y" \
    "Installing deno for ${TARGET_USER}"; then
    mark_extra_installed "deno"
    ensure_path_line ".deno/bin" "deno"
    return 0
  fi
  return 1
}

# LazyVim is a neovim distribution: the starter repository is cloned into
# ~/.config/nvim. An existing configuration is never overwritten.
install_lazynvim() {
  if [[ -d $TARGET_HOME/.config/nvim ]]; then
    ok "LazyVim is already configured in ${TARGET_HOME}/.config/nvim"
    ALREADY_EXTRAS+=("lazynvim")
    return 0
  fi
  if ! have nvim; then
    warn "neovim is not installed, skipping LazyVim"
    return 1
  fi
  # shellcheck disable=SC2016  # $HOME must stay literal for the target shell
  if extras_run "lazynvim" \
    'mkdir -p "$HOME/.config" && git clone --depth 1 https://github.com/LazyVim/starter "$HOME/.config/nvim" && rm -rf "$HOME/.config/nvim/.git"' \
    "Installing LazyVim for ${TARGET_USER}"; then
    mark_extra_installed "lazynvim"
    return 0
  fi
  return 1
}

install_vscode_server() {
  local json commit url sha tmp_dir tarball server_dir

  json=$(curl -fsSL --max-time 30 "$VSCODE_SERVER_API") || {
    err "Could not fetch the VS Code Server release information"
    return 1
  }
  commit=$(printf '%s' "$json" | sed -n 's/.*"version":"\([^"]*\)".*/\1/p')
  url=$(printf '%s' "$json" | sed -n 's/.*"url":"\([^"]*\)".*/\1/p')
  sha=$(printf '%s' "$json" | sed -n 's/.*"sha256hash":"\([^"]*\)".*/\1/p')

  if [[ -z $commit || -z $url ]]; then
    err "Unexpected VS Code Server release information"
    return 1
  fi

  server_dir="$TARGET_HOME/.vscode-server/bin/$commit"
  if [[ -x $server_dir/bin/code-server ]]; then
    ok "VS Code Server ${commit} is already installed for ${TARGET_USER}"
    ALREADY_EXTRAS+=("vscode-server")
    return 0
  fi

  log "Downloading VS Code Server ${commit}"
  tmp_dir=$(mktemp -d)
  chmod 0755 "$tmp_dir"
  tarball="$tmp_dir/server.tar.gz"
  spinner_start "Downloading the VS Code Server ${commit}"
  if ! curl -fsSL --max-time 900 -o "$tarball" "$url"; then
    spinner_stop
    err "Could not download the VS Code Server"
    rm -rf "$tmp_dir"
    return 1
  fi
  spinner_stop
  chmod 0644 "$tarball"

  if [[ -n $sha ]]; then
    spinner_start "Checking the VS Code Server checksum"
    if ! printf '%s  %s\n' "$sha" "$tarball" | sha256sum -c - >/dev/null 2>&1; then
      spinner_stop
      err "Checksum mismatch of the VS Code Server archive"
      rm -rf "$tmp_dir"
      return 1
    fi
    spinner_stop
  fi

  spinner_start "Installing the VS Code Server into ${server_dir}"
  if ! run_as_target "set -e; mkdir -p '${server_dir}'; tar -xzf '${tarball}' -C '${server_dir}' --strip-components=1"; then
    spinner_stop
    err "Could not extract the VS Code Server"
    rm -rf "$tmp_dir"
    return 1
  fi
  spinner_stop
  rm -rf "$tmp_dir"

  mark_extra_installed "vscode-server"
  return 0
}

# The installers add themselves to the PATH of the login shell only, so make
# sure they are reachable from every shell of the user.
ensure_path_line() {
  local dir=$1 comment=$2 rc
  for rc in "$TARGET_HOME/.zshrc" "$TARGET_HOME/.bashrc" "$TARGET_HOME/.profile"; do
    if [[ ! -f $rc ]]; then
      continue
    fi
    if grep -qF "$dir" "$rc"; then
      continue
    fi
    # shellcheck disable=SC2016  # $HOME/$PATH must stay literal in the rc file
    printf '\n# %s\nexport PATH="$HOME/%s:$PATH"\n' "$comment" "$dir" >>"$rc"
    ok "Added ${comment} to PATH in ${rc}"
  done
}

set_default_shell_zsh() {
  local zsh_path current
  zsh_path=$(command -v zsh 2>/dev/null || true)
  if [[ -z $zsh_path ]]; then
    warn "zsh is not installed, keeping the current default shell"
    return 0
  fi
  if ! grep -qxF "$zsh_path" /etc/shells 2>/dev/null; then
    printf '%s\n' "$zsh_path" >>/etc/shells
  fi
  current=$(awk -F: -v u="$TARGET_USER" '$1 == u {print $7; exit}' /etc/passwd)
  if [[ $current == "$zsh_path" ]]; then
    ok "Default shell of ${TARGET_USER} is already ${zsh_path}"
    return 0
  fi
  if chsh -s "$zsh_path" "$TARGET_USER" >/dev/null 2>&1; then
    ok "Default shell of ${TARGET_USER} set to ${zsh_path}"
  else
    warn "Could not change the default shell of ${TARGET_USER}; run: chsh -s ${zsh_path}"
  fi
}

install_extras() {
  local -a selected=()
  local extra

  resolve_target_user

  if ((EXTRAS_ENABLED == 0)); then
    log "Skipping the extras (--no-extras)"
  else
    if ((MENU_SELECTED)) || ((${#EXTRAS_SELECTED[@]} > 0)); then
      selected=("${EXTRAS_SELECTED[@]}")
    else
      selected=("${DEFAULT_EXTRAS[@]}")
    fi
    if ((${#selected[@]} == 0)); then
      log "No extras to install"
      return 0
    fi

    if ((${#selected[@]} > 0)); then
      log "Extras: ${selected[*]} (user ${TARGET_USER}, home ${TARGET_HOME})"

      for extra in "${selected[@]}"; do
        case $extra in
          oh-my-zsh)
            install_oh_my_zsh || FAILED_EXTRAS+=("$extra")
            ;;
          nvm)
            install_nvm || FAILED_EXTRAS+=("$extra")
            ;;
          node-lts)
            install_node_lts || FAILED_EXTRAS+=("$extra")
            ;;
          deno)
            install_deno || FAILED_EXTRAS+=("$extra")
            ;;
          lazynvim)
            install_lazynvim || FAILED_EXTRAS+=("$extra")
            ;;
          opencode)
            install_opencode || FAILED_EXTRAS+=("$extra")
            ;;
          vscode-server)
            install_vscode_server || FAILED_EXTRAS+=("$extra")
            ;;
          *)
            err "Unknown extra: ${extra}"
            FAILED_EXTRAS+=("$extra")
            ;;
        esac
      done

      if ((${#INSTALLED_EXTRAS[@]} > 0)); then
        ok "Extras installed: ${INSTALLED_EXTRAS[*]}"
      fi
    fi
  fi
}

apt_run() {
  local -a cmd=(apt-get "${APT_OPTS[@]}" "$@")
  local log_file

  if ((VERBOSE)); then
    DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a LC_ALL=C \
      "${cmd[@]}" </dev/null
    return 0
  fi

  log_file=$(mktemp)
  if ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a LC_ALL=C \
    "${cmd[@]}" </dev/null >"$log_file" 2>&1; then
    APT_CMD=${cmd[*]}
    APT_LAST_ERROR=$(grep -m1 -E '^(E:|Err:)' "$log_file" || true)
    if [[ -z $APT_LAST_ERROR ]]; then
      APT_LAST_ERROR="apt-get exited with an error"
    fi
    APT_LOG=$(cat "$log_file")
    rm -f "$log_file"
    return 1
  fi
  rm -f "$log_file"
}

# The output of a failed apt-get call, printed after the spinner is stopped.
report_apt_failure() {
  err "Command failed: ${APT_CMD:-apt-get}"
  if [[ -n ${APT_LOG:-} ]]; then
    printf '%s\n' "$APT_LOG" | sed 's/^/    /' >&2
  fi
  APT_LOG=""
}

# apt-get update limited to a single source file (used by the per-repository
# fallback). Never touches the lists of the other repositories.
apt_update_source() {
  local empty_list=$1 parts_dir=$2
  local -a cmd=(
    apt-get "${APT_OPTS[@]}"
    -o APT::Get::List-Cleanup=0
    -o "Dir::Etc::SourceList=$empty_list"
    -o "Dir::Etc::SourceParts=$parts_dir"
    update -q
  )
  local log_file

  log_file=$(mktemp)
  APT_LAST_ERROR=""
  if ! DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a LC_ALL=C \
    "${cmd[@]}" </dev/null >"$log_file" 2>&1; then
    APT_LAST_ERROR=$(grep -m1 -E '^(E:|Err:)' "$log_file" || true)
    if [[ -z $APT_LAST_ERROR ]]; then
      APT_LAST_ERROR="apt-get exited with an error"
    fi
    rm -f "$log_file"
    return 1
  fi
  rm -f "$log_file"
}

# Updates every repository on its own and skips the unreachable ones
# (enterprise repositories that need a subscription, dead mirrors, ...).
# Returns 0 if at least one repository was refreshed.
apt_update_per_source() {
  local tmp_root unit_dir parts_dir empty_list
  local unit_file line index=0 updated=0
  local -a failures=()

  tmp_root=$(mktemp -d)
  unit_dir="$tmp_root/units"
  parts_dir="$tmp_root/parts"
  empty_list="$tmp_root/empty.list"
  mkdir -p "$unit_dir" "$parts_dir"
  : >"$empty_list"

  if [[ -f /etc/apt/sources.list ]]; then
    while IFS= read -r line || [[ -n $line ]]; do
      if [[ -z ${line//[[:space:]]/} ]] || [[ $line == \#* ]]; then
        continue
      fi
      index=$((index + 1))
      printf '%s\n' "$line" >"$unit_dir/$(printf '%03d' "$index").list"
    done < /etc/apt/sources.list
  fi

  if [[ -d /etc/apt/sources.list.d ]]; then
    for unit_file in /etc/apt/sources.list.d/*; do
      if [[ ! -f $unit_file ]]; then
        continue
      fi
      index=$((index + 1))
      cp -f "$unit_file" "$unit_dir/$(printf '%03d' "$index")-$(basename "$unit_file")" || true
    done
  fi

  for unit_file in "$unit_dir"/*; do
    if [[ ! -f $unit_file ]]; then
      continue
    fi
    rm -f "${parts_dir:?}"/* 2>/dev/null || true
    cp -f "$unit_file" "$parts_dir/$(basename "$unit_file")" || continue
    if apt_update_source "$empty_list" "$parts_dir"; then
      updated=$((updated + 1))
    else
      failures+=("$(basename "$unit_file") - ${APT_LAST_ERROR}")
    fi
  done

  rm -rf "$tmp_root"

  SKIPPED_SOURCES=()
  if ((${#failures[@]} > 0)); then
    SKIPPED_SOURCES=("${failures[@]}")
  fi

  if ((updated > 0)); then
    return 0
  fi
  return 1
}

apt_update() {
  local strict=1
  if [[ ${1:-} == "--soft" ]]; then
    strict=0
  fi

  spinner_start "Refreshing the apt package index"
  if apt_run update -q; then
    spinner_stop
    APT_UPDATED=1
    ok "Package index refreshed"
    return 0
  fi
  spinner_stop
  report_apt_failure

  warn "apt-get update failed, retrying per repository"
  spinner_start "Updating the repositories one by one"
  if apt_update_per_source; then
    spinner_stop
    ok "Package index refreshed for the reachable repositories"
    if ((${#SKIPPED_SOURCES[@]} > 0)); then
      warn "Skipped repositories (usually unreachable or need a subscription):"
      local skipped
      for skipped in "${SKIPPED_SOURCES[@]}"; do
        printf '    %s\n' "$skipped" >&2
      done
    fi
    return 0
  fi
  spinner_stop
  if ((strict)); then
    die "apt-get update failed for every repository; rerun with --skip-update to use the existing index"
  fi
  return 1
}

install_packages() {
  spinner_start "Installing the packages"
  if apt_run install -y -q --no-install-recommends "${TO_INSTALL[@]}"; then
    spinner_stop
    ok "apt-get install completed"
  else
    spinner_stop
    report_apt_failure
    warn "apt-get install reported an error; verifying results"
  fi
}

verify_installation() {
  local pkg status
  INSTALLED_NOW=()
  FAILED=()

  for pkg in "${TO_INSTALL[@]}"; do
    if is_installed "$pkg"; then
      INSTALLED_NOW+=("$pkg")
    else
      status=$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)
      if [[ -z $status ]]; then
        status="not installed"
      fi
      FAILED+=("$pkg ($status)")
    fi
  done
}

print_group() {
  local label=$1
  shift
  if (($# > 0)); then
    printf '  %-18s %s\n' "${label}:" "$*" >&2
  fi
}

print_summary() {
  local src
  printf '\n' >&2
  log "Summary"
  print_group "installed now" "${INSTALLED_NOW[@]}"
  print_group "already installed" "${ALREADY_INSTALLED[@]}"
  print_group "unavailable" "${UNAVAILABLE[@]}"
  print_group "failed" "${FAILED[@]}"
  print_group "extras" "${INSTALLED_EXTRAS[@]}"
  print_group "extras already" "${ALREADY_EXTRAS[@]}"
  print_group "extras failed" "${FAILED_EXTRAS[@]}"
  if ((${#SKIPPED_SOURCES[@]} > 0)); then
    printf '  %-18s\n' "skipped repos:" >&2
    for src in "${SKIPPED_SOURCES[@]}"; do
      printf '    %s\n' "$src" >&2
    done
  fi
}

run_dry_run() {
  split_available

  printf '\n' >&2
  log "Dry run - no changes will be made"

  if ((SKIP_UPDATE)); then
    warn "Package index update would be skipped (--skip-update)"
  else
    printf '  %-18s %s\n' "would run:" "apt-get update" >&2
  fi

  if ((${#TO_INSTALL[@]} > 0)); then
    printf '  %-18s %s\n' "would install:" "${TO_INSTALL[*]}" >&2
  else
    ok "Nothing to install"
  fi

  if ((${#ALREADY_INSTALLED[@]} > 0)); then
    printf '  %-18s %s\n' "already installed:" "${ALREADY_INSTALLED[*]}" >&2
  fi

  if ((${#UNAVAILABLE[@]} > 0)); then
    warn "Not found in the current apt index: ${UNAVAILABLE[*]}"
    if apt_index_is_empty; then
      warn "The apt index is empty - run without --dry-run to fetch it"
    else
      warn "The index was not updated during the dry run"
    fi
  fi

  if ((EXTRAS_ENABLED)); then
    local -a planned=()
    if ((${#EXTRAS_SELECTED[@]} > 0)); then
      planned=("${EXTRAS_SELECTED[@]}")
    else
      planned=("${DEFAULT_EXTRAS[@]}")
    fi
    if ((${#planned[@]} > 0)); then
      printf '  %-18s %s\n' "would install extras:" "${planned[*]}" >&2
    fi
  else
    printf '  %-18s %s\n' "extras:" "skipped (--no-extras)" >&2
  fi

  if ((CHSH)); then
    printf '  %-18s %s\n' "default shell:" "zsh" >&2
  fi
}

main() {
  local selection_status=0

  check_bash
  parse_args "$@"
  check_platform
  normalize_extras

  if ((DRY_RUN)); then
    INTERACTIVE=0
  fi
  if ((${#EXTRA_PACKAGES[@]} > 0)) || ((${#EXTRAS_SELECTED[@]} > 0)) || ((YES)); then
    INTERACTIVE=0
  fi

  if ((DRY_RUN == 0)); then
    ensure_root "$@"
  fi

  if ((INTERACTIVE)); then
    select_packages || selection_status=$?
    case $selection_status in
      0)
        MENU_SELECTED=1
        ;;
      1)
        log "Cancelled by the user, nothing was installed"
        exit 0
        ;;
      *)
        MENU_SELECTED=0
        ;;
    esac
  fi

  if ((MENU_SELECTED)); then
    PACKAGES=("${SELECTED_PACKAGES[@]}")
    EXTRAS_SELECTED=("${SELECTED_EXTRAS[@]}")
    if ((${#PACKAGES[@]} == 0 && ${#EXTRAS_SELECTED[@]} == 0)); then
      log "Nothing was selected, nothing to install"
      exit 0
    fi
  else
    build_package_list
    build_extras_list
  fi

  if ((${#PACKAGES[@]} > 0)); then
    log "Selected packages: ${PACKAGES[*]}"
  fi
  if ((${#EXTRAS_SELECTED[@]} > 0)); then
    log "Selected extras: ${EXTRAS_SELECTED[*]}"
  fi

  classify_installed

  if ((${#ALREADY_INSTALLED[@]} > 0)); then
    ok "Already installed: ${ALREADY_INSTALLED[*]}"
  fi

  if ((${#TO_INSTALL[@]} == 0)); then
    ok "Nothing to install"
  elif ((DRY_RUN)); then
    run_dry_run
  else
    if ((SKIP_UPDATE)); then
      warn "Skipping apt-get update (--skip-update)"
    elif ((APT_UPDATED)); then
      log "The package index is already up to date"
    else
      apt_update
    fi

    split_available

    if ((${#UNAVAILABLE[@]} > 0)); then
      warn "Not available in apt: ${UNAVAILABLE[*]}"
      if apt_index_is_empty; then
        warn "The apt index is empty - rerun without --skip-update to fetch it"
      fi
    fi

    if ((${#TO_INSTALL[@]} == 0)); then
      err "No installable packages left"
    else
      install_packages
      verify_installation
    fi
  fi

  if ((DRY_RUN == 0)); then
    resolve_target_user
    install_extras
    if ((CHSH)); then
      set_default_shell_zsh
    fi
    print_summary

    if ((${#UNAVAILABLE[@]} > 0)) || ((${#FAILED[@]} > 0)) || ((${#FAILED_EXTRAS[@]} > 0)); then
      exit 1
    fi
  fi
  exit 0
}

main "$@"
