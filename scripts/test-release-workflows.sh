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
DIR="$(mktemp -d -t release-wf-XXXXXX)" || exit 1
trap 'rm -rf "$DIR"' EXIT

# The check, test, sign and publish jobs, written out. They decide what gets
# signed, so any change to them (a step, its order, action, script, env source, or a
# condition on it) has to be made here too.
cat > "$DIR/expected.yml" <<'YML'
check:
  needs: build
  runs-on: ubuntu-latest
  timeout-minutes: 10
  permissions:
    contents: read
  outputs:
    hashes: ${{ steps.record.outputs.hashes }}
  steps:
    - name: Harden runner
      uses: step-security/harden-runner@2729a7c62761011636927c1fdd6ae297c79cf96c
      with:
        egress-policy: audit
        disable-sudo-and-containers: true
    - name: Require main
      id: require-main
      env:
        REF: ${{ github.ref }}
      run: |
        if [[ "${REF}" != "refs/heads/main" ]]; then
          echo "this workflow runs only from refs/heads/main, not ${REF}" >&2
          exit 1
        fi
    - name: Checkout
      uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
      with:
        ref: ${{ github.sha }}
        persist-credentials: false
    - name: Download the build
      uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333
      with:
        name: build
        path: ${{ runner.temp }}/build
    - name: Install yq
      run: |
        mkdir -p "${RUNNER_TEMP}/bin"
        wget -qO "${RUNNER_TEMP}/bin/yq" \
          https://github.com/mikefarah/yq/releases/download/v4.53.2/yq_linux_amd64
        echo "d56bf5c6819e8e696340c312bd70f849dc1678a7cda9c2ad63eebd906371d56b  ${RUNNER_TEMP}/bin/yq" | sha256sum -c
        chmod +x "${RUNNER_TEMP}/bin/yq"
        echo "${RUNNER_TEMP}/bin" >> "${GITHUB_PATH}"
    - name: Record the hashes
      id: record
      env:
        PACK: ${{ inputs.pack }}
        VERSION: ${{ inputs.version }}
        EXPECTED_SHA: ${{ inputs.expected_sha }}
        BUILD_DIR: ${{ runner.temp }}/build
        CHECKED_DIR: ${{ runner.temp }}/checked
      run: |
        set -euo pipefail
        unpacked="${RUNNER_TEMP}/unpacked"
        mkdir -p "${unpacked}" "${CHECKED_DIR}"
        bash scripts/unpack-pack.sh "${BUILD_DIR}/pack.tar" "${unpacked}"
        # the release files are written here, from the pinned sources; the build is only compared
        bash scripts/check-pack.sh "${unpacked}" "${CHECKED_DIR}"
        cp "${CHECKED_DIR}/install.meta.json" "${CHECKED_DIR}/provenance.json"
        hashes="$(bash scripts/release-hashes.sh record "${CHECKED_DIR}")"
        {
          echo "hashes<<END_OF_HASHES"
          echo "${hashes}"
          echo "END_OF_HASHES"
        } >> "${GITHUB_OUTPUT}"
    - name: Verify the artifact
      env:
        CHECKED_DIR: ${{ runner.temp }}/checked
        EXPECT_PACK: ${{ inputs.pack }}
        EXPECT_VERSION: ${{ inputs.version }}
      run: bash scripts/verify-artifact.sh "${CHECKED_DIR}"
    - name: Upload the checked files
      uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9
      with:
        name: checked
        path: ${{ runner.temp }}/checked
        if-no-files-found: error
