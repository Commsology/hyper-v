#!/usr/bin/env bash
# harden-linux-vm.sh - sets and checks Ubuntu 24.04 server security settings from linux-controls.conf
# (CIS Ubuntu Linux benchmark). Table-driven, like harden-windows-vm.ps1.
#
#   sudo ./harden-linux-vm.sh --check              no change; PASS or FAIL for each control; exit code = failing controls
#   sudo ./harden-linux-vm.sh                      applies the Safe tier; prints before and after; writes a log
#   sudo ./harden-linux-vm.sh --include ssh-access,firewall
#
# Opt-in tiers (name the tiers in --include, separated by commas):
#   accounts      Password age for existing accounts. An account whose password is older than the
#                 limit is asked for a new password at its next login, which can block a service account.
#   ssh-access    PermitRootLogin no, PasswordAuthentication no, AllowTcpForwarding no. Each can lock out
#                 SSH or break a tunnel. The script refuses the first two unless a login that still works exists.
#   services      Disables server daemons (NFS, Samba, Apache, nginx, Postfix and others). Breaks the workload that uses one.
#   filesystems   Blocks squashfs, udf and usb-storage. squashfs is how snap packages mount.
#   routing       Turns off IP forwarding and router advertisements and sets reverse path filtering. Breaks routers,
#                 containers that need forwarding, and multi-homed hosts with asymmetric routes.
#   firewall      UFW: allows the SSH ports, sets default deny for incoming, turns UFW on. Closes every other
#                 inbound port that has no rule. UFW must already be installed.
#   audit         Writes audit rules for auditd. auditd must already be installed. The script installs nothing.
#
# The script does not reboot, does not install packages and does not use the network.
# Tests set HARDEN_ROOT (a directory that stands in for /) and the command variables below.

set -u

SYSCTL=${SYSCTL:-sysctl}
SSHD=${SSHD:-sshd}
SYSTEMCTL=${SYSTEMCTL:-systemctl}
MODPROBE=${MODPROBE:-modprobe}
STAT=${STAT:-stat}
UFW=${UFW:-ufw}
USERADD=${USERADD:-useradd}
CHAGE=${CHAGE:-chage}
AUGENRULES=${AUGENRULES:-augenrules}
CHMOD=${CHMOD:-chmod}
CHOWN=${CHOWN:-chown}
ROOT=${HARDEN_ROOT:-}

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BANNER_TEXT='Authorized users only. All activity may be monitored and reported.'
SYSCTL_FILE="$ROOT/etc/sysctl.d/60-vm-hardening.conf"
SSHD_DROPIN="$ROOT/etc/ssh/sshd_config.d/00-vm-hardening.conf"
AUDIT_FILE="$ROOT/etc/audit/rules.d/50-vm-hardening.rules"
LOGIN_DEFS="$ROOT/etc/login.defs"
AUDIT_CHANGED=0
WORKDIR=''
C_TYPE='' C_KEY='' C_VALUE=''

# ---------------------------------------------------------------------------
# Comparison (no host needed)
# ---------------------------------------------------------------------------

# compare_value SPEC CURRENT -> exit 0 when CURRENT satisfies SPEC
compare_value() {
  local spec=$1 current=$2 n lo hi
  case "$spec" in
    le:*) n=${spec#le:}; [[ "$current" =~ ^-?[0-9]+$ ]] && (( current <= n )) ;;
    ge:*) n=${spec#ge:}; [[ "$current" =~ ^-?[0-9]+$ ]] && (( current >= n )) ;;
    range:*)
      lo=${spec#range:}; hi=${lo#*:}; lo=${lo%%:*}
      [[ "$current" =~ ^-?[0-9]+$ ]] && (( current >= lo && current <= hi )) ;;
    *) [[ "${current,,}" == "${spec,,}" ]] ;;
  esac
}

