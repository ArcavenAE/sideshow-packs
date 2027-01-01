#!/usr/bin/env bash
# unpack-pack.sh <archive> <dir>: unpack a build's tar or tar.gz into <dir>.
#
# The .tar or .tar.gz is first unpacked to one stream, counting every byte. Every
# entry is then listed and checked before anything is written: only plain files
# and folders inside <dir>, no folder entry with a size, up to a count, and
# nothing but zeros after the last one. The same parser lists and unpacks.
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
        if member.isdir() and (member.size or header_size(stream, member)):
            die("folder entry with a size: %r" % member.name)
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
        with tarfile.open(fileobj=stream, mode="r:") as tar:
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
