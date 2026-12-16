#!/usr/bin/env bash
# deBLOATazon - debloat Amazon Fire tablets over ADB. No root needed.
#
# Disables Amazon apps in tiers (safe, aggressive, chrome-only), can block
# Fire OS system updates, and writes an undo log for every change it makes.
# Nothing is uninstalled: every change can be reversed with the restore commands.
#
# Works with bash 3.2+ (macOS), Linux, and Git Bash / WSL on Windows.

set -u

VERSION="1.0.0"
ROOT="$(cd "$(dirname "$0")" && pwd)"
PACKAGE_FILE="$ROOT/packages.txt"
BACKUP_DIR="$ROOT/backups"
UPDATE_PACKAGES="com.amazon.device.software.ota com.amazon.device.software.ota.override com.amazon.kindle.otter.oobe.forced.ota com.amazon.settings.systemupdates"
UPDATE_SERVICES="com.amazon.device.software.ota com.amazon.device.software.ota.override"
BACKGROUND_OPS="RUN_ANY_IN_BACKGROUND RUN_IN_BACKGROUND"

COMMAND=""
TIER="safe"
LOGFILE=""
SERIAL=""
ADB_PATH=""
DRY_RUN=0
YES=0
ADB=""
LOG_PATH=""

# ---------------------------------------------------------------- output ----

if [ -t 1 ]; then
  C_RESET=$'\033[0m'; C_CYAN=$'\033[36m'; C_GREEN=$'\033[32m'; C_GRAY=$'\033[90m'
  C_YELLOW=$'\033[33m'; C_RED=$'\033[31m'; C_MAGENTA=$'\033[35m'
else
  C_RESET=""; C_CYAN=""; C_GREEN=""; C_GRAY=""; C_YELLOW=""; C_RED=""; C_MAGENTA=""
fi

say()         { printf '%s\n' "$*"; }
say_head()    { printf '\n%s%s%s\n' "$C_CYAN" "$*" "$C_RESET"; }
say_ok()      { printf '  %s[ok]%s       %s\n' "$C_GREEN" "$C_RESET" "$*"; }
say_skip()    { printf '  %s[skip]     %s%s\n' "$C_GRAY" "$*" "$C_RESET"; }
say_blocked() { printf '  %s[blocked]%s  %s\n' "$C_YELLOW" "$C_RESET" "$*"; }
say_fail()    { printf '  %s[failed]%s   %s\n' "$C_RED" "$C_RESET" "$*"; }
say_plan()    { printf '  %s[would]%s    %s\n' "$C_MAGENTA" "$C_RESET" "$*"; }
die()         { printf '\n%sError: %s%s\n' "$C_RED" "$*" "$C_RESET" >&2; exit 1; }

usage() {
  cat <<EOF
deBLOATazon $VERSION - debloat Amazon Fire tablets over ADB (no root)

Usage: ./deBLOATazon.sh <command> [options]

Commands:
  status              Show the tablet, which listed apps are on or off, and the update block
  list                Show every package in packages.txt by tier
  debloat             Disable the apps in a tier (and the tiers below it)
  block-updates       Stop Fire OS system updates (suspend + background limits)
  unblock-updates     Turn Fire OS system updates back on
  restore <logfile>   Undo everything recorded in one undo log
  restore-all         Re-enable every listed app in a tier, log or no log

Options:
  --tier safe|aggressive|chrome-only   Default: safe
  --dry-run       Show what would change, change nothing
  --yes           Do not ask for confirmation
  --serial X      Pick a device when more than one is connected
  --adb PATH      Path to adb (default: ./platform-tools/adb, then PATH)
EOF
}

