#!/usr/bin/env bash
# Tests for the release scripts: the per-file hashes passed between jobs, what
# the sign step accepts, and the publish step. cosign is a stand-in that only
# records its arguments; nothing is signed and nothing leaves the machine.
#
#   bash scripts/test-release-pack.sh
#
# CI runs this via .github/workflows/intake-tests.yml.
set -uo pipefail

SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIR="$(mktemp -d -t release-pack-XXXXXX)" || exit 1
trap 'rm -rf "$DIR"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1"; [[ -f "${2:-}" ]] && sed 's/^/    /' "$2"; }

printf '#!/bin/sh\necho "$*" >> "%s/cosign-calls"\n' "$DIR" > "$DIR/cosign"
chmod 755 "$DIR/cosign"

# meta <dir> <file> <pack> <version> [commit]: the metadata fields signing reads;
# JSON is also YAML, so one form serves both files
meta() {
    printf '{"pack": {"name": "%s", "version": "%s"}, "upstream": {"commit_sha": "%s"}}\n' \
        "$3" "$4" "${5:-}" > "$1/$2"
}
fixture() { # dir: the five files a checked pack holds
    mkdir -p "$1"
    echo archive > "$1/testpack-0.0.1-arcaven.tar.gz"
    meta "$1" provenance.json testpack 0.0.1
    echo manifest > "$1/file-manifest.csv"
    echo exec > "$1/exec-manifest.txt"
    echo meta > "$1/install.meta.json"
    meta "$1" install.meta.yaml testpack 0.0.1
}
hashes() { bash "$SD/release-hashes.sh" record "$1" 2>"$DIR/record.err"; }

sign() { # dir output-file, extra env assignments
    local d="$1" out="$2"
    shift 2
    : > "$DIR/cosign-calls"
    env PACK=testpack VERSION=0.0.1 EVENT=workflow_dispatch ACTOR=a-person COSIGN="$DIR/cosign" PACK_HASHES="$H" "$@" \
        bash "$SD/sign-pack.sh" "$d" > "$out" 2>&1
}
signed_nothing() { [[ ! -s "$DIR/cosign-calls" ]]; }

echo "=== R1: unchanged files verify and are signed ==="
fixture "$DIR/r1"
H="$(hashes "$DIR/r1")"
if [[ "$(grep -c . <<<"$H")" == 6 ]]; then ok "R1 six files recorded"; else bad "R1 record" "$DIR/record.err"; fi
if PACK_HASHES="$H" bash "$SD/release-hashes.sh" verify "$DIR/r1" >"$DIR/r1.out" 2>&1; then ok "R1 verify"; else bad "R1 verify" "$DIR/r1.out"; fi
if sign "$DIR/r1" "$DIR/r1s.out" && [[ "$(grep -c . "$DIR/cosign-calls")" == 3 ]] \
    && grep -q 'attest-blob .*--predicate .*provenance.json .*\.attest\.v2\.bundle' "$DIR/cosign-calls"; then
    ok "R1 archive and metadata signed, provenance attested"
else bad "R1 sign" "$DIR/r1s.out"; fi

echo "=== R2: signing refuses when any one file changed after the check ==="
n=0
for f in testpack-0.0.1-arcaven.tar.gz provenance.json file-manifest.csv exec-manifest.txt install.meta.json install.meta.yaml; do
    n=$((n + 1))
    fixture "$DIR/r2-$n"
    H="$(hashes "$DIR/r2-$n")"
    echo changed >> "$DIR/r2-$n/$f"
    if ! sign "$DIR/r2-$n" "$DIR/r2.out" && grep -qF "changed: $f" "$DIR/r2.out" && signed_nothing; then
        ok "R2 $f"
    else bad "R2 $f" "$DIR/r2.out"; fi
done

echo "=== R3: a short, empty or missing hash list is refused ==="
fixture "$DIR/r3"
full="$(hashes "$DIR/r3")"
H=""
if ! sign "$DIR/r3" "$DIR/r3.out" && grep -q 'no hashes' "$DIR/r3.out" && signed_nothing; then ok "R3 empty list"; else bad "R3 empty list" "$DIR/r3.out"; fi
H="$(grep -v 'provenance.json' <<<"$full")"
if ! sign "$DIR/r3" "$DIR/r3.out" && grep -q 'no hash for provenance.json' "$DIR/r3.out" && signed_nothing; then ok "R3 short list"; else bad "R3 short list" "$DIR/r3.out"; fi

echo "=== R4: only a testpack started by hand is signed ==="
fixture "$DIR/r4"
H="$(hashes "$DIR/r4")"
refuses() { # name pattern, env assignments
    local name="$1" pattern="$2"
    shift 2
    if ! sign "$DIR/r4" "$DIR/r4.out" "$@" && grep -q "$pattern" "$DIR/r4.out" && signed_nothing; then
        ok "R4 $name"
    else bad "R4 $name" "$DIR/r4.out"; fi
}
refuses "bmad refused" 'signed for now' PACK=bmad
refuses "vsdd-factory refused" 'signed for now' PACK=vsdd-factory
refuses "wardrobe refused" 'signed for now' PACK=wardrobe
refuses "a run started by the intake is refused" 'by hand' ACTOR='github-actions[bot]'
refuses "an unnamed actor is refused" 'by hand' ACTOR=
refuses "another event is refused" 'by hand' EVENT=schedule

refuses_dir() { # name pattern dir
    if ! sign "$3" "$DIR/r7.out" && grep -q "$2" "$DIR/r7.out" && signed_nothing; then ok "$1"; else bad "$1" "$DIR/r7.out"; fi
}

echo "=== R7: the archive must be a testpack, whatever the pack input says ==="
fixture "$DIR/r7"
mv "$DIR/r7/testpack-0.0.1-arcaven.tar.gz" "$DIR/r7/bmad-7.3.0-arcaven.tar.gz"
H="$(hashes "$DIR/r7")"
refuses_dir "R7 another pack's archive" 'not .*archive' "$DIR/r7"

echo "=== R8: a listed file that is gone is refused ==="
fixture "$DIR/r8"
H="$(hashes "$DIR/r8")"
mv "$DIR/r8/exec-manifest.txt" "$DIR/r8.gone"
refuses_dir "R8 missing file" 'missing: exec-manifest.txt' "$DIR/r8"

