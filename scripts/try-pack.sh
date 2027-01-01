#!/usr/bin/env bash
# try-pack.sh <checked-dir>: try a checked pack on a clean machine. The archive
# is unpacked into a store under a folder with a space in its name and refused
# when:
#   - two names in it differ only by case or Unicode form
#   - anything is left beside the pack's folder after unpacking
#   - a file holds a path from this repository's build jobs (other projects'
#     build paths, as in their compiled binaries, are not looked for). A match
#     is on the leading bytes: it ends where the next byte is not an ASCII
#     letter, digit, dot, underscore or hyphen
#   - its executable files are not the ones exec-manifest.txt lists
#   - the pack's script fails, or leaves the store changed
# The store is compared before the script starts and after it returns: every
# name, type, mode, file content and link target, the store itself included.
# The script is run with an empty HOME, no input and none of the caller's
# environment. Only the testpack names a script; other packs are unpacked and
# searched.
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
                sys.exit("[try-pack] names differ only by case or Unicode form: %r and %r" % (other, name))
PY

bash "${SD}/unpack-pack.sh" "${ARCHIVE}" "${STORE}" || die "cannot unpack the archive"
ROOT="${STORE}/${NAME}"
[[ -d "${ROOT}" ]] || die "the archive has no folder ${NAME}"

python3 -I - "${ROOT}" "${CHECKED}/exec-manifest.txt" <<'PY' || die "the pack does not install cleanly"
import os, re, sys

root, manifest = sys.argv[1:]
# the checkout and temp folder of a hosted runner, and the work folders this
# repository's build scripts make, whether or not a file name follows
BUILD_PATH = re.compile(
    rb"(?:/(?:home|Users)/runner/work/(?:_temp|sideshow-packs)"
    rb"|/(?:tmp|T)/(?:bmad-skills|bmad-pack|bmad-pin|bmad-registry|vsdd-pack|wardrobe-pack|testpack|check-pack)"
    rb"-[A-Za-z0-9]{6}(?:\.[A-Za-z0-9]+)?)"
    rb"(?![A-Za-z0-9._-])"
)


def show(name):
    return name if name.isprintable() else repr(name)


def stop(error):
    raise error


# one name per line feed, as write-exec-manifest.sh writes it
with open(manifest, "rb") as f:
    lines = f.read().decode("utf-8", "surrogateescape").split("\n")
if lines[-1] == "":
    lines.pop()
listed = set(lines)

problems, executable = [], set()
store, top = os.path.split(root)
for entry in sorted(os.listdir(store)):
    if entry != top:
        problems.append("entry outside %s: %s" % (top, show(entry)))
for folder, _, files in os.walk(root, onerror=stop):
    for file in files:
        path = os.path.join(folder, file)
        name = os.path.relpath(path, root)
        if os.stat(path).st_mode & 0o100:
            executable.add(name)
        with open(path, "rb") as f:
            if BUILD_PATH.search(f.read()):
                problems.append("build machine path in %s" % show(name))
for name in sorted(listed - executable):
    if os.path.isfile(os.path.join(root, name)):
        problems.append("lost its executable bit: %s" % show(name))
    else:
        problems.append("listed as executable but missing: %s" % show(name))
problems += ["executable but not listed: %s" % show(name) for name in sorted(executable - listed)]
for why in problems[:20]:
    print("[try-pack] " + why, file=sys.stderr)
sys.exit(1 if problems else 0)
PY

# snapshot <out>: the store and everything under it, as one JSON object of
# name: [mode with type, content hash or link target]
snapshot() {
    python3 -I - "${STORE}" "$1" <<'PY'
import hashlib, json, os, stat, sys

store, out = sys.argv[1:]
seen = {}


def record(path):
    info = os.lstat(path)
    content = ""
    if stat.S_ISREG(info.st_mode):
        with open(path, "rb") as f:
            content = hashlib.sha256(f.read()).hexdigest()
    elif stat.S_ISLNK(info.st_mode):
        content = os.readlink(path)
    seen[os.path.relpath(path, store)] = [info.st_mode, content]


def stop(error):
    raise error


record(store)
for folder, folders, files in os.walk(store, onerror=stop):
    for entry in folders + files:
        record(os.path.join(folder, entry))
with open(out, "w") as f:
    json.dump(seen, f)
PY
}

# compare: exit 0 when the two snapshots are equal, 3 after naming what differs
compare() {
    python3 -I - "${STORE}" "${ROOT}" "${WORK}/before" "${WORK}/after" <<'PY'
import json, os, sys

store, root, before_file, after_file = sys.argv[1:]
with open(before_file) as f:
    before = json.load(f)
with open(after_file) as f:
    after = json.load(f)
changed = sorted(name for name in before.keys() | after.keys() if before.get(name) != after.get(name))
for name in changed[:20]:
    # as seen from the pack's folder
    seen = os.path.relpath(os.path.normpath(os.path.join(store, name)), root)
    print("[try-pack] wrote into the store: %s" % (seen if seen.isprintable() else repr(seen)), file=sys.stderr)
sys.exit(3 if changed else 0)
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

# sha256 <file>: its digest on stdout
sha256() { python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1" </dev/null; }

snapshot "${WORK}/before" || die "cannot read the store before ${script} runs"
# the first snapshot is checked before the comparison
first="$(sha256 "${WORK}/before")" || die "cannot hash the first snapshot of the store"
status=0
(cd "${EMPTY}" && env -i HOME="${EMPTY}" PATH=/usr/bin:/bin "${ROOT}/${script}" </dev/null) || status=$?
echo "[try-pack] ran ${script}"
snapshot "${WORK}/after" || die "cannot read the store after ${script}"

again="$(sha256 "${WORK}/before")" || die "cannot hash the first snapshot of the store"
[[ "${again}" == "${first}" ]] || die "the first snapshot of the store was changed while ${script} ran"
differs=0
compare || differs=$?
case "${differs}" in
    0) ;;
    3) die "${script} changed the store" ;;
    *) die "cannot compare the store after ${script}" ;;
esac
[[ "${status}" == 0 ]] || die "${script} failed (exit ${status})"
echo "[try-pack] ${NAME}: installs cleanly and the store is unchanged after its script"
