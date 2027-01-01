#!/usr/bin/env bash
# Scenario tests for scripts/upstream-intake.sh. Self-contained: all
# data sources come through the script's test seams, no network calls
# and no mutations. Cases run with DRY_RUN=1 except T20 and the live_run
# cases, which run with DRY_RUN=0 behind a gh stand-in. Run from anywhere:
#
#   bash scripts/test-upstream-intake.sh
#
# CI runs this via .github/workflows/intake-tests.yml.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/upstream-intake.sh"
DIR="$(mktemp -d -t intake-test-XXXXXX)"
trap 'rm -rf "$DIR"' EXIT
cd "$DIR"

NOW=1753900000  # fixed clock
h() { python3 -c "import datetime;print(datetime.datetime.fromtimestamp($NOW-$1*3600,datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))"; }

reset_fixtures() {
    # upstream: v7.11.0 young, v7.11.1 and v7.11.2 old, plus a
    # prerelease and a non-version tag that must be filtered out.
    cat > upstream.json <<EOF
[
 {"tag_name":"v7.11.2","published_at":"$(h 200)","draft":false,"prerelease":false},
 {"tag_name":"v7.11.1","published_at":"$(h 100)","draft":false,"prerelease":false},
 {"tag_name":"v7.11.0","published_at":"$(h 1)","draft":false,"prerelease":false},
 {"tag_name":"v6.12.0-rc.1","published_at":"$(h 5)","draft":false,"prerelease":true},
 {"tag_name":"web-bundles-v1.0.0","published_at":"$(h 500)","draft":false,"prerelease":false},
 {"tag_name":"v6.10.0","published_at":"$(h 600)","draft":false,"prerelease":false},
 {"tag_name":"v6.3.0","published_at":"$(h 2000)","draft":false,"prerelease":false}
]
EOF
    cat > local.json <<'EOF'
[
 {"tag_name":"bmad-v6.10.0","draft":false},
 {"tag_name":"bmad-v6.9.0","draft":false},
 {"tag_name":"bmad-v6.8.0","draft":false},
 {"tag_name":"bmad-v6.7.1","draft":false},
 {"tag_name":"bmad-v6.7.0","draft":false},
 {"tag_name":"bmad-v6.6.0","draft":false},
 {"tag_name":"bmad-v6.5.0","draft":false},
 {"tag_name":"bmad-v6.4.0","draft":false},
 {"tag_name":"bmad-v6.3.0","draft":false}
]
EOF
    cat > shas.json <<'EOF'
{"v7.11.0":"aaa1111111111111111111111111111111111111","v7.11.1":"bbb2222222222222222222222222222222222222","v7.11.2":"ccc3333333333333333333333333333333333333"}
EOF
    echo '[]' > issues.json
    echo '{}' > obs.json
    # wide validated bracket so the dispatch path is reachable, with
    # explicit verified pins recorded for the three fixture versions
    cat > registry-wide.yaml <<'EOF'
direct_tree:
  - version: "7.11.0"
    upstream_commit: "aaa1111111111111111111111111111111111111"
  - version: "7.11.1"
    upstream_commit: "bbb2222222222222222222222222222222222222"
  - version: "7.11.2"
    upstream_commit: "ccc3333333333333333333333333333333333333"
validated:
  - min: 6.3.0
    max: 7.99.0
verified_pins:
  - version: "7.11.0"
    pins: "cis=v0.3.2,gds=v0.7.2,tea=v1.27.2,bmb=v2.2.2,wds=v0.4.3"
  - version: "7.11.1"
    pins: "cis=v0.3.2,gds=v0.7.2,tea=v1.27.2,bmb=v2.2.2,wds=v0.4.3"
  - version: "7.11.2"
    pins: "cis=v0.3.2,gds=v0.7.2,tea=v1.27.2,bmb=v2.2.2,wds=v0.4.3"
EOF
    # wide bracket, pins verified for 7.11.1 only
    cat > registry-partial.yaml <<'EOF'
direct_tree:
  - version: "7.11.0"
    upstream_commit: "aaa1111111111111111111111111111111111111"
  - version: "7.11.1"
    upstream_commit: "bbb2222222222222222222222222222222222222"
  - version: "7.11.2"
    upstream_commit: "ccc3333333333333333333333333333333333333"
validated:
  - min: 6.3.0
    max: 7.99.0
verified_pins:
  - version: "7.11.1"
    pins: "cis=v0.3.2,gds=v0.7.2,tea=v1.27.2,bmb=v2.2.2,wds=v0.4.3"
EOF
    # wide bracket, one malformed pins entry
    cat > registry-badpins.yaml <<'EOF'
validated:
  - min: 6.3.0
    max: 7.99.0
verified_pins:
  - version: "7.11.1"
    pins: "cis=v0.3.2;touch /tmp/pwned"
EOF
    # narrow bracket mirroring the real register's ceiling
    cat > registry-narrow.yaml <<'EOF'
validated:
  - min: 6.3.0
    max: 6.10.0
EOF
}

