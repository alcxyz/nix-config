#!/usr/bin/env bash
set -euo pipefail

# Moves the Docker runner's state (its registration, action cache and host
# work directory) from the directory it used first to its own (ADR-0041), once
# and only while the runner is stopped. A running runner keeps its files in
# place: this script also runs before every runner start, so the next one moves
# them. The move is a rename within one filesystem, so it is done or not done.
#
# It refuses, and with it the runner's start, when it cannot tell what is the
# runner's: both directories hold files, or the old one holds none of the
# registration's files.

old_parent=${OLD_PARENT:-/var/lib/forgejo}
old=$old_parent/runner
new=${NEW_STATE_DIR:?}
account=${RUNNER_ACCOUNT:?}
runner_unit=${RUNNER_UNIT:?}
systemctl_bin=${SYSTEMCTL_BIN:-systemctl}

refuse() {
  echo "the runner state stays in $old: $1" >&2
  exit 1
}
# Prints what a directory holds; fails when it cannot be read.
contents() { ls -A -- "$1"; }

[[ -e $old || -L $old ]] || exit 0
for path in "$old_parent" "$old" "$new"; do
  [[ ! -L $path ]] || refuse "$path is a symbolic link"
  [[ ! -e $path || -d $path ]] || refuse "$path is not a directory"
done

properties=$("$systemctl_bin" show --property=ActiveState --property=SubState "$runner_unit") ||
  refuse "the state of $runner_unit is unreadable"
active="" sub=""
while IFS='=' read -r key value; do
  case $key in
    ActiveState) active=$value ;;
    SubState) sub=$value ;;
  esac
done <<<"$properties"
case $active:$sub in
  # Between an exit and its automatic restart no runner process is left.
  inactive:* | failed:* | activating:auto-restart*) ;;
  *)
    echo "$runner_unit is $active; its next start moves $old to $new"
    exit 0
    ;;
esac

held=$(contents "$old")
owner=$(stat -c %u -- "$old")
# Empty where the runners are off and their account is gone.
account_id=$(id -u -- "$account" 2>/dev/null) || account_id=""
if [[ -z $held ]]; then
  # Nothing in it says whose it is, so its owner must.
  [[ $owner == "$account_id" ]] || exit 0
  rmdir -- "$old"
  echo "removed the empty $old"
else
  # One of the two is enough. A registration that failed halfway leaves one,
  # and the next start then registers again, wherever the directory is.
  [[ -f $old/.runner || -f $old/.runner-name ]] || refuse "it holds no runner registration"
  [[ -z $account_id || $owner == "$account_id" ]] || refuse "it does not belong to $account"
  if [[ -e $new ]]; then
    taken=$(contents "$new")
    [[ -z $taken ]] || refuse "$new also holds files; keep the one with the registration to use and move the other away"
  fi
  # A rename or nothing: across mounts mv would copy, which can end halfway.
  # It replaces an empty directory and fails on any other.
  mv --no-copy -T -- "$old" "$new" || refuse "it cannot be renamed to $new"
  echo "moved $old to $new"
fi

# Leave nothing of the runner's behind, but no one else's directory touched.
[[ $(stat -c %u -- "$old_parent") == "$owner" ]] || exit 0
left=$(contents "$old_parent")
if [[ -z $left ]]; then
  rmdir -- "$old_parent"
  echo "removed the empty $old_parent"
else
  echo "$old_parent still belongs to the runner's account and holds other files; look at them and remove it" >&2
fi
