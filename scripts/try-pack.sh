#!/usr/bin/env bash
# try-pack.sh <checked-dir>: try a checked pack on a clean machine, before it is
# signed. The archive is unpacked under a folder with a space in its name and
# refused when:
#   - two names in it differ only by case
#   - a file holds a path from our own build jobs (other projects' build paths,
#     as in their compiled binaries, are not looked for)
#   - its executable files are not the ones exec-manifest.txt lists
#   - the pack's script fails, or writes into the unpacked pack
# The script is run with an empty HOME and none of the caller's environment.
# Only the testpack names a script; other packs are unpacked and searched.
#
# Needs jq and python3.
set -euo pipefail

die() { echo "[try-pack] $*" >&2; exit 1; }

CHECKED="${1:?usage: try-pack.sh <checked-dir>}"
SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

archives=("${CHECKED}"/*-arcaven.tar.gz)
[[ ${#archives[@]} == 1 && -f "${archives[0]}" ]] || die "expected one archive in ${CHECKED}"
ARCHIVE="${archives[0]}"
PACK="$(jq -er '.pack.name' "${CHECKED}/install.meta.json")" || die "install.meta.json names no pack"
NAME="$(basename "${ARCHIVE}" -arcaven.tar.gz)"

WORK="$(mktemp -d -t try-pack-XXXXXX)" || exit 1
trap 'rm -rf "$WORK"' EXIT
STORE="${WORK}/install home/.local/share/sideshow/packs"
EMPTY="${WORK}/empty home"
mkdir -p "${STORE}" "${EMPTY}"

# from the listing: a disk that ignores case would keep only one of the two
python3 -I - "${ARCHIVE}" <<'PY' || die "the archive cannot be installed on every system"
import sys, tarfile, unicodedata

seen = {}
with tarfile.open(sys.argv[1]) as tar:
    for member in tar:
        parts = member.name.split("/")
        for end in range(1, len(parts) + 1):
            name = "/".join(parts[:end])
            other = seen.setdefault(unicodedata.normalize("NFC", name).casefold(), name)
            if other != name:
                sys.exit("[try-pack] names differ only by case: %r and %r" % (other, name))
PY

bash "${SD}/unpack-pack.sh" "${ARCHIVE}" "${STORE}" || die "cannot unpack the archive"
ROOT="${STORE}/${NAME}"
[[ -d "${ROOT}" ]] || die "the archive has no folder ${NAME}"

python3 -I - "${ROOT}" "${CHECKED}/exec-manifest.txt" <<'PY' || die "the pack does not install cleanly"
import os, re, sys

root, manifest = sys.argv[1:]
# the checkout and temp folder of a hosted runner, and the work folders our
# build scripts make
BUILD_PATH = re.compile(
    rb"/(?:home|Users)/runner/work/(?:_temp|sideshow-packs)/"
    rb"|/(?:tmp|T)/(?:bmad-skills|bmad-pack|vsdd-pack|wardrobe-pack|testpack|check-pack)"
    rb"-[A-Za-z0-9]{6}(?:\.[A-Za-z0-9]+)?/"
)
with open(manifest, encoding="utf-8") as f:
    listed = set(f.read().splitlines())

problems, executable = [], set()
for folder, _, files in os.walk(root):
    for file in files:
        path = os.path.join(folder, file)
        name = os.path.relpath(path, root)
        if os.stat(path).st_mode & 0o100:
            executable.add(name)
        with open(path, "rb") as f:
            if BUILD_PATH.search(f.read()):
                problems.append("build machine path in %s" % name)
for name in sorted(listed - executable):
    if os.path.isfile(os.path.join(root, name)):
        problems.append("lost its executable bit: %s" % name)
    else:
        problems.append("listed as executable but missing: %s" % name)
problems += ["executable but not listed: %s" % name for name in sorted(executable - listed)]
for why in problems[:20]:
    print("[try-pack] " + why, file=sys.stderr)
sys.exit(1 if problems else 0)
PY

# snapshot: one line per entry under the pack: name, mode and content
snapshot() {
    python3 -I - "${ROOT}" <<'PY'
import hashlib, os, stat, sys

root = sys.argv[1]
for folder, folders, files in os.walk(root):
    for entry in folders + files:
        path = os.path.join(folder, entry)
        info = os.lstat(path)
        content = ""
        if stat.S_ISREG(info.st_mode):
            with open(path, "rb") as f:
                content = hashlib.sha256(f.read()).hexdigest()
        elif stat.S_ISLNK(info.st_mode):
            content = os.readlink(path)
        print("%s\t%o %s" % (os.path.relpath(path, root), info.st_mode, content))
PY
}

case "${PACK}" in
    testpack) script=hello.sh ;;
    *) script="" ;;
esac
if [[ -z "${script}" ]]; then
    echo "[try-pack] ${NAME}: installs cleanly; no script to run for ${PACK}"
    exit 0
fi

snapshot > "${WORK}/before"
status=0
(cd "${EMPTY}" && env -i HOME="${EMPTY}" PATH=/usr/bin:/bin "${ROOT}/${script}") || status=$?
snapshot > "${WORK}/after"
echo "[try-pack] ran ${script}"

changed="$(LC_ALL=C comm -3 <(LC_ALL=C sort "${WORK}/before") <(LC_ALL=C sort "${WORK}/after") \
    | sed 's/^\t//' | cut -f1 | LC_ALL=C sort -u)"
if [[ -n "${changed}" ]]; then
    while IFS= read -r name; do
        echo "[try-pack] wrote into the store: ${name}" >&2
    done <<<"${changed}"
    die "${script} changed the installed pack"
fi
[[ "${status}" == 0 ]] || die "${script} failed (exit ${status})"
echo "[try-pack] ${NAME}: installs cleanly and its script leaves the pack as it was"
