#!/usr/bin/env bash
# sign-pack.sh <dir>: sign the checked files of one pack.
#
# Only the test pack and vsdd-factory 1.0.0-rc.25, from a run started by hand,
# are signed for now. The hashes are compared again here, before anything is
# signed. install.meta.yaml and provenance.json must name this pack and version,
# and for vsdd-factory the commit the register pins. vsdd-factory must also pass
# unpack-pack.sh and hold the same content as the published archive;
# compare-published.py names the two extra files it may hold.
#
# Environment: PACK, VERSION, EVENT, ACTOR, PACK_HASHES, COSIGN (default:
# cosign). For vsdd-factory: PUBLISHED, PUBLISHED_EXEC, PUBLISHED_MANIFEST (files)
# and the _SHA256 of each; VSDD_REGISTER overrides the register for the tests.
# Needs yq.
set -euo pipefail

die() { echo "[sign-pack] $*" >&2; exit 1; }

DIR="${1:?usage: sign-pack.sh <dir>}"
COSIGN="${COSIGN:-cosign}"

[[ "${PACK:-}" == "testpack" || ( "${PACK:-}" == "vsdd-factory" && "${VERSION:-}" == "1.0.0-rc.25" ) ]] \
    || die "only testpack and vsdd-factory 1.0.0-rc.25 are signed for now (asked for: ${PACK:-none} ${VERSION:-})"
# A run the intake starts is a workflow_dispatch too; its actor gives it away.
[[ "${EVENT:-}" == "workflow_dispatch" && -n "${ACTOR:-}" && "${ACTOR}" != "github-actions[bot]" ]] \
    || die "signing needs a run started by hand"

bash "$(dirname "${BASH_SOURCE[0]}")/release-hashes.sh" verify "${DIR}"

archives=("${DIR}"/*-arcaven.tar.gz)
ARCHIVE="${archives[0]}"
[[ "$(basename "${ARCHIVE}")" == "${PACK}-${VERSION:-}-arcaven.tar.gz" ]] \
    || die "not the ${PACK} ${VERSION:-} archive: $(basename "${ARCHIVE}")"

# what the two signed metadata files say must be what was asked for
for f in install.meta.yaml provenance.json; do
    names="$(yq -r '.pack.name, .pack.version' "${DIR}/${f}")" || die "${f} cannot be read"
    [[ "${names}" == "${PACK}"$'\n'"${VERSION:-}" ]] || die "${f} does not name ${PACK} ${VERSION:-}"
done

if [[ "${PACK}" == "vsdd-factory" ]]; then
    register="${VSDD_REGISTER:-$(dirname "${BASH_SOURCE[0]}")/../registry/vsdd-factory-pack-support.yaml}"
    pin="$(VERSION="${VERSION}" yq -r '.validated[] | select(.min == strenv(VERSION) and .max == strenv(VERSION)) | .upstream_commit' "${register}")" \
        || die "cannot read the register: ${register}"
    [[ "${pin}" =~ ^[0-9a-f]{40}$ ]] || die "no one pinned commit for ${PACK} ${VERSION} in the register"
    for f in install.meta.yaml provenance.json; do
        commit="$(yq -r '.upstream.commit_sha' "${DIR}/${f}")" || die "${f} cannot be read"
        [[ "${commit}" == "${pin}" ]] || die "${f} does not name the pinned commit ${pin}"
    done
    [[ -f "${PUBLISHED:-}" && -n "${PUBLISHED_SHA256:-}" ]] \
        || die "vsdd-factory needs the published archive and its hash"
    [[ -f "${PUBLISHED_EXEC:-}" && -n "${PUBLISHED_EXEC_SHA256:-}" \
        && -f "${PUBLISHED_MANIFEST:-}" && -n "${PUBLISHED_MANIFEST_SHA256:-}" ]] \
        || die "vsdd-factory needs each published companion and its hash"
    # The comparison reads entries only, so the unpack step first checks the
    # form of the archive that is about to be signed.
    scratch="$(mktemp -d)"
    trap 'rm -rf "${scratch}"' EXIT
    bash "$(dirname "${BASH_SOURCE[0]}")/unpack-pack.sh" "${ARCHIVE}" "${scratch}/unpacked" \
        || die "the unpack step refuses the archive"
    python3 -I "$(dirname "${BASH_SOURCE[0]}")/compare-published.py" \
        "${PUBLISHED}" "${PUBLISHED_SHA256}" "${ARCHIVE}" "${PACK}-${VERSION}" \
        "${PUBLISHED_EXEC}" "${PUBLISHED_EXEC_SHA256}" \
        "${PUBLISHED_MANIFEST}" "${PUBLISHED_MANIFEST_SHA256}"
fi

"${COSIGN}" sign-blob --yes --bundle "${ARCHIVE}.bundle" "${ARCHIVE}"
"${COSIGN}" sign-blob --yes --bundle "${DIR}/install.meta.yaml.bundle" "${DIR}/install.meta.yaml"
"${COSIGN}" attest-blob --yes --predicate "${DIR}/provenance.json" \
    --type "https://arcaven.com/sideshow/install-meta" \
    --bundle "${ARCHIVE}.attest.v2.bundle" "${ARCHIVE}"

# attestation takes this one checked file, not a pattern
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    echo "archive=${ARCHIVE}" >> "${GITHUB_OUTPUT}"
fi