echo "=== R13: vsdd-factory 1.0.0-rc.25 is signed only when it matches the published archive ==="
VV=1.0.0-rc.25
VA="vsdd-factory-${VV}-arcaven.tar.gz"

# make_tar <out> <change> [mtime]: a small archive, with one change made to it
make_tar() {
    python3 -I - "$1" "$2" "${3:-0}" "vsdd-factory-${VV}" <<'PY'
import hashlib, io, sys, tarfile
out, change, mtime, top = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
entries = {"": ("d", 0o755, b""), "/a.md": ("f", 0o644, b"a\n"), "/run.sh": ("f", 0o755, b"run\n")}
if change == "byte": entries["/a.md"] = ("f", 0o644, b"b\n")
if change == "extra": entries["/extra.md"] = ("f", 0o644, b"x\n")
if change == "missing": del entries["/a.md"]
if change == "mode": entries["/run.sh"] = ("f", 0o644, b"run\n")
if change == "type": entries["/a.md"] = ("d", 0o644, b"")
if change == "renamed": entries["/b.md"] = entries.pop("/a.md")
# a file the published archive lacks, beside its published companion
name, listed = "/exec-manifest.txt", b"755 run.sh\n"
if change.startswith("exec"): entries[name] = ("f", 0o644, listed)
if change == "exec-changed": entries[name] = ("f", 0o644, b"755 other.sh\n")
if change == "exec-short": entries[name] = ("f", 0o644, listed[:-1])
if change == "exec-empty": entries[name] = ("f", 0o644, b"")
if change == "exec-mode": entries[name] = ("f", 0o755, listed)
if change == "exec-folder": entries[name] = ("d", 0o644, b"")
if change == "exec-nested": entries["/sub" + name] = entries.pop(name)
if change == "exec-third": entries["/third.md"] = ("f", 0o644, b"x\n")
if change == "exec-byte": entries["/a.md"] = ("f", 0o644, b"b\n")
if change == "exec-missing": del entries["/a.md"]
# the published file manifest, plus the one row for exec-manifest.txt
def row(path, data): return b"%s,%d,%s\n" % (hashlib.sha256(data).hexdigest().encode(), len(data), path)
first, added, last = row(b"a.md", b"a\n"), row(b"exec-manifest.txt", listed), row(b"run.sh", b"run\n")
manifests = {
    "man": first + added + last,
    "man-two-rows": first + added + last + row(b"z.md", b"z\n"),
    "man-row-changed": row(b"a.md", b"b\n") + added + last,
    "man-row-removed": added + last,
    "man-no-row": first + last,
    "man-added-hash": first + row(b"exec-manifest.txt", b"755 oth.sh\n") + last,
    "man-added-size": first + added.replace(b",%d," % len(listed), b",999,") + last,
    "man-added-path": first + added.replace(b"exec-manifest.txt", b"other.txt") + last,
    "man-order": first + last + added,
    "man-twice": first + added + added + last,
    "man-short": (first + added + last)[:-1],
    "man-empty": b"",
    "man-mode": first + added + last,
}
if change in manifests or change == "both":
    mode = 0o755 if change == "man-mode" else 0o644
    entries["/file-manifest.csv"] = ("f", mode, manifests["man" if change == "both" else change])
if change == "both" or change.startswith("man-"): entries[name] = ("f", 0o644, listed)
with tarfile.open(out, "w:gz") as tar:
    def add(name, kind, mode, data):
        m = tarfile.TarInfo(name)
        m.mode, m.mtime = mode, mtime
        if kind == "d": m.type = tarfile.DIRTYPE
        elif kind == "l": m.type, m.linkname = tarfile.SYMTYPE, "a.md"
        else: m.size = len(data)
        tar.addfile(m, io.BytesIO(data) if kind == "f" else None)
    for name, (kind, mode, data) in entries.items():
        add(top + name, kind, mode, data)
    if change == "twice": add(top + "/a.md", "f", 0o644, b"a\n")
    if change == "link": add(top + "/l", "l", 0o777, b"")
PY
}
sum_of() { python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }

# vsdd_dir <dir> <archive-name> <change>: a checked folder
vsdd_dir() {
    fixture "$1"
    mv "$1/testpack-0.0.1-arcaven.tar.gz" "$1/$2"
    make_tar "$1/$2" "$3" 1000
    meta "$1" provenance.json vsdd-factory "$VV" "$PIN"
    meta "$1" install.meta.yaml vsdd-factory "$VV" "$PIN"
}
PIN="$(printf '%040d' 1)"
# register <out> <commit>...: one entry for the version per commit
register() {
    local out="$1" c
    shift
    echo 'validated:' > "$out"
    for c in "$@"; do printf '  - {min: %s, max: %s, upstream_commit: "%s"}\n' "$VV" "$VV" "$c" >> "$out"; done
}
register "$DIR/register.yaml" "$PIN"
make_tar "$DIR/published.tar.gz" none 0
SUM="$(sum_of "$DIR/published.tar.gz")"
printf '755 run.sh\n' > "$DIR/pub-exec.txt"
EXEC_SUM="$(sum_of "$DIR/pub-exec.txt")"
printf 'a\n' > "$DIR/m-a"
printf 'run\n' > "$DIR/m-run"
printf '%s,2,a.md\n%s,4,run.sh\n' "$(sum_of "$DIR/m-a")" "$(sum_of "$DIR/m-run")" > "$DIR/pub-manifest.csv"
MAN_SUM="$(sum_of "$DIR/pub-manifest.csv")"
# vsdd <dir> <extra env assignments>: sign as vsdd-factory rc.25 against the published archive
vsdd() {
    local d="$1"
    shift
    sign "$d" "$DIR/r13.out" PACK=vsdd-factory VERSION="$VV" PUBLISHED="$DIR/published.tar.gz" PUBLISHED_SHA256="$SUM" \
        PUBLISHED_EXEC="$DIR/pub-exec.txt" PUBLISHED_EXEC_SHA256="$EXEC_SUM" \
        PUBLISHED_MANIFEST="$DIR/pub-manifest.csv" PUBLISHED_MANIFEST_SHA256="$MAN_SUM" \
        VSDD_REGISTER="$DIR/register.yaml" "$@"
}

