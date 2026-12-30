#!/usr/bin/env bash
# sign-pack.sh <dir>: sign the checked files of one pack.
#
# Only the test pack, from a run started by hand, is signed for now. The hashes
# are compared again here, before anything is signed.
#
# Environment: PACK, EVENT, ACTOR, PACK_HASHES, COSIGN (default: cosign).
set -euo pipefail

die() { echo "[sign-pack] $*" >&2; exit 1; }

DIR="${1:?usage: sign-pack.sh <dir>}"
COSIGN="${COSIGN:-cosign}"

[[ "${PACK:-}" == "testpack" ]] || die "only testpack is signed for now (asked for: ${PACK:-none})"
# A run the intake starts is a workflow_dispatch too; its actor gives it away.
[[ "${EVENT:-}" == "workflow_dispatch" && -n "${ACTOR:-}" && "${ACTOR}" != "github-actions[bot]" ]] \
    || die "signing needs a run started by hand"

bash "$(dirname "${BASH_SOURCE[0]}")/release-hashes.sh" verify "${DIR}"

archives=("${DIR}"/*-arcaven.tar.gz)
ARCHIVE="${archives[0]}"
[[ "$(basename "${ARCHIVE}")" == testpack-* ]] || die "not a testpack archive: $(basename "${ARCHIVE}")"

"${COSIGN}" sign-blob --yes --bundle "${ARCHIVE}.bundle" "${ARCHIVE}"
"${COSIGN}" sign-blob --yes --bundle "${DIR}/install.meta.yaml.bundle" "${DIR}/install.meta.yaml"
"${COSIGN}" attest-blob --yes --predicate "${DIR}/provenance.json" \
    --type "https://arcaven.com/sideshow/install-meta" \
    --bundle "${ARCHIVE}.attest.v2.bundle" "${ARCHIVE}"

# attestation takes this one checked file, not a pattern
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    echo "archive=${ARCHIVE}" >> "${GITHUB_OUTPUT}"
fi