test:
  needs: check
  strategy:
    matrix:
      os: [ubuntu-latest, macos-latest]
  runs-on: ${{ matrix.os }}
  timeout-minutes: 10
  permissions:
    contents: read
  steps:
    - name: Harden runner
      uses: step-security/harden-runner@2729a7c62761011636927c1fdd6ae297c79cf96c
      with:
        egress-policy: audit
    - name: Require main
      id: require-main
      env:
        REF: ${{ github.ref }}
      run: |
        if [[ "${REF}" != "refs/heads/main" ]]; then
          echo "this workflow runs only from refs/heads/main, not ${REF}" >&2
          exit 1
        fi
    - name: Checkout
      uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
      with:
        ref: ${{ github.sha }}
        persist-credentials: false
    - name: Download the checked files
      uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333
      with:
        name: checked
        path: ${{ runner.temp }}/checked
    - name: Compare the hashes
      env:
        PACK_HASHES: ${{ needs.check.outputs.hashes }}
        PACK_DIR: ${{ runner.temp }}/checked
      run: bash scripts/release-hashes.sh verify "${PACK_DIR}"
    - name: Unpack the archive
      env:
        PACK_DIR: ${{ runner.temp }}/checked
      run: bash scripts/unpack-pack.sh "${PACK_DIR}"/*-arcaven.tar.gz "${RUNNER_TEMP}/try"
    - name: Try the pack
      env:
        PACK_DIR: ${{ runner.temp }}/checked
      run: bash scripts/try-pack.sh "${PACK_DIR}"
sign:
  needs: [check, test]
  if: inputs.sign
  runs-on: ubuntu-latest
  timeout-minutes: 10
  permissions:
    contents: read
    id-token: write
    attestations: write
  steps:
    - name: Harden runner
      uses: step-security/harden-runner@2729a7c62761011636927c1fdd6ae297c79cf96c
      with:
        egress-policy: audit
    - name: Require main
      id: require-main
      env:
        REF: ${{ github.ref }}
      run: |
        if [[ "${REF}" != "refs/heads/main" ]]; then
          echo "this workflow runs only from refs/heads/main, not ${REF}" >&2
          exit 1
        fi
    - name: Checkout
      uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
      with:
        ref: ${{ github.sha }}
        persist-credentials: false
    - name: Download the checked files
      uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333
      with:
        name: checked
        path: ${{ runner.temp }}/checked
    - name: Compare the hashes
      env:
        PACK_HASHES: ${{ needs.check.outputs.hashes }}
        PACK_DIR: ${{ runner.temp }}/checked
      run: bash scripts/release-hashes.sh verify "${PACK_DIR}"
    - name: Install yq
      run: |
        mkdir -p "${RUNNER_TEMP}/bin"
        wget -qO "${RUNNER_TEMP}/bin/yq" \
          https://github.com/mikefarah/yq/releases/download/v4.53.2/yq_linux_amd64
        echo "d56bf5c6819e8e696340c312bd70f849dc1678a7cda9c2ad63eebd906371d56b  ${RUNNER_TEMP}/bin/yq" | sha256sum -c
        chmod +x "${RUNNER_TEMP}/bin/yq"
        echo "${RUNNER_TEMP}/bin" >> "${GITHUB_PATH}"
    - name: Install cosign
      run: |
        mkdir -p "${RUNNER_TEMP}/bin"
        wget -qO "${RUNNER_TEMP}/bin/cosign" \
          https://github.com/sigstore/cosign/releases/download/v3.1.2/cosign-linux-amd64
        echo "f7622ed3cf22e55e1ae6377c080979ff77a22da9981c11df222a2e444991e7cf  ${RUNNER_TEMP}/bin/cosign" | sha256sum -c
        chmod +x "${RUNNER_TEMP}/bin/cosign"
    - name: Download the published archive
      if: inputs.pack == 'vsdd-factory'
      run: |
        set -euo pipefail
        wget -qO "${RUNNER_TEMP}/published.tar.gz" \
          https://github.com/ArcavenAE/sideshow-packs/releases/download/vsdd-factory-v1.0.0-rc.25/vsdd-factory-1.0.0-rc.25-arcaven.tar.gz
        echo "6d38a905222bcf9de3b0fe74acd4fc29fbaca6d954f18c6ab3db27387831cee1  ${RUNNER_TEMP}/published.tar.gz" | sha256sum -c
        wget -qO "${RUNNER_TEMP}/published-exec-manifest.txt" \
          https://github.com/ArcavenAE/sideshow-packs/releases/download/vsdd-factory-v1.0.0-rc.25/exec-manifest.txt
        echo "2ba973bed5359fa8f597c2a39a18c03bbf57762ecc16d3d345d6044325c670b2  ${RUNNER_TEMP}/published-exec-manifest.txt" | sha256sum -c
        wget -qO "${RUNNER_TEMP}/published-file-manifest.csv" \
          https://github.com/ArcavenAE/sideshow-packs/releases/download/vsdd-factory-v1.0.0-rc.25/file-manifest.csv
        echo "e0ec70a15ebf74f409ef0b468b59bc400804157224383a62f526c8421c94325c  ${RUNNER_TEMP}/published-file-manifest.csv" | sha256sum -c
    - name: Sign
      id: sign
      env:
        PACK: ${{ inputs.pack }}
        VERSION: ${{ inputs.version }}
        EVENT: ${{ github.event_name }}
        ACTOR: ${{ github.actor }}
        PACK_HASHES: ${{ needs.check.outputs.hashes }}
        COSIGN: ${{ runner.temp }}/bin/cosign
        PACK_DIR: ${{ runner.temp }}/checked
        PUBLISHED: ${{ runner.temp }}/published.tar.gz
        PUBLISHED_SHA256: 6d38a905222bcf9de3b0fe74acd4fc29fbaca6d954f18c6ab3db27387831cee1
        PUBLISHED_EXEC: ${{ runner.temp }}/published-exec-manifest.txt
        PUBLISHED_EXEC_SHA256: 2ba973bed5359fa8f597c2a39a18c03bbf57762ecc16d3d345d6044325c670b2
        PUBLISHED_MANIFEST: ${{ runner.temp }}/published-file-manifest.csv
        PUBLISHED_MANIFEST_SHA256: e0ec70a15ebf74f409ef0b468b59bc400804157224383a62f526c8421c94325c
      run: bash scripts/sign-pack.sh "${PACK_DIR}"
    - name: Attest provenance (GitHub native)
      uses: actions/attest-build-provenance@4d101475d8b20a2381f78447822ac1eab6504dd8
      with:
        subject-path: ${{ steps.sign.outputs.archive }}
    - name: Upload the signed files
      uses: actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9
      with:
        name: signed
        path: ${{ runner.temp }}/checked
        if-no-files-found: error
        retention-days: 1
publish:
  needs: [check, sign]
  if: inputs.publish
  runs-on: ubuntu-latest
  timeout-minutes: 10
  permissions:
    contents: write
  steps:
    - name: Harden runner
      uses: step-security/harden-runner@2729a7c62761011636927c1fdd6ae297c79cf96c
      with:
        egress-policy: audit
    - name: Require main
      id: require-main
      env:
        REF: ${{ github.ref }}
      run: |
        if [[ "${REF}" != "refs/heads/main" ]]; then
          echo "this workflow runs only from refs/heads/main, not ${REF}" >&2
          exit 1
        fi
    - name: Checkout
      uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
      with:
        ref: ${{ github.sha }}
        persist-credentials: false
    - name: Download the checked files
      uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333
      with:
        name: checked
        path: ${{ runner.temp }}/checked
    - name: Compare the hashes
      env:
        PACK_HASHES: ${{ needs.check.outputs.hashes }}
        PACK_DIR: ${{ runner.temp }}/checked
      run: bash scripts/release-hashes.sh verify "${PACK_DIR}"
    - name: Publish
      env:
        PACK: ${{ inputs.pack }}
        PACK_DIR: ${{ runner.temp }}/checked
      run: bash scripts/publish-pack.sh "${PACK_DIR}"
YML
yq -o json '.' "$DIR/expected.yml" > "$DIR/expected.json" || { echo "FAIL: the written list is not readable"; exit 1; }

# build-pack.yml is a placeholder at the retired workflow's path. It has to stay,
# and stay empty of effect.
cat > "$DIR/placeholder.yml" <<'YML'
name: Build pack (retired)
on:
  push:
    branches: [retired-placeholder]
permissions: {}
jobs:
  retired:
    if: false
    runs-on: ubuntu-latest
    steps:
      - run: "true"
YML

# Each line printed is one problem; no output means the files pass.
problems() { # workflow-dir
    local wd="$1" rp="$1/release-pack.yml" j f
    if [[ ! -f "$wd/build-pack.yml" ]]; then
        echo "build-pack.yml placeholder is missing"
    elif ! j="$(yq -o json '.' "$wd/build-pack.yml")"; then
        # yq can print a good first document and then fail on the rest
        echo "build-pack.yml is not readable YAML"
    elif [[ "$(jq -S -c . <<<"$j")" != "$(yq -o json '.' "$DIR/placeholder.yml" | jq -S -c .)" ]]; then
        echo "build-pack.yml is not the empty placeholder"
    fi
    [[ -f "$wd/build-pack.yaml" ]] && echo "build-pack.yaml is present"
    for f in reattest-release.yml reattest-release.yaml; do
        [[ -f "$wd/$f" ]] && echo "$f is still present"
    done
    if [[ ! -f "$rp" ]]; then echo "release-pack.yml is missing"; return 0; fi
    j="$DIR/rp.json"
    yq -o json '.' "$rp" > "$j" || { echo "release-pack.yml is not readable YAML"; return 0; }

    jq -r --slurpfile expected "$DIR/expected.json" '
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
         | if length == 0 or .[0].with["disable-sudo-and-containers"] != true
           then "build: sudo and containers are not disabled" else empty end),
        (.jobs.check // {} | [steps[] | select((.uses // "") | startswith("step-security/harden-runner@"))]
         | if length == 0 or .[0].with["disable-sudo-and-containers"] != true
           then "check: sudo and containers are not disabled" else empty end),
        (keys[] | select(. as $k | ["name", "on", "permissions", "jobs"] | index($k) == null) | "workflow: \(.) is set"),
        (.jobs | to_entries[] | .key as $n | .value
         | (keys[] | select(. as $k | ["needs", "if", "strategy", "runs-on", "timeout-minutes", "permissions", "outputs", "steps"]
              | index($k) == null) | "\($n): \(.) is set"),
           (steps[] | select(has("shell")) | "\($n): a step sets shell")),
        (.jobs | to_entries[] | .key as $n | .value
         | if $n == "test"
           then (if .["runs-on"] != "${{ matrix.os }}" or .strategy != {matrix: {os: ["ubuntu-latest", "macos-latest"]}}
                 then "\($n): runs on another runner" else empty end)
           else (if .["runs-on"] != "ubuntu-latest" or has("strategy") then "\($n): runs on another runner" else empty end) end),
        ([.jobs | to_entries[] | .key as $n | .value | steps[]
          | select((.uses // "") | test("^actions/(up|down)load-artifact@"))
          | "\($n) \(.uses | split("@")[0] | split("/")[1]) \(.with.name)"] | sort
         | if . != (["build upload-artifact build", "check download-artifact build", "check upload-artifact checked",
                     "test download-artifact checked", "sign download-artifact checked", "sign upload-artifact signed",
                     "publish download-artifact checked"] | sort)
           then "artifact names differ from the list" else empty end),
        (["check", "test", "sign", "publish"][] as $n | select(.jobs[$n] != $expected[0][$n]) | "\($n): the job differs from the written list"),
        (["check", "test"][] as $n | .jobs[$n] // {} | runs
         | (if test("unpack-pack\\.sh") | not then "\($n): does not unpack with unpack-pack.sh" else empty end),
           (if test("(^|[^a-z])tar [^\n]*-[a-zA-Z]*x") then "\($n): unpacks with tar directly" else empty end)),
        (.jobs.build // {} | if (runs | test("(^|[^a-z_-])sudo([^a-z_-]|$)")) then "build: uses sudo" else empty end),
        (["build", "test"][] as $n | .jobs[$n] // {} | tojson | select(test("secrets\\.|github\\.token|GH_TOKEN")) | "\($n): is given a token"),
        (.jobs.check // {} | if (.outputs // {} | length) == 0 then "check: passes no hashes on as job outputs" else empty end),
        (["test", "sign", "publish"][] as $n | .jobs[$n] // {}
         | (if ([steps[] | select((.run // "") | test("release-hashes\\.sh verify|sign-pack\\.sh|publish-pack\\.sh"))
                 | select((.env.PACK_HASHES // "") | test("needs\\.check\\.outputs\\."))] | length) == 0
            then "\($n): does not compare the hashes from check" else empty end)),
        ([.. | strings | select(test("6\\.3\\.0"))] | if length > 0 then "a 6.x default is still written in" else empty end)
    ' "$j" || echo "release-pack.yml: the rules could not be evaluated"

    # Every downloaded tool is checked against a hash in the step that fetches it.
    for f in "$rp" "$wd/upstream-intake.yml" "$wd/intake-tests.yml"; do
        yq -o json '.' "$f" | jq -r --arg f "$(basename "$f")" '
          .jobs | to_entries[] | .key as $n | .value.steps[]
          | select((.run // "") | test("(^|[^a-z])(wget|curl)([^a-z]|$)|gh release download"))
          | select((.run | test("(sha256sum|shasum -a 256) (-c|--check)")) | not)
          | "\($f) \($n): a download is not checked against a hash"' \
          || echo "$(basename "$f"): the download rule could not be evaluated"
        yq -o json '.' "$f" | jq -r --arg f "$(basename "$f")" '
          .jobs | to_entries[] | .key as $n | .value.steps[]
          | (.uses // empty | select(test("@[0-9a-f]{40}$") | not) | "\($f) \($n): \(.) is not pinned to a commit"),
            ((.run // "") | gsub("\\\\\n[ \t]*"; " ") | split("\n") | map(select(test("^[ \t]*$") | not)) as $l
             | ($l[] | select(test("sha256sum|shasum|release-hashes\\.sh|sign-pack\\.sh") and test("\\|\\||set \\+e"))
                | "\($f) \($n): a failed hash check is ignored"),
               (range($l | length) as $i | $l[$i]
                | select(test("(^|[ \t])(wget|curl)([ \t]|$)|gh release download"))
                | (capture("wget -qO \"?(?<d>[^\" ]+)\"? ").d // "") as $d
                | ($l[$i + 1] // "") as $next
                | select($d == "" or ($next | test("^[ \t]*echo \"[0-9a-f]{64}  [^\"]+\" \\| sha256sum -c$") | not)
                         or ($next | contains("  " + $d + "\" |") | not))
                | "\($f) \($n): a download is not checked before it is used"))' \
          || echo "$(basename "$f"): the step rules could not be evaluated"
        yq -o json '.' "$f" | jq -r --arg f "$(basename "$f")" '
          .jobs | to_entries[] | .key as $n | .value.steps[]
          | select((.run // "") | test("set[ \t]+(\\+[a-z]*e|\\+o[ \t]+errexit)"))
          | "\($f) \($n): exit on error is turned off"' \
          || echo "$(basename "$f"): the step rules could not be evaluated"
    done

    # Signing and write rights: every workflow file is read, and only these hold any.
    local allowed="release-pack.yml sign attestations
release-pack.yml sign id-token
release-pack.yml publish contents
upstream-intake.yml workflow actions
upstream-intake.yml workflow contents
upstream-intake.yml workflow issues"
    for f in "$wd"/*.yml "$wd"/*.yaml; do
        [[ -f "$f" ]] || continue
        yq -o json '.' "$f" | jq -r --arg f "$(basename "$f")" --arg allowed "$allowed" '
          ($allowed | split("\n")) as $ok
          | (has("permissions")) as $top
          | ((if $top then [{where: "workflow", p: .permissions}] else [] end)
             + [.jobs | to_entries[] | select(.value | has("permissions")) | {where: .key, p: .value.permissions}]) as $all
          | ($all[] | .where as $w
             | if (.p | type) == "string" then (select(.p != "read-all") | "\($f) \($w): asks for \(.p)")
               else (.p | to_entries[] | select(.value == "write") | "\($f) \($w) \(.key)"
                     | . as $right | select($ok | index($right) == null) | "not on the list of write rights: \($right)") end),
            (select($top | not) | .jobs | to_entries[] | select(.value | has("permissions") | not)
             | "\($f) \(.key): no permissions are set")' \
          || echo "$(basename "$f"): the rights could not be read"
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
planted() { # name yq-expression expected-text [workflow file]
    local d="$DIR/$1" wf="${4:-release-pack.yml}"
    mkdir -p "$d"
    cp "$ROOT"/.github/workflows/* "$d/"
    if [[ ! -f "$d/release-pack.yml" ]]; then bad "W2 $1 (no release-pack.yml to plant in)"; return; fi
    yq -i "$2" "$d/$wf"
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

planted sign_extra_step '.jobs.sign.steps += [{"name": "More", "run": "true"}]' 'sign: the job differs'
planted sign_step_order '.jobs.sign.steps |= [.[0], .[1], .[2], .[3], .[5], .[4], .[6], .[7], .[8]]' 'sign: the job differs'
planted sign_env_source '(.jobs.sign.steps[] | select(.name == "Sign")).env.PACK_HASHES = "x"' 'sign: the job differs'
planted sign_step_if '(.jobs.sign.steps[] | select(.name == "Compare the hashes")).if = "false"' 'sign: the job differs'
planted publish_step_continues '(.jobs.publish.steps[] | select(.name == "Compare the hashes"))."continue-on-error" = true' 'publish: the job differs'
planted attest_pattern '(.jobs.sign.steps[] | select(.uses == "actions/attest*")).with."subject-path" = "*.tar.gz"' 'sign: the job differs'
planted unpinned_action '.jobs.check.steps += [{"uses": "actions/setup-node@v4"}]' 'is not pinned to a commit'
planted job_container '.jobs.check.container = "alpine"' 'check: container is set'
planted job_defaults '.jobs.check.defaults.run.shell = "sh"' 'check: defaults is set'
planted job_env '.jobs.check.env.BASH_ENV = "x"' 'check: env is set'
planted step_shell '.jobs.check.steps[-1].shell = "sh"' 'check: a step sets shell'
planted workflow_env '.env.BASH_ENV = "x"' 'workflow: env is set'
planted workflow_defaults '.defaults.run.shell = "sh"' 'workflow: defaults is set'
planted other_runner '.jobs.check."runs-on" = "self-hosted"' 'check: runs on another runner'
planted other_test_runner '.jobs.test.strategy.matrix.os = ["self-hosted"]' 'test: runs on another runner'
planted artifact_name '(.jobs.test.steps[] | select(.uses == "actions/download-artifact*")).with.name = "build"' 'artifact names differ'
planted ignored_hash '(.jobs.test.steps[] | select(.name == "Compare the hashes")).run += " || true"' 'a failed hash check is ignored'
planted chmod_first '(.jobs.check.steps) += [{"run": "wget -qO /tmp/t https://example.invalid/t\nchmod +x /tmp/t\necho \"0000000000000000000000000000000000000000000000000000000000000000  /tmp/t\" | sha256sum -c"}]' 'not checked before it is used'
planted intake_chmod_first '.jobs.intake.steps += [{"run": "wget -qO /tmp/t https://example.invalid/t\n/tmp/t\nsha256sum -c sums"}]' 'not checked before it is used' upstream-intake.yml
planted containers_allowed 'del(.jobs.build.steps[0].with."disable-sudo-and-containers")' 'containers are not disabled'
planted check_containers_allowed 'del(.jobs.check.steps[0].with."disable-sudo-and-containers")' 'check: sudo and containers are not disabled'
planted test_compare_continues '(.jobs.test.steps[] | select(.name == "Compare the hashes"))."continue-on-error" = true' 'test: the job differs'
planted try_removed 'del(.jobs.test.steps[] | select(.name == "Try the pack"))' 'test: the job differs'
planted try_ignored '(.jobs.test.steps[] | select(.name == "Try the pack")).run += " || true"' 'test: the job differs'
planted one_system '.jobs.test.strategy.matrix.os = ["ubuntu-latest"]' 'test: the job differs'
planted sign_without_test '.jobs.sign.needs = ["check"]' 'sign: the job differs'
planted test_unpack_skipped '(.jobs.test.steps[] | select(.name == "Unpack the archive")).if = "false"' 'test: the job differs'
planted unpack_ignored '(.jobs.test.steps[] | select(.name == "Unpack the archive")).run += " || true"' 'test: the job differs'
planted verify_ignored '(.jobs.test.steps[] | select(.name == "Compare the hashes")).run += "; true"' 'test: the job differs'
planted check_runs_build '.jobs.check.steps += [{"run": "bash scripts/build-testpack.sh"}]' 'check: the job differs'
planted build_set_e '(.jobs.build.steps[] | select(.name == "Install yq")).run |= "set +e\n" + .' 'exit on error is turned off'
planted intake_set_e '(.jobs.intake.steps[] | select(.name == "Install yq")).run |= "set +e\n" + .' 'exit on error is turned off' upstream-intake.yml
planted intake_tests_errexit '(.jobs.test.steps[] | select(.name == "Install yq")).run |= "set +o errexit\n" + .' 'exit on error is turned off' intake-tests.yml
new_workflow() { # name yaml expected-text [file name]
    local d="$DIR/$1"
    mkdir -p "$d"
    cp "$ROOT"/.github/workflows/* "$d/"
    printf '%s\n' "$2" > "$d/${4:-added.yml}"
    out="$(problems "$d")"
    if grep -qF -- "$3" <<<"$out"; then ok "W2 $1"; else bad "W2 $1 not reported" "$out"; fi
}
new_workflow new_signer '{"on": "push", "permissions": {"id-token": "write"}, "jobs": {"a": {"steps": []}}}' 'added.yml workflow id-token'
new_workflow new_job_writer '{"on": "push", "permissions": {}, "jobs": {"a": {"permissions": {"contents": "write"}, "steps": []}}}' 'added.yml a contents'
new_workflow new_write_all '{"on": "push", "permissions": "write-all", "jobs": {"a": {"steps": []}}}' 'added.yml workflow: asks for write-all'
new_workflow new_default_rights '{"on": "push", "jobs": {"a": {"steps": []}}}' 'added.yml a: no permissions are set'
new_workflow new_yaml_signer '{"on": "push", "permissions": {"id-token": "write"}, "jobs": {"a": {"steps": []}}}' 'added.yaml workflow id-token' added.yaml
new_workflow placeholder_twin '{"on": "workflow_dispatch", "permissions": {}, "jobs": {}}' 'build-pack.yaml is present' build-pack.yaml
new_workflow retired_name '{"on": "workflow_dispatch", "permissions": {}, "jobs": {}}' 'reattest-release.yml is still present' reattest-release.yml
new_workflow retired_yaml_name '{"on": "workflow_dispatch", "permissions": {}, "jobs": {}}' 'reattest-release.yaml is still present' reattest-release.yaml
planted plain_tar '(.jobs.test.steps[] | select(.name == "Unpack the archive")).run = "tar -C t -xzf a"' 'test: unpacks with tar directly'
planted placeholder_trigger '.on.push.tags = ["x-v*"]' 'build-pack.yml is not the empty placeholder' build-pack.yml
planted placeholder_rights '.permissions.contents = "write"' 'build-pack.yml is not the empty placeholder' build-pack.yml
planted placeholder_runs 'del(.jobs.retired.if)' 'build-pack.yml is not the empty placeholder' build-pack.yml
planted placeholder_hand_start '.on.workflow_dispatch = {}' 'build-pack.yml is not the empty placeholder' build-pack.yml
mkdir -p "$DIR/no_placeholder"
cp "$ROOT"/.github/workflows/release-pack.yml "$DIR/no_placeholder/"
if grep -qF 'build-pack.yml placeholder is missing' <<<"$(problems "$DIR/no_placeholder")"; then
    ok "W2 no_placeholder"
else
    bad "W2 no_placeholder not reported"
fi
d="$DIR/placeholder_broken_line"
mkdir -p "$d"
cp "$ROOT"/.github/workflows/* "$d/"
printf '%s\n' '--- [' >> "$d/build-pack.yml"
out="$(problems "$d" 2>/dev/null)"
if grep -qF 'build-pack.yml is not readable YAML' <<<"$out"; then
    ok "W2 placeholder_broken_line"
else
    bad "W2 placeholder_broken_line not reported" "$out"
fi
planted rules_break '.jobs.build.steps = "x"' 'release-pack.yml: the rules could not be evaluated'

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