run_intake() { # extra env assignments as args
    env DRY_RUN=1 NOW_EPOCH=$NOW \
        UPSTREAM_RELEASES_FILE="$DIR/upstream.json" \
        LOCAL_RELEASES_FILE="$DIR/local.json" \
        SHA_FILE="$DIR/shas.json" \
        ISSUES_FILE="$DIR/issues.json" \
        OBS_FILE="$DIR/obs.json" \
        REGISTRY_FILE="$DIR/registry-wide.yaml" \
        CURRENT_LATEST=bmad-v6.10.0 \
        "$@" bash "$SCRIPT"
}

PASS=0; FAIL=0
check() { # name output-file pattern
    if grep -qE "$3" "$2"; then PASS=$((PASS+1)); echo "PASS: $1"
    else FAIL=$((FAIL+1)); echo "FAIL: $1  (missing: $3)"; sed 's/^/    /' "$2"; fi
}
check_absent() {
    if grep -qE "$3" "$2"; then FAIL=$((FAIL+1)); echo "FAIL: $1  (unexpected: $3)"; sed 's/^/    /' "$2"
    else PASS=$((PASS+1)); echo "PASS: $1"; fi
}

echo "=== T1: fresh observations, nothing dispatched ==="
reset_fixtures
run_intake > t1.out 2>&1
check "T1 7.11.0 first-observed"      t1.out '7\.11\.0: first observation'
check "T1 7.11.1 first-observed"      t1.out '7\.11\.1: first observation'
check "T1 prerelease filtered"        t1.out '^\[intake\] unpackaged versions.*7\.11\.0 7\.11\.1 7\.11\.2'
check_absent "T1 no rc leaked"        t1.out '6\.12\.0'
check_absent "T1 nothing dispatched"  t1.out 'dispatch release-pack'
check "T1 obs save (dry)"             t1.out 'DRY-RUN: would save observations'
check "T1 marker ok"                  t1.out 'Latest marker OK \(bmad-v6\.10\.0\)'

echo "=== T2: soaked + stable SHA dispatches the new workflow with expected_sha and asks for no signature ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.0":{"sha":"aaa1111111111111111111111111111111111111","first_seen":"$(h 1)"},
 "7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"},
 "7.11.2":{"sha":"ccc3333333333333333333333333333333333333","first_seen":"$(h 30)"}}
EOF
run_intake > t2.out 2>&1
check "T2 young version soaks"        t2.out '7\.11\.0: soaking \(published 1h/72h'
check "T2 7.11.1 dispatched"          t2.out 'would dispatch release-pack\.yml: pack=bmad version=7\.11\.1 sign=false publish=false expected_sha=bbb2222222222222222222222222222222222222'
check "T2 7.11.2 dispatched"          t2.out 'would dispatch release-pack\.yml: pack=bmad version=7\.11\.2 .*expected_sha=ccc3333333333333333333333333333333333333'
check_absent "T2 no pins=auto"        t2.out 'pins=auto'
check "T2 summary"                    t2.out 'done: dispatched=2 dropped=0'