# ------------------------------------------------------------------- args ----

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help|help) COMMAND="help" ;;
    --tier) shift; TIER="${1:-}" ;;
    --tier=*) TIER="${1#*=}" ;;
    --dry-run) DRY_RUN=1 ;;
    --yes|-y) YES=1 ;;
    --serial) shift; SERIAL="${1:-}" ;;
    --serial=*) SERIAL="${1#*=}" ;;
    --adb) shift; ADB_PATH="${1:-}" ;;
    --adb=*) ADB_PATH="${1#*=}" ;;
    status|list|debloat|block-updates|unblock-updates|restore|restore-all)
      [ -z "$COMMAND" ] || die "Only one command at a time."
      COMMAND="$1" ;;
    -*) die "Unknown option: $1 (see --help)" ;;
    *)
      if [ "$COMMAND" = "restore" ] && [ -z "$LOGFILE" ]; then LOGFILE="$1"
      else die "Unexpected argument: $1 (see --help)"; fi ;;
  esac
  shift
done
[ -n "$COMMAND" ] || COMMAND="help"

tier_rank() {
  case "$1" in
    safe) echo 1 ;;
    aggressive) echo 2 ;;
    chrome-only) echo 3 ;;
    *) echo 0 ;;
  esac
}
[ "$(tier_rank "$TIER")" -gt 0 ] || die "Unknown tier '$TIER'. Use safe, aggressive or chrome-only."

# ------------------------------------------------------------------- adb ----

find_adb() {
  if [ -n "$ADB_PATH" ]; then
    [ -x "$ADB_PATH" ] || [ -f "$ADB_PATH" ] || die "adb not found at '$ADB_PATH'."
    ADB="$ADB_PATH"; return
  fi
  for c in "$ROOT/platform-tools/adb" "$ROOT/platform-tools/adb.exe"; do
    if [ -f "$c" ]; then ADB="$c"; return; fi
  done
  if command -v adb >/dev/null 2>&1; then ADB="$(command -v adb)"; return; fi
  die "adb was not found. Install Android SDK Platform-Tools (https://developer.android.com/tools/releases/platform-tools; or 'brew install android-platform-tools' / 'sudo apt install adb'), put it in ./platform-tools, on your PATH, or pass --adb."
}

# stdin comes from /dev/null so adb never swallows the input of a surrounding read loop.
adb_cmd() {
  if [ -n "$SERIAL" ]; then "$ADB" -s "$SERIAL" "$@" </dev/null 2>&1 | tr -d '\r'
  else "$ADB" "$@" </dev/null 2>&1 | tr -d '\r'; fi
}

# Runs one command line on the tablet, with its errors folded into the output.
sh_cmd() { adb_cmd shell "$* 2>&1"; }

select_device() {
  local lines count state
  lines="$(adb_cmd devices | grep -E '^[^[:space:]]+[[:space:]]+(device|unauthorized|offline|recovery|sideload)$')"
  if [ -n "$SERIAL" ]; then lines="$(printf '%s\n' "$lines" | awk -v s="$SERIAL" '$1==s')"; fi
  count="$(printf '%s\n' "$lines" | grep -c . || true)"
  [ "$count" -gt 0 ] || die "No tablet found. Plug it in, unlock it, and turn on USB debugging (Settings > Device Options > Developer Options > USB debugging)."
  [ "$count" -eq 1 ] || die "More than one device is connected. Pick one with --serial: $(printf '%s\n' "$lines" | awk '{print $1}' | tr '\n' ' ')"
  SERIAL="$(printf '%s\n' "$lines" | awk '{print $1}')"
  state="$(printf '%s\n' "$lines" | awk '{print $2}')"
  [ "$state" != "unauthorized" ] || die "The tablet has not allowed this computer yet. Unlock it, tap Allow on 'Allow USB debugging?', then run this again."
  [ "$state" = "device" ] || die "The tablet is '$state'. Unplug it, plug it back in and try again."
}

getprop() { adb_cmd shell getprop "$1" | head -1; }

DEV_MANUFACTURER=""; DEV_MODEL=""; DEV_FIREOS=""; DEV_ANDROID=""
load_device_info() {
  DEV_MANUFACTURER="$(getprop ro.product.manufacturer)"
  DEV_MODEL="$(getprop ro.product.model)"
  DEV_FIREOS="$(getprop ro.build.version.name)"
  DEV_ANDROID="$(getprop ro.build.version.release)"
}

show_device() {
  say "Device:  $DEV_MANUFACTURER $DEV_MODEL  (serial $SERIAL)"
  say "System:  $DEV_FIREOS  /  Android $DEV_ANDROID"
}

