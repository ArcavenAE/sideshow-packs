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
DIR="$(mktemp -d -t release-pack-XXXXXX)"
trap 'rm -rf "$DIR"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1"; [[ -f "${2:-}" ]] && sed 's/^/    /' "$2"; }

printf '#!/bin/sh\necho "$*" >> "%s/cosign-calls"\n' "$DIR" > "$DIR/cosign"
chmod 755 "$DIR/cosign"

fixture() { # dir: the five files a checked pack holds
    mkdir -p "$1"
    echo archive > "$1/testpack-0.0.1-arcaven.tar.gz"
    echo provenance > "$1/provenance.json"
    echo manifest > "$1/file-manifest.csv"
    echo exec > "$1/exec-manifest.txt"
    echo meta > "$1/install.meta.json"
    echo metayaml > "$1/install.meta.yaml"
}
hashes() { bash "$SD/release-hashes.sh" record "$1" 2>"$DIR/record.err"; }

sign() { # dir output-file, extra env assignments
    local d="$1" out="$2"
    shift 2
    : > "$DIR/cosign-calls"
    env PACK=testpack EVENT=workflow_dispatch ACTOR=a-person COSIGN="$DIR/cosign" PACK_HASHES="$H" "$@" \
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
refuses "bmad refused" 'only testpack' PACK=bmad
refuses "vsdd-factory refused" 'only testpack' PACK=vsdd-factory
refuses "wardrobe refused" 'only testpack' PACK=wardrobe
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
refuses_dir "R7 another pack's archive" 'not a testpack archive' "$DIR/r7"

echo "=== R8: a listed file that is gone is refused ==="
fixture "$DIR/r8"
H="$(hashes "$DIR/r8")"
mv "$DIR/r8/exec-manifest.txt" "$DIR/r8.gone"
refuses_dir "R8 missing file" 'missing: exec-manifest.txt' "$DIR/r8"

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

echo
echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" == 0 ]]