vsdd_dir "$DIR/r13" "$VA" none
H="$(hashes "$DIR/r13")"
if vsdd "$DIR/r13" && [[ "$(grep -c . "$DIR/cosign-calls")" == 3 ]] \
    && grep -q "attest-blob .*vsdd-factory-1\.0\.0-rc\.25-arcaven\.tar\.gz\.attest\.v2\.bundle" "$DIR/cosign-calls"; then
    ok "R13 the same content, packed at another time, is signed"
else bad "R13 rc.25 signed" "$DIR/r13.out"; fi

# refused13 <name> <pattern> <dir> <env assignments>
refused13() {
    local name="$1" pattern="$2" d="$3"
    shift 3
    if ! vsdd "$d" "$@" && grep -q "$pattern" "$DIR/r13.out" && signed_nothing; then ok "R13 $name"
    else bad "R13 $name" "$DIR/r13.out"; fi
}

for change in byte extra missing mode type renamed; do
    vsdd_dir "$DIR/r13-$change" "$VA" "$change"
    H="$(hashes "$DIR/r13-$change")"
    refused13 "content differs: $change" 'does not match the published' "$DIR/r13-$change"
done
for change in twice:'cannot compare' link:'not a plain file or folder'; do
    why="${change#*:}" change="${change%%:*}"
    vsdd_dir "$DIR/r13-$change" "$VA" "$change"
    H="$(hashes "$DIR/r13-$change")"
    refused13 "checked archive holds: $change" "$why" "$DIR/r13-$change"
done

H="$(hashes "$DIR/r13")"
refused13 "no published archive named" 'published archive' "$DIR/r13" PUBLISHED=
refused13 "a published archive that is not there" 'published archive' "$DIR/r13" PUBLISHED="$DIR/none.tar.gz"
refused13 "no published hash" 'published archive' "$DIR/r13" PUBLISHED_SHA256=
refused13 "another published hash" 'published archive' "$DIR/r13" PUBLISHED_SHA256="$(printf '%064d' 0)"
: > "$DIR/empty.tar.gz"
refused13 "an empty published archive" 'cannot compare' "$DIR/r13" PUBLISHED="$DIR/empty.tar.gz" PUBLISHED_SHA256="$(sum_of "$DIR/empty.tar.gz")"
head -c 60 "$DIR/published.tar.gz" > "$DIR/short.tar.gz"
refused13 "a published archive cut short" 'cannot compare' "$DIR/r13" PUBLISHED="$DIR/short.tar.gz" PUBLISHED_SHA256="$(sum_of "$DIR/short.tar.gz")"

for v in 1.0.0-rc.24 1.0.0-rc.26 1.0.0-rc.250 1.0.0 v1.0.0-rc.25 ' 1.0.0-rc.25' '1.0.0-rc.25 ' '1.0.0-rc.2?' '1.0.0-rc.*' $'1.0.0-rc.25\n1' $'1.0.0-rc.25\r' ''; do
    refused13 "version $(printf '%q' "$v") refused" 'signed for now' "$DIR/r13" VERSION="$v"
done
for p in bmad wardrobe 'vsdd-factory ' VSDD-FACTORY 'v*' ''; do
    refused13 "pack $(printf '%q' "$p") refused" 'signed for now' "$DIR/r13" PACK="$p"
done
refused13 "a run started by the intake is refused" 'by hand' "$DIR/r13" ACTOR='github-actions[bot]'
refused13 "the testpack input with this archive is refused" 'not .*archive' "$DIR/r13" PACK=testpack

fixture "$DIR/r13-bmad"
mv "$DIR/r13-bmad/testpack-0.0.1-arcaven.tar.gz" "$DIR/r13-bmad/bmad-7.3.0-arcaven.tar.gz"
H="$(hashes "$DIR/r13-bmad")"
refused13 "bmad 7.3.0 stays refused" 'signed for now' "$DIR/r13-bmad" PACK=bmad VERSION=7.3.0

for a in vsdd-factory-1.0.0-rc.24-arcaven.tar.gz "x$VA" vsdd-factory-1.0.0-rc.25x-arcaven.tar.gz; do
    vsdd_dir "$DIR/r13-$a" "$a" none
    H="$(hashes "$DIR/r13-$a")"
    refused13 "archive $a refused" 'not .*archive' "$DIR/r13-$a"
done
vsdd_dir "$DIR/r13-two" "$VA" none
H="$(hashes "$DIR/r13-two")"
echo second > "$DIR/r13-two/testpack-0.0.1-arcaven.tar.gz"
if ! vsdd "$DIR/r13-two" && signed_nothing; then ok "R13 a second archive refused"
else bad "R13 a second archive" "$DIR/r13.out"; fi

echo "=== R14: rc.25 may hold one extra file only while it equals its published companion ==="
vsdd_dir "$DIR/r14" "$VA" exec
H="$(hashes "$DIR/r14")"
if vsdd "$DIR/r14" && [[ "$(grep -c . "$DIR/cosign-calls")" == 3 ]]; then
    ok "R14 an extra exec-manifest.txt equal to the published companion is signed"
else bad "R14 equal companion signed" "$DIR/r13.out"; fi
refused13 "no published companion named" 'published companion' "$DIR/r14" PUBLISHED_EXEC=
refused13 "a published companion that is not there" 'published companion' "$DIR/r14" PUBLISHED_EXEC="$DIR/none.txt"
refused13 "no companion hash" 'published companion' "$DIR/r14" PUBLISHED_EXEC_SHA256=
refused13 "another companion hash" 'published companion' "$DIR/r14" PUBLISHED_EXEC_SHA256="$(printf '%064d' 0)"
# the run's own copy, offered as the published one, does not pass the pin
printf '755 other.sh\n' > "$DIR/own-exec.txt"
vsdd_dir "$DIR/r14-own" "$VA" exec-changed
H="$(hashes "$DIR/r14-own")"
refused13 "the run's own copy offered as the companion" 'published companion' "$DIR/r14-own" PUBLISHED_EXEC="$DIR/own-exec.txt"
for change in exec-changed exec-short exec-empty exec-mode exec-folder exec-nested exec-third exec-byte exec-missing; do
    vsdd_dir "$DIR/r14-$change" "$VA" "$change"
    H="$(hashes "$DIR/r14-$change")"
    refused13 "stops: $change" 'does not match the published' "$DIR/r14-$change"
