# Succeeds when no Longhorn volume is attached to this host: no mount of its
# block devices, and no iSCSI session to one of its engines.
attached=0
while read -r device target _; do
  if [[ "$device" == /dev/longhorn/* ]]; then
    echo "mounted: $device on $target" >&2
    attached=1
  fi
done </proc/mounts
for name in /sys/class/iscsi_session/session*/targetname; do
  [[ -r "$name" ]] || continue
  target="$(<"$name")"
  if [[ "$target" == iqn.2019-10.io.longhorn:* ]]; then
    echo "attached: ${target#*:}" >&2
    attached=1
  fi
done
exit "$attached"
