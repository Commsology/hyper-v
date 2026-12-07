#!/usr/bin/env bash
#
# Tests for harden-linux-vm.sh. They run on any machine with bash 4 or later and need no Linux host:
# the script runs against a directory that stands in for / and against shell functions that stand in for
# sysctl, sshd, systemctl, stat, modprobe, useradd, chage and ufw. Nothing here changes the machine
# that runs the tests, and nothing here proves the script works on Ubuntu 24.04.
#
# Usage: bash tests/test-harden-linux-vm.sh
# shellcheck disable=SC2317,SC2329,SC2034,SC2016,SC2015,SC1003,SC1091
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HARDEN_DIR="$(cd "$HERE/../hardening" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -r "$WORK"' EXIT

PASS=0; FAIL=0
ok()  { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
check_not() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then bad "$d"; else ok "$d"; fi; }
equals() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }
has() { grep -q -- "$1" <<<"$2"; }

# ---- stand-ins for the commands the script calls -------------------------------------------
fake_sysctl() {
  case "$1" in
    -n) [[ -f "$STATE/sysctl/$2" ]] && cat "$STATE/sysctl/$2" || return 1 ;;
    -w) local k=${2%%=*} v=${2#*=}; printf '%s' "$v" >"$STATE/sysctl/$k" ;;
  esac
}
fake_sshd() {
  if [[ "$1" == -t ]]; then [[ ! -f "$STATE/sshd-t-fails" ]]; return; fi
  # sshd keeps the first value it reads for a keyword, and the drop-in is read before the defaults
  { if [[ -f "$SSHD_DROPIN" ]]; then cat "$SSHD_DROPIN"; fi; cat "$STATE/sshd-defaults"; } | awk '!seen[$1]++'
  return 0
}
fake_stat() {
  local key=${3//\//_}
  case "$2" in
    %a) cut -d: -f1 "$STATE/perm/$key" ;;
    *) cat "$STATE/perm/$key" ;;
  esac
}
fake_chmod() { local key=${2//\//_} rest; rest=$(cut -d: -f2- "$STATE/perm/$key"); printf '%s:%s' "$1" "$rest" >"$STATE/perm/$key"; }
fake_chown() { local key=${2//\//_} mode; mode=$(cut -d: -f1 "$STATE/perm/$key"); printf '%s:%s' "$mode" "$1" >"$STATE/perm/$key"; }
fake_modprobe() { cat "$HARDEN_ROOT"/etc/modprobe.d/*.conf 2>/dev/null | grep '^install' || true; }
fake_systemctl() {
  case "$1" in
    list-unit-files) grep "^${2%.service} " "$STATE/units" | sed 's/ .*/.service enabled/' ;;
    is-enabled) grep "^${2%.service} " "$STATE/units" | awk '{print $2}' ;;
    is-active) grep "^${2%.service} " "$STATE/units" | awk '{print $3}' ;;
    disable) local u=${3%.service}; sed -i.bak "s/^$u .*/$u disabled inactive/" "$STATE/units" ;;
    reload) echo "$2" >>"$STATE/reloads" ;;
  esac
}
fake_useradd() { if [[ "${2:-}" == -f ]]; then printf '%s' "$3" >"$STATE/inactive"; else echo "INACTIVE=$(cat "$STATE/inactive")"; fi; }
fake_chage() { echo "$*" >>"$STATE/chage-calls"; }
ufw_policy() {
  local v
  v=$(sed -n "s/^DEFAULT_$1_POLICY=\"\(.*\)\"/\1/p" "$HARDEN_ROOT/etc/default/ufw")
  case "$v" in DROP) echo deny ;; ACCEPT) echo allow ;; *) echo reject ;; esac
}
fake_ufw() {
  case "$1" in
    status)
      # as on Ubuntu 24.04: an inactive ufw prints only "Status: inactive", also with "verbose"
      if [[ "${2:-}" == verbose ]]; then
        if [[ "$(head -n1 "$STATE/ufw-status")" == 'Status: inactive' ]]; then cat "$STATE/ufw-status"; else
          printf 'Status: active\nLogging: on (low)\nDefault: %s (incoming), %s (outgoing), disabled (routed)\n' "$(ufw_policy INPUT)" "$(ufw_policy OUTPUT)"
        fi
      elif [[ "$(head -n1 "$STATE/ufw-status")" == 'Status: inactive' ]]; then cat "$STATE/ufw-status"
      else
        printf 'Status: active\n\nTo                         Action      From\n--                         ------      ----\n'
        sed -n 's|^### tuple ### allow tcp \([0-9]*\) .*|\1/tcp                     ALLOW IN    Anywhere|p' "$HARDEN_ROOT/etc/ufw/user.rules" 2>/dev/null
      fi ;;
    allow) mkdir -p "$HARDEN_ROOT/etc/ufw"; printf '### tuple ### allow tcp %s 0.0.0.0/0 any 0.0.0.0/0 in\n' "${2%/tcp}" >>"$HARDEN_ROOT/etc/ufw/user.rules" ;;
    default)
      local k=INPUT v=DROP
      [[ "$3" == outgoing ]] && k=OUTPUT
      case "$2" in allow) v=ACCEPT ;; reject) v=REJECT ;; esac
      sed -i.bak "s/^DEFAULT_${k}_POLICY=.*/DEFAULT_${k}_POLICY=\"$v\"/" "$HARDEN_ROOT/etc/default/ufw" ;;
    --force) sed -i.bak '1s/.*/Status: active/' "$STATE/ufw-status" ;;
  esac
}
getent() { echo "sudo:x:27:${SUDO_MEMBERS-alice}"; }

