#!/usr/bin/env bash
# Scenario tests for check-pack.sh, the release check of a build against its
# pinned sources (aae-orc-jw8k8). Local fixture repos stand in for upstream; no
# network. The paths, modes and contents expected in an accepted pack are
# written out here by hand. Run from anywhere:
#
#   bash scripts/test-check-pack.sh
#
# Needs git, jq, yq and python3 3.11 or newer.
set -uo pipefail
export COPYFILE_DISABLE=1

SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="${SD}/check-pack.sh"
DIR="$(mktemp -d -t check-pack-test-XXXXXX)" || exit 1
trap 'rm -rf "$DIR"' EXIT
DIR="$(cd "${DIR}" && pwd -P)"

pass=0
fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL: $1"; [[ -n "${2:-}" ]] && sed 's/^/    /' <<<"$2" | tail -8; }
check_eq() { if [[ "$2" == "$3" ]]; then ok; else bad "$1: expected '$2', got '$3'"; fi; }
has() { if grep -qF -- "$2" <<<"$3"; then ok; else bad "$1: '$2' not in output" "$3"; fi; }

put() { mkdir -p "$(dirname "$1")" && printf '%s\n' "$2" > "$1"; } # file content
commit_tag() { # repo tag
    (
        cd "$1" || exit 1
        git init -q -b main
        git -c core.autocrlf=false add -A
        git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m fixture
        git update-ref "refs/tags/$2" HEAD
    )
}