confirm() {
  [ "$YES" -eq 1 ] && return 0
  local answer
  printf '\n%s Type YES to continue: ' "$1"
  if [ -r /dev/tty ]; then read -r answer </dev/tty; else read -r answer; fi
  if [ "$answer" != "YES" ]; then say "Cancelled. Nothing was changed."; exit 1; fi
}

assert_fire_tablet() {
  case "$DEV_MANUFACTURER" in
    *Amazon*)
      case "$DEV_FIREOS" in
        *"Fire OS 8"*) ;;
        *) say ""; say "Note: deBLOATazon was tested on Fire OS 8. This tablet reports '$DEV_FIREOS'."
           say "It should still be safe (everything is reversible), but some packages may differ." ;;
      esac ;;
    *) say ""; say "This does not look like an Amazon device (manufacturer: '$DEV_MANUFACTURER')."
       confirm "deBLOATazon is made for Fire tablets. Continue anyway?" ;;
  esac
}

# -------------------------------------------------------------- packages ----

# Prints "tier|package|name|note" lines, comments and blanks removed.
package_lines() {
  [ -f "$PACKAGE_FILE" ] || die "packages.txt not found next to the script."
  tr -d '\r' <"$PACKAGE_FILE" | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' \
    | awk -F'|' 'NF>=3 { for(i=1;i<=NF;i++){ gsub(/^[ \t]+|[ \t]+$/,"",$i) } print $1"|"$2"|"$3"|"$4 }'
}

# Lines for a tier and every tier below it.
tier_lines() {
  local max line t
  max="$(tier_rank "$1")"
  package_lines | while IFS= read -r line; do
    t="${line%%|*}"
    if [ "$(tier_rank "$t")" -ge 1 ] && [ "$(tier_rank "$t")" -le "$max" ]; then printf '%s\n' "$line"; fi
  done
}

INSTALLED=""; DISABLED=""
load_states() {
  INSTALLED="$(sh_cmd pm list packages | sed -n 's/^package://p')"
  DISABLED="$(sh_cmd pm list packages -d | sed -n 's/^package://p')"
}
is_installed() { printf '%s\n' "$INSTALLED" | grep -qxF "$1"; }
is_disabled()  { printf '%s\n' "$DISABLED" | grep -qxF "$1"; }

is_suspended() {
  adb_cmd shell "dumpsys package $1 2>/dev/null | grep -m1 -o 'suspended=[a-z]*'" | grep -q 'suspended=true'
}

get_appop() {
  local out
  out="$(sh_cmd cmd appops get "$1" "$2")"
  case "$out" in
    *"$2: "*) printf '%s\n' "$out" | sed -n "s/.*$2: \([a-z_]*\).*/\1/p" | head -1 ;;
    *) echo "default" ;;
  esac
}

get_uid() { sh_cmd pm list packages -U "$1" | sed -n "s/^package:$1 uid:\([0-9]*\).*/\1/p" | head -1; }
uid_sharers() { sh_cmd pm list packages -U | sed -n "s/^package:\([^ ]*\) uid:$1\$/\1/p"; }
uid_restricted() { sh_cmd cmd netpolicy list restrict-background-blacklist | grep -qw "$1"; }

in_list() { case " $2 " in *" $1 "*) return 0 ;; esac; return 1; }

first_error() { printf '%s' "$1" | tr '\n' ' ' | sed 's/[[:space:]]*at com\..*//'; }

# --------------------------------------------------------------- undo log ----

undo_log() {
  [ "$DRY_RUN" -eq 1 ] && return 0
  if [ -z "$LOG_PATH" ]; then
    mkdir -p "$BACKUP_DIR"
    LOG_PATH="$BACKUP_DIR/deBLOATazon-$SERIAL-$(date +%Y%m%d-%H%M%S).log"
    {
      echo "# deBLOATazon undo log"
      echo "# created: $(date '+%Y-%m-%dT%H:%M:%S')"
      echo "# device: $SERIAL"
      echo "# command: $COMMAND $TIER"
      echo "# restore with: ./deBLOATazon.sh restore <this file>   or   .\\deBLOATazon.ps1 restore -LogFile <this file>"
    } >"$LOG_PATH"
  fi
  echo "$1" >>"$LOG_PATH"
}

