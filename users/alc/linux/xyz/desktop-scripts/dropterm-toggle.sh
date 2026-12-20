# The caller sets HYPRSCRATCH_CONFIG to the generated hyprscratch configuration.
is_dropterm() {
  hyprctl activewindow -j \
    | jq -e '.initialClass == "dropterm" or .initialTitle == "dropterm"' >/dev/null
}

wait_until() {
  for _ in $(seq 1 80); do
    "$@" && return 0
    sleep 0.025
  done
  return 1
}

daemon_listens() {
  nc -z -U /tmp/hyprscratch/hyprscratch.sock >/dev/null 2>&1
}

dropterm_is_configured() {
  daemon_listens && hyprscratch get-config 2>/dev/null | grep -q dropterm
}

# "hyprscratch toggle" succeeds even without a daemon. Hyprland starts one at
# login; start it here after a crash or when a deploy introduces it.
if ! daemon_listens; then
  hyprctl eval \
    "hl.dispatch(hl.dsp.exec_cmd(\"hyprscratch init clean --config=$HYPRSCRATCH_CONFIG\"))" \
    >/dev/null
  if ! wait_until dropterm_is_configured; then
    echo "hyprscratch did not start" >&2
    exit 1
  fi
fi

was_active=false
if is_dropterm; then
  was_active=true
fi

hyprscratch toggle dropterm >/dev/null

# An active dropterm was just hidden; there is nothing to place.
if [[ "$was_active" == true ]]; then
  exit 0
fi

if ! wait_until is_dropterm; then
  echo "dropterm did not open" >&2
  exit 1
fi

# Moving between monitors keeps the old offset, so center on every summon.
hyprctl eval 'hl.dispatch(hl.dsp.window.center())' >/dev/null