# mode_within MAX CURRENT -> exit 0 when CURRENT has no permission bit that MAX lacks (octal digits)
mode_within() {
  local max=$1 cur=$2
  (( (8#$cur & ~8#$max) == 0 ))
}

# perm_ok SPEC CURRENT, where SPEC is MODE:OWNER:GROUP and CURRENT is "mode:owner:group" or "absent"
perm_ok() {
  local spec=$1 current=$2 smode sown sgrp cmode cown cgrp
  [[ "$current" == absent ]] && return 0
  IFS=: read -r smode sown sgrp <<<"$spec"
  IFS=: read -r cmode cown cgrp <<<"$current"
  mode_within "$smode" "$cmode" && [[ "$cown" == "$sown" && "$cgrp" == "$sgrp" ]]
}

# banner_ok CONTENT -> exit 0 when the text is not empty and names no operating system
banner_ok() {
  local text=$1
  [[ -n "${text//[[:space:]]/}" ]] || return 1
  ! grep -Eqi '\\[mrsv]|ubuntu|linux' <<<"$text"
}

# service_ok STATE, where STATE is "absent" or "<enabled-state>/<active-state>"
service_ok() {
  local state=$1 en ac
  [[ "$state" == absent ]] && return 0
  en=${state%%/*}; ac=${state##*/}
  [[ "$en" == disabled || "$en" == masked ]] && [[ "$ac" != active ]]
}

# ---------------------------------------------------------------------------
# Readers: print the current value of a control
# ---------------------------------------------------------------------------

read_sysctl() {
  local v
  if v=$($SYSCTL -n "$1" 2>/dev/null); then printf '%s' "$v"; else printf 'absent'; fi
}

read_sshd() {
  local line
  line=$($SSHD -T 2>/dev/null | grep -i "^$1 " | head -n1) || true
  if [[ -n "$line" ]]; then printf '%s' "${line#* }"; else printf '<not set>'; fi
}

read_fileperm() {
  local p="$ROOT$1"
  if [[ -e "$p" ]]; then $STAT -c '%a:%U:%G' "$p"; else printf 'absent'; fi
}

read_module() {
  if $MODPROBE --showconfig 2>/dev/null | grep -Eq "^install ${1//-/[-_]} /bin/(true|false)"; then printf 'blocked'; else printf 'allowed'; fi
}

read_service() {
  local unit="$1.service" en ac
  if ! $SYSTEMCTL list-unit-files "$unit" 2>/dev/null | grep -q "^$unit"; then printf 'absent'; return; fi
  en=$($SYSTEMCTL is-enabled "$unit" 2>/dev/null) || true
  ac=$($SYSTEMCTL is-active "$unit" 2>/dev/null) || true
  printf '%s/%s' "${en:-unknown}" "${ac:-unknown}"
}

read_login() {
  local v
  v=$(grep -E "^[[:space:]]*$1[[:space:]]" "$LOGIN_DEFS" 2>/dev/null | head -n1 | awk '{print $2}') || true
  printf '%s' "${v:-<not set>}"
}

read_useradd() {
  local v
  v=$($USERADD -D 2>/dev/null | sed -n "s/^$1=//p") || true
  printf '%s' "${v:-<not set>}"
}

# accounts_failing KEY SPEC -> names of accounts with a password whose field breaks SPEC
accounts_failing() {
  local user hash min max warn value
  while IFS=: read -r user hash _ min max warn _; do
    [[ -z "$hash" || "$hash" == '!'* || "$hash" == '*'* ]] && continue
    case "$1" in min) value=$min ;; max) value=$max ;; warn) value=$warn ;; esac
    [[ -z "$value" ]] && value=99999
    compare_value "$2" "$value" || printf '%s\n' "$user"
  done <"$ROOT/etc/shadow"
}

read_chage() {
  local bad
  bad=$(accounts_failing "$1" "$2" | paste -sd, -) || true
  if [[ -z "$bad" ]]; then printf 'all accounts pass'; else printf 'failing: %s' "$bad"; fi
}

read_banner() {
  local p="$ROOT$1"
  if [[ ! -e "$p" ]]; then
    if [[ "$1" == /etc/motd ]]; then printf 'ok'; else printf 'absent'; fi
    return
  fi
  if banner_ok "$(cat "$p")"; then printf 'ok'; else printf 'empty or names the operating system'; fi
}

sshd_ports() { $SSHD -T 2>/dev/null | awk '$1=="port"{print $2}'; }

read_ufwallow() {
  local status port missing=''
  status=$($UFW status 2>/dev/null) || { printf 'absent'; return; }
  for port in $(sshd_ports); do
    if [[ "$(head -n1 <<<"$status")" == 'Status: inactive' ]]; then
      # An inactive ufw lists no rules. The rules it holds are in user.rules: "### tuple ### allow tcp 22 0.0.0.0/0 any 0.0.0.0/0 in"
      grep -Eq "^### tuple ### allow (tcp|any) $port " "$ROOT/etc/ufw/user.rules" 2>/dev/null || missing="$missing $port"
    else
      grep -Eq "^$port(/tcp)?[[:space:]]+ALLOW" <<<"$status" || missing="$missing $port"
    fi
  done
  if [[ -z "$missing" ]]; then printf 'allowed'; else printf 'not allowed:%s' "$missing"; fi
}