# --- bmad fixtures --------------------------------------------------------
make_bmad() { # dir body-of-run.py
    put "$1/LICENSE" 'MIT bmad'
    put "$1/skills/core-tools/bmod-core-tools/SKILL.md" 'record'
    put "$1/skills/core-tools/bmad-run/SKILL.md" 'run skill'
    put "$1/skills/core-tools/bmad-run/scripts/run.py" "$2"
    chmod 755 "$1/skills/core-tools/bmad-run/scripts/run.py"
    # the party-mode patch step needs its upstream file
    put "$1/skills/core-tools/bmad-party-mode/SKILL.md" 'party'
    mkdir -p "$1/skills/core-tools/bmad-party-mode/scripts"
    python3 -I - "${SD}/patch-party-stale-scripts.py" "$1/skills/core-tools/bmad-party-mode/scripts/resolve_party.py" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("p", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
open(sys.argv[2], "w").write("".join(old for old, _ in mod.EDITS))
PY
    printf '[bmod]\ncode = "core-tools"\nskills = ["bmad-run", "bmad-party-mode"]\n' > "$1/skills/core-tools/bmod-core-tools/bmod.toml"
}
make_tea() {
    put "$1/LICENSE" 'MIT tea'
    put "$1/skills/bmod-tea/SKILL.md" 'record'
    printf '[bmod]\ncode = "tea"\nskills = []\n' > "$1/skills/bmod-tea/bmod.toml"
}
bmad_register() { # out bmad-commit tea-commit
    cat > "$1" <<YAML
direct_tree:
  - version: "7.3.0"
    upstream_commit: "$2"
    content_root: skills
    modules: [core-tools]
    external:
      - module: tea
        repo: https://github.com/bmad-code-org/bmad-method-test-architecture-enterprise.git
        tag: v5.0.0
        upstream_commit: "$3"
        content_root: skills
YAML
}

# --- vsdd-factory fixture -------------------------------------------------
VSDD_V=1.0.0-rc.25
make_vsdd() { # dir
    local p="$1/plugins/vsdd-factory" n
    put "$1/LICENSE" 'MIT vsdd'
    put "$p/.claude-plugin/plugin.json" "{\"name\":\"vsdd-factory\",\"version\":\"${VSDD_V}\"}"
    put "$p/skills/s/SKILL.md" 'skill'
    put "$p/agents/a.md" 'agent'
    for n in a b c d e; do put "$p/hooks/hooks.json.$n" '{}'; done
    put "$p/hooks/dispatcher/bin/x/dispatch" 'binary'
    chmod 755 "$p/hooks/dispatcher/bin/x/dispatch"
    put "$p/hook-plugins/h.wasm" 'wasm'
    put "$p/hooks-registry.toml" 'plugin = "hook-plugins/h.wasm"'
    put "$p/resolvers-registry.toml" '# none'
}
vsdd_register() { # out commit
    cat > "$1" <<YAML
validated:
  - min: ${VSDD_V}
    max: ${VSDD_V}
    upstream_commit: "$2"
unshape_units:
  materialize: [skills, agents]
  store_reference: [hooks, hook-plugins, hooks-registry.toml, resolvers-registry.toml]
  exclude: [.claude-plugin]
  build_added: [LICENSE, pack.yaml]
YAML
}

B="${DIR}/bmad"; make_bmad "$B" 'print("run")'; commit_tag "$B" v7.3.0
T="${DIR}/tea"; make_tea "$T"; commit_tag "$T" v5.0.0
V="${DIR}/vsdd"; make_vsdd "$V"; commit_tag "$V" "v${VSDD_V}"
bmad_register "${DIR}/bmad.yaml" "$(git -C "$B" rev-parse HEAD)" "$(git -C "$T" rev-parse HEAD)"
vsdd_register "${DIR}/vsdd.yaml" "$(git -C "$V" rev-parse HEAD)"

build_bmad() { # out bmad-src register
    BMAD_VERSION=7.3.0 BMAD_SRC="$2" TEA_SRC="$T" BMAD_REGISTER="$3" OUT_DIR="$1" \
        bash "${SD}/build-bmad-skills.sh" > "$1.log" 2>&1 || bad "fixture build bmad" "$(cat "$1.log")"
}
build_vsdd() { # out
    VSDD_VERSION="${VSDD_V}" VSDD_SRC="$V" VSDD_REGISTER="${DIR}/vsdd.yaml" \
        EXPECTED_UPSTREAM_SHA="$(git -C "$V" rev-parse HEAD)" OUT_DIR="$1" \
        bash "${SD}/build-vsdd-factory.sh" > "$1.log" 2>&1 || bad "fixture build vsdd" "$(cat "$1.log")"
}
mkdir -p "${DIR}/good-bmad" "${DIR}/good-vsdd"
build_bmad "${DIR}/good-bmad" "$B" "${DIR}/bmad.yaml"
build_vsdd "${DIR}/good-vsdd"

# --- wardrobe fixture -----------------------------------------------------
# its pack.sh notes each run in $WARDROBE_PACK_MARKER, so a case can show that
# no code from the fixture ran
WD_V=1.0.0
make_wardrobe() { # dir body-of-role
    put "$1/pack.yaml" "$(printf 'schema_version: 1\nname: wardrobe\nversion: %s' "${WD_V}")"
    put "$1/company/company.toml" 'name = "wardrobe"'
    put "$1/company/roles/builder.yaml" "$2"
    put "$1/contents/index.yaml" 'index: []'
    put "$1/contents/roles/architect.yaml" 'role: architect'
    put "$1/scripts/lib.sh" '# helpers'
    cat > "$1/scripts/pack.sh" <<'PACK'
#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out="${1:?usage: pack.sh <out-dir>}"
if [[ -n "${WARDROBE_PACK_MARKER:-}" ]]; then echo ran >> "${WARDROBE_PACK_MARKER}"; fi
mkdir -p "$out"
cp -R "$here/contents" "$out/contents"
cp -R "$here/scripts" "$out/scripts"
cp -R "$here/company/roles" "$out/roles"
cp "$here/pack.yaml" "$out/pack.yaml"
{ cat "$here/company/company.toml"; printf 'version = "%s"\n' "$(yq -r '.version' "$here/pack.yaml")"; } > "$out/company.toml"
PACK
    chmod 755 "$1/scripts/pack.sh"
}
wardrobe_register() { # out commit
    cat > "$1" <<YAML
validated:
  - min: "${WD_V}"
    max: "${WD_V}"
    upstream_commit: "$2"
YAML
}
WD="${DIR}/wardrobe"; make_wardrobe "$WD" 'role: builder'; commit_tag "$WD" "wardrobe-v${WD_V}"
wardrobe_register "${DIR}/wardrobe.yaml" "$(git -C "$WD" rev-parse HEAD)"
build_wardrobe() { # out src
    WARDROBE_VERSION="${WD_V}" WARDROBE_SRC="$2" WARDROBE_REGISTER="${DIR}/wardrobe.yaml" COSIGN=0 OUT_DIR="$1" \
        bash "${SD}/build-wardrobe.sh" > "$1.log" 2>&1 || bad "fixture build wardrobe" "$(cat "$1.log")"
}
mkdir -p "${DIR}/good-wardrobe"
build_wardrobe "${DIR}/good-wardrobe" "$WD"

run_check() { # pack version build-dir out-dir: sets rc and log
    # WD_SRC and WD_REG override the wardrobe source and register; an empty
    # WD_REG leaves the committed register in place
    log="$(PACK="$1" VERSION="$2" BMAD_SRC="$B" TEA_SRC="$T" BMAD_REGISTER="${BMAD_REG:-${DIR}/bmad.yaml}" \
        VSDD_SRC="$V" VSDD_REGISTER="${VSDD_REG:-${DIR}/vsdd.yaml}" \
        WARDROBE_SRC="${WD_SRC:-$WD}" WARDROBE_REGISTER="${WD_REG-${DIR}/wardrobe.yaml}" \
        WARDROBE_PACK_MARKER="${WD_MARK:-}" \
        bash "${CHECK}" "$3" "$4" 2>&1)"
    rc=$?
}

# listing <archive>: "<mode> <path> <first line of content>" per file, top folder removed
listing() {
    python3 -I - "$1" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1]) as t:
    for m in sorted(t.getmembers(), key=lambda m: m.name):
        if m.isdir():
            continue
        name = m.name.split("/", 1)[1]
        first = t.extractfile(m).read().split(b"\n")[0].decode()
        if name in ("file-manifest.csv", "exec-manifest.txt") or name.endswith("resolve_party.py"):
            first = "-"
        print("%o %s %s" % (m.mode & 0o777, name, first))
