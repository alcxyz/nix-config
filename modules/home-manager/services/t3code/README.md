# T3 Code servers

T3 Code and its providers run from the Nix profile
`~/.local/state/nix/profiles/ai-stack`, which Home Manager only creates when it
is missing. After that [t3-update](https://git.alc.xyz/alcxyz/nix-packages/src/branch/dev/tools/t3-update/README.md)
from nix-packages owns it ([ADR-0077](../../../../docs/adr/0077-ai-stack-profile-outside-home-manager.md)).

## Updates

With `autoUpdate.enable`, a timer starts `t3code-auto-update.service`, which
runs `t3-update run`. It builds the `ai-stack-upstream` bundle from the
nix-packages branch `promoted`, which moves only after this repository's
checks passed with it (ADR-0080), against the running system's nixpkgs
(ADR-0104). Then it waits for a moment in which no instance has live work,
copies the databases of all instances, and restarts the running ones together
on the new version. While they are busy, systemd tries again every 15 minutes.

It never goes back by itself. If an update fails, or finds a damaged database,
later runs fail without touching anything until you either keep the new version
or go back, which drops what the servers did since the update. The updater's README describes the state
it leaves behind and what counts as live work. Backups and its notes between
runs are in `~/.local/state/t3-update`.

```sh
systemctl --user start t3code-auto-update   # update now, once idle
journalctl --user -u t3code-auto-update -n 20
t3-update idle                              # exit status 75 with live work
```

A Home Manager activation never restarts an instance. A changed unit takes effect
at the next update, usually within a day. After a changed port, restart the
instance by hand: until then the updater finds no answer at the new one and fails
without touching anything.

Every restart is appended to `services.t3code.restartLog`
(`~/.local/state/t3code/managed-restarts.log`: time, tool, units, change). The
`t3code-restart-notice` Claude Code `SessionStart` hook, installed by
`programs.ai`, runs only inside a T3 unit's cgroup and reports, once per
session, that unit's restarts that happened after the session's first
transcript entry (`~/.local/state/t3code/notified/` remembers what each session
was told), so an agent learns which unit restarted and when. T3 itself adds a
note listing the cancelled background work, and Claude Code reports background
commands that did not finish before the previous process ended. Codex sessions
get only T3's note.

## Session environment

Every instance starts through `t3code-session-env`, which sources Home
Manager's `hm-session-vars.sh` from the profile before it runs `t3`. The units
run it through the stable link `~/.local/state/t3code/bin/t3code-session-env`,
so a rebuild of the wrapper alone does not change their command or restart T3. The user
manager starts T3 at boot, before the graphical login imports those variables,
so without it agent shells would lack `home.sessionVariables` and
`home.sessionPath` until the next restart. The file is read again at every
start, even when the login already imported an older copy, so a restart picks
up the current values. A missing file is logged and T3 starts without it.

With `programs.ai.agentForge` enabled, the wrapper then gives agent sessions
the agent forge account: `FORGEJO_API_TOKEN_FILE` names its token,
and `GIT_CONFIG_*` entries, appended to any already set, send pushes to the
forge over HTTPS with only its credential helper. With
`programs.ai.agentGithub` enabled, it also exports the GitHub App's settings
for the `gh` in T3's package (gh-app's pass-through) and adds `GIT_CONFIG_*`
entries for github.com, so the App's installation repositories use its token
and everything else the operator's `gh` login. `agentSessionVariables` are
exported last, as literal values that are never expanded, so an agent
identity's credential files can replace the operator's under the same variable
names. Login shells keep the operator's account. Since the
link does not change, running instances pick this up at their next restart.

## Memory

`agentMemory.max` and `agentMemory.swapMax` limit all agent sessions of all
instances together. T3 puts them in `app-t3code-agents.slice` and limits that
to the host's memory less 4 GiB. The option limits the slice above it, so it
holds whatever T3 sets. It is a drop-in that a deploy applies to running
sessions without restarting them. The servers themselves are outside the slice,
and so is anything an agent starts with `systemd-run --user` without
`--slice=app-t3code-agents.slice`.

```sh
systemctl --user show app-t3code.slice -p MemoryCurrent -p MemoryMax
```

## Additional instances

`services.t3code.instances.<name>` runs another server as
`t3code-<name>.service` with its own port and state directory (default
`~/.t3-<name>`), for example to keep one group of projects out of the primary
sidebar:

```nix
services.t3code.instances.work.port = 3774;
```

Instances share the primary server's profile and updates. An update restarts
every running instance together, and only once none of them has live work.
Stopped instances stay stopped.
Projects and threads do not move between instances, and T3's agent tools only
reach projects in their own instance. Open each new port in the host firewall
and give it its own edge route.

## Preview browser

T3 renders previews with a pinned Chrome headless shell that it downloads into
each base directory, and that download cannot find its libraries on NixOS.
The nix-packages T3 package bundles the same build with its libraries linked
from the store. Before each instance starts, `t3code-link-preview-browser`
links that build into the instance's `tools/chrome-headless-shell` directory,
where T3 treats it as installed ([ADR-0092](../../../../docs/adr/0092-t3-preview-browser-from-nix.md)).
A T3 package without the bundle leaves T3's own download in place.
