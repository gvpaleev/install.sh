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

PACKAGES=()
EXTRA_PACKAGES=()
ALREADY_INSTALLED=()
TO_INSTALL=()
UNAVAILABLE=()
INSTALLED_NOW=()
FAILED=()
SKIPPED_SOURCES=()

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

Options:
  -h, --help         Show this help and exit
      --list         Print the default package list (one per line) and exit
  -n, --dry-run      Show the install plan without changing the system
      --skip-update  Do not run apt-get update
      --defaults     Install the default set plus the given packages
  -v, --verbose      Stream full apt-get output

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
  [[ $status == "install ok installed" ]]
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
  local pkg
  INSTALLED_NOW=()
  FAILED=()

  for pkg in "${TO_INSTALL[@]}"; do
    if is_installed "$pkg"; then
      INSTALLED_NOW+=("$pkg")
    else
      FAILED+=("$pkg")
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
  printf '\n' >&2
  log "Summary"
  print_group "installed now" "${INSTALLED_NOW[@]}"
  print_group "already installed" "${ALREADY_INSTALLED[@]}"
  print_group "unavailable" "${UNAVAILABLE[@]}"
  print_group "failed" "${FAILED[@]}"
  print_group "skipped repos" "${SKIPPED_SOURCES[@]}"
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
}

main() {
  check_bash
  parse_args "$@"
  check_platform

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
    ok "Nothing to do"
    exit 0
  fi

  if ((DRY_RUN)); then
    run_dry_run
    exit 0
  fi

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
    print_summary
    exit 1
  fi

  install_packages
  verify_installation
  print_summary

  if ((${#UNAVAILABLE[@]} > 0)) || ((${#FAILED[@]} > 0)); then
    exit 1
  fi
  exit 0
}

main "$@"