PY
}

echo "=== A: an unaltered bmad pack is accepted ==="
run_check bmad 7.3.0 "${DIR}/good-bmad" "${DIR}/ck-bmad"
check_eq "A1 bmad accepted" 0 "${rc}"
[[ "${rc}" == 0 ]] || bad "A1 output" "${log}"
want='644 .claude/skills/bmad-party-mode/SKILL.md party
644 .claude/skills/bmad-party-mode/scripts/resolve_party.py -
644 .claude/skills/bmad-run/SKILL.md run skill
755 .claude/skills/bmad-run/scripts/run.py print("run")
644 .claude/skills/bmod-core-tools/SKILL.md record
644 .claude/skills/bmod-core-tools/bmod.toml [bmod]
644 .claude/skills/bmod-tea/SKILL.md record
644 .claude/skills/bmod-tea/bmod.toml [bmod]
644 LICENSE MIT bmad
644 LICENSE.tea MIT tea
644 exec-manifest.txt -
644 file-manifest.csv -
644 pack.yaml # pack.yaml: consumed by sideshow.'
check_eq "A2 bmad accepted pack holds the hand-written list" "${want}" \
    "$(listing "${DIR}/ck-bmad/bmad-7.3.0-arcaven.tar.gz" 2>/dev/null)"
check_eq "A3 the written meta records the pinned commit" "$(git -C "$B" rev-parse HEAD)" \
    "$(jq -r '.upstream.commit_sha' "${DIR}/ck-bmad/install.meta.json" 2>/dev/null)"

# signed_status <out-dir>: the signing status in both forms of the written meta
signed_status() {
    printf '%s %s' "$(jq -r '.signing.status' "$1/install.meta.json" 2>/dev/null)" \
        "$(yq -r '.signing.status' "$1/install.meta.yaml" 2>/dev/null)"
}
says='see-signature-bundle see-signature-bundle'
check_eq "A4 the written meta points at the signature bundle" "$says" "$(signed_status "${DIR}/ck-bmad")"
n=0
for damage in 'not json {' '{"signing": "signed"}' '{"signing": {"status": "signed"}}' ''; do
    n=$((n + 1))
    d="${DIR}/meta-$n"; mkdir -p "$d"; cp "${DIR}/good-bmad/"* "$d/"
    printf '%s\n' "$damage" > "$d/install.meta.json"
    printf '%s\n' "$damage" > "$d/install.meta.yaml"
    run_check bmad 7.3.0 "$d" "${DIR}/ck-meta-$n"
    check_eq "A5.$n damaged build meta: accepted" 0 "${rc}"
    check_eq "A5.$n damaged build meta: not carried over" "$says" "$(signed_status "${DIR}/ck-meta-$n")"
done