done

echo "=== R15: file-manifest.csv may be extra only as the published one plus the exec-manifest.txt row ==="
vsdd_dir "$DIR/r15-both" "$VA" both
H="$(hashes "$DIR/r15-both")"
if vsdd "$DIR/r15-both" && [[ "$(grep -c . "$DIR/cosign-calls")" == 3 ]]; then
    ok "R15 signed: both"
else bad "R15 signed: both" "$DIR/r13.out"; fi
# a manifest that lists exec-manifest.txt needs that file in the archive
vsdd_dir "$DIR/r15-man" "$VA" man
H="$(hashes "$DIR/r15-man")"
refused13 "stops: the manifest without exec-manifest.txt" 'does not match the published' "$DIR/r15-man"
H="$(hashes "$DIR/r15-both")"
refused13 "no published manifest named" 'published companion' "$DIR/r15-both" PUBLISHED_MANIFEST=
refused13 "a published manifest that is not there" 'published companion' "$DIR/r15-both" PUBLISHED_MANIFEST="$DIR/none.csv"
refused13 "no manifest hash" 'published companion' "$DIR/r15-both" PUBLISHED_MANIFEST_SHA256=
refused13 "another manifest hash" 'published companion' "$DIR/r15-both" PUBLISHED_MANIFEST_SHA256="$(printf '%064d' 0)"
for change in man-two-rows man-row-changed man-row-removed man-no-row man-added-hash man-added-size \
    man-added-path man-order man-twice man-short man-empty man-mode; do
    vsdd_dir "$DIR/r15-$change" "$VA" "$change"
    H="$(hashes "$DIR/r15-$change")"
    refused13 "stops: $change" 'does not match the published' "$DIR/r15-$change"
done

echo "=== R16: the archive to be signed must also pass the unpack step ==="
# reshape <archive> <form>: rewrite the tar stream; the listed content stays the same
reshape() {
    python3 -I - "$1" "$2" <<'PY'
import gzip, sys, tarfile
path, form = sys.argv[1], sys.argv[2]
with open(path, "rb") as f:
    data = bytearray(gzip.decompress(f.read()))
with tarfile.open(path, "r:gz") as tar:
    members = tar.getmembers()
    end = tar.offset

def block(name, type_, size):
    m = tarfile.TarInfo(name)
    m.type, m.size, m.mode = type_, size, 0o644
    return m.tobuf(tarfile.USTAR_FORMAT)

def padded(body):
    return body + b"\0" * (-len(body) % 512)

more = block("more", tarfile.REGTYPE, 1) + padded(b"x") + b"\0" * 1024
tail = b""
if form == "after-header":
    unreadable = bytearray(block("unreadable", tarfile.REGTYPE, 0))
    unreadable[148:154] = b"000000"
    data[end:] = bytes(unreadable) + more
elif form == "second-member":
    tail = gzip.compress(more)
elif form == "folder-size":
    at = next(m for m in members if m.isdir()).offset
    head = data[at:at + 512]
    head[124:136] = b"%011o\0" % 512
    head[148:156] = b" " * 8
    head[148:156] = b"%06o\0 " % sum(head)
    data[at:at + 512] = head
elif form == "pax-size":
    file = next(m for m in members if m.isreg())
    rest = b" size=%d\n" % file.size
    n = len(rest) + len(str(len(rest)))
    body = b"%d%s" % (len(rest) + len(str(n)), rest)
    data[file.offset:file.offset] = block("pax", tarfile.XHDTYPE, len(body)) + padded(body)
with open(path, "wb") as f:
    f.write(gzip.compress(bytes(data)) + tail)
PY
}
for case in "after-header:after the last entry" "second-member:after the last entry" \
    "folder-size:folder entry with a size" "pax-size:size given by a pax record"; do
    form="${case%%:*}"
    d="$DIR/r16-$form"
    vsdd_dir "$d" "$VA" none
    reshape "$d/$VA" "$form"
    H="$(hashes "$d")"
    if ! vsdd "$d" && grep -q "^\[unpack-pack\] .*${case#*:}" "$DIR/r13.out" && signed_nothing; then
        ok "R16 $form refused, nothing signed"
    else bad "R16 $form is not refused as: ${case#*:}" "$DIR/r13.out"; fi
done

echo "=== R17: the signed metadata names this pack, this version and the pinned commit ==="
OTHER="$(printf '%040d' 2)"
for f in provenance.json install.meta.yaml; do
    n=0
    for case in "bmad $VV $PIN:does not name" "vsdd-factory 1.0.0-rc.24 $PIN:does not name" \
        "vsdd-factory $VV $OTHER:pinned commit" "vsdd-factory $VV:pinned commit"; do
        n=$((n + 1))
        d="$DIR/r17-$f-$n"
        vsdd_dir "$d" "$VA" none
        read -r pack version commit <<<"${case%%:*}"
        meta "$d" "$f" "$pack" "$version" "$commit"
        H="$(hashes "$d")"
        if ! vsdd "$d" && grep -q "^\[sign-pack\] $f .*${case#*:}" "$DIR/r13.out" && signed_nothing; then
            ok "R17 $f naming '${case%%:*}' refused"
        else bad "R17 $f naming '${case%%:*}' is not refused" "$DIR/r13.out"; fi
    done
    for case in "bmad 0.0.1" "testpack 0.0.2"; do
        n=$((n + 1))
        d="$DIR/r17-$f-$n"
        fixture "$d"
        read -r pack version <<<"$case"
        meta "$d" "$f" "$pack" "$version"
        H="$(hashes "$d")"
        if ! sign "$d" "$DIR/r17.out" && grep -q "^\[sign-pack\] $f .*does not name" "$DIR/r17.out" && signed_nothing; then
            ok "R17 testpack: $f naming '$case' refused"
        else bad "R17 testpack: $f naming '$case' is not refused" "$DIR/r17.out"; fi
    done