export SYSCTL=fake_sysctl SSHD=fake_sshd STAT=fake_stat CHMOD=fake_chmod CHOWN=fake_chown MODPROBE=fake_modprobe
export SYSTEMCTL=fake_systemctl USERADD=fake_useradd CHAGE=fake_chage UFW=fake_ufw AUGENRULES=true

WORLD=0
new_world() {
  WORLD=$((WORLD + 1))
  local w="$WORK/w$WORLD"
  STATE="$w/state"
  export HARDEN_ROOT="$w/root"
  mkdir -p "$HARDEN_ROOT/etc/ssh" "$HARDEN_ROOT/etc/cron.d" "$STATE/perm" "$STATE/sysctl" "$HARDEN_ROOT/home/alice"
  SYSCTL_FILE="$HARDEN_ROOT/etc/sysctl.d/60-vm-hardening.conf"
  SSHD_DROPIN="$HARDEN_ROOT/etc/ssh/sshd_config.d/00-vm-hardening.conf"
  AUDIT_FILE="$HARDEN_ROOT/etc/audit/rules.d/50-vm-hardening.rules"
  LOGIN_DEFS="$HARDEN_ROOT/etc/login.defs"
  ROOT="$HARDEN_ROOT"
  printf 'loglevel INFO\nmaxauthtries 6\nignorerhosts yes\nhostbasedauthentication no\npermitemptypasswords no\npermituserenvironment no\nx11forwarding yes\nlogingracetime 120\nclientaliveinterval 0\nclientalivecountmax 3\nmaxstartups 10:30:100\nmaxsessions 10\nbanner none\nusepam yes\npermitrootlogin prohibit-password\npasswordauthentication yes\nallowtcpforwarding yes\nport 22\n' >"$STATE/sshd-defaults"
  printf 'Ubuntu 24.04 \\n \\l\n' >"$HARDEN_ROOT/etc/issue"
  local row path spec
  while IFS='|' read -r row _ _ path spec _; do
    [[ -z "$row" || "$row" == '#'* ]] && continue
    [[ "$row" == LX-* ]] || continue
    [[ "$spec" =~ ^[0-9]{3}:[a-z]+:[a-z]+$ ]] || continue
    mkdir -p "$(dirname "$HARDEN_ROOT$path")"
    if [[ "$spec" == 700:* ]]; then mkdir -p "$HARDEN_ROOT$path"; else : >"$HARDEN_ROOT$path"; fi
    printf '%s' "$spec" >"$STATE/perm/${HARDEN_ROOT//\//_}${path//\//_}"
  done <"$TABLE"
  printf '664:root:root' >"$STATE/perm/${HARDEN_ROOT//\//_}_etc_passwd"
  printf 'PASS_MAX_DAYS\t99999\nPASS_MIN_DAYS\t0\nPASS_WARN_AGE\t7\nENCRYPT_METHOD\tYESCRYPT\n' >"$LOGIN_DEFS"
  printf 'root:$y$hash:19000:0:99999:7:::\nalice:$y$hash:19000:0:99999:7:::\ndaemon:*:19000:0:99999:7:::\n' >"$HARDEN_ROOT/etc/shadow"
  printf 'cups enabled active\navahi-daemon disabled inactive\napache2 enabled active\n' >"$STATE/units"
  printf '%s' -1 >"$STATE/inactive"
  printf 'Status: inactive\n' >"$STATE/ufw-status"
  mkdir -p "$HARDEN_ROOT/etc/default"
  printf 'DEFAULT_INPUT_POLICY="ACCEPT"\nDEFAULT_OUTPUT_POLICY="ACCEPT"\n' >"$HARDEN_ROOT/etc/default/ufw"
  echo 1 >"$STATE/sysctl/net.ipv4.ip_forward"
  echo 0 >"$STATE/sysctl/net.ipv4.tcp_syncookies"
}