show_log_path() {
  if [ -n "$LOG_PATH" ]; then
    say ""; say "Undo log: $LOG_PATH"
    say "To reverse this run:  ./deBLOATazon.sh restore \"$LOG_PATH\""
  fi
}

# --------------------------------------------------------------- commands ----

pretty() {  # package|name|note -> aligned line
  local note=""
  [ -n "$3" ] && note="  ($3)"
  printf '  %-48s %s%s\n' "$1" "$2" "$note"
}

cmd_list() {
  local t line tier pkg name note
  for t in safe aggressive chrome-only; do
    say_head "== $t =="
    package_lines | while IFS='|' read -r tier pkg name note; do
      [ "$tier" = "$t" ] && pretty "$pkg" "$name" "$note"
    done
  done
}

cmd_status() {
  local t tier pkg name note on off missing mem uid p s state
  load_device_info; show_device
  mem="$(adb_cmd shell grep MemAvailable /proc/meminfo | tr -dc '0-9')"
  [ -n "$mem" ] && say "Memory:  $((mem / 1024)) MB available"
  load_states
  for t in safe aggressive chrome-only; do
    on=""; off=0; missing=0
    while IFS='|' read -r tier pkg name note; do
      [ "$tier" = "$t" ] || continue
      if ! is_installed "$pkg"; then missing=$((missing + 1))
      elif is_disabled "$pkg"; then off=$((off + 1))
      else on="$on$pkg|$name|$note"$'\n'; fi
    done <<EOF
$(package_lines)
EOF
    say_head "== $t: $off off, $(printf '%s' "$on" | grep -c . || true) still on, $missing not on this tablet =="
    printf '%s' "$on" | while IFS='|' read -r pkg name note; do
      [ -n "$pkg" ] || continue
      if [ -n "$note" ]; then note="  ($note)"; fi
      printf '  on   %-48s %s%s\n' "$pkg" "$name" "$note"
    done
  done

  say_head "== Fire OS updates =="
  state="blocked"
  for p in $UPDATE_PACKAGES; do
    if ! is_installed "$p"; then say "  -    $p (not on this tablet)"; continue; fi
    if is_suspended "$p"; then say "  off  $p (suspended)"; else say "  on   $p"; state="open"; fi
  done
  for s in $UPDATE_SERVICES; do
    is_installed "$s" && say "  $s background: $(get_appop "$s" RUN_ANY_IN_BACKGROUND)"
  done
  uid="$(get_uid com.amazon.device.software.ota)"
  if [ -n "$uid" ]; then
    if uid_restricted "$uid"; then say "  background data restricted for uid $uid: yes"
    else say "  background data restricted for uid $uid: no"; fi
  fi
  if [ "$state" = "blocked" ]; then say "  => updates are blocked"; else say "  => updates are NOT blocked (run block-updates)"; fi
}

cmd_debloat() {
  local tier pkg name note todo already=0 missing=0 count out ok=0 blocked=0 failed=0
  load_device_info; show_device; assert_fire_tablet
  load_states
  todo=""
  while IFS='|' read -r tier pkg name note; do
    if ! is_installed "$pkg"; then missing=$((missing + 1))
    elif is_disabled "$pkg"; then already=$((already + 1))
    else todo="$todo$pkg|$name|$note"$'\n'; fi
  done <<EOF
$(tier_lines "$TIER")
EOF
  count="$(printf '%s' "$todo" | grep -c . || true)"
  say_head "Tier '$TIER': $count to disable, $already already off, $missing not on this tablet"
  if [ "$count" -eq 0 ]; then say "Nothing to do."; return; fi
  printf '%s' "$todo" | while IFS='|' read -r pkg name note; do pretty "$pkg" "$name" "$note"; done

  if [ "$DRY_RUN" -eq 1 ]; then say ""; say "Dry run: nothing was changed."; return; fi
  confirm "Disable these $count apps? You can undo this later."

  say_head "Disabling..."
  while IFS='|' read -r pkg name note; do
    [ -n "$pkg" ] || continue
    out="$(sh_cmd pm disable-user --user 0 "$pkg")"
    case "$out" in
      *"new state: disabled"*) undo_log "disable $pkg"; say_ok "$name  [$pkg]"; ok=$((ok + 1)) ;;
      *"protected package"*) say_blocked "$name  [$pkg] - Fire OS protects it"; blocked=$((blocked + 1)) ;;
      *) say_fail "$name  [$pkg] - $(first_error "$out")"; failed=$((failed + 1)) ;;
    esac
  done <<EOF
