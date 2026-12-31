**History of** [ADR-0092](../0092-t3-preview-browser-from-nix.md): text replaced on 2026-12-31.

# ADR-0092: Provide T3's preview browser from the Nix package

nix-packages took upstream's own Linux build of T3, so evaluating the package no
longer reads T3's source. From the decision:

> nix-packages builds the pinned browser alongside T3: it reads the version and
> archive hash from the T3 source being built, fetches the same archive and
> patches it to load its libraries from the store.

From the consequences:

> If T3 changes how it declares the pin,
> evaluating the T3 package fails, so the update is held back until the
> extraction is updated (nix-packages ADR-0003). Reading the pin is import from
> derivation, so evaluating the T3 package, and the xyz configuration that seeds
> the ai-stack profile, fetches the T3 source and needs import from derivation
> enabled.
