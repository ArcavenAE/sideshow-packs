#!/usr/bin/env bash
# unpack-pack.sh <archive> <dir>: unpack a build's tar or tar.gz into <dir>.
#
# The .tar or .tar.gz is first unpacked to one temporary stream, counting every
# byte. Every entry is then listed and checked before anything is created in
# <dir>: only plain files and folders inside <dir>, up to a count, and nothing
# but zeros after the last one. The same parser lists and unpacks.
#
# The unpack step applies a pack-specific rule: entries treated as directories
# must have zero resolved size and a zero size field in their own header. It
# checks entries before creating or extracting files in the destination; a
# temporary decompressed stream is written first. The rule is stricter than the
# tar format's treatment of directory size metadata. A directory is an entry of
# the directory type, or of the old empty type whose name, as the archive gave
# it, ends in "/".
#
# The size limit covers the whole stream (headers, metadata, data and padding).
# It leaves room above the largest packs measured (about 2,400 entries, about
# 107 MB of stream).
#
# Environment: UNPACK_MAX_ENTRIES, UNPACK_MAX_BYTES (lower the limits only).
set -euo pipefail

ARCHIVE="${1:?usage: unpack-pack.sh <archive> <dir>}"
DEST="${2:?usage: unpack-pack.sh <archive> <dir>}"

python3 -I - "${ARCHIVE}" "${DEST}" <<'PY'
import gzip
import os
import sys
import tarfile
import tempfile
import zlib

archive, dest = sys.argv[1], sys.argv[2]


def die(why):
    sys.exit("[unpack-pack] " + why)


def limit(name, cap):
    value = os.environ.get(name)
    return min(int(value), cap) if value else cap


max_entries = limit("UNPACK_MAX_ENTRIES", 20000)
max_bytes = limit("UNPACK_MAX_BYTES", 512 * 1024 * 1024)



def unpacked(source, stream):
    """Copy the archive's tar stream into stream, never past max_bytes."""
    size = 0
    for chunk in iter(lambda: source.read(1 << 20), b""):
        size += len(chunk)
        if size > max_bytes:
            die("too large unpacked (limit %d bytes)" % max_bytes)
        stream.write(chunk)
    stream.seek(0)
    return size


class Entry(tarfile.TarInfo):
    """Keeps the name as the archive gave it, before tarfile drops a trailing "/".

    The header, a GNU long name and a pax record can each name an entry; the one
    tarfile applies last wins here too.
    """

    given = ""

    def __setattr__(self, key, value):
        super().__setattr__(key, value)
        if key == "name":
            self.given = value

    def _apply_pax_info(self, pax_headers, encoding, errors):
        super()._apply_pax_info(pax_headers, encoding, errors)
        for key, value in pax_headers.items():
            if key in ("path", "GNU.sparse.name"):
                self.given = value


def header_size(stream, member):
    """The size in the entry's own header, which a pax record can override."""
    stream.seek(member.offset_data - tarfile.BLOCKSIZE)
    return tarfile.nti(stream.read(tarfile.BLOCKSIZE)[124:136])


def listed(tar, stream):
    """Every entry, each one checked."""
    members = []
    for member in tar:
        if not (member.isreg() or member.isdir()) or member.issparse():
            die("not a plain file or folder: %r" % member.name)
        if member.name.startswith("/") or ".." in member.name.split("/"):
            die("entry outside the target: %r" % member.name)
        if member.isdir() or (member.type == tarfile.AREGTYPE and member.given.endswith("/")):
            if member.size or header_size(stream, member):
                die("folder entry with a size: %r" % member.name)
            member.type = tarfile.DIRTYPE
            member.name = member.name.rstrip("/")
        members.append(member)
        if len(members) > max_entries:
            die("too many entries (limit %d)" % max_entries)
        member.mode &= 0o755
    return members


try:
    with open(archive, "rb") as probe:
        opener = gzip.open if probe.read(2) == b"\x1f\x8b" else open
    with opener(archive, "rb") as source, tempfile.TemporaryFile() as stream:
        size = unpacked(source, stream)
        with tarfile.open(fileobj=stream, mode="r:", tarinfo=Entry) as tar:
            members = listed(tar, stream)
            # the parser stops quietly at a header it cannot read, so look at what it left
            end = tar.offset
            if end > size:
                die("cannot unpack: an entry is cut short")
            stream.seek(end)
            for chunk in iter(lambda: stream.read(1 << 20), b""):
                if chunk.count(0) != len(chunk):
                    die("bytes after the last entry are not a tar entry")
            os.makedirs(dest, exist_ok=True)
            options = {"filter": "data"} if hasattr(tarfile, "data_filter") else {}
            tar.extractall(dest, members=members, **options)
except (tarfile.TarError, OSError, EOFError, zlib.error) as error:
    die("cannot unpack: %s" % error)
PY