$todo
EOF
  say ""; say "Done: $ok disabled, $blocked blocked by Fire OS, $failed failed."
  show_log_path
  say "Restart the tablet to free the memory those apps were holding."
}

cmd_block_updates() {
  local p s op prev out uid sharers others present=""
  load_device_info; show_device; assert_fire_tablet
  load_states
  for p in $UPDATE_PACKAGES; do is_installed "$p" && present="$present $p"; done
  [ -n "$present" ] || { say "No known Fire OS update packages on this tablet. Nothing to do."; return; }

  say_head "Blocking Fire OS updates:"
  say "  1. suspend the update apps"
  say "  2. stop the update service running in the background"
  say "  3. restrict its background data"
  say "You will stop getting Fire OS security fixes. Chrome and Play Store apps still update."
  [ "$DRY_RUN" -eq 1 ] || confirm "Block system updates?"

  say_head "Suspending update apps"
  for p in $present; do
    if is_suspended "$p"; then say_skip "$p (already suspended)"; continue; fi
    if [ "$DRY_RUN" -eq 1 ]; then say_plan "suspend $p"; continue; fi
    out="$(sh_cmd pm suspend --user 0 "$p")"
    case "$out" in
      *"suspended state: true"*) undo_log "suspend $p"; say_ok "suspended $p" ;;
      *protected*) say_blocked "$p - Fire OS protects it" ;;
      *) say_fail "$p - $(first_error "$out")" ;;
    esac
  done

  say_head "Limiting background running"
  for s in $UPDATE_SERVICES; do
    is_installed "$s" || continue
    for op in $BACKGROUND_OPS; do
      prev="$(get_appop "$s" "$op")"
      if [ "$prev" = "ignore" ]; then say_skip "$s $op (already ignore)"; continue; fi
      if [ "$DRY_RUN" -eq 1 ]; then say_plan "set $s $op to ignore (now $prev)"; continue; fi
      out="$(sh_cmd cmd appops set "$s" "$op" ignore)"
      if [ "$(get_appop "$s" "$op")" = "ignore" ]; then undo_log "appops $s $op $prev"; say_ok "$s $op -> ignore"
      else say_fail "$s $op - $out"; fi
    done
  done

  say_head "Restricting background data"
  uid="$(get_uid com.amazon.device.software.ota)"
  if [ -z "$uid" ]; then say_skip "update service not found"
  else
    sharers="$(uid_sharers "$uid" | tr '\n' ' ')"
    others=""
    for p in $sharers; do in_list "$p" "$UPDATE_PACKAGES" || others="$others $p"; done
    if [ -n "$others" ]; then say_skip "uid $uid is shared with other apps ($others ), leaving its data alone"
    elif uid_restricted "$uid"; then say_skip "uid $uid (already restricted)"
    elif [ "$DRY_RUN" -eq 1 ]; then say_plan "restrict background data for uid $uid ($sharers)"
    else
      sh_cmd cmd netpolicy add restrict-background-blacklist "$uid" >/dev/null
      if uid_restricted "$uid"; then undo_log "netpolicy $uid"; say_ok "background data restricted for uid $uid"
      else say_fail "could not restrict uid $uid"; fi
    fi
  fi

  [ "$DRY_RUN" -eq 1 ] && { say ""; say "Dry run: nothing was changed."; }
  show_log_path
}