# shellcheck source=../hardening/harden-linux-vm.sh
source "$HARDEN_DIR/harden-linux-vm.sh"
TABLE="$HARDEN_DIR/linux-controls.conf"

echo 'comparison'
check 'le accepts a lower number'        compare_value le:4 3
check_not 'le refuses a higher number'   compare_value le:4 6
check_not 'le refuses text'              compare_value le:4 none
check 'ge accepts a higher number'       compare_value ge:1 7
check 'range accepts the limit'          compare_value range:1:60 60
check_not 'range refuses zero'           compare_value range:1:60 0
check 'text compares without case'       compare_value VERBOSE verbose
check 'a mode with fewer bits is within' mode_within 644 600
check_not 'a mode with more bits is not' mode_within 644 664
check 'an absent file passes'            perm_ok 640:root:shadow absent
check_not 'wrong owner fails'            perm_ok 640:root:shadow 640:alice:shadow
check 'right owner and tighter mode'     perm_ok 640:root:shadow 600:root:shadow
check 'a banner without OS details'      banner_ok 'Authorized users only.'
check_not 'a banner with the OS name'    banner_ok 'Ubuntu 24.04'
check_not 'a banner with an escape'      banner_ok 'Kernel \r on \m'
check_not 'an empty banner'              banner_ok '   '
check 'absent service passes'            service_ok absent
check 'disabled and inactive passes'     service_ok disabled/inactive
check_not 'enabled service fails'        service_ok enabled/active
check_not 'disabled but running fails'   service_ok disabled/active

