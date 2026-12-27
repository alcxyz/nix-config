set -euo pipefail
# A failed command must never read as an answer such as "absent" or "empty". So
# output is assigned on its own line before it is judged, a command is a condition
# only where its failure ends the run, and this makes $(...) stop on failure too.
shopt -s inherit_errexit

uid="$(id -u)"
if [ "$uid" != 0 ]; then
  echo "xyz-local-backup must run as root" >&2
  exit 1
fi

if [ "$#" -ne 1 ]; then
  echo "usage: xyz-local-backup {appstate|k8s}" >&2
  exit 64
fi

backup_name="$1"

replicate_k8s=@replicate_k8s@
if [ "$backup_name" = k8s ] && [ "$replicate_k8s" != true ]; then
  echo "local Kubernetes backup replication is disabled; refusing manual k8s invocation" >&2
  exit 1
fi

export PATH=@path@

target_pool=@backup_pool@

if ! zpool list -H "$target_pool" >/dev/null 2>&1; then
  echo "backup pool '$target_pool' is not imported; create/import it before running local backups" >&2
  exit 1
fi

# Read from zfs. It can exit 0 after a partial listing and only report the error, so
# anything on stderr counts as a failure too.
zfs_read() {
  local errors status=0

  { errors="$(zfs "$@" 2>&1 >&3 3>&-)" || status=$?; } 3>&1
  if [ "$status" -ne 0 ] || [ -n "$errors" ]; then
    echo "zfs $1 failed: ${errors:-exit status $status}" >&2
    exit 1
  fi
}

# Refuse a backup dataset unless it and what is below it, to the given depth or
# all, is encrypted and unlocked.
require_encrypted() {
  local dataset="$1"
  local depth="${2:-}"
  local listing name encryption keystatus

  listing="$(zfs_read list -H -r ${depth:+-d "$depth"} -o name,encryption,keystatus "$dataset")"
  while IFS=$'\t' read -r name encryption keystatus; do
    if [ -z "$encryption" ] || [ "$encryption" = off ] || [ "$encryption" = - ]; then
      echo "backup dataset '$name' is not encrypted; refusing to write unencrypted local backups" >&2
      exit 1
    fi
    if [ "$keystatus" != available ]; then
      echo "backup dataset '$name' key is not loaded; run: zfs load-key $name" >&2
      exit 1
    fi
  done <<<"$listing"
}

require_encrypted "$target_pool" 0

lock_dir=/run/lock
mkdir -p "$lock_dir"
exec 9>"$lock_dir/xyz-local-backup-@lock_label@.lock"
echo "waiting for @lock_label@ backup lock for $backup_name"
flock 9
echo "acquired @lock_label@ backup lock for $backup_name"

# Syncoid puts its identifier in the name of each sync snapshot. This marks those of
# the app-state history and, with an ID that no other run has, those of this run.
history_identifier=appstate-history
read -r run_id </proc/sys/kernel/random/uuid
run_identifier="$history_identifier-$run_id"