echo "=== T3: outside validated bracket -> revalidation issue, no dispatch ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"}}
EOF
run_intake REGISTRY_FILE="$DIR/registry-narrow.yaml" > t3.out 2>&1
check "T3 bracket refusal"            t3.out '7\.11\.1: soaked \+ sha stable, but outside the validated support bracket'
check "T3 revalidation issue"         t3.out 'would open issue: upstream-intake: bmad 7\.11\.1 is outside the validated support bracket'
check_absent "T3 nothing dispatched"  t3.out 'dispatch release-pack'

echo "=== T4: SHA drift during soak -> refused + quarantine issue ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.1":{"sha":"OLD9999999999999","first_seen":"$(h 30)"}}
EOF
run_intake > t4.out 2>&1
check "T4 refused"                    t4.out '7\.11\.1: REFUSED, tag SHA changed during soak \(OLD999999999 -> bbb222222222\)'
check "T4 drift issue"                t4.out 'would open issue: upstream-intake: bmad v7\.11\.1 tag SHA changed during soak'
check_absent "T4 not dispatched"      t4.out 'dispatch release-pack\.yml: pack=bmad version=7\.11\.1'

echo "=== T5: per-run cap enforced + dropped logged ==="
reset_fixtures
python3 - <<PY
import json
u=json.load(open('upstream.json'))
for r in u:
    if r['tag_name']=='v7.11.0': r['published_at']="$(h 90)"
json.dump(u,open('upstream.json','w'))
PY
cat > obs.json <<EOF
{"7.11.0":{"sha":"aaa1111111111111111111111111111111111111","first_seen":"$(h 90)"},
 "7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"},
 "7.11.2":{"sha":"ccc3333333333333333333333333333333333333","first_seen":"$(h 30)"}}
EOF
run_intake MAX_DISPATCH=1 > t5.out 2>&1
check "T5 one dispatched"             t5.out 'done: dispatched=1 dropped=2'
check "T5 drop logged"                t5.out 'cap 1 reached: 2 eligible version\(s\) NOT dispatched'

echo "=== T6: stale observation pruned + marker drift fixed ==="
reset_fixtures
cat > obs.json <<EOF
{"6.10.0":{"sha":"stale","first_seen":"$(h 400)"},
 "7.11.0":{"sha":"aaa1111111111111111111111111111111111111","first_seen":"$(h 90)"}}
EOF
run_intake CURRENT_LATEST=bmad-v6.3.0 > t6.out 2>&1
check "T6 pruned save excludes packaged" t6.out 'would save observations: \{"7\.11\.[012]'
check_absent "T6 6.10.0 pruned"       t6.out 'would save observations: .*"6\.10\.0"'
check "T6 marker drift fixed"         t6.out 'would fix Latest marker: bmad-v6\.3\.0 -> bmad-v6\.10\.0'

echo "=== T7: open drift issue quarantines even after a clean re-soak ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"},
 "7.11.2":{"sha":"ccc3333333333333333333333333333333333333","first_seen":"$(h 30)"}}
EOF
cat > issues.json <<'EOF'
[{"number":7,"title":"upstream-intake: bmad v7.11.1 tag SHA changed during soak","body":"quarantine"}]
EOF
run_intake > t7.out 2>&1
check "T7 quarantined"                t7.out '7\.11\.1: quarantined, drift issue still open'
check_absent "T7 quarantined not dispatched" t7.out 'dispatch release-pack\.yml: pack=bmad version=7\.11\.1'
check "T7 unquarantined sibling dispatches"  t7.out 'would dispatch release-pack\.yml: pack=bmad version=7\.11\.2'

echo "=== T8: non-numeric settings rejected before any arithmetic ==="
reset_fixtures
run_intake SOAK_HOURS='arr[$(echo pwned)]' > t8.out 2>&1
rc=$?
if [[ $rc -ne 0 ]]; then PASS=$((PASS+1)); echo "PASS: T8 nonzero exit"; else FAIL=$((FAIL+1)); echo "FAIL: T8 nonzero exit"; fi
check "T8 rejection message"          t8.out 'SOAK_HOURS must be a non-negative integer'
# the payload must survive as literal text (echoed back unevaluated),
# never as command output on its own line
check "T8 payload preserved literal"  t8.out 'got: arr\[\$\(echo pwned\)\]'
check_absent "T8 payload not executed" t8.out '^pwned$'