cmd_unblock_updates() {
  local p s op uid
  load_device_info; show_device
  if [ "$DRY_RUN" -eq 1 ]; then say "Dry run: would unsuspend the update apps, allow background running and remove the data restriction."; return; fi
  confirm "Turn Fire OS system updates back on?"
  load_states
  for p in $UPDATE_PACKAGES; do
    is_installed "$p" || continue
    sh_cmd pm unsuspend --user 0 "$p" >/dev/null; say_ok "unsuspended $p"
  done
  for s in $UPDATE_SERVICES; do
    is_installed "$s" || continue
    for op in $BACKGROUND_OPS; do sh_cmd cmd appops set "$s" "$op" default >/dev/null; done
    say_ok "$s background running allowed"
  done
  uid="$(get_uid com.amazon.device.software.ota)"
  if [ -n "$uid" ]; then
    sh_cmd cmd netpolicy remove restrict-background-blacklist "$uid" >/dev/null
    say_ok "background data allowed for uid $uid"
  fi
  say "Fire OS updates are back on."
}

cmd_restore() {
  local entries kind a b c
  [ -n "$LOGFILE" ] || die "restore needs the path to an undo log: ./deBLOATazon.sh restore backups/<file>.log"
  [ -f "$LOGFILE" ] || die "Undo log not found: $LOGFILE"
  load_device_info; show_device
  # newest change first
  entries="$(tr -d '\r' <"$LOGFILE" | grep -v '^[[:space:]]*#' | grep -v '^[[:space:]]*$' | awk '{a[NR]=$0} END {for(i=NR;i>0;i--) print a[i]}')"
  say_head "Undo log has $(printf '%s\n' "$entries" | grep -c . || true) changes:"
  printf '%s\n' "$entries" | sed 's/^/  undo: /'
  if [ "$DRY_RUN" -eq 1 ]; then say ""; say "Dry run: nothing was changed."; return; fi
  confirm "Reverse these changes?"
  while read -r kind a b c; do
    case "$kind" in
      disable) sh_cmd pm enable --user 0 "$a" >/dev/null; say_ok "enabled $a" ;;
      suspend) sh_cmd pm unsuspend --user 0 "$a" >/dev/null; say_ok "unsuspended $a" ;;
      appops) sh_cmd cmd appops set "$a" "$b" "$c" >/dev/null; say_ok "$a $b -> $c" ;;
      netpolicy) sh_cmd cmd netpolicy remove restrict-background-blacklist "$a" >/dev/null; say_ok "background data allowed for uid $a" ;;
      "") ;;
      *) say_skip "unknown entry: $kind $a $b $c" ;;
    esac
  done <<EOF
$entries
EOF
  say "Restore finished. Restart the tablet to be safe."
}

cmd_restore_all() {
  local tier pkg name note targets count
  load_device_info; show_device
  load_states
  targets=""
  while IFS='|' read -r tier pkg name note; do
    is_disabled "$pkg" && targets="$targets$pkg|$name"$'\n'
  done <<EOF
$(tier_lines "$TIER")
EOF
  count="$(printf '%s' "$targets" | grep -c . || true)"
  say_head "Tier '$TIER': $count listed apps are disabled"
  printf '%s' "$targets" | while IFS='|' read -r pkg name; do printf '  %-48s %s\n' "$pkg" "$name"; done
  if [ "$count" -eq 0 ]; then say "Nothing to do."; return; fi
  if [ "$DRY_RUN" -eq 1 ]; then say ""; say "Dry run: nothing was changed."; return; fi
  confirm "Re-enable these $count apps?"
  while IFS='|' read -r pkg name; do
    [ -n "$pkg" ] || continue
    sh_cmd pm enable --user 0 "$pkg" >/dev/null; say_ok "enabled $name"
  done <<EOF
$targets
EOF
  say "Done. Restart the tablet to be safe."
}

# ------------------------------------------------------------------- main ----

case "$COMMAND" in
  help) usage; exit 0 ;;
  list) cmd_list; exit 0 ;;
esac

find_adb
adb_cmd start-server >/dev/null
select_device

case "$COMMAND" in
  status) cmd_status ;;
  debloat) cmd_debloat ;;
  block-updates) cmd_block_updates ;;
  unblock-updates) cmd_unblock_updates ;;
  restore) cmd_restore ;;
  restore-all) cmd_restore_all ;;
esac
