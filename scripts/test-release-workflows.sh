#!/usr/bin/env bash
# Checks the workflow files: which job holds which permission, what each job
# downloads, and which ref a release may run from. Reads files and runs the ref
# guard locally. It starts no workflow and needs yq and jq.
#
#   bash scripts/test-release-workflows.sh
#
# CI runs this via .github/workflows/intake-tests.yml.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIR="$(mktemp -d -t release-wf-XXXXXX)"
trap 'rm -rf "$DIR"' EXIT

# Each line printed is one problem; no output means the files pass.
problems() { # workflow-dir
    local wd="$1" rp="$1/release-pack.yml" j f
    [[ -f "$wd/build-pack.yml" ]] && echo "build-pack.yml is still present"
    if [[ ! -f "$rp" ]]; then echo "release-pack.yml is missing"; return 0; fi
    j="$DIR/rp.json"
    yq -o json '.' "$rp" > "$j" || { echo "release-pack.yml is not readable YAML"; return 0; }

    jq -r '
      def steps: .steps // [];
      def runs: [steps[] | .run // empty] | join("\n");
      def checkouts: [steps[] | select((.uses // "") | startswith("actions/checkout@"))];
      (.on | if type == "object" then keys else [.] | flatten end) as $on
      | (if $on != ["workflow_dispatch"] then "triggers are not workflow_dispatch alone: \($on | join(","))" else empty end),
        (if .permissions != {} then "top-level permissions are not empty" else empty end),
        ({build: {contents: "read"}, check: {contents: "read"}, test: {contents: "read"},
          sign: {contents: "read", "id-token": "write", attestations: "write"},
          publish: {contents: "write"}} as $want
         | (if (.jobs | keys) != ($want | keys) then "jobs are not build, check, test, sign, publish" else empty end),
           (.jobs | to_entries[] | select(.value.permissions != $want[.key]) | "\(.key): permissions differ from the list")),
        (.jobs | to_entries[] | .key as $n | .value as $v
         | ($v | steps | map(.id // "") | index("require-main")) as $g
         | (if $g == null or ([($v | steps)[:$g][] | select((.uses // "") | startswith("step-security/harden-runner@") | not)] | length) > 0
            then "\($n): something other than harden-runner runs before the ref guard" else empty end),
           ($v | steps[] | select(.id == "require-main")
            | select(.env.REF != "${{ github.ref }}" or has("if") or has("continue-on-error"))
            | "\($n): the ref guard can be skipped or reads another ref"),
           (if (($v.if // "") | tostring | test("always\\(|failure\\(|cancelled\\(")) then "\($n): runs after a failed job" else empty end),
           ($v | steps[] | select((.run // "") | contains("${{")) | "\($n): an expression is written into a run block"),
           ($v | steps[] | select((.uses // "") | startswith("actions/download-artifact@"))
            | select((.with.path // "") | startswith("${{ runner.temp }}") | not)
            | "\($n): downloads outside the runner temp folder"),
           (if ($v | checkouts | length) == 0 then "\($n): no checkout" else empty end),
           ($v | checkouts[] | select(.with["persist-credentials"] != false) | "\($n): checkout keeps credentials"),
           ($v | checkouts[] | select(.with.ref != "${{ github.sha }}") | "\($n): checkout is not pinned to the run commit"),
           ($v | steps[] | select((.uses // "") | test("cosign-installer|actions/cache")) | "\($n): uses \(.uses)"),
           ($v | steps[] | select(.with.cache != null) | "\($n): restores a cache")),
        ({check: ["build"], test: ["check"], sign: ["check", "test"], publish: ["check", "sign"]} as $order
         | .jobs as $jobs | $order | to_entries[] | .key as $n | .value[] as $need
         | select(([$jobs[$n].needs // empty] | flatten | index($need)) == null) | "\($n): does not need \($need)"),
        (["test", "sign", "publish"][] as $n | (.jobs[$n] // {} | steps) as $s
         | ($s | map((.uses // "") | startswith("actions/download-artifact@")) | index(true)) as $d
         | if $d == null or (($s[$d + 1].run // "") | test("release-hashes\\.sh verify") | not)
           then "\($n): the hashes are not compared right after the download" else empty end),
        (.jobs.sign // {} | [steps[] | select((.run // "") | test("sign-pack\\.sh"))]
         | if length != 1 or (.[0].env | .PACK != "${{ inputs.pack }}" or .EVENT != "${{ github.event_name }}" or .ACTOR != "${{ github.actor }}")
           then "sign: the sign step does not take pack, event and actor from the run" else empty end),
        (.jobs.build // {} | [steps[] | select((.uses // "") | startswith("step-security/harden-runner@"))]
         | if length == 0 or .[0].with["disable-sudo"] != true then "build: sudo is not disabled" else empty end),
        (.jobs.build // {} | if (runs | test("(^|[^a-z_-])sudo([^a-z_-]|$)")) then "build: uses sudo" else empty end),
        (["build", "test"][] as $n | .jobs[$n] // {} | tojson | select(test("secrets\\.|github\\.token|GH_TOKEN")) | "\($n): is given a token"),
        (.jobs.check // {} | if (.outputs // {} | length) == 0 then "check: passes no hashes on as job outputs" else empty end),
        (["test", "sign", "publish"][] as $n | .jobs[$n] // {}
         | (if ([steps[] | select((.run // "") | test("release-hashes\\.sh verify|sign-pack\\.sh|publish-pack\\.sh"))
                 | select((.env.PACK_HASHES // "") | test("needs\\.check\\.outputs\\."))] | length) == 0
            then "\($n): does not compare the hashes from check" else empty end)),
        ([.. | strings | select(test("6\\.3\\.0"))] | if length > 0 then "a 6.x default is still written in" else empty end)
    ' "$j"

    # Every downloaded tool is checked against a hash in the step that fetches it.
    for f in "$rp" "$wd/upstream-intake.yml" "$wd/intake-tests.yml"; do
        yq -o json '.' "$f" | jq -r --arg f "$(basename "$f")" '
          .jobs | to_entries[] | .key as $n | .value.steps[]
          | select((.run // "") | test("(^|[^a-z])(wget|curl)([^a-z]|$)|gh release download"))
          | select((.run | test("(sha256sum|shasum -a 256) (-c|--check)")) | not)
          | "\($f) \($n): a download is not checked against a hash"'
    done
}

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "PASS: $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1"; [[ -n "${2:-}" ]] && sed 's/^/    /' <<<"$2"; }

echo "=== W1: the workflow files pass ==="
out="$(problems "$ROOT/.github/workflows")"
if [[ -z "$out" ]]; then ok "W1 no problem found"; else bad "W1 workflow files" "$out"; fi

echo "=== W2: a planted fault is reported ==="
planted() { # name yq-expression expected-text
    local d="$DIR/$1"
    mkdir -p "$d"
    cp "$ROOT"/.github/workflows/*.yml "$d/"
    if [[ ! -f "$d/release-pack.yml" ]]; then bad "W2 $1 (no release-pack.yml to plant in)"; return; fi
    yq -i "$2" "$d/release-pack.yml"
    out="$(problems "$d")"
    if grep -qF -- "$3" <<<"$out"; then ok "W2 $1"; else bad "W2 $1 not reported" "$out"; fi
}
planted workflow_call '.on.workflow_call = {}' 'triggers are not'
planted tag_push '.on.push.tags = ["x-v*"]' 'triggers are not'
planted build_id_token '.jobs.build.permissions."id-token" = "write"' 'build: permissions differ'
planted build_sudo '.jobs.build.steps += [{"run": "sudo true"}]' 'build: uses sudo'
planted test_token '.jobs.test.steps[0].env.GH_TOKEN = "${{ github.token }}"' 'test: is given a token'
planted sign_cache '.jobs.sign.steps += [{"uses": "actions/cache@v4"}]' 'sign: uses actions/cache'
planted bare_download '.jobs.check.steps += [{"run": "wget -q https://example.invalid/tool"}]' 'not checked against a hash'
planted kept_credentials '(.jobs.publish.steps[] | select(.uses == "actions/checkout*")).with."persist-credentials" = true' 'publish: checkout keeps credentials'

planted sign_skips_test 'del(.jobs.sign.needs[] | select(. == "test"))' 'sign: does not need test'
planted sign_always '.jobs.sign.if = "always()"' 'sign: runs after a failed job'
planted guard_other_ref '(.jobs.sign.steps[] | select(.id == "require-main")).env.REF = "refs/heads/main"' 'sign: the ref guard can be skipped'
planted expression_in_run '.jobs.sign.steps += [{"run": "echo ${{ inputs.pack }}"}]' 'sign: an expression is written into a run block'
planted download_over_checkout '(.jobs.sign.steps[] | select(.uses == "actions/download-artifact*")).with.path = "."' 'sign: downloads outside'

echo "=== W3: every job's guard refuses any ref but main ==="
rp="$ROOT/.github/workflows/release-pack.yml"
for job in build check test sign publish; do
    guard=""
    [[ -f "$rp" ]] && guard="$(JOB="$job" yq -r '.jobs[strenv(JOB)].steps[] | select(.id == "require-main") | .run' "$rp")"
    if [[ -n "$guard" ]] \
        && REF=refs/heads/main bash -c "$guard" >/dev/null 2>&1 \
        && ! REF=refs/tags/bmad-v7.3.0 bash -c "$guard" >/dev/null 2>&1 \
        && ! REF=refs/heads/other bash -c "$guard" >/dev/null 2>&1; then
        ok "W3 $job"
    else
        bad "W3 $job has no guard that passes main and refuses the rest"
    fi
done

echo
echo "passed=$PASS failed=$FAIL"
[[ "$FAIL" == 0 ]]