read_ufwdefault() {
  local out line k v
  out=$($UFW status verbose 2>/dev/null) || { printf 'absent'; return; }
  line=$(grep '^Default:' <<<"$out") || true
  if [[ -n "$line" ]]; then
    # "Default: deny (incoming), allow (outgoing), disabled (routed)"
    sed -n "s/.*[:,] *\([a-z]*\) ($1).*/\1/p" <<<"$line"
    return
  fi
  # An inactive ufw prints only "Status: inactive". The policies are then in /etc/default/ufw.
  case "$1" in incoming) k=INPUT ;; *) k=OUTPUT ;; esac
  v=$(sed -n "s/^DEFAULT_${k}_POLICY=\"\(.*\)\"/\1/p" "$ROOT/etc/default/ufw" 2>/dev/null)
  case "$v" in DROP) printf deny ;; ACCEPT) printf allow ;; REJECT) printf reject ;; *) printf absent ;; esac
}

read_ufwactive() {
  local first
  first=$($UFW status 2>/dev/null | head -n1) || { printf 'absent'; return; }
  if [[ "$first" == 'Status: active' ]]; then printf 'active'; else printf 'inactive'; fi
}

read_auditrule() {
  if grep -Fxq -- "$1" "$AUDIT_FILE" 2>/dev/null; then printf 'present'; else printf 'missing'; fi
}

read_control() {
  case "$C_TYPE" in
    sysctl) read_sysctl "$C_KEY" ;;
    sshd) read_sshd "$C_KEY" ;;
    fileperm) read_fileperm "$C_KEY" ;;
    module) read_module "$C_KEY" ;;
    service) read_service "$C_KEY" ;;
    login) read_login "$C_KEY" ;;
    useradd) read_useradd "$C_KEY" ;;
    chage) read_chage "$C_KEY" "$C_VALUE" ;;
    banner) read_banner "$C_KEY" ;;
    ufwallow) read_ufwallow ;;
    ufwdefault) read_ufwdefault "$C_KEY" ;;
    ufwactive) read_ufwactive ;;
    auditrule) read_auditrule "$C_KEY" ;;
    *) echo "unknown type $C_TYPE" >&2; return 1 ;;
  esac
}

# control_ok CURRENT -> exit 0 when the control passes
control_ok() {
  local current=$1
  case "$C_TYPE" in
    sysctl) [[ "$current" == absent ]] || compare_value "$C_VALUE" "$current" ;;
    fileperm) perm_ok "$C_VALUE" "$current" ;;
    service) service_ok "$current" ;;
    chage) [[ "$current" == 'all accounts pass' ]] ;;
    banner) [[ "$current" == ok ]] ;;
    *) compare_value "$C_VALUE" "$current" ;;
  esac
}

# ---------------------------------------------------------------------------
# Writers
# ---------------------------------------------------------------------------

# private_dir DIR -> exit 0 when DIR is a real directory (not a symlink) owned by the caller with mode 700.
# A missing DIR is created with mode 700 whatever the umask is. A DIR that exists with another owner or mode is refused.
private_dir() {
  local d=$1
  if [[ ! -e "$d" && ! -L "$d" ]]; then
    mkdir -p "$(dirname "$d")" && (umask 077; mkdir -m 700 "$d") 2>/dev/null
  fi
  [[ ! -L "$d" ]] && find "$d" -maxdepth 0 -type d -user "$(id -u)" -perm 700 2>/dev/null | grep -q .
}

# reserve_file FILE -> creates FILE empty with mode 600; refuses a path that exists, including a symlink
reserve_file() {
  local f=$1
  [[ ! -e "$f" && ! -L "$f" ]] && (umask 077; set -C; : >"$f") 2>/dev/null
}

# make_workdir -> WORKDIR is a new private directory for temporary files; cleanup_workdir removes it
make_workdir() {
  WORKDIR=$(umask 077; mktemp -d "${TMPDIR:-/tmp}/harden.XXXXXX") && private_dir "$WORKDIR"
}

cleanup_workdir() {
  if [[ -n "${WORKDIR:-}" && -d "$WORKDIR" && ! -L "$WORKDIR" ]]; then rm -rf -- "$WORKDIR"; fi
  WORKDIR=''
}

