#!/usr/bin/env bash
# release-hashes.sh: one hash for every file a release signs or publishes.
#
#   release-hashes.sh record <dir>   print "<sha256>  <name>" for each file
#   release-hashes.sh verify <dir>   compare <dir> with the lines in PACK_HASHES
#
# release-pack.yml passes the recorded lines between jobs as a job output, never
# as a stored file.
set -euo pipefail

die() { echo "[release-hashes] $*" >&2; exit 1; }

NAMED=(provenance.json file-manifest.csv exec-manifest.txt install.meta.json install.meta.yaml)

sha_of() {
    if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'
    else shasum -a 256 "$1" | awk '{print $1}'; fi
}

plain_file() { [[ -f "$1" && ! -L "$1" ]]; }

record() {
    local archives=("${DIR}"/*-arcaven.tar.gz) name
    [[ ${#archives[@]} == 1 ]] && plain_file "${archives[0]}" || die "expected exactly one archive in ${DIR}"
    for name in "$(basename "${archives[0]}")" "${NAMED[@]}"; do
        [[ "${name}" =~ ^[A-Za-z0-9._-]+$ ]] || die "unexpected file name"
        plain_file "${DIR}/${name}" || die "missing: ${name}"
        printf '%s  %s\n' "$(sha_of "${DIR}/${name}")" "${name}"
    done
}

verify() {
    local hashes="${PACK_HASHES:-}" names=" " sum name want archive_count=0 f
    [[ -n "${hashes}" ]] || die "no hashes were passed on"
    while read -r sum name; do
        [[ "${sum}" =~ ^[0-9a-f]{64}$ && "${name}" =~ ^[A-Za-z0-9._-]+$ ]] || die "a hash line is not readable"
        names+="${name} "
        [[ "${name}" == *-arcaven.tar.gz ]] && archive_count=$((archive_count + 1))
        plain_file "${DIR}/${name}" || die "missing: ${name}"
        [[ "$(sha_of "${DIR}/${name}")" == "${sum}" ]] || die "changed: ${name}"
    done <<< "${hashes}"
    for want in "${NAMED[@]}"; do
        [[ "${names}" == *" ${want} "* ]] || die "no hash for ${want}"
    done
    [[ ${archive_count} == 1 ]] || die "no hash for exactly one archive"
    # everything in the folder, hidden names too, has to be a listed plain file
    shopt -s dotglob nullglob
    for f in "${DIR}"/*; do
        name="${f##*/}"
        [[ "${name}" =~ ^[A-Za-z0-9._-]+$ && "${names}" == *" ${name} "* ]] && plain_file "${f}" \
            || die "unlisted: ${name}"
    done
}

MODE="${1:-}"
DIR="${2:?usage: release-hashes.sh record|verify <dir>}"
case "${MODE}" in
    record) record ;;
    verify) verify ;;
    *) die "usage: release-hashes.sh record|verify <dir>" ;;
esac