echo "=== T9: unresolvable SHA warns and skips instead of dying ==="
reset_fixtures
cat > shas.json <<'EOF'
{"v7.11.0":"aaa1111111111111111111111111111111111111","v7.11.1":"bbb2222222222222222222222222222222222222"}
EOF
run_intake > t9.out 2>&1
check "T9 warn"                       t9.out 'WARN: cannot resolve SHA for v7\.11\.2'
check "T9 others proceed"             t9.out '7\.11\.1: first observation'
check "T9 run completes"              t9.out 'done: dispatched=0'

echo "=== T10: observations load from the ledger issue body ==="
reset_fixtures
rm obs.json   # no OBS_FILE seam: force the ledger path
cat > issues.json <<EOF
[{"number":12,"title":"upstream-intake: observation ledger (machine state)","body":"Machine-maintained. Do not hand-edit.\n\n\`\`\`json\n{\"7.11.1\":{\"sha\":\"bbb2222222222222222222222222222222222222\",\"first_seen\":\"$(h 30)\"}}\n\`\`\`\n"}]
EOF
env DRY_RUN=1 NOW_EPOCH=$NOW \
    UPSTREAM_RELEASES_FILE="$DIR/upstream.json" \
    LOCAL_RELEASES_FILE="$DIR/local.json" \
    SHA_FILE="$DIR/shas.json" \
    ISSUES_FILE="$DIR/issues.json" \
    REGISTRY_FILE="$DIR/registry-wide.yaml" \
    CURRENT_LATEST=bmad-v6.10.0 \
    bash "$SCRIPT" > t10.out 2>&1
check "T10 ledger obs honored"        t10.out 'would dispatch release-pack\.yml: pack=bmad version=7\.11\.1'
check "T10 save targets ledger (dry)" t10.out 'DRY-RUN: would save observations'

echo "=== T11: in bracket without verified pins is skipped, a verified sibling dispatches ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"},
 "7.11.2":{"sha":"ccc3333333333333333333333333333333333333","first_seen":"$(h 30)"}}
EOF
run_intake REGISTRY_FILE="$DIR/registry-partial.yaml" > t11.out 2>&1
check "T11 verified version dispatches with its pins" t11.out 'would dispatch release-pack\.yml: pack=bmad version=7\.11\.1 .*sign=false publish=false'
check "T11 unverified version logged" t11.out '7\.11\.2: soaked \+ sha stable, in bracket, but the register records no verified pins'
check_absent "T11 unverified not dispatched" t11.out 'dispatch release-pack\.yml: pack=bmad version=7\.11\.2'
check "T11 summary counts one dispatch" t11.out 'done: dispatched=1 dropped=0'

echo "=== T12: a malformed pins entry is treated as unverified, never dispatched ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"}}
EOF
run_intake REGISTRY_FILE="$DIR/registry-badpins.yaml" > t12.out 2>&1
check "T12 skipped as unverified"     t12.out '7\.11\.1: soaked \+ sha stable, in bracket, but the register records no verified pins'
check_absent "T12 not dispatched"     t12.out 'dispatch release-pack'
check_absent "T12 payload not echoed" t12.out 'pwned'

# --- A pre-release line, reported and never built (PACK=vsdd-factory) ---
# Each scenario is one check that also needs a clean exit, so a run that dies
# early cannot pass by printing nothing.
rc_fixtures() { # upstream tags, all published long ago and observed
    python3 -I - "$(h 200)" "$(h 30)" "$@" <<'PY'
import json, sys
published, seen, tags = sys.argv[1], sys.argv[2], sys.argv[3:]
json.dump([{"tag_name": t, "published_at": published, "draft": False,
            "prerelease": "-rc." in t} for t in tags], open("upstream.json", "w"))
json.dump({t: "d" * 40 for t in tags}, open("shas.json", "w"))
json.dump({t[1:]: {"sha": "d" * 40, "first_seen": seen} for t in tags}, open("obs.json", "w"))
PY
    cat > local.json <<'EOF'
[{"tag_name":"vsdd-factory-v1.0.0-rc.25","draft":false,"prerelease":true}]
EOF
    echo '[]' > issues.json
    cat > registry-rc.yaml <<'EOF'
release_line: prerelease
validated:
  - min: 1.0.0-rc.25
    max: 1.0.0-rc.25
EOF
}