done
vsdd_dir "$DIR/r17-pin" "$VA" none
H="$(hashes "$DIR/r17-pin")"
register "$DIR/register-none.yaml"
register "$DIR/register-two.yaml" "$PIN" "$PIN"
register "$DIR/register-short.yaml" abc1234
for r in none two short; do
    refused13 "a register with $r pinned commit is refused" 'no one pinned commit' "$DIR/r17-pin" \
        VSDD_REGISTER="$DIR/register-$r.yaml"
done
# the committed register, with its rc.25 commit written out here
for f in provenance.json install.meta.yaml; do
    meta "$DIR/r17-pin" "$f" vsdd-factory "$VV" 51023185658350afaacaa931a175103d915d14ba
done
H="$(hashes "$DIR/r17-pin")"
if vsdd "$DIR/r17-pin" VSDD_REGISTER= && [[ "$(grep -c . "$DIR/cosign-calls")" == 3 ]]; then
    ok "R17 the committed register's rc.25 commit is signed"
else bad "R17 the committed register's commit" "$DIR/r13.out"; fi

echo "=== R5: publish refuses every pack ==="
fixture "$DIR/r5"
H="$(hashes "$DIR/r5")"
for pack in testpack bmad vsdd-factory wardrobe; do
    PACK="$pack" PACK_HASHES="$H" bash "$SD/publish-pack.sh" "$DIR/r5" > "$DIR/r5.out" 2>&1
    rc=$?
    if [[ $rc != 0 ]] && grep -q 'publishing is not open' "$DIR/r5.out"; then ok "R5 $pack"; else bad "R5 $pack (rc=$rc)" "$DIR/r5.out"; fi
done

echo "=== R6: the test pack builds the files a release holds ==="
if OUT_DIR="$DIR/r6" VERSION=0.0.1 bash "$SD/build-testpack.sh" > "$DIR/r6.out" 2>&1 \
    && [[ -f "$DIR/r6/testpack-0.0.1-arcaven.tar.gz" && -f "$DIR/r6/install.meta.json" && -f "$DIR/r6/install.meta.yaml" \
        && -f "$DIR/r6/file-manifest.csv" && -f "$DIR/r6/exec-manifest.txt" ]]; then
    ok "R6 testpack built"
else bad "R6 testpack" "$DIR/r6.out"; fi
if bash "$SD/verify-artifact.sh" "$DIR/r6" > "$DIR/r6v.out" 2>&1; then
    ok "R6b verify-artifact passes on the testpack"
else bad "R6b verify-artifact refused the testpack" "$DIR/r6v.out"; fi

# a copy of the built testpack; the command then changes it. $1 name
variant() { cp -R "$DIR/r6" "$DIR/$1"; }
# rewrite the tarball from its own contents after a change. $1 dir, $2 command run in the pack root
repack() {
    local t="$1/testpack-0.0.1-arcaven.tar.gz" x="$1.tree"
    mkdir -p "$x" && tar -xzf "$t" -C "$x" && (cd "$x/testpack-0.0.1" && eval "$2") && COPYFILE_DISABLE=1 tar -C "$x" -czf "$t" testpack-0.0.1
}
set_meta() { yq -i "$2" "$1/install.meta.yaml"; } # $1 dir, $2 yq expression
refused() { # name, dir, text the refusal carries, extra environment
    if env ${4:-} bash "$SD/verify-artifact.sh" "$2" > "$2.out" 2>&1; then bad "$1 was accepted" "$2.out"
    elif grep -qF -- "$3" "$2.out"; then ok "$1"
    else bad "$1 refused without '$3'" "$2.out"; fi
}

variant stale && repack "$DIR/stale" 'printf "#!/bin/sh\necho changed\n" > hello.sh'
refused "R6c content that differs from file-manifest.csv" "$DIR/stale" "differs from file-manifest.csv: hello.sh"
variant notar && mv "$DIR/notar/testpack-0.0.1-arcaven.tar.gz" "$DIR/notar.away"
refused "R6d a missing tarball" "$DIR/notar" "no tarball"
variant other
refused "R6e another pack than asked for" "$DIR/other" "asked for bmad" EXPECT_PACK=bmad
refused "R6f another version than asked for" "$DIR/other" "asked for 9.9.9" EXPECT_VERSION=9.9.9
variant linked && repack "$DIR/linked" 'ln -s hello.sh extra'
refused "R6g a link inside the tarball" "$DIR/linked" "not a plain file"
variant unlisted && set_meta "$DIR/unlisted" '.pack.name = "bmad" | .acquisition.method = "direct-tree"'
refused "R6h direct-tree at a version the register does not list" "$DIR/unlisted" "composition drift"
variant noblock && set_meta "$DIR/noblock" '.pack.name = "bmad"'
refused "R6i no composition and not direct-tree" "$DIR/noblock" "composition drift"
variant drift && set_meta "$DIR/drift" '.pack.name = "bmad" | .acquisition.method = "direct-tree" | .composition.modules_from_manifest = [{"name": "core", "source": "bundled"}]'
refused "R6j direct-tree with a differing composition" "$DIR/drift" "composition drift"
# in a pack root, write file-manifest.csv for the files there and copy it to $1
remanifest() {
    local f h
    find . -type f ! -name file-manifest.csv | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r f; do
        h="$(shasum -a 256 "$f" | awk '{print $1}')"
        printf '%s,%s,%s\n' "$h" "$(wc -c < "$f" | tr -d ' ')" "$f"
    done > file-manifest.csv
    cp file-manifest.csv "$1/file-manifest.csv"
}
variant named && repack "$DIR/named" 'yq -i ".name = \"bmad\"" pack.yaml && remanifest "$DIR/named"'
refused "R6l pack.yaml names another pack" "$DIR/named" "pack.yaml names bmad" EXPECT_PACK=testpack
variant sep && repack "$DIR/sep" 'printf x > "$(printf "a\342\200\250b.txt")" && remanifest "$DIR/sep"'
if bash "$SD/verify-artifact.sh" "$DIR/sep" > "$DIR/sepv.out" 2>&1; then
    ok "R6m a file name holding U+2028 verifies"
