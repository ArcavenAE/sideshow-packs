#!/usr/bin/env python3
"""compare-published.py <published> <sha256> <checked> <top> <exec> <sha256> <manifest> <sha256>

Both archives must hold the same paths, types, modes and contents. Owner and
time are not compared. <published>, <exec> and <manifest> must each have the
named sha256. Nothing is unpacked.

<exec> and <manifest> are the exec-manifest.txt and file-manifest.csv published
beside the archive. <checked> may also hold, under <top>, those two files that
<published> lacks, each as a 0644 file: exec-manifest.txt equal to <exec>, and,
only beside it, file-manifest.csv equal to <manifest> plus the one row for <exec>.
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


def pinned(path, want_sha, what):
    """The bytes of <path>, which must have the named sha256."""
    try:
        with open(path, "rb") as handle:
            data = handle.read()
    except OSError as error:
        die("cannot read the %s: %s" % (what, error))
    got_sha = hashlib.sha256(data).hexdigest()
    if got_sha != want_sha:
        die("the %s has another hash: %s" % (what, got_sha))
    return data


def with_row(manifest, name, data):
    """<manifest> (sha256,size,path rows in path order) with one row added."""
    rows = manifest.splitlines(keepends=True)
    row = b"%s,%d,%s\n" % (hashlib.sha256(data).hexdigest().encode(), len(data), name)
    at = next((i for i, old in enumerate(rows) if old.split(b",", 2)[-1].rstrip(b"\n") > name), len(rows))
    return b"".join(rows[:at] + [row] + rows[at:])


def main(published, want_sha, checked, top, exec_path, exec_sha, manifest_path, manifest_sha):
    pinned(published, want_sha, "published archive")
    listed = pinned(exec_path, exec_sha, "published companion")
    manifest = pinned(manifest_path, manifest_sha, "published companion")
    extra = {
        top + "/exec-manifest.txt": listed,
        top + "/file-manifest.csv": with_row(manifest, b"exec-manifest.txt", listed),
    }
    allowed = {name: ("file", 0o644, hashlib.sha256(data).hexdigest()) for name, data in extra.items()}

    try:
        want, have = entries(published), entries(checked)
    except (tarfile.TarError, OSError, EOFError, zlib.error) as error:
        die("cannot compare: %s" % error)

    # the manifest lists exec-manifest.txt, so it is no extra without that file
    if top + "/exec-manifest.txt" not in have:
        del allowed[top + "/file-manifest.csv"]

    differ = sorted(
        n for n in want.keys() | have.keys()
        if want.get(n) != have.get(n) and not (n not in want and have[n] == allowed.get(n))
    )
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
    if len(sys.argv) != 9:
        die("usage: compare-published.py <published> <sha256> <checked> <top> <exec> <sha256> <manifest> <sha256>")
    main(*sys.argv[1:])
