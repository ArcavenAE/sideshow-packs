#!/usr/bin/env bash
# build-bmad.sh builds no new bmad 6.x packs. Self-contained, no network:
# npx, npm and git are stand-ins that only record that they were called, and no
# case runs unless they are what PATH resolves. Run from anywhere:
#
#   bash scripts/test-build-bmad-no-6x.sh
#
# CI runs this via .github/workflows/intake-tests.yml.
set -uo pipefail

SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="${SD}/build-bmad.sh"
DIR="$(mktemp -d -t bmad-no6x-test-XXXXXX)"
trap 'rm -rf "$DIR"' EXIT

mkdir -p "$DIR/shim"
for tool in npx npm git; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\nexit 99\n' "$tool" "$DIR" > "$DIR/shim/$tool"
    chmod 755 "$DIR/shim/$tool"
done
for tool in npx npm git; do
    if [[ "$(PATH="$DIR/shim:$PATH" command -v "$tool")" != "$DIR/shim/$tool" ]]; then
        echo "FAIL: stand-in for $tool not first on PATH; nothing run"
        exit 1
    fi
done

pass=0
fail=0
run_build() { # extra env assignments
    : > "$DIR/calls"
    env -u BMAD_VERSION -u ALLOW_UNSUPPORTED -u PACK_REVISION -u EXPECTED_UPSTREAM_SHA \
        PATH="$DIR/shim:$PATH" BMAD_PINS=none OUT_DIR="$DIR/out" "$@" bash "$BUILD" > "$DIR/out.log" 2>&1
    rc=$?
}
verdict() { # name status
    if [[ "$2" == 0 ]]; then pass=$((pass + 1)); echo "PASS: $1"
    else fail=$((fail + 1)); echo "FAIL: $1 (exit ${rc})"; sed 's/^/    /' "$DIR/out.log" "$DIR/calls"; fi
}

refused() { # name, reason pattern, env assignments
    local name="$1" reason="$2"
    shift 2
    run_build "$@"
    [[ $rc != 0 && ! -s "$DIR/calls" ]] && grep -q "REFUSED: .*${reason}" "$DIR/out.log"
    verdict "$name" $?
}

six='no new bmad 6\.x packs are built'
refused "6.12.4 is refused" "$six" BMAD_VERSION=6.12.4
refused "6.3.0 is refused" "$six" BMAD_VERSION=6.3.0
refused "the default version is refused" "$six"
refused "ALLOW_UNSUPPORTED does not lift it" "$six" BMAD_VERSION=6.12.5 ALLOW_UNSUPPORTED=1
refused "a re-issue is refused" "$six" BMAD_VERSION=6.12.4 PACK_REVISION=r2
exact='exact X\.Y\.Z version'
refused "a dist-tag is refused" "$exact" BMAD_VERSION=latest ALLOW_UNSUPPORTED=1
refused "a range is refused" "$exact" BMAD_VERSION=^6 ALLOW_UNSUPPORTED=1
refused "a v prefix is refused" "$exact" BMAD_VERSION=v6.12.4 ALLOW_UNSUPPORTED=1
refused "a leading zero is refused" "$exact" BMAD_VERSION=06.12.4 ALLOW_UNSUPPORTED=1
for bad in 7.3.0-rc. 7.3.0-rc..1 7.3.0-.rc 7.3.0-rc.01; do
    refused "${bad} is refused" "$exact" "BMAD_VERSION=${bad}" ALLOW_UNSUPPORTED=1
done

refused "a 6.x prerelease is refused" "$six" BMAD_VERSION=6.13.0-next.1 ALLOW_UNSUPPORTED=1
refused "a trailing newline is refused" "$exact" $'BMAD_VERSION=7.3.0\n' ALLOW_UNSUPPORTED=1
refused "a trailing space is refused" "$exact" "BMAD_VERSION=7.3.0 " ALLOW_UNSUPPORTED=1
refused "a + suffix is refused" "$exact" BMAD_VERSION=7.3.0+1 ALLOW_UNSUPPORTED=1
for bad in 7.0.0-01 7.0.0-.. 7.0.0-beta..1; do
    refused "${bad} is refused" "$exact" "BMAD_VERSION=${bad}" ALLOW_UNSUPPORTED=1
done

# Size limits: each main number up to 9007199254740991, the whole string up to
# 256 characters.
max=9007199254740991
over=9007199254740992
for bad in "${over}.0.0" "7.${over}.0" "7.0.${over}" 7.0.99999999999999999999; do
    refused "${bad} is refused" "$exact" "BMAD_VERSION=${bad}" ALLOW_UNSUPPORTED=1
done
long="7.0.0-$(printf 'a%.0s' {1..250})" # 256 characters
refused "257 characters are refused" "$exact" "BMAD_VERSION=${long}a" ALLOW_UNSUPPORTED=1
for good in "${max}.0.0" "7.${max}.0" "7.0.${max}" "${long}"; do
    run_build "BMAD_VERSION=${good}" ALLOW_UNSUPPORTED=1
    grep -q '^npx ' "$DIR/calls" && ! grep -q 'REFUSED' "$DIR/out.log"
    verdict "control: at the limit, ${good:0:40} (${#good} characters)" $?
done

run_build BMAD_VERSION=7.0.0-beta.1 ALLOW_UNSUPPORTED=1
grep -q '^npx ' "$DIR/calls" && ! grep -q 'REFUSED' "$DIR/out.log"
verdict "control: 7.0.0-beta.1 is accepted as exact" $?

# Control: an ordinary prerelease is an exact version and reaches the installer.
run_build BMAD_VERSION=7.3.0-rc.1 ALLOW_UNSUPPORTED=1
grep -q '^npx ' "$DIR/calls" && ! grep -q 'REFUSED' "$DIR/out.log"
verdict "control: 7.3.0-rc.1 is accepted as exact" $?

# Control, passing before and after: another major is not caught by this rule
# and still reaches the installer (the stand-in).
run_build BMAD_VERSION=7.3.0 ALLOW_UNSUPPORTED=1
grep -q '^npx ' "$DIR/calls" && ! grep -q 'REFUSED' "$DIR/out.log"
verdict "control: 7.3.0 is not caught by this rule" $?

echo "bmad-no-6x tests: ${pass} passed, ${fail} failed"
[[ "$fail" -eq 0 ]]