run_rc() { # output-file
    run_intake PACK=vsdd-factory REGISTRY_FILE="$DIR/registry-rc.yaml" > "$1" 2>&1
    echo "exit=$?" >> "$1"
}

one_issue_no_build() { # name output-file issue-pattern
    if grep -qx 'exit=0' "$2" && [[ "$(grep -c 'would open issue:' "$2")" == 1 ]] \
        && grep -qE "would open issue: $3" "$2" && grep -q 'done: dispatched=0 ' "$2" && ! grep -qE 'dispatch [a-z-]+\.yml' "$2" \
        && ! grep -q 'Latest marker' "$2"; then
        PASS=$((PASS+1)); echo "PASS: $1"
    else FAIL=$((FAIL+1)); echo "FAIL: $1  (want one issue '$3', no build, no marker step)"; sed 's/^/    /' "$2"; fi
}

echo "=== T13: a new release candidate outside the bracket opens one issue, no build ==="
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25 v1.0.0-rc.9
run_rc t13.out
one_issue_no_build "T13 rc.26 reported" t13.out 'upstream-intake: vsdd-factory 1\.0\.0-rc\.26 is outside the validated support bracket'

echo "=== T14: inside the bracket with verified pins, still reported and not built ==="
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25
cat > registry-rc.yaml <<'EOF'
release_line: prerelease
validated:
  - min: 1.0.0-rc.25
    max: 1.0.0-rc.26
verified_pins:
  - version: "1.0.0-rc.26"
    pins: "cis=v0.3.2"
EOF
run_rc t14.out
one_issue_no_build "T14 rc.26 ready, not built" t14.out 'upstream-intake: vsdd-factory 1\.0\.0-rc\.26 is ready to package'

echo "=== T15: the newest candidate already packaged opens nothing ==="
reset_fixtures; rc_fixtures v1.0.0-rc.25 v1.0.0-rc.24 v1.0.0-rc.9
run_rc t15.out
if grep -qx 'exit=0' t15.out && grep -q 'no unpackaged upstream versions at or above floor 1.0.0-rc.25' t15.out \
    && ! grep -q 'would open issue:' t15.out && ! grep -q 'dispatch release-pack' t15.out; then
    PASS=$((PASS+1)); echo "PASS: T15 nothing opened"
else FAIL=$((FAIL+1)); echo "FAIL: T15 nothing opened"; sed 's/^/    /' t15.out; fi

echo "=== T16: the final release ranks above its own candidates ==="
reset_fixtures; rc_fixtures v1.0.0 v1.0.0-rc.25
run_rc t16.out
one_issue_no_build "T16 final 1.0.0 reported" t16.out 'upstream-intake: vsdd-factory 1\.0\.0 is outside the validated support bracket'

echo "=== T17: the workflow watches both packs ==="
WORKFLOW="$(dirname "$SCRIPT")/../.github/workflows/upstream-intake.yml"
steps="$(yq -o json -I0 '[.jobs[].steps[] | select(.run == "bash scripts/upstream-intake.sh") | {"p": (.env.PACK // "bmad"), "u": (.env.UPSTREAM // ""), "dry": (.env.DRY_RUN // ""), "soak": (.env.SOAK_HOURS // ""), "if": (.if // "")}]' "$WORKFLOW")"
if jq -e 'length == 2 and .[0].p == "bmad" and .[1].p == "vsdd-factory" and .[1].u == "drbothen/vsdd-factory"
    and .[1].dry == .[0].dry and .[1].soak == .[0].soak and (.[1].if | test("cancelled|always"))' <<< "$steps" >/dev/null; then
    PASS=$((PASS+1)); echo "PASS: T17 workflow runs both"
else FAIL=$((FAIL+1)); echo "FAIL: T17 workflow runs both"; fi