else bad "R6m a file name holding U+2028 was refused" "$DIR/sepv.out"; fi
if grep -q 'no composition recorded' "$DIR/r6v.out"; then ok "R6k says no composition was recorded"
else bad "R6k claims a check over no modules" "$DIR/r6v.out"; fi

echo "=== R9: verify refuses every entry the hash list does not name ==="
unlisted() { # name, command that adds the entry inside the dir
    local d="$DIR/r9-$1"
    fixture "$d"
    H="$(hashes "$d")"
    (cd "$d" && eval "$2")
    if ! PACK_HASHES="$H" bash "$SD/release-hashes.sh" verify "$d" > "$DIR/r9.out" 2>&1 \
        && grep -q 'unlisted: ' "$DIR/r9.out"; then
        ok "R9 $1"
    else bad "R9 $1 is accepted" "$DIR/r9.out"; fi
}
unlisted hidden_archive 'echo other > .other-arcaven.tar.gz'
unlisted hidden_file 'echo other > .env'
unlisted folder 'mkdir extra'
unlisted hidden_folder 'mkdir .extra'
unlisted link 'ln -s provenance.json extra-link'
unlisted two_listed_names 'echo other > "provenance.json file-manifest.csv"'

echo "=== R10: the sign step hands the one checked archive to attestation ==="
fixture "$DIR/r10"
H="$(hashes "$DIR/r10")"
: > "$DIR/r10.output"
if sign "$DIR/r10" "$DIR/r10.out" GITHUB_OUTPUT="$DIR/r10.output" \
    && [[ "$(cat "$DIR/r10.output")" == "archive=$DIR/r10/testpack-0.0.1-arcaven.tar.gz" ]]; then
    ok "R10 archive named"
else bad "R10 the sign step does not name the checked archive" "$DIR/r10.out"; fi

echo "=== R11: unpacking takes only plain files and folders, within limits ==="
# mk <archive> <kind>: an archive with one good file and one entry of <kind>
mk() {
    python3 -I - "$1" "$2" <<'PY'
import io, sys, tarfile
out, kind = sys.argv[1], sys.argv[2]
def add(t, name, type_=tarfile.REGTYPE, data=b"x", link=""):
    m = tarfile.TarInfo(name)
    m.type, m.linkname, m.mode = type_, link, 0o755
    m.size = len(data) if type_ == tarfile.REGTYPE else 0
    t.addfile(m, io.BytesIO(data) if type_ == tarfile.REGTYPE else None)
with tarfile.open(out, "w" if out.endswith(".tar") else "w:gz") as t:
    add(t, "./", tarfile.DIRTYPE)
    add(t, "./p/hello.sh")
    if kind == "symlink":
        add(t, "p/l", tarfile.SYMTYPE, link="/etc/hosts")
    elif kind == "hardlink":
        add(t, "p/l", tarfile.LNKTYPE, link="p/hello.sh")
    elif kind == "fifo":
        add(t, "p/l", tarfile.FIFOTYPE)
    elif kind == "dotdot":
        add(t, "p/../../outside")
    elif kind == "absolute":
        add(t, "/outside-absolute")
    elif kind == "many":
        for i in range(5):
            add(t, "p/f%d" % i)
    elif kind == "large":
        add(t, "p/big", data=b"x" * 2048)
PY
}
unpack() { bash "$SD/unpack-pack.sh" "$1" "$2" > "$DIR/r11.out" 2>&1; }
mk "$DIR/r11-good.tgz" good
if unpack "$DIR/r11-good.tgz" "$DIR/r11-good" && [[ -x "$DIR/r11-good/p/hello.sh" ]]; then
    ok "R11 a plain archive unpacks and keeps the exec bit"
else bad "R11 a plain archive does not unpack" "$DIR/r11.out"; fi
refused_entry() { # kind pattern, env assignments
    local kind="$1" pattern="$2"
    shift 2
    mk "$DIR/r11-$kind.tgz" "$kind"
    if ! env "$@" bash "$SD/unpack-pack.sh" "$DIR/r11-$kind.tgz" "$DIR/r11-$kind" > "$DIR/r11.out" 2>&1 \
        && grep -q "$pattern" "$DIR/r11.out" && [[ ! -e "$DIR/r11-$kind/p/hello.sh" ]]; then
        ok "R11 $kind refused with nothing unpacked"
    else bad "R11 $kind is not refused" "$DIR/r11.out"; fi
}
# the check job unpacks the build's uncompressed pack.tar
mk "$DIR/r11-plain.tar" good
if unpack "$DIR/r11-plain.tar" "$DIR/r11-plain" && [[ -x "$DIR/r11-plain/p/hello.sh" ]]; then
    ok "R11 an uncompressed tar unpacks"
else bad "R11 an uncompressed tar does not unpack" "$DIR/r11.out"; fi
mk "$DIR/r11-plainlink.tar" symlink
if ! unpack "$DIR/r11-plainlink.tar" "$DIR/r11-plainlink" && grep -q 'not a plain file or folder' "$DIR/r11.out" \
    && [[ ! -e "$DIR/r11-plainlink/p/hello.sh" ]]; then
    ok "R11 a link in an uncompressed tar is refused"
else bad "R11 a link in an uncompressed tar is not refused" "$DIR/r11.out"; fi
refused_entry symlink 'not a plain file or folder'
refused_entry hardlink 'not a plain file or folder'
refused_entry fifo 'not a plain file or folder'
refused_entry dotdot 'outside the target'
refused_entry absolute 'outside the target'
refused_entry many 'too many entries' UNPACK_MAX_ENTRIES=4
refused_entry large 'too large' UNPACK_MAX_BYTES=1024

