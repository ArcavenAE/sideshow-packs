#!/usr/bin/env bash
# sign-pack.sh <dir>: sign the checked files of one pack.
#
# Only the test pack and vsdd-factory 1.0.0-rc.25, from a run started by hand,
# are signed for now. The hashes are compared again here, before anything is
# signed. vsdd-factory must also pass unpack-pack.sh and hold the same content as
# the published archive; compare-published.py names the two extra files it may
# hold.
#
# Environment: PACK, VERSION, EVENT, ACTOR, PACK_HASHES, COSIGN (default:
# cosign). For vsdd-factory: PUBLISHED, PUBLISHED_EXEC, PUBLISHED_MANIFEST (files)
# and the _SHA256 of each.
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

if [[ "${PACK}" == "vsdd-factory" ]]; then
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