mkdir -p "${DIR}/good-testpack"
VERSION=0.0.1 OUT_DIR="${DIR}/good-testpack" bash "${SD}/build-testpack.sh" > /dev/null 2>&1
run_check testpack 0.0.1 "${DIR}/good-testpack" "${DIR}/ck-testpack"
check_eq "A6 testpack: the written meta points at the signature bundle" "$says" "$(signed_status "${DIR}/ck-testpack")"

echo "=== B: an unaltered vsdd-factory pack is accepted ==="
run_check vsdd-factory "${VSDD_V}" "${DIR}/good-vsdd" "${DIR}/ck-vsdd"
check_eq "B1 vsdd accepted" 0 "${rc}"
[[ "${rc}" == 0 ]] || bad "B1 output" "${log}"
dash=$'\xe2\x80\x94' # the generated pack.yaml holds this character
want='644 .claude-plugin/plugin.json {"name":"vsdd-factory","version":"1.0.0-rc.25"}
644 LICENSE MIT vsdd
644 agents/a.md agent
644 exec-manifest.txt -
644 file-manifest.csv -
644 hook-plugins/h.wasm wasm
644 hooks-registry.toml plugin = "hook-plugins/h.wasm"
755 hooks/dispatcher/bin/x/dispatch binary
644 hooks/hooks.json.a {}
644 hooks/hooks.json.b {}
644 hooks/hooks.json.c {}
644 hooks/hooks.json.d {}
644 hooks/hooks.json.e {}
644 pack.yaml # pack.yaml '"${dash}"' consumed by sideshow to apply the consumer contract.
644 resolvers-registry.toml # none
644 skills/s/SKILL.md skill'
check_eq "B2 vsdd accepted pack holds the hand-written list" "${want}" \
    "$(listing "${DIR}/ck-vsdd/vsdd-factory-${VSDD_V}-arcaven.tar.gz" 2>/dev/null)"
check_eq "B3 the written meta points at the signature bundle" "$says" "$(signed_status "${DIR}/ck-vsdd")"

# --- nine altered builds ---------------------------------------------------
# altered <case> <shell run inside the unpacked pack folder>: sets out, rc, log
altered() {
    local d="${DIR}/alt-$1" tree="${DIR}/tree-$1" top=bmad-7.3.0
    mkdir -p "$d" "$tree"
    cp "${DIR}/good-bmad/"* "$d/"
    tar -C "$tree" -xpzf "$d/${top}-arcaven.tar.gz"
    (cd "$tree/$top" && eval "$2")
    tar -C "$tree" -czf "$d/${top}-arcaven.tar.gz" "$top"
    out="${DIR}/ck-$1"
    run_check bmad 7.3.0 "$d" "$out"
}
refused() { # name needle: the last check said why and left no archive
    check_eq "$1: exit code" 1 "${rc}"
    has "$1: message" "$2" "${log}"
    check_eq "$1: no archive written" "" "$(ls "${out}" 2>/dev/null)"
}
S=.claude/skills/bmad-run
altered byte "printf 'Run skill\n' > $S/SKILL.md"
refused "F1 a changed byte" "content differs: $S/SKILL.md"
altered extra "printf 'x\n' > $S/extra.md"
refused "F2 an extra file" "not expected: $S/extra.md"
altered missing "rm LICENSE.tea"
refused "F3 a missing file" "missing: LICENSE.tea"
altered moved "mv $S/SKILL.md $S/SKILL2.md"
refused "F4 right bytes at the wrong path" "not expected: $S/SKILL2.md"
altered link "rm LICENSE.tea && ln -s LICENSE LICENSE.tea"
refused "F5 a link" "not a plain file or folder"
altered mode "chmod 644 $S/scripts/run.py"
refused "F6 a changed mode" "mode differs: $S/scripts/run.py"
altered generated "printf 'extra: 1\n' >> pack.yaml"
refused "F7 an edited generated file" "content differs: pack.yaml"
altered python "printf 'print(\"Run\")\n' > $S/scripts/run.py"
refused "F9 a changed byte in a packaged Python file" "content differs: $S/scripts/run.py"

# F8: built from another upstream commit than the register pins
W="${DIR}/bmad-other"; make_bmad "$W" 'print("other")'; commit_tag "$W" v7.3.0
bmad_register "${DIR}/other.yaml" "$(git -C "$W" rev-parse HEAD)" "$(git -C "$T" rev-parse HEAD)"
mkdir -p "${DIR}/other"
build_bmad "${DIR}/other" "$W" "${DIR}/other.yaml"
out="${DIR}/ck-other"
run_check bmad 7.3.0 "${DIR}/other" "$out"
refused "F8 a wrong upstream commit" "content differs: $S/scripts/run.py"