replicate_dataset() {
  local source_dataset="$1"
  local target_dataset="$2"
  local mode="$3"
  local keep_history="${4:-false}"
  local existing parent

  zfs_read list -H -o name "$source_dataset" >/dev/null

  # Syncoid creates a missing copy itself, below an encrypted parent. It never gets
  # --force-delete, so it can't replace an existing dataset that it doesn't
  # recognise: that run fails instead.
  existing="$(zfs_read list -H -r -o name "${target_dataset%%/*}")"
  parent="${target_dataset%/*}"
  if [[ $'\n'"$existing"$'\n' == *$'\n'"$target_dataset"$'\n'* ]]; then
    require_encrypted "$target_dataset"
  else
    if [[ $'\n'"$existing"$'\n' != *$'\n'"$parent"$'\n'* ]]; then
      zfs create -p \
        -o mountpoint=none \
        -o canmount=off \
        -o compression=zstd \
        -o atime=off \
        "$parent"
    fi
    require_encrypted "$parent"
  fi

  syncoid_args=(
    --recursive
    --compress=none
    --recvoptions="u o canmount=off o readonly=on"
  )
  if [ "$mode" = skip-parent ]; then
    syncoid_args+=(--skip-parent)
  fi
  if [ "$keep_history" = true ]; then
    # Without rollback, replication can't remove anything from the copy.
    syncoid_args+=(--keep-sync-snap --no-rollback --identifier="$run_identifier")
  fi

  syncoid \
    "${syncoid_args[@]}" \
    "$source_dataset" \
    "$target_dataset"
}

# Print the history's own snapshots with their creation time, newest first. They are
# ordered by ZFS transaction, since the clock can be corrected backwards. The whole
# name must match, syncoid_<identifier>-<run ID>_<host>_<timestamp>, so manual
# checkpoints and other replication jobs' snapshots are never listed or pruned.
list_history() {
  local dataset="$1"
  local host pattern listing snapshot created

  host="$(uname -n)"
  if [ -z "$host" ]; then
    echo "cannot read the host name; refusing to select history snapshots" >&2
    exit 1
  fi
  pattern="^syncoid_${history_identifier}-[0-9a-f-]{36}_${host//./\\.}_[0-9]{4}-[0-9]{2}-[0-9]{2}:[0-9]{2}:[0-9]{2}:[0-9]{2}-GMT-?[0-9]{2}:[0-9]{2}\$"
  listing="$(zfs_read list -H -p -t snapshot -d 1 -o name,creation -S createtxg "$dataset")"
  while IFS=$'\t' read -r snapshot created; do
    if [[ "${snapshot#"$dataset@"}" =~ $pattern ]]; then
      printf '%s\t%s\n' "$snapshot" "$created"
    fi
  done <<<"$listing"
}

made_by_this_run() {
  [[ "${1#*@}" == "syncoid_${run_identifier}_"* ]]
}

# Fail unless this run made a snapshot of the source and it is on the copy. Syncoid
# can skip a dataset and still succeed.
verify_copy() {
  local source_dataset="$1"
  local target_dataset="$2"
  local listing snapshot created made="" source_guid target_guid

  listing="$(list_history "$source_dataset")"
  while IFS=$'\t' read -r snapshot created; do
    if made_by_this_run "$snapshot"; then
      made="${snapshot#*@}"
    fi
  done <<<"$listing"
  if [ -z "$made" ]; then
    echo "this run made no snapshot of '$source_dataset'; refusing to prune" >&2
    exit 1
  fi

  source_guid="$(zfs_read get -H -p -o value guid "$source_dataset@$made")"
  target_guid="$(zfs_read get -H -p -o value guid "$target_dataset@$made")"
  if [ -z "$source_guid" ] || [ "$source_guid" != "$target_guid" ]; then
    echo "'$made' differs between '$source_dataset' and '$target_dataset'; refusing to prune" >&2
    exit 1
  fi
}

# The source keeps only the snapshot that the next incremental run starts from.
prune_source() {
  local dataset="$1"
  local listing snapshot created

  listing="$(list_history "$dataset")"
  while IFS=$'\t' read -r snapshot created; do
    if [ -n "$snapshot" ] && ! made_by_this_run "$snapshot"; then
      zfs destroy "$snapshot"
    fi
  done <<<"$listing"
}

# The copy keeps the newest history snapshot of each of the most recent days, ISO
# weeks and months that have one, counted like restic's --keep-daily, --keep-weekly
# and --keep-monthly.
prune_target() {
  local dataset="$1"
  local keep_daily="$2"
  local keep_weekly="$3"
  local keep_monthly="$4"
  local listing snapshot created day week month keep
  local -A days=() weeks=() months=()

  listing="$(list_history "$dataset")"
  while IFS=$'\t' read -r snapshot created; do
    if [ -z "$snapshot" ]; then
      continue
    fi
    printf -v day '%(%F)T' "$created"
    printf -v week '%(%G-%V)T' "$created"
    printf -v month '%(%Y-%m)T' "$created"
    keep=false
    if [ -z "${days[$day]:-}" ] && [ "${#days[@]}" -lt "$keep_daily" ]; then
      days[$day]=1
      keep=true
    fi
    if [ -z "${weeks[$week]:-}" ] && [ "${#weeks[@]}" -lt "$keep_weekly" ]; then
      weeks[$week]=1
      keep=true
    fi
    if [ -z "${months[$month]:-}" ] && [ "${#months[@]}" -lt "$keep_monthly" ]; then
      months[$month]=1
      keep=true
    fi
    if [ "$keep" = false ] && ! made_by_this_run "$snapshot"; then
      echo "removing expired copy $snapshot"
      zfs destroy "$snapshot"
    fi
  done <<<"$listing"
}

# The datasets that hold a verified snapshot of this run, and their copies. Pruning
# works through this list only and never looks for datasets itself.
verified_sources=()
verified_targets=()

verify_history() {
  local source_root="$1"
  local target_root="$2"
  local datasets dataset target

  datasets="$(zfs_read list -H -r -o name "$source_root")"
  while IFS= read -r dataset; do
    target="$target_root${dataset#"$source_root"}"
    verify_copy "$dataset" "$target"
    verified_sources+=("$dataset")
    verified_targets+=("$target")
  done <<<"$datasets"
}

prune_verified() {
  local index

  for index in "${!verified_sources[@]}"; do
    prune_source "${verified_sources[$index]}"
    prune_target "${verified_targets[$index]}" "$@"
  done
}

case "$backup_name" in
  appstate)
    @app_state_replication_commands@
    # With a retention policy, prune only once this run has copied every dataset.
    @app_state_verify_commands@
    @app_state_prune_commands@
    ;;
  k8s)
    replicate_dataset @k8s_backup_dataset@ @k8s_backup_root@ include-parent
    ;;
  *)
    echo "unknown backup target '$backup_name'; expected appstate or k8s" >&2
    exit 64
    ;;
esac
