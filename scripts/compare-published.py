#!/usr/bin/env python3
"""compare-published.py <published> <sha256> <checked>

Both archives must hold the same paths, types, modes and contents. Owner and
time are not compared. <published> must have the named sha256. Nothing is
unpacked.
"""

import hashlib
import sys
import tarfile
import zlib


def die(why):
    sys.exit("[compare-published] " + why)


def entries(path):
    """name -> (type, mode, sha256) for every entry."""
    found = {}
    with tarfile.open(path, "r:gz") as tar:
        for member in tar:
            if not (member.isreg() or member.isdir()) or member.issparse():
                die("cannot compare: not a plain file or folder: %r" % member.name)
            if member.name in found:
                die("cannot compare: listed twice: %r" % member.name)
            digest = ""
            if member.isreg():
                digest = hashlib.sha256(tar.extractfile(member).read()).hexdigest()
            found[member.name] = ("file" if member.isreg() else "folder", member.mode, digest)
    if not found:
        die("cannot compare: no entries")
    return found


def main(published, want_sha, checked):
    try:
        with open(published, "rb") as handle:
            got_sha = hashlib.sha256(handle.read()).hexdigest()
    except OSError as error:
        die("cannot read the published archive: %s" % error)
    if got_sha != want_sha:
        die("the published archive has another hash: " + got_sha)

    try:
        want, have = entries(published), entries(checked)
    except (tarfile.TarError, OSError, EOFError, zlib.error) as error:
        die("cannot compare: %s" % error)

    differ = sorted(n for n in want.keys() | have.keys() if want.get(n) != have.get(n))
    for name in differ[:20]:
        if name not in have:
            why = "missing"
        elif name not in want:
            why = "not published"
        else:
            why = "differs"
        print("[compare-published] %s: %r" % (why, name), file=sys.stderr)
    if differ:
        die("the content does not match the published archive (%d difference(s))" % len(differ))


if __name__ == "__main__":
    if len(sys.argv) != 4:
        die("usage: compare-published.py <published> <sha256> <checked>")
    main(*sys.argv[1:])