echo "=== G: nothing the build wrote beside the archive is passed on ==="
mkdir -p "${DIR}/side"; cp "${DIR}/good-bmad/"* "${DIR}/side/"
jq '.upstream.commit_sha = "planted"' "${DIR}/good-bmad/install.meta.json" > "${DIR}/side/install.meta.json"
echo 'planted: true' >> "${DIR}/side/install.meta.yaml"
echo '0000,1,planted' >> "${DIR}/side/file-manifest.csv"
echo 'planted' >> "${DIR}/side/exec-manifest.txt"
run_check bmad 7.3.0 "${DIR}/side" "${DIR}/ck-side"
check_eq "G1 exit code" 0 "${rc}"
check_eq "G2 no planted text in what is passed on" "" "$(grep -l planted "${DIR}/ck-side/"*.json "${DIR}/ck-side/"*.yaml "${DIR}/ck-side/"*.csv "${DIR}/ck-side/"*.txt 2>/dev/null)"
check_eq "G3 the meta is there" yes "$([[ -s "${DIR}/ck-side/install.meta.json" ]] && echo yes || echo no)"

echo "=== H: a commit other than the expected one, and a file beside the pack folder ==="
out="${DIR}/ck-sha"
log="$(EXPECTED_SHA=0000000000000000000000000000000000000000 PACK=bmad VERSION=7.3.0 BMAD_SRC="$B" TEA_SRC="$T" \
    BMAD_REGISTER="${DIR}/bmad.yaml" bash "${CHECK}" "${DIR}/good-bmad" "$out" 2>&1)"
rc=$?
refused "H1 another commit than expected" "expected 0000000000000000000000000000000000000000"
mkdir -p "${DIR}/alt-beside" "${DIR}/tree-beside"; cp "${DIR}/good-bmad/"* "${DIR}/alt-beside/"
tar -C "${DIR}/tree-beside" -xpzf "${DIR}/good-bmad/bmad-7.3.0-arcaven.tar.gz"
echo x > "${DIR}/tree-beside/outside.txt"
tar -C "${DIR}/tree-beside" -czf "${DIR}/alt-beside/bmad-7.3.0-arcaven.tar.gz" bmad-7.3.0 outside.txt
out="${DIR}/ck-beside"; run_check bmad 7.3.0 "${DIR}/alt-beside" "$out"
refused "H2 a file outside the pack folder" "not expected: outside.txt"

echo "=== N: what has no pinned source is not accepted ==="
yq 'del(.direct_tree[0].upstream_commit)' "${DIR}/bmad.yaml" > "${DIR}/nopin.yaml"
out="${DIR}/ck-nopin"; BMAD_REG="${DIR}/nopin.yaml" run_check bmad 7.3.0 "${DIR}/good-bmad" "$out"
refused "N1 bmad with no pinned commit" "no upstream_commit"
yq 'del(.validated[0].upstream_commit)' "${DIR}/vsdd.yaml" > "${DIR}/vnopin.yaml"
out="${DIR}/ck-vnopin"; VSDD_REG="${DIR}/vnopin.yaml" run_check vsdd-factory "${VSDD_V}" "${DIR}/good-vsdd" "$out"
refused "N2 vsdd-factory with no pinned commit" "no pinned commit"
# the version the source has a tag for, so the packer would run if let through
out="${DIR}/ck-wd-committed"; WD_REG="" WD_MARK="${DIR}/mark-committed" \
    run_check wardrobe "${WD_V}" "${DIR}/good-wardrobe" "$out"
refused "N3 wardrobe, which the committed register does not pin" "no pinned commit"
check_eq "N3 no code from the source ran" "" "$(cat "${DIR}/mark-committed" 2>/dev/null)"

# the build itself starts only from a pinned commit, whatever the caller passes
mkdir -p "${DIR}/nobuild"
log="$(VSDD_VERSION="${VSDD_V}" VSDD_SRC="$V" VSDD_REGISTER="${DIR}/vnopin.yaml" \
    EXPECTED_UPSTREAM_SHA="$(git -C "$V" rev-parse HEAD)" OUT_DIR="${DIR}/nobuild" \
    bash "${SD}/build-vsdd-factory.sh" 2>&1)"