# set_line FILE KEY LINE -> replace the line that starts with KEY, or append LINE
set_line() {
  local file=$1 key=$2 line=$3 tmp
  mkdir -p "$(dirname "$file")"
  touch "$file"
  tmp=$(mktemp "${WORKDIR:?}/line.XXXXXX")
  grep -v -E "^[[:space:]]*${key}([[:space:]=]|\$)" "$file" >"$tmp" || true
  printf '%s\n' "$line" >>"$tmp"
  cat "$tmp" >"$file"
  rm -f "$tmp"
}

write_sysctl() {
  local value
  value=$(limit_value)
  $SYSCTL -w "$C_KEY=$value" >/dev/null
  set_line "$SYSCTL_FILE" "$C_KEY" "$C_KEY = $value"
  set_ufw_sysctl "$C_KEY" "$value"
}

# ufw keeps its own sysctl file and applies it when ufw starts, after sysctl.d. Where that file sets the same
# key (in the form net/ipv4/conf/all/log_martians=0), the value there is changed too, or ufw undoes the setting.
set_ufw_sysctl() {
  local f key=${1//./\/} tmp
  f="$ROOT/etc/ufw/sysctl.conf"
  [[ -f "$f" ]] && grep -Eq "^${key}=" "$f" || return 0
  tmp=$(mktemp "${WORKDIR:?}/ufwsysctl.XXXXXX")
  sed "s#^${key}=.*#${key}=$2#" "$f" >"$tmp"
  cat "$tmp" >"$f"
}

# The value to write when the table gives a limit: the limit itself.
limit_value() {
  case "$C_VALUE" in
    le:* | ge:*) printf '%s' "${C_VALUE#*:}" ;;
    range:*) printf '%s' "${C_VALUE##*:}" ;;
    *) printf '%s' "$C_VALUE" ;;
  esac
}

reload_ssh() {
  $SYSTEMCTL reload ssh 2>/dev/null || $SYSTEMCTL reload sshd 2>/dev/null || true
}

write_sshd() {
  local value backup
  value=$(limit_value)
  backup=$(mktemp "${WORKDIR:?}/sshd-backup.XXXXXX")
  if [[ -e "$SSHD_DROPIN" ]]; then cat "$SSHD_DROPIN" >"$backup"; else : >"$backup"; fi
  set_line "$SSHD_DROPIN" "$C_KEY" "$C_KEY $value"
  if ! $SSHD -t 2>/dev/null; then
    cat "$backup" >"$SSHD_DROPIN"
    rm -f "$backup"
    echo "sshd -t rejected $C_KEY $value; the drop-in file was restored" >&2
    return 1
  fi
  rm -f "$backup"
  reload_ssh
}

write_fileperm() {
  local p="$ROOT$C_KEY" smode sown sgrp cur new
  IFS=: read -r smode sown sgrp <<<"$C_VALUE"
  cur=$($STAT -c '%a' "$p")
  new=$(printf '%o' $(( 8#$cur & 8#$smode )))
  $CHMOD "$new" "$p"
  $CHOWN "$sown:$sgrp" "$p"
}

write_module() {
  local f="$ROOT/etc/modprobe.d/vm-hardening-$C_KEY.conf"
  mkdir -p "$(dirname "$f")"
  printf 'install %s /bin/false\nblacklist %s\n' "$C_KEY" "$C_KEY" >"$f"
}

write_service() {
  $SYSTEMCTL disable --now "$C_KEY.service" >/dev/null 2>&1
}

write_login() {
  set_line "$LOGIN_DEFS" "$C_KEY" "$C_KEY	$(limit_value)"
}

write_useradd() {
  $USERADD -D -f "$(limit_value)" >/dev/null
}

write_chage() {
  local user flag
  case "$C_KEY" in min) flag=-m ;; max) flag=-M ;; warn) flag=-W ;; esac
  for user in $(accounts_failing "$C_KEY" "$C_VALUE"); do
    $CHAGE "$flag" "$(limit_value)" "$user"
  done
}

write_banner() {
  printf '%s\n' "$BANNER_TEXT" >"$ROOT$C_KEY"
}

write_ufwallow() {
  local port
  for port in $(sshd_ports); do $UFW allow "$port/tcp" >/dev/null; done
}

write_ufwdefault() {
  $UFW default "$C_VALUE" "$C_KEY" >/dev/null
}

write_ufwactive() {
  $UFW --force enable >/dev/null
}

