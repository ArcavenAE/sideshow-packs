#!/usr/bin/env bash
# check-pack.sh <build-dir> <out-dir>: write the release files for one pack from
# its pinned sources, after the build's archive matches them.
#
# The pack is put together a second time, here, by this repository's own scripts
# from the commits the register pins (the testpack has no upstream, so it is put
# together from this repository's own files). For wardrobe that also runs the
# packer in the wardrobe repository, only at the pinned commit. The build's archive must hold
# exactly the same paths, types, modes and contents, as one archive with nothing
# after its last entry. <out-dir> gets the files made here; nothing the build
# wrote is copied. In its install.meta, signing.status is set to
# "see-signature-bundle", which holds before and after signing.
#
# Environment: PACK, VERSION, EXPECTED_SHA (may be empty). The source and
# register overrides of the build scripts are for the tests.
set -euo pipefail

die() { echo "[check-pack] $*" >&2; exit 1; }

BUILD_DIR="${1:?usage: check-pack.sh <build-dir> <out-dir>}"
OUT="${2:?usage: check-pack.sh <build-dir> <out-dir>}"
PACK="${PACK:?PACK is required}"
VERSION="${VERSION:?VERSION is required}"
EXPECTED_SHA="${EXPECTED_SHA:-}"
SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export COPYFILE_DISABLE=1 COSIGN=0

WORK="$(mktemp -d -t check-pack-XXXXXX)" || exit 1
trap 'rm -rf "$WORK"' EXIT
OWN="${WORK}/own"
mkdir -p "${OWN}"

case "${PACK}" in
    bmad) BMAD_VERSION="${VERSION}" OUT_DIR="${OWN}" bash "${SD}/build-bmad-skills.sh" ;;
    # an empty expected commit makes the build take the register's pin
    vsdd-factory) VSDD_VERSION="${VERSION}" EXPECTED_UPSTREAM_SHA="" OUT_DIR="${OWN}" bash "${SD}/build-vsdd-factory.sh" ;;
    wardrobe)
        # the build runs the fetched scripts/pack.sh, so one full pinned commit
        # is required before anything is fetched
        # yq reads * in a compared string as a wildcard
        [[ "${VERSION}" =~ ^[0-9A-Za-z][0-9A-Za-z.-]*$ ]] || die "not a version: ${VERSION}"
        register="${WARDROBE_REGISTER:-${SD}/../registry/wardrobe-pack-support.yaml}"
        entry='[.validated[] | select(.min == strenv(VERSION) and .max == strenv(VERSION))]'
        count="$(VERSION="${VERSION}" yq "${entry} | length" "${register}")" \
            || die "cannot read the register: ${register}"
        [[ "${count}" != 0 ]] || die "no pinned commit for wardrobe ${VERSION} in the register"
        [[ "${count}" == 1 ]] || die "more than one register entry for wardrobe ${VERSION}"
        pin="$(VERSION="${VERSION}" yq -r "${entry} | .[0].upstream_commit // \"\"" "${register}")"
        [[ -n "${pin}" ]] || die "no pinned commit for wardrobe ${VERSION} in the register"
        [[ "${pin}" =~ ^[0-9a-f]{40}$ ]] || die "not a full commit for wardrobe ${VERSION}: ${pin}"
        # the build refuses a tag at any other commit before it runs pack.sh
        WARDROBE_VERSION="${VERSION}" EXPECTED_UPSTREAM_SHA="${pin}" OUT_DIR="${OWN}" bash "${SD}/build-wardrobe.sh"
        ;;
    testpack) VERSION="${VERSION}" OUT_DIR="${OWN}" bash "${SD}/build-testpack.sh" ;;
    *) die "no register pins the sources of ${PACK}, so it cannot be checked" ;;
esac

if [[ -n "${EXPECTED_SHA}" && "${PACK}" != "testpack" ]]; then
    got="$(jq -r '.upstream.commit_sha' "${OWN}/install.meta.json")"
    [[ "${got}" == "${EXPECTED_SHA}" ]] || die "the register pins ${got}, expected ${EXPECTED_SHA}"
fi

NAME="${PACK}-${VERSION}"
ARCHIVE="${NAME}-arcaven.tar.gz"
[[ -f "${BUILD_DIR}/${ARCHIVE}" && ! -L "${BUILD_DIR}/${ARCHIVE}" ]] || die "missing from the build: ${ARCHIVE}"

# One archive with nothing after its last entry, within the size limits.
bash "${SD}/unpack-pack.sh" "${BUILD_DIR}/${ARCHIVE}" "${WORK}/built" \
    || die "cannot read the archive: ${ARCHIVE}"

python3 -I - "${OWN}/${ARCHIVE}" "${BUILD_DIR}/${ARCHIVE}" "${NAME}" <<'PY'
import hashlib
import sys
import tarfile
import zlib

own, built, top = sys.argv[1:]
MAX_ENTRIES, MAX_BYTES = 20000, 512 * 1024 * 1024


def die(why):
    sys.exit("[check-pack] " + why)


def entries(path):
    """name -> (type, mode, sha256) for every entry."""
    found, total = {}, 0
    with tarfile.open(path, "r:gz") as tar:
        for member in tar:
            if not (member.isreg() or member.isdir()) or member.issparse():
                die("not a plain file or folder: %r" % member.name)
            if member.name in found:
                die("listed twice: %r" % member.name)
            total += member.size
            if len(found) >= MAX_ENTRIES or total > MAX_BYTES:
                die("the archive is too large")
            digest = ""
            if member.isreg():
                digest = hashlib.sha256(tar.extractfile(member).read()).hexdigest()
            found[member.name] = ("file" if member.isreg() else "folder", member.mode, digest)
    return found


try:
    want, have = entries(own), entries(built)
except (tarfile.TarError, OSError, EOFError, zlib.error) as error:
    die("cannot read the archive: %s" % error)

problems = []
for name in sorted(want.keys() | have.keys()):
    shown = name[len(top) + 1:] if name.startswith(top + "/") else name
    if not shown.isprintable():
        shown = repr(shown)
    if name not in have:
        problems.append("missing: " + shown)
    elif name not in want:
        problems.append("not expected: " + shown)
    elif want[name][0] != have[name][0]:
        problems.append("type differs: " + shown)
    else:
        if want[name][1] != have[name][1]:
            problems.append("mode differs: " + shown)
        if want[name][2] != have[name][2]:
            problems.append("content differs: " + shown)
for why in problems[:20]:
    print("[check-pack] " + why, file=sys.stderr)
if problems:
    die("the build does not match the pinned sources (%d difference(s))" % len(problems))
PY

mkdir -p "${OUT}"
for f in "${ARCHIVE}" file-manifest.csv exec-manifest.txt install.meta.json install.meta.yaml; do
    cp "${OWN}/${f}" "${OUT}/"
done
jq '.signing.status = "see-signature-bundle"' "${OWN}/install.meta.json" > "${OUT}/install.meta.json"
yq -p json -o yaml '.' "${OUT}/install.meta.json" > "${OUT}/install.meta.yaml"
echo "[check-pack] ${NAME}: the build matches the pinned sources"