echo 'table'
rows=$(load_table "$TABLE") && ok 'the shipped table loads' || bad 'the shipped table loads'
count() { printf '%s\n' "$rows" | awk -F'|' -v t="$1" '$2==t' | wc -l | tr -d ' '; }
equals 'Safe controls' "$(count Safe)" 74
equals 'Accounts controls' "$(count Accounts)" 3
equals 'SshAccess controls' "$(count SshAccess)" 3
equals 'Services controls' "$(count Services)" 14
equals 'Filesystems controls' "$(count Filesystems)" 3
equals 'Routing controls' "$(count Routing)" 6
equals 'Firewall controls' "$(count Firewall)" 4
equals 'Audit controls' "$(count Audit)" 20
equals 'ids are unique' "$(printf '%s\n' "$rows" | cut -d'|' -f1 | sort -u | wc -l | tr -d ' ')" "$(printf '%s\n' "$rows" | wc -l | tr -d ' ')"
printf 'LX-1|Safe|sysctl|a|1|t\nLX-1|Safe|sysctl|b|1|t\n' >"$WORK/dup.conf"
check_not 'a duplicate id is refused' load_table "$WORK/dup.conf"
printf 'LX-1|Maybe|sysctl|a|1|t\n' >"$WORK/tier.conf"
check_not 'an unknown tier is refused' load_table "$WORK/tier.conf"
printf 'LX-1|Safe|magic|a|1|t\n' >"$WORK/type.conf"
check_not 'an unknown type is refused' load_table "$WORK/type.conf"
printf 'LX-1|Safe|sysctl|a||t\n' >"$WORK/empty.conf"
check_not 'an empty field is refused' load_table "$WORK/empty.conf"
safe_rows=$(printf '%s\n' "$rows" | awk -F'|' '$2=="Safe"')
check_not 'no Safe sshd row names PermitRootLogin, PasswordAuthentication or AllowTcpForwarding' grep -E '\|sshd\|(permitrootlogin|passwordauthentication|allowtcpforwarding)\|' <<<"$safe_rows"
check_not 'no Safe row touches ufw, audit rules, forwarding or squashfs' grep -E '\|(ufw[a-z]*|auditrule)\||ipv[46].*forwarding|rp_filter|accept_ra|squashfs|usb-storage' <<<"$safe_rows"