# folder <archive> <kind>: a good file, a folder entry that carries a size, then
# another file. header: the size is in the entry's header. pax: only a pax record
# gives it. hidden: the header gives it and a pax record says 0. oldstyle: a plain
# file entry with an empty type and a name ending in "/". A pax size record and
# the empty type are each refused before the folder size rule is reached.
folder() {
    python3 -I - "$1" "$2" <<'PY'
import gzip, sys, tarfile
out, kind = sys.argv[1], sys.argv[2]

def header(name, type_=tarfile.REGTYPE, size=0, pax=None):
    m = tarfile.TarInfo(name)
    m.type, m.size, m.mode = type_, size, 0o755
    if pax is None:
        return m.tobuf(tarfile.USTAR_FORMAT)
    m.pax_headers = {"size": pax}
    return m.tobuf(tarfile.PAX_FORMAT)

def sized(block, size):
    """block with its last header's size field set and the checksum redone."""
    head = bytearray(block[-512:])
    head[124:136] = b"%011o\0" % size
    head[148:156] = b" " * 8
    head[148:156] = b"%06o\0 " % sum(head)
    return block[:-512] + bytes(head)

data = header("p/hello.sh", size=1) + b"x".ljust(512, b"\0")
if kind == "header":
    data += header("p/sub", tarfile.DIRTYPE, size=512)
elif kind == "pax":
    data += header("p/sub", tarfile.DIRTYPE, pax="512")
elif kind == "hidden":
    data += sized(header("p/sub", tarfile.DIRTYPE, pax="0"), 512)
elif kind == "oldstyle":
    data += header("p/sub/", tarfile.AREGTYPE, size=512)
data += header("p/after", size=1) + b"x".ljust(512, b"\0") + b"\0" * 1024
with open(out, "wb") as f:
    f.write(gzip.compress(data) if out.endswith(".gz") else data)
PY
}
for suffix in tar tar.gz; do
    for kind in header pax hidden oldstyle; do
        d="$DIR/r11-folder-$kind-$suffix"
        folder "$d.$suffix" "$kind"
        case "$kind" in
            header) why='folder entry with a size' ;;
            oldstyle) why='old entry type' ;;
            *) why='size given by a pax record' ;;
        esac
        if ! unpack "$d.$suffix" "$d" && grep -q "$why" "$DIR/r11.out" \
            && [[ ! -e "$d/p/hello.sh" ]]; then
            ok "R11 $kind folder size .$suffix refused with nothing unpacked"
        else bad "R11 $kind folder size .$suffix is not refused as: $why" "$DIR/r11.out"; fi
    done
done

