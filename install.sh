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
  curl
  wget
  git
  vim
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
CHSH=0

PACKAGES=()
EXTRA_PACKAGES=()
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
  err "Command failed with exit code ${exit_code} at line ${line}: ${command}"
}
trap 'on_error $? "$LINENO" "$BASH_COMMAND"' ERR

have() {
  command -v "$1" >/dev/null 2>&1
}

usage() {
  cat <<EOF
$PROG - install base admin utilities on Debian/Ubuntu (Linux amd64)

Usage:
  $PROG [options] [package ...]

With no package arguments the default set is installed. Positional
arguments replace the default set; use --defaults to add them to it.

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
      --no-extras    Skip the extras (${DEFAULT_EXTRAS[*]})
      --extras LIST  Install only the listed extras (comma separated)
      --chsh         Set zsh as the default shell of the target user

Examples:
  # default set
  curl -fsSL $SCRIPT_URL | sudo bash

  # only selected packages
  curl -fsSL $SCRIPT_URL | sudo bash -s -- git htop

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

check_platform() {
  local os arch
  os=$(uname -s)
  arch=$(uname -m)

  if [[ $os != Linux ]]; then
    platform_die "Unsupported OS: ${os} (only Linux is supported)"
  fi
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
      --chsh)
        CHSH=1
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
        ;;
    esac
    shift
  done
}

build_package_list() {
  local -a merged=()
  local -A seen=()
  local pkg

  if ((${#EXTRA_PACKAGES[@]} == 0)) || ((USE_DEFAULTS)); then
    merged=("${DEFAULT_PACKAGES[@]}")
  fi
  if ((${#EXTRA_PACKAGES[@]} > 0)); then
    merged+=("${EXTRA_PACKAGES[@]}")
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
  local name=$1 cmd=$2
  local log_file

  if ((VERBOSE)); then
    run_as_target "$cmd"
    return $?
  fi

  log_file=$(mktemp)
  if run_as_target "$cmd" >"$log_file" 2>&1; then
    rm -f "$log_file"
    return 0
  fi
  err "Installation of ${name} failed:"
  tail -n 20 "$log_file" >&2
  rm -f "$log_file"
  return 1
}

install_oh_my_zsh() {
  if [[ -d $TARGET_HOME/.oh-my-zsh ]]; then
    ok "oh-my-zsh is already installed for ${TARGET_USER}"
    ALREADY_EXTRAS+=("oh-my-zsh")
    return 0
  fi
  if ! have zsh; then
    warn "zsh is not installed, skipping oh-my-zsh"
    return 1
  fi
  log "Installing oh-my-zsh for ${TARGET_USER}"
  if extras_run "oh-my-zsh" 'curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh | sh -s -- --unattended'; then
    INSTALLED_EXTRAS+=("oh-my-zsh")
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
  log "Installing opencode for ${TARGET_USER}"
  if extras_run "opencode" 'curl -fsSL https://opencode.ai/v2/install | bash'; then
    INSTALLED_EXTRAS+=("opencode")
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
  log "Installing nvm for ${TARGET_USER}"
  if extras_run "nvm" "curl -o- ${NVM_INSTALL_URL} | bash"; then
    INSTALLED_EXTRAS+=("nvm")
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
  if extras_run "node-lts" 'source "$HOME/.nvm/nvm.sh" && nvm install --lts && nvm alias default "lts/*"'; then
    INSTALLED_EXTRAS+=("node-lts")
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
  log "Installing deno for ${TARGET_USER}"
  if extras_run "deno" "curl -fsSL ${DENO_INSTALL_URL} | sh -s -- -y"; then
    INSTALLED_EXTRAS+=("deno")
    ensure_path_line ".deno/bin" "deno"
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
  if ! curl -fsSL --max-time 900 -o "$tarball" "$url"; then
    err "Could not download the VS Code Server"
    rm -rf "$tmp_dir"
    return 1
  fi
  chmod 0644 "$tarball"

  if [[ -n $sha ]]; then
    if ! printf '%s  %s\n' "$sha" "$tarball" | sha256sum -c - >/dev/null 2>&1; then
      err "Checksum mismatch of the VS Code Server archive"
      rm -rf "$tmp_dir"
      return 1
    fi
  fi

  log "Installing VS Code Server into ${server_dir}"
  if ! run_as_target "set -e; mkdir -p '${server_dir}'; tar -xzf '${tarball}' -C '${server_dir}' --strip-components=1"; then
    err "Could not extract the VS Code Server"
    rm -rf "$tmp_dir"
    return 1
  fi
  rm -rf "$tmp_dir"

  INSTALLED_EXTRAS+=("vscode-server")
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
    if ((${#EXTRAS_SELECTED[@]} > 0)); then
      selected=("${EXTRAS_SELECTED[@]}")
    else
      selected=("${DEFAULT_EXTRAS[@]}")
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

  if ((CHSH)); then
    set_default_shell_zsh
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
    err "Command failed: ${cmd[*]}"
    sed 's/^/    /' "$log_file" >&2
    APT_LAST_ERROR=$(grep -m1 -E '^(E:|Err:)' "$log_file" || true)
    if [[ -z $APT_LAST_ERROR ]]; then
      APT_LAST_ERROR="apt-get exited with an error"
    fi
    rm -f "$log_file"
    return 1
  fi
  rm -f "$log_file"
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
  log "Refreshing apt package index"

  if apt_run update -q; then
    ok "Package index refreshed"
    return 0
  fi

  warn "apt-get update failed, retrying per repository"
  if apt_update_per_source; then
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

  die "apt-get update failed for every repository; rerun with --skip-update to use the existing index"
}

install_packages() {
  log "Installing: ${TO_INSTALL[*]}"
  if apt_run install -y -q --no-install-recommends "${TO_INSTALL[@]}"; then
    ok "apt-get install completed"
  else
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
}

main() {
  check_bash
  parse_args "$@"
  check_platform
  normalize_extras

  if ((DRY_RUN == 0)); then
    ensure_root "$@"
  fi

  build_package_list
  log "Requested packages: ${PACKAGES[*]}"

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
    install_extras
    print_summary

    if ((${#UNAVAILABLE[@]} > 0)) || ((${#FAILED[@]} > 0)) || ((${#FAILED_EXTRAS[@]} > 0)); then
      exit 1
    fi
  fi
  exit 0
}

main "$@"
