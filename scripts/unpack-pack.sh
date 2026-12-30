#!/usr/bin/env bash
# unpack-pack.sh <archive> <dir>: unpack a build's tar or tar.gz into <dir>.
#
# Every entry is listed and checked before anything is written. Only plain files
# and folders inside <dir> are taken, up to a count and a total size. The same
# parser lists and unpacks. The limits leave room above the largest packs built
# so far (about 2,400 entries, about 105 MB unpacked).
#
# Environment: UNPACK_MAX_ENTRIES, UNPACK_MAX_BYTES (lower the limits only).
set -euo pipefail

ARCHIVE="${1:?usage: unpack-pack.sh <archive> <dir>}"
DEST="${2:?usage: unpack-pack.sh <archive> <dir>}"

python3 -I - "${ARCHIVE}" "${DEST}" <<'PY'
import os
import sys
import tarfile

archive, dest = sys.argv[1], sys.argv[2]


def die(why):
    sys.exit("[unpack-pack] " + why)


def limit(name, cap):
    value = os.environ.get(name)
    return min(int(value), cap) if value else cap


max_entries = limit("UNPACK_MAX_ENTRIES", 20000)
max_bytes = limit("UNPACK_MAX_BYTES", 512 * 1024 * 1024)

try:
    with tarfile.open(archive, "r:*") as tar:
        members, total = [], 0
        for member in tar:
            if not (member.isreg() or member.isdir()) or member.issparse():
                die("not a plain file or folder: %r" % member.name)
            if member.name.startswith("/") or ".." in member.name.split("/"):
                die("entry outside the target: %r" % member.name)
            members.append(member)
            if len(members) > max_entries:
                die("too many entries (limit %d)" % max_entries)
            if member.isreg():
                total += member.size
            if total > max_bytes:
                die("too large unpacked (limit %d bytes)" % max_bytes)
            member.mode &= 0o755
        os.makedirs(dest, exist_ok=True)
        options = {"filter": "data"} if hasattr(tarfile, "data_filter") else {}
        tar.extractall(dest, members=members, **options)
except (tarfile.TarError, OSError, EOFError) as error:
    die("cannot unpack: %s" % error)
PY
