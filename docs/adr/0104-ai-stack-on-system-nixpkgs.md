# ADR-0104: Build nix-packages for the hosts with the hosts' own nixpkgs

**Status:** Accepted
**Date:** 2026-11-02
**Amended:** 2026-12-31
**History:** [Previous decision text](archive/0104-ai-stack-on-system-nixpkgs-history.md)
**Applies to:** `flake.nix` (`nix-packages` input), `modules/home-manager/services/t3code/` (`t3code-auto-update`); amends [ADR-0077](0077-ai-stack-profile-outside-home-manager.md)

## Context

nix-packages had two nixpkgs inputs: `nixpkgs` (`nixos-25.05`) and
`nixpkgs-unstable`, which T3 Code, herdr and forgejo-runner-cancellation built
on. nix-config made only the first follow its own nixpkgs, and the AI stack
profile (ADR-0077) was built from nix-packages' `promoted` ref with
nix-packages' own lock. That lock only moved by hand, and on 2026-10-30
`nixpkgs-unstable` was still the 2026-07-08 revision.

ADR-0077 accepted this because nothing in the bundle loaded system graphics
drivers. Since nix-config #902 the T3 Code desktop app is launched from the
profile, and it does: built against glibc 2.42, its GPU process could not load
xyz's graphics driver, which needs `GLIBC_2.43`, and the app rendered in
software (nix-config #901). A one-off bump of nix-packages' lock fixed it
(nix-packages #701); without a structural fix the next drift repeats it
(nix-config #904).

## Decision

What nix-packages delivers to a host is built with that host's nixpkgs, not
with nix-packages' own lock.

- nix-packages has one nixpkgs, locked at the revision in nix-config's lock.
  Its daily update run moves it (nix-packages #942), so its own CI tests what
  the hosts build. `nixpkgs-unstable` is an alias for consumers that override
  both names.
- nix-config consumes nix-packages with **both** nixpkgs inputs following its
  own `nixpkgs`. Packages in home profiles, the profile's seed bundle and the
  promoter's consumer verification and configuration gate (ADR-0080) all use
  the nixpkgs the hosts deploy.
- `t3code-auto-update` builds the bundle with nix-packages' `nixpkgs` and
  `nixpkgs-unstable` overridden by the **running system's** nixpkgs, which
  NixOS records in the system flake registry (`/etc/nix/registry.json`, id
  `nixpkgs`, a store path). On a host without that entry the update fails until
  the next timer run, instead of building against another nixpkgs.
- The other owned flakes' own locks (pandora, nix-secrets and the other owned
  inputs) get no scheduled bump. Every owned input nix-config consumes
  follows its `nixpkgs`, except the `bivrost` and `work` inputs, which follow
  the deliberately pinned `nixpkgs-azure-cli`. A source-built provider helper
  also uses an independent, commit-pinned build toolchain, including its matching
  qualification control. This build-only exception does not apply to the stock
  authentication CLI or the AI stack bundle. Apart from these deliberate
  exceptions, owned locks govern only standalone CI and dev shells, and move
  by hand when those need it.

## Alternatives Considered

- **Build the bundle against nix-config's locked nixpkgs**: a nixpkgs bump on
  `dev` is ahead of what a host runs until that host is deployed, and the
  driver comes from the running system.
- **Look up the system's nixpkgs revision and fetch it** (`nixos-version
  --json`): needs a network fetch of nixpkgs, while the registry already names
  the exact local source.
- **Bump the owned flakes' locks in step with nix-config on a schedule**:
  limits drift to one cycle instead of removing it, and adds a job and a bump
  PR per repository.
- **Independent scheduled `nix flake update` in each repository**: simpler,
  but leaves the repositories on different nixpkgs between runs.
- **Keep manual bumps and alert on stale locks**: still lets a drifted lock
  reach a host.

## Consequences

The bundle's glibc and libraries match the system's after each updater run.
A NixOS switch to a new nixpkgs makes the next run (hourly on xyz) build a new
bundle even when `promoted` has not moved, and switch to it like to a new
version. Until then the profile still holds the bundle built
for the previous system.

nix-packages' packages must build with both its own lock (its CI and the
promoter's standalone verification) and the hosts' nixpkgs (nix-config's
checks, the promoter's consumer verification and the updater). A nix-config
nixpkgs bump that breaks one fails nix-config's checks, and the fix lands in
nix-packages, as nix-packages #701 adapted T3 Code to nixpkgs splitting
`t3code` into `t3code.unwrapped` and a wrapper. A promoted revision that
builds with nix-config's lock but not with an older running system makes the
updater fail until that host is deployed.

The updater builds against the running system's nixpkgs, which can be older
than the one nix-packages' CI used, so its T3 Code builds are local; when
nix-config's lock matches the system, the promoter's consumer verification has
already built the same derivations. nix-packages' own `nixpkgs` lock reaches no
host. The updater therefore needs a NixOS host built from the flake; the macOS
host does not use the profile and installs T3 Code as a Homebrew cask
(ADR-0077).

The provider helper's frozen toolchain changes deliberately. Routine host package
set or unrelated input updates do not rebuild it; its source, build recipe,
platform or explicit toolchain pin changes do. This exception does not change
the AI stack bundle's system-package compatibility contract.