echo "=== T18: the lowest of several ranges is found by number ==="
reset_fixtures; rc_fixtures v1.0.0-rc.9 v1.0.0-rc.8 v1.0.0-beta.30
cat > registry-rc.yaml <<'EOF'
release_line: prerelease
validated:
  - min: 1.0.0-rc.10
    max: 1.0.0-rc.10
  - min: 1.0.0-rc.9
    max: 1.0.0-rc.9
EOF
run_rc t18.out
one_issue_no_build "T18 rc.9 found" t18.out 'upstream-intake: vsdd-factory 1\.0\.0-rc\.9 is ready to package'

echo "=== T19: only release candidates and finals count ==="
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25 v1.0.0-zeta.1
run_rc t19.out
one_issue_no_build "T19 other pre-release tags ignored" t19.out 'upstream-intake: vsdd-factory 1\.0\.0-rc\.26 is outside'

verdict() { # name status output-file
    if [[ "$2" == 0 ]]; then PASS=$((PASS+1)); echo "PASS: $1"
    else FAIL=$((FAIL+1)); echo "FAIL: $1"; sed 's/^/    /' "$3"; fi
}

echo "=== T20: a live run (DRY_RUN=0) never starts a build for this pack ==="
# gh here is a shim that only records its arguments. The case is skipped as a
# failure, never run, unless the shim is what PATH resolves.
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25
mkdir -p shim
printf '#!/bin/sh\necho "$*" >> "%s/gh-calls"\n' "$DIR" > shim/gh; chmod 755 shim/gh
cat > registry-rc.yaml <<'EOF'
release_line: prerelease
validated:
  - min: 1.0.0-rc.25
    max: 1.0.0-rc.26
verified_pins:
  - version: "1.0.0-rc.26"
    pins: "cis=v0.3.2"
EOF
: > gh-calls
if [[ "$(PATH="$DIR/shim:$PATH" command -v gh)" == "$DIR/shim/gh" ]]; then
    run_intake DRY_RUN=0 PATH="$DIR/shim:$PATH" PACK=vsdd-factory REGISTRY_FILE="$DIR/registry-rc.yaml" > t20.out 2>&1
    echo "exit=$?" >> t20.out
    grep -qx 'exit=0' t20.out && grep -q 'open issue: .*rc\.26 is ready' t20.out && ! grep -q 'workflow run' gh-calls
    verdict "T20 no build on a live run" $? t20.out
else
    FAIL=$((FAIL+1)); echo "FAIL: T20 gh shim not first on PATH; not run"
fi

echo "=== T21: a candidate still soaking is not reported ==="
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25
python3 -I - "$(h 1)" <<'PY'
import json, sys
u = json.load(open("upstream.json"))
u[0]["published_at"] = sys.argv[1]
json.dump(u, open("upstream.json", "w"))
PY
run_rc t21.out
grep -qx 'exit=0' t21.out && grep -q 'rc\.26: soaking' t21.out && ! grep -q 'open issue' t21.out
verdict "T21 young candidate not reported" $? t21.out

echo "=== T22: a tag that moved during the soak is reported as moved ==="
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25
printf '{"1.0.0-rc.26":{"sha":"OLD9","first_seen":"%s"}}' "$(h 30)" > obs.json
run_rc t22.out
grep -qx 'exit=0' t22.out && grep -q 'open issue: .*rc\.26 tag SHA changed' t22.out && ! grep -q 'rc\.26 is ' t22.out
verdict "T22 moved tag" $? t22.out

# A live run behind a gh stand-in that only records its arguments. ISSUES_FILE is
# unset, so issues are "created" through the stand-in and their bodies recorded.
# Never runs unless the stand-in is what PATH resolves.
live_run() { # output-file, extra env assignments
    local out="$1"; shift
    mkdir -p shim
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/gh-calls"\n' "$DIR" > shim/gh; chmod 755 shim/gh
    : > gh-calls
    if [[ "$(PATH="$DIR/shim:$PATH" command -v gh)" != "$DIR/shim/gh" ]]; then
        echo "gh stand-in not first on PATH; not run" > "$out"; return 1
    fi
    run_intake DRY_RUN=0 PATH="$DIR/shim:$PATH" ISSUES_FILE= "$@" > "$out" 2>&1
    echo "exit=$?" >> "$out"
}