rc=$?
check_eq "N4 vsdd-factory build with no pinned commit: exit code" 1 "${rc}"
has "N4 message" "no pinned commit" "${log}"
check_eq "N4 no archive" "" "$(ls "${DIR}/nobuild" 2>/dev/null | grep tar)"

# a commit passed in has to be the pinned one
log="$(VSDD_VERSION="${VSDD_V}" VSDD_SRC="$V" VSDD_REGISTER="${DIR}/vsdd.yaml" \
    EXPECTED_UPSTREAM_SHA=0000000000000000000000000000000000000000 OUT_DIR="${DIR}/nobuild" \
    bash "${SD}/build-vsdd-factory.sh" 2>&1)"
rc=$?
check_eq "N5 another commit passed in: exit code" 1 "${rc}"
has "N5 message" "the register pins" "${log}"

echo "=== I: the build's file is one archive with nothing after it ==="
# tail_case <case> <name> <shell that changes $a, the build's archive>
tail_case() {
    local d="${DIR}/tail-$1" a
    mkdir -p "$d"
    cp "${DIR}/good-bmad/"* "$d/"
    a="$d/bmad-7.3.0-arcaven.tar.gz"
    eval "$3"
    out="${DIR}/ck-tail-$1"
    run_check bmad 7.3.0 "$d" "$out"
    check_eq "$2: exit code" 1 "${rc}"
    check_eq "$2: no archive written" "" "$(ls "${out}" 2>/dev/null)"
}
tail_case raw "I1 bytes after the gzip stream" 'printf "more" >> "$a"'
tail_case stream "I2 bytes after the last entry" \
    '{ gzip -dc "$a"; printf "more"; } > "$a.tar" && gzip -c "$a.tar" > "$a"'
tail_case second "I3 a second archive" 'cp "$a" "$a.copy" && cat "$a.copy" >> "$a"'

