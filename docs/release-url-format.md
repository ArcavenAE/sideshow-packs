# Release URL Format

Stable URL contract for sideshow-packs releases. Used by sideshow's
client-side install path (`aae-orc-wk92`) to resolve `pack@version` to
fetch URLs.

## Tag format

Each release is anchored to a git tag:

```
<pack>-v<semver>[-r<N>]
```

Examples:

- `bmad-v6.3.0`
- `bmad-v6.5.0` (future)
- `vsdd-factory-v1.0.0-rc.23` (prerelease line; rc suffix is part of
  the semver and survives the tag parse)
- `bmad-v6.10.0-r2` (packaging re-issue; see below)

A trailing `-r<N>` is a **packaging revision**: the same upstream
content rebuilt because the packaging layer itself was wrong (first
case: releases cut 2026-07-12 predate the `runtime_links` emit in
pack.yaml, sideshow#109). The revision rides the tag, the artifact
name (`bmad-6.10.0-r2-arcaven.tar.gz`), and
`install.meta pack.packaging_revision`. Absent revision means first
issue, per the absent-field discipline. `r<digits>` at the end of the
tag is unambiguous against prerelease semver (`-rc.N` carries a dot).

Pushing a tag starts nothing. `.github/workflows/release-pack.yml` is started
by hand or by the intake job, from `main`, and its publish job refuses every
pack for now.

## Release page URL

```
https://github.com/ArcavenAE/sideshow-packs/releases/tag/<pack>-v<semver>
```

Example: <https://github.com/ArcavenAE/sideshow-packs/releases/tag/bmad-v6.3.0>

## Asset URL pattern

```
https://github.com/ArcavenAE/sideshow-packs/releases/download/<pack>-v<semver>/<filename>
```

## Asset inventory per release

For pack `<pack>` at version `<v>`:

| Asset | Purpose |
|---|---|
| `<pack>-<v>-arcaven.tar.gz` | The pack tree in sideshow's user-install layout (pack content at root, `.claude/` as sibling) |
| `<pack>-<v>-arcaven.tar.gz.sig` | cosign detached signature over the tarball (raw signature bytes) |
| `<pack>-<v>-arcaven.tar.gz.bundle` | cosign signing bundle: signature + Sigstore Rekor log entry + cert chain (single-file verifiable bundle) |
| `<pack>-<v>-arcaven.tar.gz.attest.bundle` | cosign attestation bundle: in-toto attestation (predicate-type `https://arcaven.com/sideshow/install-meta`, unversioned; releases before 2026-08-01 use `.../install-meta/v0.1.0`) signed via Sigstore |
| `install.meta.yaml` | Human-readable provenance (upstream npm + git + composition + invocation) |
| `install.meta.json` | Machine-readable predicate (same shape as YAML, no comments) |
| `install.meta.yaml.sig` / `install.meta.yaml.bundle` | cosign sig + bundle for the YAML |
| `file-manifest.csv` | Per-file `sha256,size,relpath` — the parity reference for `aae-orc-7dri` |
| `exec-manifest.txt` | Sorted relpaths that must carry exec bits after extraction: the mode-bit contract. Also carried inside the tarball (aae-orc-6la0l), listed in `file-manifest.csv`. 14 entries for bmad 6.12.0; 112 for vsdd-factory at rc.23 |

Both manifests are covered by the signature chain transitively:
`install.meta` records `artifact.file_manifest_sha256` and
`artifact.exec_manifest_sha256`, and `install.meta` itself is the
attestation predicate.

## Resolution by sideshow

Given a request for `bmad@6.3.0`, sideshow's install path constructs:

```
https://github.com/ArcavenAE/sideshow-packs/releases/download/bmad-v6.3.0/bmad-6.3.0-arcaven.tar.gz
```

For verification it also fetches:

```
.../bmad-6.3.0-arcaven.tar.gz.bundle          # signature bundle
.../bmad-6.3.0-arcaven.tar.gz.attest.bundle   # attestation bundle
.../install.meta.json                          # canonical provenance
.../file-manifest.csv                          # post-extract integrity check
```

## Verification recipe (attest-first)

The provenance record you trust is the one inside the verified
attestation, not the standalone `install.meta.json` asset (which is
convenient but unauthenticated on its own). Order matters:

```sh
# 1. Verify the signature bundle (no key needed; Sigstore Rekor backed)
cosign verify-blob \
  --bundle bmad-6.3.0-arcaven.tar.gz.bundle \
  --certificate-identity-regexp "https://github.com/ArcavenAE/sideshow-packs/.github/workflows/.*" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  bmad-6.3.0-arcaven.tar.gz

# 2. Verify the attestation (provenance predicate)
#    --type is "https://arcaven.com/sideshow/install-meta" for releases
#    cut on or after 2026-08-01. This example targets bmad 6.3.0, which
#    predates the change, so it uses the old versioned URI.
cosign verify-blob-attestation \
  --bundle bmad-6.3.0-arcaven.tar.gz.attest.bundle \
  --certificate-identity-regexp "https://github.com/ArcavenAE/sideshow-packs/.github/workflows/.*" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --type "https://arcaven.com/sideshow/install-meta/v0.1.0" \
  bmad-6.3.0-arcaven.tar.gz

# 3. Extract install.meta FROM the verified attestation payload
jq -r '.dsseEnvelope.payload' bmad-6.3.0-arcaven.tar.gz.attest.bundle \
  | base64 -d | jq '.predicate' > install.meta.verified.json

# 3b. Read the shape AFTER verification, never from the URI
jq -r '.schema_version, .schema_stability' install.meta.verified.json

# 4. Check the downloaded manifests against the attested hashes
jq -r '.artifact.file_manifest_sha256' install.meta.verified.json
shasum -a 256 file-manifest.csv     # must match
jq -r '.artifact.exec_manifest_sha256' install.meta.verified.json
shasum -a 256 exec-manifest.txt     # must match
```

Steps 1-2 should print `Verified OK`. Any other output (signature
mismatch, identity mismatch, Rekor lookup failure, hash mismatch) is a
tampering or misconfiguration signal — refuse the artifact.

After extract, a sideshow client additionally verifies the tree
against the now-authenticated manifests: sha256 per file from
`file-manifest.csv` (bytes), and the exec bit on every path in
`exec-manifest.txt` (modes). This catches extraction-time corruption
and ensures the install state reproduces the signed contract exactly.
Older releases (bmad-v6.x cut before this contract) predate
`exec-manifest.txt` and the attested manifest hashes; for those, only
steps 1-2 plus the file-manifest byte check apply.

## Identity binding

Releases are bound to:

- **Repository:** `ArcavenAE/sideshow-packs`
- **Workflow:** every pack signed so far carries the identity of
  `.github/workflows/build-pack.yml` on `refs/heads/main`. That file is removed;
  `.github/workflows/release-pack.yml` replaces it and publishes nothing yet.
- **OIDC issuer:** `https://token.actions.githubusercontent.com`

The cosign keyless signing flow embeds these into the certificate's
SAN and OIDC claims. Verification regex patterns above are anchored to
this binding. Future release-channel work (`stable` / `next`, per the
F24 charter) may layer additional identity rules on top — those are
separate trust decisions, not URL changes.

## Tag re-cuts

If a tag must be re-cut (e.g., the first published artifacts had a
build defect like the missing-signing-on-tag-trigger bug fixed in
[e666f4f][2]), follow this procedure:

1. `gh release delete <tag> --yes` — remove the prior draft release
2. `git push --delete origin <tag>` — remove the remote tag
3. `git tag -d <tag>` — remove the local tag
4. Apply the fix to `main`
5. `git tag -s <tag> -m "..."` — re-sign the tag at the fix commit
6. `git push origin <tag>`. A tag push starts no build, and publishing is not
   open, so a re-cut cannot be completed for now.

Re-cuts are reversible only while the release is still draft.

Beyond draft, immutability is scoped by `acquisition.release_line` in
the artifact's own `install.meta`, not by GitHub's draft flag alone:

- `release_line: stable` — published artifacts are immutable. Defects
  are corrected via overlay artifacts (`aae-orc-10vq`), a new minor
  version, or a packaging revision (`-r<N>` tag, new release beside
  the immutable original) — never by mutating a published asset.
- `release_line: prerelease` — the line is disposable. A prerelease tag
  may be deleted and re-cut, and consumers are told not to pin to it.
  Prerelease tags must also carry GitHub's prerelease flag so the two
  records agree.

## Schema versioning

`install.meta.yaml` and `install.meta.json` declare two separate things
at the top, and the separation is load-bearing (`aae-orc-d3nq.13`):

| Field | Answers | Changes when |
|---|---|---|
| `schema_version` | which shape is this | any field is added, removed, or retyped |
| `schema_stability` | do we promise it | the shape is ratified (`draft` → `stable`) |

Splitting them means adding a field never requires renaming anything
already published, and a consumer compares a version number rather than
parsing a `-draft` suffix. Today: bmad emits `0.1.1`, vsdd-factory emits
`0.2.0`, both `draft`. The two packs model different upstreams (npm
composition vs git subtree), so a single ratified shape covering both
waits on `aae-orc-bgbm`'s multi-backend source types. Bumps follow
`docs/schema-versioning.md` in the sideshow repo (`aae-orc-xe7l`).

**Bump `schema_version` on every field change.** This is the whole point
of the unversioned predicate type: bumping is now free, so there is no
reason to let a version string label two different shapes. bmad's
`0.1.0` → `0.1.1` bump exists for exactly this reason. `5f3d4a4` added
`artifact.file_manifest_sha256` and `exec_manifest_sha256` to the bmad
builder and this change added `schema_stability` and `acquisition`,
neither moving the version, which would have put a second distinct shape
under `0.1.0` at the next bmad cut. Nothing published changed; the
collision was prevented rather than repaired.

### Absent fields in already-published artifacts

Nine bmad releases and one vsdd-factory release were published before
the fields above existed. They are `release_line: stable` (bmad) or
already validated against by a pilot (vsdd rc.23), so they stay as they
are. A consumer resolves them by **probing for fields, never by
inferring a field set from `schema_version`**:

| Field | Absent means | Consumer behavior |
|---|---|---|
| `schema_stability` | predates the split | treat as `draft`; nothing published was ever ratified |
| `acquisition` | predates the block | infer from `upstream`: `npm_package` present → npm-composition/stable; `subtree_path` present → direct-tree |
| `artifact.file_manifest_sha256` / `exec_manifest_sha256` | predates `5f3d4a4` | the manifest-hash check is **unavailable**, not failed. Warn; never refuse. Refusing fails all nine published bmad releases |

Two further consequences measured against the published artifacts:

- **Top-level key sets differ by pack, not just by version.** bmad
  carries `composition` and `install_invocation`; vsdd-factory carries
  `activation` and `content`. Neither is a version difference. Presence
  checks are mandatory regardless of how schema versioning evolves.
- **`schema_version` is not always plain semver in the wild.** vsdd
  rc.23 published `0.2.0-draft`. A parser must tolerate a prerelease
  suffix on read even though nothing emits one now. rc.23 is a
  disposable prerelease line, so this string will not recur.

Measured 2026-08-01 against downloaded `install.meta.json` from
`bmad-v6.3.0`, `bmad-v6.10.0`, and `vsdd-factory-v1.0.0-rc.23`.

### Predicate type

The cosign attestation predicate type is
`https://arcaven.com/sideshow/install-meta`, with **no version segment**.
It identifies the kind of document; the shape is `schema_version`,
in-band, read after verification.

This departs from the SLSA convention (`slsa.dev/provenance/v1`)
deliberately. Encoding the schema version in the URI couples a string
that published artifacts freeze to a schema that is still growing
fields, which turns every field addition into a coordinated rename with
a permanent consumer special case. It buys no security property: the
signature and CI identity are the trust anchor either way, and nothing
here routes on `--type` before decoding the payload.

Releases cut before 2026-08-01 (bmad 6.3.0 through 6.10.0, and
vsdd-factory 1.0.0-rc.23) attest under the old
`.../install-meta/v0.1.0`. They are published and stay as they are. A
verifier accepts both URIs; that two-entry list was already required by
the 0.1.0 / 0.2.x split across the two packs.

## Related

- `aae-orc-u84w` — first release cut (this work).
- `aae-orc-wk92` — sideshow client-side fetch + verify (next).
- `aae-orc-ibil` — frozen-composition pipeline (closed; this is its
  publishing surface).
- `aae-orc-mezl` — pluggable source backends. Today's only backend is
  GitHub Releases (this URL format). Future backends layer on top.
- `aae-orc-bgbm` — `install.meta` schema v0.2 (build env + builder
  identity + multi-backend source types).

[2]: https://github.com/ArcavenAE/sideshow-packs/commit/e666f4f

## Latest marker policy

The repo-wide GitHub Latest marker tracks the **highest published
(non-draft) bmad pack version**. It is set explicitly at publish time
(`gh release edit <tag> --latest`), never left to GitHub's default,
which follows publish order and lands on the wrong release after a
batch backfill (observed 2026-07-12: nine releases published within
seconds left Latest on `bmad-v6.3.0` for two weeks; corrected
2026-07-30, `aae-orc-l7t7`). The upstream-intake workflow verifies the
marker on every run and self-heals drift.

Consumers must **never resolve `/releases/latest`**. This repo
publishes multiple packs over time (`aae-orc-zb12` onboarding), so a
single repo-wide marker cannot identify "the current version" of any
one pack. Resolution is always by explicit tag (`<pack>-v<semver>`)
per this document. The marker exists for humans landing on the repo
page, nothing else.

## Publishing gotchas

- **Never push more than 3 tags in one `git push`.** GitHub suppresses
  push events beyond three tags per push — workflows silently do not
  fire (hit 2026-07-12: 8 `bmad-v*` tags pushed together triggered
  zero builds). Recovery: `workflow_dispatch` with `publish=true` per
  version — the release step attaches to the already-pushed tag.
- Releases are created as **drafts** by design (both tag-trigger and
  dispatch); publishing the draft is a deliberate second step
  (`gh api -X PATCH .../releases/<id> -f draft=false`).
