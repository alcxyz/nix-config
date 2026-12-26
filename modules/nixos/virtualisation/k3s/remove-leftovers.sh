# Remove what a stopped k3s leaves in the running system: its containers,
# mounts, network namespaces, interfaces, packet filter rules and one kernel
# setting. Everything goes by the names k3s gives it. No file is deleted, and
# rules of other software are not rewritten, unlike in k3s-killall.sh, which
# saves and restores the whole filter table.
#
# Runs again without effect. Fails, and says why, when something stays.

log() { printf '%s\n' "$*"; }
die() {
  printf '<3>%s\n' "$*" >&2
  exit 1
}

case "$(systemctl show --property ActiveState --value k3s.service)" in
  inactive | failed) ;;
  *) die "k3s is running; nothing was removed" ;;
esac

# The containers of an attached volume serve its block device. Without them,
# writes that are still in memory are lost.
if ! k3s-volumes-detached; then
  die "volumes are still attached; nothing was removed"
fi

# kube-proxy lets other machines address this host's loopback, and guards that
# with a rule of its own. The setting has to go before the rule.
sysctl --quiet --write net.ipv4.conf.all.route_localnet=0

shims() {
  local pid
  for pid in $(pgrep --full 'containerd-shim.* -address /run/k3s/containerd/containerd\.sock' || true); do
    [[ -r /proc/$pid/comm && "$(<"/proc/$pid/comm")" == containerd-shim* ]] && echo "$pid"
  done
  return 0
}

# Every pod is below this slice. Many programs ignore the first signal when they
# are the first process of a container, so they get half a minute.
if [[ -n "$(systemctl list-units --all --plain --no-legend 'kubepods*.slice')" ]]; then
  log "stopping the pods that k3s left running"
  if ! timeout 30 systemctl stop kubepods.slice; then
    systemctl kill --signal=KILL kubepods.slice || true
    systemctl stop kubepods.slice
  fi
  # A container that had to be killed is no failure of the host.
  systemctl reset-failed 'cri-containerd-*.scope' || true
fi
for signal in TERM KILL; do
  mapfile -t left < <(shims)
  ((${#left[@]})) || break
  log "ending ${#left[@]} container supervisors with SIG$signal"
  kill -s "$signal" "${left[@]}" 2>/dev/null || true
  for _ in {1..20}; do
    [[ -z "$(shims)" ]] && break
    sleep 0.5
  done
done
[[ -z "$(shims)" ]] || die "container supervisors survived"

# The newest mount first. A busy one fails here instead of being detached.
mounts() {
  awk '$5 ~ "^/(run/k3s|var/lib/kubelet)/" {print $5}' /proc/self/mountinfo | tac
}
while read -r target; do
  umount -- "$(printf '%b' "$target")" || log "could not unmount $target"
done < <(mounts)
[[ -z "$(mounts)" ]] || die "mounts of k3s are still there"

while read -r namespace; do
  ip netns delete "$namespace"
done < <(ip netns list | awk '$1 ~ /^cni-/ {print $1}')

if ip link show cni0 &>/dev/null; then
  while read -r port; do
    ip link delete "$port" 2>/dev/null || true
  done < <(ip -oneline link show master cni0 | awk -F': ' '{sub(/@.*/, "", $2); print $2}')
fi
for interface in cni0 flannel.1 flannel-v6.1 kube-ipvs0; do
  if ip link show "$interface" &>/dev/null; then
    log "removing interface $interface"
    ip link delete "$interface"
  fi
done

# One transaction for each table, which names only the chains of k3s and the
# rules that lead there. A rule added elsewhere meanwhile is not lost.
own='(KUBE|CNI|FLANNEL)-'
remove_rules() {
  local command=$1 table=$2 saved jumps chain
  local -a chains
  saved="$("$command-save" -t "$table")" || return 1
  mapfile -t chains < <(sed -nE "s/^:(${own}[^ ]*) .*/\1/p" <<<"$saved")
  jumps="$(grep -E '^-A ' <<<"$saved" | grep -vE "^-A ${own}" |
    grep -E -- "-[jg] ${own}|--comment \"KUBE-ROUTER " | sed 's/^-A /-D /' || true)"
  ((${#chains[@]})) || [[ -n "$jumps" ]] || return 0
  log "$command $table: removing ${#chains[@]} chains"
  {
    echo "*$table"
    # Naming a chain empties it, so that none refers to another.
    for chain in "${chains[@]}"; do echo ":$chain - [0:0]"; done
    [[ -z "$jumps" ]] || echo "$jumps"
    for chain in "${chains[@]}"; do echo "-X $chain"; done
    echo COMMIT
  } | "$command-restore" --wait 10 --noflush
}
for command in iptables ip6tables; do
  for table in raw mangle nat filter; do
    # Another program may change the table between reading and writing it.
    for attempt in 1 2 3 4 5; do
      remove_rules "$command" "$table" && break
      ((attempt < 5)) || die "$command $table still has rules of k3s"
      sleep 1
    done
  done
done

while read -r set; do
  ipset destroy "$set"
done < <(ipset list -name | grep -E '^(inet6:)?KUBE-' || true)

log "nothing of k3s is left in the running system"