echo 'check mode'
new_world
out=$(main --check); code=$?
check 'check mode exits with the failing count' test "$code" -gt 0
check 'check mode prints current and target' has '^\[FAIL\] LX-.* | current: .* | target: ' "$out"
check_not 'check mode writes no sshd drop-in' test -e "$SSHD_DROPIN"
check_not 'check mode writes no sysctl file' test -e "$SYSCTL_FILE"
equals 'check mode leaves the permissions alone' "$(cat "$STATE/perm/${HARDEN_ROOT//\//_}_etc_passwd")" '664:root:root'
check 'the summary says how many fail' has "^Failing controls: $code of " "$out"

echo 'apply the Safe tier'
new_world
out=$(main --log "$WORK/run.log"); code=$?
equals 'a clean machine ends with no failing control' "$code" 0
check 'the output shows before and after' has 'before: INFO | after: VERBOSE' "$out"
check 'sshd drop-in holds the new value' grep -qx 'loglevel VERBOSE' "$SSHD_DROPIN"
check 'ssh was reloaded' test -s "$STATE/reloads"
equals 'a file mode was tightened' "$(cut -d: -f1 "$STATE/perm/${HARDEN_ROOT//\//_}_etc_passwd")" 644
equals 'a sysctl value was set' "$(cat "$STATE/sysctl/net.ipv4.tcp_syncookies")" 1
check 'a sysctl value persists in the file' grep -q '^net.ipv4.tcp_syncookies = 1$' "$SYSCTL_FILE"
check 'a module is blocked' grep -q '^install cramfs /bin/false$' "$HARDEN_ROOT/etc/modprobe.d/vm-hardening-cramfs.conf"
check_not 'the banner has no OS details' grep -Eqi 'ubuntu|\\' "$HARDEN_ROOT/etc/issue"
check 'login.defs password age is set' grep -q "^PASS_MAX_DAYS	365$" "$LOGIN_DEFS"
equals 'new-account inactive days are set' "$(cat "$STATE/inactive")" 45
check 'a running unwanted service was disabled' grep -q '^cups disabled inactive$' "$STATE/units"
check 'a Services-tier service was left alone' grep -q '^apache2 enabled active$' "$STATE/units"
check 'the log was written' test -s "$WORK/run.log"
out2=$(main); code2=$?
equals 'a second run exits 0' "$code2" 0
check_not 'a second run changes nothing' has '^\[FIXED\]' "$out2"

echo 'opt-in tiers that can lock out SSH'
new_world
out=$(main --include ssh-access)
check 'no key on the machine: password login is not turned off' has '^\[SKIPPED\] .*PasswordAuthentication' "$out"
check_not 'the drop-in does not hold passwordauthentication' grep -q passwordauthentication "$SSHD_DROPIN"
check 'root login is turned off when a sudo user exists' grep -qx 'permitrootlogin no' "$SSHD_DROPIN"
new_world
mkdir -p "$HARDEN_ROOT/home/alice/.ssh"; echo 'ssh-ed25519 AAAA test' >"$HARDEN_ROOT/home/alice/.ssh/authorized_keys"
main --include ssh-access >/dev/null
check 'a key on the machine: password login is turned off' grep -qx 'passwordauthentication no' "$SSHD_DROPIN"
new_world
touch "$STATE/sshd-t-fails"
out=$(main)
check 'a config that sshd -t refuses is reported as ERROR' has '^\[ERROR\] .*rejected' "$out"
check_not 'and the drop-in does not keep the refused line' grep -q 'loglevel' "$SSHD_DROPIN"

echo 'ufw keeps its own sysctl file that overrides sysctl.d when ufw starts'
new_world
mkdir -p "$HARDEN_ROOT/etc/ufw"; printf '0' >"$STATE/sysctl/net.ipv4.conf.all.log_martians"
printf 'net/ipv4/conf/all/log_martians=0\n#net/ipv4/ip_forward=0\nnet/ipv4/tcp_syncookies=1\n' >"$HARDEN_ROOT/etc/ufw/sysctl.conf"
main >/dev/null
check 'a Safe sysctl value is also set in /etc/ufw/sysctl.conf when ufw sets that key' grep -qx 'net/ipv4/conf/all/log_martians=1' "$HARDEN_ROOT/etc/ufw/sysctl.conf"
check 'a commented line there is left alone' grep -qx '#net/ipv4/ip_forward=0' "$HARDEN_ROOT/etc/ufw/sysctl.conf"
check 'a key that was already right there is not touched' grep -qx 'net/ipv4/tcp_syncookies=1' "$HARDEN_ROOT/etc/ufw/sysctl.conf"

echo 'root login is allowed off when sudo comes from sudoers.d (cloud images)'
new_world
export SUDO_MEMBERS=''
out=$(main --include ssh-access)
check 'empty sudo group and no sudoers.d grant: root login is not turned off' has '^\[SKIPPED\] .*PermitRootLogin' "$out"
new_world
mkdir -p "$HARDEN_ROOT/etc/sudoers.d"; printf 'ubuntu ALL=(ALL) NOPASSWD:ALL\n' >"$HARDEN_ROOT/etc/sudoers.d/90-cloud-init-users"
main --include ssh-access >/dev/null
check 'a user granted sudo in sudoers.d counts as an administrator' grep -qx 'permitrootlogin no' "$SSHD_DROPIN"
unset SUDO_MEMBERS

echo 'other opt-in tiers'
new_world
sed -i.bak 's/^root:\$y\$hash:19000:0:99999:7/root:$y$hash:19000:0:400:7/' "$HARDEN_ROOT/etc/shadow"
main --include accounts >/dev/null
check 'chage lowers the maximum age of an account that has a password' grep -q -- '-M 365 alice' "$STATE/chage-calls"
check_not 'chage skips accounts with a locked password' grep -q daemon "$STATE/chage-calls"
new_world
out=$(main --include firewall)
check 'with ufw present the SSH port is allowed' has '^\[FIXED\] .*allows every SSH daemon port' "$out"
check 'the SSH port allow reads back while ufw is inactive (rules are in user.rules)' has '^\[FIXED\] LX-104 ' "$out"
check 'ufw ends active' grep -q '^Status: active' "$STATE/ufw-status"
check 'the default for incoming is set and reads back (inactive ufw prints no Default line)' has '^\[FIXED\] LX-105 ' "$out"
check 'the default for incoming ends deny in /etc/default/ufw' grep -qx 'DEFAULT_INPUT_POLICY="DROP"' "$HARDEN_ROOT/etc/default/ufw"
check 'the outgoing default passes on an inactive ufw' has '^\[PASS\] LX-106 ' "$out"
out=$(main --check --include firewall)
check 'a check after the firewall apply finds nothing failing' has '^Failing controls: 0 of ' "$out"
new_world
out=$(UFW=missing_ufw main --include firewall)
check 'without ufw the firewall tier is skipped, not installed' has '^\[SKIPPED\] .*ufw is not installed' "$out"
new_world
out=$(main --include audit)
if command -v auditctl >/dev/null 2>&1; then
  check 'audit rules are written when auditctl exists' grep -q 'time-change' "$AUDIT_FILE"
else
  check 'without auditctl the audit tier is skipped' has 'auditd is not installed' "$out"
fi

echo 'log, work and backup files are private'
new_world
export TMPDIR="$WORK/tmp$WORLD"; mkdir -p "$TMPDIR"
logdir="$HARDEN_ROOT/var/log/vm-hardening"
( umask 000; main >/dev/null )
check 'the log directory is owned by the caller with mode 700 even under umask 000' find "$logdir" -maxdepth 0 -type d -user "$(id -u)" -perm 700
logs=("$logdir"/*)
check 'the log file has mode 600 even under umask 000' find "${logs[0]}" -maxdepth 0 -type f -perm 600
main >/dev/null
logs=("$logdir"/*)
equals 'a second run writes a second log with a unique name' "${#logs[@]}" 2
check 'the work directory is removed after the run' test -z "$(ls -A "$TMPDIR")"
new_world
export TMPDIR="$WORK/tmp$WORLD"; mkdir -p "$TMPDIR"
main --check >/dev/null
check_not 'check mode without --log creates no log directory' test -e "$HARDEN_ROOT/var/log/vm-hardening"
new_world
mkdir -p "$HARDEN_ROOT/var/log/vm-hardening"; chmod 755 "$HARDEN_ROOT/var/log/vm-hardening"
out=$(main 2>&1); code=$?
check 'a log directory with mode 755 is refused' test "$code" -ne 0
check 'the refusal names the directory' has 'vm-hardening' "$out"
check_not 'and nothing was changed' test -e "$SYSCTL_FILE"
new_world
mkdir -p "$HARDEN_ROOT/var/log" "$WORK/elsewhere$WORLD"; ln -s "$WORK/elsewhere$WORLD" "$HARDEN_ROOT/var/log/vm-hardening"
out=$(main 2>&1); code=$?
check 'a log directory that is a symlink is refused' test "$code" -ne 0
check 'and nothing was written through the symlink' test -z "$(ls -A "$WORK/elsewhere$WORLD")"
new_world
printf 'keep' >"$WORK/exists.log"
out=$(main --log "$WORK/exists.log" 2>&1); code=$?
check 'a --log path that exists is refused' test "$code" -ne 0
equals 'and its content is unchanged' "$(cat "$WORK/exists.log")" keep
new_world
printf 'keep' >"$WORK/target.log"; ln -sf "$WORK/target.log" "$WORK/link.log"
out=$(main --log "$WORK/link.log" 2>&1); code=$?
check 'a --log path that is a symlink is refused' test "$code" -ne 0
equals 'and the target of the symlink is unchanged' "$(cat "$WORK/target.log")" keep
unset TMPDIR

echo 'command line'
check_not 'an unknown tier is refused' main --include nonsense
check_not 'an unknown option is refused' main --bogus
check_not 'a bad table stops the run' main --controls "$WORK/dup.conf" --check

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
exit $(( FAIL > 0 ))