# named <archive> <kind>: a good file, then <kind>, then another file. old-*:
# an entry with the empty type, named by its header, a pax record or a GNU long
# name. size-*: a pax record gives a size. ok-*: plain and folder types with no
# size record. damaged-*: input that cannot be read.
named() {
    python3 -I - "$1" "$2" <<'PY'
import gzip, sys, tarfile
out, kind = sys.argv[1], sys.argv[2]
REG, DIR, OLD = tarfile.REGTYPE, tarfile.DIRTYPE, tarfile.AREGTYPE

def block(name, type_, size):
    m = tarfile.TarInfo(name)
    m.type, m.size, m.mode = type_, size, 0o755
    return m.tobuf(tarfile.USTAR_FORMAT)

def padded(data):
    return data + b"\0" * (-len(data) % 512)

def pax(type_=tarfile.XHDTYPE, **records):
    body = b""
    for key, value in records.items():
        rest = (" %s=%s\n" % (key.replace("__", "."), value)).encode()
        n = len(rest) + len(str(len(rest)))
        n = len(rest) + len(str(n))
        body += str(n).encode() + rest
    return block("pax", type_, len(body)) + padded(body)

def glob(**records):
    return pax(tarfile.XGLTYPE, **records)

def long(name):
    body = name.encode() + b"\0"
    return block("././@LongLink", tarfile.GNUTYPE_LONGNAME, len(body)) + padded(body)

def entry(name, size, data=None, type_=OLD):
    """An entry; data defaults to as many bytes as the header says."""
    return block(name, type_, size) + padded(b"x" * size if data is None else data)

def reg(name, size=1):
    return entry(name, size, type_=REG)

def folder(name):
    return entry(name, 0, type_=DIR)

def no_number(e):
    """e with a size field that is not a number and a checksum that matches."""
    head = bytearray(e[:512])
    head[124:136] = b"zzzzzzzzzzz\0"
    head[148:156] = b" " * 8
    head[148:156] = b"%06o\0 " % sum(head)
    return bytes(head) + e[512:]

realsize, sparsesize = "GNU__sparse__realsize", "GNU__sparse__size"
kinds = {
    "old-paxname": lambda: pax(path="p/sub/") + entry("p/sub", 512),
    "old-gnuname": lambda: long("p/sub/") + entry("p/sub", 512),
    "old-paxraw": lambda: pax(comment="c") + entry("p/sub/", 512),
    "old-gnuraw": lambda: long("p/sub/") + entry("p/sub/", 512),
    "old-gnuover": lambda: long("p/sub/") + pax(path="p/sub") + entry("p/sub", 512),
    "old-empty-paxname": lambda: pax(path="p/sub/") + entry("p/sub", 0),
    "old-empty-gnuname": lambda: long("p/sub/") + entry("p/sub", 0),
    "old-empty-paxraw": lambda: pax(comment="c") + entry("p/sub/", 0),
    "old-empty-bare": lambda: entry("p/sub/", 0),
    "old-file": lambda: entry("p/file", 1),
    "old-file-gnuover": lambda: long("p/file") + pax(path="p/file/") + entry("p/file", 1),
    "old-file-paxover": lambda: pax(path="p/file") + long("p/file/") + entry("p/file", 1),
    "old-global": lambda: glob(path="p/sub/") + entry("p/sub", 0),
    "old-globalraw": lambda: glob(path="p/file") + entry("p/sub/", 0),
    "old-unslash-pax": lambda: pax(path="p/file") + entry("p/sub/", 0),
    "old-unslash-gnu": lambda: long("p/file") + entry("p/sub/", 512),
    "size-paxzero": lambda: pax(path="p/sub/", size="0") + entry("p/sub", 512, b""),
    "size-gnuzero": lambda: long("p/sub/") + pax(size="0") + entry("p/sub", 512, b""),
    "size-file": lambda: pax(size="1") + reg("p/file"),
    "size-global": lambda: glob(size="1") + reg("p/file"),
    "size-inherited": lambda: glob(size="1") + pax(comment="c") + reg("p/file"),
    "size-zero": lambda: pax(size="0") + reg("p/file", 0),
    "size-nan": lambda: pax(size="zz") + reg("p/file", 0),
    "size-between": lambda: pax(size="0") + long("p/file") + reg("p/file", 0),
    "size-outer": lambda: pax(comment="c") + pax(size="0") + long("p/file") + reg("p/file", 0),
    "size-folder": lambda: pax(size="0") + folder("p/sub"),
    "size-realsize": lambda: pax(**{realsize: "0"}) + reg("p/file", 0),
    "size-realsize-global": lambda: glob(**{realsize: "0"}) + reg("p/file", 0),
    "size-realsize-nan": lambda: pax(**{realsize: "zz"}) + reg("p/file", 0),
    "size-sparse": lambda: pax(**{sparsesize: "0"}) + reg("p/file", 0),
    "size-sparse-global": lambda: glob(**{sparsesize: "0"}) + reg("p/file", 0),
    "ok-file": lambda: reg("p/file"),
    "ok-file-gnu": lambda: long("p/file") + reg("p/x"),
    "ok-file-pax": lambda: pax(path="p/file") + reg("p/x"),
    "ok-folder": lambda: folder("p/sub/"),
    "ok-folder-gnu": lambda: long("p/sub/") + folder("p/x"),
    "ok-folder-pax": lambda: pax(path="p/sub/") + folder("p/x"),
    "ok-zero": lambda: reg("p/file", 0),
    # damaged: a size field that is not a number, and a long name cut short
    "damaged-size": lambda: pax(path="p/sub/") + no_number(entry("p/sub", 0)),
    "damaged-number": lambda: no_number(reg("p/file", 0)),
    "damaged-name": lambda: long("p/" + "n" * 600 + "/")[:700],
}
data = block("p/hello.sh", REG, 1) + padded(b"x") + kinds[kind]()
if kind != "damaged-name":
    data += block("p/after", REG, 1) + padded(b"x") + b"\0" * 1024
with open(out, "wb") as f:
    f.write(gzip.compress(data) if out.endswith(".gz") else data)
PY
}
# refused_named <kind> <suffix> <message>
refused_named() {
    local d="$DIR/r11-named-$1-$2"
    named "$d.$2" "$1"
    if ! unpack "$d.$2" "$d" && grep -q "^\[unpack-pack\] $3" "$DIR/r11.out" \
        && ! grep -q Traceback "$DIR/r11.out" && [[ ! -e "$d/p/hello.sh" ]]; then
        ok "R11 $1 .$2 refused with nothing unpacked"
    else bad "R11 $1 .$2 is not refused as: $3" "$DIR/r11.out"; fi
}
for suffix in tar tar.gz; do
    for kind in paxname gnuname paxraw gnuraw gnuover empty-paxname empty-gnuname empty-paxraw \
        empty-bare file file-gnuover file-paxover global globalraw unslash-pax unslash-gnu; do
        refused_named "old-$kind" "$suffix" 'old entry type'
    done
    for kind in paxzero gnuzero file global inherited zero nan between outer folder \
        realsize realsize-global realsize-nan sparse sparse-global; do
        refused_named "size-$kind" "$suffix" 'size given by a pax record'
    done
    for kind in damaged-size damaged-number damaged-name; do
        refused_named "$kind" "$suffix" ''
    done
    for kind in ok-file ok-file-gnu ok-file-pax ok-zero ok-folder ok-folder-gnu ok-folder-pax; do
        d="$DIR/r11-named-$kind-$suffix"
        named "$d.$suffix" "$kind"
        case "$kind" in
            ok-folder*) made() { [[ -d "$d/p/sub" ]]; } ;;
            ok-zero) made() { [[ -f "$d/p/file" && ! -s "$d/p/file" ]]; } ;;
            *) made() { [[ -f "$d/p/file" && "$(cat "$d/p/file")" == x ]]; } ;;
        esac
        if unpack "$d.$suffix" "$d" && made && [[ -f "$d/p/after" ]]; then
            ok "R11 $kind .$suffix unpacks"
        else bad "R11 $kind .$suffix does not unpack" "$DIR/r11.out"; fi
    done
done

echo "=== R12: an archive not accounted for to the last byte is refused ==="
# broken <out> <kind>: a .tar or .tar.gz with a first file and then <kind>
broken() {
    python3 -I - "$1" "$2" <<'PY'
import gzip, io, sys, tarfile
out, kind = sys.argv[1], sys.argv[2]
buf = io.BytesIO()
with tarfile.open(fileobj=buf, mode="w", format=tarfile.PAX_FORMAT) as t:
    for name, size in (("first.txt", 2048), ("second.txt", 4)):
        m = tarfile.TarInfo(name)
        m.size = size
        if kind == "metadata" and name == "second.txt":
            m.pax_headers = {"comment": "x" * 65536}
        t.addfile(m, io.BytesIO(b"x" * size))
data = bytearray(buf.getvalue())
second = 512 + 2048  # header and data of the first file
if kind == "damaged":
    data[second + 148:second + 154] = b"000000"
elif kind == "short_size":
    # the first header says 512 bytes, the data is 2048
    data[124:136] = b"%011o\0" % 512
    data[148:156] = b" " * 8
    data[148:156] = b"%06o\0 " % sum(data[:512])
with open(out, "wb") as f:
    f.write(gzip.compress(bytes(data)) if out.endswith(".gz") else data)
PY
}
for suffix in tar tar.gz; do
    for case in "damaged:after the last entry" "short_size:after the last entry" "metadata:too large"; do
        kind="${case%%:*}"
        d="$DIR/r12-$kind-$suffix"
        broken "$d.$suffix" "$kind"
        if ! env UNPACK_MAX_BYTES=32768 bash "$SD/unpack-pack.sh" "$d.$suffix" "$d" > "$DIR/r12.out" 2>&1 \
            && grep -q "${case#*:}" "$DIR/r12.out" && [[ ! -e "$d/first.txt" ]]; then
            ok "R12 $kind .$suffix refused with nothing unpacked"
        else bad "R12 $kind .$suffix is not refused" "$DIR/r12.out"; fi
    done
done

echo
echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" == 0 ]]