write_auditrule() {
  mkdir -p "$(dirname "$AUDIT_FILE")"
  printf '%s\n' "$C_KEY" >>"$AUDIT_FILE"
  AUDIT_CHANGED=1
}

write_control() {
  case "$C_TYPE" in
    sysctl) write_sysctl ;;
    sshd) write_sshd ;;
    fileperm) write_fileperm ;;
    module) write_module ;;
    service) write_service ;;
    login) write_login ;;
    useradd) write_useradd ;;
    chage) write_chage ;;
    banner) write_banner ;;
    ufwallow) write_ufwallow ;;
    ufwdefault) write_ufwdefault ;;
    ufwactive) write_ufwactive ;;
    auditrule) write_auditrule ;;
  esac
}

# ---------------------------------------------------------------------------
# Guards: print the reason a change is skipped, or nothing when it is safe
# ---------------------------------------------------------------------------

has_key_login() {
  local f
  for f in "$ROOT"/home/*/.ssh/authorized_keys "$ROOT"/root/.ssh/authorized_keys; do
    [[ -s "$f" ]] && return 0
  done
  return 1
}

# An administrator is a member of the sudo group, or a user named in a sudoers.d grant of ALL (cloud images
# give the first user sudo that way and leave the sudo group empty).
has_sudo_user() {
  getent group sudo 2>/dev/null | awk -F: '{print $4}' | grep -q . && return 0
  cat "$ROOT"/etc/sudoers.d/* 2>/dev/null | grep -Eq '^[[:space:]]*[A-Za-z_][A-Za-z0-9._-]*[[:space:]]+ALL[[:space:]]*=.*ALL[[:space:]]*$'
}

guard_control() {
  case "$C_TYPE:$C_KEY" in
    sshd:passwordauthentication)
      has_key_login || echo 'skipped: no account has an authorized_keys file with a key, so key login would not work' ;;
    sshd:permitrootlogin)
      has_sudo_user || echo 'skipped: no account is in the sudo group, so administrator access would be lost' ;;
    ufw*:*)
      command -v "$UFW" >/dev/null 2>&1 || echo 'skipped: ufw is not installed (the script installs nothing)' ;;
    auditrule:*)
      command -v auditctl >/dev/null 2>&1 || echo 'skipped: auditd is not installed (the script installs nothing)' ;;
  esac
}

# ---------------------------------------------------------------------------
# Table and run
# ---------------------------------------------------------------------------

VALID_TIERS='safe accounts ssh-access services filesystems routing firewall audit'

tier_name() {
  case "$1" in
    Safe) echo safe ;; Accounts) echo accounts ;; SshAccess) echo ssh-access ;; Services) echo services ;;
    Filesystems) echo filesystems ;; Routing) echo routing ;; Firewall) echo firewall ;; Audit) echo audit ;;
    *) echo "$1" ;;
  esac
}

# load_table FILE -> prints validated rows; returns 2 on a bad row
load_table() {
  local file=$1 id tier type key value title seen=' ' n=0
  while IFS='|' read -r id tier type key value title; do
    [[ -z "$id" || "$id" == '#'* ]] && continue
    n=$((n + 1))
    if [[ -z "$tier" || -z "$type" || -z "$key" || -z "$value" || -z "$title" ]]; then
      echo "control $id has an empty field" >&2; return 2
    fi
    case "$seen" in *" $id "*) echo "duplicate control id $id" >&2; return 2 ;; esac
    seen="$seen$id "
    case " $VALID_TIERS " in *" $(tier_name "$tier") "*) ;; *) echo "$id: unknown tier $tier" >&2; return 2 ;; esac
    case "$type" in
      sysctl | sshd | fileperm | module | service | login | useradd | chage | banner | ufwallow | ufwdefault | ufwactive | auditrule) ;;
      *) echo "$id: unknown type $type" >&2; return 2 ;;
    esac
    printf '%s|%s|%s|%s|%s|%s\n' "$id" "$tier" "$type" "$key" "$value" "$title"
  done <"$file"
  if (( n == 0 )); then echo 'the control table is empty' >&2; return 2; fi
}

usage() {
  sed -n '2,25p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

main() {
  local check=0 include='' controls="$SCRIPT_DIR/linux-controls.conf" logfile=''
  while (( $# > 0 )); do
    case "$1" in
      --check) check=1 ;;
      --include) shift; include=${1:-} ;;
      --controls) shift; controls=${1:-} ;;
      --log) shift; logfile=${1:-} ;;
      -h | --help) usage; return 0 ;;
      *) echo "unknown option $1" >&2; return 2 ;;
    esac
    shift
  done

  local t
  for t in ${include//,/ }; do
    case " $VALID_TIERS " in *" $t "*) ;; *) echo "unknown tier $t; use one of: $VALID_TIERS" >&2; return 2 ;; esac
  done
  if [[ -z "${HARDEN_ROOT:-}" && "$(id -u)" -ne 0 ]]; then
    echo 'Run this script as root (sudo).' >&2
    return 2
  fi

  local rows
  rows=$(load_table "$controls") || return 2

  local mode=apply errfile write_log=0 logdir
  (( check )) && mode=check
  if ! make_workdir; then echo 'cannot create a private work directory' >&2; cleanup_workdir; return 2; fi
  errfile="$WORKDIR/err"
  if (( ! check )) || [[ -n "$logfile" ]]; then
    write_log=1
    if [[ -z "$logfile" ]]; then
      logdir="$ROOT/var/log/vm-hardening"
      if ! private_dir "$logdir"; then
        echo "refusing to write the log: $logdir must be a directory owned by this user with mode 700, not a symlink" >&2
        cleanup_workdir; return 2
      fi
      logfile=$(mktemp "$logdir/harden-$(hostname)-$(date +%Y%m%d-%H%M%S).XXXXXX") || { cleanup_workdir; return 2; }
    elif ! reserve_file "$logfile"; then
      echo "refusing to write the log: $logfile exists or cannot be created" >&2
      cleanup_workdir; return 2
    fi
  fi
  local in_scope=0 failing=0 total=0
  declare -A tier_total tier_fail
  local id tier type key value title current guard after status note tname line out=''
  while IFS='|' read -r -u 3 id tier type key value title; do
    tname=$(tier_name "$tier")
    if [[ "$tname" != safe && ",$include," != *",$tname,"* ]]; then continue; fi
    in_scope=$((in_scope + 1))
    C_TYPE=$type C_KEY=$key C_VALUE=$value
    note=''
    current=$(read_control) || current='<unreadable>'
    if control_ok "$current"; then
      status=PASS; after=$current
    elif (( check )); then
      status=FAIL; after=''
    else
      guard=$(guard_control)
      if [[ -n "$guard" ]]; then
        status=SKIPPED; after=$current; note=$guard
      elif write_control 2>"$errfile"; then
        after=$(read_control) || after='<unreadable>'
        if control_ok "$after"; then status=FIXED; else status=FAIL; fi
      else
        status=ERROR; after=$current; note=$(cat "$errfile")
      fi
    fi
    tier_total[$tname]=$(( ${tier_total[$tname]:-0} + 1 ))
    total=$((total + 1))
    if [[ "$status" =~ ^(FAIL|ERROR|SKIPPED)$ ]]; then
      failing=$((failing + 1)); tier_fail[$tname]=$(( ${tier_fail[$tname]:-0} + 1 ))
    fi
    if (( check )); then
      line="[$status] $id $title | current: $current | target: $value"
    elif [[ "$status" == PASS ]]; then
      line="[PASS] $id $title | unchanged: $current"
    else
      line="[$status] $id $title | before: $current | after: $after"
    fi
    if [[ -n "$note" ]]; then line="$line | $note"; fi
    out+="$line"$'\n'
    printf '%s\n' "$line"
  done 3<<<"$rows"

  if (( AUDIT_CHANGED )) && command -v "$AUGENRULES" >/dev/null 2>&1; then
    if ! $AUGENRULES --load >/dev/null 2>&1; then
      echo 'ERROR: the audit rules were written but augenrules --load failed' >&2
      failing=$((failing + 1))
    fi
  fi

  printf '\nSummary by tier\n'
  for t in "${!tier_total[@]}"; do
    printf '  %-12s total %3d  failing %3d\n' "$t" "${tier_total[$t]}" "${tier_fail[$t]:-0}"
  done
  printf 'Failing controls: %d of %d\n' "$failing" "$total"
  printf 'Controls in scope: %d  Mode: %s  Tiers: safe%s\n' "$in_scope" "$mode" "${include:+,$include}"

  if (( write_log )); then
    printf '%s' "$out" >"$logfile"
    printf 'Log written to %s\n' "$logfile"
  fi
  cleanup_workdir

  if (( failing > 255 )); then failing=255; fi
  return "$failing"
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
  exit $?
fi