echo "=== T23: a published stable release of a report-only pack leaves Latest alone ==="
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25
cat > local.json <<'EOF'
[{"tag_name":"vsdd-factory-v1.0.0","draft":false,"prerelease":false}]
EOF
run_rc t23.out
grep -qx 'exit=0' t23.out && grep -q 'done: dispatched=0 ' t23.out && ! grep -q 'Latest marker' t23.out
verdict "T23 dry run has no marker step" $? t23.out
live_run t23-live.out CURRENT_LATEST= PACK=vsdd-factory REGISTRY_FILE="$DIR/registry-rc.yaml"
grep -qx 'exit=0' t23-live.out && grep -q 'done: dispatched=0 ' t23-live.out && grep -q '^issue create ' gh-calls \
    && ! grep -q 'releases/latest' gh-calls && ! grep -q '^release edit' gh-calls
verdict "T23 live run neither reads nor moves Latest" $? gh-calls

ask_first='[Cc]heck with the maintainers before starting a build'

issue_body_asks_first() { # name title-pattern
    grep -qx 'exit=0' t24.out && grep -E "^issue create .*--title .*$2 --body " gh-calls | grep -qE "$ask_first"
    verdict "$1" $? gh-calls
}

echo "=== T24: every issue for a report-only pack says to check before building ==="
reset_fixtures; rc_fixtures v1.0.0-rc.26 v1.0.0-rc.25
live_run t24.out PACK=vsdd-factory REGISTRY_FILE="$DIR/registry-rc.yaml"
issue_body_asks_first "T24 outside-bracket issue" 'outside the validated support bracket'
cat > registry-rc.yaml <<'EOF'
release_line: prerelease
validated:
  - min: 1.0.0-rc.25
    max: 1.0.0-rc.26
EOF
live_run t24.out PACK=vsdd-factory REGISTRY_FILE="$DIR/registry-rc.yaml"
issue_body_asks_first "T24 ready-to-package issue" 'is ready to package'
printf '{"1.0.0-rc.26":{"sha":"OLD9","first_seen":"%s"}}' "$(h 30)" > obs.json
live_run t24.out PACK=vsdd-factory REGISTRY_FILE="$DIR/registry-rc.yaml"
issue_body_asks_first "T24 moved-tag issue" 'tag SHA changed during soak'

echo "=== T25: the moved-tag issue promises a build only where intake starts one ==="
grep -q 'tag SHA changed during soak' gh-calls && ! grep -q 'packages it' gh-calls
report_only=$?
reset_fixtures
printf '{"7.11.1":{"sha":"OLD9","first_seen":"%s"}}' "$(h 30)" > obs.json
live_run t25.out
grep -E '^issue create .*tag SHA changed during soak' gh-calls | grep -q 'packages it' \
    && ! grep -qE "$ask_first" gh-calls && [[ $report_only == 0 ]]
verdict "T25 report-only wording differs from bmad" $? gh-calls

bad_min() { # name, register body; extra env assignments follow
    local name="$1" register="$2"; shift 2
    printf '%s\n' "$register" > registry-badmin.yaml
    run_intake REGISTRY_FILE="$DIR/registry-badmin.yaml" "$@" > t26.out 2>&1
    local rc=$?
    [[ $rc != 0 ]] && grep -q '^error: .*min' t26.out && ! grep -q 'unpackaged upstream versions' t26.out
    verdict "$name" $? t26.out
}

echo "=== T26: a missing or mistyped min is an error, not 'nothing new' ==="
reset_fixtures
bad_min "T26 mistyped min key (bmad)" $'validated:\n  - mim: 6.3.0\n    max: 7.99.0'
rc_fixtures v1.0.0-rc.26
bad_min "T26 mistyped min value" $'release_line: prerelease\nvalidated:\n  - min: 1.0.0-rc25\n    max: 1.0.0-rc.26' PACK=vsdd-factory
bad_min "T26 one of two ranges has no min" $'release_line: prerelease\nvalidated:\n  - max: 1.0.0-rc.20\n  - min: 1.0.0-rc.30\n    max: 1.0.0-rc.30' PACK=vsdd-factory
bad_min "T26 no validated range" $'release_line: prerelease\nvalidated: []' PACK=vsdd-factory