echo "=== J: the archive passed on is the one made by the check ==="
mkdir -p "${DIR}/touched" "${DIR}/tree-touched"; cp "${DIR}/good-bmad/"* "${DIR}/touched/"
tar -C "${DIR}/tree-touched" -xpzf "${DIR}/good-bmad/bmad-7.3.0-arcaven.tar.gz"
touch -t 200001010000 "${DIR}/tree-touched/bmad-7.3.0/LICENSE"
tar -C "${DIR}/tree-touched" -czf "${DIR}/touched/bmad-7.3.0-arcaven.tar.gz" bmad-7.3.0
run_check bmad 7.3.0 "${DIR}/touched" "${DIR}/ck-touched"
check_eq "J1 exit code" 0 "${rc}"
sum() { python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1" 2>/dev/null; }
passed="$(sum "${DIR}/ck-touched/bmad-7.3.0-arcaven.tar.gz")"
check_eq "J2 the meta names the passed archive" "$(jq -r '.artifact.tarball_sha256' "${DIR}/ck-touched/install.meta.json" 2>/dev/null)" "${passed}"
check_eq "J3 it is not the build's archive" different \
    "$([[ "${passed}" != "$(sum "${DIR}/touched/bmad-7.3.0-arcaven.tar.gz")" ]] && echo different || echo same)"

echo "=== K: a name from the build's archive cannot start a log line ==="
altered newline "printf 'x\n' > \$'$S/a\\n[check-pack] forged'"
check_eq "K1 exit code" 1 "${rc}"
check_eq "K2 no line starts with the name's second half" "" "$(grep '^\[check-pack\] forged' <<<"${log}")"

echo "=== L: the register names one full commit for a version ==="
pin_case() { # name register-file needle
    local d="${DIR}/pin-${pass}-${fail}"
    mkdir -p "$d"
    log="$(VSDD_VERSION="${VSDD_V}" VSDD_SRC="$V" VSDD_REGISTER="$2" OUT_DIR="$d" \
        bash "${SD}/build-vsdd-factory.sh" 2>&1)"
    rc=$?
    check_eq "$1: exit code" 1 "${rc}"
    has "$1: message" "$3" "${log}"
    check_eq "$1: no clone" "" "$(grep 'tag commit' <<<"${log}")"
}
yq '.validated += [.validated[0]]' "${DIR}/vsdd.yaml" > "${DIR}/vtwice.yaml"
pin_case "L1 two brackets for one version" "${DIR}/vtwice.yaml" "more than one"
yq '.validated[0].upstream_commit = "abc1234"' "${DIR}/vsdd.yaml" > "${DIR}/vshort.yaml"
pin_case "L2 a short commit" "${DIR}/vshort.yaml" "not a full commit"
bmad_pin_case() { # name register-file needle
    local d="${DIR}/bpin-${pass}-${fail}"
    mkdir -p "$d"
    log="$(BMAD_VERSION=7.3.0 BMAD_SRC="$B" TEA_SRC="$T" BMAD_REGISTER="$2" OUT_DIR="$d" \
        bash "${SD}/build-bmad-skills.sh" 2>&1)"
    rc=$?
    check_eq "$1: exit code" 1 "${rc}"
    has "$1: message" "$3" "${log}"
}
yq '.direct_tree += [.direct_tree[0]]' "${DIR}/bmad.yaml" > "${DIR}/btwice.yaml"
bmad_pin_case "L3 two bmad lines for one version" "${DIR}/btwice.yaml" "more than one"
yq '.direct_tree[0].upstream_commit = "abc1234"' "${DIR}/bmad.yaml" > "${DIR}/bshort.yaml"
bmad_pin_case "L4 a short bmad commit" "${DIR}/bshort.yaml" "not a full commit"
yq '.direct_tree[0].external[0].upstream_commit = "abc1234"' "${DIR}/bmad.yaml" > "${DIR}/tshort.yaml"
bmad_pin_case "L5 a short external commit" "${DIR}/tshort.yaml" "not a full commit"

echo "=== W: wardrobe is checked only at the commit the register pins ==="
out="${DIR}/ck-wd"; WD_MARK="${DIR}/mark-good" run_check wardrobe "${WD_V}" "${DIR}/good-wardrobe" "$out"
check_eq "W1 wardrobe accepted" 0 "${rc}"
[[ "${rc}" == 0 ]] || bad "W1 output" "${log}"
check_eq "W1 the marker shows the packer ran" ran "$(sort -u "${DIR}/mark-good" 2>/dev/null)"
want='644 company.toml name = "wardrobe"
644 contents/index.yaml index: []
644 contents/roles/architect.yaml role: architect
644 exec-manifest.txt -
644 file-manifest.csv -
644 pack.yaml schema_version: 1
644 roles/builder.yaml role: builder
644 scripts/lib.sh # helpers
755 scripts/pack.sh #!/usr/bin/env bash'
check_eq "W2 wardrobe accepted pack holds the hand-written list" "${want}" \
    "$(listing "${out}/wardrobe-${WD_V}-arcaven.tar.gz" 2>/dev/null)"
check_eq "W3 the written meta records the pinned commit" "$(git -C "$WD" rev-parse HEAD)" \
    "$(jq -r '.upstream.commit_sha' "${out}/install.meta.json" 2>/dev/null)"
check_eq "W3 the written meta points at the signature bundle" "$says" "$(signed_status "${out}")"

# wd_refused <name> <register> <needle>: refused, and nothing from the source ran
wd_refused() {
    local mark="${DIR}/mark-${pass}-${fail}"
    out="${DIR}/ck-wd-${pass}-${fail}"
    WD_REG="$2" WD_MARK="${mark}" run_check wardrobe "${WD_V}" "${DIR}/good-wardrobe" "$out"
    refused "$1" "$3"
    check_eq "$1: no code from the source ran" "" "$(cat "${mark}" 2>/dev/null)"
}
printf 'validated: []\n' > "${DIR}/wempty.yaml"
wd_refused "W4 an empty register" "${DIR}/wempty.yaml" "no pinned commit"
yq '.validated += [.validated[0]]' "${DIR}/wardrobe.yaml" > "${DIR}/wtwice.yaml"
wd_refused "W5 two entries for one version" "${DIR}/wtwice.yaml" "more than one"
yq '.validated[0].upstream_commit = "abc1234"' "${DIR}/wardrobe.yaml" > "${DIR}/wshort.yaml"
wd_refused "W6 a short commit" "${DIR}/wshort.yaml" "not a full commit"
wardrobe_register "${DIR}/wother.yaml" 0000000000000000000000000000000000000000
wd_refused "W7 a tag that is not at the pinned commit" "${DIR}/wother.yaml" "provenance mismatch"

# refused on the register alone, before anything is fetched
unfetched() { # name register needle
    wd_refused "$1" "$2" "$3"
    check_eq "$1: nothing fetched" "" "$(grep -F '[build-wardrobe]' <<<"${log}")"
}
yq '.validated[0].min = "0.0.1"' "${DIR}/wardrobe.yaml" > "${DIR}/wrange.yaml"
unfetched "W9 a range that covers the version" "${DIR}/wrange.yaml" "no pinned commit"
{ echo 'validated: []'; sed 's/^/# /' "${DIR}/wardrobe.yaml"; } > "${DIR}/wcomment.yaml"
unfetched "W10 a commented entry" "${DIR}/wcomment.yaml" "no pinned commit"
wardrobe_register "${DIR}/wupper.yaml" "$(git -C "$WD" rev-parse HEAD | tr a-f A-F)"
unfetched "W11 an upper-case commit" "${DIR}/wupper.yaml" "not a full commit"
wardrobe_register "${DIR}/wnothex.yaml" "$(printf 'g%.0s' {1..40})"
unfetched "W12 forty characters that are not hex" "${DIR}/wnothex.yaml" "not a full commit"
unfetched "W13 a register that cannot be read" "${DIR}/absent.yaml" "cannot read the register"
for v in '*' '0.3.0"' '0.3.0+1'; do
    out="${DIR}/ck-wd-v-${pass}-${fail}"
    run_check wardrobe "$v" "${DIR}/good-wardrobe" "$out"
    refused "W14 version $v" "not a version"
done
out="${DIR}/ck-wd-inherited"
EXPECTED_UPSTREAM_SHA=0000000000000000000000000000000000000000 run_check wardrobe "${WD_V}" "${DIR}/good-wardrobe" "$out"
check_eq "W15 the register's pin replaces an inherited one" 0 "${rc}"

# from_source <name> <repo> <needle>: pinned at the repo's HEAD and refused
from_source() {
    wardrobe_register "${DIR}/src.yaml" "$(git -C "$2" rev-parse HEAD)"
    WD_SRC="$2" wd_refused "$1" "${DIR}/src.yaml" "$3"
}
mkdir -p "${DIR}/outside/scripts"
printf '#!/usr/bin/env bash\necho ran >> "${WARDROBE_PACK_MARKER}"\n' > "${DIR}/outside/scripts/pack.sh"
chmod 755 "${DIR}/outside/scripts/pack.sh"
L="${DIR}/wd-link"; make_wardrobe "$L" 'role: builder'
ln -sf "${DIR}/outside/scripts/pack.sh" "$L/scripts/pack.sh"; commit_tag "$L" "wardrobe-v${WD_V}"
from_source "W16 a packer that is a link" "$L" "not a regular file"
L="${DIR}/wd-linkdir"; make_wardrobe "$L" 'role: builder'
mv "$L/scripts" "${DIR}/wd-linkdir-scripts"; ln -s "${DIR}/outside/scripts" "$L/scripts"
commit_tag "$L" "wardrobe-v${WD_V}"
from_source "W17 a packer in a folder that is a link" "$L" "not a regular file"
L="${DIR}/wd-branch"; make_wardrobe "$L" 'role: builder'; commit_tag "$L" other
git -C "$L" branch "wardrobe-v${WD_V}"
from_source "W18 a branch where the tag should be" "$L" "cannot fetch tag"
L="${DIR}/wd-both"; make_wardrobe "$L" 'role: builder'; commit_tag "$L" "wardrobe-v${WD_V}"
git -C "$L" checkout -q -b "wardrobe-v${WD_V}"
git -C "$L" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m branch
from_source "W19 a branch and a tag of one name, pinned at the branch" "$L" "provenance mismatch"

d="${DIR}/alt-wd"; tree="${DIR}/tree-wd"; mkdir -p "$d" "$tree"; cp "${DIR}/good-wardrobe/"* "$d/"
tar -C "$tree" -xpzf "$d/wardrobe-${WD_V}-arcaven.tar.gz"
printf 'role: Builder\n' > "$tree/wardrobe-${WD_V}/roles/builder.yaml"
tar -C "$tree" -czf "$d/wardrobe-${WD_V}-arcaven.tar.gz" "wardrobe-${WD_V}"
out="${DIR}/ck-wd-alt"; run_check wardrobe "${WD_V}" "$d" "$out"
refused "W8 a changed byte in a wardrobe build" "content differs: roles/builder.yaml"

echo
echo "passed=$pass failed=$fail"
[[ "$fail" == 0 ]]
