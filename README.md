# sideshow-packs

Frozen-composition publishing pipeline for Arcaven-curated sideshow packs.

Produces signed, versioned tarballs of multi-source content packs (BMAD,
VSDD, etc.) suitable for consumption by
[sideshow](https://github.com/ArcavenAE/sideshow) without executing
untrusted JavaScript on user machines.

**Status:** MVP. **First release published: [`bmad-v6.3.0`](https://github.com/ArcavenAE/sideshow-packs/releases/tag/bmad-v6.3.0)**
(2026-04-26, signed via cosign keyless OIDC). vsdd-factory + dark-factory
pending (aae-orc-amet).

**Visibility:** public. The build script + workflow are not source
materials we need to restrict. Release-asset tarballs contain upstream
content under upstream licenses (bmad-method is MIT). When a future
pack ships content that genuinely cannot be redistributed, that
specific pack moves to a private mirror or alternate distribution
channel; today's bmad arc has no such constraint. Visibility was
flipped from private during u84w because GitHub's free plan blocks
`actions/attest-build-provenance` on private repos.

## Release URL format

See [`docs/release-url-format.md`](docs/release-url-format.md) for the
canonical contract: tag pattern, asset filenames, verification recipe,
identity binding. Sideshow's client-side fetch + verify
(`aae-orc-wk92`) consumes that contract.

## Packaging-support register

`registry/<pack>-pack-support.yaml` records, per pack: the validated version
brackets (with evidence), the pipeline assumptions that define
"supported," and the known upstream wrinkles (version-bracketed, with
the adaptation each one required). `scripts/check-support.sh` gates
every build on it: versions outside all validated brackets refuse to
build unless `ALLOW_UNSUPPORTED=1` is set locally (this does not apply to
vsdd-factory, whose build needs a validated bracket with a pinned commit), and
the refusal message points at
[`registry/pack-support-revalidation-runbook.md`](registry/pack-support-revalidation-runbook.md)
— executable instructions for an LLM or human to re-validate a new
version and extend the bracket with evidence. The register tracks
upstream packaging wrinkles; published-artifact defects are the
separate known-defects registry (`aae-orc-ztg5`).

## Pin lag

External modules are pinned to the newest tag published on or before the
upstream release date, so a pack never picks up a module release that came
after it. `scripts/pin-lag.sh <install.meta.yaml>` lists, per module, the
upstream tags newer than the pin. It reports and exits 0; it does not gate.

## What this produces

For each pack version, the pipeline emits:

- `<pack>-<version>-arcaven.tar.gz` — the pack tree in sideshow's
  user-install layout (pack content at root, `.claude/` as sibling for
  tool bindings).
- `install.meta.yaml` — provenance manifest: upstream git sha, npm
  tarball sha, per-module versions + sources, install invocation,
  tarball sha256.
- `file-manifest.csv` — per-file sha256 + size.
- `install.meta.yaml.sig` + `install.meta.yaml.bundle` — cosign
  signature + Sigstore Rekor transparency log bundle.
- `<pack>-<version>-arcaven.tar.gz.sig` + `.bundle` — same for the
  tarball itself.
- Provenance attestation via `cosign attest-blob` — SLSA/in-toto
  attestation linking tarball sha to upstream source shas.

## Distribution

Signed artifacts are published as GitHub Release assets on this repo
(private). sideshow's `install.source` contract (aae-orc-h07h) will
reference the release URLs. A stripped-down public mirror will be
added later via `aae-orc-<TBD>`.

## Local build

Requires: `git`, `jq`, `yq`, `python3` 3.11 or newer, `bash`.

```sh
BMAD_VERSION=7.3.0 bash scripts/build-bmad-skills.sh
ls artifacts/
```

This clones the upstream release and writes an unsigned pack to
`./artifacts/`.

No new bmad 6.x packs are built: `scripts/build-bmad.sh` refuses a 6.x
version, its 6.3.0 default included. Published 6.x packs stay usable.

## CI build

`.github/workflows/release-pack.yml` runs from `main` only, started by hand or
by the intake job; a tag push starts nothing. It builds, checks, tests, signs
and publishes in separate jobs, each with only the permissions it needs. For
now it signs only the small `testpack`, from a run started by hand, and
publishes no pack.

The test job runs `scripts/try-pack.sh` on macOS and Ubuntu. It refuses names
that differ only by case or Unicode form, anything left beside the pack's folder
after unpacking, a path from this repository's build jobs (matched on its leading
bytes), executable bits that do not match `exec-manifest.txt`, and a pack script
that fails or leaves the store changed. Only the testpack has a script so far.

The check job runs `scripts/check-pack.sh`: it puts the pack together again from
the commits the register pins, requires the build's archive to hold exactly the
same paths, modes and contents in one archive with nothing after its last entry,
and writes the release files itself. A version
with no pinned commit is not built. The `testpack` is the exception: it has no
upstream, is put together from this repository's own files and needs no pin. For
the wardrobe pack the job runs `scripts/pack.sh` from the wardrobe repository,
only at the commit `registry/wardrobe-pack-support.yaml` pins. Approving a pin
trusts that packer with the whole check job. That register
pins no version yet, so no wardrobe release passes this job.

## Related orchestrator issues

- `aae-orc-ibil` — this pipeline (the one you're reading).
- `aae-orc-entu` — source-material provenance chain (consumed by the
  `cosign attest-blob` step).
- `aae-orc-mezl` — pluggable source backends (consumers install via
  GitHub Releases backend; future: CDN, apt, plugin marketplace).
- `aae-orc-h07h` — `pack.yaml install:` contract that references the
  signed artifacts from this pipeline.
- `aae-orc-10vq` — overlay artifact spec; overlays also publish via this
  pipeline.
- `aae-orc-7dri` — install parity test consumes `file-manifest.csv` as
  the golden reference.
- `aae-orc-amet` — VSDD ecosystem packs (vsdd, dark-factory, vsdd-factory)
  to add next.

See also `_kos/findings/finding-025-*` and `finding-027-*` in the orc
repo for the probe evidence this pipeline is built from.