# --- bmad 6.x is never built ---
six_fixtures() {
    reset_fixtures
    sed -i.bak 's/v7\.11\./v6.11./g' upstream.json shas.json
    printf '{"6.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"%s"}}' "$(h 30)" > obs.json
    printf 'validated:\n  - min: 6.3.0\n    max: %s\nverified_pins:\n  - version: "6.11.1"\n    pins: "cis=v0.3.2"\n' "$1" > registry-six.yaml
}

echo "=== T27: a 6.x version inside the bracket, with pins, starts nothing ==="
six_fixtures 6.99.0
run_intake REGISTRY_FILE="$DIR/registry-six.yaml" > t27.out 2>&1
rc=$?
[[ $rc == 0 ]] && grep -q '6\.11\.1: .*6\.x is not built' t27.out && ! grep -q 'would dispatch' t27.out && grep -q 'done: dispatched=0 ' t27.out
verdict "T27 6.x never dispatched" $? t27.out

echo "=== T28: the issue for a 6.x version outside the bracket promises no build ==="
six_fixtures 6.10.0
live_run t28.out REGISTRY_FILE="$DIR/registry-six.yaml"
grep -qx 'exit=0' t28.out && grep -q '^issue create .*6\.11\.1 is outside' gh-calls && grep -q '6\.x is not built' gh-calls \
    && ! grep -qi 'dispatch the build\|packages it' gh-calls
verdict "T28 no 6.x build promised" $? gh-calls

echo
echo "=== T29: a version starts a build only from a commit the register pins ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"},
 "7.11.2":{"sha":"ccc3333333333333333333333333333333333333","first_seen":"$(h 30)"}}
EOF
cat > registry-nopin.yaml <<'EOF'
validated:
  - min: 6.3.0
    max: 7.99.0
verified_pins:
  - version: "7.11.1"
    pins: "cis=v0.3.2"
  - version: "7.11.2"
    pins: "cis=v0.3.2"
direct_tree:
  - version: "7.11.2"
    upstream_commit: "0000000000000000000000000000000000000000"
EOF
run_intake REGISTRY_FILE="$DIR/registry-nopin.yaml" > t29.out 2>&1
check_absent "T29 no pin, no build"          t29.out 'dispatch release-pack\.yml: pack=bmad version=7\.11\.1'
check "T29 says the pin is missing"          t29.out '7\.11\.1: .*no pinned commit'
check_absent "T29 another commit, no build"  t29.out 'dispatch release-pack\.yml: pack=bmad version=7\.11\.2'
check "T29 says the commit differs"          t29.out '7\.11\.2: .*the pinned commit is'

echo
echo "=== T30: the register names one full commit for a version ==="
reset_fixtures
cat > obs.json <<EOF
{"7.11.1":{"sha":"bbb2222222222222222222222222222222222222","first_seen":"$(h 30)"},
 "7.11.2":{"sha":"ccc3333333333333333333333333333333333333","first_seen":"$(h 30)"}}
EOF
cat > registry-badpin.yaml <<'EOF'
validated:
  - min: 6.3.0
    max: 7.99.0
verified_pins:
  - version: "7.11.1"
    pins: "cis=v0.3.2"
  - version: "7.11.2"
    pins: "cis=v0.3.2"
direct_tree:
  - version: "7.11.1"
    upstream_commit: "bbb2222222222222222222222222222222222222"
  - version: "7.11.1"
    upstream_commit: "bbb2222222222222222222222222222222222222"
  - version: "7.11.2"
    upstream_commit: "ccc3333"
EOF
run_intake REGISTRY_FILE="$DIR/registry-badpin.yaml" > t30.out 2>&1
check_absent "T30 nothing dispatched"        t30.out 'dispatch release-pack'
check "T30 says two lines"                   t30.out '7\.11\.1: .*more than one'
check "T30 says the commit is short"         t30.out '7\.11\.2: .*not a full commit'

echo "=== RESULT: $PASS passed, $FAIL failed ==="
exit $((FAIL > 0))
