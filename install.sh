#!/usr/bin/env bash
# paqet-panel / paqet-node installer.
#
#   curl -fsSL https://github.com/behzadea12/Paqet-Panel/releases/latest/download/install.sh | sudo bash
#   sudo bash install.sh                 # interactive wizard (needs a TTY)
#   sudo bash install.sh panel [options]
#   sudo bash install.sh node  --token pqn1.... [options]
#   sudo bash install.sh uninstall panel|node [--purge] [--remove-tunnels]
#
# Releases come from DEFAULT_REPO below unless --repo (or PAQET_REPO) names
# another repository.
#
# Two modes:
#   (A) One-liner / flags: non-interactive. On a port conflict it fails
#       immediately, names the service and PID that hold the port, and
#       prints the exact fix. --yes answers yes to confirmations (it does
#       not enter the wizard). --stop-conflicting is an opt-in to stop the
#       exact unit (or exact PID if there is no unit) so the install can
#       continue; that holder is restarted only if the installer fails.
#   (B) Interactive wizard: sudo bash install.sh  or  --interactive.
#       Also works from a piped one-liner when /dev/tty is available.
#       Asks role, domain, port, email, TLS mode, node options and the
#       other relevant flags, validates each step, then shows a summary
#       and asks to confirm. A busy port offers [Y] stop it, [N] abort,
#       [P] pick another port.
#
# Safety rules: this script never deletes, overwrites or stops anything
# without asking first (--yes answers "yes" to those questions). It never
# uses pkill or killall. Every download is checked against SHA256SUMS, and
# against an ed25519 signature when --pubkey is given. Run with --help.
set -euo pipefail
umask 022

PROGRAM=""
YES=0
DRY_RUN=0
DRY_BIN=""
TAG=""
# Repository whose releases this installer uses by default (--repo or
# PAQET_REPO override it; --from DIR uses no repository).
DEFAULT_REPO="behzadea12/Paqet-Panel"
REPO="${PAQET_REPO:-}"
REPO_SET=0 # 1 = --repo on the command line (the wizard does not ask then)
CORE_REPO="${PAQET_CORE_REPO:-}"
API="${PAQET_API:-https://api.github.com}"
FROM_DIR=""
PUBKEY="${PAQET_PUBKEY:-}"
LISTEN=""
PORT=""
CERT_DIR=""
ACME_HTTP=0 # v0.7.37: built-in ACME with HTTP-01 on port 80 (panel not on 443)
DOMAIN=""
EMAIL=""
NO_TLS=0 # --no-tls: turn HTTPS off on an existing panel
NODE_LISTEN=""
TOKEN="${PAQET_NODE_TOKEN:-}"
REENROLL=0 # --reenroll (v0.7.46)
AS_ROOT=0
NO_START=0
# ACME directory for --domain (default Let's Encrypt production); set it to
# the Let's Encrypt staging URL or a private ACME CA for tests.
ACME_DIR="${PAQET_ACME_DIRECTORY:-}"
INTERACTIVE=0
MENU_MODE=0
LANG_CODE=""
MENU_LANGS=(en zh ru)
API_SET=0
URL_SRC=""
URL_SHA256=""
STOP_CONFLICTING=0
LOG_FILE="${PAQET_INSTALL_LOG:-}"
# Holders stopped to free a port: restored on failure (and listed at the
# end on success, so the user can start them again). Never pkill/killall.
STOPPED_UNITS="" # "unit:port:kind ..."
STOPPED_PIDS=""  # "pid:port:kind ..."

# PAQET_INSTALL_ROOT relocates every path (for tests); never set it on a
# real install.
R=${PAQET_INSTALL_ROOT:-}
PREFIX=$R/opt
CORE_DIR=$PREFIX/paqet/bin
CORE_BIN=$CORE_DIR/paqet
CORE_BIN_ARG="" # --paqet-binary PATH (v0.7.45)
INSTANCES=()    # --paqet-instance LABEL=DIR (node, v0.7.49)
INSTANCES_SET=0
TUNNEL_USER=paqet
TUNNEL_CONF=$R/etc/paqet
VERSIONS_DIR=$PREFIX/paqet/cores
GOST2_CONF=$R/etc/gost2
GOST3_CONF=$R/etc/gost3
# v0.8.0 pinned third-party cores: id, config dir (the panel installs their
# pinned binaries; install.sh only writes units and dirs).
KV_CORES="backpack rathole wattun rakhsh ctunnel waterwall"
# unit_of CORE: the unit name stem, after the project's own naming
# (C-Tunnel's layer-4 engine runs as ctunnel-engine@<name>).
unit_of() { case $1 in ctunnel) echo ctunnel-engine ;; *) echo "$1" ;; esac; }
BACKPACK_CONF=$R/etc/backpack-tunnels
RATHOLE_CONF=$R/etc/rathole-tunnels
WATTUN_CONF=$R/etc/wattun-tunnels
RAKHSH_CONF=$R/etc/rakhsh-tunnels
CTUNNEL_CONF=$R/etc/ctunnel-tunnels
WATERWALL_CONF=$R/etc/waterwall-tunnels
KV_CONFS="$BACKPACK_CONF $RATHOLE_CONF $WATTUN_CONF $RAKHSH_CONF $CTUNNEL_CONF $WATERWALL_CONF"
CORES="paqet gost2 gost3 $KV_CORES"
UNIT_DIR=$R/etc/systemd/system
POLKIT_DIR=$R/etc/polkit-1/rules.d
VAR=$R/var/lib
ETC=$R/etc

usage() {
  cat <<'USAGE'
Usage:
  install.sh                         interactive wizard (requires a terminal)
  install.sh --interactive [options]  same, with flags as defaults
  install.sh panel|node [options]     non-interactive (one-liner / flags)
  install.sh uninstall panel|node [--yes] [--purge] [--remove-tunnels]
                                     download the release's uninstall.sh,
                                     check it against SHA256SUMS and run it

When run with no role, or with --interactive, and a terminal is available
(including /dev/tty when the script was piped: curl … | sudo bash), a
step-by-step wizard asks for the role, domain, port, e-mail, TLS mode,
node options and the other relevant flags, checks each answer, then
prints a summary and asks to confirm.

On a one-liner / flags run, a busy port fails immediately: the message
names the service and PID that hold it and the exact command to fix it.
--yes answers yes to confirmations and never starts the wizard.
--stop-conflicting (opt-in) stops the exact systemd unit, or the exact
PID when there is no unit, so the install can continue; the holder is
restarted if the installer fails. pkill/killall are never used.


Release source:
  --repo OWNER/NAME     repository whose releases carry paqet-panel/paqet-node
                        (default behzadea12/Paqet-Panel)
  --core-repo OWNER/NAME
                        repository with paqet-linux-<arch> (installs the core too)
  --paqet-binary PATH   default paqet core for panel-made tunnels (panel.yaml
                        cores.paqet.binary / node --paqet-binary). Default:
                        keep the configured one exactly as it is (v0.7.46:
                        no automatic move to a newer paqet-X.Y.Z); a
                        configured core that no longer exists is kept with
                        a warning until you pass this flag. Running tunnels
                        and their units are not touched.
  --paqet-instance LABEL=DIR
                        node: an extra paqet config dir (repeatable), e.g.
                        fr=/etc/paqet-fr. Its tunnels show as LABEL-NAME and
                        run as paqet-LABEL-NAME.service; the panel only edits
                        and starts/stops/restarts them (no new tunnels, no
                        drop-ins). The dir's permissions are not changed:
                        files are read through the root helper. An update
                        keeps the configured ones; --no-paqet-instance drops
                        them. Since v0.7.56 dirs that paqet units already
                        use (paqet-LABEL-NAME.service running DIR/NAME.yaml)
                        are found without this flag.
  --api URL             GitHub-compatible API (default https://api.github.com;
                        Gitea/Forgejo: https://host/api/v1)
  --version TAG         release tag (default: latest)
  --from DIR|ARCHIVE    offline install from DIR or release archive (+ SHA256SUMS)
  --url URL             install from a direct archive/binary URL
  --sha256 HEX          expected SHA256 checksum (always enforced when given,
                        even if a sibling SHA256SUMS is present)
  --pubkey BASE64       require a valid ed25519 signature on SHA256SUMS
                        (only for releases you sign yourself: the published
                        releases have no SHA256SUMS.sig)

Panel:
  --listen ADDR         listen address (default 127.0.0.1:8480)
  --port N              listen on 0.0.0.0:N (with --domain: HTTPS on that port)
  --domain NAME --email ADDR
                        serve HTTPS with Let's Encrypt via the built-in ACME
                        client: on 0.0.0.0:443 by default (TLS-ALPN-01); with
                        --port N on 0.0.0.0:N, the certificate is obtained
                        and renewed with HTTP-01 on port 80 (which must be
                        free and reachable). With a certbot certificate in
                        /etc/letsencrypt/live/NAME/ any --port works, port 80
                        is not used and --email is not needed
  --no-tls              serve plain HTTP: removes the HTTPS settings of an
                        existing panel (without it, a re-run with --port or
                        --listen keeps them)

Node:
  --token TOKEN         join token from the panel (or PAQET_NODE_TOKEN)
  --reenroll            enroll again with --token although the node is
                        enrolled (e.g. with another panel): the old
                        credentials are moved to DATA/reenroll-<time>/
  --node-listen ADDR    agent listen address (default 0.0.0.0:9443; firewall
                        it to the panel's IP)

General:
  --menu                open the interactive management menu
  --lang CODE           menu language (en, zh, ru)
  --interactive, -i     step-by-step wizard
  --yes                 answer yes to every confirmation (non-interactive;
                        does not start the wizard)
  --stop-conflicting    one-liner: stop the exact unit or PID that holds a
                        needed port (restored if the installer fails)
  --dry-run             print what would be done, change nothing
  --root                run the service as root (no polkit rule); only if
                        polkit with JavaScript rules is unavailable
  --no-start            install but do not start the service
  -h, --help            this help

Environment:
  PAQET_REPO, PAQET_CORE_REPO, PAQET_API, PAQET_PUBKEY, PAQET_NODE_TOKEN
                        defaults for --repo, --core-repo, --api, --pubkey, --token
  PAQET_ACME_DIRECTORY  ACME directory URL for --domain (https; default
                        Let's Encrypt), for example the Let's Encrypt staging CA
USAGE
}

say() { _log "==> $*"; printf '==> %s\n' "$*" >&2; }
warn() { _log "WARNING: $*"; printf 'WARNING: %s\n' "$*" >&2; }
die() {
  _log "ERROR: $*"
  printf 'ERROR: %s\n' "$*" >&2
  [ -z "${WIZ_EOF_FILE:-}" ] || rm -f -- "$WIZ_EOF_FILE"
  if declare -F restore_holders >/dev/null 2>&1; then
    restore_holders
  fi
  exit 1
}

# confirm QUESTION [DEFAULT]: yes with --yes, otherwise ask on the terminal;
# Enter takes DEFAULT (y or n, default n). Without a terminal (piped install)
# and without --yes the answer is always "no".
confirm() {
  if [ "$YES" = 1 ]; then
    say "$1 -> yes (--yes)"
    return 0
  fi
  local ans="" def=${2:-n} hint="y/N"
  [ "$def" = y ] && hint="Y/n"
  if [ -n "${PAQET_INSTALL_INPUT:-}" ]; then
    # same feed as the wizard, so later "Upgrade it?" questions work
    if [ "$def" = y ]; then ans=$(wiz_ask "$1" "Y"); else ans=$(wiz_ask "$1" "N"); fi
  elif { : </dev/tty; } 2>/dev/null; then
    printf '%s [%s] ' "$1" "$hint" >/dev/tty
    read -r ans </dev/tty || ans=""
    [ -n "$ans" ] || ans=$def
    _log "ask: $1 => $ans"
  fi
  case $ans in
    y | Y | yes | YES) return 0 ;;
  esac
  return 1
}

# run CMD...: execute (argv, never through a shell string) or print it.
run() {
  if [ "$DRY_RUN" = 1 ]; then
    # v0.7.47: to stderr; a run inside a { ... } >file block (rw_paths in
    # the unit) wrote this line into the unit, so every dry run said the
    # unchanged paqet-panel.service would be replaced.
    {
      printf '[dry-run]'
      printf ' %q' "$@"
      printf '\n'
    } >&2
    return 0
  fi
  "$@"
}

# v0.7.47: change owners and modes only when they differ, so re-runs and
# dry runs list only real changes.
# set_owner OWNER:GROUP PATH
set_owner() {
  [ "$(stat -c %U:%G -- "$2" 2>/dev/null)" = "$1" ] || run chown "$1" "$2"
}
# set_mode MODE PATH: exactly MODE (octal).
set_mode() {
  local cur
  cur=$(stat -c %a -- "$2" 2>/dev/null) || cur=""
  if [ -z "$cur" ] || [ $((8#$cur)) != $((8#$1)) ]; then run chmod "$1" "$2"; fi
}
# ensure_dir MODE OWNER:GROUP DIR: create DIR with MODE; an existing dir
# keeps its mode and only gets the missing bits of MODE added (e.g.
# /etc/paqet stays 2770 instead of being reset to 2750; R0 finding).
ensure_dir() {
  local mode=$1 owner=$2 d=$3 cur want
  if [ ! -d "$d" ] || [ -L "$d" ]; then
    run install -d -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$d"
    return 0
  fi
  set_owner "$owner" "$d"
  cur=$((8#$(stat -c %a -- "$d")))
  want=$((8#$mode))
  [ $((cur & want)) = "$want" ] || run chmod "$(printf '%o' $((cur | want)))" "$d"
}
# ensure_dir_exact MODE OWNER:GROUP DIR: like install -d -m MODE (exact
# mode, e.g. private 0750 dirs), quiet when nothing changes.
ensure_dir_exact() {
  local mode=$1 owner=$2 d=$3
  if [ ! -d "$d" ] || [ -L "$d" ]; then
    run install -d -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$d"
    return 0
  fi
  set_owner "$owner" "$d"
  set_mode "$mode" "$d"
}

# put_file DEST MODE OWNER CONTENT_FILE: install a file, asking before
# replacing one that exists with different content.
put_file() {
  local dest=$1 mode=$2 owner=$3 src=$4
  if [ -e "$dest" ]; then
    if cmp -s "$src" "$dest"; then
      return 0
    fi
    if ! confirm "Replace existing $dest?"; then
      warn "kept existing $dest (it differs from the new version)"
      return 0
    fi
    run cp -p "$dest" "$dest.bak.$(date +%Y%m%d%H%M%S)"
  fi
  run install -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$src" "$dest"
}

# need_value OPT VALUE...: an option that takes a value got one (not empty,
# not the next option).
need_value() {
  if [ $# -lt 2 ] || [ -z "$2" ] || [[ $2 == --* ]]; then die "$1 needs a value (see --help)"; fi
}

parse_flags() {
  while [ $# -gt 0 ]; do
    case $1 in
      panel | node)
        [ -z "$PROGRAM" ] || die "role already set to $PROGRAM"
        PROGRAM=$1
        ;;
      --menu) MENU_MODE=1 ;;
      --lang) need_value "$@" && LANG_CODE=$2 && shift ;;
      --url) need_value "$@" && URL_SRC=$2 && shift ;;
      --sha256) need_value "$@" && URL_SHA256=$2 && shift ;;
      --interactive | -i) INTERACTIVE=1 ;;
      --stop-conflicting) STOP_CONFLICTING=1 ;;
      --yes) YES=1 ;;
      --dry-run) DRY_RUN=1 ;;
      --root) AS_ROOT=1 ;;
      --no-start) NO_START=1 ;;
      --repo) need_value "$@" && REPO=$2 && REPO_SET=1 && shift ;;
      --core-repo) need_value "$@" && CORE_REPO=$2 && shift ;;
      --paqet-binary) need_value "$@" && CORE_BIN_ARG=$2 && shift ;;
      --paqet-instance) need_value "$@" && INSTANCES+=("$2") && INSTANCES_SET=1 && shift ;;
      --no-paqet-instance) INSTANCES=() && INSTANCES_SET=1 ;;
      --api) need_value "$@" && API=$2 && API_SET=1 && shift ;;
      --version) need_value "$@" && TAG=$2 && shift ;;
      --from) need_value "$@" && FROM_DIR=$2 && shift ;;
      --pubkey) need_value "$@" && PUBKEY=$2 && shift ;;
      --listen) need_value "$@" && LISTEN=$2 && shift ;;
      --port) need_value "$@" && PORT=$2 && shift ;;
      --domain) need_value "$@" && DOMAIN=$2 && shift ;;
      --email) need_value "$@" && EMAIL=$2 && shift ;;
      --no-tls) NO_TLS=1 ;;
      --token) need_value "$@" && TOKEN=$2 && shift ;;
      --reenroll) REENROLL=1 ;;
      --node-listen) need_value "$@" && NODE_LISTEN=$2 && shift ;;
      -h | --help)
        usage
        exit 0
        ;;
      *) die "unknown option: $1 (see --help)" ;;
    esac
    shift
  done
}

# has_tty: a real terminal, or a test feed in PAQET_INSTALL_INPUT.
has_tty() {
  if [ -n "${PAQET_INSTALL_INPUT:-}" ]; then
    return 0
  fi
  { : </dev/tty; } 2>/dev/null
}

setup_ui() {
  if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
    C0=$(printf '\033[0m')
    C1=$(printf '\033[1m')
    C2=$(printf '\033[32m')
    C3=$(printf '\033[36m')
    C4=$(printf '\033[33m')
    C5=$(printf '\033[31m')
  else
    C0="" C1="" C2="" C3="" C4="" C5=""
  fi
}

_log() {
  [ -n "${LOG_FILE:-}" ] || return 0
  # join tokens (pqn1./pqk1.) never reach the log file
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" | sed 's/pq\([nk]\)1\.[A-Za-z0-9._-]*/pq\11.<redacted>/g' >>"$LOG_FILE" 2>/dev/null || true
}

setup_log() {
  local dir
  if [ -z "$LOG_FILE" ]; then
    if [ -n "$R" ]; then
      dir=$R/var/log
    elif [ "$(id -u)" = 0 ] && [ -d /var/log ]; then
      dir=/var/log
    else
      dir=${TMPDIR:-/tmp}
    fi
    mkdir -p "$dir" 2>/dev/null || dir=${TMPDIR:-/tmp}
    LOG_FILE=$dir/paqet-install-$(date +%Y%m%d-%H%M%S).log
  fi
  if ! (umask 077 && touch "$LOG_FILE") 2>/dev/null; then
    LOG_FILE=${TMPDIR:-/tmp}/paqet-install-$(date +%Y%m%d-%H%M%S).log
    (umask 077 && touch "$LOG_FILE") 2>/dev/null || LOG_FILE=""
  fi
  [ -z "$LOG_FILE" ] || chmod 0600 "$LOG_FILE" 2>/dev/null || true
  _log "start: $*"
  _log "cwd=$(pwd) user=$(id -u) interactive=$INTERACTIVE yes=$YES stop_conflicting=$STOP_CONFLICTING"
}

step() { # step N MSG
  printf '%s[%s]%s %s\n' "$C1$C3" "$1" "$C0" "$2" >&2
  _log "step $1: $2"
}

# unit_of_pid PID: the systemd unit for this exact PID (empty if none).
unit_of_pid() {
  local pid=$1 names u
  [ -n "$pid" ] || return 0
  names=$(systemctl show --pid="$pid" -p Names --value 2>/dev/null || true)
  names=${names#Names=}
  if [ -z "$names" ]; then
    names=$(systemctl show --pid="$pid" -p Names 2>/dev/null | sed 's/^Names=//' || true)
  fi
  names=${names#Names=}
  for u in $names; do
    case $u in
      *.service)
        printf '%s' "$u"
        return 0
        ;;
    esac
  done
  for u in $names; do
    case $u in
      *.socket)
        printf '%s' "$u"
        return 0
        ;;
    esac
  done
}

# describe_from_own OWN: "\"nginx\",pid=13,fd=6 (nginx.service, PID 13)"
describe_from_own() {
  local own=$1 comm pid unit
  comm=$(printf '%s' "$own" | sed -n 's/^"\([^"]*\)".*/\1/p')
  pid=$(printf '%s' "$own" | sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p')
  [ -n "$pid" ] && unit=$(unit_of_pid "$pid")
  if [ -n "$unit" ] && [ -n "$pid" ]; then
    printf '%s (%s, PID %s)' "$own" "$unit" "$pid"
  elif [ -n "$pid" ] && [ -n "$comm" ]; then
    printf '%s (PID %s, process %s, no systemd unit)' "$own" "$pid" "$comm"
  elif [ -n "$pid" ]; then
    printf '%s (PID %s, no systemd unit)' "$own" "$pid"
  else
    printf '%s' "$own"
  fi
}

# stop_holder ADDR KIND: stop the exact unit, or the exact PID if there is
# no unit. Never pkill/killall. Returns 0 when the holder was stopped (or
# would be, in --dry-run). KIND is listen or http01 (for the restore note).
stop_holder() {
  local addr=$1 kind=${2:-listen} own comm pid unit
  own=$(port_owner "$addr")
  [ -n "$own" ] || return 0
  comm=$(printf '%s' "$own" | sed -n 's/^"\([^"]*\)".*/\1/p')
  pid=$(printf '%s' "$own" | sed -n 's/.*pid=\([0-9][0-9]*\).*/\1/p')
  [ -n "$pid" ] && unit=$(unit_of_pid "$pid")
  if [ -n "$unit" ]; then
    say "stopping $unit (PID ${pid:-unknown}) to free port ${addr##*:}"
    if [ "$DRY_RUN" = 1 ]; then
      printf '[dry-run] systemctl stop -- %q\n' "$unit"
    else
      systemctl stop -- "$unit" || {
        warn "could not stop $unit"
        return 1
      }
    fi
    STOPPED_UNITS="$STOPPED_UNITS $unit:${addr##*:}:$kind"
    _log "stopped unit $unit port ${addr##*:} kind $kind"
    return 0
  fi
  if [ -z "$pid" ]; then
    warn "could not find a PID for the process on port ${addr##*:}: $own"
    return 1
  fi
  # Tests use a relocated root and invented PIDs: never send a signal.
  if [ -n "$R" ]; then
    say "would stop PID $pid (process ${comm:-unknown}) to free port ${addr##*:} (not signalled in the test root)"
    STOPPED_PIDS="$STOPPED_PIDS $pid:${addr##*:}:$kind"
    return 0
  fi
  if [ ! -d "/proc/$pid" ]; then
    warn "PID $pid is no longer running"
    return 1
  fi
  if [ -n "$comm" ] && [ -r "/proc/$pid/comm" ]; then
    local got
    got=$(tr -d '\n' <"/proc/$pid/comm" 2>/dev/null || true)
    if [ -n "$got" ] && [ "$got" != "$comm" ]; then
      warn "refusing to stop PID $pid: /proc/$pid/comm is $got, expected $comm"
      return 1
    fi
  fi
  say "stopping PID $pid (process ${comm:-unknown}, no systemd unit) to free port ${addr##*:}"
  if [ "$DRY_RUN" = 1 ]; then
    printf '[dry-run] kill -TERM -- %q\n' "$pid"
  else
    kill -TERM -- "$pid" || {
      warn "could not stop PID $pid"
      return 1
    }
  fi
  STOPPED_PIDS="$STOPPED_PIDS $pid:${addr##*:}:$kind"
  _log "stopped pid $pid port ${addr##*:} kind $kind"
}

restore_holders() {
  local rec unit port kind pid rest
  [ -n "${STOPPED_UNITS:-}${STOPPED_PIDS:-}" ] || return 0
  say "restoring processes that were stopped to free a port"
  for rec in $STOPPED_UNITS; do
    unit=${rec%%:*}
    rest=${rec#*:}
    port=${rest%%:*}
    kind=${rest#*:}
    say "starting $unit again (it held port $port, $kind)"
    if [ "$DRY_RUN" = 1 ]; then
      printf '[dry-run] systemctl start -- %q\n' "$unit"
    else
      systemctl start -- "$unit" || warn "could not start $unit again; run: systemctl start $unit"
    fi
  done
  for rec in $STOPPED_PIDS; do
    pid=${rec%%:*}
    rest=${rec#*:}
    port=${rest%%:*}
    kind=${rest#*:}
    warn "PID $pid (port $port, $kind) was stopped and cannot be restarted automatically (it had no systemd unit). Start that program again yourself if you still need it."
  done
  STOPPED_UNITS=""
  STOPPED_PIDS=""
}

report_stopped_holders() {
  local rec unit port kind pid rest
  [ -n "${STOPPED_UNITS:-}${STOPPED_PIDS:-}" ] || return 0
  printf '\n%sThe following were left stopped so this install can use their port:%s\n' "$C4" "$C0"
  for rec in $STOPPED_UNITS; do
    unit=${rec%%:*}
    rest=${rec#*:}
    port=${rest%%:*}
    kind=${rest#*:}
    printf '  %s (port %s, %s) — start it again with: systemctl start %s\n' "$unit" "$port" "$kind" "$unit"
  done
  for rec in $STOPPED_PIDS; do
    pid=${rec%%:*}
    rest=${rec#*:}
    port=${rest%%:*}
    kind=${rest#*:}
    printf '  PID %s (port %s, %s) had no systemd unit; start that program again yourself if you still need it.\n' "$pid" "$port" "$kind"
  done
  if printf '%s %s\n' "$STOPPED_UNITS" "$STOPPED_PIDS" | grep -q ':http01'; then
    printf '  Note: the built-in HTTP-01 challenge needs port 80 free for every renewal, not only the first certificate.\n'
  fi
}

# handle_port_conflict SVC ADDR HINT KIND
# KIND=listen|http01. On a free port: return 0. Interactive: Y/N/P.
# Non-interactive: die, unless --stop-conflicting (then stop and continue).
handle_port_conflict() {
  local svc=$1 addr=$2 hint=$3 kind=${4:-listen} own ans newp
  [ "$NO_START" = 1 ] && return 0
  own=$(port_busy_msg "$svc" "$addr")
  [ -n "$own" ] || return 0
  local state="nothing was changed"
  systemctl is-active --quiet "$svc" 2>/dev/null && state="nothing was changed; the running $svc keeps its current settings"

  conflict_die() {
    die "port ${addr##*:} is already used by: $own
  $state. Exact fix (pick one):
    - free that port (stop the unit named above, or the exact PID), or
    - $hint
    - opt-in to stop that exact holder and continue:
        $(rerun_cmd -s) ${PROGRAM:-panel} --stop-conflicting ${DOMAIN:+--domain $DOMAIN} ${EMAIL:+--email $EMAIL} ${PORT:+--port $PORT}
    - or run the wizard and choose [Y] stop / [P] another port:
        $(rerun_cmd -s) --interactive"
  }

  if [ "$INTERACTIVE" = 1 ] && [ "$YES" != 1 ]; then
    printf '%sPort %s is already used by: %s%s\n' "$C5$C1" "${addr##*:}" "$own" "$C0" >&2
    if [ "$kind" = http01 ]; then
      printf '  The built-in Let'\''s Encrypt HTTP-01 challenge needs port 80. [Y] stop this holder for the install (it stays stopped so renewals work; it is restarted if the installer fails). [N] abort. [P] switch the panel to port 443 (TLS-ALPN-01, port 80 not used).\n' >&2
    else
      printf '  [Y] stop this exact unit or PID so the install can use the port (restarted if the installer fails). [N] abort. [P] choose another port.\n' >&2
    fi
    while true; do
      ans=$(wiz_ask "Port ${addr##*:} busy: [Y] stop / [N] abort / [P] other port" "N")
      case $ans in
        y | Y | yes | YES)
          stop_holder "$addr" "$kind" || die "could not stop the holder of port ${addr##*:}: $own"
          if [ "$DRY_RUN" != 1 ] && [ -z "$R" ]; then
            own=$(port_busy_msg "$svc" "$addr")
            [ -z "$own" ] || die "port ${addr##*:} is still used by: $own after the stop"
          fi
          return 0
          ;;
        n | N | no | NO)
          die "aborted: port ${addr##*:} is already used by: $own
  $state."
          ;;
        p | P)
          if [ "$kind" = http01 ]; then
            say "switching to port 443 (TLS-ALPN-01); port 80 will not be used"
            PORT=443
            LISTEN=0.0.0.0:443
            LISTEN_SET=1
            ACME_HTTP=0
            return 0
          fi
          newp=$(wiz_ask "New port" "$(free_port)")
          if ! [[ $newp =~ ^[0-9]{1,5}$ ]] || [ "$newp" -lt 1 ] || [ "$newp" -gt 65535 ]; then
            warn "port must be 1-65535"
            continue
          fi
          # v0.7.43: keep the address part (a loopback panel stays on
          # loopback; only the port changes)
          if [ "$svc" = paqet-node ]; then
            NODE_LISTEN=${addr%:*}:$newp
            NODE_LISTEN_SET=1
            handle_port_conflict "$svc" "$NODE_LISTEN" "$hint" listen
          else
            LISTEN=${addr%:*}:$newp
            PORT=""
            [ "${addr%:*}" != 0.0.0.0 ] || PORT=$newp
            LISTEN_SET=1
            handle_port_conflict "$svc" "$LISTEN" "$(rerun_cmd -s) panel --port $(free_port)${DOMAIN:+ --domain $DOMAIN}${EMAIL:+ --email $EMAIL}" listen
          fi
          return 0
          ;;
        *) warn "please answer Y, N or P" ;;
      esac
    done
  fi

  if [ "$STOP_CONFLICTING" = 1 ]; then
    say "port ${addr##*:} is used by: $own; --stop-conflicting will stop that exact holder"
    stop_holder "$addr" "$kind" || conflict_die
    if [ "$DRY_RUN" != 1 ] && [ -z "$R" ]; then
      own=$(port_busy_msg "$svc" "$addr")
      [ -z "$own" ] || conflict_die
    fi
    return 0
  fi
  conflict_die
}

# wiz_eof: the input ended (Ctrl-D, closed terminal or answer file): the
# default is used, but a question that keeps getting no answer (a loop
# whose default is not valid) stops the installer instead of spinning.
# wiz_ask runs in $(...), so the count lives in a file (WIZ_EOF_FILE, made
# by run_wizard) and the stop is a TERM to this installer's own PID.
WIZ_EOF_FILE=""
wiz_eof() {
  ans=""
  [ -n "$WIZ_EOF_FILE" ] && [ -f "$WIZ_EOF_FILE" ] || return 0
  printf 'x' >>"$WIZ_EOF_FILE"
  if [ "$(wc -c <"$WIZ_EOF_FILE")" -gt 20 ]; then
    printf '\nERROR: no more input from the terminal; stopped before any change\n' >&2
    _log "ERROR: wizard input closed"
    rm -f -- "$WIZ_EOF_FILE"
    kill -TERM $$
  fi
}

wiz_ask() { # wiz_ask PROMPT [DEFAULT]
  local prompt=$1 def=${2-} ans=""
  if [ -n "${PAQET_INSTALL_INPUT:-}" ]; then
    printf '%s' "$prompt" >&2
    [ -n "$def" ] && printf ' [%s]' "$def" >&2
    printf ': ' >&2
    IFS= read -r ans <&3 || wiz_eof
  else
    printf '%s' "$prompt" >/dev/tty
    [ -n "$def" ] && printf ' [%s]' "$def" >/dev/tty
    printf ': ' >/dev/tty
    IFS= read -r ans </dev/tty || wiz_eof
  fi
  ans=${ans#"${ans%%[![:space:]]*}"}
  ans=${ans%"${ans##*[![:space:]]}"}
  [ -n "$ans" ] || ans=$def
  _log "ask: $prompt => $ans"
  printf '%s' "$ans"
}

wiz_secret() { # wiz_secret PROMPT: like wiz_ask, typed without echo, never logged
  local prompt=$1 ans=""
  if [ -n "${PAQET_INSTALL_INPUT:-}" ]; then
    printf '%s: ' "$prompt" >&2
    IFS= read -r ans <&3 || wiz_eof
    printf '\n' >&2
  else
    printf '%s: ' "$prompt" >/dev/tty
    IFS= read -rs ans </dev/tty || wiz_eof
    printf '\n' >/dev/tty
  fi
  ans=${ans#"${ans%%[![:space:]]*}"}
  ans=${ans%"${ans##*[![:space:]]}"}
  if [ -n "$ans" ]; then _log "ask: $prompt => (hidden, ${#ans} chars)"; else _log "ask: $prompt => (empty)"; fi
  printf '%s' "$ans"
}

wiz_yn() { # wiz_yn PROMPT DEFAULT(y/n)  -> 0=yes
  local def=$2 ans
  while true; do
    ans=$(wiz_ask "$1" "$def")
    case $ans in
      y | Y | yes | YES) return 0 ;;
      n | N | no | NO) return 1 ;;
      *) warn "please answer y or n" ;;
    esac
  done
}

host_ipv4s() {
  if command -v ip >/dev/null; then
    ip -4 -o addr show 2>/dev/null | awk '{print $4}' | cut -d/ -f1
  else
    hostname -I 2>/dev/null | tr ' ' '\n'
  fi
}

domain_points_here() { # domain_points_here NAME  (0 = yes or skipped)
  local name=$1 hip dip match=0
  if [ -n "$R" ]; then
    say "domain DNS check skipped under PAQET_INSTALL_ROOT"
    return 0
  fi
  if ! command -v getent >/dev/null; then
    warn "getent is not available; cannot check whether $name points at this server"
    return 1
  fi
  dip=$(getent ahostsv4 "$name" 2>/dev/null | awk '{print $1}' | sort -u)
  if [ -z "$dip" ]; then
    warn "$name did not resolve to an IPv4 address"
    return 1
  fi
  hip=$(host_ipv4s | sort -u)
  say "DNS for $name: $(printf '%s' "$dip" | tr '\n' ' ')"
  say "addresses of this server: $(printf '%s' "$hip" | tr '\n' ' ')"
  for a in $dip; do
    for b in $hip; do
      [ "$a" = "$b" ] && match=1
    done
  done
  [ "$match" = 1 ]
}

wizard_preflight() {
  local ok=1 kb
  step "preflight" "checking systemd, disk, and network"
  if [ -n "$R" ]; then
    say "systemd: skipped under PAQET_INSTALL_ROOT (test)"
  elif [ -d /run/systemd/system ]; then
    say "systemd: ok"
  else
    warn "systemd does not appear to be running (/run/systemd/system is missing)"
    ok=0
  fi
  kb=$(df -Pk "${R:-/}" 2>/dev/null | awk 'NR==2 { print $4 }')
  if [ -n "$kb" ] && [ "$kb" -lt 102400 ]; then
    warn "only ${kb} KiB free on ${R:-/} (want at least 100 MiB)"
    ok=0
  elif [ -n "$kb" ]; then
    say "disk space: $((kb / 1024)) MiB free"
  fi
  if [ -n "$FROM_DIR" ]; then
    say "network: offline install (--from $FROM_DIR)"
  elif [ -n "$URL_SRC" ]; then
    say "network: direct URL ($URL_SRC)"
  elif [ -n "$R" ]; then
    say "network: skipped under PAQET_INSTALL_ROOT (test)"
  else
    if curl -fsSI --max-time 8 --proto '=https,http' "$API" >/dev/null 2>&1; then
      say "GitHub/API reachable: $API"
    else
      warn "cannot reach $API (needed unless you pass --from DIR)"
      ok=0
    fi
  fi
  if [ "$DRY_RUN" != 1 ]; then
    check_prereqs
    if [ -z "$PREREQ_MISSING" ]; then
      say "prerequisites: ok"
    elif [ -n "$PREREQ_PKGS" ]; then
      say "missing on this server: $PREREQ_MISSING"
      if wiz_yn "Install the missing packages ($PREREQ_PKGS) with $PKG_MGR (after the summary)?" "y"; then
        PREREQ_OK=y
      else
        PREREQ_OK=n
      fi
    else
      warn "missing on this server: $PREREQ_MISSING (no supported package manager found; install them yourself)"
    fi
  fi
  [ "$ok" = 1 ] && return 0
  if wiz_yn "A preflight check failed. Continue anyway?" "n"; then
    return 0
  fi
  die "aborted at preflight"
}

run_wizard() {
  local ans mode def_mode
  setup_ui
  if [ -n "${PAQET_INSTALL_INPUT:-}" ]; then
    if ! { : <&3; } 2>/dev/null; then
      exec 3<"$PAQET_INSTALL_INPUT" || die "cannot read PAQET_INSTALL_INPUT=$PAQET_INSTALL_INPUT"
    fi
  elif ! has_tty; then
    die "--interactive needs a terminal (or was piped without /dev/tty). Re-run in a terminal: $(rerun_cmd)
  Without a terminal, give the role and flags instead: $(rerun_cmd -s) panel|node [options] (see --help)."
  fi
  WIZ_EOF_FILE=$(mktemp)
  printf '%s\n' "${C1}${C2}paqet installer — step-by-step wizard${C0}" >&2
  [ -n "$LOG_FILE" ] && printf 'Log: %s\n' "$LOG_FILE" >&2
  wizard_preflight

  step 1 "role"
  if [ -z "$PROGRAM" ]; then
    while true; do
      ans=$(wiz_ask "Install the panel or a node agent? (panel/node)" "panel")
      case $ans in
        panel | node)
          PROGRAM=$ans
          break
          ;;
        *) warn "please answer panel or node" ;;
      esac
    done
  else
    say "role: $PROGRAM (from the command line)"
  fi

  local keep_cfg=0 cur_listen="" cur_tls=""
  if [ "$PROGRAM" = panel ] && [ -f "$ETC/paqet-panel/panel.yaml" ] &&
    [ -z "$DOMAIN" ] && [ -z "$PORT" ] && [ -z "$LISTEN" ]; then
    # v0.7.43: an upgrade through the wizard keeps the address and TLS of
    # the existing panel unless the operator wants to change them.
    cur_listen=$(sed -n 's/^listen: *"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$ETC/paqet-panel/panel.yaml" | head -n 1)
    cur_tls=$(sed -n 's/^ *domains: *\[ *"\([^"]*\)".*/\1/p' "$ETC/paqet-panel/panel.yaml" | head -n 1)
    [ -n "$cur_tls" ] || ! grep -q '^ *cert_file:' "$ETC/paqet-panel/panel.yaml" || cur_tls="certificate files"
    say "existing panel found: listen ${cur_listen:-?}, TLS ${cur_tls:-none}"
    if wiz_yn "Keep its current address and TLS settings (only upgrade)?" "y"; then
      keep_cfg=1
    fi
  elif [ "$PROGRAM" = node ] && [ -z "$NODE_LISTEN" ] &&
    { [ -f "$UNIT_DIR/paqet-node.service" ] || [ -f "$ETC/paqet-node/listen" ]; }; then
    cur_listen=$(unit_arg "$UNIT_DIR/paqet-node.service" --listen)
    [ -n "$cur_listen" ] || cur_listen=$(head -n 1 "$ETC/paqet-node/listen" 2>/dev/null || true)
    if [ -n "$cur_listen" ]; then
      say "existing node agent found: listen $cur_listen"
      if wiz_yn "Keep its current listen address $cur_listen?" "y"; then
        keep_cfg=1
      fi
    fi
  fi

  if [ "$PROGRAM" = panel ] && [ "$keep_cfg" = 1 ]; then
    say "keeping the panel's address and TLS settings"
  elif [ "$PROGRAM" = panel ]; then
    step 2 "domain and TLS"
    if [ -z "$DOMAIN" ]; then
      if wiz_yn "Serve the panel with a domain name and HTTPS?" "n"; then
        while true; do
          DOMAIN=$(wiz_ask "Domain name" "")
          [[ $DOMAIN =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] && break
          warn "domain must be a DNS name (example: panel.example.com)"
        done
      fi
    else
      say "domain: $DOMAIN (from the command line)"
    fi
    if [ -n "$DOMAIN" ]; then
      if domain_points_here "$DOMAIN"; then
        say "$DOMAIN points at this server"
      else
        warn "$DOMAIN does not resolve to an IPv4 address of this server (Let's Encrypt will fail until it does)"
        wiz_yn "Continue anyway?" "n" || die "aborted: domain $DOMAIN does not point at this server"
      fi
      if [ -f "$R/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ] && [ -f "$R/etc/letsencrypt/live/$DOMAIN/privkey.pem" ]; then
        say "found a certbot certificate in /etc/letsencrypt/live/$DOMAIN/"
        def_mode=3
      else
        def_mode=1
      fi
      if [ -z "$PORT" ] && [ -z "$LISTEN" ]; then
        printf '  TLS mode:\n    1) listen on 443, certificate via TLS-ALPN-01 (no port 80)  [default]\n    2) listen on another port, certificate via HTTP-01 on port 80\n    3) use an existing certificate in /etc/letsencrypt/live/%s/\n' "$DOMAIN" >&2
        while true; do
          mode=$(wiz_ask "TLS mode" "$def_mode")
          case $mode in
            1)
              PORT=443
              break
              ;;
            2)
              while true; do
                PORT=$(wiz_ask "Panel HTTPS port" "8880")
                if ! [[ $PORT =~ ^[0-9]{1,5}$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
                  warn "port must be 1-65535"
                  continue
                fi
                [ "$PORT" != 80 ] && break
                warn "port 80 is reserved for the HTTP-01 challenge; choose 443 or another port"
              done
              break
              ;;
            3)
              if [ ! -f "$R/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]; then
                warn "no certificate in $R/etc/letsencrypt/live/$DOMAIN/"
                continue
              fi
              PORT=$(wiz_ask "Panel HTTPS port" "443")
              break
              ;;
            *) warn "please choose 1, 2 or 3" ;;
          esac
        done
      fi
      if [ -z "$EMAIL" ] && [ ! -f "$R/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]; then
        while true; do
          EMAIL=$(wiz_ask "E-mail for Let's Encrypt" "")
          [[ $EMAIL == *@*.* ]] && break
          warn "a valid e-mail address is required for the built-in ACME client"
        done
      fi
    else
      # the wizard asked: keep the current TLS (no), HTTPS (no)
      [ -z "$cur_tls" ] || NO_TLS=1
      step 3 "listen address"
      if [ -z "$LISTEN" ] && [ -z "$PORT" ]; then
        if wiz_yn "Listen on a public port (0.0.0.0)?" "n"; then
          PORT=$(wiz_ask "Panel port" "8480")
        else
          LISTEN=$(wiz_ask "Listen address" "127.0.0.1:8480")
        fi
      fi
    fi
  else
    step 2 "node options"
    if [ -z "$TOKEN" ]; then
      while true; do
        TOKEN=$(wiz_secret "Join token from the panel (pqn1.…, hidden while typing; empty if already enrolled)")
        [ -z "$TOKEN" ] || [[ $TOKEN =~ ^pq[nk]1\.[A-Za-z0-9._-]+$ ]] && break
        warn "that does not look like a join token (it starts with pqn1.); paste it again"
      done
      [ -z "$TOKEN" ] || say "join token received (${#TOKEN} characters)"
    fi
    if [ -z "$NODE_LISTEN" ] && [ "$keep_cfg" != 1 ]; then
      while true; do
        NODE_LISTEN=$(wiz_ask "Agent listen address" "0.0.0.0:9443")
        [[ $NODE_LISTEN =~ ^[][A-Za-z0-9.:-]*:[0-9]{1,5}$ ]] && break
        warn "listen address must be HOST:PORT (example: 0.0.0.0:9443)"
      done
    fi
  fi

  if [ -z "$FROM_DIR" ] && [ "$REPO_SET" = 0 ]; then
    step "repo" "release source"
    local def_repo=${REPO:-$DEFAULT_REPO}
    while true; do
      REPO=$(wiz_ask "GitHub repository with the release (Enter keeps it)" "$def_repo")
      [[ $REPO =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] && break
      warn "repository must be OWNER/NAME (example: $DEFAULT_REPO)"
    done
  fi

  step "summary" "review and confirm"
  printf '%s------------ summary ------------%s\n' "$C1" "$C0" >&2
  printf '  role:           %s\n' "$PROGRAM" >&2
  if [ "$PROGRAM" = panel ]; then
    printf '  domain:         %s\n' "${DOMAIN:-none}" >&2
    printf '  email:          %s\n' "${EMAIL:-none}" >&2
    if [ "$keep_cfg" = 1 ]; then
      printf '  port/listen:    keep current (%s, TLS %s)\n' "${cur_listen:-?}" "${cur_tls:-none}" >&2
    else
      printf '  port/listen:    %s\n' "${LISTEN:-${PORT:+0.0.0.0:$PORT}}" >&2
    fi
  else
    if [ -n "$TOKEN" ]; then
      printf '  token:          %s…\n' "${TOKEN%%.*}" >&2
    else
      printf '  token:          (none)\n' >&2
    fi
    if [ "$keep_cfg" = 1 ]; then
      printf '  node-listen:    keep current (%s)\n' "$cur_listen" >&2
    else
      printf '  node-listen:    %s\n' "${NODE_LISTEN:-0.0.0.0:9443}" >&2
    fi
  fi
  printf '  repo:           %s\n' "${REPO:-none}" >&2
  printf '  version:        %s\n' "${TAG:-latest}" >&2
  printf '  core-repo:      %s\n' "${CORE_REPO:-none}" >&2
  printf '  from:           %s\n' "${FROM_DIR:-github}" >&2
  if [ -n "$PREREQ_PKGS" ]; then
    if [ "$PREREQ_OK" = y ]; then printf '  packages:       install %s\n' "$PREREQ_PKGS" >&2; else printf '  packages:       missing %s (not installing)\n' "$PREREQ_PKGS" >&2; fi
  fi
  printf '  dry-run:        %s\n' "$DRY_RUN" >&2
  printf '  log:            %s\n' "${LOG_FILE:-none}" >&2
  printf '%s---------------------------------%s\n' "$C1" "$C0" >&2
  wiz_yn "Proceed with the install?" "y" || die "aborted by the operator"
  rm -f -- "$WIZ_EOF_FILE"
  WIZ_EOF_FILE=""
}

maybe_wizard() {
  if [ "$YES" = 1 ]; then
    if [ "$INTERACTIVE" = 1 ] || [ "$MENU_MODE" = 1 ]; then
      die "--yes keeps the non-interactive mode; omit --yes to use the menu/wizard, or pass panel|node and the flags"
    fi
    if [ -z "$PROGRAM" ]; then
      die "first argument must be 'panel' or 'node' ( --yes does not start the wizard; see --help )"
    fi
    return 0
  fi
  if [ "$MENU_MODE" = 1 ]; then
    has_tty || die "no terminal available for the interactive menu"
    return 0
  fi
  if [ "$INTERACTIVE" = 1 ]; then
    run_wizard
    return 0
  fi
  if [ -z "$PROGRAM" ]; then
    if has_tty; then
      if [ -z "$FROM_DIR" ] && [ "$API_SET" = 0 ] && [ "$REPO_SET" = 0 ] && [ -z "$URL_SRC" ]; then
        MENU_MODE=1
        return 0
      fi
      INTERACTIVE=1
      run_wizard
      return 0
    fi
    die "first argument must be 'panel' or 'node'. For the interactive menu or wizard, run the installer in a terminal: $(rerun_cmd)
  Without a terminal, give the role and flags instead: $(rerun_cmd -s) panel|node [options] (see --help)."
  fi
}


# --- module: 10-cli-prereqs.sh ---
parse_args() {
  parse_flags "$@"
  setup_ui
  setup_log "$*"
  maybe_wizard
  validate_args
}


validate_args() {
  local re_repo='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'
  local re_tag='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
  if [ -n "$URL_SRC" ]; then
    [ -z "$FROM_DIR" ] || die "use either --url or --from, not both"
    case $URL_SRC in
      https://*) ;;
      http://127.0.0.1* | http://localhost*) warn "using a plain-http URL on loopback" ;;
      *) die "--url must use https" ;;
    esac
  fi
  if [ -n "$URL_SHA256" ]; then
    [[ $URL_SHA256 =~ ^[0-9a-fA-F]{64}$ ]] || die "--sha256 must be a 64-character hex digest"
  fi
  if [ -z "$FROM_DIR" ] && [ -z "$URL_SRC" ]; then
    REPO=${REPO:-$DEFAULT_REPO}
    [[ $REPO =~ $re_repo ]] || die "--repo must be OWNER/NAME"
  fi
  [ -z "$REPO" ] || [[ $REPO =~ $re_repo ]] || die "--repo must be OWNER/NAME"
  [ -z "$CORE_REPO" ] || [[ $CORE_REPO =~ $re_repo ]] || die "--core-repo must be OWNER/NAME"
  [ -z "$TAG" ] || [[ $TAG =~ $re_tag ]] || die "invalid --version"
  case $API in
    https://*) ;;
    http://127.0.0.1* | http://localhost*) warn "using a plain-http release mirror on loopback" ;;
    *) die "--api must use https" ;;
  esac
  if [ -n "$PORT" ]; then
    if ! [[ $PORT =~ ^[0-9]{1,5}$ ]] || [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then die "--port must be 1-65535"; fi
    [ -z "$LISTEN" ] || die "use either --port or --listen"
    LISTEN=0.0.0.0:$PORT
  fi
  if [ "$NO_TLS" = 1 ]; then
    [ "$PROGRAM" = panel ] || die "--no-tls is a panel option"
    [ -z "$DOMAIN$EMAIL" ] || die "use either --no-tls or --domain/--email"
  fi
  if [ -n "$DOMAIN" ] || [ -n "$EMAIL" ]; then
    [ "$PROGRAM" = panel ] || die "--domain/--email are panel options"
    [[ $DOMAIN =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || die "--domain must be a DNS name"
    if [ -f "$R/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ] && [ -f "$R/etc/letsencrypt/live/$DOMAIN/privkey.pem" ]; then
      CERT_DIR=$R/etc/letsencrypt/live/$DOMAIN # existing certbot cert: any port
    else
      [[ $EMAIL == *@*.* ]] || die "--email is required with --domain when no certificate exists in /etc/letsencrypt/live/$DOMAIN (built-in Let's Encrypt)"
      if [ -n "$LISTEN" ] && [[ $LISTEN != *:443 ]]; then
        # v0.7.37: HTTPS on another port; the certificate comes via HTTP-01
        # on port 80 (the panel answers only the challenge there).
        [[ $LISTEN != *:80 ]] || die "--domain cannot serve the panel on port 80 (port 80 answers the Let's Encrypt HTTP-01 challenge); use --port 443 or another port"
        ACME_HTTP=1
      fi
    fi
    LISTEN=${LISTEN:-0.0.0.0:443}
  fi
  if [ -n "$ACME_DIR" ]; then
    [[ $ACME_DIR =~ ^https://[A-Za-z0-9.:/_-]+$ ]] || die "PAQET_ACME_DIRECTORY must be an https:// URL"
    if [ -z "$DOMAIN" ] || [ -n "$CERT_DIR" ]; then warn "PAQET_ACME_DIRECTORY is only used with --domain and the built-in ACME client; ignored"; fi
  fi
  LISTEN_SET=0
  [ -z "$LISTEN" ] || LISTEN_SET=1
  LISTEN=${LISTEN:-127.0.0.1:8480}
  NODE_LISTEN_SET=0
  [ -z "$NODE_LISTEN" ] || NODE_LISTEN_SET=1
  NODE_LISTEN=${NODE_LISTEN:-0.0.0.0:9443}
  local re_addr='^[][A-Za-z0-9.:-]*:[0-9]{1,5}$'
  for v in "$LISTEN" "$NODE_LISTEN"; do
    [[ $v =~ $re_addr ]] || die "invalid listen address: $v"
    local p=$((10#${v##*:}))
    if [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then die "invalid listen address: $v (the port must be 1-65535)"; fi
  done
  if [ -n "$TOKEN" ]; then
    [[ $TOKEN =~ ^pq[nk]1\.[A-Za-z0-9._-]+$ ]] || die "the join token looks malformed"
  fi
  if [ -n "$PUBKEY" ]; then
    [[ $PUBKEY =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "--pubkey must be a base64 ed25519 key"
  fi
}

# detect_arch: release suffix for this host (uname -m → amd64/arm64/armv7/386/riscv64).
detect_arch() {
  case $(uname -m) in
    x86_64 | amd64) echo amd64 ;;
    aarch64 | arm64) echo arm64 ;;
    armv7l | armv7 | armhf) echo armv7 ;;
    i386 | i486 | i586 | i686 | x86) echo 386 ;;
    riscv64) echo riscv64 ;;
    *) return 1 ;;
  esac
}

preflight() {
  [ "$DRY_RUN" = 1 ] || [ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root (sudo)"
  [ "$(uname -s)" = Linux ] || die "Linux only"
  command -v systemctl >/dev/null || die "systemd is required"
  # v0.8.0: a bad --paqet-binary stops the install before anything is
  # replaced (it was found only after the new panel binary was in place).
  if [ -n "$CORE_BIN_ARG" ] && [ -z "$CORE_REPO" ]; then
    case $CORE_BIN_ARG in /*) ;; *) die "--paqet-binary needs an absolute path" ;; esac
    if [ ! -f "$R$CORE_BIN_ARG" ] || [ ! -x "$R$CORE_BIN_ARG" ]; then
      die "--paqet-binary $CORE_BIN_ARG is not an executable file (nothing was changed)"
    fi
  fi
  ARCH=$(detect_arch) || die "unsupported architecture $(uname -m) (need linux-amd64, linux-arm64, linux-armv7, linux-386 or linux-riscv64)"
  ensure_prereqs
  for c in sha256sum install cmp; do
    command -v "$c" >/dev/null || die "missing tool: $c"
  done
  if [ -z "$FROM_DIR" ]; then
    command -v curl >/dev/null || die "curl is required (or use --from DIR)"
  fi
  if [ -n "$PUBKEY" ]; then
    command -v openssl >/dev/null || die "openssl (3.x) is required for --pubkey"
  fi
  if [ "$AS_ROOT" = 0 ] && ! polkit_js; then
    warn "polkit with JavaScript rules was not found; the service cannot manage paqet@ units as an unprivileged user."
    say "without polkit the $PROGRAM service runs as root, still sandboxed by systemd (install polkitd and re-run to use an unprivileged user)"
    confirm "Run the $PROGRAM service as root (sandboxed)?" y || die "aborted; install polkit (polkitd) or pass --root"
    AS_ROOT=1
  elif [ "$AS_ROOT" = 0 ] && ! polkit_up; then
    warn "polkit is installed but its service (polkit.service) does not run; the service cannot manage paqet@ units as an unprivileged user."
    say "so the $PROGRAM service runs as root, still sandboxed by systemd (see: systemctl status polkit; fix it and re-run to use an unprivileged user)"
    confirm "Run the $PROGRAM service as root (sandboxed)?" y || die "aborted; install polkit (polkitd) or pass --root"
    AS_ROOT=1
  fi
}

# --- prerequisites (v0.7.44) -----------------------------------------------
# missing_prereqs: prints "TOOL" words for what this host lacks: curl,
# certs, tar, xz (GitHub release archives), sha256sum/install (coreutils),
# cmp (diffutils), libpcap (the paqet core links libpcap.so.0.8) and polkit
# (so the service can run unprivileged; optional).
PKG_MGR=""
PREREQ_MISSING=""
PREREQ_PKGS=""
PREREQ_OK="" # y = install them, n = do not (wizard answer); empty = ask later
have_libpcap() {
  if command -v ldconfig >/dev/null 2>&1 && ldconfig -p 2>/dev/null | grep -Eq 'libpcap\.so\.(0\.8|1)[[:space:]]'; then
    return 0
  fi
  local d
  for d in /lib /usr/lib /lib64 /usr/lib64 /lib/*-linux-gnu* /usr/lib/*-linux-gnu*; do
    [ -e "$d/libpcap.so.0.8" ] || [ -e "$d/libpcap.so.1" ] && return 0
  done
  return 1
}
missing_prereqs() {
  local m=""
  [ -n "$FROM_DIR" ] || command -v curl >/dev/null || m="$m curl"
  [ -n "$FROM_DIR" ] || [ -e /etc/ssl/certs/ca-certificates.crt ] || [ -e /etc/pki/tls/certs/ca-bundle.crt ] || [ -e /etc/ssl/cert.pem ] || m="$m certs"
  command -v tar >/dev/null || m="$m tar"
  [ -n "$FROM_DIR" ] || command -v xz >/dev/null || m="$m xz"
  { command -v sha256sum >/dev/null && command -v install >/dev/null; } || m="$m coreutils"
  command -v cmp >/dev/null || m="$m cmp"
  have_libpcap || m="$m libpcap"
  # polkit only on a fresh install: an upgrade keeps the service user it has
  if [ "$AS_ROOT" != 1 ] && ! polkit_js && [ ! -f "$UNIT_DIR/paqet-panel.service" ] && [ ! -f "$UNIT_DIR/paqet-node.service" ]; then
    m="$m polkit"
  fi
  printf '%s' "${m# }"
}
detect_pkg_mgr() {
  local c
  for c in apt-get dnf yum zypper pacman apk; do
    command -v "$c" >/dev/null 2>&1 && { echo "$c"; return 0; }
  done
  return 1
}
apt_has() { # (no grep -q: under pipefail an early exit would fail the pipe)
  [ -n "$(apt-cache show "$1" 2>/dev/null | sed -n 's/^Package: //p')" ]
}
# prereq_pkgs MGR TOOLS: package names for this package manager
# shellcheck disable=SC2086,SC2048 # package lists are split on purpose
prereq_pkgs() {
  local mgr=$1 t out=""
  shift
  for t in $*; do
    case $mgr:$t in
      *:curl) out="$out curl" ;;
      *:certs) out="$out ca-certificates" ;;
      *:tar) out="$out tar" ;;
      apt-get:xz) out="$out xz-utils" ;;
      *:xz) out="$out xz" ;;
      *:coreutils) out="$out coreutils" ;;
      *:cmp) out="$out diffutils" ;;
      apt-get:libpcap)
        if apt_has libpcap0.8t64; then out="$out libpcap0.8t64"; else out="$out libpcap0.8"; fi ;;
      zypper:libpcap) out="$out libpcap1" ;;
      *:libpcap) out="$out libpcap" ;;
      apt-get:polkit) ! apt_has polkitd || out="$out polkitd" ;;
      apk:polkit) ;;
      *:polkit) out="$out polkit" ;;
    esac
  done
  printf '%s' "${out# }"
}
pkg_install_cmd() { # pkg_install_cmd MGR PKGS...: the command as text
  local mgr=$1
  shift
  case $mgr in
    apt-get) printf 'apt-get install -y --no-install-recommends %s' "$*" ;;
    dnf | yum) printf '%s install -y %s' "$mgr" "$*" ;;
    zypper) printf 'zypper --non-interactive install %s' "$*" ;;
    pacman) printf 'pacman -S --needed --noconfirm %s' "$*" ;;
    apk) printf 'apk add %s' "$*" ;;
  esac
}
# check_prereqs: fills PREREQ_MISSING / PKG_MGR / PREREQ_PKGS (no change)
# shellcheck disable=SC2086,SC2048 # package lists are split on purpose
check_prereqs() {
  PREREQ_MISSING=""
  PREREQ_PKGS=""
  # under PAQET_INSTALL_ROOT (tests) only when PAQET_TEST_PREREQS=1
  [ -z "$R" ] || [ "${PAQET_TEST_PREREQS:-0}" = 1 ] || return 0
  PREREQ_MISSING=$(missing_prereqs)
  PREREQ_PKGS=""
  [ -n "$PREREQ_MISSING" ] || return 0
  PKG_MGR=$(detect_pkg_mgr) || PKG_MGR=""
  if [ "$PKG_MGR" = apt-get ] && [ -z "$R" ] && [ "$DRY_RUN" != 1 ] &&
    { ! apt_has xz-utils || ! apt_has libpcap0.8 && ! apt_has libpcap0.8t64; }; then
    # empty package lists (fresh cloud/container image): refresh them first
    DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
  fi
  [ -z "$PKG_MGR" ] || PREREQ_PKGS=$(prereq_pkgs "$PKG_MGR" $PREREQ_MISSING)
}
# install_prereqs: install PREREQ_PKGS (after the operator said yes)
# shellcheck disable=SC2086,SC2048 # package lists are split on purpose
install_prereqs() {
  [ -n "$PREREQ_PKGS" ] || return 0
  say "installing prerequisites: $(pkg_install_cmd "$PKG_MGR" $PREREQ_PKGS)"
  if [ -n "$R" ] || [ "$DRY_RUN" = 1 ]; then
    say "(skipped: test root or --dry-run)"
    return 0
  fi
  local rc=0
  case $PKG_MGR in
    apt-get) DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $PREREQ_PKGS >>"${LOG_FILE:-/dev/null}" 2>&1 || rc=$? ;;
    dnf | yum) "$PKG_MGR" install -y $PREREQ_PKGS >>"${LOG_FILE:-/dev/null}" 2>&1 || rc=$? ;;
    zypper) zypper --non-interactive install $PREREQ_PKGS >>"${LOG_FILE:-/dev/null}" 2>&1 || rc=$? ;;
    pacman) pacman -S --needed --noconfirm $PREREQ_PKGS >>"${LOG_FILE:-/dev/null}" 2>&1 || rc=$? ;;
    apk) apk add $PREREQ_PKGS >>"${LOG_FILE:-/dev/null}" 2>&1 || rc=$? ;;
  esac
  case " $PREREQ_PKGS " in
    *" polkitd "* | *" polkit "*)
      # dbus read its config before the polkitd user existed ("Unknown
      # username polkitd"), so polkitd cannot own its bus name until dbus
      # reloads it; then start polkit once.
      systemctl reload dbus.service >/dev/null 2>&1 || systemctl reload dbus-broker.service >/dev/null 2>&1 || true
      systemctl restart polkit.service >/dev/null 2>&1 || true
      ;;
  esac
  [ "$rc" = 0 ] || die "installing prerequisites failed ($PKG_MGR exit $rc; see the log). Install them yourself and re-run: $(pkg_install_cmd "$PKG_MGR" $PREREQ_PKGS)"
  hash -r
}
# ensure_prereqs: called from preflight; asks (default yes) unless the
# wizard already asked, installs, then fails clearly on what is still missing.
# shellcheck disable=SC2086,SC2048,SC2046 # package lists are split on purpose
ensure_prereqs() {
  [ "$DRY_RUN" != 1 ] || return 0
  check_prereqs
  [ -n "$PREREQ_MISSING" ] || return 0
  local need=${PREREQ_MISSING/polkit/}
  need=$(printf '%s' "$need" | xargs)
  if [ -n "$PREREQ_PKGS" ]; then
    if [ -z "$PREREQ_OK" ]; then
      say "missing on this server: $PREREQ_MISSING"
      if confirm "Install the missing packages ($PREREQ_PKGS) with $PKG_MGR now?" y; then PREREQ_OK=y; else PREREQ_OK=n; fi
    fi
    [ "$PREREQ_OK" != y ] || install_prereqs
  fi
  [ -n "$R" ] && return 0
  local still
  still=$(missing_prereqs)
  still=${still/polkit/}
  still=$(printf '%s' "$still" | xargs)
  if [ -n "$still" ]; then
    if [ -n "$PKG_MGR" ]; then
      die "missing prerequisites: $still. Install them and re-run: $(pkg_install_cmd "$PKG_MGR" $(prereq_pkgs "$PKG_MGR" $still)) (or re-run with --yes to install them automatically)"
    fi
    die "missing prerequisites: $still (no supported package manager found: apt-get, dnf, yum, zypper, pacman, apk). Install them and re-run."
  fi
}

# polkit_up: on a fresh install, polkit.service runs (or starts). An
# upgrade keeps the service user it has, so it is not checked then.
polkit_up() {
  [ -z "$R" ] && [ "$DRY_RUN" != 1 ] || return 0
  [ ! -f "$UNIT_DIR/paqet-panel.service" ] && [ ! -f "$UNIT_DIR/paqet-node.service" ] || return 0
  systemctl is-active --quiet polkit.service 2>/dev/null && return 0
  systemctl start polkit.service >/dev/null 2>&1 || true
  sleep 1
  systemctl is-active --quiet polkit.service 2>/dev/null
}

polkit_js() {
  [ -d "$POLKIT_DIR" ] || [ -d /usr/share/polkit-1/rules.d ] || return 1
  command -v pkaction >/dev/null || return 1
  local v
  v=$(pkaction --version 2>/dev/null | awk '{print $NF}')
  # 0.105 (old Debian/Ubuntu) only knows .pkla files; >= 0.106 has JS rules.
  case $v in
    0.10[0-5]* | 0.[0-9][0-9]) return 1 ;;
  esac
  return 0
}

TMP=""
cleanup() {
  # On failure, put back anything we stopped to free a port. On success
  # INSTALL_OK=1 and the holders stay stopped so the new service can bind;
  # report_stopped_holders prints how to start them again.
  if [ "${INSTALL_OK:-0}" != 1 ]; then
    if declare -F restore_holders >/dev/null 2>&1; then
      restore_holders
    fi
  fi
  [ -z "$TMP" ] || rm -rf -- "$TMP"
  [ -z "${WIZ_EOF_FILE:-}" ] || rm -f -- "$WIZ_EOF_FILE"
}

# unpack_archive_into FILE DIR: extract .tar.xz/.tar.gz/.tgz/.zip into DIR
# and promote the inner directory containing release binaries to DIR.
unpack_archive_into() {
  local file=$1 dir=$2 tmpd inner
  tmpd="$dir/unpack.$$"
  mkdir -p "$tmpd"
  case $file in
    *.tar.xz | *.txz)
      command -v tar >/dev/null || die "tar is required to unpack $(basename "$file")"
      tar -xJf "$file" -C "$tmpd" || die "cannot extract $(basename "$file")"
      ;;
    *.tar.gz | *.tgz)
      command -v tar >/dev/null || die "tar is required to unpack $(basename "$file")"
      tar -xzf "$file" -C "$tmpd" || die "cannot extract $(basename "$file")"
      ;;
    *.zip)
      command -v unzip >/dev/null || die "unzip is required to unpack $(basename "$file")"
      unzip -q -o "$file" -d "$tmpd" || die "cannot extract $(basename "$file")"
      ;;
    *)
      rm -rf "$tmpd"
      return 1
      ;;
  esac
  inner=$(find "$tmpd" -type f \( -name "paqet-panel-linux-$ARCH" -o -name "paqet-node-linux-$ARCH" -o -name "SHA256SUMS" \) | head -n 1)
  if [ -n "$inner" ]; then
    inner=$(dirname "$inner")
    [ ! -f "$dir/SHA256SUMS" ] || cp -a "$dir/SHA256SUMS" "$dir/SHA256SUMS.release"
    cp -a "$inner"/. "$dir/"
  else
    cp -a "$tmpd"/. "$dir/"
  fi
  rm -rf "$tmpd"
  return 0
}

# verify_file_sha256 DIR NAME [EXPECTED_HEX]: verify DIR/NAME against DIR/SHA256SUMS
# or EXPECTED_HEX (prompts when interactive if neither is present; refuses if empty).
verify_file_sha256() {
  local dir=$1 name=$2 expect=${3:-} line=""
  if [ -f "$dir/SHA256SUMS" ]; then
    line=$(awk -v n="$name" '$1 ~ /^[0-9a-fA-F]{64}$/ && ($2 == n || $2 == "*" n) { print $1 "  " n; exit }' "$dir/SHA256SUMS")
  fi
  if [ -n "$expect" ]; then
    [[ $expect =~ ^[0-9a-fA-F]{64}$ ]] || die "invalid SHA256 digest"
    local expect_lc
    expect_lc=$(printf '%s' "$expect" | tr '[:upper:]' '[:lower:]')
    (cd "$dir" && printf '%s  %s\n' "$expect_lc" "$name" | sha256sum -c --status -) ||
      die "checksum mismatch for $name"
    if [ -n "$line" ]; then
      (cd "$dir" && printf '%s\n' "$line" | sha256sum -c --status -) ||
        die "checksum mismatch for $name"
    elif [ ! -f "$dir/SHA256SUMS" ]; then
      printf '%s  %s\n' "$expect_lc" "$name" >"$dir/SHA256SUMS"
    fi
    say "verified $name"
    return 0
  fi
  if [ -n "$line" ]; then
    (cd "$dir" && printf '%s\n' "$line" | sha256sum -c --status -) ||
      die "checksum mismatch for $name"
    say "verified $name"
    return 0
  fi
  if [ -z "$expect" ] && has_tty && [ "$YES" = 0 ]; then
    if [ "$MENU_MODE" = 1 ]; then
      warn "$(tf msg_no_sha256 "$name")"
      expect=$(wiz_ask "$(tf prompt_sha256 "$name")" "")
    else
      warn "no SHA256SUMS entry found for $name"
      expect=$(wiz_ask "Enter expected SHA256 for $name (leave empty to abort)" "")
    fi
  fi
  [ -n "$expect" ] || die "cannot verify $name without SHA256SUMS or a user-supplied SHA256"
  [[ $expect =~ ^[0-9a-fA-F]{64}$ ]] || die "invalid SHA256 digest"
  printf '%s  %s\n' "$(printf '%s' "$expect" | tr '[:upper:]' '[:lower:]')" "$name" >"$dir/SHA256SUMS"
  (cd "$dir" && sha256sum -c --status SHA256SUMS) || die "checksum mismatch for $name"
  say "verified $name"
}

# fetch_release REPO: download (or copy from --from / --url) the release's
# SHA256SUMS (+ signature) into $TMP/<repo-dir> and echo that dir.
fetch_release() {
  local repo=$1 dir url tag base sums_url
  dir="$TMP/$(printf '%s' "$repo" | tr '/' '_')"
  mkdir -p "$dir"
  if [ -n "$URL_SRC" ]; then
    base=$(basename "${URL_SRC%%\?*}")
    [ -n "$base" ] || die "invalid --url: $URL_SRC"
    curl -fsSL --proto '=https,http' -o "$dir/$base" "$URL_SRC" || die "download failed: $URL_SRC"
    sums_url="${URL_SRC%/*}/SHA256SUMS"
    curl -fsSL --proto '=https,http' -o "$dir/SHA256SUMS" "$sums_url" 2>/dev/null || rm -f "$dir/SHA256SUMS"
    if [ -f "$dir/SHA256SUMS" ]; then
      curl -fsSL --proto '=https,http' -o "$dir/SHA256SUMS.sig" "${URL_SRC%/*}/SHA256SUMS.sig" 2>/dev/null || rm -f "$dir/SHA256SUMS.sig"
      verify_signature "$dir"
    fi
    verify_file_sha256 "$dir" "$base" "$URL_SHA256"
    unpack_archive_into "$dir/$base" "$dir" || true
  elif [ -n "$FROM_DIR" ] && [ -f "$FROM_DIR" ]; then
    base=$(basename "$FROM_DIR")
    cp -- "$FROM_DIR" "$dir/$base"
    if [ -f "$(dirname "$FROM_DIR")/SHA256SUMS" ]; then
      cp -- "$(dirname "$FROM_DIR")/SHA256SUMS" "$dir/SHA256SUMS"
      [ ! -f "$(dirname "$FROM_DIR")/SHA256SUMS.sig" ] || cp -- "$(dirname "$FROM_DIR")/SHA256SUMS.sig" "$dir/"
      verify_signature "$dir"
    fi
    verify_file_sha256 "$dir" "$base" "$URL_SHA256"
    unpack_archive_into "$dir/$base" "$dir" || true
  elif [ -n "$FROM_DIR" ]; then
    if [ -f "$FROM_DIR/SHA256SUMS" ]; then
      cp -- "$FROM_DIR/SHA256SUMS" "$dir/"
      [ ! -f "$FROM_DIR/SHA256SUMS.sig" ] || cp -- "$FROM_DIR/SHA256SUMS.sig" "$dir/"
      verify_signature "$dir"
    fi
    if [ ! -f "$FROM_DIR/paqet-panel-linux-$ARCH" ] && [ ! -f "$FROM_DIR/paqet-node-linux-$ARCH" ]; then
      local arch_tar=""
      if [ -f "$dir/SHA256SUMS" ]; then
        arch_tar=$(awk -v a="$ARCH" '{
          n = $2; sub(/^\*/, "", n)
          if (n ~ ("^paqet-release-.*-linux-" a "\\.tar\\.xz$")) { print n; exit }
        }' "$dir/SHA256SUMS")
      fi
      if [ -z "$arch_tar" ]; then
        local f
        for f in "$FROM_DIR"/paqet-release-*-linux-"$ARCH".tar.xz; do
          [ -f "$f" ] || continue
          arch_tar=$(basename "$f")
          break
        done
      fi
      if [ -n "$arch_tar" ] && [ -f "$FROM_DIR/$arch_tar" ]; then
        cp -- "$FROM_DIR/$arch_tar" "$dir/$arch_tar"
        verify_file_sha256 "$dir" "$arch_tar" "$URL_SHA256"
        unpack_archive_into "$dir/$arch_tar" "$dir" || true
      elif [ ! -f "$dir/SHA256SUMS" ]; then
        die "$FROM_DIR/SHA256SUMS not found"
      fi
    elif [ ! -f "$dir/SHA256SUMS" ]; then
      die "$FROM_DIR/SHA256SUMS not found"
    fi
  else
    if [ -n "$TAG" ]; then
      url="$API/repos/$repo/releases/tags/$TAG"
    else
      url="$API/repos/$repo/releases/latest"
    fi
    curl -fsSL --proto '=https,http' -H 'Accept: application/json' -o "$dir/release.json" "$url" ||
      die "cannot read release info from $url"
    tag=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$dir/release.json" | head -n 1)
    [ -n "$tag" ] || die "no release found in $repo"
    printf '%s\n' "$tag" >"$dir/TAG"
    download_asset "$dir" SHA256SUMS
    download_asset "$dir" SHA256SUMS.sig optional
    verify_signature "$dir"
    maybe_unpack_arch_tarball "$dir"
  fi
  printf '%s\n' "$dir"
}

# maybe_unpack_arch_tarball DIR: GitHub releases since v0.7.34 ship one
# paqet-release-TAG-linux-ARCH.tar.xz per architecture (plus SHA256SUMS),
# not the loose paqet-panel-linux-ARCH files get_binary expects. Download
# that tarball, check it against SHA256SUMS, and extract it into DIR so
# the inner SHA256SUMS and binaries are ready. No-op for --from or when
# the loose binaries are already present (older release layout).
maybe_unpack_arch_tarball() {
  local dir=$1 name inner tmpd
  [ -z "$FROM_DIR" ] || return 0
  [ -f "$dir/SHA256SUMS" ] || return 0
  if [ -f "$dir/paqet-panel-linux-$ARCH" ] || [ -f "$dir/paqet-node-linux-$ARCH" ]; then
    return 0
  fi
  name=$(awk -v a="$ARCH" '{
    n = $2; sub(/^\*/, "", n)
    if (n ~ ("^paqet-release-.*-linux-" a "\\.tar\\.xz$")) { print n; exit }
  }' "$dir/SHA256SUMS")
  [ -n "$name" ] || return 0
  command -v tar >/dev/null || die "tar is required to unpack $name"
  download_asset "$dir" "$name"
  (cd "$dir" && grep -E "^[0-9a-f]{64}[[:space:]]+\*?$name\$" SHA256SUMS | sha256sum -c --status -) ||
    die "checksum mismatch (or no SHA256SUMS entry) for $name"
  say "verified $name"
  tmpd="$dir/unpack.$$"
  mkdir -p "$tmpd"
  tar -xJf "$dir/$name" -C "$tmpd" || die "cannot extract $name"
  inner=$(dirname "$(find "$tmpd" -type f \( -name "paqet-panel-linux-$ARCH" -o -name "paqet-node-linux-$ARCH" \) | head -n 1)")
  # shellcheck disable=SC2015 # intended: die/warn unless both hold
  [ -n "$inner" ] && [ "$inner" != "." ] || die "$name does not contain paqet-panel-linux-$ARCH or paqet-node-linux-$ARCH"
  cp -a "$dir/SHA256SUMS" "$dir/SHA256SUMS.release"
  cp -a "$inner"/. "$dir/"
  rm -rf "$tmpd"
}

download_asset() {
  local dir=$1 name=$2 optional=${3:-} url
  url=$(grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*"' "$dir/release.json" |
    sed 's/.*"\(http[^"]*\)"$/\1/' |
    awk -v n="$name" '{ p = "/" n; if (length($0) >= length(p) && substr($0, length($0) - length(p) + 1) == p) { print; exit } }' || true)
  if [ -z "$url" ]; then
    [ -n "$optional" ] && return 0
    die "release has no asset $name"
  fi
  curl -fsSL --proto '=https,http' -o "$dir/$name" "$url" || die "download failed: $url"
}

verify_signature() {
  local dir=$1
  [ -n "$PUBKEY" ] || return 0
  [ -f "$dir/SHA256SUMS.sig" ] || die "--pubkey was given but this release is not signed (no SHA256SUMS.sig). The published releases are not signed: run again without --pubkey (SHA256SUMS is still checked), or use it only with releases you sign yourself"
  # Wrap the raw ed25519 key in SubjectPublicKeyInfo DER for openssl.
  {
    printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'
    printf '%s' "$PUBKEY" | base64 -d
  } >"$dir/pub.der"
  base64 -d "$dir/SHA256SUMS.sig" >"$dir/sig.bin" 2>/dev/null || cp "$dir/SHA256SUMS.sig" "$dir/sig.bin"
  openssl pkeyutl -verify -pubin -keyform DER -inkey "$dir/pub.der" -rawin \
    -in "$dir/SHA256SUMS" -sigfile "$dir/sig.bin" >/dev/null 2>&1 ||
    die "SHA256SUMS signature verification FAILED"
  say "SHA256SUMS signature OK"
}

# get_binary DIR NAME: download/copy NAME next to SHA256SUMS and verify it.
get_binary() {
  local dir=$1 name=$2
  if [ ! -f "$dir/$name" ]; then
    if [ -n "$FROM_DIR" ] && [ -d "$FROM_DIR" ]; then
      cp -- "$FROM_DIR/$name" "$dir/$name" || die "$FROM_DIR/$name not found"
    else
      # Already extracted from paqet-release-*-linux-$ARCH.tar.xz when the
      # GitHub release ships archives instead of loose binaries.
      download_asset "$dir" "$name"
    fi
  fi
  (cd "$dir" && grep -E "^[0-9a-f]{64}[[:space:]]+\*?$name\$" SHA256SUMS | sha256sum -c --status -) ||
    die "checksum mismatch (or no SHA256SUMS entry) for $name"
  say "verified $name"
}

ensure_user() {
  local user=$1 group=${2:-}
  if ! getent group "${group:-$user}" >/dev/null; then
    run groupadd --system "${group:-$user}"
  fi
  if ! id -u "$user" >/dev/null 2>&1; then
    run useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin -g "${group:-$user}" "$user"
  fi
}

# install_bin SRC DEST OWNER [DIROWNER]: atomic replace, keeping DEST.prev.
# DIROWNER (default OWNER) owns the directory; self-updating services need
# to own their bin dir to swap the binary in.
install_bin() {
  local src=$1 dest=$2 owner=$3 dirowner=${4:-$3}
  ensure_dir 0755 "$dirowner" "$(dirname "$dest")"
  if [ -e "$dest" ] && cmp -s "$src" "$dest"; then
    say "$dest is already this version"
    return 0
  fi
  run install -m 0755 -o "${owner%%:*}" -g "${owner##*:}" "$src" "$dest.new"
  if [ -e "$dest" ]; then
    run ln -f "$dest" "$dest.prev"
  fi
  run mv -f "$dest.new" "$dest"
}

service_exists() { [ -f "$UNIT_DIR/$1.service" ]; }

# port_owner ADDR: prints the process listening on ADDR's port (empty = free).
port_owner() {
  local port=${1##*:}
  command -v ss >/dev/null || return 0
  ss -Hltnp "sport = :$port" 2>/dev/null | grep -o 'users:(([^)]*' | head -n 1 | sed 's/users:((//' || true
}

free_port() {
  local p
  for p in 8443 8880 2053 2083 2087 2096 9080 18480; do
    [ -n "$(ss -Hltn "sport = :$p" 2>/dev/null)" ] || { echo "$p"; return; }
  done
}

# low_port ADDR: true when ADDR's port is below 1024 (needs CAP_NET_BIND_SERVICE).
low_port() {
  local p=${1##*:}
  [[ $p =~ ^[0-9]{1,5}$ ]] && [ "$((10#$p))" -lt 1024 ]
}

# port_busy_msg SVC ADDR: prints who owns ADDR's port when it is not SVC
# itself (empty = free or ours).
port_busy_msg() {
  local svc=$1 addr=$2 own
  own=$(port_owner "$addr")
  [ -n "$own" ] || return 0
  case $own in *"\"$svc\""* | *"\"paqet-panel\""*) return 0 ;; esac
  describe_from_own "$own"
}

# rerun_cmd [-s]: how the user started this installer, for "re-run with"
# hints (PAQET_BOOTSTRAP_CMD overrides it). A script piped from curl has no
# file to re-run, so the hint is the same curl one-liner; -s adds the
# "bash -s --" that options need after a pipe.
rerun_cmd() {
  local c=${PAQET_BOOTSTRAP_CMD:-} src=${BASH_SOURCE[0]:-} url
  [[ $c =~ ^[A-Za-z0-9\ ./:|_-]+$ ]] || c=""
  if [ -n "$c" ]; then
    printf '%s' "$c"
  elif [ -n "$src" ] && [ -f "$src" ]; then
    [[ $src =~ ^[A-Za-z0-9./_-]+$ ]] || src=install.sh
    printf 'sudo bash %s' "$src"
  else
    url="https://github.com/${REPO:-$DEFAULT_REPO}/releases/latest/download/install.sh"
    [ -z "$TAG" ] || url="https://github.com/${REPO:-$DEFAULT_REPO}/releases/download/$TAG/install.sh"
    if [ "${1:-}" = -s ]; then
      printf 'curl -fsSL %s | sudo bash -s --' "$url"
    else
      printf 'curl -fsSL %s | sudo bash' "$url"
    fi
  fi
}

# precheck_port SVC ADDR HINT: before anything is changed, refuse when another
# program owns the port the service is going to listen on (a running
# service, its unit and its config stay exactly as they are).
precheck_port() {
  handle_port_conflict "$1" "$2" "$3" listen
}

# check_port SVC ADDR: last check right before (re)starting SVC. A fresh,
# not yet running service is disabled so it cannot crash-loop; a running
# one is never stopped here.
check_port() {
  local svc=$1 addr=$2 own
  own=$(port_busy_msg "$svc" "$addr")
  [ -n "$own" ] || return 0
  if systemctl is-active --quiet "$svc" 2>/dev/null; then
    die "port ${addr##*:} is already used by: $own
  $svc was left running as it is."
  fi
  run systemctl disable "$svc" >/dev/null 2>&1 || true
  die "port ${addr##*:} is already used by: $own
  $svc was not started (it would crash-loop). Re-run with a free port, e.g.:
    $(rerun_cmd -s) panel --port $(free_port)${DOMAIN:+ --domain $DOMAIN}${EMAIL:+ --email $EMAIL}"
}

start_or_restart() {
  local svc=$1
  run systemctl daemon-reload
  if [ "$NO_START" = 1 ]; then
    say "not starting $svc (--no-start)"
    if [ "$DRY_RUN" != 1 ] && systemctl is-active --quiet "$svc"; then
      warn "$svc is still running with the old version and settings until you restart it: systemctl restart $svc"
    fi
    return 0
  fi
  if systemctl is-active --quiet "$svc"; then
    if confirm "Restart the running $svc now to use the new version?" y; then
      run systemctl restart "$svc"
    else
      warn "$svc keeps running the old version until you restart it"
    fi
  else
    run systemctl enable --now "$svc"
  fi
}

# stash_node_dist DIR DEST (v0.10.15): keep the node files of this release
# (paqet-node for every architecture present, install.sh, update-guard.sh,
# SHA256SUMS[.sig]) in DEST for the panel's automatic add, which copies
# them to a new server over SSH. Only files that match SHA256SUMS are kept;
# without them the automatic add says so and the manual way still works.
stash_node_dist() {
  local dir=$1 dest=$2 src tmpd f a n=0
  [ "$DRY_RUN" = 1 ] && return 0
  src=${FROM_DIR:-$dir}
  # --from may name the release archive itself; the unpacked files are in $dir.
  [ -d "$src" ] || src=$dir
  [ -f "$src/SHA256SUMS" ] || return 0
  tmpd="$TMP/node-dist"
  rm -rf -- "$tmpd"
  mkdir -p -- "$tmpd"
  cp -- "$src/SHA256SUMS" "$tmpd/"
  [ ! -f "$src/SHA256SUMS.sig" ] || cp -- "$src/SHA256SUMS.sig" "$tmpd/"
  for f in install.sh uninstall.sh update-guard.sh paqet-node-linux-amd64 paqet-node-linux-arm64 paqet-node-linux-armv7 paqet-node-linux-386 paqet-node-linux-riscv64; do
    [ -f "$src/$f" ] || continue
    if (cd "$src" && grep -E "^[0-9a-f]{64}[[:space:]]+\*?$f\$" SHA256SUMS | sha256sum -c --status -); then
      cp -- "$src/$f" "$tmpd/$f"
      case $f in paqet-node-*) n=$((n + 1)) ;; esac
    fi
  done
  if [ "$n" = 0 ] || [ ! -f "$tmpd/install.sh" ] || [ ! -f "$tmpd/update-guard.sh" ]; then
    warn "no node files in this release source: the automatic add of servers is unavailable (the manual way works)"
    rm -rf -- "$tmpd"
    return 0
  fi
  chmod 0644 "$tmpd"/*
  chmod 0755 "$tmpd"
  rm -rf -- "$dest.old"
  [ ! -d "$dest" ] || mv -- "$dest" "$dest.old"
  mv -- "$tmpd" "$dest"
  chown -R root:root "$dest" 2>/dev/null || true
  rm -rf -- "$dest.old"
  a=""
  for f in "$dest"/paqet-node-linux-*; do
    [ -f "$f" ] && a="$a${a:+,}${f##*/paqet-node-linux-}"
  done
  say "kept the node files for the automatic add in $dest ($a)"
}

install_core() {
  [ -n "$CORE_REPO" ] || [ -n "$FROM_DIR" ] || return 0
  local dir name=paqet-linux-$ARCH
  if [ -n "$FROM_DIR" ] && [ ! -f "$FROM_DIR/$name" ]; then
    return 0
  fi
  dir=$(TAG="" URL_SRC="" URL_SHA256="" fetch_release "${CORE_REPO:-local/core}")
  get_binary "$dir" "$name"
  if [ -e "$CORE_BIN" ] && ! cmp -s "$dir/$name" "$CORE_BIN"; then
    confirm "Replace the installed paqet core $CORE_BIN? (running tunnels keep the old one until restarted)" || return 0
  fi
  install_bin "$dir/$name" "$CORE_BIN" "$SVC_USER:$TUNNEL_USER"
}

# write_tunnel_units CMD...: the sandboxed <core>@.service template of every
# core (paqet, gost2, gost3), printed by the program itself (CMD -core <id>)
# so it matches what the panel/agent expects byte for byte. Each runs
# <versions_dir>/<core>/links/%i, the per-tunnel link to its selected version.
# kv_conf CORE: config dir of a v0.8.0 core.
kv_conf() {
  case $1 in
  backpack) echo "$BACKPACK_CONF" ;; rathole) echo "$RATHOLE_CONF" ;; wattun) echo "$WATTUN_CONF" ;;
  rakhsh) echo "$RAKHSH_CONF" ;; ctunnel) echo "$CTUNNEL_CONF" ;; waterwall) echo "$WATERWALL_CONF" ;;
  esac
}

write_tunnel_units() {
  local c u
  for c in $CORES; do
    u=$(unit_of "$c")
    if [ "$DRY_RUN" = 1 ]; then
      # v0.7.47: render with the new release binary and compare, so a dry
      # run only names units that would really change.
      if [ -n "${DRY_BIN:-}" ] && [ -x "$DRY_BIN" ] && "$DRY_BIN" "${@:2}" -core "$c" >"$TMP/$u@.service" 2>/dev/null &&
        [ -f "$UNIT_DIR/$u@.service" ] && cmp -s "$TMP/$u@.service" "$UNIT_DIR/$u@.service"; then
        continue
      fi
      say "would write $UNIT_DIR/$u@.service"
      continue
    fi
    # v0.8.0: never replace a unit of the same name that the panel did not
    # write (e.g. one from a core's own installer).
    case " $KV_CORES " in *" $c "*)
      if [ -f "$UNIT_DIR/$u@.service" ] && ! grep -q '^# Managed by paqet-panel' "$UNIT_DIR/$u@.service"; then
        warn "$UNIT_DIR/$u@.service was not written by paqet-panel; it is kept and $c tunnels cannot be managed until it is moved away"
        continue
      fi ;;
    esac
    "$@" -core "$c" >"$TMP/$u@.service"
    put_file "$UNIT_DIR/$u@.service" 0644 root:root "$TMP/$u@.service"
  done
}

# make_core_dirs: tunnel config dirs of every core and the versions dir.
make_core_dirs() {
  local d
  fix_prefix_dir
  # shellcheck disable=SC2086 # KV_CONFS: fixed paths without spaces
  for d in "$TUNNEL_CONF" "$GOST2_CONF" "$GOST3_CONF" $KV_CONFS; do
    ensure_dir 2750 "$SVC_USER:$TUNNEL_USER" "$d"
  done
  # mode and owner of these two are set by fix_core_perms
  [ -d "$CORE_DIR" ] || run install -d -m 0755 -o "$SVC_USER" -g "$TUNNEL_USER" "$CORE_DIR"
  [ -d "$VERSIONS_DIR" ] || run install -d -m 0755 -o "$SVC_USER" -g "$TUNNEL_USER" "$VERSIONS_DIR"
  fix_core_perms
}

# fix_prefix_dir (v0.7.46, BUGS-BACKLOG 3): /opt/paqet is root:root 0755.
# It was found world-writable (777) on a combined panel+node host; any
# local user could then replace the core dirs below it.
fix_prefix_dir() {
  local d=$PREFIX/paqet st
  if [ ! -d "$d" ]; then
    run install -d -m 0755 -o root -g root "$d"
    return 0
  fi
  st=$(stat -c '%U:%G %a' "$d" 2>/dev/null || true)
  case $st in
    "root:root 755") ;;
    *)
      say "$d: ${st:-unknown} -> root:root 755"
      run chown root:root "$d"
      run chmod 0755 "$d"
      ;;
  esac
}

# shared_host (v0.7.46, BUGS-BACKLOG 2): paqet-panel and paqet-node both
# run here (the other one is installed and enabled or running), so both
# services manage the same versions dir. A disabled leftover unit does not
# count.
CORE_GROUP=paqet-cores
shared_host() {
  local other=paqet-node
  [ "$PROGRAM" != node ] || other=paqet-panel
  id -u paqet-panel >/dev/null 2>&1 && id -u paqet-node >/dev/null 2>&1 && service_exists "$other" &&
    { systemctl is-enabled --quiet "$other" 2>/dev/null || systemctl is-active --quiet "$other" 2>/dev/null; }
}

# core_owner: the owner:group of the versions tree. On a shared host both
# service users are in the group paqet-cores (not the tunnel group: a
# tunnel process must not be able to add core binaries) and the dirs are
# group-writable and setgid, so "Install core" works whichever of the two
# was installed last.
core_owner() {
  if [ "$AS_ROOT" = 0 ] && shared_host; then
    printf '%s:%s' "$SVC_USER" "$CORE_GROUP"
  else
    printf '%s:%s' "$SVC_USER" "$TUNNEL_USER"
  fi
}

ensure_core_group() {
  [ "$AS_ROOT" = 0 ] && shared_host || return 0
  local u
  getent group "$CORE_GROUP" >/dev/null || run groupadd --system "$CORE_GROUP"
  for u in paqet-panel paqet-node; do
    if ! id -nG "$u" 2>/dev/null | tr ' ' '\n' | grep -qx "$CORE_GROUP"; then
      run usermod -aG "$CORE_GROUP" "$u"
      say "$u added to group $CORE_GROUP (shared panel+node host); restart the other paqet service once to pick it up"
    fi
  done
}

# fix_core_perms: an existing /opt/paqet tree may have been created 0700 by
# other scripts; the services must traverse it and own the versions state.
fix_core_perms() {
  local d f own dm=0755 fm=0644
  fix_prefix_dir
  ensure_core_group
  own=$(core_owner)
  if [ "${own##*:}" = "$CORE_GROUP" ]; then dm=2775 fm=0664; fi
  for d in "$VERSIONS_DIR" "$CORE_DIR"; do
    [ -d "$d" ] || continue
    set_owner "$own" "$d"
    set_mode "$dm" "$d"
  done
  if [ -d "$VERSIONS_DIR" ]; then
    for d in "$VERSIONS_DIR"/*/ "$VERSIONS_DIR"/*/*/ "$VERSIONS_DIR"/*/links/; do
      [ -d "$d" ] || continue
      set_owner "$own" "$d"
      set_mode "$dm" "$d"
    done
    for f in "$VERSIONS_DIR"/*/state.json; do
      [ -f "$f" ] || continue
      set_owner "$own" "$f"
      set_mode "$fm" "$f"
    done
    for f in "$VERSIONS_DIR"/*/*/paqet "$VERSIONS_DIR"/*/*/gost; do
      [ -f "$f" ] || continue
      [ $(($((8#$(stat -c %a -- "$f"))) & 8#555)) = $((8#555)) ] || run chmod a+rx "$f"
    done
  fi
  return 0
}

# write_tunnels_target: paqet-tunnels.target (wanted by multi-user.target)
# and its .wants dir, writable by the services through the paqet-units
# group. Tunnels are enabled by a symlink there, so the services need no
# polkit right to enable/disable arbitrary unit files. Enablements made
# by older versions (multi-user.target.wants) are moved over.
UNITS_GROUP=paqet-units
write_tunnels_target() {
  local wants=$UNIT_DIR/paqet-tunnels.target.wants l
  cat >"$TMP/paqet-tunnels.target" <<'TARGET'
# Installed by install.sh. Tunnel instances are enabled by symlinks in
# paqet-tunnels.target.wants/, managed by paqet-panel / paqet-node.
[Unit]
Description=paqet tunnels

[Install]
WantedBy=multi-user.target
TARGET
  put_file "$UNIT_DIR/paqet-tunnels.target" 0644 root:root "$TMP/paqet-tunnels.target"
  if [ "$AS_ROOT" = 0 ]; then
    getent group "$UNITS_GROUP" >/dev/null || run groupadd --system "$UNITS_GROUP"
    run install -d -m 0775 -o root -g "$UNITS_GROUP" "$wants"
  else
    run install -d -m 0755 -o root -g root "$wants"
  fi
  for l in "$UNIT_DIR"/multi-user.target.wants/paqet@*.service "$UNIT_DIR"/multi-user.target.wants/gost2@*.service "$UNIT_DIR"/multi-user.target.wants/gost3@*.service; do
    # (v0.8.0 cores start in paqet-tunnels.target.wants only)
    [ -L "$l" ] || continue
    run ln -sfn "$(readlink "$l")" "$wants/$(basename "$l")"
    run rm -f -- "$l"
  done
  run systemctl daemon-reload
  run systemctl enable paqet-tunnels.target
}

write_polkit() {
  [ "$AS_ROOT" = 0 ] || return 0
  cat >"$TMP/polkit.rules" <<RULES
// Installed by paqet $PROGRAM install.sh. Lets the $SVC_USER service start,
// stop and restart paqet tunnel units, and only those (plus stop and
// reset-failed of the tester's temporary pqtest-* units). Enabling at boot is
// a symlink in paqet-tunnels.target.wants/ (group $UNITS_GROUP), so no
// unit-file or daemon-reload rights are granted.
polkit.addRule(function (action, subject) {
  if (subject.user !== "$SVC_USER") {
    return polkit.Result.NOT_HANDLED;
  }
  if (action.id === "org.freedesktop.systemd1.manage-units") {
    var unit = action.lookup("unit") || "";
    var verb = action.lookup("verb") || "";
    // paqet-<name>.service: tunnels made by paqet-manager, managed like
    // the panel's own (never the panel/node services themselves).
    // backpack-<name>, rakhsh-<name> (v0.8.0): the projects' own per-tunnel
    // naming, never their own panel/agent services.
    var tunnel = /^(paqet|gost2|gost3|backpack|rathole|wattun|rakhsh|ctunnel-engine|waterwall)@[A-Za-z0-9][A-Za-z0-9_-]{0,31}\.service\$/.test(unit) ||
      (/^(backpack|rakhsh)-[a-z0-9][a-z0-9_-]{0,31}\.service\$/.test(unit) &&
       !/^(backpack-(webui|monitor|proxy)|rakhsh-(control|node))\.service\$/.test(unit)) ||
      (/^paqet-[A-Za-z0-9_][A-Za-z0-9_.-]{0,80}\.service\$/.test(unit) &&
       !/^paqet-(panel|node|tunnels)([-.]|\.service\$)/.test(unit));
    if (tunnel && ["start", "stop", "restart"].indexOf(verb) >= 0) {
      return polkit.Result.YES;
    }
    // v0.10.0 tester: temporary pqtest-<run>-<n> units may be stopped
    // and their failed state cleared. They are started only by the root
    // helper (fixed command line, tunnel user), never through this rule.
    // v0.10.12: only the tester's own name shape (pqtest-<run>-<seq>-s|c).
    if (/^pqtest-[0-9]{1,10}-[0-9]{1,6}-[sc]\.service\$/.test(unit) &&
        ["stop", "reset-failed"].indexOf(verb) >= 0) {
      return polkit.Result.YES;
    }
  }
  return polkit.Result.NOT_HANDLED;
});
RULES
  run install -d -m 0755 "$POLKIT_DIR"
  put_file "$POLKIT_DIR/50-paqet-$PROGRAM.rules" 0644 root:root "$TMP/polkit.rules"
}

# unit_sandbox: hardening shared by the panel and node services.
unit_sandbox() {
  cat <<SANDBOX
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX AF_NETLINK
UMask=0077
SANDBOX
}

user_lines() {
  if [ "$AS_ROOT" = 1 ]; then
    printf '# Runs as root (--root): no polkit available.\n'
    printf 'ReadWritePaths=%s\n' "$UNIT_DIR"
    printf 'CapabilityBoundingSet=CAP_CHOWN CAP_FOWNER CAP_DAC_OVERRIDE CAP_KILL CAP_NET_BIND_SERVICE\n'
  else
    printf 'User=%s\nGroup=%s\nSupplementaryGroups=systemd-journal %s %s%s\n' "$SVC_USER" "$SVC_USER" "$TUNNEL_USER" "$UNITS_GROUP" "$(getent group paqet-proxy >/dev/null && echo ' paqet-proxy')"
    if [ "${NEED_BIND:-0}" = 1 ]; then
      printf 'AmbientCapabilities=CAP_NET_BIND_SERVICE\nCapabilityBoundingSet=CAP_NET_BIND_SERVICE\n'
    else
      printf 'CapabilityBoundingSet=\n'
    fi
  fi
}

# rw_paths DATA BINDIR: ReadWritePaths of the service. Every dir is created
# first, and the optional ones carry "-" so a missing dir can never fail
# the service with 226/NAMESPACE.
rw_paths() {
  local d
  # shellcheck disable=SC2086 # KV_CONFS: fixed paths without spaces
  for d in "$TUNNEL_CONF" "$GOST2_CONF" "$GOST3_CONF" $KV_CONFS "$CORE_DIR" "$VERSIONS_DIR"; do
    [ -d "$d" ] || run install -d -m 0755 -o "$SVC_USER" -g "$TUNNEL_USER" "$d" >&2
  done
  # Root-owned and sticky (3770): the panel adds and removes its own request
  # files; the root helper's results cannot be replaced by it (audit F1).
  if [ -d "$R/var/lib/paqet-spool" ] && [ ! -L "$R/var/lib/paqet-spool" ]; then
    set_mode 3770 "$R/var/lib/paqet-spool" >&2
  else
    run install -d -m 3770 -o root -g "$SVC_USER" "$R/var/lib/paqet-spool" >&2
  fi
  printf 'ReadWritePaths=%s %s -%s -%s -%s -%s -%s -%s -%s -%s -%s -%s -%s -%s -%s\n' "$1" "$2" "$TUNNEL_CONF" "$GOST2_CONF" "$GOST3_CONF" \
    "$BACKPACK_CONF" "$RATHOLE_CONF" "$WATTUN_CONF" "$RAKHSH_CONF" "$CTUNNEL_CONF" "$WATERWALL_CONF" \
    "$CORE_DIR" "$VERSIONS_DIR" "$UNIT_DIR/paqet-tunnels.target.wants" "$R/var/lib/paqet-spool"
}

# detect_core [PANEL_YAML]: the paqet core the tunnels use. An existing
# panel.yaml value is kept while it exists; otherwise the panel's own core
# (/opt/paqet/bin/paqet), otherwise the one on PATH (e.g. /usr/local/bin/paqet
# installed by paqet-manager).
detect_core() {
  local cfg=${1:-} cur=""
  if [ -n "$cfg" ] && [ -f "$cfg" ]; then
    cur=$(awk '/^  paqet:/{p=1;next} /^  [a-z0-9]+:/{p=0} p && /^    binary:/{sub(/^    binary: */,""); gsub(/"/,""); print; exit}' "$cfg")
  fi
  if [ -n "$cur" ] && [ -x "$cur" ]; then
    CORE_BIN=$cur
  elif [ -n "$cur" ] && [ -z "$CORE_BIN_ARG" ] && [ -z "$CORE_REPO" ]; then
    # v0.7.46: a configured core that is gone is kept (no silent switch to
    # another binary); the operator picks the new default explicitly.
    CORE_BIN=$cur
    warn "the configured paqet core $cur does not exist; it is kept. Choose the default core with --paqet-binary /usr/local/bin/paqet-X.Y.Z (running tunnels are not touched)"
  elif [ -x "$CORE_BIN" ]; then
    :
  elif [ -z "$CORE_REPO" ] && [ -z "$CORE_BIN_ARG" ] && command -v paqet >/dev/null; then
    # v0.7.47: not with --paqet-binary (it wins; the message misled)
    CORE_BIN=$(command -v paqet)
    say "using the paqet core found on PATH: $CORE_BIN"
  fi
  CORE_CUR=$cur
  prefer_core
}

# ver_gt A B: version A (X.Y.Z) is newer than B.
ver_gt() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]
}

# prefer_core: --paqet-binary PATH (absolute, executable, not with
# --core-repo) sets the default core. v0.7.46: nothing else changes it; the
# v0.7.45 move to the newest paqet-X.Y.Z next to the configured core is
# gone (the default core is the one set in the panel). Running tunnels are
# not touched.
prefer_core() {
  if [ -n "$CORE_BIN_ARG" ]; then
    [ -z "$CORE_REPO" ] || die "--paqet-binary and --core-repo cannot be used together"
    case $CORE_BIN_ARG in /*) ;; *) die "--paqet-binary needs an absolute path" ;; esac
    if [ ! -f "$R$CORE_BIN_ARG" ] || [ ! -x "$R$CORE_BIN_ARG" ]; then
      die "--paqet-binary $CORE_BIN_ARG is not an executable file"
    fi
    CORE_BIN=$R$CORE_BIN_ARG
  fi
}

# reenroll_node DATA (v0.7.46, BUGS-BACKLOG 1): an enrolled agent ignores a
# new join token. --reenroll --token moves the old credentials aside (kept
# in DATA/reenroll-<time>/, mode 0700) so the agent enrolls with the token;
# without --reenroll a token for an enrolled node only gets a clear note.
reenroll_node() {
  local data=$1 f bk moved=0
  local creds=(ca.crt node.crt node.key tls.crt tls.key api_key.hash)
  if [ "$REENROLL" = 1 ]; then
    [ -n "$TOKEN" ] || die "--reenroll needs --token (a new join token from the panel)"
    bk=$data/reenroll-$(date +%Y%m%d-%H%M%S)
    for f in "${creds[@]}"; do
      [ -e "$data/$f" ] || continue
      [ "$moved" = 1 ] || run install -d -m 0700 -o "$SVC_USER" -g "$SVC_USER" "$bk"
      run mv -f "$data/$f" "$bk/$f"
      moved=1
    done
    if [ "$moved" = 1 ]; then
      say "old node credentials moved to $bk; the agent enrolls again with the new token"
    else
      say "--reenroll: the node had no credentials; enrolling with the token"
    fi
    return 0
  fi
  if [ -n "$TOKEN" ] && { [ -f "$data/node.crt" ] || [ -f "$data/api_key.hash" ]; }; then
    warn "this node is already enrolled: the agent ignores --token. To enroll it with this token (e.g. a new panel), run again with --reenroll"
  fi
}

# unit_arg UNIT FLAG: the word after FLAG on the unit's ExecStart= line
# (v0.7.23: a re-install keeps what the existing unit uses).
unit_arg() {
  [ -f "$1" ] || return 0
  awk -v f="$2" '/^ExecStart=/{for (i = 1; i < NF; i++) if ($i == f) {print $(i + 1); exit}}' "$1"
}
# unit_args UNIT FLAG: every value of a repeated flag (one per line).
unit_args() {
  [ -f "$1" ] || return 0
  awk -v f="$2" '/^ExecStart=/{for (i = 1; i < NF; i++) if ($i == f) print $(i + 1)}' "$1"
}

# coinstall_note (v0.7.51): the root helper serves one service. With panel
# and node on one host, its request dirs belong to the role installed last.
coinstall_note() {
  local other=node
  [ "$PROGRAM" = panel ] || other=panel
  [ -f "$UNIT_DIR/paqet-$other.service" ] || return 0
  warn "paqet-$other is also installed on this host: the root helper now serves paqet-$PROGRAM (the role installed last). Firewall rules, unit limits and reload of this host's tunnels work from paqet-$PROGRAM; paqet-$other gets a clear error for them. Re-run install.sh $other to switch."
}

# write_helper: a tiny root service (no network, fixed script) that keeps
# paqet-manager-made tunnels manageable without restarting them:
#  - /etc/paqet and its *.yaml readable by the panel (group, 0640), since
#    paqet-manager resets them to 0700/0600;
#  - moves their boot enablement (multi-user.target.wants/paqet-<name>.service)
#    into paqet-tunnels.target.wants, where the panel enables/disables;
#  - removes the unit file of a tunnel deleted in the panel (marker in
#    /etc/paqet/.deleted/<name>), only for the paqet-manager pattern.

# --- module: 20-yaml-health.sh ---
# Shared anchored YAML/TLS/ACME probe helpers (POSIX sh compatible so both
# install.sh and the embedded root helper use the exact same parser).

# Prints data_dir from panel.yaml (stripping single/double quotes and inline comments), or fallback.
panel_yaml_data_dir() {
  _pydd_dd=""
  if [ -f "$1" ]; then
    _pydd_dd=$(awk '
      /^[[:space:]]*data_dir:[[:space:]]*/ {
        v = $0; sub(/^[[:space:]]*data_dir:[[:space:]]*/, "", v); sub(/#.*/, "", v)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        gsub(/^["\047]|["\047]$/, "", v)
        if (v != "") { print v; exit }
      }
    ' "$1" 2>/dev/null)
  fi
  printf '%s' "${_pydd_dd:-$2}"
}

# Outputs "scheme|probe_host|port|acme_domain" parsed from panel.yaml.
panel_health_probe_spec() {
  awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    /^[^[:space:]]/ {
      in_tls = ($0 ~ /^tls:[[:space:]]*(#.*)?$/)
      in_acme = 0; acme_ind = 0
      in_doms = 0; doms_ind = 0
      if ($0 ~ /^listen:[[:space:]]*/ && listen == "") {
        v = $0; sub(/^listen:[[:space:]]*/, "", v); sub(/#.*/, "", v)
        gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", v)
        listen = v
      }
      next
    }
    !in_tls { next }
    {
      line = $0; sub(/#.*/, "", line)
      match(line, /^[[:space:]]*/); ind = RLENGTH
      if (in_doms && ind <= doms_ind && line !~ /^[[:space:]]+-([[:space:]]|$)/) { in_doms = 0 }
      if (in_acme && ind <= acme_ind) { in_acme = 0; in_doms = 0 }
      if (line ~ /^[[:space:]]+cert_file:[[:space:]]*/) {
        v = line; sub(/^[[:space:]]+cert_file:[[:space:]]*/, "", v)
        gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", v)
        if (v != "") cert = v
        next
      }
      if (line ~ /^[[:space:]]+acme:[[:space:]]*$/) { in_acme = 1; acme_ind = ind; in_doms = 0; next }
      if (in_acme && line ~ /^[[:space:]]+domains:[[:space:]]*/) {
        v = line; sub(/^[[:space:]]+domains:[[:space:]]*/, "", v)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        if (v ~ /^\[/) {
          gsub(/^\[|\]$/, "", v)
          n = split(v, a, ",")
          for (k = 1; k <= n; k++) {
            d = a[k]; gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", d)
            if (d != "" && dom == "") dom = d
          }
          in_doms = 0
        } else {
          in_doms = 1; doms_ind = ind
        }
        next
      }
      if (in_doms && line ~ /^[[:space:]]+-[[:space:]]+/) {
        d = line; sub(/^[[:space:]]+-[[:space:]]+/, "", d)
        gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", d)
        if (d != "" && dom == "") dom = d
        next
      }
      if (in_doms && line ~ /^[[:space:]]+[A-Za-z0-9_-]+:/) { in_doms = 0 }
    }
    END {
      if (listen == "") listen = "127.0.0.1:8480"
      host = ""; port = ""
      if (match(listen, /:[^:]+$/)) {
        host = substr(listen, 1, RSTART - 1)
        port = substr(listen, RSTART + 1)
      }
      if (host == "" || host == "0.0.0.0" || host == "[::]" || host == "::") host = "127.0.0.1"
      scheme = "http"
      acme_dom = ""
      if (cert != "") {
        scheme = "https"
      } else if (dom != "") {
        scheme = "https"
        acme_dom = dom
      }
      printf "%s|%s|%s|%s\n", scheme, host, port, acme_dom
    }
  ' "$1" 2>/dev/null
}

# --- module: 30-helper.sh ---
write_helper() {
  local h=$R/usr/local/libexec/paqet-panel-helper
  # v0.7.49: extra config dirs the helper may read/replace files in (root
  # file, never panel-writable): "label dir" per line.
  : >"$TMP/instances"
  local i2 il=("${INSTANCES[@]}")
  # v0.7.51: the list belongs to the node agent. A panel install on a host
  # that also runs the node keeps the node unit's --paqet-instance dirs
  # (before, it wrote an empty list until the node was installed again).
  if [ "$PROGRAM" = panel ] && [ -f "$UNIT_DIR/paqet-node.service" ]; then
    il=()
    while IFS= read -r i2; do [ -n "$i2" ] && il+=("$i2"); done < <(unit_args "$UNIT_DIR/paqet-node.service" --paqet-instance)
  fi
  for i2 in "${il[@]}"; do printf '%s %s\n' "${i2%%=*}" "${i2#*=}" >>"$TMP/instances"; done
  run install -d -m 0755 "$R/usr/local/libexec"
  put_file "$R/usr/local/libexec/paqet-instances" 0644 root:root "$TMP/instances"
  cat >"$TMP/helper" <<'HELPER'
#!/bin/sh
# Installed by paqet-panel install.sh. Runs as root via paqet-panel-helper.service.
#
# Every directory this helper works in (config dirs, .ops, .deleted, the
# spool) can be written by the unprivileged panel/node user, so no name in
# them is trusted (v0.7.9, audit F1):
#  - files are never written, chmod'ed or chown'ed by a name the panel
#    controls. New files are built in a fresh root-only directory created
#    inside the target directory ("stage", entered with cd, its parent
#    checked by device:inode) and moved into place with rename(2), which
#    replaces a planted symlink instead of writing through it;
#  - permission fixes on existing files go through a hard link in the stage
#    (never through a symlink, single-link files only) and use chgrp/chown -h;
#  - panel-supplied files (.req, .data, .keep) are read with the panel
#    user's own privileges (setpriv), never as root;
#  - .ops and the spool are root-owned and sticky (3770): the panel can add
#    and remove its own files but not replace the helper's.
# shellcheck disable=SC2329,SC2174 # the st_* stage commands run through in_stage; mkdir -p -m sets only the last dir on purpose
set -u
R=${PAQET_INSTALL_ROOT:-}
CONF=$R/etc/paqet
UNITS=$R/etc/systemd/system
WANTS=$UNITS/paqet-tunnels.target.wants
G=${PANEL_GROUP:-paqet-panel}
[ -d "$CONF" ] || exit 0
ME=$(id -u)
GU=$(id -u "$G" 2>/dev/null) || GU=65534
plain_ok() { # plain_ok NAME: paqet-NAME.service runs paqet with CONF/NAME.yaml
  f=$UNITS/paqet-$1.service
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  grep -Eq "^ExecStart=[^ ]*/paqet run -c $CONF/$1\.yaml\$" "$f"
}
# plain_run NAME (v0.7.51): like plain_ok, but the binary may carry a
# version suffix (ExecStart=/usr/local/bin/paqet-4.47.0 run -c CONF/NAME.yaml,
# as the core tools write it). Only for requests about one running tunnel
# (limits, hup); the wants/accounting/cleanup loops keep plain_ok.
plain_run() {
  f=$UNITS/paqet-$1.service
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  grep -Eq "^ExecStart=[^ ]*/paqet(-[0-9][0-9.]*)? run -c $CONF/$1\.yaml\$" "$f"
}
valid() { printf '%s' "$1" | grep -Eq '^[a-z0-9][a-z0-9_-]{0,31}$' && case $1 in panel | node | tunnels | panel-* | node-*) return 1 ;; esac; }
# lid PATH: "dev:inode" of PATH when PATH itself is a real directory
# (lstat: a symlink prints nothing).
lid() { stat -c '%F|%d:%i' -- "$1" 2>/dev/null | sed -n 's/^directory|//p'; }
# asg CMD...: run CMD with the panel user's privileges (reads of files the
# panel supplies; a planted symlink then only reaches what the panel can read).
asg() {
  if [ "$ME" = 0 ] && [ "$GU" != 0 ]; then
    setpriv --reuid="$GU" --regid="$G" --clear-groups -- "$@"
  else
    "$@"
  fi
}
# own FILE OWNER:GROUP: chown without following symlinks; falls back to the
# group alone (tests run unprivileged).
own() { chown -h -- "$2" "$1" 2>/dev/null || chgrp -h -- "${2#*:}" "$1" 2>/dev/null || [ "$ME" != 0 ]; }
# in_stage DIR CMD...: run CMD (a subshell) with the cwd in a fresh
# root-only dir created inside DIR. DIR must be a real directory and the
# stage's ".." must be exactly that directory, so "../NAME" always names an
# entry of DIR, whatever the panel renames or plants meanwhile.
in_stage() (
  dir=$1
  shift
  id=$(lid "$dir")
  [ -n "$id" ] || exit 1
  sd=$(mktemp -d -- "$dir/.helper.XXXXXX") || exit 1
  if ! cd -P -- "$sd" 2>/dev/null; then
    rmdir -- "$sd" 2>/dev/null
    exit 1
  fi
  case $(stat -c '%u:%a' .) in "$ME:700" | "$ME:2700") ;; *) false ;; esac &&
    [ "$(stat -c '%d:%i' ..)" = "$id" ] || {
    cd / && rmdir -- "$sd" 2>/dev/null
    exit 1
  }
  "$@"
  rc=$?
  rm -f -- ./f ./m
  cd .. && rmdir -- "./${sd##*/}" 2>/dev/null
  exit $rc
)
# --- stage commands (cwd = stage, ".." = target dir) ---
# st_ident SRC NAME: a new owner-only identity for the tunnel user (v0.8.2);
# ln, so an existing ../NAME is never replaced.
st_ident() {
  head -c 65537 -- "$1" >f && [ "$(stat -c %s f)" -le 65536 ] &&
    grep -qx -- '-----BEGIN CERTIFICATE-----' f && grep -qx -- '-----BEGIN PRIVATE KEY-----' f &&
    chown -h "$TUN_U:$TUN_U" f && chmod 0600 f && ln -T -- f "../$2"
}
# st_put NAME MODE OWNER:GROUP: stdin -> ../NAME, atomic.
st_put() { cat >f && chmod "$2" f && own f "$3" && mv -fT -- f "../$1"; }
# st_meta NAME GROUP: ../NAME (regular file, one link, not a symlink) gets
# GROUP when it is root's, and g+r when it is 600/6[0-3]0.
st_meta() {
  ln -P -- "../$1" m 2>/dev/null && [ -f m ] && [ ! -L m ] && [ "$(stat -c %h m)" = 2 ] || return 1
  if [ "$(stat -c %G m)" = root ]; then chgrp -h -- "$2" m || return 1; fi
  case $(stat -c %a m) in 6[0-3]0) chmod g+r,o-rwx m ;; esac
}
# st_own NAME OWNER:GROUP: hand a helper-written file to the panel (so it can
# delete it in the sticky dir).
st_own() { ln -P -- "../$1" m 2>/dev/null && [ -f m ] && [ ! -L m ] && [ "$(stat -c %h m)" = 2 ] && own m "$2"; }
# st_copy SRC NAME MAX OWNER:GROUP: copy SRC (read with the panel's rights)
# into ../NAME when it is at most MAX bytes.
st_copy() {
  asg head -c "$(($3 + 1))" -- "$1" >f && [ "$(stat -c %s f)" -le "$3" ] &&
    chmod 0640 f && own f "$4" && mv -fT -- f "../$2"
}
# st_view SRC NAME: root copy of a config (foreign tunnels, reads), opened with
# O_NOFOLLOW (the path was checked to contain no symlink).
st_view() {
  dd if="$1" iflag=nofollow bs=65536 count=5 of=f 2>/dev/null && [ "$(stat -c %s f)" -le 262144 ] &&
    chmod 0640 f && own f "$G:$G" && mv -fT -- f "../$2"
}
# st_dump DIR NAME (v0.7.53, v0.10.45): every plain *.yaml of DIR (at most
# 256 KiB each, never through a symlink) as "== FILE SIZE" + the bytes +
# newline. Uses one python3 O_NOFOLLOW pass when available (fast on hosts
# with many instance configs), falling back to dd iflag=nofollow.
st_dump() {
  if [ "${PAQET_HELPER_NO_PY:-}" != 1 ] && command -v python3 >/dev/null 2>&1; then
    if python3 -c '
import os, re, stat, sys
d = sys.argv[1]
pat = re.compile(r"^[A-Za-z0-9_.-]+\.yaml$")
out = sys.stdout.buffer
try:
    names = sorted(n for n in os.listdir(d) if pat.match(n))
except OSError:
    sys.exit(1)
for n in names:
    p = os.path.join(d, n)
    try:
        fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        continue
    try:
        with os.fdopen(fd, "rb") as fp:
            st = os.fstat(fp.fileno())
            if not stat.S_ISREG(st.st_mode) or st.st_size > 262144:
                continue
            data = fp.read(262145)
            if len(data) > 262144:
                continue
    except OSError:
        continue
    out.write(("== %s %d\n" % (n, len(data))).encode())
    out.write(data)
    out.write(b"\n")
' "$1" >f 2>/dev/null; then
      chmod 0640 f && own f "$G:$G" && mv -fT -- f "../$2" && return 0
    fi
  fi
  : >f || return 1
  for x in "$1"/*.yaml; do
    [ -f "$x" ] && [ ! -L "$x" ] || continue
    case ${x##*/} in *[!A-Za-z0-9_.-]*) continue ;; esac
    dd if="$x" iflag=nofollow bs=65536 count=5 of=g 2>/dev/null || continue
    sz=$(stat -c %s g) || continue
    [ "$sz" -le 262144 ] || continue
    { printf '== %s %s\n' "${x##*/}" "$sz" && cat g && printf '\n'; } >>f || return 1
  done
  rm -f g
  chmod 0640 f && own f "$G:$G" && mv -fT -- f "../$2"
}
# res DIR NAME TEXT: write a result file, owned by the panel user.
res() { printf '%s\n' "$3" | in_stage "$1" st_put "$2" 0640 "$G:$G"; }
# sticky DIR: root-owned request dirs become 3770 (panel may add/remove its own
# files only); helper-written result files of older versions are handed over
# to the panel so it can still delete them.
sticky() {
  id=$(lid "$1")
  [ -n "$id" ] || return 0
  [ "$(stat -c %u -- "$1")" = "$ME" ] || return 0
  (cd -P -- "$1" 2>/dev/null && [ "$(stat -c %d:%i .)" = "$id" ] && { chgrp -h -- "$G" . 2>/dev/null; chmod 3770 .; }) || true
  for x in "$1"/*.res "$1"/*.view; do
    [ -f "$x" ] && [ ! -L "$x" ] && [ "$(stat -c %u -- "$x")" = "$ME" ] || continue
    in_stage "$1" st_own "${x##*/}" "$G:$G" || true
  done
}
# Tunnel group: the panel/node service is a member (SupplementaryGroups).
TG=paqet
getent group "$TG" >/dev/null 2>&1 || TG=$G
fixdir() { # fixdir DIR: root-only dirs (paqet-manager resets them) get group rwx back
  [ -d "$1" ] && [ ! -L "$1" ] || return 0
  [ "$(stat -c %G "$1")" != root ] || chgrp -h "$TG" "$1"
  case $(stat -c %a "$1") in 7[0-7]0 | 27[0-7]0 | 2750) chmod g+rwx,g+s "$1" ;; esac
}
# fixfiles DIR GROUP GLOB...: config files paqet-manager reset to root 600
# get GROUP read access back.
fixfiles() {
  fd=$1 fg=$2
  shift 2
  for x in "$@"; do
    [ -f "$x" ] && [ ! -L "$x" ] || continue
    case $(stat -c %G "$x"):$(stat -c %a "$x") in root:* | *:6[0-3]0) ;; *) continue ;; esac
    in_stage "$fd" st_meta "${x##*/}" "$fg" || true
  done
}
# v0.10.15 (N13), v0.10.45: instance dir lookups are defined up front so
# extra-config-dir reads are answered before any startup or periodic work.
instdir() { # instdir LABEL: the configured dir of an instance ("" = none)
  case $1 in "" | [!a-z0-9]* | *[!a-z0-9_]*) return 0 ;; esac
  [ "${#1}" -le 16 ] || return 0
  x=""
  [ -f "$R/usr/local/libexec/paqet-instances" ] &&
    x=$(awk -v l="$1" '$1 == l {print $2; exit}' "$R/usr/local/libexec/paqet-instances")
  if [ -n "$x" ]; then printf '%s\n' "$R$x"; else instfind "$1"; fi
}
# v0.7.56, v0.10.45: a dir no --paqet-instance names is used only when paqet
# units use it: every unit file paqet-LABEL-NAME.service (no symlink) whose
# effective ExecStart (unit file, then its drop-ins) runs a paqet* binary
# with -c DIR/NAME.yaml, all naming the same DIR, which must be a real
# directory (not a symlink) other than the main config dir. Parses all units
# in a single awk pass so hosts with many instance units answer in ~15 ms.
instfind() { # instfind LABEL: prints the discovered dir ("" = none)
  case $1 in panel | node | tunnels | proxy | license | cdnmux | caddy | helper | release) return 0 ;; esac
  iflbl=$1
  set --
  for iuf in "$UNITS"/paqet-"$iflbl"-*.service; do
    [ -f "$iuf" ] && [ ! -L "$iuf" ] || continue
    in=${iuf##*/paqet-"$iflbl"-}
    in=${in%.service}
    case $in in "" | [!A-Za-z0-9_]* | *[!A-Za-z0-9_.-]*) continue ;; esac
    [ "${#in}" -le 64 ] || continue
    set -- "$@" "$iuf"
    for idc_f in "$iuf".d/*.conf; do
      [ -f "$idc_f" ] && set -- "$@" "$idc_f"
    done
  done
  [ "$#" -gt 0 ] || return 0
  ifd=$(awk -v pfx="$UNITS/paqet-$iflbl-" '
    function flush(  tok, base, i, n, a, cfg, dir, rest) {
      if (cur == "" || last == "") return
      sub(/^[[:space:]]+/, "", last)
      tok = last
      sub(/[[:space:]].*$/, "", tok)
      sub(/^[-@+!:]+/, "", tok)
      base = tok
      sub(/^.*\//, "", base)
      if (base !~ /^paqet/) return
      cfg = ""
      n = split(last, a, /[[:space:]]+/)
      for (i = 2; i <= n; i++) {
        if (a[i] == "-c" || a[i] == "--config") {
          if (i + 1 <= n) cfg = a[i + 1]
        } else if (substr(a[i], 1, 3) == "-c=") {
          cfg = substr(a[i], 4)
        } else if (substr(a[i], 1, 9) == "--config=") {
          cfg = substr(a[i], 10)
        }
      }
      if (cfg == "") return
      rest = cfg
      sub(/^.*\//, "", rest)
      if (rest != cur ".yaml") return
      dir = cfg
      sub(/\/[^\/]*$/, "", dir)
      if (ifd == "") ifd = dir
      else if (ifd != dir) bad = 1
    }
    FNR == 1 {
      fn = FILENAME
      sub(/\.d\/[^\/]*\.conf$/, "", fn)
      sub(/\.service$/, "", fn)
      u = substr(fn, length(pfx) + 1)
      if (u != cur) { flush(); cur = u; last = "" }
    }
    /^[[:space:]]*ExecStart=/ {
      v = $0
      sub(/^[[:space:]]*ExecStart=/, "", v)
      if (v ~ /[^[:space:]]/) last = v
    }
    END { flush(); if (!bad && ifd != "") print ifd }
  ' "$@")
  [ -n "$ifd" ] || return 0
  case $ifd in /[A-Za-z0-9_]*) ;; *) return 0 ;; esac
  case $ifd in *[!A-Za-z0-9/_.-]* | */../* | */.. | */./* | */. | *//*) return 0 ;; esac
  [ "$R$ifd" != "$CONF" ] && [ -n "$(lid "$R$ifd")" ] || return 0
  printf '%s\n' "$R$ifd"
}
# idc LABEL (v0.10.16): sets IDC to "instdir LABEL", cached for this helper
# run. acct_ok runs once per unit and instfind reads every unit of the
# label, so without the cache a server with many instance units spent
# about 35 s of CPU per helper run (N x N unit reads) and the agent's
# helper requests timed out meanwhile.
idc() {
  IDC=""
  case $1 in "" | [!a-z0-9]* | *[!a-z0-9_]*) return 0 ;; esac
  [ "${#1}" -le 16 ] || return 0
  eval "IDC=\${_idc_$1-__unset}"
  [ "$IDC" = __unset ] || return 0
  IDC=$(instdir "$1")
  eval "_idc_$1=\$IDC"
}
# v0.10.44, v0.10.45: reads of an extra config dir (dump, list, read) are
# answered at the very start of the run (before fixdir/fixfiles/wants and
# periodic steps) and through a 0.2 s watcher while the run continues. Only
# these read-only ops are handled here, with the same checks as the spool
# loop at the end; every other request stays for that loop. Nothing is
# written except the answer in the spool.
inst_reads() {
  ird=$R/var/lib/paqet-spool
  [ -d "$ird" ] && [ ! -L "$ird" ] || return 0
  for irq in "$ird"/w.paqet-*.req; do
    [ -f "$irq" ] && [ ! -L "$irq" ] || continue
    irb=${irq##*/}; irb=${irb%.req}
    ireq=$(asg head -c 8192 -- "$irq" 2>/dev/null) || ireq=""
    irc="" irf="" irop=""
    while IFS= read -r irl; do
      case $irl in
        core=*) [ -z "$irc" ] && irc=${irl#core=} ;;
        file=*) [ -z "$irf" ] && irf=${irl#file=} ;;
        op=*)   [ -z "$irop" ] && irop=${irl#op=} ;;
      esac
    done <<EOF_IR
$ireq
EOF_IR
    case $irc in paqet-?*) ;; *) continue ;; esac
    case $irop in dump | list | read) ;; *) continue ;; esac
    irn=${irb#w.}
    [ "${irn%%.*}" = "$irc" ] || continue
    idc "${irc#paqet-}"
    irdir=$IDC
    if [ -z "$irdir" ] || [ -z "$(lid "$irdir")" ]; then
      irm="rejected: dir"
    else
      case $irop in
      dump | list)
        if [ "$irb" != "w.$irc.$irop" ]; then
          irm="rejected: name"
        elif [ "$irop" = dump ]; then
          if in_stage "$ird" st_dump "$irdir" "$irb.out"; then irm="ok: dumped $(date -u +%FT%TZ)"; else irm="failed: dump"; fi
        else
          if (cd -P -- "$irdir" && for x in *.yaml; do [ -f "$x" ] && [ ! -L "$x" ] && printf '%s\n' "$x"; done) | in_stage "$ird" st_put "$irb.out" 0640 "$G:$G"; then irm="ok: listed $(date -u +%FT%TZ)"; else irm="failed: list"; fi
        fi ;;
      *)
        if printf '%s' "$irf" | grep -Eqx '[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}\.yaml' && [ "$irb" = "w.$irc.$irf" ]; then
          if [ ! -f "$irdir/$irf" ] || [ -L "$irdir/$irf" ]; then
            irm="rejected: no such file (new files are not created here)"
          elif in_stage "$ird" st_view "$irdir/$irf" "$irb.out"; then irm="ok: read $(date -u +%FT%TZ)"; else irm="failed: read"; fi
        else irm="rejected: file name"; fi ;;
      esac
    fi
    res "$ird" "$irb.res" "$irm"
    rm -f -- "$irq"
  done
}
inst_reads
# The same reads are also served while the startup and periodic steps run: a
# watcher checks the spool every 0.2 s and stops before the spool loop at
# the end. Only this helper answers these requests, so the two never overlap
# on one request once the watcher has stopped.
irdone=$(mktemp -d) || irdone=""
if [ -n "$irdone" ]; then
  trap 'if [ -n "${irdone:-}" ]; then : >"$irdone/stop" 2>/dev/null || true; rm -rf -- "$irdone" 2>/dev/null || true; fi' EXIT
  (
    irparent=$PPID
    # ends when told to, and also when this helper is gone
    while [ -d "$irdone" ] && [ ! -e "$irdone/stop" ] && [ "$(ps -o ppid= -p $$ 2>/dev/null | tr -d ' ')" = "$irparent" ]; do
      inst_reads
      sleep 0.2
    done
  ) </dev/null >/dev/null 2>&1 &
  irwatcher=$!
fi
fixdir "$CONF"
fixfiles "$CONF" "$G" "$CONF"/*.yaml
if [ -d "$WANTS" ]; then
  for l in "$UNITS"/multi-user.target.wants/paqet-*.service; do
    [ -L "$l" ] || continue
    u=$(basename "$l"); n=${u#paqet-}; n=${n%.service}
    valid "$n" && plain_ok "$n" || continue
    ln -sfn "$UNITS/$u" "$WANTS/$u" && rm -f -- "$l"
  done
fi
# Turn on IP traffic accounting for script units, live, without restarting them.
# v0.10.12: --runtime only (gone at reboot, set again by the next helper run),
# so no persistent drop-in is written next to a tunnel unit. The persistent
# 50-IPAccounting.conf older helpers wrote under system.control is removed
# once the runtime setting is in place (only a file exactly as
# "systemctl set-property" writes it, with this one setting).
SPCTL=$R/etc/systemd/system.control
spours() { # spours FILE KEY: FILE is a set-property drop-in holding only KEY=...
  [ -f "$1" ] && [ ! -L "$1" ] && head -n 1 -- "$1" | grep -q 'created via "systemctl set-property"' &&
    [ "$(grep -v '^#' -- "$1" | grep -v '^$' | grep -vx '\[Service\]' | grep -vc "^$2=")" = 0 ]
}
spdrop() { # spdrop UNIT KEY...: remove the persistent set-property drop-ins of KEY... (ours only); 0 = removed one
  sd=$SPCTL/$1.d
  [ -d "$sd" ] && [ ! -L "$sd" ] || return 1
  sr=1
  u1=$1
  shift
  for k; do
    if spours "$sd/50-$k.conf" "$k"; then rm -f -- "$sd/50-$k.conf" && sr=0; fi
  done
  rmdir -- "$sd" 2>/dev/null || true
  [ -n "$u1" ] || return 1
  return $sr
}
# acct_ok UNITFILE (v0.10.15, N13): a paqet tunnel unit whose traffic is
# counted: a main-dir unit running paqet or a versioned paqet-X.Y.Z (as the
# core tools write it; v0.10.12 checked only the unversioned name, so no unit
# qualified and the old persistent files stayed), or a unit of an instance
# dir (paqet-LABEL-NAME running DIR/NAME.yaml, owner decision 2026-12-17:
# those tunnels are handled like the panel's own). Only reads files.
acct_ok() {
  au=${1##*/}; an=${au#paqet-}; an=${an%.service}
  [ -f "$1" ] && [ ! -L "$1" ] && valid "$an" || return 1
  cat -- "$1" "$1".d/*.conf 2>/dev/null | grep -Eq "^ExecStart=[^ ]*/paqet(-[0-9][0-9.]*)? run -c ${CONF#"$R"}/$an\.yaml\$" && return 0
  al=${an%%-*} am=${an#*-}
  [ "$al" != "$an" ] && [ -n "$am" ] || return 1
  idc "$al"
  ad=$IDC
  [ -n "$ad" ] || return 1
  cat -- "$1" "$1".d/*.conf 2>/dev/null | grep -Eq "^ExecStart=[^ ]*/paqet(-[0-9][0-9.]*)? run -c ${ad#"$R"}/$am\.yaml\$"
}
# spgone UNIT (v0.10.15, N13): the unit no longer exists (no unit file, a
# symlink counts as existing, and systemd does not know it).
spgone() {
  [ ! -e "$UNITS/$1" ] && [ ! -L "$UNITS/$1" ] || return 1
  [ -n "$R" ] && return 0
  [ "$(systemctl show -p LoadState --value -- "$1" 2>/dev/null)" = not-found ]
}
spreload=0
if [ -z "$R" ] && command -v systemctl >/dev/null; then
  for f in "$UNITS"/paqet-*.service; do
    acct_ok "$f" || continue
    u=${f##*/}
    if [ -f "$SPCTL/$u.d/50-IPAccounting.conf" ]; then
      systemctl set-property --runtime "$u" IPAccounting=yes >/dev/null 2>&1 && spdrop "$u" IPAccounting && spreload=1
      continue
    fi
    [ "$(systemctl show -p IPAccounting --value "$u" 2>/dev/null)" = yes ] && continue
    systemctl set-property --runtime "$u" IPAccounting=yes >/dev/null 2>&1 || true
  done
fi
# v0.10.15 (N13): set-property files left for tunnel units that no longer
# exist (deleted tunnels) are removed: only files exactly as set-property
# writes them, holding only their one setting; anything else stays.
for sd in "$SPCTL"/paqet-*.service.d; do
  [ -d "$sd" ] && [ ! -L "$sd" ] || continue
  u=${sd##*/}; u=${u%.d}
  spgone "$u" || continue
  spdrop "$u" IPAccounting MemoryMax CPUQuota TasksMax && spreload=1
done
if [ -z "$R" ] && command -v systemctl >/dev/null; then
  [ "$spreload" = 0 ] || systemctl daemon-reload >/dev/null 2>&1 || true
fi
spreload=0
# Host operations requested by the panel or node agent (CONF/.ops/*.req):
# per-tunnel firewall rules and unit resource limits. Every field is
# re-validated here; only these fixed commands can run.
OPS=$CONF/.ops
[ -e "$OPS" ] || [ -L "$OPS" ] || { mkdir -p "$OPS" && chgrp -h "$G" "$OPS" && chmod 3770 "$OPS"; }
sticky "$OPS"
REQ=""
# rq FILE: load a request (read with the panel's rights, at most 4 KiB).
rq() { REQ=$(asg head -c 8192 -- "$1" 2>/dev/null) || REQ=""; }
kv() { printf '%s\n' "$REQ" | sed -n "s/^$1=//p" | head -n1; }
# Shared anchored YAML/TLS/ACME probe helpers (POSIX sh compatible so both
# install.sh and the embedded root helper use the exact same parser).

# Prints data_dir from panel.yaml (stripping single/double quotes and inline comments), or fallback.
panel_yaml_data_dir() {
  _pydd_dd=""
  if [ -f "$1" ]; then
    _pydd_dd=$(awk '
      /^[[:space:]]*data_dir:[[:space:]]*/ {
        v = $0; sub(/^[[:space:]]*data_dir:[[:space:]]*/, "", v); sub(/#.*/, "", v)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        gsub(/^["\047]|["\047]$/, "", v)
        if (v != "") { print v; exit }
      }
    ' "$1" 2>/dev/null)
  fi
  printf '%s' "${_pydd_dd:-$2}"
}

# Outputs "scheme|probe_host|port|acme_domain" parsed from panel.yaml.
panel_health_probe_spec() {
  awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    /^[^[:space:]]/ {
      in_tls = ($0 ~ /^tls:[[:space:]]*(#.*)?$/)
      in_acme = 0; acme_ind = 0
      in_doms = 0; doms_ind = 0
      if ($0 ~ /^listen:[[:space:]]*/ && listen == "") {
        v = $0; sub(/^listen:[[:space:]]*/, "", v); sub(/#.*/, "", v)
        gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", v)
        listen = v
      }
      next
    }
    !in_tls { next }
    {
      line = $0; sub(/#.*/, "", line)
      match(line, /^[[:space:]]*/); ind = RLENGTH
      if (in_doms && ind <= doms_ind && line !~ /^[[:space:]]+-([[:space:]]|$)/) { in_doms = 0 }
      if (in_acme && ind <= acme_ind) { in_acme = 0; in_doms = 0 }
      if (line ~ /^[[:space:]]+cert_file:[[:space:]]*/) {
        v = line; sub(/^[[:space:]]+cert_file:[[:space:]]*/, "", v)
        gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", v)
        if (v != "") cert = v
        next
      }
      if (line ~ /^[[:space:]]+acme:[[:space:]]*$/) { in_acme = 1; acme_ind = ind; in_doms = 0; next }
      if (in_acme && line ~ /^[[:space:]]+domains:[[:space:]]*/) {
        v = line; sub(/^[[:space:]]+domains:[[:space:]]*/, "", v)
        gsub(/^[[:space:]]+|[[:space:]]+$/, "", v)
        if (v ~ /^\[/) {
          gsub(/^\[|\]$/, "", v)
          n = split(v, a, ",")
          for (k = 1; k <= n; k++) {
            d = a[k]; gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", d)
            if (d != "" && dom == "") dom = d
          }
          in_doms = 0
        } else {
          in_doms = 1; doms_ind = ind
        }
        next
      }
      if (in_doms && line ~ /^[[:space:]]+-[[:space:]]+/) {
        d = line; sub(/^[[:space:]]+-[[:space:]]+/, "", d)
        gsub(/^[[:space:]"\047]+|[[:space:]"\047]+$/, "", d)
        if (d != "" && dom == "") dom = d
        next
      }
      if (in_doms && line ~ /^[[:space:]]+[A-Za-z0-9_-]+:/) { in_doms = 0 }
    }
    END {
      if (listen == "") listen = "127.0.0.1:8480"
      host = ""; port = ""
      if (match(listen, /:[^:]+$/)) {
        host = substr(listen, 1, RSTART - 1)
        port = substr(listen, RSTART + 1)
      }
      if (host == "" || host == "0.0.0.0" || host == "[::]" || host == "::") host = "127.0.0.1"
      scheme = "http"
      acme_dom = ""
      if (cert != "") {
        scheme = "https"
      } else if (dom != "") {
        scheme = "https"
        acme_dom = dom
      }
      printf "%s|%s|%s|%s\n", scheme, host, port, acme_dom
    }
  ' "$1" 2>/dev/null
}
cdir() { case $1 in paqet) echo "$CONF" ;; gost2) echo "$R/etc/gost2" ;; gost3) echo "$R/etc/gost3" ;; backpack | rathole | wattun | rakhsh | ctunnel | waterwall) echo "$R/etc/$1-tunnels" ;; esac; }
# unit_ok CORE NAME UNIT: UNIT is the tunnel's own unit, managed by the panel
unit_ok() {
  case $1 in ctunnel) uo=ctunnel-engine ;; *) uo=$1 ;; esac
  case $3 in
  "$uo@$2.service") [ -f "$UNITS/$uo@.service" ] && ls "$(cdir "$1")/$2".* >/dev/null 2>&1 ;;
  # v0.8.7: the paqet pattern first: for core paqet "$1-$2.service" is the
  # same name and took the backpack/rakhsh branch, rejecting every paqet hup.
  "paqet-$2.service") [ "$1" = paqet ] && plain_run "$2" ;;
  "$1-$2.service") { [ "$1" = backpack ] || [ "$1" = rakhsh ]; } && [ -f "$UNITS/$1-$2.service" ] && grep -q '^# Managed by paqet-panel' "$UNITS/$1-$2.service" && ls "$(cdir "$1")/$2".* >/dev/null 2>&1 ;;
  *) return 1 ;;
  esac
}
fw1() { # fw1 add|del TAG TABLE CHAIN RULE...
  o=$1 t=$2 tb=$3 ch=$4; shift 4
  if iptables -w -t "$tb" -C "$ch" "$@" -m comment --comment "$t" 2>/dev/null; then
    [ "$o" = add ] || iptables -w -t "$tb" -D "$ch" "$@" -m comment --comment "$t"
  else
    [ "$o" = del ] || iptables -w -t "$tb" -A "$ch" "$@" -m comment --comment "$t"
  fi
}
fw() { # fw add|del TAG SET PORT
  if [ "$3" = allow ]; then
    fw1 "$1" "$2" filter INPUT -p tcp --dport "$4" -j ACCEPT &&
      fw1 "$1" "$2" filter INPUT -p udp --dport "$4" -j ACCEPT
  else
    fw1 "$1" "$2" raw PREROUTING -p tcp --dport "$4" -j NOTRACK &&
      fw1 "$1" "$2" raw OUTPUT -p tcp --sport "$4" -j NOTRACK &&
      fw1 "$1" "$2" mangle OUTPUT -p tcp --sport "$4" --tcp-flags RST RST -j DROP
  fi
}
# parse STEM (fw.NAME | fw.CORE~NAME) -> sets c, n, tag
stem() {
  r=${1#*.}
  case $r in *~*) c=${r%%~*}; n=${r#*~}; tag="paqet-panel:$c/$n" ;; *) c=paqet; n=$r; tag="paqet-panel:$n" ;; esac
  case $c in paqet | gost2 | gost3 | backpack | rathole | wattun | rakhsh | ctunnel | waterwall) ;; *) return 1 ;; esac
  valid "$n"
}
now() { date -u +%FT%TZ; }
# v0.8.4 per-tunnel privileges of WaterWall tunnels
# (OPS/priv.waterwall~NAME.req, sent only after the operator confirmed it
# separately in the panel). The helper reads the tunnel's own config (with
# the panel's rights) and grants only what its node types need, and only
# when the request names exactly that: TunDevice = CAP_NET_ADMIN and
# /dev/net/tun; RawSocket = CAP_NET_ADMIN and CAP_NET_RAW (it adds its own
# iptables capture rules). The grant is a drop-in of that one unit,
# waterwall@NAME.service.d/zzzzzzzz-paqet-panel-pin.conf (v0.10.12: the one
# drop-in name the panel may write; the instances of the panel's templates
# are never pinned, so the name is free there), used from the next start of the tunnel (nothing
# is restarted here). Revoke removes it, and so does the helper once the
# tunnel's config is gone and it is stopped. The panel's older file
# 50-paqet-privileges.conf is moved to the new name once, same content.
WWD=$R/etc/waterwall-tunnels
PRIVF=zzzzzzzz-paqet-panel-pin.conf
OLDPRIVF=50-paqet-privileges.conf
pvreload() { [ -n "$R" ] || systemctl daemon-reload >/dev/null 2>&1 || true; }
wwneed() { # wwneed FILE: what the node types of FILE need (sorted, one line)
  asg dd if="$1" iflag=nofollow bs=65536 count=17 2>/dev/null | tr -d ' \t\r\n' |
    grep -o '"type":"\(TunDevice\|RawSocket\)"' | sort -u | while read -r x; do
    case $x in *TunDevice*) printf 'CAP_NET_ADMIN\ntun\n' ;; *RawSocket*) printf 'CAP_NET_ADMIN\nCAP_NET_RAW\n' ;; esac
  done | sort -u | tr '\n' ' ' | sed 's/ $//'
}
pvbody() { # pvbody PRIV...: the drop-in
  pc=CAP_NET_BIND_SERVICE pt=0
  for x; do case $x in CAP_NET_ADMIN | CAP_NET_RAW) pc="$pc $x" ;; tun) pt=1 ;; esac; done
  printf '# Managed by paqet-panel: privileges of this WaterWall tunnel, granted in the panel.\n'
  printf '[Service]\nAmbientCapabilities=%s\nCapabilityBoundingSet=%s\n' "$pc" "$pc"
  if [ "$pt" = 1 ]; then printf 'PrivateDevices=no\nDevicePolicy=closed\nDeviceAllow=/dev/net/tun rw\n'; fi
}
pvours() { [ -f "$1" ] && [ ! -L "$1" ] && head -n 1 -- "$1" | grep -q '^# Managed by paqet-panel'; }
pvmoved=0
for pf in "$UNITS"/waterwall@*.service.d/"$OLDPRIVF"; do
  pvours "$pf" || continue
  pd=${pf%/*}
  [ -L "$pd" ] && continue
  if [ -e "$pd/$PRIVF" ] || [ -L "$pd/$PRIVF" ]; then
    # the new file exists already: drop the old one only when it is ours too
    pvours "$pd/$PRIVF" && rm -f -- "$pf" && pvmoved=1
    continue
  fi
  if in_stage "$pd" st_put "$PRIVF" 0644 0:0 <"$pf"; then rm -f -- "$pf" && pvmoved=1; fi
done
[ "$pvmoved" = 0 ] || pvreload
if [ -n "$(lid "$OPS")" ]; then
  for q in "$OPS"/priv.*.req; do
    [ -f "$q" ] && [ ! -L "$q" ] || continue
    b=$(basename "$q" .req)
    rq "$q"
    n=${b#priv.waterwall~} op=$(kv op)
    u=waterwall@$n.service
    pd=$UNITS/$u.d
    if [ "$b" != "priv.waterwall~$n" ] || ! valid "$n" || [ "$(kv core)" != waterwall ] || [ "$(kv name)" != "$n" ] || [ "$(kv unit)" != "$u" ]; then
      msg="rejected: invalid request $(now)"
    elif ! pvours "$UNITS/waterwall@.service"; then
      msg="rejected: waterwall@.service is not the panel's $(now)"
    elif [ -L "$pd" ] || { [ -e "$pd" ] && [ ! -d "$pd" ]; }; then
      msg="rejected: $u.d is not a directory $(now)"
    elif { [ -e "$pd/$PRIVF" ] || [ -L "$pd/$PRIVF" ]; } && ! pvours "$pd/$PRIVF"; then
      msg="rejected: $PRIVF is not the panel's $(now)"
    elif [ "$op" = revoke ]; then
      rm -f -- "$pd/$PRIVF"
      rmdir -- "$pd" 2>/dev/null || true
      in_stage "$OPS" rm -f -- "../$b.keep" || true
      pvreload
      msg="ok: revoked; used from the next start of $u $(now)"
    elif [ "$op" != grant ]; then
      msg="rejected: op $(now)"
    elif [ ! -f "$WWD/$n.json" ] || [ -L "$WWD/$n.json" ]; then
      msg="rejected: no config $(now)"
    else
      need=$(wwneed "$WWD/$n.json")
      # shellcheck disable=SC2046 # one word per privilege
      want=$(printf '%s\n' $(kv caps) | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')
      # shellcheck disable=SC2086 # pvbody: one word per privilege
      if [ -z "$need" ]; then
        msg="rejected: the config has no node that needs a privilege $(now)"
      elif [ "$want" != "$need" ]; then
        msg="rejected: asked for ${want:-nothing}, the config needs $need $(now)"
      elif mkdir -p -- "$pd" && [ -n "$(lid "$pd")" ] && chmod 0755 -- "$pd" &&
        pvbody $need | in_stage "$pd" st_put "$PRIVF" 0644 0:0; then
        printf '%s\n' "$need" | in_stage "$OPS" st_put "$b.keep" 0640 "$ME:$G" || true
        pvreload
        msg="ok: granted $need; used from the next start of $u $(now)"
      else
        msg="failed: drop-in $(now)"
      fi
    fi
    res "$OPS" "$b.res" "$msg"
    rm -f -- "$q"
  done
  # grants of deleted tunnels (config gone, unit stopped)
  for pf in "$UNITS"/waterwall@*.service.d/"$PRIVF"; do
    pvours "$pf" || continue
    pd=${pf%/*} u=${pf%/*}
    u=${u##*/}
    u=${u%.d}
    n=${u#waterwall@}
    n=${n%.service}
    valid "$n" && [ ! -e "$WWD/$n.json" ] && [ ! -L "$WWD/$n.json" ] || continue
    if [ -z "$R" ] && systemctl is-active --quiet -- "$u" 2>/dev/null; then continue; fi
    rm -f -- "$pf"
    rmdir -- "$pd" 2>/dev/null || true
    in_stage "$OPS" rm -f -- "../priv.waterwall~$n.keep" || true
    pvreload
  done
fi
sshports() { # 22 + 45678 + what sshd (or its systemd socket) listens on + Port lines of sshd_config(.d)
  {
    echo 22
    echo 45678
    ss -ltnpH 2>/dev/null | grep -E '\("sshd",' | awk '{print $4}' | sed 's/.*://'
    cat "$R/etc/ssh/sshd_config" "$R"/etc/ssh/sshd_config.d/*.conf 2>/dev/null |
      sed -n 's/^[[:space:]]*[Pp][Oo][Rr][Tt][[:space:]][[:space:]]*\([0-9][0-9]*\).*/\1/p'
    for u in ssh.socket sshd.socket; do # socket activation: ListenStream= of the unit and its drop-ins
      for f in "$R/usr/lib/systemd/system/$u" "$R/lib/systemd/system/$u" "$R/etc/systemd/system/$u" \
        "$R/usr/lib/systemd/system/$u.d"/*.conf "$R/etc/systemd/system/$u.d"/*.conf \
        "$R/run/systemd/system/$u.d"/*.conf "$R/run/systemd/generator/$u.d"/*.conf; do
        [ -f "$f" ] || continue
        sed -n 's/^[[:space:]]*ListenStream[[:space:]]*=[[:space:]]*\(.*:\)\{0,1\}\([0-9][0-9]*\)[[:space:]]*$/\2/p' "$f"
      done
    done
    if [ -z "$R" ]; then
      systemctl show -p Listen ssh.socket sshd.socket 2>/dev/null |
        sed -n 's/^Listen=\(.*:\)\{0,1\}\([0-9][0-9]*\) (Stream)$/\2/p'
    fi
  } | grep -Ex '[0-9]{1,5}' | sort -un
}
fxused() { # ports in use here that must stay reachable: every SSH port (sshports) + what the agents, proxies listen on
  {
    sshports
    ss -ltnupH 2>/dev/null | grep -E 'users:\(\("(sshd|paqet-node|paqet-panel|paqet-caddy|caddy|xray|docker-proxy|pg-node|pasarguard|cdnmux)"' |
      awk '{print $5}' | sed 's/.*://'
  } | grep -Ex '[0-9]{1,5}' | sort -un
}
fxprot() { # ports that must stay reachable: fixed ones + fxused
  {
    printf '22\n45678\n9443\n443\n2053\n80\n8880\n'
    fxused
  } | sort -un
}
LIMRUN=$R/run/paqet-limits
if { [ -z "$R" ] || [ "${PAQET_HELPER_CARD_TEST:-}" = 1 ]; } && [ -n "$(lid "$OPS")" ]; then
  mkdir -p -m 0700 -- "$LIMRUN" 2>/dev/null || true
  for q in "$OPS"/fw.*.req "$OPS"/limits.*.req; do
    [ -f "$q" ] && [ ! -L "$q" ] || continue
    b=$(basename "$q" .req)
    rq "$q"
    if ! stem "$b" || { [ -n "$(kv core)" ] && [ "$(kv core)" != "$c" ]; } || [ "$(kv name)" != "$n" ]; then
      msg="rejected: invalid request $(now)"
    else
      case $b in
      fw.*)
        op=$(kv op); port=$(kv port); set=$(kv set); [ -n "$set" ] || set=raw
        if printf '%s' "$op" | grep -Eqx 'add|del' && printf '%s' "$set" | grep -Eqx 'raw|allow' &&
          { [ "$set" = allow ] || [ "$c" = paqet ]; } &&
          printf '%s' "$port" | grep -Eqx '[1-9][0-9]{0,4}' && [ "$port" -le 65535 ] && command -v iptables >/dev/null; then
          if [ "$op" = add ] && [ "$set" = raw ] && fxprot | grep -qx "$port"; then
            msg="rejected: port $port is protected (SSH, node agent, panel, proxies) $(now)"
          elif fw "$op" "$tag" "$set" "$port" || { [ "$op" = add ] && fw del "$tag" "$set" "$port" && false; }; then
            if [ "$op" = add ]; then
              printf '%s\n' "$set $port" | in_stage "$OPS" st_put "$b.keep" 0640 "$ME:$G"
            else
              in_stage "$OPS" rm -f -- "../$b.keep"
            fi
            msg="ok: $op $set port $port $(now)"
          else msg="failed: $op $set port $port $(now)"; fi
        else msg="rejected: bad request $(now)"; fi ;;
      limits.*)
        u=$(kv unit); mem=$(kv mem); cpu=$(kv cpu); tk=$(kv tasks)
        if unit_ok "$c" "$n" "$u" && printf '%s' "$mem" | grep -Eqx '[1-9][0-9]{0,5}[MG]|infinity' &&
          { [ -z "$cpu" ] || printf '%s' "$cpu" | grep -Eqx '[1-9][0-9]{0,3}%'; } && printf '%s' "$tk" | grep -Eqx '[1-9][0-9]{0,5}|infinity'; then
          # v0.10.12: --runtime (no persistent drop-in); the keep file lets
          # the helper set the limits again after a reboot (limkeep below).
          if systemctl set-property --runtime "$u" "MemoryMax=$mem" "CPUQuota=$cpu" "TasksMax=$tk" >/dev/null 2>&1; then
            spdrop "$u" MemoryMax CPUQuota TasksMax && spreload=1
            if [ "$mem" = infinity ] && [ -z "$cpu" ] && [ "$tk" = infinity ]; then
              in_stage "$OPS" rm -f -- "../$b.keep" || true
            else
              printf 'unit=%s\nmem=%s\ncpu=%s\ntasks=%s\n' "$u" "$mem" "$cpu" "$tk" | in_stage "$OPS" st_put "$b.keep" 0640 "$ME:$G" || true
            fi
            : >"$LIMRUN/$b" 2>/dev/null || true
            msg="ok: $u MemoryMax=$mem CPUQuota=$cpu TasksMax=$tk $(now)"
          else msg="failed: $u $(now)"; fi
        else msg="rejected: bad request $(now)"; fi ;;
      esac
    fi
    res "$OPS" "$b.res" "$msg"
    rm -f -- "$q"
  done
  # v0.10.12: limits are runtime settings; set them again once per boot from
  # the keep files. Limits older helpers set persistently (their .res says
  # ok and system.control has the set-property files) get a keep file, are
  # set at runtime and the persistent files are removed. Nothing restarts.
  for k in "$OPS"/limits.*.keep "$OPS"/limits.*.res; do
    [ -f "$k" ] && [ ! -L "$k" ] || continue
    b=$(basename "$k"); b=${b%.*}
    [ -e "$LIMRUN/$b" ] && continue
    stem "$b" || continue
    case $k in
    *.keep)
      REQ=$(head -c 512 -- "$k" 2>/dev/null) || continue
      u=$(kv unit); mem=$(kv mem); cpu=$(kv cpu); tk=$(kv tasks) ;;
    *)
      [ -e "$OPS/$b.keep" ] && continue
      l=$(head -n 1 -- "$k" 2>/dev/null)
      case $l in "ok: "*) ;; *) continue ;; esac
      u=$(printf '%s' "$l" | cut -d ' ' -f 2)
      mem=$(printf '%s' "$l" | cut -d ' ' -f 3); mem=${mem#MemoryMax=}
      cpu=$(printf '%s' "$l" | cut -d ' ' -f 4); cpu=${cpu#CPUQuota=}
      tk=$(printf '%s' "$l" | cut -d ' ' -f 5); tk=${tk#TasksMax=}
      [ -f "$SPCTL/$u.d/50-MemoryMax.conf" ] || [ -f "$SPCTL/$u.d/50-TasksMax.conf" ] || [ -f "$SPCTL/$u.d/50-CPUQuota.conf" ] || continue ;;
    esac
    if unit_ok "$c" "$n" "$u" && printf '%s' "$mem" | grep -Eqx '[1-9][0-9]{0,5}[MG]|infinity' &&
      { [ -z "$cpu" ] || printf '%s' "$cpu" | grep -Eqx '[1-9][0-9]{0,3}%'; } && printf '%s' "$tk" | grep -Eqx '[1-9][0-9]{0,5}|infinity' &&
      systemctl set-property --runtime "$u" "MemoryMax=$mem" "CPUQuota=$cpu" "TasksMax=$tk" >/dev/null 2>&1; then
      spdrop "$u" MemoryMax CPUQuota TasksMax && spreload=1
      if [ ! -e "$OPS/$b.keep" ] && { [ "$mem" != infinity ] || [ -n "$cpu" ] || [ "$tk" != infinity ]; }; then
        printf 'unit=%s\nmem=%s\ncpu=%s\ntasks=%s\n' "$u" "$mem" "$cpu" "$tk" | in_stage "$OPS" st_put "$b.keep" 0640 "$ME:$G" || true
      fi
      : >"$LIMRUN/$b" 2>/dev/null || true
    fi
  done
  [ "$spreload" = 0 ] || systemctl daemon-reload >/dev/null 2>&1 || true
  spreload=0
  # v0.8.5: the "Other tunnels" page and its unit actions are gone; requests
  # an older panel may have left are dropped unanswered.
  for q in "$OPS"/ext.*.req; do
    [ -f "$q" ] && [ ! -L "$q" ] || continue
    rm -f -- "$q"
  done
  # Re-apply kept firewall rules (iptables rules do not survive a reboot).
  if command -v iptables >/dev/null; then
    for k in "$OPS"/fw.*.keep; do
      [ -f "$k" ] && [ ! -L "$k" ] || continue
      b=$(basename "$k" .keep); stem "$b" || continue
      set=""; port=""
      read -r set port <<KEEP || true
$(asg head -c 64 -- "$k" 2>/dev/null)
KEEP
      [ -n "${port:-}" ] || { port=$set; set=raw; } # v0.4.0 keep files hold only the port
      # rules kept from before this check: not on a port SSH, the agents or proxies use now
      if [ "$set" = raw ] && fxused | grep -qx "$port"; then
        fw del "$tag" raw "$port" || true
        continue
      fi
      printf '%s' "$set" | grep -Eqx 'raw|allow' && printf '%s' "$port" | grep -Eqx '[1-9][0-9]{0,4}' && fw add "$tag" "$set" "$port" || true
    done
  fi
fi
# v0.7.15 automatic rules for raw fake-TCP clients (kcp, pck):
# CONF/.ops/fwc.NAME.req -> .keep (spec) / .res (last op) / .st (last check).
# Comment paqet-NAME (the one used by hand, so existing rules are found by
# -C and never duplicated). Every field is re-validated here; a rule on an
# SSH port (22, every port sshd or ssh.socket listens on or has in
# sshd_config / the socket unit) is refused; only these fixed iptables commands run.
ip4ok() {
  printf '%s' "$1" | grep -Eqx '((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])' &&
    [ "$1" != 0.0.0.0 ]
}
# ip6ok (v0.7.64): a plain IPv6 literal in the panel's canonical form
# (lower-case hex groups, at most one "::", no zone, no prefix, no
# embedded IPv4), never "::" or "::1".
ip6ok() {
  printf '%s' "$1" | grep -Eqx '[0-9a-f:]{2,39}' || return 1
  printf '%s' "$1" | grep -q ':' || return 1
  printf '%s' "$1" | grep -Eq ':::|::.*::|[0-9a-f]{5}' && return 1
  [ "$1" != :: ] && [ "$1" != ::1 ] || return 1
  case $1 in *::*) [ "$(printf '%s' "$1" | tr -cd ':' | wc -c)" -le 7 ] ;; *) [ "$(printf '%s' "$1" | tr -cd ':' | wc -c)" = 7 ] ;; esac || return 1
  case $1 in :[!:]* | *[!:]:) return 1 ;; esac
  command -v ip6tables >/dev/null
}
# ipok: IPv4, or IPv6 (v0.7.64); fcipt prints the matching command.
ipok() { ip4ok "$1" || ip6ok "$1"; }
fcipt() { case $1 in *:*) echo ip6tables ;; *) echo iptables ;; esac; }
portok() {
  printf '%s' "$1" | grep -Eqx '[1-9][0-9]{0,4}' && [ "$1" -le 65535 ] || return 1
  ! sshports | grep -qx "$1"
}
fcok() { # fcok TRANSPORT PEER SPORT LPORT
  printf '%s' "$1" | grep -Eqx 'kcp|pck' || return 1
  if [ "$4" = 0 ]; then
    ipok "$2" && portok "$3"
  else
    portok "$4" || return 1
    # optional peer scopes a fixed-port rule; required for server/reverse.
    # v0.7.64: an IPv6 peer gets the same rules through ip6tables; without
    # a peer a fixed-port rule stays IPv4 only.
    if [ -n "$2" ]; then ipok "$2"; else return 0; fi
  fi
}
FCN=0
FCW=2
FCH=""
FCCH=0
FCCH6=0
FCIPT=iptables
fc1() { # fc1 add|del|check TAG TABLE CHAIN TARGET MATCH...: counts present rules in FCN
  o=$1 t=$2 tb=$3 ch=$4 tg=$5
  shift 5
  if $FCIPT -w -t "$tb" -C "$ch" "$@" -m comment --comment "$t" -j "$tg" 2>/dev/null; then
    FCN=$((FCN + 1))
    if [ "$o" = del ]; then $FCIPT -w -t "$tb" -D "$ch" "$@" -m comment --comment "$t" -j "$tg" && fcchanged; fi
  elif [ -n "$FCH" ] && $FCIPT -w -t "$tb" -C "$ch" "$@" -m comment --comment "$FCH" -j "$tg" 2>/dev/null; then
    # v0.7.18: the same rule made by hand (comment paqet-NAME) counts as
    # present; it is never duplicated and never deleted by the panel.
    FCN=$((FCN + 1))
  elif [ -n "$FCH" ] && fceq "$tb" "$ch" "$tg" "$FCH" "$@"; then
    # v0.7.38: a handmade paqet-NAME rule for the same port and target
    # (with or without a peer IP, --sport or --dport for RST) is equivalent.
    FCN=$((FCN + 1))
  elif [ "$o" = add ]; then
    $FCIPT -w -t "$tb" -A "$ch" "$@" -m comment --comment "$t" -j "$tg" && fcchanged
  fi
  return 0
}
# v0.10.0: a temporary tester rule (FCTMP=1) never asks for a rules.v4 rewrite
fcchanged() { [ "${FCTMP:-0}" = 0 ] || return 0; if [ "$FCIPT" = ip6tables ]; then FCCH6=1; else FCCH=1; fi; }
fceq() { # fceq TABLE CHAIN TARGET HANDTAG -- args: handmade equivalent (same port + target)
  # Variable names must not clash with the request loop (tag, port, ...).
  eqtb=$1 eqch=$2 eqtg=$3 eqtag=$4
  shift 4
  eqport="" eqrst="" eqprev=""
  for a in "$@"; do
    case $eqprev in --dport | --sport) eqport=$a ;; esac
    case $a in --tcp-flags) eqrst=yes ;; esac
    eqprev=$a
  done
  [ -n "$eqport" ] && [ -n "$eqtag" ] || return 1
  eqrules=$($FCIPT -w -t "$eqtb" -S "$eqch" 2>/dev/null) || return 1
  [ -n "$eqrules" ] || return 1
  printf '%s\n' "$eqrules" | grep -F -- "-A $eqch " | grep -F -- " -j $eqtg" | grep -E -- "--(dport|sport) $eqport( |$)" | grep -F -- "--comment $eqtag" | {
    if [ "$eqrst" = yes ]; then grep -F -- "--tcp-flags RST RST"; else cat; fi
  } | grep -q .
}
fcr() { # fcr add|del|check TAG PEER SPORT LPORT (validated with fcok first; transport in $fr, side in $fside)
  # v0.7.16: the raw NOTRACK pair. kcp is NOTRACK-only (no RST DROP).
  # v0.7.18: pck on a fixed local port also drops the kernel's RSTs.
  # v0.7.38: server/reverse uses --dport for RST; fixed-port rules are
  # scoped to the peer IP when it is known.
  FCN=0 FCW=2
  FCH=paqet-${2#paqet-autofw-}
  FCIPT=$(fcipt "$3")
  if [ "$5" = 0 ]; then
    fc1 "$1" "$2" raw PREROUTING NOTRACK -p tcp -s "$3" --sport "$4"
    fc1 "$1" "$2" raw OUTPUT NOTRACK -p tcp -d "$3" --dport "$4"
  else
    if [ -n "$3" ]; then
      fc1 "$1" "$2" raw PREROUTING NOTRACK -p tcp -s "$3" --dport "$5"
      fc1 "$1" "$2" raw OUTPUT NOTRACK -p tcp -d "$3" --sport "$5"
    else
      fc1 "$1" "$2" raw PREROUTING NOTRACK -p tcp --dport "$5"
      fc1 "$1" "$2" raw OUTPUT NOTRACK -p tcp --sport "$5"
    fi
    if [ "$fr" = pck ]; then
      FCW=3
      if [ "$fside" = server ]; then
        fc1 "$1" "$2" mangle OUTPUT DROP -p tcp --dport "$5" --tcp-flags RST RST
      else
        fc1 "$1" "$2" mangle OUTPUT DROP -p tcp --sport "$5" --tcp-flags RST RST
      fi
    fi
  fi
}
fcsave() { # persist (iptables-save > /etc/iptables/rules.v4) when a rule changed
  # v0.7.22: not while a firewall-page removal waits for confirmation
  [ ! -f "$OPS/fwx.undo" ] || return 0
  d=$R/etc/iptables
  if [ "$FCCH" = 1 ] && command -v iptables-save >/dev/null; then
    [ -e "$d" ] || mkdir -p -- "$d" || return 0
    [ -d "$d" ] && [ ! -L "$d" ] || return 0
    # v0.10.0: temporary tester rules (paqet-autofw-pqtest-*) are never persisted
    iptables-save >"$d/.rules.v4.paqet-tmp" && sed -i '/paqet-autofw-pqtest-/d' "$d/.rules.v4.paqet-tmp" && mv -f -- "$d/.rules.v4.paqet-tmp" "$d/rules.v4" || rm -f -- "$d/.rules.v4.paqet-tmp"
    FCCH=0
  fi
  # v0.7.64: IPv6 automatic rules; rules.v6 is only rewritten when it
  # already exists (like the firewall page), never created here.
  if [ "$FCCH6" = 1 ] && command -v ip6tables-save >/dev/null && [ -d "$d" ] && [ ! -L "$d" ] &&
    [ -f "$d/rules.v6" ] && [ ! -L "$d/rules.v6" ]; then
    ip6tables-save >"$d/.rules.v6.paqet-tmp" && sed -i '/paqet-autofw-pqtest-/d' "$d/.rules.v6.paqet-tmp" && mv -f -- "$d/.rules.v6.paqet-tmp" "$d/rules.v6" || rm -f -- "$d/.rules.v6.paqet-tmp"
  fi
  FCCH6=0
}
fcstate() { # fcstate STEM: write the check result (FCN of FCW)
  if [ "$FCN" = "$FCW" ]; then s=applied; else s=missing; fi
  res "$OPS" "$1.st" "$s $FCN/$FCW $(now)"
}
fckeep() { # fckeep FILE: prints "TRANSPORT PEER SPORT LPORT" of a keep file
  asg head -c 128 -- "$1" 2>/dev/null | head -n1
}
fcnorm() { # sets fr fp fs fl fside from "$@" (peer "-" = none); returns 1 when invalid
  fr=${1:-} fp=${2:--} fs=${3:-0} fl=${4:-0} fside=${5:-}
  [ "$fp" != - ] || fp=""
  if [ "$fl" != 0 ]; then fs=0; fi
  if [ "$fside" = server ] && [ -z "$fp" ]; then return 1; fi
  fcok "$fr" "$fp" "$fs" "$fl"
}
FCRUN=0
if [ -z "$R" ] || [ "${PAQET_HELPER_FWC_TEST:-}" = 1 ]; then FCRUN=1; fi
if [ "$FCRUN" = 1 ] && [ -n "$(lid "$OPS")" ] && command -v iptables >/dev/null; then
  for q in "$OPS"/fwc.*.req; do
    [ -f "$q" ] && [ ! -L "$q" ] || continue
    b=$(basename "$q" .req)
    n=${b#fwc.}
    FCTMP=0
    case $n in pqtest-*) FCTMP=1 ;; esac
    rq "$q"
    op=$(kv op)
    k="$OPS/$b.keep"
    ks=""
    if [ -f "$k" ] && [ ! -L "$k" ]; then ks=$(fckeep "$k"); fi
    if ! valid "$n" || [ "$(kv core)" != paqet ] || [ "$(kv name)" != "$n" ] || ! printf '%s' "$op" | grep -Eqx 'add|del|check'; then
      msg="rejected: invalid request $(now)"
    else
      tr=$(kv transport)
      # v0.7.16: del always uses the kept (panel-applied) spec only.
      if [ "$op" = del ]; then tr=""; fi
      if [ -z "$tr" ] && [ "$op" != add ]; then
        # shellcheck disable=SC2086 # keep line = four plain words
        fcnorm $ks
      else
        fcnorm "$tr" "$(kv peer)" "$(kv sport)" "$(kv lport)" "$(kv side)"
      fi
      okspec=$?
      if [ "$okspec" != 0 ]; then
        if [ "$op" != add ] && [ -z "$tr" ] && [ -z "$ks" ]; then
          msg="ok: $op nothing kept $(now)"
        else msg="rejected: bad rule spec (IPv4 or IPv6, ports 1-65535, never an SSH port) $(now)"; fi
      else
        tag="paqet-autofw-$n"
        spec="$fr ${fp:--} $fs $fl"
        [ -z "$fside" ] || spec="$spec $fside"
        case $op in
        add)
          if [ -n "$ks" ] && [ "$ks" != "$spec" ]; then
            # shellcheck disable=SC2086
            if fcnorm $ks; then fcr del "$tag" "$fp" "$fs" "$fl"; fi
            fcnorm "$tr" "$(kv peer)" "$(kv sport)" "$(kv lport)" "$(kv side)"
          fi
          fcr add "$tag" "$fp" "$fs" "$fl"
          fcr check "$tag" "$fp" "$fs" "$fl"
          fcstate "$b"
          if [ "$FCN" = "$FCW" ]; then
            printf '%s\n' "$spec" | in_stage "$OPS" st_put "$b.keep" 0640 "$ME:$G"
            msg="ok: add $spec $(now)"
          else msg="failed: add $spec ($FCN/$FCW present) $(now)"; fi ;;
        del)
          fcr del "$tag" "$fp" "$fs" "$fl"
          in_stage "$OPS" rm -f -- "../$b.keep" "../$b.st"
          msg="ok: del $spec $(now)" ;;
        check)
          fcr check "$tag" "$fp" "$fs" "$fl"
          fcstate "$b"
          msg="ok: check $spec $FCN/$FCW $(now)" ;;
        esac
      fi
    fi
    res "$OPS" "$b.res" "$msg"
    rm -f -- "$q"
  done
  FCTMP=0
  # Refresh the status of kept automatic rules (v0.7.16: check only,
  # persistence is rules.v4 written on an explicit Apply).
  for k in "$OPS"/fwc.*.keep; do
    [ -f "$k" ] && [ ! -L "$k" ] || continue
    b=$(basename "$k" .keep)
    n=${b#fwc.}
    valid "$n" || continue
    # shellcheck disable=SC2046 # keep line = four plain words
    fcnorm $(fckeep "$k") || continue
    # v0.7.16: status only; never re-adds rules on its own.
    fcr check "paqet-autofw-$n" "$fp" "$fs" "$fl"
    fcstate "$b"
  done
  fcsave
fi
# v0.10.0 tester: temporary pqtest-* tunnels of the panel's tester
# (OPS/pqt.NAME.req op=start|stop, OPS/pqt.all.req op=sweep). Started only
# here, as a transient unit (systemd-run: never enabled, gone after a
# reboot) with a fixed command line: an installed paqet core, "run -c" its
# copy of the config under /run/paqet-pqtest (root:tunnel 0640), the tunnel
# user and fixed resource limits. The panel's polkit rule only lets the
# service stop pqtest-* units and clear their failed state. A real tunnel,
# its unit or drop-ins and any rule without the paqet-autofw-pqtest- tag are
# never touched.
PQU=${PAQET_TUNNEL_USER:-paqet}
PQRUN=$R/run/paqet-pqtest
# v0.10.12: one name rule with the panel (hostops.TesterNameRe): the tester
# only creates pqtest-<run>-<seq>-s|c, with the description "paqet tester
# NAME". Other pqtest-* units (manual tests, other teams) are never stopped.
PQRE='pqtest-[0-9]{1,10}-[0-9]{1,6}-[sc]'
pqname() { printf '%s' "$1" | grep -Eqx -- "$PQRE"; }
pqown() { # pqown NAME: 0 = the unit is unknown to systemd or was started by the tester
  pl=$(systemctl show -p LoadState --value -- "$1.service" 2>/dev/null) || return 1
  [ "$pl" = not-found ] && return 0
  [ "$(systemctl show -p Description --value -- "$1.service" 2>/dev/null)" = "paqet tester $1" ]
}
# v0.10.16: the other cores (hostops.TesterCores): binary name and config
# extension per core; the start below has their fixed argument lists.
pqcorebin() { # pqcorebin CORE: binary name (fails for an unknown core)
  case $1 in
  paqet) echo paqet ;; gost2 | gost3) echo gost ;; waterwall) echo Waterwall ;; backpack) echo backpack ;;
  rakhsh) echo rakhsh ;; wattun) echo wattun ;; ctunnel) echo ctunnel-engine ;; rathole) echo rathole ;;
  *) return 1 ;;
  esac
}
pqext() { # pqext CORE: config extension
  case $1 in
  gost2 | waterwall) echo json ;; backpack | rakhsh | rathole) echo toml ;; wattun) echo yml ;; ctunnel) echo env ;; *) echo yaml ;;
  esac
}
pqbin() { # pqbin VER [CORE]: the installed core binary of VER
  printf '%s' "$1" | grep -Eqx '[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,4}' || return 1
  pc=${2:-paqet}
  if [ "$pc" != paqet ]; then
    pb=$(pqcorebin "$pc") || return 1
    for x in "$R/opt/paqet/cores/$pc/v$1/$pb" "$R/opt/paqet/cores/$pc/$1/$pb"; do
      if [ -f "$x" ] && [ -x "$x" ]; then
        printf '%s' "$x"
        return 0
      fi
    done
    case $pc in
    gost2 | gost3)
      for x in "$R/usr/local/bin/gost" "$R/usr/bin/gost"; do
        if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" -V 2>/dev/null | awk '{print $2}' | sed 's/^v//')" = "$1" ]; then
          case "$pc:$1" in gost2:2.* | gost3:3.*) printf '%s' "$x"; return 0 ;; esac
        fi
      done ;;
    waterwall)
      for x in "$R/usr/local/bin/Waterwall" "$R/usr/local/bin/waterwall" "$R/usr/bin/waterwall" "$R/opt/waterwall/Waterwall"; do
        if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" --version 2>/dev/null | sed -n 's/.*Waterwall version v\?\([0-9][0-9.]*\).*/\1/p' | head -n1)" = "$1" ]; then
          printf '%s' "$x"; return 0
        fi
      done ;;
    backpack)
      for x in "$R/usr/local/bin/backpack" "$R/usr/bin/backpack"; do
        if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" -v 2>/dev/null | sed -n 's/^v\?\([0-9][0-9.]*\)[[:space:]]*$/\1/p' | head -n1)" = "$1" ]; then
          printf '%s' "$x"; return 0
        fi
      done ;;
    rakhsh)
      for x in "$R/usr/local/bin/rakhsh" "$R/usr/bin/rakhsh"; do
        if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" --version 2>/dev/null | sed -n 's/.*rakhsh v\?\([0-9][0-9.]*\).*/\1/p' | head -n1)" = "$1" ]; then
          printf '%s' "$x"; return 0
        fi
      done ;;
    wattun)
      for x in "$R/usr/local/bin/wattun" "$R/usr/bin/wattun"; do
        if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" -version 2>/dev/null | sed -n 's/.*wattun v\?\([0-9][0-9.]*\).*/\1/p' | head -n1)" = "$1" ]; then
          printf '%s' "$x"; return 0
        fi
      done ;;
    ctunnel)
      for x in "$R/usr/local/bin/ctunnel-engine" "$R/usr/bin/ctunnel-engine"; do
        if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" -version 2>/dev/null | sed -n 's/.*ctunnel-engine v\?\([0-9][0-9.]*\).*/\1/p' | head -n1)" = "$1" ]; then
          printf '%s' "$x"; return 0
        fi
      done ;;
    rathole)
      for x in "$R/usr/local/bin/rathole" "$R/usr/bin/rathole"; do
        if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" --version 2>/dev/null | sed -n 's/.*Build Version:[[:space:]]*v\?\([0-9][0-9.]*\).*/\1/p' | head -n1)" = "$1" ]; then
          printf '%s' "$x"; return 0
        fi
      done ;;
    esac
    return 1
  fi
  for x in "$R/usr/local/bin/paqet-$1" "$R/opt/paqet/cores/paqet/$1/paqet" "$R/opt/paqet/cores/paqet/v$1/paqet"; do
    if [ -f "$x" ] && [ -x "$x" ]; then
      printf '%s' "$x"
      return 0
    fi
  done
  for x in "$R/usr/local/bin/paqet" "$R/usr/bin/paqet" "$R/opt/paqet/paqet"; do
    if [ -f "$x" ] && [ -x "$x" ] && [ "$(timeout 3 "$x" version 2>/dev/null | sed -n 's/^[[:space:]]*Version[[:space:]]*:[[:space:]]*v\?\([0-9][0-9.]*\).*/\1/p' | head -n1)" = "$1" ]; then
      printf '%s' "$x"
      return 0
    fi
  done
  return 1
}
pqstop() { # pqstop NAME: stop the tester's unit, forget a failed state, drop its config copy
  pqown "$1" || return 1
  systemctl stop -- "$1.service" >/dev/null 2>&1 || true
  systemctl reset-failed -- "$1.service" >/dev/null 2>&1 || true
  rm -f -- "$PQRUN/$1.yaml" "$PQRUN/$1.json" "$PQRUN/$1.toml" "$PQRUN/$1.yml" "$PQRUN/$1.env"
}
pqstats() { # pqstats: drop stats files older tester units left in the tunnel user's dir (v0.10.3)
  for x in "$R"/var/lib/paqet/pqtest-*.stats.json; do
    if [ -f "$x" ] && [ ! -L "$x" ] && pqname "$(basename "$x" .stats.json)"; then rm -f -- "$x"; fi
  done
}
pqfw() { # pqfw [NAME]: delete every live rule tagged paqet-autofw-pqtest-* (or exactly paqet-autofw-NAME); prints the count
  pn=0
  for ipt in iptables ip6tables; do
    command -v "$ipt-save" >/dev/null 2>&1 || continue
    tb=""
    for l in $("$ipt-save" 2>/dev/null | sed -n 's/^\*\([a-z]*\)$/T:\1/p; s/^-A \(.*paqet-autofw-pqtest-.*\)$/R:\1/p' | tr ' ' '\001'); do
      l=$(printf '%s' "$l" | tr '\001' ' ')
      case $l in
      T:*) tb=${l#T:} ;;
      R:*)
        r=${l#R:}
        case $r in *[!A-Za-z0-9\ ./:_,!-]*) continue ;; esac
        printf '%s' "$r" | grep -Eq -- "--comment paqet-autofw-${1:-$PQRE}( |\$)" || continue
        # shellcheck disable=SC2086 # a validated rule: plain words only
        if [ -n "$tb" ] && $ipt -w -t "$tb" -D $r 2>/dev/null; then pn=$((pn + 1)); fi ;;
      esac
    done
  done
  echo "$pn"
}
pqfwleft() { # pqfwleft NAME: live rules still tagged exactly paqet-autofw-NAME (v0.10.5 cleanup check)
  pc=0
  for ipt in iptables ip6tables; do
    command -v "$ipt-save" >/dev/null 2>&1 || continue
    k=$("$ipt-save" 2>/dev/null | grep -Ec -- "--comment \"?paqet-autofw-$1( |\"|\$)" || true)
    pc=$((pc + ${k:-0}))
  done
  echo "$pc"
}
PQGO=0
if [ -z "$R" ] || [ "${PAQET_HELPER_PQT_TEST:-}" = 1 ]; then PQGO=1; fi
if [ "$PQGO" = 1 ] && [ -n "$(lid "$OPS")" ]; then
  for q in "$OPS"/pqt.*.req; do
    [ -f "$q" ] && [ ! -L "$q" ] || continue
    b=$(basename "$q" .req)
    n=${b#pqt.}
    rq "$q"
    op=$(kv op)
    if [ "$n" = all ] && [ "$op" = sweep ]; then
      c=0
      for u in $(systemctl list-units --all --plain --no-legend --no-pager 'pqtest-*' 2>/dev/null | sed -n 's/^\(pqtest-[a-z0-9-]*\)\.service .*/\1/p'); do
        pqname "$u" || continue
        pqstop "$u" || continue
        c=$((c + 1))
      done
      for x in "$PQRUN"/pqtest-*; do if [ -f "$x" ] && [ ! -L "$x" ] && pqname "$(basename "${x%.*}")"; then rm -f -- "$x"; fi; done
      pqstats
      for k in "$OPS"/fwc.pqtest-*.keep "$OPS"/fwc.pqtest-*.st; do
        [ -f "$k" ] || continue
        x=${k##*/}
        x=${x#fwc.}
        if pqname "${x%.*}"; then in_stage "$OPS" rm -f -- "../${k##*/}" || true; fi
      done
      msg="ok: sweep $c units $(pqfw) rules $(now)"
    elif ! pqname "$n" || [ "$(kv name)" != "$n" ]; then
      msg="rejected: not a tester name $(now)"
    elif [ "$op" = stop ]; then
      if pqstop "$n"; then msg="ok: stop $n $(now)"; else msg="rejected: $n was not started by the tester $(now)"; fi
    elif [ "$op" = fwcheck ]; then
      # v0.10.5: after a cleanup, remove what is still tagged for NAME and report what is left
      fr1=$(pqfw "$n")
      msg="ok: fwcheck removed $fr1 left $(pqfwleft "$n") $(now)"
    elif [ "$op" = start ]; then
      src=$OPS/$b.data
      pcr=$(kv core)
      [ -n "$pcr" ] || pcr=paqet
      bin=""
      if pqcorebin "$pcr" >/dev/null; then bin=$(pqbin "$(kv ver)" "$pcr") || bin=""; fi
      px=$(pqext "$pcr")
      if ! pqcorebin "$pcr" >/dev/null; then
        msg="rejected: unknown core $(now)"
      elif [ -z "$bin" ]; then
        msg="rejected: core $(kv ver) is not installed $(now)"
      elif ! getent passwd "$PQU" >/dev/null 2>&1; then
        msg="rejected: no tunnel user $PQU $(now)"
      elif [ ! -f "$src" ] || [ -L "$src" ]; then
        msg="rejected: config missing $(now)"
      elif asg head -c 1048577 -- "$src" 2>/dev/null | grep -Eiq 'license'; then
        msg="rejected: a temporary config never carries hidden keys $(now)"
      elif ! pqstop "$n"; then
        msg="rejected: $n exists and was not started by the tester $(now)"
      else
        if [ -L "$PQRUN" ] || { [ -e "$PQRUN" ] && [ ! -d "$PQRUN" ]; }; then rm -f -- "$PQRUN"; fi
        mkdir -p -- "$PQRUN" && { chown -h "0:$PQU" "$PQRUN" 2>/dev/null || [ "$ME" != 0 ]; } && chmod 0750 "$PQRUN"
        # v0.10.16: fixed argument lists per core; the other cores get the
        # unit's own runtime dir as working dir and HOME
        # (C-Tunnel keeps state under /run/ctunnel: a private empty one)
        cf=$PQRUN/$n.$px
        a1=run a2=-c a3=$cf pqx="" pqt=""
        case $pcr in
        gost2 | gost3) a1=-C a2=$cf a3="" ;;
        waterwall) a1="--config:$cf" a2="" a3="" ;;
        backpack) a1=-c a2=$cf a3="" ;;
        wattun | ctunnel) a1=-config a2=$cf a3="" ;;
        rathole) a1=$cf a2="" a3="" ;;
        esac
        [ "$pcr" = paqet ] || pqx=1
        [ "$pcr" != ctunnel ] || pqt=1
        if ! in_stage "$PQRUN" st_copy "$src" "$n.$px" 1048576 "$ME:$PQU"; then
          msg="failed: config copy $(now)"
        elif systemd-run --unit="$n" --collect --quiet --description="paqet tester $n" \
          --uid="$PQU" --gid="$PQU" \
          --property=MemoryMax=256M --property=CPUWeight=10 --property=IOWeight=10 --property=Nice=19 \
          --property=IOSchedulingClass=idle --property=CPUSchedulingPolicy=batch \
          --property="AmbientCapabilities=CAP_NET_RAW CAP_NET_ADMIN CAP_NET_BIND_SERVICE" \
          --property="CapabilityBoundingSet=CAP_NET_RAW CAP_NET_ADMIN CAP_NET_BIND_SERVICE" \
          --property=NoNewPrivileges=yes --property=PrivateTmp=yes --property=RuntimeMaxSec=3600 \
          ${pqx:+--property=RuntimeDirectory=$n --property=WorkingDirectory=/run/$n --setenv=HOME=/run/$n} \
          ${pqt:+--property=TemporaryFileSystem=/run/ctunnel:mode=1777} \
          -- "$bin" "$a1" ${a2:+"$a2"} ${a3:+"$a3"} >/dev/null 2>&1; then
          msg="ok: start $n $bin $(now)"
        else
          pqstop "$n"
          msg="failed: start $n $(now)"
        fi
      fi
    else
      msg="rejected: op $(now)"
    fi
    res "$OPS" "$b.res" "$msg"
    rm -f -- "$q" "$OPS/$b.data"
  done
fi
# v0.7.22 firewall page. Every run writes a snapshot of the live rules
# (.ops/fwx.live): paqet-* rules in raw/mangle PREROUTING|OUTPUT and filter
# INPUT in full, every other rule only counted, chain policies and the
# ports that must stay reachable. .ops/fwx.req removes unmanaged paqet-*
# rules (never a rule a panel keep file owns, never an ACCEPT for a
# protected port, never another rule); the removal waits for .ops/fwx.ok.req
# with the same id until its deadline, else the rules are put back at
# their old position. Nothing is added; nat, FORWARD, docker and other
# chains are never touched. rules.v4 is written only after a confirmation.
fxline() { # fxline RULE: strict shape (no quotes or shell characters, one paqet-* comment)
  printf '%s' "$1" | grep -Eqx -- '-A (PREROUTING|OUTPUT|INPUT) [-A-Za-z0-9 .:/_,!]{1,400}' || return 1
  [ "$(printf '%s' "$1" | grep -o -- '--comment' | wc -l)" = 1 ] || return 1
  printf '%s' "$1" | grep -Eq -- '--comment paqet-[A-Za-z0-9:/_.-]{1,64}( |$)' &&
    printf '%s' "$1" | grep -Eq -- ' -j (NOTRACK|DROP|ACCEPT)$'
}
# v0.7.24: editable scope = raw PREROUTING/OUTPUT NOTRACK, mangle OUTPUT
# DROP, filter INPUT and OUTPUT ACCEPT or DROP, for IPv4 and IPv6.
fxok() { # fxok TABLE RULE: chain and target allowed for this table
  c=${2#-A }
  c=${c%% *}
  fxchain "$1" "$c" && fxline "$2" || return 1
  case $1:$c:$2 in
  raw:*" -j NOTRACK" | mangle:OUTPUT:*" -j DROP" | filter:*" -j ACCEPT" | filter:*" -j DROP") return 0 ;;
  esac
  return 1
}
fxtag() { printf '%s' "$1" | sed -n 's/.*--comment \(paqet-[A-Za-z0-9:\/_.-]*\).*/\1/p'; }
fxchain() {
  case $1:$2 in raw:PREROUTING | raw:OUTPUT | mangle:OUTPUT | filter:INPUT | filter:OUTPUT) return 0 ;; esac
  return 1
}
fxipt() { if [ "$1" = 6 ]; then echo ip6tables; else echo iptables; fi; }
fxmanaged() { # fxmanaged TAG: true when a panel keep file owns rules with this tag
  case $1 in
  paqet-autofw-*) x=${1#paqet-autofw-}; valid "$x" && [ -f "$OPS/fwc.$x.keep" ] ;;
  paqet-panel:*/*)
    x=${1#paqet-panel:}
    case ${x%%/*} in gost2 | gost3 | backpack | rathole | wattun | rakhsh | ctunnel | waterwall) valid "${x#*/}" && [ -f "$OPS/fw.${x%%/*}~${x#*/}.keep" ] ;; *) false ;; esac ;;
  paqet-panel:*) x=${1#paqet-panel:}; valid "$x" && [ -f "$OPS/fw.$x.keep" ] ;;
  paqet-*) x=${1#paqet-}; valid "$x" && [ -f "$OPS/fwc.$x.keep" ] ;;
  *) false ;;
  esac
}
fxport() { printf '%s' "$1" | sed -n 's/.* --dport \([0-9]*\).*/\1/p'; }
fxports() { # fxports RULE: every --sport/--dport value (N or N:M), one per line
  printf '%s\n' "$1" | grep -oE -- '--(sport|dport) [0-9]{1,5}(:[0-9]{1,5})?' | sed 's/^--[a-z]* //'
}
# fxguard TABLE RULE PROT: why an added rule could cut access (empty = fine).
# ACCEPT never cuts access. DROP/NOTRACK need a port (or are ICMP) and may
# not touch a protected port (SSH, agents, panel, proxies).
fxguard() {
  case $2 in *" -j ACCEPT") return 0 ;; esac
  ps=$(fxports "$2")
  if [ -z "$ps" ]; then
    case $2 in *" -p icmp "* | *" -p ipv6-icmp "*) return 0 ;; esac
    echo "a DROP/NOTRACK rule needs a port (or ICMP): $2"
    return 0
  fi
  for r in $ps; do
    lo=${r%%:*}
    hi=${r#*:}
    for p in $3; do
      if [ "$p" -ge "$lo" ] && [ "$p" -le "$hi" ]; then
        echo "touches protected port $p (SSH, node agent, panel, proxies): $2"
        return 0
      fi
    done
  done
}
# v0.7.46: rules of the paqet core's own deploy scripts (secondary-instance route
# paqet-fr-*, paqet-pck/kcp/icmp, firewall_guard paqet-guard*) are read-only
# here: never removed, replaced or reused as a new tag. v0.10.12 (N14): the
# same rule for paqet-fr6-* (paqet-fr<digits>-*), as hostops.CoreTag.
fxcoretag() {
  case $1 in paqet-pck | paqet-kcp | paqet-icmp | paqet-fr-* | paqet-guard*) return 0 ;; esac
  printf '%s' "$1" | grep -Eq '^paqet-fr[0-9]+-' && return 0
  return 1
}
fxtagok() { # a tag for a new rule: paqet-NAME, not a tunnel-kept, reserved or core-owned tag
  printf '%s' "$1" | grep -Eqx 'paqet-[a-z0-9][a-z0-9-]{0,40}' || return 1
  case $1 in paqet-autofw-* | paqet-panel*) return 1 ;; esac
  fxcoretag "$1" && return 1
  ! fxmanaged "$1"
}
fxdump() {
  echo "time $(now)"
  echo "cap edit2"
  for fam in 4 6; do
    ipt=$(fxipt "$fam")
    command -v "$ipt" >/dev/null || continue
    for tb in raw mangle nat filter security; do
      "$ipt" -w -t "$tb" -S 2>/dev/null | tr -d '\r' | head -n 3000 | while IFS= read -r l; do
        case $l in
        "-P "* | "-N "* | "-A "*) printf 'F %s %s %s\n' "$fam" "$tb" "$l" ;;
        esac
        case $l in
        "-P "*)
          set -f
          # shellcheck disable=SC2086 # -P CHAIN POLICY
          set -- $l
          set +f
          if [ "$fam" = 4 ] && fxchain "$tb" "$2"; then echo "P $tb $2 $3"; fi ;;
        "-A "*)
          ch=${l#-A }
          ch=${ch%% *}
          if fxok "$tb" "$l"; then
            if fxmanaged "$(fxtag "$l")"; then m=managed; else m=free; fi
            echo "E $fam $tb $m $l"
            if [ "$fam" = 4 ]; then echo "R $tb $m $l"; fi
          elif [ "$fam" = 4 ] && fxchain "$tb" "$ch"; then echo "O $tb $ch"; fi ;;
        esac
      done
    done
  done
  fxprot | sed 's/^/S /'
  if [ -f "$OPS/fwx.undo" ]; then sed -n 's/^id=/U id /p; s/^deadline=/U deadline /p' "$OPS/fwx.undo"; fi
}
fxrun() { # fxrun FAM TABLE OP RULE-WITHOUT-"-A " [POS]: one iptables call on a validated rule
  set -f
  x=$(fxipt "$1")
  # shellcheck disable=SC2086 # the rule passed fxline (no quotes, no shell characters)
  if [ -n "${5:-}" ]; then
    "$x" -w -t "$2" "$3" ${4%% *} "$5" ${4#* }
  else
    "$x" -w -t "$2" "$3" $4
  fi
  r=$?
  set +f
  return $r
}
fxsplit() { # fxsplit "F|T|REST": sets FF FT FR (an old "T|REST" line is IPv4)
  case $1 in
  4\|* | 6\|*) FF=${1%%|*}; x=${1#*|} ;;
  *) FF=4; x=$1 ;;
  esac
  FT=${x%%|*}
  FR=${x#*|}
}
fxrestore() { # undo: delete added rules, put removed rules back (reverse order, old position)
  u=$OPS/fwx.undo
  [ -f "$u" ] && [ ! -L "$u" ] && [ "$(stat -c %u -- "$u")" = "$ME" ] || { rm -f -- "$u"; return 1; }
  prot=$(fxprot)
  sed -n 's/^added=//p' "$u" | tac | while IFS= read -r x; do
    fxsplit "$x"
    fxok "$FT" "$FR" && fxtagok "$(fxtag "$FR")" || continue
    fxrun "$FF" "$FT" -C "${FR#-A }" 2>/dev/null || continue
    fxrun "$FF" "$FT" -D "${FR#-A }"
  done
  sed -n 's/^rule=//p' "$u" | tac | while IFS= read -r x; do
    fxsplit "$x"
    pos=${FR%%|*}
    l=${FR#*|}
    ch=${l#-A }
    ch=${ch%% *}
    fxok "$FT" "$l" && printf '%s' "$pos" | grep -Eqx '[1-9][0-9]{0,3}' || continue
    # never (re)adds a DROP/NOTRACK on a protected port (such rules are not removable either)
    [ -z "$(fxguard "$FT" "$l" "$prot")" ] || continue
    fxrun "$FF" "$FT" -C "${l#-A }" 2>/dev/null && continue
    n=$("$(fxipt "$FF")" -w -t "$FT" -S "$ch" 2>/dev/null | grep -c '^-A ')
    if [ "$pos" -le $((n + 1)) ]; then fxrun "$FF" "$FT" -I "${l#-A }" "$pos"; else fxrun "$FF" "$FT" -A "${l#-A }"; fi
  done
  rm -f -- "$u"
}
fxsave6() { # after a confirmed IPv6 change: rules.v6, only where it is already used
  d=$R/etc/iptables
  [ -f "$d/rules.v6" ] && [ ! -L "$d/rules.v6" ] && command -v ip6tables-save >/dev/null || return 0
  ip6tables-save >"$d/.rules.v6.paqet-tmp" && mv -f -- "$d/.rules.v6.paqet-tmp" "$d/rules.v6" || rm -f -- "$d/.rules.v6.paqet-tmp"
}
FXRUN=0
if [ -z "$R" ] || [ "${PAQET_HELPER_FWX_TEST:-}" = 1 ]; then FXRUN=1; fi
if [ "$FXRUN" = 1 ] && [ -n "$(lid "$OPS")" ] && command -v iptables >/dev/null; then
  u=$OPS/fwx.undo
  uid=""
  if [ -f "$u" ]; then uid=$(sed -n 's/^id=//p' "$u" | head -n1); fi
  for q in "$OPS/fwx.ok.req" "$OPS/fwx.cancel.req"; do
    [ -f "$q" ] && [ ! -L "$q" ] || continue
    rq "$q"
    id=$(kv id)
    if [ -n "$uid" ] && [ "$id" = "$uid" ]; then
      case $q in
      *.ok.req)
        six=0
        if grep -Eq '^(rule|added)=6\|' "$u"; then six=1; fi
        rm -f -- "$u"
        # persist only where rules.v4 / rules.v6 are already used
        if [ -f "$R/etc/iptables/rules.v4" ]; then FCCH=1; fi
        if [ "$six" = 1 ]; then fxsave6; fi
        msg="ok: confirmed $id $(now)" ;;
      *) fxrestore; msg="ok: cancelled $id, rules put back $(now)" ;;
      esac
      uid=""
    else msg="rejected: no pending change $id $(now)"; fi
    res "$OPS" fwx.res "$msg"
    rm -f -- "$q"
  done
  if [ -n "$uid" ]; then
    dl=$(sed -n 's/^deadline=//p' "$u" | head -n1)
    if ! printf '%s' "$dl" | grep -Eqx '[0-9]{1,12}' || [ "$(date +%s)" -ge "$dl" ]; then
      fxrestore
      res "$OPS" fwx.res "rolled back: $uid was not confirmed in time, rules put back $(now)"
      uid=""
    fi
  fi
  q=$OPS/fwx.req
  if [ -f "$q" ] && [ ! -L "$q" ]; then
    rq "$q"
    id=$(kv id)
    ttl=$(kv ttl)
    printf '%s' "$ttl" | grep -Eqx '[0-9]{3}' && [ "$ttl" -ge 120 ] && [ "$ttl" -le 600 ] || ttl=180
    dels=$(printf '%s\n' "$REQ" | sed -n 's/^del=//p' | head -n 9)
    adds=$(printf '%s\n' "$REQ" | sed -n 's/^add=//p' | head -n 9)
    prot=$(fxprot)
    nops=$(printf '%s\n%s\n' "$dels" "$adds" | grep -c .)
    bad=""
    if [ -n "$uid" ]; then bad="another change is waiting for confirmation"
    elif ! printf '%s' "$id" | grep -Eqx '[0-9a-f]{16}'; then bad="bad id"
    elif [ "$nops" -lt 1 ] || [ "$nops" -gt 8 ]; then bad="1-8 rules per change"
    else
      bad=$(printf '%s\n' "$dels" | while IFS= read -r d; do
        [ -n "$d" ] || continue
        fxsplit "$d"
        l=$FR
        if ! fxok "$FT" "$l"; then echo "not an editable paqet-* rule: $l"; break; fi
        if fxmanaged "$(fxtag "$l")"; then echo "managed by a tunnel (use its firewall card): $l"; break; fi
        if fxcoretag "$(fxtag "$l")"; then echo "owned by the paqet core (read-only in the panel): $l"; break; fi
        case $l in *" -j ACCEPT")
          p=$(fxport "$l")
          if [ -z "$p" ] || printf '%s\n' "$prot" | grep -qx "$p"; then echo "protected or unknown port: $l"; break; fi ;;
        esac
        g=$(fxguard "$FT" "$l" "$prot")
        if [ -n "$g" ]; then echo "change by hand, $g"; break; fi
        fxrun "$FF" "$FT" -C "${l#-A }" 2>/dev/null || { echo "rule not present: $l"; break; }
      done)
      if [ -z "$bad" ]; then
        bad=$(printf '%s\n' "$adds" | while IFS= read -r d; do
          [ -n "$d" ] || continue
          fxsplit "$d"
          pos=${FR%%|*}
          l=${FR#*|}
          printf '%s' "$pos" | grep -Eqx '[0-9]{1,4}' || { echo "bad position: $d"; break; }
          if ! fxok "$FT" "$l"; then echo "not an allowed rule (raw NOTRACK, mangle OUTPUT DROP, filter INPUT/OUTPUT ACCEPT or DROP, one paqet-* comment): $l"; break; fi
          if ! fxtagok "$(fxtag "$l")"; then echo "use a tag paqet-NAME that no tunnel keeps: $l"; break; fi
          g=$(fxguard "$FT" "$l" "$prot")
          if [ -n "$g" ]; then echo "$g"; break; fi
          if fxrun "$FF" "$FT" -C "${l#-A }" 2>/dev/null; then
            # present already: fine only when the same change removes it
            printf '%s\n' "$dels" | grep -Fxq -- "$FF|$FT|$l" || { echo "rule already present: $l"; break; }
          fi
        done)
      fi
    fi
    if [ -n "$bad" ]; then msg="rejected: $bad $(now)"
    else
      dl=$(($(date +%s) + ttl))
      printf 'id=%s\ndeadline=%s\n' "$id" "$dl" | in_stage "$OPS" st_put fwx.undo 0600 "$ME:0"
      n=0
      a=0
      failed=""
      while IFS= read -r d; do
        [ -n "$d" ] || continue
        fxsplit "$d"
        l=$FR
        ch=${l#-A }
        ch=${ch%% *}
        pos=$("$(fxipt "$FF")" -w -t "$FT" -S "$ch" 2>/dev/null | grep '^-A ' | grep -Fxn -- "$l" | head -n1 | cut -d: -f1)
        [ -n "$pos" ] || pos=1
        { cat -- "$u" && printf 'rule=%s|%s|%s|%s\n' "$FF" "$FT" "$pos" "$l"; } | in_stage "$OPS" st_put fwx.undo 0600 "$ME:0"
        if fxrun "$FF" "$FT" -D "${l#-A }"; then n=$((n + 1)); else failed="remove $l"; break; fi
      done <<EOF
$dels
EOF
      if [ -z "$failed" ]; then
        while IFS= read -r d; do
          [ -n "$d" ] || continue
          fxsplit "$d"
          pos=${FR%%|*}
          l=${FR#*|}
          ch=${l#-A }
          ch=${ch%% *}
          { cat -- "$u" && printf 'added=%s|%s|%s\n' "$FF" "$FT" "$l"; } | in_stage "$OPS" st_put fwx.undo 0600 "$ME:0"
          cnt=$("$(fxipt "$FF")" -w -t "$FT" -S "$ch" 2>/dev/null | grep -c '^-A ')
          if [ "$pos" -ge 1 ] && [ "$pos" -le $((cnt + 1)) ]; then fxrun "$FF" "$FT" -I "${l#-A }" "$pos"; else fxrun "$FF" "$FT" -A "${l#-A }"; fi || { failed="add $l"; break; }
          a=$((a + 1))
        done <<EOF
$adds
EOF
      fi
      if [ -n "$failed" ]; then
        fxrestore
        msg="failed: could not $failed; nothing changed $(now)"
      else msg="pending: $id removed $n added $a, confirm before $dl $(now)"; fi
    fi
    res "$OPS" fwx.res "$msg"
    rm -f -- "$q"
  fi
  fxdump | in_stage "$OPS" st_put fwx.live 0640 "$ME:$G"
  fcsave
fi
# v0.7.23 tunnel map: every run also writes the host's listening sockets
# with the owning process and systemd unit (.ops/listen.live), so the panel
# can tell a port held by another program (xray, nginx, ...) from the
# tunnel's own socket. Read-only: ss and /proc/PID/cgroup.
lsunit() { sed -n 's#^0::.*/\([A-Za-z0-9@._:-]*\.\(service\|scope\)\)$#\1#p' "/proc/$1/cgroup" 2>/dev/null | head -n1; }
lsdump() {
  echo "time $(now)"
  ss -ltnupH 2>/dev/null | head -n 4000 | awk '{
    loc = $5; port = loc; sub(/.*:/, "", port); addr = substr(loc, 1, length(loc) - length(port) - 1)
    sub(/%.*/, "", addr); gsub(/[^0-9A-Za-z.:*\[\]]/, "", addr)
    name = "-"; pid = "-"
    if (match($0, /users:\(\("[^"]*",pid=[0-9]+/)) {
      u = substr($0, RSTART + 9, RLENGTH - 9); name = u; sub(/".*/, "", name); pid = u; sub(/.*pid=/, "", pid)
      gsub(/[^A-Za-z0-9._-]/, "_", name); name = substr(name, 1, 32)
    }
    if (port ~ /^[0-9]+$/ && ($1 == "tcp" || $1 == "udp")) print $1, (addr == "" ? "*" : addr), port, name, pid
  }' | while read -r pr ad po na pi; do
    un=-
    case $pi in '' | *[!0-9]*) ;; *)
      un=$(lsunit "$pi")
      [ -n "$un" ] || un=- ;;
    esac
    echo "L $pr $ad $po $na $pi $un"
  done
}
if [ "$FXRUN" = 1 ] && [ -n "$(lid "$OPS")" ] && command -v ss >/dev/null; then
  lsdump | in_stage "$OPS" st_put listen.live 0640 "$ME:$G"
fi
# v0.7.49: crontab lines that name paqet (e.g. another tool's periodic
# tunnel restart), from the user crontabs the panel cannot read itself.
# Only lines containing "paqet" are copied, never the rest of a crontab.
if [ "$FXRUN" = 1 ] && [ -n "$(lid "$OPS")" ]; then
  for cf in "$R"/var/spool/cron/crontabs/* "$R"/var/spool/cron/*; do
    [ -f "$cf" ] && [ ! -L "$cf" ] || continue
    grep -v '^[[:space:]]*#' -- "$cf" 2>/dev/null | grep -i 'paqet' | head -n 50 | sed "s|^|$(basename "$cf"): |" | cut -c1-400
  done | in_stage "$OPS" st_put cron.live 0640 "$ME:$G" || true
fi
# v0.7.25 full-release install requested from the panel / node agent
# (.ops/release.req: id, role, tag, sums). The release was checked by the
# panel/agent and is copied here (read with the panel user's rights, regular
# files with known names only) into a root-only directory, checked again
# (SHA256SUMS hash from the request, every file, version stamp, role of this
# host) and installed by paqet-release-job in its own transient systemd unit,
# so a closed browser or the restarting panel cannot stop it half-way.
RW=$R/var/lib/paqet-release
RJ=$R/usr/local/libexec/paqet-release-job
RLRUN=0
if [ -z "$R" ] || [ "${PAQET_HELPER_REL_TEST:-}" = 1 ]; then RLRUN=1; fi
rlarch() { # this host's release suffix (same mapping as detect_arch in install.sh)
  case $(uname -m) in
    x86_64 | amd64) echo amd64 ;;
    aarch64 | arm64) echo arm64 ;;
    armv7l | armv7 | armhf) echo armv7 ;;
    i386 | i486 | i586 | i686 | x86) echo 386 ;;
    riscv64) echo riscv64 ;;
  esac
}
rlbusy() { # a job is running (its state says so and it is younger than 45 min)
  for st in "$RW"/*/state; do
    [ -f "$st" ] || continue
    if grep -qx 'status=running' "$st" && [ -n "$(find "$st" -mmin -45 2>/dev/null)" ]; then return 0; fi
  done
  return 1
}
rlcopy() { # rlcopy SRC DST: known regular files only, read as the panel user
  n=0
  for f in "$1"/* "$1"/.[!.]*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    b=${f##*/}
    printf '%s' "$b" | grep -Eqx 'paqet-(panel|node|caddy)-linux-(amd64|arm64|armv7|386|riscv64)|install\.sh|uninstall\.sh|update-guard\.sh|CHANGELOG\.md|SHA256SUMS|SHA256SUMS\.sig' || { echo "unexpected file $b"; return 1; }
    [ -f "$f" ] && [ ! -L "$f" ] || { echo "$b is not a regular file"; return 1; }
    n=$((n + 1))
    [ "$n" -le 24 ] || { echo "too many files"; return 1; }
    asg head -c 167772161 -- "$f" >"$2/$b" || { echo "cannot read $b"; return 1; }
    [ "$(stat -c %s "$2/$b")" -le 167772160 ] || { echo "$b too large"; return 1; }
  done
  [ "$n" -gt 0 ] || { echo "empty release"; return 1; }
}
rlcheck() { # rlcheck DIR ROLE TAG SUMS: prints the reason when bad
  a=$(rlarch)
  [ -n "$a" ] || { echo "unsupported architecture"; return 1; }
  [ "$(sha256sum "$1/SHA256SUMS" 2>/dev/null | cut -c1-64)" = "$4" ] || { echo "SHA256SUMS is not the one the panel checked"; return 1; }
  for f in "paqet-panel-linux-$a" "paqet-node-linux-$a" "paqet-caddy-linux-$a" install.sh uninstall.sh update-guard.sh; do
    grep -Eq "^[0-9a-f]{64}  \*?$f\$" "$1/SHA256SUMS" || { echo "not a full release for $a (no $f)"; return 1; }
  done
  (cd "$1" && sha256sum -c --quiet SHA256SUMS >/dev/null 2>&1) || { echo "files do not match SHA256SUMS"; return 1; }
  grep -q 'Usage: install.sh panel|node' "$1/install.sh" || { echo "install.sh is not the paqet-panel installer"; return 1; }
  grep -qaF "paqet-version:$3;" "$1/paqet-$2-linux-$a" || { echo "paqet-$2 is not the $3 release build"; return 1; }
}
if [ "$RLRUN" = 1 ] && [ -n "$(lid "$OPS")" ]; then
  q=$OPS/release.req
  if [ -f "$q" ] && [ ! -L "$q" ]; then
    rq "$q"
    id=$(kv id); role=$(kv role); tag=$(kv tag); sums=$(kv sums)
    bad=""
    if ! printf '%s' "$id" | grep -Eqx '[0-9a-f]{16}'; then bad="bad id"
    elif ! printf '%s' "$tag" | grep -Eqx 'v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?'; then bad="bad tag"
    elif ! printf '%s' "$sums" | grep -Eqx '[0-9a-f]{64}'; then bad="bad sums"
    elif [ "$role" != panel ] && [ "$role" != node ]; then bad="bad role"
    elif [ ! -x "$R/opt/paqet-$role/bin/paqet-$role" ]; then bad="paqet-$role is not installed on this host (only updates are done here)"
    elif [ "$role" = node ] && [ -x "$R/opt/paqet-panel/bin/paqet-panel" ]; then bad="this host runs the panel; a node agent is never installed here"
    elif rlbusy; then bad="another release install is running"
    elif [ ! -f "$RJ" ]; then bad="the release job is missing (re-run install.sh by hand once)"
    fi
    src=$R/var/lib/paqet-$role/release-stage/$id/paqet-release-$tag
    if [ -z "$bad" ]; then
      # the stage must be a real directory at exactly that path (no symlinked component)
      if ! [ -d "$src" ] || [ -L "$src" ] || [ "$(cd -P -- "$src" 2>/dev/null && pwd -P)" != "$(cd -P -- "$R/var/lib/paqet-$role" 2>/dev/null && pwd -P)/release-stage/$id/paqet-release-$tag" ]; then
        bad="staged release not found"
      fi
    fi
    if [ -z "$bad" ]; then
      # parent /var/lib always exists, so -m applies to the one new directory
      # shellcheck disable=SC2174
      [ -d "$RW" ] || mkdir -p -m 0700 "$RW"
      chmod 0700 "$RW"
      J=$RW/$id
      rm -rf -- "$J"
      mkdir -m 0700 "$J" "$J/rel" || bad="cannot create $J"
      [ -n "$bad" ] || bad=$(rlcopy "$src" "$J/rel") || true
      [ -n "$bad" ] || bad=$(rlcheck "$J/rel" "$role" "$tag" "$sums") || true
    fi
    if [ -z "$bad" ]; then
      printf 'id=%s\nrole=%s\nto=%s\n' "$id" "$role" "$tag" >"$J/job.env"
      printf 'id=%s\nrole=%s\nfrom=\nto=%s\nstatus=running\nstep=queued\ntime=%s\nmsg=\n' "$id" "$role" "$tag" "$(now)" >"$J/state"
      if [ -z "$R" ]; then
        if systemd-run --unit="paqet-release-$id" --collect --no-block --quiet \
          --property=Type=oneshot --property=TimeoutStartSec=45min /bin/sh "$RJ" "$id" >/dev/null 2>&1; then
          msg="ok: queued $id $(now)"
        else
          sed -i 's/^status=running$/status=failed/; s/^msg=$/msg=systemd-run failed, nothing was changed/' "$J/state"
          msg="failed: systemd-run $id $(now)"
        fi
      else
        msg="ok: queued $id $(now)"
        PAQET_INSTALL_ROOT=$R sh "$RJ" "$id" >/dev/null 2>&1 || true
      fi
    else
      msg="rejected: $bad $(now)"
    fi
    # the panel's stage is removed with the panel's own rights
    if printf '%s' "$id" | grep -Eqx '[0-9a-f]{16}' && { [ "$role" = panel ] || [ "$role" = node ]; }; then
      asg rm -rf -- "$R/var/lib/paqet-$role/release-stage/$id" 2>/dev/null || true
    fi
    res "$OPS" release.res "$msg"
    rm -f -- "$q"
  fi
  # mirror the newest job's state (and the end of its log) for the panel
  # newest by mtime (v0.7.27: ls -t instead of the non-POSIX test -nt; job
  # dirs are root-owned and named by validated hex ids, so no odd names)
  # shellcheck disable=SC2012
  last=$(ls -t -- "$RW"/*/state 2>/dev/null | head -n 1)
  [ -f "$last" ] || last=""
  if [ -n "$last" ]; then
    { cat -- "$last"; [ -f "${last%/state}/install.log" ] && tail -n 30 -- "${last%/state}/install.log" | sed 's/^/log=/'; } | in_stage "$OPS" st_put release.state 0640 "$ME:$G"
  fi
fi
# Panel listen port change requested from Settings UI (.ops/port.req: id, port).
# Validates strictly numeric port 1..65535, checks port availability, backs up
# panel.yaml, ensures CAP_NET_BIND_SERVICE for ports < 1024, restarts only
# paqet-panel.service, checks /healthz, and rolls back automatically on failure.
PRRUN=0
if [ -z "$R" ] || [ "${PAQET_HELPER_PORT_TEST:-}" = 1 ]; then PRRUN=1; fi
prstate() { # prstate ID STATUS PORT PREV ERR
  printf 'id=%s\nstatus=%s\nport=%s\nprev_port=%s\ntime=%s\nerror=%s\n' "$1" "$2" "$3" "$4" "$(now)" "$5" |
    in_stage "$OPS" st_put port.state 0640 "$ME:$G"
}
if [ "$PRRUN" = 1 ] && [ -n "$(lid "$OPS")" ]; then
  pq=$OPS/port.req
  if [ -f "$pq" ] && [ ! -L "$pq" ]; then
    rq "$pq"
    pid=$(kv id)
    pport=$(kv port)
    rm -f -- "$pq"
    pbad=""
    pcfg=$R/etc/paqet-panel/panel.yaml
    punit=$R/etc/systemd/system/paqet-panel.service
    pprev=""
    phost="0.0.0.0"
    if ! printf '%s' "$pid" | grep -Eqx '[0-9a-f]{16}'; then pbad="bad id"
    elif ! printf '%s' "$pport" | grep -Eqx '[1-9][0-9]{0,4}' || [ "$pport" -gt 65535 ]; then pbad="bad port"
    elif [ ! -f "$pcfg" ] || [ -L "$pcfg" ]; then pbad="panel.yaml not found"
    fi
    if [ -z "$pbad" ]; then
      pcur=$(sed -n 's/^listen:[[:space:]]*["'"'"']\{0,1\}\([^"'"'"'#[:space:]]*\)["'"'"']\{0,1\}.*/\1/p' "$pcfg" | head -n 1)
      case $pcur in
        *:*)
          phost=${pcur%:*}
          pprev=${pcur##*:}
          ;;
        *) pbad="could not parse listen address in panel.yaml" ;;
      esac
    fi
    if [ -z "$pbad" ] && [ "$pport" = "$pprev" ]; then
      pbad="port $pport is already configured"
    fi
    if [ -z "$pbad" ] && [ -z "$R" ] && command -v ss >/dev/null 2>&1; then
      if ss -ltnH 2>/dev/null | awk '{print $4}' | sed 's/.*://' | grep -qx "$pport"; then
        pbad="port $pport is already in use"
      fi
    fi
    if [ -n "$pbad" ]; then
      prstate "${pid:-0000000000000000}" failed "${pport:-0}" "${pprev:-0}" "$pbad"
    else
      prstate "$pid" running "$pport" "$pprev" ""
      pbak=$pcfg.port-bak
      ptmp=$pcfg.port-tmp
      punit_bak=$punit.port-bak
      rm -f -- "$punit_bak"
      if cp -p -- "$pcfg" "$pbak" 2>/dev/null; then
        if [ "$pport" -lt 1024 ] && [ -f "$punit" ] && [ ! -L "$punit" ]; then
          cp -p -- "$punit" "$punit_bak" 2>/dev/null || true
          if ! grep -qx 'AmbientCapabilities=CAP_NET_BIND_SERVICE' "$punit"; then
            sed -i '/^\[Service\]/a AmbientCapabilities=CAP_NET_BIND_SERVICE' "$punit"
          fi
          if grep -qx 'CapabilityBoundingSet=' "$punit"; then
            sed -i 's/^CapabilityBoundingSet=$/CapabilityBoundingSet=CAP_NET_BIND_SERVICE/' "$punit"
          elif grep -Eq '^CapabilityBoundingSet=' "$punit" && ! grep -Eq '^CapabilityBoundingSet=.*\bCAP_NET_BIND_SERVICE\b' "$punit"; then
            sed -i 's/^CapabilityBoundingSet=\(.*\)$/CapabilityBoundingSet=\1 CAP_NET_BIND_SERVICE/' "$punit"
          fi
          [ -n "$R" ] || systemctl daemon-reload >/dev/null 2>&1 || true
        fi
        pnew="$phost:$pport"
        if awk -v nl="$pnew" '
          !done && /^listen:[[:space:]]*/ { print "listen: \"" nl "\""; done=1; next }
          { print }
        ' "$pcfg" >"$ptmp" && chmod 0640 "$ptmp" && { [ -n "$R" ] || chown "root:$G" "$ptmp"; } && mv -f -- "$ptmp" "$pcfg"; then
          if [ -n "$R" ]; then
            rm -f -- "$pbak" "$punit_bak"
            prstate "$pid" "done" "$pport" "$pprev" ""
          else
            systemctl restart paqet-panel.service >/dev/null 2>&1 || true
            pspec=$(panel_health_probe_spec "$pcfg")
            IFS='|' read -r pscheme pprobe_host _pprobe_port pacme <<EOF
$pspec
EOF
            [ -n "$pscheme" ] || pscheme=http
            [ -n "$pprobe_host" ] || pprobe_host=127.0.0.1
            pok=0
            pi=0
            while [ "$pi" -lt 15 ]; do
              if systemctl is-active --quiet paqet-panel.service; then
                if command -v curl >/dev/null 2>&1; then
                  if [ -n "$pacme" ]; then
                    curl -skf --max-time 2 --resolve "$pacme:$pport:$pprobe_host" "https://$pacme:$pport/healthz" >/dev/null 2>&1 && { pok=1; break; }
                  else
                    curl -skf --max-time 2 "$pscheme://$pprobe_host:$pport/healthz" >/dev/null 2>&1 && { pok=1; break; }
                  fi
                elif command -v wget >/dev/null 2>&1; then
                  wget -qO- --no-check-certificate -T 2 "$pscheme://$pprobe_host:$pport/healthz" >/dev/null 2>&1 && { pok=1; break; }
                else
                  pok=1; break
                fi
              fi
              sleep 1
              pi=$((pi + 1))
            done
            if [ "$pok" = 1 ]; then
              rm -f -- "$pbak" "$punit_bak"
              prstate "$pid" "done" "$pport" "$pprev" ""
            else
              mv -f -- "$pbak" "$pcfg" 2>/dev/null || true
              chmod 0640 "$pcfg" 2>/dev/null || true
              chown "root:$G" "$pcfg" 2>/dev/null || true
              if [ -f "$punit_bak" ]; then
                mv -f -- "$punit_bak" "$punit" 2>/dev/null || true
                systemctl daemon-reload >/dev/null 2>&1 || true
              fi
              systemctl restart paqet-panel.service >/dev/null 2>&1 || true
              prstate "$pid" rolled_back "$pport" "$pprev" "panel did not pass health check on port $pport; restored port $pprev"
            fi
          fi
        else
          rm -f -- "$ptmp"
          mv -f -- "$pbak" "$pcfg" 2>/dev/null || true
          if [ -f "$punit_bak" ]; then
            mv -f -- "$punit_bak" "$punit" 2>/dev/null || true
            [ -n "$R" ] || systemctl daemon-reload >/dev/null 2>&1 || true
          fi
          prstate "$pid" failed "$pport" "$pprev" "failed to write panel.yaml"
        fi
      else
        prstate "$pid" failed "$pport" "$pprev" "failed to back up panel.yaml"
      fi
    fi
  fi
fi
# Config writes handed over by the panel/node when the config dir is not
# writable for it (SPOOL/w.<core>.<file>.req [+ .data]). Only plain tunnel
# config names in the three known config dirs; content is copied, never run.
snow() { date -u +%FT%TZ; }
SPOOL=$R/var/lib/paqet-spool
[ -e "$SPOOL" ] || [ -L "$SPOOL" ] || { mkdir -p "$SPOOL" && chgrp -h "$G" "$SPOOL" && chmod 3770 "$SPOOL"; }
sticky "$SPOOL"
# v0.7.49 instance dirs (owner decision 2026-12-05: the dir keeps its
# permissions; the agent reads through this helper). Only read, list and
# replace of an EXISTING file (owner and mode kept); never create, delete,
# chmod or chown anything there.
st_repl() { # st_repl SRC NAME MAX: replace existing ../NAME, same owner and mode
  ln -P -- "../$2" m 2>/dev/null && [ -f m ] && [ ! -L m ] && [ "$(stat -c %h m)" = 2 ] || return 1
  asg head -c "$(($3 + 1))" -- "$1" >f && [ "$(stat -c %s f)" -le "$3" ] &&
    chmod "$(stat -c %a m)" f && chown -h "$(stat -c %u:%g m)" f && mv -fT -- f "../$2"
}
instop() { # instop DIR REQ OP FILE: prints the result line
  [ -n "$(lid "$1")" ] || { echo "rejected: dir"; return; }
  case $3 in
    list)
      [ "$2" = "w.$c.list" ] || { echo "rejected: name"; return; }
      (cd -P -- "$1" && for x in *.yaml; do [ -f "$x" ] && [ ! -L "$x" ] && printf '%s\n' "$x"; done) | in_stage "$SPOOL" st_put "$2.out" 0640 "$G:$G" &&
        echo "ok: listed $(snow)" || echo "failed: list"
      ;;
    dump)
      # v0.7.53: list and read every config in one run (the agent asked
      # per file before: 22 files x one helper run each timed out)
      [ "$2" = "w.$c.dump" ] || { echo "rejected: name"; return; }
      in_stage "$SPOOL" st_dump "$1" "$2.out" && echo "ok: dumped $(snow)" || echo "failed: dump"
      ;;
    read | write)
      printf '%s' "$4" | grep -Eqx '[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}\.yaml' && [ "$2" = "w.$c.$4" ] || { echo "rejected: file name"; return; }
      [ -f "$1/$4" ] && [ ! -L "$1/$4" ] || { echo "rejected: no such file (new files are not created here)"; return; }
      if [ "$3" = read ]; then
        in_stage "$SPOOL" st_view "$1/$4" "$2.out" && echo "ok: read $(snow)" || echo "failed: read"
      else
        src=$SPOOL/$2.data
        [ -f "$src" ] && [ ! -L "$src" ] || { echo "rejected: data"; return; }
        in_stage "$1" st_repl "$src" "$4" 1048576 && echo "ok: wrote $1/$4 $(snow)" || echo "failed: write"
      fi
      ;;
    *) echo "rejected: op" ;;
  esac
}
# kvunit CORE DIR STEM OP FILE UNIT (v0.8.0): BackPack and Rakhsh tunnels
# run as <core>-<name>.service, the projects' own naming. The unit is the
# installed (root's, panel-written) <core>@.service template with the name
# filled in; only such units are written or removed, never one of the
# projects' own (backpack-webui, rakhsh-node, ...) or a foreign one.
kvunit() {
  n=${5%.toml}
  printf '%s' "$5" | grep -Eqx '[a-z0-9][a-z0-9_-]{0,31}\.toml' && [ "$3" = "w.$1.$5" ] && valid "$n" && [ "$6" = "$1-$n.service" ] || { echo "rejected: file name"; return; }
  case $1-$n in backpack-webui | backpack-monitor | backpack-proxy | rakhsh-control | rakhsh-node) echo "rejected: reserved name"; return ;; esac
  t=$UNITS/$1@.service u=$UNITS/$1-$n.service
  [ -f "$t" ] && [ ! -L "$t" ] && [ "$(stat -c %u "$t")" = 0 ] && grep -q '^# Managed by paqet-panel' "$t" || { echo "rejected: template"; return; }
  if [ -e "$u" ] || [ -L "$u" ]; then
    [ -f "$u" ] && [ ! -L "$u" ] && grep -q '^# Managed by paqet-panel' "$u" || { echo "rejected: $1-$n.service is not the panel's"; return; }
  fi
  case $4 in
  unit)
    [ -f "$2/$5" ] && [ ! -L "$2/$5" ] || { echo "rejected: no config"; return; }
    sed "s/%i/$n/g" "$t" | in_stage "$UNITS" st_put "$1-$n.service" 0644 0:0 && systemctl daemon-reload && echo "ok: unit $1-$n.service $(snow)" || echo "failed: unit"
    ;;
  unitdel)
    [ ! -e "$2/$5" ] || { echo "rejected: config exists"; return; }
    [ -f "$u" ] || { echo "ok: no unit $(snow)"; return; }
    ! systemctl is-active --quiet -- "$1-$n.service" || { echo "rejected: running"; return; }
    rm -f -- "$u" "$WANTS/$1-$n.service" && systemctl daemon-reload && echo "ok: removed $1-$n.service $(snow)" || echo "failed: unitdel"
    ;;
  *) echo "rejected: op" ;;
  esac
}
# v0.8.2 fxop REQ OP UNIT: tunnels other tools made (the projects' own
# scripts and panels, units written by hand), managed in place from the
# panel. The unit must exist, have no "# Managed by paqet-panel" header
# (the panel's own units never go this way), not be one of the panel's
# services, and run a tunnel core binary. view/write/delete only ever
# touch the config file its own ExecStart names (absolute, no symlink
# anywhere, an existing regular file; a write keeps owner and mode and
# the first one keeps the original under
# /var/backups/paqet-panel/foreign/<unit>); start/stop/restart act
# on that unit only. delete (asked only after the operator typed the unit
# name back) also needs the request to name that same config, copies the
# unit and the config to /var/backups/paqet-panel/foreign/<unit>-<time>,
# stops and disables the unit, removes the config and, for a unit file of its own under
# /etc/systemd/system (not an instance of a shared template, not a
# package's unit), the unit file. The general unit removal (unitdel)
# keeps needing the panel's header.
fxop() {
  fxr=$1 fxo=$2 fxu=$3
  printf '%s' "$fxu" | grep -Eqx '[A-Za-z0-9@._:-]{1,96}\.service' && [ "$fxr" = "w.fx.$(printf '%s' "${fxu%.service}" | tr '@:' '__')" ] || { echo "rejected: unit"; return; }
  case $fxu in paqet-panel* | paqet-node* | paqet-tunnels* | paqet-proxy* | paqet-license* | paqet-cdnmux* | paqet-caddy* | paqet-helper* | paqet-release* | paqet-exempt*) echo "rejected: panel service"; return ;; esac
  fxf=$(systemctl show -p FragmentPath --value -- "$fxu" 2>/dev/null)
  [ -n "$fxf" ] && [ -f "$R$fxf" ] && [ ! -L "$R$fxf" ] || { echo "rejected: no such unit"; return; }
  ! head -n 5 -- "$R$fxf" | grep -q '^# Managed by paqet-panel' || { echo "rejected: a panel unit"; return; }
  fxe=$(systemctl show -p ExecStart --value -- "$fxu" 2>/dev/null | sed -n 's/.*argv\[\]=\([^;]*\);.*/\1/p' | head -n1)
  # shellcheck disable=SC2086 # word-split the command line on purpose
  set -- $fxe
  fxb=${1:-}
  case ${fxb##*/} in paqet-panel* | paqet-node* | paqet-caddy* | paqet-proxy* | paqet-license* | paqet-cdnmux* | paqet-exempt* | paqet-release* | paqet-helper*) fxb="" ;; paqet* | gost* | backpack* | rathole* | wattun* | rakhsh* | ctunnel-engine* | [Ww][Aa][Tt][Ee][Rr][Ww][Aa][Ll][Ll]*) ;; *) fxb="" ;; esac
  [ -n "$fxb" ] || { echo "rejected: not a tunnel core unit"; return; }
  case $fxo in
  start | stop | restart)
    systemctl "$fxo" -- "$fxu" >/dev/null 2>&1 && echo "ok: $fxo $fxu $(snow)" || echo "failed: $fxo $fxu"
    return ;;
  view | write | delete) ;;
  *) echo "rejected: op"; return ;;
  esac
  shift; fxc="" fxp=""
  while [ $# -gt 0 ]; do
    case $1 in
    -c | -C | --config | -config) fxc=${2:-}; break ;;
    -s | --server | --client) case ${2:-} in /*.toml) fxc=$2; break ;; esac ;;
    --config=* | -c=* | -config=* | -C=*) fxc=${1#*=}; break ;;
    --config:* | -config:* | --c:* | -c:* | config:*) fxc=${1#*:}; break ;;
    /*.toml | /*.yaml | /*.yml | /*.json | /*.env) case $fxp in -*) ;; *) fxc=$1; break ;; esac ;;
    esac
    fxp=$1
    shift
  done
  # v0.8.3: WaterWall without a config argument reads ./core.json from
  # the unit's working directory.
  # A relative config is relative to that directory.
  case ${fxb##*/} in [Ww][Aa][Tt][Ee][Rr][Ww][Aa][Ll][Ll]*)
    case $fxc in /*) ;; *)
      fxw=$(systemctl show -p WorkingDirectory --value -- "$fxu" 2>/dev/null)
      fxw=${fxw#-}
      case $fxw in /*) fxc=${fxw%/}/${fxc:-core.json} ;; *) fxc="" ;; esac ;;
    esac ;;
  esac
  case $fxc in /*.toml | /*.yaml | /*.yml | /*.json | /*.env) ;; *) echo "rejected: no config file on the command line"; return ;; esac
  case $fxc in */../* | */./* | *//*) echo "rejected: path"; return ;; esac
  [ "$(realpath -e -- "$R$fxc" 2>/dev/null)" = "$R$fxc" ] && [ -f "$R$fxc" ] && [ ! -L "$R$fxc" ] || { echo "rejected: not a plain file"; return; }
  fxk=$R/var/backups/paqet-panel/foreign
  if [ "$fxo" = view ]; then
    in_stage "$SPOOL" st_view "$R$fxc" "$fxr.out" && echo "ok: view $fxc $(snow)" || echo "failed: view"
  elif [ "$fxo" = delete ]; then
    src=$SPOOL/$fxr.data
    [ -f "$src" ] && [ ! -L "$src" ] && [ "$(head -n1 -- "$src")" = "$R$fxc" ] || { echo "rejected: not the config this unit runs"; return; }
    fxd=$fxk/${fxr#w.fx.}-$(date +%Y%m%d%H%M%S)
    mkdir -p -m 0700 -- "$fxk" && [ ! -L "$fxk" ] && mkdir -m 0700 -- "$fxd" || { echo "failed: backup dir"; return; }
    cp -p -- "$R$fxc" "$fxd/" && cp -p -- "$R$fxf" "$fxd/" || { echo "failed: backup"; return; }
    # Keep the unit's drop-ins too: the delete removes them with the unit.
    if [ -d "$R$fxf.d" ] && [ ! -L "$R$fxf.d" ]; then
      cp -rp -- "$R$fxf.d" "$fxd/" || { echo "failed: backup"; return; }
    fi
    systemctl disable --now -- "$fxu" >/dev/null 2>&1 || systemctl stop -- "$fxu" >/dev/null 2>&1 || { echo "failed: stop $fxu"; return; }
    rm -f -- "$R$fxc"
    case $fxu in *@*) ;; *)
      case $fxf in /etc/systemd/system/*) [ "${fxf##*/}" = "$fxu" ] && rm -f -- "$R$fxf" && rm -rf -- "$R$fxf.d" ;; esac ;;
    esac
    systemctl daemon-reload >/dev/null 2>&1 || true
    echo "ok: deleted $fxu, copy in $fxd $(snow)"
  else
    fxd=$fxk/${fxr#w.fx.}
    if [ ! -e "$fxd/${fxc##*/}.orig" ]; then
      mkdir -p -m 0700 -- "$fxd" && [ ! -L "$fxk" ] && [ ! -L "$fxd" ] && cp -p -- "$R$fxc" "$fxd/${fxc##*/}.orig" || { echo "failed: backup"; return; }
    fi
    src=$SPOOL/$fxr.data
    [ -f "$src" ] && [ ! -L "$src" ] || { echo "rejected: data"; return; }
    in_stage "${R}${fxc%/*}" st_repl "$src" "${fxc##*/}" 1048576 && echo "ok: wrote $fxc $(snow)" || echo "failed: write"
  fi
}
# pinop REQ OP UNIT: the panel's version pin of a tunnel unit that names its
# binary itself (UNIT.d/$PRIVF, the one drop-in name the panel may write;
# the service cannot write the unit dir). The request only names an
# installed core binary; the command is the unit's own (its file and its
# other drop-ins) with that binary put in, so no argument comes from the
# panel. Instances of the panel's own templates follow the versions link and
# are never pinned (the same file name holds WaterWall privileges there).
# unpin removes only a pin, no other drop-in. Nothing is restarted here.
pinop() {
  px=$1 po=$2 pu=$3
  printf '%s' "$pu" | grep -Eqx '[A-Za-z0-9@._:-]{1,96}\.service' && [ "$px" = "w.pin.$(printf '%s' "${pu%.service}" | tr '@:' '__')" ] || { echo "rejected: unit"; return; }
  case $pu in paqet-panel* | paqet-node* | paqet-tunnels* | paqet-proxy* | paqet-license* | paqet-cdnmux* | paqet-caddy* | paqet-helper* | paqet-release* | paqet-exempt*) echo "rejected: panel service"; return ;; esac
  pd=$UNITS/$pu.d pf=$UNITS/$pu.d/$PRIVF
  [ ! -L "$pd" ] && { [ ! -e "$pd" ] || [ -d "$pd" ]; } || { echo "rejected: $pu.d is not a directory"; return; }
  if [ -e "$pf" ] || [ -L "$pf" ]; then
    pvours "$pf" && grep -q '^ExecStart=' "$pf" || { echo "rejected: $PRIVF of $pu is not a pin"; return; }
  fi
  case $po in
  unpin)
    [ -e "$pf" ] || { echo "ok: no pin $(snow)"; return; }
    rm -f -- "$pf" && { rmdir -- "$pd" 2>/dev/null || true; } && systemctl daemon-reload && echo "ok: unpinned $pu $(snow)" || echo "failed: unpin"
    return ;;
  pin) ;;
  *) echo "rejected: op"; return ;;
  esac
  pu1=$(systemctl show -p FragmentPath --value -- "$pu" 2>/dev/null)
  [ -n "$pu1" ] && [ -f "$R$pu1" ] && [ ! -L "$R$pu1" ] || { echo "rejected: no such unit"; return; }
  case $pu in *@*) ! head -n 5 -- "$R$pu1" | grep -q '^# Managed by paqet-panel' || { echo "rejected: it follows the versions link"; return; } ;; esac
  src=$SPOOL/$px.data
  [ -f "$src" ] && [ ! -L "$src" ] || { echo "rejected: data"; return; }
  pb=$(asg head -c 512 -- "$src" 2>/dev/null | head -n 1)
  case $pb in
  /opt/paqet/cores/*)
    pc=${pb#/opt/paqet/cores/}; pc=${pc%%/*}
    pn=$(pqcorebin "$pc") && printf '%s' "$pb" | grep -Eqx "/opt/paqet/cores/$pc/[A-Za-z0-9][A-Za-z0-9._+-]*/$pn" || { echo "rejected: binary"; return; } ;;
  /usr/local/bin/paqet-*)
    pn=paqet
    printf '%s' "$pb" | grep -Eqx '/usr/local/bin/paqet-[0-9]+\.[0-9]+(\.[0-9]+)?' || { echo "rejected: binary"; return; } ;;
  *) echo "rejected: binary"; return ;;
  esac
  [ "$(realpath -e -- "$R$pb" 2>/dev/null)" = "$R$pb" ] && [ -f "$R$pb" ] && [ -x "$R$pb" ] || { echo "rejected: $pb is not an installed binary"; return; }
  # the command without the pin; the last drop-in that sets one wins
  pl=$(sed -n 's/^[[:space:]]*ExecStart=\(..*\)$/\1/p' "$R$pu1" | head -n 1)
  pt=""
  case $pu in *@*) pt=$UNITS/${pu%%@*}@.service.d ;; esac
  for x in "$pt"/*.conf "$pd"/*.conf; do
    [ -f "$x" ] && [ "${x##*/}" != "$PRIVF" ] || continue
    y=$(sed -n 's/^[[:space:]]*ExecStart=\(..*\)$/\1/p' "$x" | tail -n 1)
    [ -n "$y" ] || continue
    if [ "$(printf '%s\n%s\n' "$PRIVF" "${x##*/}" | LC_ALL=C sort | tail -n 1)" != "$PRIVF" ]; then
      echo "rejected: ${x##*/} of $pu sets the command after the pin"
      return
    fi
    pl=$y
  done
  ph=${pl%%[[:space:]]*} pa=""
  [ "$ph" = "$pl" ] || pa=${pl#"$ph"}
  printf '%s' "$ph" | grep -Eqx '[-+!:|]*/[^[:space:]"'"'"'\\]+' && case $pl in *\\) false ;; esac || { echo "rejected: the command of $pu cannot be changed in place"; return; }
  case $(printf '%s' "${ph##*/}" | tr '[:upper:]' '[:lower:]') in "$(printf '%s' "$pn" | tr '[:upper:]' '[:lower:]')"*) ;; *) echo "rejected: $pu does not run $pn"; return ;; esac
  px1=${ph%%/*}
  mkdir -p -m 0755 -- "$pd" && [ -n "$(lid "$pd")" ] &&
    printf '# Managed by paqet-panel. Do not edit. Unpin removes only this file.\n[Service]\nExecStart=\nExecStart=%s%s%s\n' "$px1" "$pb" "$pa" | in_stage "$pd" st_put "$PRIVF" 0644 0:0 &&
    systemctl daemon-reload && echo "ok: pinned $pu to $pb $(snow)" || echo "failed: pin"
}
# v0.8.2 ctident DIR REQ OP FILE: the pinned stream TLS identity of the
# C-Tunnel listeners (ctunnel-engine reads DIR/transport-identity.pem and
# wants it owner-only). Made once from the panel's data, owned by the
# tunnel user, 0600; never replaced or removed (dialers pin it). The
# answer (.out) is its certificate only (public), for the pin.
ctident() {
  [ "$3" = ident ] && [ "$4" = transport-identity.pem ] && [ "$2" = w.ctunnel.transport-identity.pem ] || { echo "rejected: op"; return; }
  [ -d "$1" ] && [ ! -L "$1" ] || { echo "rejected: dir"; return; }
  t=$1/$4
  if [ ! -e "$t" ] && [ ! -L "$t" ]; then
    src=$SPOOL/$2.data
    [ -f "$src" ] && [ ! -L "$src" ] || { echo "rejected: data"; return; }
    id -u "$TUN_U" >/dev/null 2>&1 || { echo "rejected: no tunnel user"; return; }
    in_stage "$1" st_ident "$src" "$4" || { echo "failed: identity"; return; }
  fi
  [ -f "$t" ] && [ ! -L "$t" ] || { echo "rejected: $4 is not a regular file"; return; }
  dd if="$t" iflag=nofollow bs=65536 count=1 2>/dev/null |
    sed -n '/^-----BEGIN CERTIFICATE-----$/,/^-----END CERTIFICATE-----$/p' |
    in_stage "$SPOOL" st_put "$2.out" 0640 "$G:$G" && echo "ok: identity $(snow)" || echo "failed: identity"
}
TUN_U=${PAQET_TUNNEL_USER:-paqet}
if [ -n "${irdone:-}" ]; then
  : >"$irdone/stop"
  wait "$irwatcher" 2>/dev/null || true
  rm -f -- "$irdone/stop"
  rmdir -- "$irdone" 2>/dev/null || true
fi
for q in "$SPOOL"/w.*.req; do
  [ -f "$q" ] && [ ! -L "$q" ] || continue
  b=$(basename "$q" .req)
  rq "$q"
  c=$(kv core); f=$(kv file); op=$(kv op); mk=$(kv mark)
  case $c in paqet) d=$CONF ;; gost2) d=$R/etc/gost2 ;; gost3) d=$R/etc/gost3 ;; paqet-*) idc "${c#paqet-}"; d=$IDC ;; backpack | rakhsh) d=$R/etc/$c-tunnels ;; ctunnel) d=$R/etc/ctunnel-tunnels ;; fx) d=fx ;; pin) d=pin ;; *) d="" ;; esac
  if [ "$c" = fx ]; then
    msg=$(fxop "$b" "$op" "$mk")
  elif [ "$c" = pin ]; then
    msg=$(pinop "$b" "$op" "$mk")
  elif [ "$c" = ctunnel ]; then
    msg=$(ctident "$d" "$b" "$op" "$f")
  elif [ -z "$d" ]; then
    msg="rejected: core"
  elif [ "$c" = backpack ] || [ "$c" = rakhsh ]; then
    msg=$(kvunit "$c" "$d" "$b" "$op" "$f" "$mk")
  elif [ "$c" != paqet ] && [ "${c#paqet-}" != "$c" ]; then
    msg=$(instop "$d" "$b" "$op" "$f")
  elif [ "$op" = fix ] && [ "$b" = "w.$c.fix" ]; then
    fixdir "$d"
    fixfiles "$d" "$TG" "$d"/*.yaml "$d"/*.json
    msg="ok: fixed $(snow)"
  elif ! printf '%s' "$f" | grep -Eqx '[a-z0-9][a-z0-9_-]{0,31}\.(yaml|json)' || [ "$b" != "w.$c.$f" ]; then
    msg="rejected: file name"
  elif [ "$op" = hup ]; then
    # v0.7.50 (R8 reload): SIGHUP to the main process of a running panel
    # tunnel unit (the core re-reads its own config; nothing restarts).
    n=${f%.*}
    if [ "$c" = paqet ] && valid "$n" && unit_ok paqet "$n" "$mk" && systemctl is-active --quiet -- "$mk"; then
      p=$(systemctl show -p MainPID --value -- "$mk" 2>/dev/null)
      if printf '%s' "$p" | grep -Eqx '[0-9]+' && [ "$p" -gt 1 ] && systemctl kill --kill-whom=main --signal=HUP -- "$mk" >/dev/null 2>&1; then
        msg="ok: hup $mk pid $p $(snow)"
      else msg="failed: hup $mk $(snow)"; fi
    else msg="rejected: not a running panel tunnel unit"; fi
  elif [ "$op" = write ]; then
    src=$SPOOL/$b.data
    if [ -f "$src" ] && [ ! -L "$src" ]; then
      mkdir -p "$d" && fixdir "$d"
      if in_stage "$d" st_copy "$src" "$f" 1048576 "$G:$TG"; then
        msg="ok: wrote $d/$f $(snow)"
      else msg="failed: write $(snow)"; fi
    else msg="rejected: data"; fi
  elif [ "$op" = delete ]; then
    # v0.10.12 (N15): only a regular file is removed and the answer says
    # what happened (a missing file is reported, anything else refused).
    gone=""
    if [ -L "$d/$f" ] || { [ -e "$d/$f" ] && [ ! -f "$d/$f" ]; }; then
      msg="rejected: not a regular file"
    elif [ ! -e "$d/$f" ]; then
      gone=1; msg="ok: not present $(snow)"
    elif rm -f -- "$d/$f" && [ ! -e "$d/$f" ]; then
      gone=1; msg="ok: deleted $(snow)"
    else msg="failed: delete $(snow)"; fi
    n=${f%.*}
    if [ -n "$gone" ] && [ "$c" = paqet ] && [ "$mk" = "paqet-$n.service" ] && valid "$n"; then
      [ -e "$CONF/.deleted" ] || [ -L "$CONF/.deleted" ] || mkdir -p "$CONF/.deleted"
      printf '%s\n' "$mk" | in_stage "$CONF/.deleted" st_put "$n" 0640 "$ME:$G" || true
    fi
  else msg="rejected: op"; fi
  res "$SPOOL" "$b.res" "$msg"
  rm -f -- "$q" "$SPOOL/$b.data"
done
reload=0
# Deleted-tunnel markers: only a real directory (never a symlink to some
# other directory) is scanned; entries are handled relative to it.
did=$(lid "$CONF/.deleted")
if [ -n "$did" ] && cd -P -- "$CONF/.deleted" 2>/dev/null && [ "$(stat -c %d:%i .)" = "$did" ]; then
  for mk in ./*; do
    [ -f "$mk" ] || [ -L "$mk" ] || continue
    n=${mk#./}
    if [ ! -L "$mk" ] && valid "$n" && [ ! -e "$CONF/$n.yaml" ] && plain_run "$n" && ! systemctl is-active --quiet "paqet-$n.service"; then
      systemctl disable "paqet-$n.service" >/dev/null 2>&1 || true
      rm -f -- "$UNITS/paqet-$n.service" "$WANTS/paqet-$n.service"
      if command -v crontab >/dev/null && crontab -l >/dev/null 2>&1; then
        crontab -l | grep -Ev "systemctl restart paqet-$n(\.service)?( |\$)" | crontab - || true
      fi
      reload=1
    fi
    rm -f -- "$mk"
  done
fi
cd /
[ "$reload" = 0 ] || systemctl daemon-reload
exit 0
HELPER
  cat >"$TMP/reljob" <<'RELJOB'
#!/bin/sh
# Installed by paqet-panel install.sh (v0.7.25). Runs as root in its own
# transient unit (systemd-run paqet-release-ID), started by the root helper
# for a release the panel/agent and the helper have both checked:
#   back up the installed program files -> install.sh ROLE --from . --yes
#   -> health check -> on failure put the backup back and restart.
# The database is not touched: a newer panel's migrations are additive and
# older panels ignore them; the panel saved a database copy before asking.
set -u
R=${PAQET_INSTALL_ROOT:-}
id=${1:-}
printf '%s' "$id" | grep -Eqx '[0-9a-f]{16}' || exit 2
J=$R/var/lib/paqet-release/$id
[ -f "$J/job.env" ] || exit 2
role=$(sed -n 's/^role=//p' "$J/job.env" | head -n1)
to=$(sed -n 's/^to=//p' "$J/job.env" | head -n1)
case $role in panel | node) ;; *) exit 2 ;; esac
printf '%s' "$to" | grep -Eqx 'v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?' || exit 2
exe=$R/opt/paqet-$role/bin/paqet-$role
from=$("$exe" -version 2>/dev/null | awk '{print $2; exit}')
st() { # st STATUS STEP MSG
  printf 'id=%s\nrole=%s\nfrom=%s\nto=%s\nstatus=%s\nstep=%s\ntime=%s\nmsg=%s\n' "$id" "$role" "$from" "$to" "$1" "$2" "$(date -u +%FT%TZ)" "$3" >"$J/state.tmp"
  mv -f "$J/state.tmp" "$J/state"
}
kick() { [ -n "$R" ] || systemctl start --no-block paqet-panel-helper.service >/dev/null 2>&1 || true; }
log=$J/install.log
: >"$log"
# 1. backup of everything install.sh may replace
st running backup ""
list=""
for f in "opt/paqet-$role" "etc/paqet-$role" "etc/systemd/system/paqet-$role.service" \
  etc/systemd/system/paqet-panel-helper.service etc/systemd/system/paqet-panel-helper.path etc/systemd/system/paqet-panel-helper.timer \
  usr/local/libexec/paqet-panel-helper usr/local/libexec/paqet-release-job usr/local/libexec/paqet-instances "etc/polkit-1/rules.d/50-paqet-$role.rules" \
  usr/local/bin/paqet-caddy etc/paqet-proxy etc/systemd/system/paqet-proxy.service \
  etc/systemd/system/paqet@.service etc/systemd/system/gost2@.service etc/systemd/system/gost3@.service \
  etc/systemd/system/backpack@.service etc/systemd/system/rathole@.service etc/systemd/system/wattun@.service \
  etc/systemd/system/rakhsh@.service etc/systemd/system/ctunnel-engine@.service etc/systemd/system/waterwall@.service etc/systemd/system/paqet-tunnels.target; do
  if [ -e "$R/$f" ]; then list="$list $f"; fi
done
# shellcheck disable=SC2086 # list is a set of fixed relative paths
if ! tar -C "${R:-/}" -czf "$J/backup.tgz" $list >>"$log" 2>&1; then
  st failed backup "backup failed; nothing was changed"
  kick
  exit 1
fi
# 2. the full installer from the release folder (keeps settings: no listen/domain options)
st running install ""
rc=0
(cd "$J/rel" && bash ./install.sh "$role" --from . --yes) >>"$log" 2>&1 || rc=$?
# 3. health: the service runs the new version and stays up
ok=0
if [ "$rc" = 0 ]; then
  st running health ""
  i=0
  while [ "$i" -lt "${PAQET_RELEASE_WAIT:-45}" ]; do
    i=$((i + 1))
    if systemctl is-active --quiet "paqet-$role" && [ "$("$exe" -version 2>/dev/null | awk '{print $2; exit}')" = "$to" ]; then
      sleep "${PAQET_RELEASE_SETTLE:-8}"
      systemctl is-active --quiet "paqet-$role" && ok=1
      break
    fi
    sleep 2
  done
fi
if [ "$ok" = 1 ]; then
  st "done" "" "installed $to (was $from)"
else
  why="install.sh failed (exit $rc)"
  [ "$rc" != 0 ] || why="paqet-$role did not come up healthy on $to"
  st running rollback "$why"
  if tar -C "${R:-/}" -xzf "$J/backup.tgz" >>"$log" 2>&1; then
    systemctl daemon-reload >>"$log" 2>&1 || true
    systemctl restart "paqet-$role" >>"$log" 2>&1 || true
    systemctl restart paqet-panel-helper.path >>"$log" 2>&1 || true
    sleep "${PAQET_RELEASE_SETTLE:-8}"
    if systemctl is-active --quiet "paqet-$role"; then
      st rolled_back "" "$why; the previous version ($from) was put back"
    else
      st failed rollback "$why; files put back but paqet-$role is not running: see $log"
    fi
  else
    st failed rollback "$why; restoring the backup failed: restore $J/backup.tgz by hand"
  fi
fi
# keep the last 3 jobs
ls -dt "$R"/var/lib/paqet-release/*/ 2>/dev/null | tail -n +4 | while IFS= read -r d; do rm -rf -- "$d"; done
kick
RELJOB
  run install -d -m 0755 "$(dirname "$h")"
  put_file "$h" 0755 root:root "$TMP/helper"
  put_file "$R/usr/local/libexec/paqet-release-job" 0755 root:root "$TMP/reljob"
  cat >"$TMP/helper.service" <<UNIT
# Installed by install.sh (see $h).
[Unit]
Description=paqet-panel root helper (config permissions, tunnel unit cleanup)
StartLimitIntervalSec=0

[Service]
Type=oneshot
Environment=PANEL_GROUP=$SVC_USER
ExecStart=/bin/sh $h
UNIT
  cat >"$TMP/helper.path" <<UNIT
[Unit]
Description=paqet-panel root helper trigger

[Path]
PathChanged=$TUNNEL_CONF
DirectoryNotEmpty=$TUNNEL_CONF/.deleted
# v0.7.22: only request files trigger it; the helper's own state there
# (fwx.live, *.keep, *.res) must not, or it would run in a loop.
PathExistsGlob=$TUNNEL_CONF/.ops/*.req
DirectoryNotEmpty=$R/var/lib/paqet-spool

[Install]
WantedBy=multi-user.target
UNIT
  cat >"$TMP/helper.timer" <<UNIT
[Unit]
Description=paqet-panel root helper (periodic)

[Timer]
OnBootSec=30s
OnUnitActiveSec=1min

[Install]
WantedBy=timers.target
UNIT
  local u
  for u in service path timer; do
    put_file "$UNIT_DIR/paqet-panel-helper.$u" 0644 root:root "$TMP/helper.$u"
  done
  run systemctl daemon-reload
  run systemctl enable --now paqet-panel-helper.path paqet-panel-helper.timer >/dev/null 2>&1 || warn "could not enable paqet-panel-helper"
  # an already running path unit keeps its old watches until restarted
  run systemctl restart paqet-panel-helper.path >/dev/null 2>&1 || warn "could not restart paqet-panel-helper.path"
  # Run once now: permissions only, no tunnel is stopped or restarted.
  run systemctl start paqet-panel-helper.service || warn "paqet-panel-helper failed (see journalctl -u paqet-panel-helper)"
}

# install_proxy DIR: paqet-proxy, a panel-managed Caddy (layer4 + Cloudflare
# DNS) for putting forwards behind one port. It starts with no listeners and
# is driven only through its admin socket (group paqet-proxy). Optional: a
# release without the binary skips it.
install_proxy() {
  local dir=$1 name="paqet-caddy-linux-$ARCH" changed=0
  if ! (get_binary "$dir" "$name") 2>/dev/null; then
    warn "$name not in this release; reverse proxy not installed"
    return 0
  fi
  ensure_user paqet-proxy
  [ -e "$R/usr/local/bin/paqet-caddy" ] && cmp -s "$dir/$name" "$R/usr/local/bin/paqet-caddy" || changed=1
  install_bin "$dir/$name" "$R/usr/local/bin/paqet-caddy" root:root
  run install -d -m 0755 "$R/etc/paqet-proxy"
  printf '{"admin":{"listen":"unix//run/paqet-proxy/admin.sock|0660"}}\n' >"$TMP/base.json"
  put_file "$R/etc/paqet-proxy/base.json" 0644 root:root "$TMP/base.json"
  cat >"$TMP/paqet-proxy.service" <<'UNIT'
# Installed by install.sh. Config is pushed by paqet-panel / paqet-node over
# the admin socket and autosaved (--resume); restarts keep the last config.
[Unit]
Description=paqet-proxy (reverse proxy managed by paqet-panel)
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=0

[Service]
Type=simple
User=paqet-proxy
Group=paqet-proxy
Environment=HOME=/var/lib/paqet-proxy XDG_DATA_HOME=/var/lib/paqet-proxy XDG_CONFIG_HOME=/var/lib/paqet-proxy
ExecStart=/usr/local/bin/paqet-caddy run --resume --config /etc/paqet-proxy/base.json
Restart=always
RestartSec=3
StateDirectory=paqet-proxy
StateDirectoryMode=0700
RuntimeDirectory=paqet-proxy
RuntimeDirectoryMode=0750
RuntimeDirectoryPreserve=yes
LimitNOFILE=65536
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
RestrictNamespaces=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
LockPersonality=yes
SystemCallArchitectures=native
UMask=0077

[Install]
WantedBy=multi-user.target
UNIT
  put_file "$UNIT_DIR/paqet-proxy.service" 0644 root:root "$TMP/paqet-proxy.service"
  run systemctl daemon-reload
  [ "$NO_START" = 1 ] && return 0
  if ! systemctl is-active --quiet paqet-proxy; then
    run systemctl enable --now paqet-proxy
  elif [ "$changed" = 1 ]; then
    # The proxy carries no tunnel; a restart only blips proxied connections.
    run systemctl restart paqet-proxy
  fi
}


# --- module: 40-installer.sh ---
# keep_bind_cap (v0.7.26): a re-run that keeps the address or TLS (e.g. by the
# release job) keeps the low-port capability an earlier --domain/--port run
# gave the unit.
keep_bind_cap() {
  grep -qx 'AmbientCapabilities=CAP_NET_BIND_SERVICE' "$UNIT_DIR/paqet-panel.service" 2>/dev/null || return 0
  NEED_BIND=1
  say "keeping CAP_NET_BIND_SERVICE of the existing unit"
}

# drop_certbot_copy ETC (v0.7.37): the panel no longer uses a certbot
# certificate: remove our deploy hook and the copied certificate (a certbot
# lineage itself is not touched). Called once the panel runs without it.
drop_certbot_copy() {
  local etc=$1 hook=$R/etc/letsencrypt/renewal-hooks/deploy/paqet-panel.sh
  if [ -f "$hook" ] && grep -q 'installed by paqet-panel install.sh' "$hook" 2>/dev/null; then
    run rm -f -- "$hook"
    say "removed the certbot deploy hook $hook (the panel no longer uses that certificate)"
  fi
  if [ -d "$etc/tls" ] && [ ! -L "$etc/tls" ]; then
    run rm -rf -- "$etc/tls"
    say "removed $etc/tls (copied certificate no longer used)"
  fi
}

install_panel() {
  SVC_USER=paqet-panel
  local bindir=$PREFIX/paqet-panel/bin data=$VAR/paqet-panel etc=$ETC/paqet-panel dir
  if [ -x "$bindir/paqet-panel" ]; then
    say "existing panel found: $("$bindir/paqet-panel" -version 2>/dev/null || echo unknown)"
    confirm "Upgrade it? (config and data are kept)" y || die "aborted"
    if [ "$DRY_RUN" = 0 ] && [ "$MENU_MODE" = 0 ]; then
      installer_backup panel upgrade >/dev/null || warn "pre-upgrade backup failed (continuing)"
    fi
  elif service_exists paqet-panel; then
    die "a paqet-panel.service from another installation exists ($UNIT_DIR/paqet-panel.service, binary $bindir/paqet-panel missing).
  It is not ours, so it was left untouched. If you no longer need it, run:
    sudo systemctl disable --now paqet-panel
    sudo mv $UNIT_DIR/paqet-panel.service /root/paqet-panel.service.old
    sudo systemctl daemon-reload
  then re-run this installer. (Its data and config are not deleted.)"
  fi
  # v0.7.34: check the port the panel will listen on before anything is
  # changed (a re-run with a busy port used to rewrite panel.yaml and then
  # stop the running panel).
  local target=$LISTEN
  if [ -f "$etc/panel.yaml" ] && [ "$LISTEN_SET" = 0 ] && [ -z "$CERT_DIR" ] && [ -z "$DOMAIN" ]; then
    target=$(sed -n 's/^listen: *"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$etc/panel.yaml" | head -n 1)
    [ -n "$target" ] || target=$LISTEN
  fi
  precheck_port paqet-panel "$target" "$(rerun_cmd -s) panel --port $(free_port)${DOMAIN:+ --domain $DOMAIN}${EMAIL:+ --email $EMAIL}"
  if [ "$ACME_HTTP" = 1 ] && [ "$NO_START" != 1 ]; then
    # v0.7.37: HTTP-01 needs port 80 for the first certificate and renewals.
    # v0.7.38: name the service+PID; --stop-conflicting / wizard Y/N/P.
    handle_port_conflict paqet-panel 0.0.0.0:80 "free port 80 (it must stay free for renewals), or
    - serve the panel on 443: $(rerun_cmd -s) panel --domain $DOMAIN --email ${EMAIL:-ADDR}, or
    - get a certificate yourself so it is in /etc/letsencrypt/live/$DOMAIN/
      (e.g. certbot certonly --webroot or a DNS plugin), then:
      $(rerun_cmd -s) panel --domain $DOMAIN --port ${LISTEN##*:}" http01
  fi
  dir=$(fetch_release "${REPO:-local/panel}")
  get_binary "$dir" "paqet-panel-linux-$ARCH"
  get_binary "$dir" update-guard.sh

  ensure_user "$TUNNEL_USER"
  [ "$AS_ROOT" = 1 ] || ensure_user "$SVC_USER"
  [ "$AS_ROOT" = 0 ] || SVC_USER=root
  ensure_dir_exact 0750 "$SVC_USER:$SVC_USER" "$data"
  ensure_dir_exact 0750 "root:$SVC_USER" "$etc"
  make_core_dirs
  DRY_BIN=$dir/paqet-panel-linux-$ARCH
  install_bin "$dir/paqet-panel-linux-$ARCH" "$bindir/paqet-panel" "$SVC_USER:$SVC_USER"
  install_bin "$dir/update-guard.sh" "$bindir/update-guard.sh" "root:root" "$SVC_USER:$SVC_USER"
  install_core
  stash_node_dist "$dir" "$(dirname "$bindir")/node-dist"
  # v0.10.16: core builds published only to this server (one folder per
  # version, e.g. core-releases/4.63.0/paqet-4.63.0-linux-amd64 + SHA256SUMS)
  [ -d "$(dirname "$bindir")/core-releases" ] || run install -d -m 0755 -o root -g root "$(dirname "$bindir")/core-releases"

  detect_core "$etc/panel.yaml"
  local tlsconf=""
  if [ -n "$CERT_DIR" ]; then
    run install -d -m 0750 -o root -g "$SVC_USER" "$etc/tls"
    run install -m 0640 -o root -g "$SVC_USER" "$CERT_DIR/fullchain.pem" "$etc/tls/fullchain.pem"
    run install -m 0640 -o root -g "$SVC_USER" "$CERT_DIR/privkey.pem" "$etc/tls/privkey.pem"
    write_certbot_hook "$CERT_DIR" "$SVC_USER" "$etc"
    tlsconf=$(printf 'tls:\n  cert_file: %s/tls/fullchain.pem\n  key_file: %s/tls/privkey.pem\n' "$etc" "$etc")
  elif [ -n "$DOMAIN" ]; then
    tlsconf=$(printf 'tls:\n  acme:\n    domains: ["%s"]\n    email: "%s"\n' "$DOMAIN" "$EMAIL")
    [ -z "$ACME_DIR" ] || tlsconf=$(printf '%s\n    directory_url: "%s"\n' "$tlsconf" "$ACME_DIR")
    if [ "$ACME_HTTP" = 1 ]; then
      tlsconf=$(printf '%s\n    challenge: http-01\n    http_listen: ":80"\n' "$tlsconf")
    fi
  fi
  local fresh=0 tls_change=0
  [ -f "$etc/panel.yaml" ] || fresh=1
  if [ "$fresh" = 1 ]; then
    {
      printf '# Generated by install.sh. Re-run install.sh with --listen, --port,\n# --domain/--email to change listen/tls; restart paqet-panel after edits.\n'
      printf 'listen: "%s"\n' "$LISTEN"
      printf 'data_dir: %s\n' "$data"
      printf 'cores:\n  unit_dir: %s\n  versions_dir: %s\n' "$UNIT_DIR" "$VERSIONS_DIR"
      printf '  paqet:\n    enabled: true\n    config_dir: %s\n    binary: %s\n    run_as: %s\n' "$TUNNEL_CONF" "$CORE_BIN" "$TUNNEL_USER"
      printf '  gost2:\n    enabled: true\n    config_dir: %s\n    run_as: %s\n' "$GOST2_CONF" "$TUNNEL_USER"
      printf '  gost3:\n    enabled: true\n    config_dir: %s\n    run_as: %s\n' "$GOST3_CONF" "$TUNNEL_USER"
      for c in $KV_CORES; do
        printf '  %s:\n    enabled: true\n    config_dir: %s\n    run_as: %s\n' "$c" "$(kv_conf "$c")" "$TUNNEL_USER"
      done
      printf 'updates:\n  api: "%s"\n' "$API"
      [ -z "$REPO" ] || printf '  panel_repo: "%s"\n' "$REPO"
      [ -z "$CORE_REPO" ] || printf '  core_repo: "%s"\n' "$CORE_REPO"
      [ -z "$PUBKEY" ] || printf '  public_key: "%s"\n' "$PUBKEY"
      [ -z "$tlsconf" ] || printf '%s\n' "$tlsconf"
    } >"$TMP/panel.yaml"
    run install -m 0640 -o root -g "$SVC_USER" "$TMP/panel.yaml" "$etc/panel.yaml"
  else
    if [ "$CORE_CUR" != "$CORE_BIN" ] && [ -x "$CORE_BIN" ]; then
      # The configured core is missing (or unset): point it at the found one.
      # Replace the paqet section's binary line, or add one after its
      # config_dir when there is none (never a second key).
      local has=0
      [ -z "$CORE_CUR" ] || has=1
      awk -v b="$CORE_BIN" -v has="$has" '
        /^  paqet:/ { p = 1; print; next }
        /^  [a-z0-9]+:/ || /^[^ ]/ { p = 0 }
        p && /^    binary:/ { if (!done) print "    binary: " b; done = 1; next }
        p && !has && /^    config_dir:/ && !done { print; print "    binary: " b; done = 1; next }
        { print }' "$etc/panel.yaml" >"$TMP/panel.yaml"
      run cp -p "$etc/panel.yaml" "$etc/panel.yaml.bak"
      run install -m 0640 -o root -g "$SVC_USER" "$TMP/panel.yaml" "$etc/panel.yaml"
      say "paqet core in $etc/panel.yaml: ${CORE_CUR:-unset} -> $CORE_BIN"
    else
      say "keeping paqet core $CORE_BIN"
    fi
  fi
  if [ "$fresh" = 0 ] && [ -n "$REPO" ] && ! grep -Eq '^[[:space:]]+panel_repo:' "$etc/panel.yaml"; then
    # v0.7.36: an install without updates.panel_repo (one-liner before
    # v0.7.36) gets the release repository, so the Updates page finds releases.
    awk -v r="$REPO" '
      /^updates:/ { print; print "  panel_repo: \"" r "\""; done = 1; next }
      { print }
      END { if (!done) { print "updates:"; print "  panel_repo: \"" r "\"" } }' "$etc/panel.yaml" >"$TMP/panel.yaml"
    run cp -p "$etc/panel.yaml" "$etc/panel.yaml.bak"
    run install -m 0640 -o root -g "$SVC_USER" "$TMP/panel.yaml" "$etc/panel.yaml"
    say "updates.panel_repo in $etc/panel.yaml: $REPO (old copy: $etc/panel.yaml.bak)"
  fi
  if [ "$fresh" = 1 ]; then
    :
  elif [ "$LISTEN_SET" = 1 ] || [ -n "$tlsconf" ] || [ "$NO_TLS" = 1 ]; then
    # Re-run with --listen/--port/--domain/--no-tls: apply them to the
    # existing config. The TLS settings change only with --domain or --no-tls.
    [ "$LISTEN_SET" = 1 ] || [ -n "$tlsconf" ] || LISTEN=$target
    if [ -n "$tlsconf" ] || [ "$NO_TLS" = 1 ]; then tls_change=1; fi
    awk -v l="$LISTEN" -v t="$tlsconf" -v c="$tls_change" '
      /^listen:/ { print "listen: \"" l "\""; next }
      c && /^tls:/ { skip = 1; next }
      skip && /^[ \t]/ { next }
      { skip = 0; print }
      END { if (t != "") print t }' "$etc/panel.yaml" >"$TMP/panel.yaml"
    run cp -p "$etc/panel.yaml" "$etc/panel.yaml.bak"
    run install -m 0640 -o root -g "$SVC_USER" "$TMP/panel.yaml" "$etc/panel.yaml"
    say "updated listen ($LISTEN)${tlsconf:+ and tls} in $etc/panel.yaml (old copy: $etc/panel.yaml.bak)"
    if [ "$tls_change" = 0 ] && grep -q '^tls:' "$TMP/panel.yaml"; then
      say "keeping the HTTPS settings of the panel (turn HTTPS off with --no-tls)"
      keep_bind_cap
      if grep -Eq '^[[:space:]]+acme:' "$TMP/panel.yaml" && ! grep -Eq '^[[:space:]]+challenge:[[:space:]]*"?http-01' "$TMP/panel.yaml" && [ "${LISTEN##*:}" != 443 ]; then
        warn "the certificate is renewed through port 443 (TLS-ALPN-01), and the panel no longer listens there; run the installer with --domain NAME --email ADDR --port ${LISTEN##*:} to renew it through port 80"
      fi
    fi
  else
    LISTEN=$(sed -n 's/^listen: *"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$etc/panel.yaml" | head -n 1)
    say "keeping existing $etc/panel.yaml (listen $LISTEN)"
    keep_bind_cap
  fi
  [ -z "$DOMAIN" ] || NEED_BIND=1
  if low_port "$LISTEN"; then NEED_BIND=1; fi

  write_tunnel_units "$bindir/paqet-panel" core-unit -config "$etc/panel.yaml"
  write_tunnels_target
  write_polkit
  write_helper
  coinstall_note
  install_proxy "$dir"
  {
    cat <<UNIT
# Installed by install.sh. Overrides belong in a drop-in:
#   systemctl edit paqet-panel
[Unit]
Description=paqet-panel (tunnel management panel)
After=network-online.target
Wants=network-online.target
StartLimitIntervalSec=120
StartLimitBurst=10

[Service]
Type=simple
ExecStartPre=/bin/sh $bindir/update-guard.sh $bindir/paqet-panel $data
ExecStart=$bindir/paqet-panel -config $etc/panel.yaml
Restart=always
RestartSec=3
UNIT
    user_lines
    rw_paths "$data" "$bindir"
    unit_sandbox
    printf '\n[Install]\nWantedBy=multi-user.target\n'
  } >"$TMP/paqet-panel.service"
  put_file "$UNIT_DIR/paqet-panel.service" 0644 root:root "$TMP/paqet-panel.service"
  install_menu_cmd "$dir"
  [ "$NO_START" = 1 ] || check_port paqet-panel "$LISTEN"
  start_or_restart paqet-panel
  if [ "$tls_change" = 1 ] && [ -z "$CERT_DIR" ]; then drop_certbot_copy "$etc"; fi

  local where=$LISTEN url
  if [ -n "$DOMAIN" ]; then
    url=https://$DOMAIN
    [ "${LISTEN##*:}" = 443 ] || url=$url:${LISTEN##*:}
    if [ -n "$CERT_DIR" ]; then
      where="$LISTEN ($url, certificate from certbot: $CERT_DIR)"
    elif [ -n "$ACME_DIR" ]; then
      where="$LISTEN ($url, certificate from $ACME_DIR via the built-in ACME client)"
    else
      where="$LISTEN ($url, certificate from Let's Encrypt via the built-in ACME client)"
    fi
    if [ "$ACME_HTTP" = 1 ]; then
      where="$where
           the certificate is requested on the first HTTPS visit and renewed
           through port 80 (HTTP-01): keep TCP 80 and ${LISTEN##*:} open in the firewall"
    fi
  elif [ -n "$CERT_DIR" ]; then
    where="$LISTEN (HTTPS, certificate from $CERT_DIR)"
  fi
  if [ "$DRY_RUN" = 1 ]; then
    cat <<DONE

Dry run: nothing was installed or changed. Without --dry-run, paqet-panel
would be installed with:
  config:  $etc/panel.yaml
  data:    $data
  listen:  $where
DONE
    return 0
  fi
  cat <<DONE

paqet-panel is installed.
  config:  $etc/panel.yaml
  data:    $data
  listen:  $where
DONE
  # v0.7.37: the first-administrator hint only while there is none
  local admins=""
  if [ "$SVC_USER" = root ]; then
    admins=$("$bindir/paqet-panel" admin list -config "$etc/panel.yaml" 2>/dev/null | tail -n +2) || admins="?"
  elif command -v runuser >/dev/null; then
    admins=$(runuser -u "$SVC_USER" -- "$bindir/paqet-panel" admin list -config "$etc/panel.yaml" 2>/dev/null | tail -n +2) || admins="?"
  else
    admins="?"
  fi
  if [ -z "$admins" ]; then
    cat <<DONE

Create the first administrator (there is no default password):
  sudo -u $SVC_USER $bindir/paqet-panel admin create -config $etc/panel.yaml --username <name>
DONE
  elif [ "$admins" = "?" ]; then
    cat <<DONE

If no administrator exists yet, create one (there is no default password):
  sudo -u $SVC_USER $bindir/paqet-panel admin create -config $etc/panel.yaml --username <name>
DONE
  else
    printf '\nAdministrators: %s (manage them with: sudo -u %s %s/paqet-panel admin list|create|reset-password -config %s)\n' \
      "$(printf '%s\n' "$admins" | awk '{print $2}' | paste -sd, -)" "$SVC_USER" "$bindir" "$etc/panel.yaml"
  fi
  case $LISTEN in
    127.0.0.1:* | localhost:* | \[::1\]:*) printf '\nThe panel listens on loopback only; reach it with: ssh -L 8480:%s <server>\n' "$LISTEN" ;;
  esac
}

install_node() {
  SVC_USER=paqet-node
  local bindir=$PREFIX/paqet-node/bin data=$VAR/paqet-node etc=$ETC/paqet-node dir
  if [ -x "$bindir/paqet-node" ]; then
    say "existing node agent found: $("$bindir/paqet-node" -version 2>/dev/null || echo unknown)"
    confirm "Upgrade it? (enrollment and tunnels are kept)" y || die "aborted"
    if [ "$DRY_RUN" = 0 ] && [ "$MENU_MODE" = 0 ]; then
      installer_backup node upgrade >/dev/null || warn "pre-upgrade backup failed (continuing)"
    fi
  elif service_exists paqet-node; then
    die "a paqet-node.service exists but $bindir/paqet-node does not; refusing to guess."
  fi
  if [ -x "$PREFIX/paqet-panel/bin/paqet-panel" ]; then
    warn "paqet-panel is installed on this host and already manages its tunnels (as \"panel host\"). A node agent here would manage the same tunnels a second time (duplicate listings and alerts)."
    confirm "Install the node agent anyway?" || die "aborted"
  fi
  # v0.7.23: an update keeps the agent's listen address unless given again
  # (--node-listen). v0.7.34: its port is checked before anything changes.
  local keep
  if [ "$NODE_LISTEN_SET" = 0 ]; then
    keep=$(unit_arg "$UNIT_DIR/paqet-node.service" --listen)
    # v0.7.36: after "uninstall node" (unit gone, config kept) the address
    # the panel knows is still the one saved at the last install.
    if [ -z "$keep" ] && [ -f "$etc/listen" ]; then
      keep=$(head -n 1 "$etc/listen" 2>/dev/null || true)
    fi
    if [[ $keep =~ ^[][A-Za-z0-9.:-]*:[0-9]{1,5}$ ]] && [ "$keep" != "$NODE_LISTEN" ]; then
      NODE_LISTEN=$keep
      say "keeping the agent's listen address $keep (--node-listen changes it)"
    fi
  fi
  precheck_port paqet-node "$NODE_LISTEN" "$(rerun_cmd -s) node --node-listen 0.0.0.0:<free port>"
  dir=$(fetch_release "${REPO:-local/panel}")
  get_binary "$dir" "paqet-node-linux-$ARCH"
  DRY_BIN=$dir/paqet-node-linux-$ARCH
  get_binary "$dir" update-guard.sh

  ensure_user "$TUNNEL_USER"
  [ "$AS_ROOT" = 1 ] || ensure_user "$SVC_USER"
  [ "$AS_ROOT" = 0 ] || SVC_USER=root
  run install -d -m 0700 -o "$SVC_USER" -g "$SVC_USER" "$data"
  run install -d -m 0750 -o root -g "$SVC_USER" "$etc"
  make_core_dirs
  install_bin "$dir/paqet-node-linux-$ARCH" "$bindir/paqet-node" "$SVC_USER:$SVC_USER"
  install_bin "$dir/update-guard.sh" "$bindir/update-guard.sh" "root:root" "$SVC_USER:$SVC_USER"
  install_core

  reenroll_node "$data"
  if [ -n "$TOKEN" ]; then
    printf 'PAQET_NODE_TOKEN=%s\n' "$TOKEN" >"$TMP/token.env"
    run install -m 0600 -o root -g root "$TMP/token.env" "$etc/token.env"
  fi
  printf '%s\n' "$NODE_LISTEN" >"$TMP/listen"
  run install -m 0644 -o root -g root "$TMP/listen" "$etc/listen"
  detect_core
  # v0.7.23: an update keeps the agent's paqet core unless a core from
  # --core-repo is installed anew.
  local unit=$UNIT_DIR/paqet-node.service old
  old=$(unit_arg "$unit" --paqet-binary)
  if [ -z "$CORE_REPO" ] && [ -z "$CORE_BIN_ARG" ] && [ -n "$old" ] && [ "$old" != "$CORE_BIN" ]; then
    CORE_BIN=$old
    if [ -x "$old" ]; then
      say "keeping paqet core $old"
    else
      warn "the agent's paqet core $old does not exist; it is kept. Choose the default core with --paqet-binary /usr/local/bin/paqet-X.Y.Z (running tunnels are not touched)"
    fi
  fi
  local args=(serve --listen "$NODE_LISTEN" --data-dir "$data" --paqet-config-dir "$TUNNEL_CONF"
    --unit-dir "$UNIT_DIR" --paqet-binary "$CORE_BIN" --paqet-run-as "$TUNNEL_USER"
    --versions-dir "$VERSIONS_DIR" --gost2-config-dir "$GOST2_CONF" --gost3-config-dir "$GOST3_CONF")
  local c
  for c in $KV_CORES; do args+=("--$c-config-dir" "$(kv_conf "$c")"); done
  # v0.7.49: extra config dirs; an update keeps the configured ones.
  if [ "$INSTANCES_SET" = 0 ] && [ -f "$unit" ]; then
    local x
    while IFS= read -r x; do [ -n "$x" ] && INSTANCES+=("$x"); done < <(unit_args "$unit" --paqet-instance)
  fi
  local inst
  for inst in "${INSTANCES[@]}"; do
    # shellcheck disable=SC2015 # intended: die/warn unless both hold
    printf '%s' "$inst" | grep -Eqx '[a-z0-9][a-z0-9_]{0,15}=/[A-Za-z0-9/_.-]+' && [ "${inst#*=}" != "$TUNNEL_CONF" ] ||
      die "--paqet-instance $inst: want label=/absolute/dir (label a-z0-9_, not the main config dir)"
    args+=(--paqet-instance "$inst")
    [ -d "$R${inst#*=}" ] || warn "instance dir ${inst#*=} does not exist (yet); its tunnels are listed once it does"
  done
  write_tunnel_units "$bindir/paqet-node" core-unit "${args[@]:1}"
  write_tunnels_target
  write_polkit
  write_helper
  coinstall_note
  install_proxy "$dir"
  if low_port "$NODE_LISTEN"; then NEED_BIND=1; fi
  {
    cat <<UNIT
# Installed by install.sh.
[Unit]
Description=paqet-node (agent managed by paqet-panel)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
# Only needed until the node is enrolled; delete the file afterwards.
EnvironmentFile=-$etc/token.env
# Rolls a failed self-update back to paqet-node.prev (see update-guard.sh).
ExecStartPre=/bin/sh $bindir/update-guard.sh $bindir/paqet-node $data
ExecStart=$bindir/paqet-node ${args[*]}
Restart=always
RestartSec=3
UNIT
    user_lines
    rw_paths "$data" "$bindir"
    unit_sandbox
    printf '\n[Install]\nWantedBy=multi-user.target\n'
  } >"$TMP/paqet-node.service"
  put_file "$UNIT_DIR/paqet-node.service" 0644 root:root "$TMP/paqet-node.service"
  install_menu_cmd "$dir"
  [ "$NO_START" = 1 ] || check_port paqet-node "$NODE_LISTEN"
  start_or_restart paqet-node

  if [ "$DRY_RUN" = 1 ]; then
    printf '\nDry run: nothing was installed or changed. Without --dry-run, paqet-node would be installed and listen on %s.\n' "$NODE_LISTEN"
    return 0
  fi
  cat <<DONE

paqet-node is installed and listens on $NODE_LISTEN.
Allow that port ONLY from the panel's IP, e.g.:
  iptables -A INPUT -p tcp --dport ${NODE_LISTEN##*:} -s <panel-ip> -j ACCEPT
  iptables -A INPUT -p tcp --dport ${NODE_LISTEN##*:} -j DROP
DONE
  [ -z "$TOKEN" ] || printf '\nThen click "Enroll" in the panel and remove %s/token.env.\n' "$etc"
  if [ -z "$TOKEN" ] && [ -f "$data/node.crt" ]; then
    printf '\nThis node is already enrolled (no join token needed). If its port changed, set the new address (port %s) on the node in the panel.\n' "${NODE_LISTEN##*:}"
  elif [ -z "$TOKEN" ]; then
    printf '\nNo join token given: add the node in the panel, put its token in %s/token.env and restart paqet-node.\n' "$etc"
  fi
}

# run_uninstall ROLE [options]: v0.7.43 "install.sh uninstall panel|node",
# so the curl one-liner can uninstall too. Fetches the release (the same
# source and checks as an install: SHA256SUMS, optional signature), then
# runs its uninstall.sh, which asks before every stop or delete.
run_uninstall() {
  local role="" pass=() dir
  while [ $# -gt 0 ]; do
    case $1 in
      panel | node)
        [ -z "$role" ] || die "role already set to $role"
        role=$1
        ;;
      --yes)
        YES=1
        pass+=("$1")
        ;;
      --purge | --remove-tunnels) pass+=("$1") ;;
      --repo) need_value "$@" && REPO=$2 && REPO_SET=1 && shift ;;
      --api) need_value "$@" && API=$2 && shift ;;
      --version) need_value "$@" && TAG=$2 && shift ;;
      --from) need_value "$@" && FROM_DIR=$2 && shift ;;
      --pubkey) need_value "$@" && PUBKEY=$2 && shift ;;
      -h | --help)
        cat <<'USAGE'
Usage: install.sh uninstall panel|node [--yes] [--purge] [--remove-tunnels]
                                       [--version TAG] [--repo OWNER/NAME] [--from DIR]

Downloads uninstall.sh from the release (latest unless --version), checks
it against SHA256SUMS and runs it. Every step that stops or deletes
something asks first (--yes answers yes; without a terminal --yes is
required). By default configuration, data, tunnel configs and running
tunnels are kept.
  --purge           also offer to delete data, configuration, the service
                    user and the release-install work files
  --remove-tunnels  also offer to stop and remove tunnels, their configs,
                    the cores, tunnel statistics and the automatic tunnel
                    firewall rules (paqet-autofw-*). Tunnels of other tools
                    and the files their services use stay. Does nothing
                    while the other of panel and node is installed here
USAGE
        exit 0
        ;;
      *) die "unknown option for uninstall: $1 (see: install.sh uninstall --help)" ;;
    esac
    shift
  done
  [ -n "$role" ] || die "usage: install.sh uninstall panel|node [--yes] [--purge] [--remove-tunnels] (see: install.sh uninstall --help)"
  local re_repo='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' re_tag='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
  if [ -z "$FROM_DIR" ]; then
    REPO=${REPO:-$DEFAULT_REPO}
    [[ $REPO =~ $re_repo ]] || die "--repo must be OWNER/NAME"
    command -v curl >/dev/null || die "curl is required (or use --from DIR)"
  fi
  [ -z "$TAG" ] || [[ $TAG =~ $re_tag ]] || die "invalid --version"
  case $API in
    https://*) ;;
    http://127.0.0.1* | http://localhost*) warn "using a plain-http release mirror on loopback" ;;
    *) die "--api must use https" ;;
  esac
  if [ -n "$PUBKEY" ]; then
    [[ $PUBKEY =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "--pubkey must be a base64 ed25519 key"
    command -v openssl >/dev/null || die "openssl (3.x) is required for --pubkey"
  fi
  [ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root (sudo)"
  [ "$(uname -s)" = Linux ] || die "Linux only"
  ARCH=$(detect_arch) || die "unsupported architecture $(uname -m)"
  if [ "$YES" = 0 ] && ! { : </dev/tty; } 2>/dev/null; then
    die "no terminal to confirm the steps: run it in a terminal, or add --yes to answer yes to every question"
  fi
  TMP=$(mktemp -d)
  trap cleanup EXIT
  dir=$(fetch_release "${REPO:-local/panel}")
  get_binary "$dir" uninstall.sh
  INSTALL_OK=1
  say "running uninstall.sh $role${pass[*]:+ ${pass[*]}}"
  # stdin may be the piped script itself: uninstall.sh asks on /dev/tty
  bash "$dir/uninstall.sh" "$role" ${pass[@]+"${pass[@]}"} </dev/null
}



# --- module: 50-menu-i18n.sh ---
# =============================================================================
# Interactive management menu, i18n, backups, rollback, and core versions
# =============================================================================

# write_certbot_hook CERT_DIR SVC_USER ETC_DIR: write/refresh the certbot
# renewal deploy hook that copies renewed certs for paqet-panel and restarts it.
write_certbot_hook() {
  local cdir=$1 svc_u=$2 etc=$3
  if [ -d "$R/etc/letsencrypt/renewal-hooks/deploy" ]; then
    # shellcheck disable=SC2016 # $RENEWED_LINEAGE expands in the hook
    printf '#!/bin/sh\n# installed by paqet-panel install.sh: copy renewed cert for the panel\n[ "$RENEWED_LINEAGE" = "%s" ] || exit 0\ninstall -m 0640 -o root -g %s "$RENEWED_LINEAGE/fullchain.pem" %s/tls/fullchain.pem\ninstall -m 0640 -o root -g %s "$RENEWED_LINEAGE/privkey.pem" %s/tls/privkey.pem\nsystemctl try-restart paqet-panel\n' \
      "$cdir" "$svc_u" "$etc" "$svc_u" "$etc" >"$TMP/hook"
    put_file "$R/etc/letsencrypt/renewal-hooks/deploy/paqet-panel.sh" 0755 root:root "$TMP/hook"
  fi
}

# install_menu_cmd DIR: install /opt/paqet-installer/install.sh and the
# /usr/local/bin/paqet-panel menu wrapper (never clobbering an unrelated file).
install_menu_cmd() {
  local dir=${1:-} inst_dir=$PREFIX/paqet-installer cmd=$R/usr/local/bin/paqet-panel src_script=""
  if [ -n "$dir" ] && [ -f "$dir/install.sh" ]; then
    src_script=$dir/install.sh
  elif [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    src_script=${BASH_SOURCE[0]}
  fi
  [ -n "$src_script" ] || return 0
  ensure_dir 0755 root:root "$inst_dir"
  put_file "$inst_dir/install.sh" 0755 root:root "$src_script"
  if [ -n "$dir" ] && [ -f "$dir/uninstall.sh" ]; then
    put_file "$inst_dir/uninstall.sh" 0755 root:root "$dir/uninstall.sh"
  elif [ -f "$(dirname "$src_script")/uninstall.sh" ]; then
    put_file "$inst_dir/uninstall.sh" 0755 root:root "$(dirname "$src_script")/uninstall.sh"
  fi
  if [ -e "$cmd" ] && ! grep -q '^# Managed by paqet-panel installer' "$cmd" 2>/dev/null; then
    warn "$cmd already exists and is not managed by this installer; skipping menu command"
    return 0
  fi
  ensure_dir 0755 root:root "$R/usr/local/bin"
  cat >"$TMP/paqet-panel-menu" <<'WRAP'
#!/usr/bin/env bash
# Managed by paqet-panel installer (menu command)
exec bash /opt/paqet-installer/install.sh --menu "$@"
WRAP
  put_file "$cmd" 0755 root:root "$TMP/paqet-panel-menu"
}

# --- i18n (supported LTR languages: en, zh, ru) -----------------------------

menu_lang_file() { printf '%s/etc/paqet-installer/lang' "$R"; }

menu_lang_valid() {
  local code=$1 cur
  for cur in "${MENU_LANGS[@]}"; do
    [ "$cur" = "$code" ] && return 0
  done
  return 1
}

menu_lang_label() {
  case $1 in
    en) echo "English (en)" ;;
    zh) echo "中文 (zh)" ;;
    ru) echo "Русский (ru)" ;;
    *) echo "$1" ;;
  esac
}

menu_init_lang() {
  local lf saved=""
  lf=$(menu_lang_file)
  if [ -n "$LANG_CODE" ]; then
    if menu_lang_valid "$LANG_CODE"; then
      if [ "$DRY_RUN" = 0 ]; then
        mkdir -p "$(dirname "$lf")" 2>/dev/null || true
        printf '%s\n' "$LANG_CODE" >"$lf" 2>/dev/null || true
      fi
      return 0
    fi
    warn "unsupported language: $LANG_CODE"
    LANG_CODE=""
  fi
  if [ "${#MENU_LANGS[@]}" -le 1 ]; then
    LANG_CODE=${MENU_LANGS[0]}
    return 0
  fi
  if [ -f "$lf" ]; then
    saved=$(head -n 1 "$lf" 2>/dev/null | tr -dc 'a-zA-Z_-')
    menu_lang_valid "$saved" || saved=""
  fi
  menu_select_lang "$saved"
}

menu_select_lang() {
  local def_code=${1:-$LANG_CODE} lf cur i c def_idx=1
  lf=$(menu_lang_file)
  printf '\n%sSelect language / 选择语言 / Выберите язык:%s\n' "$C1" "$C0" >&2
  i=1
  for cur in "${MENU_LANGS[@]}"; do
    printf '  %d) %s\n' "$i" "$(menu_lang_label "$cur")" >&2
    [ "$cur" != "$def_code" ] || def_idx=$i
    i=$((i + 1))
  done
  while true; do
    c=$(wiz_ask "Language [1-${#MENU_LANGS[@]}]" "$def_idx")
    if [[ $c =~ ^[0-9]+$ ]] && [ "$c" -ge 1 ] && [ "$c" -le "${#MENU_LANGS[@]}" ]; then
      LANG_CODE=${MENU_LANGS[$((c - 1))]}
      break
    fi
    warn "choose a number between 1 and ${#MENU_LANGS[@]}"
  done
  if [ "$DRY_RUN" = 0 ]; then
    mkdir -p "$(dirname "$lf")" 2>/dev/null || true
    printf '%s\n' "$LANG_CODE" >"$lf" 2>/dev/null || true
  fi
}

t_en() {
  case $1 in
    title) echo "Paqet-Panel Installer" ;;
    main_menu) echo "Main Menu" ;;
    m_panel) echo "Panel" ;;
    m_node) echo "Node" ;;
    m_lang) echo "Change language" ;;
    m_exit) echo "Exit" ;;
    panel_menu) echo "Panel Menu" ;;
    p_install) echo "Install panel" ;;
    p_upgrade) echo "Upgrade or downgrade panel" ;;
    p_cores) echo "Install cores and versions" ;;
    p_admin) echo "Create admin" ;;
    p_domain) echo "Domain and certificate management" ;;
    p_port) echo "Edit panel port" ;;
    p_status) echo "Status and logs" ;;
    p_backup) echo "Backup and restore" ;;
    p_reset) echo "Reset admin password / disable 2FA" ;;
    p_uninstall) echo "Uninstall panel" ;;
    node_menu) echo "Node Menu" ;;
    n_install) echo "Install node" ;;
    n_upgrade) echo "Upgrade or downgrade node" ;;
    n_cores) echo "Install cores and versions" ;;
    n_port) echo "Change node port" ;;
    n_reenroll) echo "Re-enroll with a new token" ;;
    n_conn) echo "Connection status to the panel" ;;
    n_status) echo "Node status and logs" ;;
    n_uninstall) echo "Uninstall node" ;;
    back) echo "Back" ;;
    cancel) echo "Cancel" ;;
    status_label) echo "Status" ;;
    status_none) echo "Nothing installed" ;;
    status_panel) echo "Panel" ;;
    status_node) echo "Node" ;;
    state_installed) echo "installed" ;;
    state_not_installed) echo "not installed" ;;
    state_active) echo "active" ;;
    state_inactive) echo "inactive" ;;
    coinstall_warn) echo "Note: Both panel and node are installed on this host (avoid adding this host as a node of itself to prevent duplicate tunnels)." ;;
    action_failed) echo "Action failed (exit %d)." ;;
    log_label) echo "Log: %s" ;;
    select_range) echo "Select [%s]" ;;
    invalid_choice) echo "invalid choice" ;;
    yes_word) echo "yes" ;;
    no_word) echo "no" ;;
    none_word) echo "none" ;;
    unknown_word) echo "unknown" ;;
    cmp_upgrade) echo "upgrade" ;;
    cmp_downgrade) echo "downgrade" ;;
    cmp_same) echo "reinstall" ;;
    cmp_unknown) echo "change" ;;
    src_heading) echo "Release source:" ;;
    src_github) echo "GitHub (%s)" ;;
    src_url) echo "Direct URL" ;;
    src_local) echo "Local file or directory" ;;
    src_prompt) echo "Source [1-3, 0=cancel]" ;;
    src_fallback_prompt) echo "Fallback source [1-2, 0=cancel]" ;;
    src_repo_prompt) echo "GitHub repository (OWNER/NAME)" ;;
    src_bad_repo) echo "invalid repository: %s" ;;
    src_avail_ver) echo "Available versions in %s:" ;;
    src_latest) echo "latest (%s)" ;;
    src_ver_pick) echo "Version number or tag (0 = latest)" ;;
    src_ver_tag) echo "Version tag (leave empty for latest)" ;;
    src_url_prompt) echo "Direct URL (https://...)" ;;
    src_url_https) echo "URL must use https://" ;;
    src_local_prompt) echo "Path to local release directory or archive" ;;
    src_not_found) echo "not found: %s" ;;
    msg_no_sha256) echo "no SHA256SUMS entry found for %s" ;;
    prompt_sha256) echo "Enter expected SHA256 for %s (leave empty to abort)" ;;
    backup_saved) echo "backup saved to %s" ;;
    rollback_start) echo "rolling back paqet-%s from %s" ;;
    rollback_db) echo "restored panel database from %s" ;;
    rollback_done) echo "rollback complete" ;;
    rollback_partial) echo "some files of %s could not be put back; the service was started again" ;;
    bk_restore_failed) echo "the restore failed; the panel was started again" ;;
    health_missing) echo "%s missing or not executable" ;;
    health_ver_mismatch) echo "expected version %s, got %s" ;;
    health_not_active) echo "paqet-%s is not active after restart" ;;
    health_url_fail) echo "panel health check failed at %s" ;;
    cores_heading) echo "--- Cores and Installed Versions ---" ;;
    cores_select) echo "Select core [1-%d, 0=back]" ;;
    cores_header) echo "Core: %s (installed: %s)" ;;
    cores_act_install) echo "Install a version" ;;
    cores_act_remove) echo "Remove a version" ;;
    cores_act_prompt) echo "Action [1-2, 0=back]" ;;
    cores_arch_err) echo "unsupported architecture" ;;
    cores_dl_fail) echo "download failed: %s" ;;
    cores_ver_label) echo "Version label to install as (e.g. v1.0.0)" ;;
    cores_no_file) echo "no core file found in %s" ;;
    cores_fetch_fail) echo "cannot fetch release from %s" ;;
    cores_no_release) echo "no release found in %s" ;;
    cores_no_asset) echo "no matching Linux/%s asset found for %s in %s (%s); choose Direct URL or Local file instead" ;;
    cores_ambig_asset) echo "multiple Linux/%s assets matched %s in %s (%s); choose Direct URL or Local file instead" ;;
    cores_ver_req) echo "version label is required" ;;
    cores_extract_fail) echo "cannot extract %s" ;;
    cores_bin_missing) echo "binary %s not found inside archive" ;;
    cores_installed) echo "installed %s %s at %s (default core unchanged; no tunnels restarted)" ;;
    cores_none_remove) echo "no installed versions of %s to remove" ;;
    cores_list_title) echo "Installed %s versions:" ;;
    cores_pick_remove) echo "Version to remove [1-%d, 0=cancel]" ;;
    cores_in_use) echo "cannot remove %s %s: in use by %s" ;;
    cores_confirm_rm) echo "Remove %s version %s (%s)?" ;;
    cores_removed) echo "removed %s %s" ;;
    cores_use_tunnel) echo "tunnel %s" ;;
    cores_use_default) echo "default core version" ;;
    cores_use_state) echo "referenced in state.json" ;;
    admin_no_yaml) echo "%s not found" ;;
    admin_user_prompt) echo "Admin username" ;;
    admin_user_req) echo "username is required" ;;
    admin_role_sudo) echo "sudo (full access)" ;;
    admin_role_admin) echo "admin" ;;
    admin_role_viewer) echo "viewer" ;;
    admin_role_prompt) echo "Role [1-3]" ;;
    admin_pass_prompt) echo "Password" ;;
    admin_pass_confirm) echo "Confirm password" ;;
    admin_pass_empty) echo "password cannot be empty" ;;
    admin_pass_mismatch) echo "passwords do not match" ;;
    admin_first_prompt) echo "No administrator exists yet. Create the first admin now?" ;;
    admin_cur_list) echo "Current administrators:" ;;
    panel_not_installed) echo "panel is not installed" ;;
    panel_yaml_missing) echo "panel is not installed (%s missing)" ;;
    panel_cur_ver) echo "installed panel version: %s" ;;
    ver_current_line) echo "  Current version: %s" ;;
    ver_target_line) echo "  Target version:  %s (%s)" ;;
    panel_down_warn1) echo "DOWNGRADE: target %s is older than installed %s." ;;
    panel_down_warn2) echo "Older versions may not read newer database/snapshot formats (e.g. compressed snapshots before v0.10.7)." ;;
    panel_down_warn3) echo "If the panel fails to start after downgrade, the database will be restored from the pre-change backup and data written after the backup will be lost." ;;
    ver_proceed) echo "Proceed with %s (%s -> %s)?" ;;
    panel_chg_ok) echo "panel %s to %s succeeded" ;;
    panel_chg_fail) echo "panel health check failed after %s" ;;
    dom_heading) echo "--- Domain & Certificate Status ---" ;;
    dom_listen_line) echo "  Listen: %s" ;;
    dom_mode_acme) echo "  Mode:   built-in ACME (%s)" ;;
    dom_mode_cert) echo "  Mode:   certificate file (%s)" ;;
    dom_expiry_line) echo "  Expiry: %s" ;;
    dom_mode_http) echo "  Mode:   no TLS (HTTP only)" ;;
    dom_act_set) echo "Set or change domain" ;;
    dom_act_rm) echo "Remove domain / disable TLS" ;;
    dom_act_certbot) echo "Use existing certbot certificate" ;;
    dom_act_dns) echo "Check DNS for a domain" ;;
    dom_act_prompt) echo "Action [1-4, 0=back]" ;;
    dom_dns_prompt) echo "Domain to check" ;;
    dom_dns_ok) echo "%s resolves to this host" ;;
    dom_dns_fail) echo "%s does not appear to point to this host" ;;
    dom_http_port) echo "HTTP port after removing TLS" ;;
    dom_bad_port) echo "invalid port" ;;
    dom_tls_removed) echo "TLS removed; panel now listens on 0.0.0.0:%s" ;;
    dom_name_prompt) echo "Domain name" ;;
    dom_bad_name) echo "invalid domain name" ;;
    dom_no_certbot) echo "no certbot certificate in %s" ;;
    dom_https_port) echo "HTTPS port" ;;
    dom_email_prompt) echo "Email for Let's Encrypt" ;;
    dom_bad_email) echo "valid email required" ;;
    dom_tls_mode1) echo "Port 443 (TLS-ALPN-01)" ;;
    dom_tls_mode2) echo "Custom port (HTTP-01 on port 80)" ;;
    dom_tls_prompt) echo "TLS mode [1-2]" ;;
    dom_https_not80) echo "HTTPS port (not 80)" ;;
    dom_configured) echo "domain %s configured on %s" ;;
    port_panel_cur) echo "Current panel listen address: %s" ;;
    port_new_prompt) echo "New port [1-65535]" ;;
    port_bad_val) echo "invalid port: %s" ;;
    port_in_use) echo "port %s is already in use (%s)" ;;
    port_panel_fail) echo "panel failed to come up on %s; restoring previous port" ;;
    port_panel_ok) echo "panel port updated to %s" ;;
    st_panel_heading) echo "--- Panel Status ---" ;;
    st_service_line) echo "  Service:  %s" ;;
    st_version_line) echo "  Version:  %s" ;;
    st_listen_line) echo "  Listen:   %s" ;;
    st_domain_line) echo "  Domain:   %s" ;;
    st_logs_heading) echo "--- Recent Logs (last 40 lines) ---" ;;
    bk_heading) echo "--- Backup & Restore ---" ;;
    bk_act_create) echo "Create backup now" ;;
    bk_act_list) echo "List backups" ;;
    bk_act_restore) echo "Restore from backup" ;;
    bk_act_prompt) echo "Action [1-3, 0=back]" ;;
    bk_list_inst) echo "Installer backups (%s):" ;;
    bk_list_arch) echo "Panel archives (%s):" ;;
    bk_restore_prompt) echo "Path to backup archive (.tar.gz/.tar.gz.enc) or installer backup dir" ;;
    bk_not_found) echo "backup not found: %s" ;;
    bk_confirm_restore) echo "Stop paqet-panel and restore from %s?" ;;
    bk_bin_missing) echo "paqet-panel binary missing" ;;
    rst_act_pass) echo "Reset admin password" ;;
    rst_act_totp) echo "Disable two-factor (TOTP)" ;;
    rst_act_prompt) echo "Action [1-2, 0=back]" ;;
    rst_user_prompt) echo "Username" ;;
    rst_new_pass) echo "New password" ;;
    rst_confirm_pass) echo "Confirm new password" ;;
    rst_pass_err) echo "passwords do not match or empty" ;;
    rst_totp_confirm) echo "Disable two-factor authentication for %s?" ;;
    uninst_note) echo "By default, uninstall keeps configuration, data, and running tunnels." ;;
    uninst_confirm) echo "Uninstall paqet-%s?" ;;
    uninst_purge_q) echo "Also delete all %s configuration and data (--purge)?" ;;
    uninst_purge_type) echo "Type DELETE to confirm permanent data removal" ;;
    uninst_purge_skip) echo "skipping --purge" ;;
    uninst_tun_q) echo "Also stop and remove all tunnels and cores (--remove-tunnels)?" ;;
    uninst_tun_type) echo "Type REMOVE-TUNNELS to confirm stopping and deleting tunnels" ;;
    uninst_tun_skip) echo "skipping --remove-tunnels" ;;
    node_not_installed) echo "node is not installed" ;;
    node_cur_ver) echo "installed node version: %s" ;;
    node_down_warn) echo "DOWNGRADE: target %s is older than installed %s." ;;
    node_chg_ok) echo "node %s to %s succeeded" ;;
    node_chg_fail) echo "node health check failed after %s" ;;
    port_node_cur) echo "Current node listen address: %s" ;;
    port_node_prompt) echo "New port or HOST:PORT" ;;
    port_node_bad) echo "invalid port or HOST:PORT" ;;
    port_range_err) echo "port must be 1-65535" ;;
    port_node_ok) echo "node listen address updated to %s" ;;
    reenroll_note) echo "Existing node credentials in %s will be moved aside (not deleted)." ;;
    reenroll_prompt) echo "New join token (pqn1....)" ;;
    reenroll_bad_tok) echo "join token looks malformed" ;;
    reenroll_confirm) echo "Re-enroll this node with the new token?" ;;
    reenroll_done) echo "node re-enrolled; click Enroll in the panel and remove %s once connected" ;;
    conn_heading) echo "--- Node Connection Status ---" ;;
    conn_enrolled_yes) echo "  Enrolled: yes (%s)" ;;
    conn_cert_exp) echo "  Cert exp: %s" ;;
    conn_enrolled_no) echo "  Enrolled: no (waiting for enrollment)" ;;
    conn_tok_yes) echo "  Token:    present in %s" ;;
    conn_tok_no) echo "  Token:    not present" ;;
    conn_logs_heading) echo "--- Recent Node Connection Logs ---" ;;
    st_node_heading) echo "--- Node Status ---" ;;
    st_enrolled_line) echo "  Enrolled: %s" ;;
    *) echo "$1" ;;
  esac
}

t_zh() {
  case $1 in
    title) echo "Paqet-Panel 安装管理程序" ;;
    main_menu) echo "主菜单" ;;
    m_panel) echo "面板管理 (Panel)" ;;
    m_node) echo "节点管理 (Node)" ;;
    m_lang) echo "切换语言" ;;
    m_exit) echo "退出" ;;
    panel_menu) echo "面板菜单" ;;
    p_install) echo "安装面板" ;;
    p_upgrade) echo "升级或降级面板" ;;
    p_cores) echo "安装核心与版本管理" ;;
    p_admin) echo "创建管理员" ;;
    p_domain) echo "域名与证书管理" ;;
    p_port) echo "修改面板端口" ;;
    p_status) echo "状态与日志" ;;
    p_backup) echo "备份与恢复" ;;
    p_reset) echo "重置管理员密码 / 关闭两步验证" ;;
    p_uninstall) echo "卸载面板" ;;
    node_menu) echo "节点菜单" ;;
    n_install) echo "安装节点" ;;
    n_upgrade) echo "升级或降级节点" ;;
    n_cores) echo "安装核心与版本管理" ;;
    n_port) echo "修改节点端口" ;;
    n_reenroll) echo "使用新令牌重新注册节点" ;;
    n_conn) echo "与面板的连接状态" ;;
    n_status) echo "节点状态与日志" ;;
    n_uninstall) echo "卸载节点" ;;
    back) echo "返回" ;;
    cancel) echo "取消" ;;
    status_label) echo "状态" ;;
    status_none) echo "尚未安装" ;;
    status_panel) echo "面板" ;;
    status_node) echo "节点" ;;
    state_installed) echo "已安装" ;;
    state_not_installed) echo "未安装" ;;
    state_active) echo "运行中" ;;
    state_inactive) echo "未运行" ;;
    coinstall_warn) echo "提示：本机同时安装了面板与节点（请勿将本机添加为自身的节点，以免产生重复隧道）。" ;;
    action_failed) echo "操作失败（退出码 %d）。" ;;
    log_label) echo "日志：%s" ;;
    select_range) echo "请选择 [%s]" ;;
    invalid_choice) echo "无效选项" ;;
    yes_word) echo "是" ;;
    no_word) echo "否" ;;
    none_word) echo "无" ;;
    unknown_word) echo "未知" ;;
    cmp_upgrade) echo "升级" ;;
    cmp_downgrade) echo "降级" ;;
    cmp_same) echo "重新安装" ;;
    cmp_unknown) echo "变更" ;;
    src_heading) echo "发布来源：" ;;
    src_github) echo "GitHub (%s)" ;;
    src_url) echo "直链下载 (URL)" ;;
    src_local) echo "本地文件或目录" ;;
    src_prompt) echo "来源 [1-3, 0=取消]" ;;
    src_fallback_prompt) echo "备用来源 [1-2, 0=取消]" ;;
    src_repo_prompt) echo "GitHub 仓库 (OWNER/NAME)" ;;
    src_bad_repo) echo "无效仓库：%s" ;;
    src_avail_ver) echo "%s 可用版本：" ;;
    src_latest) echo "最新 (%s)" ;;
    src_ver_pick) echo "版本序号或标签 (0 = 最新)" ;;
    src_ver_tag) echo "版本标签（留空表示最新）" ;;
    src_url_prompt) echo "直链地址 (https://...)" ;;
    src_url_https) echo "链接必须使用 https://" ;;
    src_local_prompt) echo "本地发布目录或压缩包路径" ;;
    src_not_found) echo "未找到：%s" ;;
    msg_no_sha256) echo "未在 SHA256SUMS 中找到 %s 的校验值" ;;
    prompt_sha256) echo "请输入 %s 的预期 SHA256（留空取消）" ;;
    backup_saved) echo "备份已保存至 %s" ;;
    rollback_start) echo "正在回滚 paqet-%s（来源：%s）" ;;
    rollback_db) echo "已从 %s 恢复面板数据库" ;;
    rollback_done) echo "回滚完成" ;;
    rollback_partial) echo "%s 中的部分文件无法恢复；服务已重新启动" ;;
    bk_restore_failed) echo "恢复失败；面板已重新启动" ;;
    health_missing) echo "%s 不存在或不可执行" ;;
    health_ver_mismatch) echo "预期版本 %s，实际版本 %s" ;;
    health_not_active) echo "重启后 paqet-%s 未处于运行状态" ;;
    health_url_fail) echo "面板健康检查失败：%s" ;;
    cores_heading) echo "--- 核心与已安装版本 ---" ;;
    cores_select) echo "选择核心 [1-%d, 0=返回]" ;;
    cores_header) echo "核心：%s（已安装：%s）" ;;
    cores_act_install) echo "安装指定版本" ;;
    cores_act_remove) echo "删除已安装版本" ;;
    cores_act_prompt) echo "操作 [1-2, 0=返回]" ;;
    cores_arch_err) echo "不支持的系统架构" ;;
    cores_dl_fail) echo "下载失败：%s" ;;
    cores_ver_label) echo "安装版本号标签（例如 v1.0.0）" ;;
    cores_no_file) echo "目录 %s 中未找到核心文件" ;;
    cores_fetch_fail) echo "无法获取发布信息：%s" ;;
    cores_no_release) echo "%s 中未找到发布版本" ;;
    cores_no_asset) echo "未找到适用于 Linux/%s 的 %s 文件（%s %s）；请改用直链或本地文件" ;;
    cores_ambig_asset) echo "匹配到多个适用于 Linux/%s 的 %s 文件（%s %s）；请改用直链或本地文件" ;;
    cores_ver_req) echo "必须填写版本号标签" ;;
    cores_extract_fail) echo "无法解压 %s" ;;
    cores_bin_missing) echo "压缩包内未找到可执行文件 %s" ;;
    cores_installed) echo "已安装 %s %s 至 %s（默认核心未变；未重启任何隧道）" ;;
    cores_none_remove) echo "没有可删除的 %s 已安装版本" ;;
    cores_list_title) echo "已安装的 %s 版本：" ;;
    cores_pick_remove) echo "选择要删除的版本 [1-%d, 0=取消]" ;;
    cores_in_use) echo "无法删除 %s %s：正被 %s 使用" ;;
    cores_confirm_rm) echo "确认删除 %s 版本 %s (%s)？" ;;
    cores_removed) echo "已删除 %s %s" ;;
    cores_use_tunnel) echo "隧道 %s" ;;
    cores_use_default) echo "默认核心版本" ;;
    cores_use_state) echo "state.json 引用" ;;
    admin_no_yaml) echo "未找到 %s" ;;
    admin_user_prompt) echo "管理员用户名" ;;
    admin_user_req) echo "用户名不能为空" ;;
    admin_role_sudo) echo "sudo（最高权限）" ;;
    admin_role_admin) echo "admin（管理员）" ;;
    admin_role_viewer) echo "viewer（只读）" ;;
    admin_role_prompt) echo "角色 [1-3]" ;;
    admin_pass_prompt) echo "密码" ;;
    admin_pass_confirm) echo "确认密码" ;;
    admin_pass_empty) echo "密码不能为空" ;;
    admin_pass_mismatch) echo "两次输入的密码不一致" ;;
    admin_first_prompt) echo "当前尚无管理员，现在创建第一个管理员吗？" ;;
    admin_cur_list) echo "当前管理员列表：" ;;
    panel_not_installed) echo "尚未安装面板" ;;
    panel_yaml_missing) echo "尚未安装面板（缺少 %s）" ;;
    panel_cur_ver) echo "当前已安装面板版本：%s" ;;
    ver_current_line) echo "  当前版本：%s" ;;
    ver_target_line) echo "  目标版本：%s（%s）" ;;
    panel_down_warn1) echo "降级警告：目标版本 %s 低于当前版本 %s。" ;;
    panel_down_warn2) echo "旧版本可能无法读取新版数据库或快照格式（例如 v0.10.7 之前的压缩快照）。" ;;
    panel_down_warn3) echo "若降级后面板无法启动，将自动从变更前备份恢复数据库，备份后写入的数据将丢失。" ;;
    ver_proceed) echo "确认执行%s（%s -> %s）？" ;;
    panel_chg_ok) echo "面板%s至 %s 成功" ;;
    panel_chg_fail) echo "面板在%s后健康检查失败" ;;
    dom_heading) echo "--- 域名与证书状态 ---" ;;
    dom_listen_line) echo "  监听：%s" ;;
    dom_mode_acme) echo "  模式：内置 ACME (%s)" ;;
    dom_mode_cert) echo "  模式：证书文件 (%s)" ;;
    dom_expiry_line) echo "  到期：%s" ;;
    dom_mode_http) echo "  模式：无 TLS（仅 HTTP）" ;;
    dom_act_set) echo "设置或修改域名" ;;
    dom_act_rm) echo "移除域名 / 禁用 TLS" ;;
    dom_act_certbot) echo "使用已有 certbot 证书" ;;
    dom_act_dns) echo "检查域名 DNS 解析" ;;
    dom_act_prompt) echo "操作 [1-4, 0=返回]" ;;
    dom_dns_prompt) echo "要检查的域名" ;;
    dom_dns_ok) echo "%s 已解析到本机" ;;
    dom_dns_fail) echo "%s 似乎未指向本机" ;;
    dom_http_port) echo "禁用 TLS 后的 HTTP 端口" ;;
    dom_bad_port) echo "无效端口" ;;
    dom_tls_removed) echo "已移除 TLS；面板现监听于 0.0.0.0:%s" ;;
    dom_name_prompt) echo "域名" ;;
    dom_bad_name) echo "无效域名" ;;
    dom_no_certbot) echo "%s 中未找到 certbot 证书" ;;
    dom_https_port) echo "HTTPS 端口" ;;
    dom_email_prompt) echo "Let's Encrypt 通知邮箱" ;;
    dom_bad_email) echo "请输入有效邮箱地址" ;;
    dom_tls_mode1) echo "443 端口 (TLS-ALPN-01)" ;;
    dom_tls_mode2) echo "自定义端口（通过 80 端口 HTTP-01 验证）" ;;
    dom_tls_prompt) echo "TLS 模式 [1-2]" ;;
    dom_https_not80) echo "HTTPS 端口（不能为 80）" ;;
    dom_configured) echo "域名 %s 已配置在 %s" ;;
    port_panel_cur) echo "当前面板监听地址：%s" ;;
    port_new_prompt) echo "新端口 [1-65535]" ;;
    port_bad_val) echo "无效端口：%s" ;;
    port_in_use) echo "端口 %s 已被占用（%s）" ;;
    port_panel_fail) echo "面板无法在 %s 启动；正在恢复原端口" ;;
    port_panel_ok) echo "面板端口已更新为 %s" ;;
    st_panel_heading) echo "--- 面板状态 ---" ;;
    st_service_line) echo "  服务：%s" ;;
    st_version_line) echo "  版本：%s" ;;
    st_listen_line) echo "  监听：%s" ;;
    st_domain_line) echo "  域名：%s" ;;
    st_logs_heading) echo "--- 最近日志（最新 40 行） ---" ;;
    bk_heading) echo "--- 备份与恢复 ---" ;;
    bk_act_create) echo "立即创建备份" ;;
    bk_act_list) echo "查看备份列表" ;;
    bk_act_restore) echo "从备份恢复" ;;
    bk_act_prompt) echo "操作 [1-3, 0=返回]" ;;
    bk_list_inst) echo "安装器备份 (%s)：" ;;
    bk_list_arch) echo "面板归档备份 (%s)：" ;;
    bk_restore_prompt) echo "备份归档 (.tar.gz/.tar.gz.enc) 或安装器备份目录路径" ;;
    bk_not_found) echo "未找到备份：%s" ;;
    bk_confirm_restore) echo "停止 paqet-panel 并从 %s 恢复？" ;;
    bk_bin_missing) echo "缺少 paqet-panel 可执行文件" ;;
    rst_act_pass) echo "重置管理员密码" ;;
    rst_act_totp) echo "关闭两步验证 (TOTP)" ;;
    rst_act_prompt) echo "操作 [1-2, 0=返回]" ;;
    rst_user_prompt) echo "用户名" ;;
    rst_new_pass) echo "新密码" ;;
    rst_confirm_pass) echo "确认新密码" ;;
    rst_pass_err) echo "密码为空或两次输入不一致" ;;
    rst_totp_confirm) echo "确认关闭用户 %s 的两步验证？" ;;
    uninst_note) echo "默认情况下，卸载会保留配置、数据和正在运行的隧道。" ;;
    uninst_confirm) echo "确认卸载 paqet-%s？" ;;
    uninst_purge_q) echo "同时删除所有 %s 配置与数据 (--purge)？" ;;
    uninst_purge_type) echo "输入 DELETE 以确认永久删除数据" ;;
    uninst_purge_skip) echo "已跳过 --purge" ;;
    uninst_tun_q) echo "同时停止并删除所有隧道与核心 (--remove-tunnels)？" ;;
    uninst_tun_type) echo "输入 REMOVE-TUNNELS 以确认停止并删除隧道" ;;
    uninst_tun_skip) echo "已跳过 --remove-tunnels" ;;
    node_not_installed) echo "尚未安装节点" ;;
    node_cur_ver) echo "当前已安装节点版本：%s" ;;
    node_down_warn) echo "降级警告：目标版本 %s 低于当前版本 %s。" ;;
    node_chg_ok) echo "节点%s至 %s 成功" ;;
    node_chg_fail) echo "节点在%s后健康检查失败" ;;
    port_node_cur) echo "当前节点监听地址：%s" ;;
    port_node_prompt) echo "新端口或 HOST:PORT" ;;
    port_node_bad) echo "无效的端口或 HOST:PORT" ;;
    port_range_err) echo "端口必须在 1-65535 之间" ;;
    port_node_ok) echo "节点监听地址已更新为 %s" ;;
    reenroll_note) echo "%s 中的现有节点凭据将被移至备份目录（不会删除）。" ;;
    reenroll_prompt) echo "新加入令牌 (pqn1....)" ;;
    reenroll_bad_tok) echo "加入令牌格式无效" ;;
    reenroll_confirm) echo "使用新令牌重新注册此节点？" ;;
    reenroll_done) echo "节点已重新注册；请在面板中点击 Enroll，连接成功后删除 %s" ;;
    conn_heading) echo "--- 节点连接状态 ---" ;;
    conn_enrolled_yes) echo "  注册：已注册 (%s)" ;;
    conn_cert_exp) echo "  到期：%s" ;;
    conn_enrolled_no) echo "  注册：未注册（等待注册）" ;;
    conn_tok_yes) echo "  令牌：存在于 %s" ;;
    conn_tok_no) echo "  令牌：无" ;;
    conn_logs_heading) echo "--- 最近节点连接日志 ---" ;;
    st_node_heading) echo "--- 节点状态 ---" ;;
    st_enrolled_line) echo "  注册：%s" ;;
    *) t_en "$1" ;;
  esac
}

t_ru() {
  case $1 in
    title) echo "Установщик Paqet-Panel" ;;
    main_menu) echo "Главное меню" ;;
    m_panel) echo "Панель (Panel)" ;;
    m_node) echo "Узел (Node)" ;;
    m_lang) echo "Сменить язык" ;;
    m_exit) echo "Выход" ;;
    panel_menu) echo "Меню панели" ;;
    p_install) echo "Установить панель" ;;
    p_upgrade) echo "Обновить или откатить панель" ;;
    p_cores) echo "Установка ядер и версий" ;;
    p_admin) echo "Создать администратора" ;;
    p_domain) echo "Управление доменом и сертификатом" ;;
    p_port) echo "Изменить порт панели" ;;
    p_status) echo "Статус и логи" ;;
    p_backup) echo "Резервное копирование и восстановление" ;;
    p_reset) echo "Сбросить пароль администратора / отключить 2FA" ;;
    p_uninstall) echo "Удалить панель" ;;
    node_menu) echo "Меню узла" ;;
    n_install) echo "Установить узел" ;;
    n_upgrade) echo "Обновить или откатить узел" ;;
    n_cores) echo "Установка ядер и версий" ;;
    n_port) echo "Изменить порт узла" ;;
    n_reenroll) echo "Повторная регистрация с новым токеном" ;;
    n_conn) echo "Статус подключения к панели" ;;
    n_status) echo "Статус и логи узла" ;;
    n_uninstall) echo "Удалить узел" ;;
    back) echo "Назад" ;;
    cancel) echo "Отмена" ;;
    status_label) echo "Статус" ;;
    status_none) echo "Ничего не установлено" ;;
    status_panel) echo "Панель" ;;
    status_node) echo "Узел" ;;
    state_installed) echo "установлено" ;;
    state_not_installed) echo "не установлено" ;;
    state_active) echo "активен" ;;
    state_inactive) echo "неактивен" ;;
    coinstall_warn) echo "Примечание: на этом сервере установлены и панель, и узел (не добавляйте этот сервер как собственный узел во избежание дублирования туннелей)." ;;
    action_failed) echo "Действие завершилось с ошибкой (код %d)." ;;
    log_label) echo "Лог: %s" ;;
    select_range) echo "Выбор [%s]" ;;
    invalid_choice) echo "неверный выбор" ;;
    yes_word) echo "да" ;;
    no_word) echo "нет" ;;
    none_word) echo "нет" ;;
    unknown_word) echo "неизвестно" ;;
    cmp_upgrade) echo "обновление" ;;
    cmp_downgrade) echo "откат" ;;
    cmp_same) echo "переустановка" ;;
    cmp_unknown) echo "изменение" ;;
    src_heading) echo "Источник релиза:" ;;
    src_github) echo "GitHub (%s)" ;;
    src_url) echo "Прямая ссылка (URL)" ;;
    src_local) echo "Локальный файл или каталог" ;;
    src_prompt) echo "Источник [1-3, 0=отмена]" ;;
    src_fallback_prompt) echo "Резервный источник [1-2, 0=отмена]" ;;
    src_repo_prompt) echo "Репозиторий GitHub (OWNER/NAME)" ;;
    src_bad_repo) echo "неверный репозиторий: %s" ;;
    src_avail_ver) echo "Доступные версии в %s:" ;;
    src_latest) echo "последняя (%s)" ;;
    src_ver_pick) echo "Номер версии или тег (0 = последняя)" ;;
    src_ver_tag) echo "Тег версии (оставьте пустым для последней)" ;;
    src_url_prompt) echo "Прямая ссылка (https://...)" ;;
    src_url_https) echo "Ссылка должна использовать https://" ;;
    src_local_prompt) echo "Путь к локальному каталогу релиза или архиву" ;;
    src_not_found) echo "не найдено: %s" ;;
    msg_no_sha256) echo "запись для %s не найдена в SHA256SUMS" ;;
    prompt_sha256) echo "Введите ожидаемый SHA256 для %s (пусто для отмены)" ;;
    backup_saved) echo "резервная копия сохранена в %s" ;;
    rollback_start) echo "откат paqet-%s из %s" ;;
    rollback_db) echo "база данных панели восстановлена из %s" ;;
    rollback_done) echo "откат завершён" ;;
    rollback_partial) echo "часть файлов из %s не удалось вернуть; служба запущена снова" ;;
    bk_restore_failed) echo "восстановление не удалось; панель запущена снова" ;;
    health_missing) echo "%s отсутствует или не является исполняемым" ;;
    health_ver_mismatch) echo "ожидалась версия %s, получена %s" ;;
    health_not_active) echo "paqet-%s не активен после перезапуска" ;;
    health_url_fail) echo "проверка состояния панели не удалась: %s" ;;
    cores_heading) echo "--- Ядра и установленные версии ---" ;;
    cores_select) echo "Выберите ядро [1-%d, 0=назад]" ;;
    cores_header) echo "Ядро: %s (установлено: %s)" ;;
    cores_act_install) echo "Установить версию" ;;
    cores_act_remove) echo "Удалить версию" ;;
    cores_act_prompt) echo "Действие [1-2, 0=назад]" ;;
    cores_arch_err) echo "неподдерживаемая архитектура" ;;
    cores_dl_fail) echo "ошибка загрузки: %s" ;;
    cores_ver_label) echo "Метка версии для установки (например, v1.0.0)" ;;
    cores_no_file) echo "файл ядра не найден в %s" ;;
    cores_fetch_fail) echo "не удалось получить релиз по адресу %s" ;;
    cores_no_release) echo "релизы не найдены в %s" ;;
    cores_no_asset) echo "не найден файл для Linux/%s (%s, %s %s); выберите прямую ссылку или локальный файл" ;;
    cores_ambig_asset) echo "найдено несколько файлов для Linux/%s (%s, %s %s); выберите прямую ссылку или локальный файл" ;;
    cores_ver_req) echo "требуется указать метку версии" ;;
    cores_extract_fail) echo "не удалось распаковать %s" ;;
    cores_bin_missing) echo "исполняемый файл %s не найден в архиве" ;;
    cores_installed) echo "установлено %s %s в %s (ядро по умолчанию не изменено; туннели не перезапускались)" ;;
    cores_none_remove) echo "нет установленных версий %s для удаления" ;;
    cores_list_title) echo "Установленные версии %s:" ;;
    cores_pick_remove) echo "Версия для удаления [1-%d, 0=отмена]" ;;
    cores_in_use) echo "нельзя удалить %s %s: используется (%s)" ;;
    cores_confirm_rm) echo "Удалить %s версии %s (%s)?" ;;
    cores_removed) echo "удалено %s %s" ;;
    cores_use_tunnel) echo "туннель %s" ;;
    cores_use_default) echo "версия ядра по умолчанию" ;;
    cores_use_state) echo "указано в state.json" ;;
    admin_no_yaml) echo "%s не найден" ;;
    admin_user_prompt) echo "Имя администратора" ;;
    admin_user_req) echo "требуется имя пользователя" ;;
    admin_role_sudo) echo "sudo (полный доступ)" ;;
    admin_role_admin) echo "admin" ;;
    admin_role_viewer) echo "viewer (только чтение)" ;;
    admin_role_prompt) echo "Роль [1-3]" ;;
    admin_pass_prompt) echo "Пароль" ;;
    admin_pass_confirm) echo "Подтвердите пароль" ;;
    admin_pass_empty) echo "пароль не может быть пустым" ;;
    admin_pass_mismatch) echo "пароли не совпадают" ;;
    admin_first_prompt) echo "Администраторов пока нет. Создать первого администратора сейчас?" ;;
    admin_cur_list) echo "Текущие администраторы:" ;;
    panel_not_installed) echo "панель не установлена" ;;
    panel_yaml_missing) echo "панель не установлена (нет %s)" ;;
    panel_cur_ver) echo "установленная версия панели: %s" ;;
    ver_current_line) echo "  Текущая версия: %s" ;;
    ver_target_line) echo "  Целевая версия: %s (%s)" ;;
    panel_down_warn1) echo "ОТКАТ: целевая версия %s старше установленной %s." ;;
    panel_down_warn2) echo "Старые версии могут не читать новый формат базы данных или снимков (например, сжатые снимки до v0.10.7)." ;;
    panel_down_warn3) echo "Если панель не запустится после отката, база данных будет восстановлена из резервной копии, а данные, записанные после неё, будут потеряны." ;;
    ver_proceed) echo "Продолжить %s (%s -> %s)?" ;;
    panel_chg_ok) echo "панель: %s до %s выполнено успешно" ;;
    panel_chg_fail) echo "проверка состояния панели не удалась после: %s" ;;
    dom_heading) echo "--- Статус домена и сертификата ---" ;;
    dom_listen_line) echo "  Адрес:   %s" ;;
    dom_mode_acme) echo "  Режим:   встроенный ACME (%s)" ;;
    dom_mode_cert) echo "  Режим:   файл сертификата (%s)" ;;
    dom_expiry_line) echo "  Истекает: %s" ;;
    dom_mode_http) echo "  Режим:   без TLS (только HTTP)" ;;
    dom_act_set) echo "Установить или сменить домен" ;;
    dom_act_rm) echo "Удалить домен / отключить TLS" ;;
    dom_act_certbot) echo "Использовать существующий сертификат certbot" ;;
    dom_act_dns) echo "Проверить DNS для домена" ;;
    dom_act_prompt) echo "Действие [1-4, 0=назад]" ;;
    dom_dns_prompt) echo "Домен для проверки" ;;
    dom_dns_ok) echo "%s указывает на этот сервер" ;;
    dom_dns_fail) echo "%s, похоже, не указывает на этот сервер" ;;
    dom_http_port) echo "HTTP-порт после отключения TLS" ;;
    dom_bad_port) echo "неверный порт" ;;
    dom_tls_removed) echo "TLS отключён; панель теперь слушает 0.0.0.0:%s" ;;
    dom_name_prompt) echo "Доменное имя" ;;
    dom_bad_name) echo "неверное доменное имя" ;;
    dom_no_certbot) echo "сертификат certbot не найден в %s" ;;
    dom_https_port) echo "HTTPS-порт" ;;
    dom_email_prompt) echo "Email для Let's Encrypt" ;;
    dom_bad_email) echo "требуется корректный email" ;;
    dom_tls_mode1) echo "Порт 443 (TLS-ALPN-01)" ;;
    dom_tls_mode2) echo "Другой порт (HTTP-01 на порту 80)" ;;
    dom_tls_prompt) echo "Режим TLS [1-2]" ;;
    dom_https_not80) echo "HTTPS-порт (не 80)" ;;
    dom_configured) echo "домен %s настроен на %s" ;;
    port_panel_cur) echo "Текущий адрес прослушивания панели: %s" ;;
    port_new_prompt) echo "Новый порт [1-65535]" ;;
    port_bad_val) echo "неверный порт: %s" ;;
    port_in_use) echo "порт %s уже занят (%s)" ;;
    port_panel_fail) echo "панель не запустилась на %s; возвращаем прежний порт" ;;
    port_panel_ok) echo "порт панели обновлён: %s" ;;
    st_panel_heading) echo "--- Статус панели ---" ;;
    st_service_line) echo "  Сервис:  %s" ;;
    st_version_line) echo "  Версия:  %s" ;;
    st_listen_line) echo "  Адрес:   %s" ;;
    st_domain_line) echo "  Домен:   %s" ;;
    st_logs_heading) echo "--- Последние логи (40 строк) ---" ;;
    bk_heading) echo "--- Резервное копирование и восстановление ---" ;;
    bk_act_create) echo "Создать резервную копию сейчас" ;;
    bk_act_list) echo "Список резервных копий" ;;
    bk_act_restore) echo "Восстановить из копии" ;;
    bk_act_prompt) echo "Действие [1-3, 0=назад]" ;;
    bk_list_inst) echo "Копии установщика (%s):" ;;
    bk_list_arch) echo "Архивы панели (%s):" ;;
    bk_restore_prompt) echo "Путь к архиву (.tar.gz/.tar.gz.enc) или каталогу копии установщика" ;;
    bk_not_found) echo "резервная копия не найдена: %s" ;;
    bk_confirm_restore) echo "Остановить paqet-panel и восстановить из %s?" ;;
    bk_bin_missing) echo "отсутствует исполняемый файл paqet-panel" ;;
    rst_act_pass) echo "Сбросить пароль администратора" ;;
    rst_act_totp) echo "Отключить двухфакторную аутентификацию (TOTP)" ;;
    rst_act_prompt) echo "Действие [1-2, 0=назад]" ;;
    rst_user_prompt) echo "Имя пользователя" ;;
    rst_new_pass) echo "Новый пароль" ;;
    rst_confirm_pass) echo "Подтвердите новый пароль" ;;
    rst_pass_err) echo "пароли не совпадают или пусты" ;;
    rst_totp_confirm) echo "Отключить 2FA для пользователя %s?" ;;
    uninst_note) echo "По умолчанию удаление сохраняет конфигурацию, данные и работающие туннели." ;;
    uninst_confirm) echo "Удалить paqet-%s?" ;;
    uninst_purge_q) echo "Также удалить всю конфигурацию и данные %s (--purge)?" ;;
    uninst_purge_type) echo "Введите DELETE для подтверждения безвозвратного удаления данных" ;;
    uninst_purge_skip) echo "пропускаем --purge" ;;
    uninst_tun_q) echo "Также остановить и удалить все туннели и ядра (--remove-tunnels)?" ;;
    uninst_tun_type) echo "Введите REMOVE-TUNNELS для подтверждения остановки и удаления туннелей" ;;
    uninst_tun_skip) echo "пропускаем --remove-tunnels" ;;
    node_not_installed) echo "узел не установлен" ;;
    node_cur_ver) echo "установленная версия узла: %s" ;;
    node_down_warn) echo "ОТКАТ: целевая версия %s старше установленной %s." ;;
    node_chg_ok) echo "узел: %s до %s выполнено успешно" ;;
    node_chg_fail) echo "проверка состояния узла не удалась после: %s" ;;
    port_node_cur) echo "Текущий адрес прослушивания узла: %s" ;;
    port_node_prompt) echo "Новый порт или HOST:PORT" ;;
    port_node_bad) echo "неверный порт или HOST:PORT" ;;
    port_range_err) echo "порт должен быть в диапазоне 1-65535" ;;
    port_node_ok) echo "адрес прослушивания узла обновлён: %s" ;;
    reenroll_note) echo "Существующие учётные данные узла в %s будут перенесены в сторону (не удалены)." ;;
    reenroll_prompt) echo "Новый токен подключения (pqn1....)" ;;
    reenroll_bad_tok) echo "неверный формат токена подключения" ;;
    reenroll_confirm) echo "Повторно зарегистрировать узел с новым токеном?" ;;
    reenroll_done) echo "узел перерегистрирован; нажмите Enroll в панели и удалите %s после подключения" ;;
    conn_heading) echo "--- Статус подключения узла ---" ;;
    conn_enrolled_yes) echo "  Регистр.: да (%s)" ;;
    conn_cert_exp) echo "  Истекает: %s" ;;
    conn_enrolled_no) echo "  Регистр.: нет (ожидание регистрации)" ;;
    conn_tok_yes) echo "  Токен:    присутствует в %s" ;;
    conn_tok_no) echo "  Токен:    отсутствует" ;;
    conn_logs_heading) echo "--- Последние логи подключения узла ---" ;;
    st_node_heading) echo "--- Статус узла ---" ;;
    st_enrolled_line) echo "  Регистр.: %s" ;;
    *) t_en "$1" ;;
  esac
}

t() {
  case $LANG_CODE in
    zh) t_zh "$1" ;;
    ru) t_ru "$1" ;;
    *) t_en "$1" ;;
  esac
}

tf() {
  local key=$1 fmt
  shift
  fmt=$(t "$key")
  # shellcheck disable=SC2059 # format string comes from the local i18n catalog
  printf "$fmt" "$@"
}


# --- module: 60-menu-ops.sh ---
# --- Status detection & UI helpers ------------------------------------------

menu_bin_ver() {
  local bin=$1 out=""
  [ -x "$bin" ] || return 1
  out=$("$bin" -version 2>/dev/null | awk '{print $2}' | head -n 1) || out=""
  [ -n "$out" ] || out="unknown"
  printf '%s' "$out"
}

menu_svc_state() {
  local svc=$1 raw=""
  if [ -n "$R" ]; then
    if [ -f "$UNIT_DIR/$svc.service" ]; then t state_installed; else t state_not_installed; fi
    return 0
  fi
  # is-active prints "inactive" itself and exits non-zero, so do not echo again.
  raw=$(systemctl is-active "$svc" 2>/dev/null || true)
  [ -n "$raw" ] || raw="inactive"
  case $raw in
    active) t state_active ;;
    inactive) t state_inactive ;;
    *) echo "$raw" ;;
  esac
}

menu_status_line() {
  local pbin=$PREFIX/paqet-panel/bin/paqet-panel nbin=$PREFIX/paqet-node/bin/paqet-node
  local pver="" nver="" ppart="" npart=""
  if [ -x "$pbin" ]; then
    pver=$(menu_bin_ver "$pbin")
    ppart="$(t status_panel) $pver ($(menu_svc_state paqet-panel))"
  fi
  if [ -x "$nbin" ]; then
    nver=$(menu_bin_ver "$nbin")
    npart="$(t status_node) $nver ($(menu_svc_state paqet-node))"
  fi
  if [ -n "$ppart" ] && [ -n "$npart" ]; then
    printf '%s | %s' "$ppart" "$npart"
  elif [ -n "$ppart" ]; then
    printf '%s' "$ppart"
  elif [ -n "$npart" ]; then
    printf '%s' "$npart"
  else
    t status_none
  fi
}

menu_header() {
  local subtitle=${1:-}
  printf '\n%s========================================%s\n' "$C1" "$C0" >&2
  printf '%s  %s%s%s\n' "$C1" "$(t title)" "${subtitle:+ - $subtitle}" "$C0" >&2
  printf '  %s: %s%s%s\n' "$(t status_label)" "$C3" "$(menu_status_line)" "$C0" >&2
  printf '%s========================================%s\n' "$C1" "$C0" >&2
  if [ -x "$PREFIX/paqet-panel/bin/paqet-panel" ] && [ -x "$PREFIX/paqet-node/bin/paqet-node" ]; then
    printf '%s  %s%s\n' "$C4" "$(t coinstall_warn)" "$C0" >&2
  fi
}

menu_run_action() {
  local rc=0
  set +e
  (
    set -e
    "$@"
  )
  rc=$?
  set -e
  if [ "$rc" -ne 0 ]; then
    printf '%s%s%s\n' "$C5" "$(tf action_failed "$rc")" "$C0" >&2
    [ -z "${LOG_FILE:-}" ] || printf '%s\n' "$(tf log_label "$LOG_FILE")" >&2
  fi
  return 0
}

menu_svc_user() {
  local role=$1 def="paqet-$1"
  if [ -f "$UNIT_DIR/paqet-$role.service" ] && grep -q '^User=root$' "$UNIT_DIR/paqet-$role.service"; then
    echo "root"
  else
    echo "$def"
  fi
}

menu_panel_run_as() {
  local bin=$PREFIX/paqet-panel/bin/paqet-panel svc_u
  svc_u=$(menu_svc_user panel)
  if [ -n "$R" ] || [ "$svc_u" = root ] || [ "$(id -u)" != 0 ]; then
    "$bin" "$@"
  elif command -v runuser >/dev/null; then
    runuser -u "$svc_u" -- "$bin" "$@"
  else
    "$bin" "$@"
  fi
}

menu_ensure_cap_bind() {
  local unit=$1 port=$2 changed=0
  if [ "$((10#$port))" -lt 1024 ] && [ -f "$unit" ]; then
    if ! grep -qx 'AmbientCapabilities=CAP_NET_BIND_SERVICE' "$unit"; then
      sed -i '/^\[Service\]/a AmbientCapabilities=CAP_NET_BIND_SERVICE' "$unit"
      changed=1
    fi
    if grep -qx 'CapabilityBoundingSet=' "$unit"; then
      sed -i 's/^CapabilityBoundingSet=$/CapabilityBoundingSet=CAP_NET_BIND_SERVICE/' "$unit"
      changed=1
    elif grep -Eq '^CapabilityBoundingSet=' "$unit" && ! grep -Eq '^CapabilityBoundingSet=.*\bCAP_NET_BIND_SERVICE\b' "$unit"; then
      sed -i 's/^CapabilityBoundingSet=\(.*\)$/CapabilityBoundingSet=\1 CAP_NET_BIND_SERVICE/' "$unit"
      changed=1
    fi
    if [ "$changed" = 1 ]; then
      [ -n "$R" ] || systemctl daemon-reload >/dev/null 2>&1 || true
    fi
  fi
}

# --- Backups, retention (keep last 5), health check & rollback --------------

installer_backup() {
  local role=$1 reason=${2:-change} ts bdir bin etc unit data db seq=1
  ts=$(date -u +%Y%m%dT%H%M%SZ)
  bdir=$R/var/backups/paqet-installer/${ts}-${role}
  while [ -e "$bdir" ]; do
    seq=$((seq + 1))
    bdir=$R/var/backups/paqet-installer/${ts}-${seq}-${role}
  done
  mkdir -p "$bdir"
  chmod 0700 "$bdir" 2>/dev/null || true
  bin=$PREFIX/paqet-$role/bin/paqet-$role
  etc=$ETC/paqet-$role
  unit=$UNIT_DIR/paqet-$role.service
  data=$VAR/paqet-$role
  if [ -f "$bin" ]; then cp -a "$bin" "$bdir/paqet-$role"; fi
  if [ -f "$PREFIX/paqet-$role/bin/update-guard.sh" ]; then
    cp -a "$PREFIX/paqet-$role/bin/update-guard.sh" "$bdir/update-guard.sh"
  fi
  if [ -d "$etc" ]; then cp -a "$etc" "$bdir/etc"; fi
  if [ -f "$unit" ]; then cp -a "$unit" "$bdir/paqet-$role.service"; fi
  if [ "$role" = panel ]; then
    data=$(panel_yaml_data_dir "$etc/panel.yaml" "$data")
    db=$data/panel.db
    if [ -f "$db" ]; then
      if command -v sqlite3 >/dev/null 2>&1 && sqlite3 "$db" ".backup '$bdir/panel.db'" 2>/dev/null; then
        :
      elif command -v python3 >/dev/null 2>&1 && python3 -c 'import sqlite3,sys; s=sqlite3.connect(sys.argv[1]); d=sqlite3.connect(sys.argv[2]); s.backup(d); d.close(); s.close()' "$db" "$bdir/panel.db" 2>/dev/null; then
        :
      else
        cp -a "$db" "$bdir/panel.db"
        [ ! -f "$db-wal" ] || cp -a "$db-wal" "$bdir/panel.db-wal"
        [ ! -f "$db-shm" ] || cp -a "$db-shm" "$bdir/panel.db-shm"
      fi
    fi
    if [ -d "$data/pki" ]; then cp -a "$data/pki" "$bdir/pki"; fi
  fi
  {
    printf 'role=%s\n' "$role"
    printf 'version=%s\n' "$(menu_bin_ver "$bin" 2>/dev/null || echo unknown)"
    printf 'timestamp=%s\n' "$ts"
    printf 'reason=%s\n' "$reason"
  } >"$bdir/meta.txt"
  local old
  old=$(find "$R/var/backups/paqet-installer" -mindepth 1 -maxdepth 1 -type d -name "*-${role}" 2>/dev/null | sort -r | tail -n +6 || true)
  if [ -n "$old" ]; then
    printf '%s\n' "$old" | while IFS= read -r d; do
      [ -n "$d" ] && rm -rf -- "$d"
    done
  fi
  say "$(tf backup_saved "$bdir")"
  printf '%s' "$bdir"
}

check_service_health() {
  local role=$1 expect_ver=${2:-} got_ver=""
  local bin=$PREFIX/paqet-$role/bin/paqet-$role
  [ -x "$bin" ] || { warn "$(tf health_missing "$bin")"; return 1; }
  got_ver=$(menu_bin_ver "$bin" 2>/dev/null || echo "")
  if [ -n "$expect_ver" ] && [ -n "$got_ver" ] && [ "$got_ver" != "unknown" ]; then
    local e1=${expect_ver#v} g1=${got_ver#v}
    if [ "$e1" != "$g1" ]; then
      warn "$(tf health_ver_mismatch "$expect_ver" "$got_ver")"
      return 1
    fi
  fi
  if [ -n "$R" ]; then
    return 0
  fi
  local spec="" scheme="" host="" port="" acme_dom="" url="" need_http=0
  if [ "$role" = panel ] && [ -f "$ETC/paqet-panel/panel.yaml" ] && command -v curl >/dev/null 2>&1; then
    spec=$(panel_health_probe_spec "$ETC/paqet-panel/panel.yaml")
    IFS='|' read -r scheme host port acme_dom <<EOF
$spec
EOF
    if [ -n "$acme_dom" ]; then
      url="https://$acme_dom:$port/healthz"
    else
      url="$scheme://$host:$port/healthz"
    fi
    need_http=1
  fi
  local i=0 active=0 http_ok=0
  while [ "$i" -lt 15 ]; do
    if systemctl is-active --quiet "paqet-$role"; then
      active=1
      if [ "$need_http" != 1 ]; then
        http_ok=1
        break
      fi
      if [ -n "$acme_dom" ]; then
        if curl -fsSk --max-time 2 --resolve "$acme_dom:$port:$host" "$url" >/dev/null 2>&1; then
          http_ok=1
          break
        fi
      elif curl -fsSk --max-time 2 "$url" >/dev/null 2>&1; then
        http_ok=1
        break
      fi
    fi
    sleep 1
    i=$((i + 1))
  done
  if [ "$active" != 1 ]; then
    warn "$(tf health_not_active "$role")"
    return 1
  fi
  if [ "$need_http" = 1 ] && [ "$http_ok" != 1 ]; then
    warn "$(tf health_url_fail "$url")"
    return 1
  fi
  return 0
}

# rollback_from_backup ROLE DIR [DB]: always starts the service again; 1 when
# a file could not be put back.
rollback_from_backup() {
  local role=$1 bdir=$2 restore_db=${3:-0} bad=0
  local bin=$PREFIX/paqet-$role/bin/paqet-$role etc=$ETC/paqet-$role unit=$UNIT_DIR/paqet-$role.service data=$VAR/paqet-$role
  warn "$(tf rollback_start "$role" "$bdir")"
  [ -n "$R" ] || systemctl stop "paqet-$role" >/dev/null 2>&1 || true
  if [ -f "$bdir/paqet-$role" ]; then cp -a "$bdir/paqet-$role" "$bin" || bad=1; fi
  if [ -f "$bdir/update-guard.sh" ]; then cp -a "$bdir/update-guard.sh" "$PREFIX/paqet-$role/bin/update-guard.sh" || bad=1; fi
  if [ -d "$bdir/etc" ]; then
    mkdir -p "$etc" || bad=1
    cp -a "$bdir/etc"/. "$etc/" || bad=1
  fi
  if [ -f "$bdir/paqet-$role.service" ]; then cp -a "$bdir/paqet-$role.service" "$unit" || bad=1; fi
  if [ "$role" = panel ] && [ "$restore_db" = 1 ] && [ -f "$bdir/panel.db" ]; then
    data=$(panel_yaml_data_dir "$etc/panel.yaml" "$data")
    local db=$data/panel.db owner=""
    [ ! -e "$db" ] || owner=$(stat -c '%u:%g' "$db" 2>/dev/null || true)
    if [ -z "$owner" ]; then
      local svc_u
      svc_u=$(menu_svc_user panel)
      owner="$svc_u:$svc_u"
    fi
    # copy first, so a full disk leaves the current database alone
    if cp -a "$bdir/panel.db" "$db.new" && rm -f -- "$db-wal" "$db-shm" && mv -f -- "$db.new" "$db"; then
      [ ! -f "$bdir/panel.db-wal" ] || cp -a "$bdir/panel.db-wal" "$db-wal" || bad=1
      [ ! -f "$bdir/panel.db-shm" ] || cp -a "$bdir/panel.db-shm" "$db-shm" || bad=1
      say "$(tf rollback_db "$bdir/panel.db")"
    else
      rm -f -- "$db.new" || true
      bad=1
    fi
    if [ -n "$owner" ] && [ -z "$R" ]; then
      chown "$owner" "$db" 2>/dev/null || true
      [ ! -e "$db-wal" ] || chown "$owner" "$db-wal" 2>/dev/null || true
      [ ! -e "$db-shm" ] || chown "$owner" "$db-shm" 2>/dev/null || true
    fi
  fi
  if [ -z "$R" ]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl restart "paqet-$role" >/dev/null 2>&1 || true
  fi
  if [ "$bad" = 1 ]; then
    warn "$(tf rollback_partial "$bdir")"
    return 1
  fi
  say "$(t rollback_done)"
}

# --- Source selection & version comparison ----------------------------------

menu_compare_ver() {
  local cur=${1#v} tgt=${2#v}
  if [ -z "$cur" ] || [ -z "$tgt" ] || [ "$cur" = unknown ] || [ "$tgt" = unknown ]; then
    echo unknown
    return 0
  fi
  if [ "$cur" = "$tgt" ]; then
    echo same
  elif ver_gt "$tgt" "$cur"; then
    echo upgrade
  else
    echo downgrade
  fi
}

menu_cmp_label() {
  case $1 in
    upgrade) t cmp_upgrade ;;
    downgrade) t cmp_downgrade ;;
    same) t cmp_same ;;
    *) t cmp_unknown ;;
  esac
}

menu_pick_url_or_local() {
  local choice p
  FROM_DIR=""
  URL_SRC=""
  URL_SHA256=""
  printf '\n%s\n' "$(t src_heading)" >&2
  printf '  1) %s\n' "$(t src_url)" >&2
  printf '  2) %s\n' "$(t src_local)" >&2
  printf '  0) %s\n' "$(t cancel)" >&2
  choice=$(wiz_ask "$(t src_fallback_prompt)" "0")
  case $choice in
    0) return 1 ;;
    1)
      URL_SRC=$(wiz_ask "$(t src_url_prompt)" "")
      [ -n "$URL_SRC" ] || return 1
      case $URL_SRC in
        https://* | http://127.0.0.1* | http://localhost*) ;;
        *) warn "$(t src_url_https)"; return 1 ;;
      esac
      ;;
    2)
      p=$(wiz_ask "$(t src_local_prompt)" "")
      [ -n "$p" ] || return 1
      [ -e "$p" ] || { warn "$(tf src_not_found "$p")"; return 1; }
      FROM_DIR=$p
      ;;
    *)
      warn "$(t invalid_choice)"
      return 1
      ;;
  esac
  return 0
}

menu_pick_source() {
  local def_repo=${1:-$DEFAULT_REPO} choice repo_in tags_json tags=() i t_pick p
  FROM_DIR=""
  URL_SRC=""
  URL_SHA256=""
  TAG=""
  REPO=$def_repo
  printf '\n%s\n' "$(t src_heading)" >&2
  printf '  1) %s\n' "$(tf src_github "$def_repo")" >&2
  printf '  2) %s\n' "$(t src_url)" >&2
  printf '  3) %s\n' "$(t src_local)" >&2
  printf '  0) %s\n' "$(t cancel)" >&2
  choice=$(wiz_ask "$(t src_prompt)" "1")
  case $choice in
    0) return 1 ;;
    1)
      repo_in=$(wiz_ask "$(t src_repo_prompt)" "$def_repo")
      [[ $repo_in =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { warn "$(tf src_bad_repo "$repo_in")"; return 1; }
      REPO=$repo_in
      REPO_SET=1
      tags_json=$(curl -fsSL --proto '=https,http' -H 'Accept: application/json' "$API/repos/$REPO/releases?per_page=15" 2>/dev/null || true)
      if [ -n "$tags_json" ]; then
        while IFS= read -r tg; do
          [ -n "$tg" ] && tags+=("$tg")
        done < <(printf '%s' "$tags_json" | sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 15)
      fi
      if [ "${#tags[@]}" -gt 0 ]; then
        printf '%s\n' "$(tf src_avail_ver "$REPO")" >&2
        printf '  0) %s\n' "$(tf src_latest "${tags[0]}")" >&2
        i=1
        for tg in "${tags[@]}"; do
          printf '  %d) %s\n' "$i" "$tg" >&2
          i=$((i + 1))
        done
        t_pick=$(wiz_ask "$(t src_ver_pick)" "0")
        if [ "$t_pick" = 0 ] || [ -z "$t_pick" ]; then
          TAG=""
        elif [[ $t_pick =~ ^[0-9]+$ ]] && [ "$t_pick" -ge 1 ] && [ "$t_pick" -le "${#tags[@]}" ]; then
          TAG=${tags[$((t_pick - 1))]}
        else
          TAG=$t_pick
        fi
      else
        TAG=$(wiz_ask "$(t src_ver_tag)" "")
      fi
      ;;
    2)
      URL_SRC=$(wiz_ask "$(t src_url_prompt)" "")
      [ -n "$URL_SRC" ] || return 1
      case $URL_SRC in
        https://* | http://127.0.0.1* | http://localhost*) ;;
        *) warn "$(t src_url_https)"; return 1 ;;
      esac
      ;;
    3)
      p=$(wiz_ask "$(t src_local_prompt)" "")
      [ -n "$p" ] || return 1
      [ -e "$p" ] || { warn "$(tf src_not_found "$p")"; return 1; }
      FROM_DIR=$p
      ;;
    *)
      warn "$(t invalid_choice)"
      return 1
      ;;
  esac
  return 0
}

menu_target_ver_from_dir() {
  local dir=$1 role=$2 v=""
  if [ -f "$dir/TAG" ]; then
    v=$(head -n 1 "$dir/TAG" 2>/dev/null || true)
  fi
  if [ -z "$v" ] && [ -x "$dir/paqet-$role-linux-$ARCH" ]; then
    v=$("$dir/paqet-$role-linux-$ARCH" -version 2>/dev/null | awk '{print $2}' | head -n 1 || true)
  fi
  if [ -z "$v" ] && [ -n "$TAG" ]; then
    v=$TAG
  fi
  printf '%s' "${v:-unknown}"
}

# --- Core version management (9 supported cores) ----------------------------

core_github_repo() {
  case $1 in
    paqet) echo "${CORE_REPO:-hanselime/paqet}" ;;
    gost2) echo "ginuerzh/gost" ;;
    gost3) echo "go-gost/gost" ;;
    backpack) echo "AminMGMT/BackPack" ;;
    rathole) echo "rathole-org/rathole" ;;
    wattun) echo "JohnWatsoon/WatTunnel" ;;
    rakhsh) echo "CluvexStudio/rakhsh" ;;
    ctunnel) echo "CIAUB/C-Tunnel" ;;
    waterwall) echo "radkesvat/WaterWall" ;;
    *) return 1 ;;
  esac
}

core_binary_name() {
  case $1 in
    paqet) echo "paqet" ;;
    gost2 | gost3) echo "gost" ;;
    backpack) echo "backpack" ;;
    rathole) echo "rathole" ;;
    wattun) echo "wattun" ;;
    rakhsh) echo "rakhsh" ;;
    ctunnel) echo "ctunnel-engine" ;;
    waterwall) echo "Waterwall" ;;
    *) return 1 ;;
  esac
}

core_sums_asset() {
  case $1 in
    gost2 | gost3) echo "checksums.txt" ;;
    *) echo "SHA256SUMS" ;;
  esac
}

core_asset_name() {
  local core=$1 tag=$2 carch=$3
  local ver=${tag#v}
  case $core in
    paqet) echo "paqet-linux-$carch" ;;
    gost2 | gost3) echo "gost_${ver}_linux_${carch}.tar.gz" ;;
    backpack)
      local ba=$carch; [ "$ba" = armv7 ] && ba=armv7
      echo "backpack_linux_${ba}.tar.gz" ;;
    rathole)
      case $carch in
        arm64) echo "rathole-aarch64-unknown-linux-musl.zip" ;;
        armv7) echo "rathole-armv7-unknown-linux-musleabihf.zip" ;;
        *) echo "rathole-x86_64-unknown-linux-gnu.zip" ;;
      esac ;;
    wattun) echo "wattun-linux-$carch" ;;
    rakhsh)
      case $carch in
        arm64) echo "rakhsh-aarch64-unknown-linux-musl" ;;
        armv7) echo "rakhsh-armv7-unknown-linux-musleabihf" ;;
        386) echo "rakhsh-i686-unknown-linux-musl" ;;
        riscv64) echo "rakhsh-riscv64gc-unknown-linux-musl" ;;
        *) echo "rakhsh-x86_64-unknown-linux-musl" ;;
      esac ;;
    ctunnel) echo "ctunnel-engine-linux-$carch" ;;
    waterwall)
      case $carch in
        arm64) echo "Waterwall-linux-gcc-arm64-old-cpu.zip" ;;
        *) echo "Waterwall-linux-gcc-x64-old-cpu.zip" ;;
      esac ;;
    *) return 1 ;;
  esac
}

# core_release_assets RJSON: print unique asset filenames from release.json.
core_release_assets() {
  local rjson=$1
  grep -o '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*"' "$rjson" |
    sed 's/.*"http[^"]*\/\([^"/]*\)"$/\1/' | awk '!seen[$0]++' || true
}

# core_pick_asset CORE TAG ARCH RJSON: choose the unique Linux/ARCH release
# asset for CORE. Returns 0 + prints asset name; 2 = none matched; 3 = ambiguous
# (matched candidates printed to stderr).
core_pick_asset() {
  local core=$1 tag=$2 carch=$3 rjson=$4
  local primary assets=() a lower cands=() narrow=()
  primary=$(core_asset_name "$core" "$tag" "$carch") || return 2
  while IFS= read -r a; do
    [ -n "$a" ] && assets+=("$a")
  done < <(core_release_assets "$rjson")
  [ "${#assets[@]}" -gt 0 ] || return 2

  # Step 1: exact primary upstream asset name.
  for a in "${assets[@]}"; do
    if [ "$a" = "$primary" ]; then
      printf '%s\n' "$a"
      return 0
    fi
  done

  # Step 2: match Linux + core prefix + carch alias with token boundaries.
  local core_re="" arch_re=""
  case $core in
    paqet) core_re='^paqet([-_.]|$)' ;;
    gost2 | gost3) core_re='^gost([-_.]|$)' ;;
    backpack) core_re='^backpack([-_.]|$)' ;;
    rathole) core_re='^rathole([-_.]|$)' ;;
    wattun) core_re='^wattun(nel)?([-_.]|$)' ;;
    rakhsh) core_re='^rakhsh([-_.]|$)' ;;
    ctunnel) core_re='^ctunnel([-_.]|$)' ;;
    waterwall) core_re='^waterwall([-_.]|$)' ;;
    *) return 2 ;;
  esac
  case $carch in
    amd64) arch_re='(^|[-_.])(amd64|x86_64|x64)([-_.]|$)' ;;
    arm64) arch_re='(^|[-_.])(arm64|aarch64)([-_.]|$)' ;;
    armv7) arch_re='(^|[-_.])(armv7|armv7l|arm32|armhf|armv7a)([-_.]|$)' ;;
    386) arch_re='(^|[-_.])(386|i686|i386|x86)([-_.]|$)' ;;
    riscv64) arch_re='(^|[-_.])(riscv64|riscv64gc)([-_.]|$)' ;;
    *) return 2 ;;
  esac

  for a in "${assets[@]}"; do
    lower=$(printf '%s' "$a" | tr '[:upper:]' '[:lower:]')
    case $lower in
      *.sha256 | *.sha256sum | *.sha512 | *.sig | *.asc | *.md5 | *.txt | *.exe | *.deb | *.rpm | *.apk | *.json | *.sbom | *.pem | *.pub | *sha256sums* | *checksums*)
        continue ;;
      *darwin* | *macos* | *osx* | *windows* | *win32* | *win64* | *freebsd* | *openbsd* | *netbsd* | *android* | *ios*)
        continue ;;
    esac
    [[ $lower == *linux* ]] || continue
    [[ $lower =~ $core_re ]] || continue
    [[ $lower =~ $arch_re ]] || continue
    cands+=("$a")
  done

  if [ "${#cands[@]}" -eq 0 ]; then
    return 2
  fi
  if [ "${#cands[@]}" -eq 1 ]; then
    printf '%s\n' "${cands[0]}"
    return 0
  fi

  # Step 3: narrow safe core-specific preferences before declaring ambiguity.
  case $core in
    ctunnel)
      for a in "${cands[@]}"; do
        [[ $a == ctunnel-engine* ]] && narrow+=("$a")
      done
      ;;
    waterwall)
      for a in "${cands[@]}"; do
        lower=$(printf '%s' "$a" | tr '[:upper:]' '[:lower:]')
        [[ $lower == *gcc*old-cpu* ]] && narrow+=("$a")
      done
      ;;
    rathole)
      for a in "${cands[@]}"; do
        lower=$(printf '%s' "$a" | tr '[:upper:]' '[:lower:]')
        if [ "$carch" = amd64 ]; then
          [[ $lower == *gnu* ]] && narrow+=("$a")
        else
          [[ $lower == *musl* ]] && narrow+=("$a")
        fi
      done
      ;;
  esac
  if [ "${#narrow[@]}" -eq 1 ]; then
    printf '%s\n' "${narrow[0]}"
    return 0
  fi

  # If exactly 2 candidates are <base> and <base>.<archive>, prefer the archive.
  if [ "${#cands[@]}" -eq 2 ]; then
    local b0=${cands[0]} b1=${cands[1]}
    b0=${b0%.tar.gz}; b0=${b0%.tgz}; b0=${b0%.tar.xz}; b0=${b0%.txz}; b0=${b0%.zip}; b0=${b0%.gz}
    b1=${b1%.tar.gz}; b1=${b1%.tgz}; b1=${b1%.tar.xz}; b1=${b1%.txz}; b1=${b1%.zip}; b1=${b1%.gz}
    if [ "$b0" = "$b1" ]; then
      if [ "$b0" != "${cands[0]}" ]; then
        printf '%s\n' "${cands[0]}"
        return 0
      elif [ "$b1" != "${cands[1]}" ]; then
        printf '%s\n' "${cands[1]}"
        return 0
      fi
    fi
  fi

  for a in "${cands[@]}"; do
    printf '  - %s\n' "$a" >&2
  done
  return 3
}

core_list_installed() {
  local core=$1 bin d v out=""
  bin=$(core_binary_name "$core") || return 0
  for d in "$VERSIONS_DIR/$core"/*; do
    [ -d "$d" ] || continue
    v=$(basename "$d")
    [ "$v" = links ] && continue
    if [ -x "$d/$bin" ]; then
      out="${out:+$out, }$v"
    fi
  done
  if [ -n "$out" ]; then
    printf '%s' "$out"
  else
    t none_word
  fi
}

# unit_uses_dir DIR: prints the first service that starts something in DIR
# (its unit file or a drop-in of it, also through a symlink); 1 = none.
unit_uses_dir() {
  local dir=$1 f w b
  local units=$R/etc/systemd/system
  for f in "$units"/*.service "$units"/*.service.d/*.conf; do
    [ -f "$f" ] || continue
    while read -r w; do
      w=${w#"${w%%[!-+!:@|\"\']*}"}
      w=${w%%[[:space:]\"\']*}
      case $w in /*) ;; *) continue ;; esac
      for b in "$R$w" "$(readlink -f "$R$w" 2>/dev/null || true)" "$R$(readlink "$R$w" 2>/dev/null || true)"; do
        case $b in
          "$dir"/*)
            case $f in *.conf) f=${f%/*} f=${f%.d} ;; esac
            basename "$f"
            return 0
            ;;
        esac
      done
    done < <(sed -n 's/^[[:space:]]*Exec[A-Za-z]*=[[:space:]]*\(..*\)$/\1/p' "$f")
  done
  return 1
}

core_version_in_use() {
  local core=$1 ver=$2 l target ver_esc unit
  local st=$VERSIONS_DIR/$core/state.json
  for l in "$VERSIONS_DIR/$core/links"/*; do
    [ -L "$l" ] || continue
    target=$(readlink -f "$l" 2>/dev/null || readlink "$l" 2>/dev/null || true)
    case $target in
      *"/$core/$ver/"*)
        tf cores_use_tunnel "$(basename "$l")"
        return 0
        ;;
    esac
  done
  if [ -f "$st" ]; then
    ver_esc=$(printf '%s' "$ver" | sed 's/[.[\\*^$+?(){}|]/\\&/g')
    if grep -Eq "\"default\"[[:space:]]*:[[:space:]]*\"$ver_esc\"" "$st"; then
      t cores_use_default
      return 0
    fi
    if grep -Eq ":[[:space:]]*\"$ver_esc\"" "$st"; then
      t cores_use_state
      return 0
    fi
  fi
  # a service of this server may name the binary itself (made by hand or by
  # another tool, or pinned to this version)
  if unit=$(unit_uses_dir "$VERSIONS_DIR/$core/$ver"); then
    tf cores_use_tunnel "$unit"
    return 0
  fi
  return 1
}

menu_core_fetch_sums() {
  local cwork=$1 core=$2 asset=$3
  local s primary
  primary=$(core_sums_asset "$core")
  for s in "$primary" SHA256SUMS checksums.txt sha256sums.txt; do
    [ -n "$s" ] || continue
    download_asset "$cwork" "$s" optional
    if [ -f "$cwork/$s" ]; then
      [ "$s" = SHA256SUMS ] || cp "$cwork/$s" "$cwork/SHA256SUMS"
      return 0
    fi
  done
  download_asset "$cwork" "${asset}.sha256" optional
  if [ -f "$cwork/${asset}.sha256" ]; then
    local h
    h=$(awk '{print $1; exit}' "$cwork/${asset}.sha256")
    if [[ $h =~ ^[0-9a-fA-F]{64}$ ]]; then
      printf '%s  %s\n' "$h" "$asset" >"$cwork/SHA256SUMS"
    fi
  fi
}

menu_core_install() {
  local core=$1 bin repo cwork rc=0
  bin=$(core_binary_name "$core") || return 1
  repo=$(core_github_repo "$core") || return 1
  ARCH=$(detect_arch) || { warn "$(t cores_arch_err)"; return 1; }
  menu_pick_source "$repo" || return 0
  cwork=$(mktemp -d "$TMP/core-${core}.XXXXXX")
  _menu_core_install_work "$core" "$bin" "$cwork" || rc=$?
  rm -rf -- "$cwork"
  return "$rc"
}

_menu_core_install_work() {
  local core=$1 bin=$2 cwork=$3 src_file="" ver="" dest_dir found="" d

  if [ -z "$URL_SRC" ] && [ -z "$FROM_DIR" ]; then
    local url asset="" pick_rc=0
    if [ -n "$TAG" ]; then
      url="$API/repos/$REPO/releases/tags/$TAG"
    else
      url="$API/repos/$REPO/releases/latest"
    fi
    curl -fsSL --proto '=https,http' -H 'Accept: application/json' -o "$cwork/release.json" "$url" || { warn "$(tf cores_fetch_fail "$url")"; return 1; }
    ver=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$cwork/release.json" | head -n 1)
    [ -n "$ver" ] || { warn "$(tf cores_no_release "$REPO")"; return 1; }
    set +e
    asset=$(core_pick_asset "$core" "$ver" "$ARCH" "$cwork/release.json")
    pick_rc=$?
    set -e
    if [ "$pick_rc" -eq 0 ] && [ -n "$asset" ]; then
      menu_core_fetch_sums "$cwork" "$core" "$asset"
      download_asset "$cwork" "$asset"
      verify_file_sha256 "$cwork" "$asset" "$URL_SHA256"
      src_file="$cwork/$asset"
    else
      if [ "$pick_rc" -eq 3 ]; then
        warn "$(tf cores_ambig_asset "$ARCH" "$core" "$REPO" "$ver")"
      else
        warn "$(tf cores_no_asset "$ARCH" "$core" "$REPO" "$ver")"
      fi
      menu_pick_url_or_local || return 0
      ver=""
    fi
  fi

  if [ -n "$URL_SRC" ]; then
    local base
    base=$(basename "${URL_SRC%%\?*}")
    curl -fsSL --proto '=https,http' -o "$cwork/$base" "$URL_SRC" || { warn "$(tf cores_dl_fail "$URL_SRC")"; return 1; }
    curl -fsSL --proto '=https,http' -o "$cwork/SHA256SUMS" "${URL_SRC%/*}/SHA256SUMS" 2>/dev/null || rm -f "$cwork/SHA256SUMS"
    verify_file_sha256 "$cwork" "$base" "$URL_SHA256"
    src_file="$cwork/$base"
    ver=$(wiz_ask "$(t cores_ver_label)" "")
  elif [ -n "$FROM_DIR" ]; then
    if [ -d "$FROM_DIR" ]; then
      if [ -f "$FROM_DIR/$bin" ]; then
        src_file="$FROM_DIR/$bin"
      else
        src_file=$(find "$FROM_DIR" -maxdepth 1 -type f ! -name 'SHA256SUMS*' | head -n 1 || true)
      fi
      [ -n "$src_file" ] || { warn "$(tf cores_no_file "$FROM_DIR")"; return 1; }
      cp -- "$src_file" "$cwork/$(basename "$src_file")"
      [ ! -f "$FROM_DIR/SHA256SUMS" ] || cp -- "$FROM_DIR/SHA256SUMS" "$cwork/SHA256SUMS"
      verify_file_sha256 "$cwork" "$(basename "$src_file")" "$URL_SHA256"
      src_file="$cwork/$(basename "$src_file")"
    else
      local base
      base=$(basename "$FROM_DIR")
      cp -- "$FROM_DIR" "$cwork/$base"
      [ ! -f "$(dirname "$FROM_DIR")/SHA256SUMS" ] || cp -- "$(dirname "$FROM_DIR")/SHA256SUMS" "$cwork/SHA256SUMS"
      verify_file_sha256 "$cwork" "$base" "$URL_SHA256"
      src_file="$cwork/$base"
    fi
    ver=$(wiz_ask "$(t cores_ver_label)" "")
  fi

  ver=$(printf '%s' "$ver" | tr -cd 'A-Za-z0-9._+-')
  case $ver in
    "" | .* ) warn "$(t cores_ver_req)"; return 1 ;;
  esac
  case $src_file in
    *.tar.xz | *.txz | *.tar.gz | *.tgz | *.zip)
      mkdir -p "$cwork/ext"
      unpack_archive_into "$src_file" "$cwork/ext" || { warn "$(tf cores_extract_fail "$(basename "$src_file")")"; return 1; }
      found=$(find "$cwork/ext" -type f -name "$bin" | head -n 1 || true)
      if [ -z "$found" ]; then
        found=$(find "$cwork/ext" -type f \( -name "${bin}*" -o -name "${core}*" \) \
          ! -name '*.md' ! -name '*.txt' ! -name '*.toml' ! -name '*.yaml' ! -name '*.yml' \
          ! -name '*.json' ! -name '*.example' ! -name 'LICENSE*' ! -name 'README*' | head -n 1 || true)
      fi
      [ -n "$found" ] || { warn "$(tf cores_bin_missing "$bin")"; return 1; }
      src_file=$found
      ;;
    *.gz)
      mkdir -p "$cwork/ext"
      gzip -dc "$src_file" >"$cwork/ext/$bin" || { warn "$(tf cores_extract_fail "$(basename "$src_file")")"; return 1; }
      src_file="$cwork/ext/$bin"
      ;;
  esac
  dest_dir="$VERSIONS_DIR/$core/$ver"
  for d in "$VERSIONS_DIR" "$VERSIONS_DIR/$core" "$dest_dir"; do
    [ -d "$d" ] || run install -d -m 0755 -o root -g root "$d"
  done
  run install -m 0755 "$src_file" "$dest_dir/$bin"
  menu_core_perms
  say "$(tf cores_installed "$core" "$ver" "$dest_dir/$bin")"
}

# menu_core_perms: the versions tree belongs to the service that manages it
# (panel, or node when there is no panel), as after an installer run; a tree
# owned by root would stop "Install core" in the panel. root keeps it only
# when neither is installed.
menu_core_perms() (
  if [ -f "$UNIT_DIR/paqet-panel.service" ]; then
    PROGRAM=panel
  elif [ -f "$UNIT_DIR/paqet-node.service" ]; then
    PROGRAM=node
  else
    return 0
  fi
  SVC_USER=$(menu_svc_user "$PROGRAM")
  AS_ROOT=0
  [ "$SVC_USER" != root ] || AS_ROOT=1
  fix_core_perms
)

menu_core_remove() {
  local core=$1 bin d vers=() i pick ver why=""
  bin=$(core_binary_name "$core") || return 1
  for d in "$VERSIONS_DIR/$core"/*; do
    [ -d "$d" ] || continue
    ver=$(basename "$d")
    [ "$ver" = links ] && continue
    [ -x "$d/$bin" ] && vers+=("$ver")
  done
  if [ "${#vers[@]}" -eq 0 ]; then
    say "$(tf cores_none_remove "$core")"
    return 0
  fi
  printf '%s\n' "$(tf cores_list_title "$core")" >&2
  i=1
  for ver in "${vers[@]}"; do
    printf '  %d) %s\n' "$i" "$ver" >&2
    i=$((i + 1))
  done
  pick=$(wiz_ask "$(tf cores_pick_remove "${#vers[@]}")" "0")
  [ "$pick" != 0 ] || return 0
  if ! [[ $pick =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "${#vers[@]}" ]; then warn "$(t invalid_choice)"; return 1; fi
  ver=${vers[$((pick - 1))]}
  if why=$(core_version_in_use "$core" "$ver"); then
    warn "$(tf cores_in_use "$core" "$ver" "$why")"
    return 1
  fi
  if wiz_yn "$(tf cores_confirm_rm "$core" "$ver" "$VERSIONS_DIR/$core/$ver")" "n"; then
    run rm -rf -- "$VERSIONS_DIR/$core/$ver"
    say "$(tf cores_removed "$core" "$ver")"
  fi
}

menu_cores() {
  local list i c pick act
  # shellcheck disable=SC2206 # CORES is a space-separated list of core ids
  list=($CORES)
  while true; do
    printf '\n%s%s%s\n' "$C1" "$(t cores_heading)" "$C0" >&2
    i=1
    for c in "${list[@]}"; do
      printf '  %d) %-10s [%s]\n' "$i" "$c" "$(core_list_installed "$c")" >&2
      i=$((i + 1))
    done
    printf '  0) %s\n' "$(t back)" >&2
    pick=$(wiz_ask "$(tf cores_select "${#list[@]}")" "0")
    [ "$pick" != 0 ] || return 0
    if ! [[ $pick =~ ^[0-9]+$ ]] || [ "$pick" -lt 1 ] || [ "$pick" -gt "${#list[@]}" ]; then
      warn "$(t invalid_choice)"
      continue
    fi
    c=${list[$((pick - 1))]}
    printf '\n%s\n' "$(tf cores_header "$c" "$(core_list_installed "$c")")" >&2
    printf '  1) %s\n' "$(t cores_act_install)" >&2
    printf '  2) %s\n' "$(t cores_act_remove)" >&2
    printf '  0) %s\n' "$(t back)" >&2
    act=$(wiz_ask "$(t cores_act_prompt)" "1")
    case $act in
      1) menu_run_action menu_core_install "$c" ;;
      2) menu_run_action menu_core_remove "$c" ;;
      0) ;;
      *) warn "$(t invalid_choice)" ;;
    esac
  done
}


# --- module: 70-menu-actions.sh ---
# --- Panel submenu actions --------------------------------------------------

menu_prompt_create_admin() {
  local role_choice=${1:-} u p1 p2 role=sudo
  local etc=$ETC/paqet-panel
  [ -f "$etc/panel.yaml" ] || { warn "$(tf admin_no_yaml "$etc/panel.yaml")"; return 1; }
  u=$(wiz_ask "$(t admin_user_prompt)" "admin")
  [ -n "$u" ] || { warn "$(t admin_user_req)"; return 1; }
  if [ "$role_choice" = ask ]; then
    printf '  1) %s\n  2) %s\n  3) %s\n' "$(t admin_role_sudo)" "$(t admin_role_admin)" "$(t admin_role_viewer)" >&2
    case $(wiz_ask "$(t admin_role_prompt)" "1") in
      1) role=sudo ;;
      2) role="admin" ;;
      3) role=viewer ;;
      *) role="admin" ;;
    esac
  fi
  p1=$(wiz_secret "$(t admin_pass_prompt)")
  p2=$(wiz_secret "$(t admin_pass_confirm)")
  [ -n "$p1" ] || { warn "$(t admin_pass_empty)"; return 1; }
  [ "$p1" = "$p2" ] || { warn "$(t admin_pass_mismatch)"; return 1; }
  printf '%s\n' "$p1" | menu_panel_run_as admin create -config "$etc/panel.yaml" --username "$u" --role "$role" --password-stdin
}

# menu_sub_install ROLE MODE [SRC_DIR]: run install_panel/install_node in an
# isolated subshell so wizard/upgrade flags never leak back to the menu loop.
menu_sub_install_inner() {
  local role=$1 mode=$2 src_dir=${3:-} sub_tmp
  sub_tmp=$(mktemp -d)
  TMP=$sub_tmp
  trap 'rm -rf -- "${TMP:-}"' EXIT
  PROGRAM=$role
  if [ "$mode" = wizard ]; then
    INTERACTIVE=1
    YES=0
    run_wizard
  else
    YES=1
    FROM_DIR=$src_dir
    URL_SRC=""
  fi
  validate_args
  preflight
  if [ "$role" = panel ]; then install_panel; else install_node; fi
}

menu_sub_install() {
  (menu_sub_install_inner "$@")
}

menu_panel_install() {
  menu_pick_source "$DEFAULT_REPO" || return 0
  menu_sub_install panel wizard || return 1
  local pbin=$PREFIX/paqet-panel/bin/paqet-panel etc=$ETC/paqet-panel admins=""
  if [ "$DRY_RUN" = 0 ] && [ -x "$pbin" ] && [ -f "$etc/panel.yaml" ]; then
    admins=$(menu_panel_run_as admin list -config "$etc/panel.yaml" 2>/dev/null | tail -n +2 || true)
    if [ -z "$admins" ]; then
      if wiz_yn "$(t admin_first_prompt)" "y"; then
        menu_prompt_create_admin ""
      fi
    fi
  fi
}

menu_panel_upgrade() {
  local pbin=$PREFIX/paqet-panel/bin/paqet-panel cur_ver tgt_ver cmp cmp_lbl is_down=0 bdir dir
  [ -x "$pbin" ] || { warn "$(t panel_not_installed)"; return 1; }
  cur_ver=$(menu_bin_ver "$pbin")
  say "$(tf panel_cur_ver "$cur_ver")"
  menu_pick_source "$DEFAULT_REPO" || return 0
  ARCH=$(detect_arch) || return 1
  dir=$(fetch_release "${REPO:-local/panel}")
  get_binary "$dir" "paqet-panel-linux-$ARCH"
  tgt_ver=$(menu_target_ver_from_dir "$dir" panel)
  cmp=$(menu_compare_ver "$cur_ver" "$tgt_ver")
  cmp_lbl=$(menu_cmp_label "$cmp")
  printf '\n%s\n%s\n' "$(tf ver_current_line "$cur_ver")" "$(tf ver_target_line "$tgt_ver" "$cmp_lbl")" >&2
  if [ "$cmp" = downgrade ]; then
    is_down=1
    warn "$(tf panel_down_warn1 "$tgt_ver" "$cur_ver")"
    warn "$(t panel_down_warn2)"
    warn "$(t panel_down_warn3)"
  fi
  wiz_yn "$(tf ver_proceed "$cmp_lbl" "$cur_ver" "$tgt_ver")" "y" || return 0
  local src_dir=$dir
  [ ! -d "$FROM_DIR" ] || src_dir=$FROM_DIR
  bdir=$(installer_backup panel "$cmp-$tgt_ver")
  if menu_sub_install panel upgrade "$src_dir" && check_service_health panel "${tgt_ver#unknown}"; then
    say "$(tf panel_chg_ok "$cmp_lbl" "$tgt_ver")"
  else
    warn "$(tf panel_chg_fail "$cmp_lbl")"
    rollback_from_backup panel "$bdir" "$is_down"
    return 1
  fi
}

menu_panel_create_admin() {
  local pbin=$PREFIX/paqet-panel/bin/paqet-panel etc=$ETC/paqet-panel
  if [ ! -x "$pbin" ] || [ ! -f "$etc/panel.yaml" ]; then warn "$(t panel_not_installed)"; return 1; fi
  printf '\n%s\n' "$(t admin_cur_list)" >&2
  menu_panel_run_as admin list -config "$etc/panel.yaml" >&2 || true
  printf '\n' >&2
  menu_prompt_create_admin ask
}

# menu_tls_stash ETC: keep the copied certificate and the certbot hook until
# the panel is known to run with the new settings (menu_tls_restore ETC).
menu_tls_stash() {
  local f
  CERTBOT_HOOK=$R/etc/letsencrypt/renewal-hooks/deploy/paqet-panel.sh
  rm -rf -- "$TMP/tls-old"
  mkdir -m 0700 "$TMP/tls-old"
  for f in "$1/tls/fullchain.pem" "$1/tls/privkey.pem" "$CERTBOT_HOOK"; do
    [ ! -f "$f" ] || cp -p "$f" "$TMP/tls-old/"
  done
}

menu_tls_restore() {
  local f
  for f in "$1/tls/fullchain.pem" "$1/tls/privkey.pem" "$CERTBOT_HOOK"; do
    if [ -f "$TMP/tls-old/${f##*/}" ]; then
      cp -p "$TMP/tls-old/${f##*/}" "$f" || true
    elif [ -f "$f" ] && { [ "$f" != "$CERTBOT_HOOK" ] || grep -q 'installed by paqet-panel install.sh' "$f"; }; then
      rm -f -- "$f"
    fi
  done
}

# menu_tls_apply ETC YAML BACKUP: restart the panel with the new settings; when
# it does not come up, put the old ones back.
menu_tls_apply() {
  [ -n "$R" ] || systemctl restart paqet-panel || true
  if check_service_health panel; then return 0; fi
  cp -p "$3" "$2"
  menu_tls_restore "$1"
  [ -n "$R" ] || systemctl restart paqet-panel || true
  return 1
}

menu_panel_domain() {
  local etc=$ETC/paqet-panel yaml=$ETC/paqet-panel/panel.yaml cur_dom cur_cert cur_listen act dom email mode port bfile svc_u
  [ -f "$yaml" ] || { warn "$(tf panel_yaml_missing "$yaml")"; return 1; }
  svc_u=$(menu_svc_user panel)
  cur_listen=$(sed -n 's/^listen:[[:space:]]*"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$yaml" | head -n 1)
  cur_dom=$(sed -n 's/^[[:space:]]*domains:[[:space:]]*\["\([^"]*\)"\].*/\1/p' "$yaml" | head -n 1)
  cur_cert=$(sed -n 's/^[[:space:]]*cert_file:[[:space:]]*\(.*\)/\1/p' "$yaml" | head -n 1)
  printf '\n%s\n' "$(t dom_heading)" >&2
  printf '%s\n' "$(tf dom_listen_line "${cur_listen:-$(t unknown_word)}")" >&2
  if [ -n "$cur_dom" ]; then
    printf '%s\n' "$(tf dom_mode_acme "$cur_dom")" >&2
  elif [ -n "$cur_cert" ]; then
    printf '%s\n' "$(tf dom_mode_cert "$cur_cert")" >&2
    if [ -f "$cur_cert" ] && command -v openssl >/dev/null 2>&1; then
      printf '%s\n' "$(tf dom_expiry_line "$(openssl x509 -enddate -noout -in "$cur_cert" 2>/dev/null | sed 's/^notAfter=//' || t unknown_word)")" >&2
    fi
  else
    printf '%s\n' "$(t dom_mode_http)" >&2
  fi
  printf '\n  1) %s\n  2) %s\n  3) %s\n  4) %s\n  0) %s\n' \
    "$(t dom_act_set)" "$(t dom_act_rm)" "$(t dom_act_certbot)" "$(t dom_act_dns)" "$(t back)" >&2
  act=$(wiz_ask "$(t dom_act_prompt)" "0")
  case $act in
    0) return 0 ;;
    4)
      dom=$(wiz_ask "$(t dom_dns_prompt)" "$cur_dom")
      [ -n "$dom" ] || return 0
      if domain_points_here "$dom"; then say "$(tf dom_dns_ok "$dom")"; else warn "$(tf dom_dns_fail "$dom")"; fi
      ;;
    2)
      port=$(wiz_ask "$(t dom_http_port)" "8480")
      if ! [[ $port =~ ^[0-9]{1,5}$ ]] || [ "$((10#$port))" -lt 1 ] || [ "$((10#$port))" -gt 65535 ]; then warn "$(t dom_bad_port)"; return 1; fi
      bfile="$yaml.bak.$(date +%Y%m%d%H%M%S)"
      cp -p "$yaml" "$bfile"
      awk -v l="0.0.0.0:$port" '
        /^listen:/ { print "listen: \"" l "\""; next }
        /^tls:/ { skip = 1; next }
        skip && /^[ \t]/ { next }
        { skip = 0; print }' "$yaml" >"$TMP/panel.yaml"
      cp "$TMP/panel.yaml" "$yaml"
      menu_ensure_cap_bind "$UNIT_DIR/paqet-panel.service" "$port"
      menu_tls_stash "$etc"
      menu_tls_apply "$etc" "$yaml" "$bfile" || return 1
      drop_certbot_copy "$etc"
      say "$(tf dom_tls_removed "$port")"
      ;;
    1 | 3)
      dom=$(wiz_ask "$(t dom_name_prompt)" "$cur_dom")
      [[ $dom =~ ^[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]] || { warn "$(t dom_bad_name)"; return 1; }
      domain_points_here "$dom" || warn "$(tf dom_dns_fail "$dom")"
      local tlsconf="" new_listen="" certdir="" used_certbot=0
      if [ "$act" = 3 ] || { [ -f "$R/etc/letsencrypt/live/$dom/fullchain.pem" ] && [ -f "$R/etc/letsencrypt/live/$dom/privkey.pem" ]; }; then
        certdir=$R/etc/letsencrypt/live/$dom
        if [ ! -f "$certdir/fullchain.pem" ] || [ ! -f "$certdir/privkey.pem" ]; then warn "$(tf dom_no_certbot "$certdir")"; return 1; fi
        port=$(wiz_ask "$(t dom_https_port)" "443")
        if ! [[ $port =~ ^[0-9]{1,5}$ ]] || [ "$((10#$port))" -lt 1 ] || [ "$((10#$port))" -gt 65535 ]; then warn "$(t dom_bad_port)"; return 1; fi
        new_listen="0.0.0.0:$port"
        used_certbot=1
        menu_tls_stash "$etc"
        run install -d -m 0750 -o root -g "$svc_u" "$etc/tls"
        run install -m 0640 -o root -g "$svc_u" "$certdir/fullchain.pem" "$etc/tls/fullchain.pem"
        run install -m 0640 -o root -g "$svc_u" "$certdir/privkey.pem" "$etc/tls/privkey.pem"
        write_certbot_hook "$certdir" "$svc_u" "$etc"
        tlsconf=$(printf 'tls:\n  cert_file: %s/tls/fullchain.pem\n  key_file: %s/tls/privkey.pem\n' "$etc" "$etc")
      else
        email=$(wiz_ask "$(t dom_email_prompt)" "")
        [[ $email == *@*.* ]] || { warn "$(t dom_bad_email)"; return 1; }
        printf '  1) %s\n  2) %s\n' "$(t dom_tls_mode1)" "$(t dom_tls_mode2)" >&2
        mode=$(wiz_ask "$(t dom_tls_prompt)" "1")
        if [ "$mode" = 2 ]; then
          port=$(wiz_ask "$(t dom_https_not80)" "8443")
          if ! [[ $port =~ ^[0-9]{1,5}$ ]] || [ "$((10#$port))" -lt 1 ] || [ "$((10#$port))" -gt 65535 ] || [ "$((10#$port))" -eq 80 ]; then warn "$(t dom_bad_port)"; return 1; fi
          new_listen="0.0.0.0:$port"
          tlsconf=$(printf 'tls:\n  acme:\n    domains: ["%s"]\n    email: "%s"\n    challenge: http-01\n    http_listen: ":80"\n' "$dom" "$email")
        else
          port=443
          new_listen="0.0.0.0:443"
          tlsconf=$(printf 'tls:\n  acme:\n    domains: ["%s"]\n    email: "%s"\n' "$dom" "$email")
        fi
      fi
      bfile="$yaml.bak.$(date +%Y%m%d%H%M%S)"
      cp -p "$yaml" "$bfile"
      awk -v l="$new_listen" -v t="$tlsconf" '
        /^listen:/ { print "listen: \"" l "\""; next }
        /^tls:/ { skip = 1; next }
        skip && /^[ \t]/ { next }
        { skip = 0; print }
        END { if (t != "") print t }' "$yaml" >"$TMP/panel.yaml"
      cp "$TMP/panel.yaml" "$yaml"
      [ "$used_certbot" = 1 ] || menu_tls_stash "$etc"
      menu_ensure_cap_bind "$UNIT_DIR/paqet-panel.service" "$port"
      [ "$used_certbot" = 1 ] || menu_ensure_cap_bind "$UNIT_DIR/paqet-panel.service" 80
      menu_tls_apply "$etc" "$yaml" "$bfile" || return 1
      [ "$used_certbot" = 1 ] || drop_certbot_copy "$etc"
      say "$(tf dom_configured "$dom" "$new_listen")"
      ;;
    *) warn "$(t invalid_choice)" ;;
  esac
}

menu_panel_port() {
  local yaml=$ETC/paqet-panel/panel.yaml cur_listen host cur_port new_port new_listen bfile busy=""
  [ -f "$yaml" ] || { warn "$(tf panel_yaml_missing "$yaml")"; return 1; }
  cur_listen=$(sed -n 's/^listen:[[:space:]]*"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$yaml" | head -n 1)
  cur_port=${cur_listen##*:}
  host=${cur_listen%:*}
  [ -n "$host" ] || host=0.0.0.0
  printf '%s\n' "$(tf port_panel_cur "${cur_listen:-$(t unknown_word)}")" >&2
  new_port=$(wiz_ask "$(t port_new_prompt)" "$cur_port")
  if ! [[ $new_port =~ ^[0-9]{1,5}$ ]] || [ "$((10#$new_port))" -lt 1 ] || [ "$((10#$new_port))" -gt 65535 ]; then
    warn "$(tf port_bad_val "$new_port")"
    return 1
  fi
  new_listen="$host:$new_port"
  if [ "$new_port" != "$cur_port" ]; then
    busy=$(port_busy_msg paqet-panel "$new_listen")
    if [ -n "$busy" ]; then
      warn "$(tf port_in_use "$new_port" "$busy")"
      return 1
    fi
  fi
  bfile="$yaml.bak.$(date +%Y%m%d%H%M%S)"
  cp -p "$yaml" "$bfile"
  awk -v l="$new_listen" '/^listen:/ { print "listen: \"" l "\""; next } { print }' "$yaml" >"$TMP/panel.yaml"
  cp "$TMP/panel.yaml" "$yaml"
  menu_ensure_cap_bind "$UNIT_DIR/paqet-panel.service" "$new_port"
  [ -n "$R" ] || systemctl restart paqet-panel
  if ! check_service_health panel; then
    warn "$(tf port_panel_fail "$new_listen")"
    cp -p "$bfile" "$yaml"
    [ -n "$R" ] || systemctl restart paqet-panel >/dev/null 2>&1 || true
    return 1
  fi
  say "$(tf port_panel_ok "$new_listen")"
}

menu_panel_status() {
  local pbin=$PREFIX/paqet-panel/bin/paqet-panel yaml=$ETC/paqet-panel/panel.yaml
  printf '\n%s\n' "$(t st_panel_heading)" >&2
  printf '%s\n' "$(tf st_service_line "$(menu_svc_state paqet-panel)")" >&2
  printf '%s\n' "$(tf st_version_line "$(menu_bin_ver "$pbin" 2>/dev/null || t state_not_installed)")" >&2
  if [ -f "$yaml" ]; then
    printf '%s\n' "$(tf st_listen_line "$(sed -n 's/^listen:[[:space:]]*"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' "$yaml" | head -n 1)")" >&2
    local dom
    dom=$(sed -n 's/^[[:space:]]*domains:[[:space:]]*\["\([^"]*\)"\].*/\1/p' "$yaml" | head -n 1)
    [ -z "$dom" ] || printf '%s\n' "$(tf st_domain_line "$dom")" >&2
  fi
  if [ -z "$R" ] && command -v journalctl >/dev/null 2>&1; then
    printf '\n%s\n' "$(t st_logs_heading)" >&2
    journalctl -u paqet-panel -n 40 --no-pager >&2 || true
  fi
}

menu_panel_backup() {
  local act bdir pbin=$PREFIX/paqet-panel/bin/paqet-panel yaml=$ETC/paqet-panel/panel.yaml
  printf '\n%s\n' "$(t bk_heading)" >&2
  printf '  1) %s\n  2) %s\n  3) %s\n  0) %s\n' \
    "$(t bk_act_create)" "$(t bk_act_list)" "$(t bk_act_restore)" "$(t back)" >&2
  act=$(wiz_ask "$(t bk_act_prompt)" "0")
  case $act in
    0) return 0 ;;
    1)
      installer_backup panel manual >/dev/null
      ;;
    2)
      printf '\n%s\n' "$(tf bk_list_inst "$R/var/backups/paqet-installer")" >&2
      find "$R/var/backups/paqet-installer" -mindepth 1 -maxdepth 1 -type d -name '*-panel' 2>/dev/null | sort -r >&2 || true
      printf '\n%s\n' "$(tf bk_list_arch "$R/var/lib/paqet-panel/backups")" >&2
      find "$R/var/lib/paqet-panel/backups" -maxdepth 1 -type f -name '*.tar.gz*' 2>/dev/null | sort -r >&2 || true
      ;;
    3)
      bdir=$(wiz_ask "$(t bk_restore_prompt)" "")
      if [ -z "$bdir" ] || [ ! -e "$bdir" ]; then warn "$(tf bk_not_found "$bdir")"; return 1; fi
      wiz_yn "$(tf bk_confirm_restore "$bdir")" "n" || return 0
      if [ -f "$bdir" ]; then
        [ -x "$pbin" ] || { warn "$(t bk_bin_missing)"; return 1; }
        # whatever happens to the restore, the panel is started again
        local svc_u ddir db failed=0
        [ -n "$R" ] || systemctl stop paqet-panel || true
        "$pbin" restore -config "$yaml" -in "$bdir" -yes || failed=1
        svc_u=$(menu_svc_user panel)
        ddir=$(panel_yaml_data_dir "$yaml" "$VAR/paqet-panel")
        db=$ddir/panel.db
        if [ -z "$R" ]; then
          [ ! -d "$ddir" ] || chown -R "$svc_u:$svc_u" "$ddir" 2>/dev/null || true
          [ ! -e "$db" ] || chown "$svc_u:$svc_u" "$db" 2>/dev/null || true
          [ ! -e "$db-wal" ] || chown "$svc_u:$svc_u" "$db-wal" 2>/dev/null || true
          [ ! -e "$db-shm" ] || chown "$svc_u:$svc_u" "$db-shm" 2>/dev/null || true
        fi
        [ -n "$R" ] || systemctl start paqet-panel || true
        [ "$failed" = 0 ] || warn "$(t bk_restore_failed)"
        check_service_health panel || failed=1
        return "$failed"
      elif [ -d "$bdir" ]; then
        local failed=0
        rollback_from_backup panel "$bdir" 1 || failed=1
        check_service_health panel || failed=1
        return "$failed"
      fi
      ;;
    *) warn "$(t invalid_choice)" ;;
  esac
}

menu_panel_admin_reset() {
  local pbin=$PREFIX/paqet-panel/bin/paqet-panel yaml=$ETC/paqet-panel/panel.yaml act u p1 p2
  if [ ! -x "$pbin" ] || [ ! -f "$yaml" ]; then warn "$(t panel_not_installed)"; return 1; fi
  printf '\n%s\n' "$(t admin_cur_list)" >&2
  menu_panel_run_as admin list -config "$yaml" >&2 || true
  printf '\n  1) %s\n  2) %s\n  0) %s\n' "$(t rst_act_pass)" "$(t rst_act_totp)" "$(t back)" >&2
  act=$(wiz_ask "$(t rst_act_prompt)" "0")
  case $act in
    0) return 0 ;;
    1)
      u=$(wiz_ask "$(t rst_user_prompt)" "")
      [ -n "$u" ] || return 1
      p1=$(wiz_secret "$(t rst_new_pass)")
      p2=$(wiz_secret "$(t rst_confirm_pass)")
      if [ -z "$p1" ] || [ "$p1" != "$p2" ]; then warn "$(t rst_pass_err)"; return 1; fi
      printf '%s\n' "$p1" | menu_panel_run_as admin reset-password -config "$yaml" --username "$u" --password-stdin
      ;;
    2)
      u=$(wiz_ask "$(t rst_user_prompt)" "")
      [ -n "$u" ] || return 1
      wiz_yn "$(tf rst_totp_confirm "$u")" "n" || return 0
      menu_panel_run_as admin reset-totp -config "$yaml" --username "$u"
      ;;
    *) warn "$(t invalid_choice)" ;;
  esac
}

menu_role_uninstall() {
  local role=$1 pass=() uninst_sh="" c2=""
  printf '\n%s\n' "$(t uninst_note)" >&2
  wiz_yn "$(tf uninst_confirm "$role")" "n" || return 0
  if wiz_yn "$(tf uninst_purge_q "$role")" "n"; then
    c2=$(wiz_ask "$(t uninst_purge_type)" "")
    if [ "$c2" = DELETE ]; then
      pass+=(--purge)
    else
      say "$(t uninst_purge_skip)"
    fi
  fi
  if wiz_yn "$(t uninst_tun_q)" "n"; then
    c2=$(wiz_ask "$(t uninst_tun_type)" "")
    if [ "$c2" = REMOVE-TUNNELS ]; then
      pass+=(--remove-tunnels)
    else
      say "$(t uninst_tun_skip)"
    fi
  fi
  if [ -f "$PREFIX/paqet-installer/uninstall.sh" ]; then
    uninst_sh="$PREFIX/paqet-installer/uninstall.sh"
  elif [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "$(dirname "${BASH_SOURCE[0]}")/uninstall.sh" ]; then
    uninst_sh="$(dirname "${BASH_SOURCE[0]}")/uninstall.sh"
  fi
  if [ -n "$uninst_sh" ]; then
    bash "$uninst_sh" "$role" --yes ${pass[@]+"${pass[@]}"}
  else
    run_uninstall "$role" --yes ${pass[@]+"${pass[@]}"}
  fi
}

menu_panel() {
  local ch
  while true; do
    menu_header "$(t panel_menu)"
    printf '  1) %s\n' "$(t p_install)" >&2
    printf '  2) %s\n' "$(t p_upgrade)" >&2
    printf '  3) %s\n' "$(t p_cores)" >&2
    printf '  4) %s\n' "$(t p_admin)" >&2
    printf '  5) %s\n' "$(t p_domain)" >&2
    printf '  6) %s\n' "$(t p_port)" >&2
    printf '  7) %s\n' "$(t p_status)" >&2
    printf '  8) %s\n' "$(t p_backup)" >&2
    printf '  9) %s\n' "$(t p_reset)" >&2
    printf ' 10) %s\n' "$(t p_uninstall)" >&2
    printf '  0) %s\n' "$(t back)" >&2
    ch=$(wiz_ask "$(tf select_range 0-10)" "0")
    case $ch in
      1) menu_run_action menu_panel_install ;;
      2) menu_run_action menu_panel_upgrade ;;
      3) menu_run_action menu_cores ;;
      4) menu_run_action menu_panel_create_admin ;;
      5) menu_run_action menu_panel_domain ;;
      6) menu_run_action menu_panel_port ;;
      7) menu_run_action menu_panel_status ;;
      8) menu_run_action menu_panel_backup ;;
      9) menu_run_action menu_panel_admin_reset ;;
      10) menu_run_action menu_role_uninstall panel ;;
      0) return 0 ;;
      *) warn "$(t invalid_choice)" ;;
    esac
  done
}

# --- Node submenu actions ---------------------------------------------------

menu_node_install() {
  menu_pick_source "$DEFAULT_REPO" || return 0
  menu_sub_install node wizard
}

menu_node_upgrade() {
  local nbin=$PREFIX/paqet-node/bin/paqet-node cur_ver tgt_ver cmp cmp_lbl bdir dir
  [ -x "$nbin" ] || { warn "$(t node_not_installed)"; return 1; }
  cur_ver=$(menu_bin_ver "$nbin")
  say "$(tf node_cur_ver "$cur_ver")"
  menu_pick_source "$DEFAULT_REPO" || return 0
  ARCH=$(detect_arch) || return 1
  dir=$(fetch_release "${REPO:-local/panel}")
  get_binary "$dir" "paqet-node-linux-$ARCH"
  tgt_ver=$(menu_target_ver_from_dir "$dir" node)
  cmp=$(menu_compare_ver "$cur_ver" "$tgt_ver")
  cmp_lbl=$(menu_cmp_label "$cmp")
  printf '\n%s\n%s\n' "$(tf ver_current_line "$cur_ver")" "$(tf ver_target_line "$tgt_ver" "$cmp_lbl")" >&2
  [ "$cmp" != downgrade ] || warn "$(tf node_down_warn "$tgt_ver" "$cur_ver")"
  wiz_yn "$(tf ver_proceed "$cmp_lbl" "$cur_ver" "$tgt_ver")" "y" || return 0
  local src_dir=$dir
  [ ! -d "$FROM_DIR" ] || src_dir=$FROM_DIR
  bdir=$(installer_backup node "$cmp-$tgt_ver")
  if menu_sub_install node upgrade "$src_dir" && check_service_health node "${tgt_ver#unknown}"; then
    say "$(tf node_chg_ok "$cmp_lbl" "$tgt_ver")"
  else
    warn "$(tf node_chg_fail "$cmp_lbl")"
    rollback_from_backup node "$bdir" 0
    return 1
  fi
}

menu_node_port() {
  local lf=$ETC/paqet-node/listen unit=$UNIT_DIR/paqet-node.service cur="" host cur_port new_in new_addr new_port bdir busy=""
  [ -f "$unit" ] || { warn "$(t node_not_installed)"; return 1; }
  [ -f "$lf" ] && cur=$(head -n 1 "$lf" 2>/dev/null || true)
  [ -n "$cur" ] || cur=$(unit_arg "$unit" --listen)
  [ -n "$cur" ] || cur="0.0.0.0:9443"
  cur_port=${cur##*:}
  host=${cur%:*}
  printf '%s\n' "$(tf port_node_cur "$cur")" >&2
  new_in=$(wiz_ask "$(t port_node_prompt)" "$cur_port")
  if [[ $new_in =~ ^[0-9]{1,5}$ ]]; then
    new_port=$new_in
    new_addr="$host:$new_port"
  elif [[ $new_in =~ ^[][A-Za-z0-9.:-]*:[0-9]{1,5}$ ]]; then
    new_addr=$new_in
    new_port=${new_in##*:}
  else
    warn "$(t port_node_bad)"
    return 1
  fi
  if [ "$((10#$new_port))" -lt 1 ] || [ "$((10#$new_port))" -gt 65535 ]; then
    warn "$(t port_range_err)"
    return 1
  fi
  if [ "$new_port" != "$cur_port" ]; then
    busy=$(port_busy_msg paqet-node "$new_addr")
    if [ -n "$busy" ]; then
      warn "$(tf port_in_use "$new_port" "$busy")"
      return 1
    fi
  fi
  bdir=$(installer_backup node "port-$new_port")
  mkdir -p "$(dirname "$lf")"
  printf '%s\n' "$new_addr" >"$lf"
  sed -i "s|--listen [^ ]*|--listen $new_addr|" "$unit"
  menu_ensure_cap_bind "$unit" "$new_port"
  if [ -z "$R" ]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    systemctl restart paqet-node
  fi
  if ! check_service_health node; then
    rollback_from_backup node "$bdir" 0
    return 1
  fi
  say "$(tf port_node_ok "$new_addr")"
}

menu_node_reenroll() {
  local data=$VAR/paqet-node etc=$ETC/paqet-node tok
  [ -d "$etc" ] || [ -f "$UNIT_DIR/paqet-node.service" ] || { warn "$(t node_not_installed)"; return 1; }
  printf '%s\n' "$(tf reenroll_note "$data")" >&2
  tok=$(wiz_secret "$(t reenroll_prompt)")
  [[ $tok =~ ^pq[nk]1\.[A-Za-z0-9._-]+$ ]] || { warn "$(t reenroll_bad_tok)"; return 1; }
  wiz_yn "$(t reenroll_confirm)" "y" || return 0
  SVC_USER=$(menu_svc_user node)
  REENROLL=1
  TOKEN=$tok
  reenroll_node "$data"
  ensure_dir 0750 "root:$SVC_USER" "$etc"
  printf 'PAQET_NODE_TOKEN=%s\n' "$TOKEN" >"$TMP/token.env"
  run install -m 0640 "$TMP/token.env" "$etc/token.env"
  [ -n "$R" ] || chown "root:$SVC_USER" "$etc/token.env" 2>/dev/null || true
  rm -f "$TMP/token.env"
  [ -n "$R" ] || systemctl restart paqet-node
  say "$(tf reenroll_done "$etc/token.env")"
}

menu_node_conn() {
  local data=$VAR/paqet-node etc=$ETC/paqet-node unit=$UNIT_DIR/paqet-node.service listen=""
  [ -f "$etc/listen" ] && listen=$(head -n 1 "$etc/listen" 2>/dev/null || true)
  [ -n "$listen" ] || listen=$(unit_arg "$unit" --listen)
  printf '\n%s\n' "$(t conn_heading)" >&2
  printf '%s\n' "$(tf st_service_line "$(menu_svc_state paqet-node)")" >&2
  printf '%s\n' "$(tf st_listen_line "${listen:-$(t unknown_word)}")" >&2
  if [ -f "$data/node.crt" ]; then
    printf '%s\n' "$(tf conn_enrolled_yes "$data/node.crt")" >&2
    if command -v openssl >/dev/null 2>&1; then
      printf '%s\n' "$(tf conn_cert_exp "$(openssl x509 -enddate -noout -in "$data/node.crt" 2>/dev/null | sed 's/^notAfter=//' || t unknown_word)")" >&2
    fi
  else
    printf '%s\n' "$(t conn_enrolled_no)" >&2
  fi
  if [ -f "$etc/token.env" ]; then
    printf '%s\n' "$(tf conn_tok_yes "$etc/token.env")" >&2
  else
    printf '%s\n' "$(t conn_tok_no)" >&2
  fi
  if [ -z "$R" ] && command -v journalctl >/dev/null 2>&1; then
    printf '\n%s\n' "$(t conn_logs_heading)" >&2
    journalctl -u paqet-node -n 25 --no-pager >&2 || true
  fi
}

menu_node_status() {
  local nbin=$PREFIX/paqet-node/bin/paqet-node unit=$UNIT_DIR/paqet-node.service listen="" enrolled=""
  [ -f "$ETC/paqet-node/listen" ] && listen=$(head -n 1 "$ETC/paqet-node/listen" 2>/dev/null || true)
  [ -n "$listen" ] || listen=$(unit_arg "$unit" --listen)
  if [ -f "$VAR/paqet-node/node.crt" ]; then enrolled=$(t yes_word); else enrolled=$(t no_word); fi
  printf '\n%s\n' "$(t st_node_heading)" >&2
  printf '%s\n' "$(tf st_service_line "$(menu_svc_state paqet-node)")" >&2
  printf '%s\n' "$(tf st_version_line "$(menu_bin_ver "$nbin" 2>/dev/null || t state_not_installed)")" >&2
  printf '%s\n' "$(tf st_listen_line "${listen:-$(t unknown_word)}")" >&2
  printf '%s\n' "$(tf st_enrolled_line "$enrolled")" >&2
  if [ -z "$R" ] && command -v journalctl >/dev/null 2>&1; then
    printf '\n%s\n' "$(t st_logs_heading)" >&2
    journalctl -u paqet-node -n 40 --no-pager >&2 || true
  fi
}

menu_node() {
  local ch
  while true; do
    menu_header "$(t node_menu)"
    printf '  1) %s\n' "$(t n_install)" >&2
    printf '  2) %s\n' "$(t n_upgrade)" >&2
    printf '  3) %s\n' "$(t n_cores)" >&2
    printf '  4) %s\n' "$(t n_port)" >&2
    printf '  5) %s\n' "$(t n_reenroll)" >&2
    printf '  6) %s\n' "$(t n_conn)" >&2
    printf '  7) %s\n' "$(t n_status)" >&2
    printf '  8) %s\n' "$(t n_uninstall)" >&2
    printf '  0) %s\n' "$(t back)" >&2
    ch=$(wiz_ask "$(tf select_range 0-8)" "0")
    case $ch in
      1) menu_run_action menu_node_install ;;
      2) menu_run_action menu_node_upgrade ;;
      3) menu_run_action menu_cores ;;
      4) menu_run_action menu_node_port ;;
      5) menu_run_action menu_node_reenroll ;;
      6) menu_run_action menu_node_conn ;;
      7) menu_run_action menu_node_status ;;
      8) menu_run_action menu_role_uninstall node ;;
      0) return 0 ;;
      *) warn "$(t invalid_choice)" ;;
    esac
  done
}


# --- module: 90-main.sh ---
run_menu() {
  [ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root (sudo)"
  [ "$(uname -s)" = Linux ] || die "Linux only"
  if [ -n "${PAQET_INSTALL_INPUT:-}" ]; then
    exec 3<"$PAQET_INSTALL_INPUT"
  fi
  WIZ_EOF_FILE=$(mktemp)
  menu_init_lang
  local ch
  while true; do
    menu_header "$(t main_menu)"
    printf '  1) %s\n' "$(t m_panel)" >&2
    printf '  2) %s\n' "$(t m_node)" >&2
    if [ "${#MENU_LANGS[@]}" -gt 1 ]; then
      printf '  3) %s\n' "$(t m_lang)" >&2
      printf '  4) %s\n' "$(t m_exit)" >&2
      ch=$(wiz_ask "$(tf select_range 1-4)" "4")
      case $ch in
        1) menu_panel ;;
        2) menu_node ;;
        3) menu_select_lang ;;
        4 | 0) break ;;
        *) warn "$(t invalid_choice)" ;;
      esac
    else
      printf '  3) %s\n' "$(t m_exit)" >&2
      ch=$(wiz_ask "$(tf select_range 1-3)" "3")
      case $ch in
        1) menu_panel ;;
        2) menu_node ;;
        3 | 0) break ;;
        *) warn "$(t invalid_choice)" ;;
      esac
    fi
  done
  rm -f -- "$WIZ_EOF_FILE"
  WIZ_EOF_FILE=""
}
main() {
  setup_ui
  if [ "${1:-}" = uninstall ]; then
    shift
    setup_log "uninstall $*"
    run_uninstall "$@"
    return 0
  fi
  parse_args "$@"
  if [ "$MENU_MODE" = 1 ]; then
    TMP=$(mktemp -d)
    trap cleanup EXIT
    run_menu
    INSTALL_OK=1
    return 0
  fi
  preflight
  TMP=$(mktemp -d)
  trap cleanup EXIT
  case $PROGRAM in
    panel) install_panel ;;
    node) install_node ;;
  esac
  INSTALL_OK=1
  report_stopped_holders
  [ -z "$LOG_FILE" ] || say "install log: $LOG_FILE"
}

# Allow sourcing for tests (INSTALL_SH_LIB=1) without running main.
if [ "${INSTALL_SH_LIB:-0}" != 1 ]; then
  main "$@"
fi
