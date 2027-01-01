#!/usr/bin/env bash
# Scenario tests for build-bmad-skills.sh, the bmad 7.x direct-tree capture
# (aae-orc-hbghh). Self-contained: local fixture repos stand in for bmad and
# tea, no network. Run from anywhere:
#
#   bash scripts/test-build-bmad-skills.sh
#
# Needs git, jq, yq and python3 3.11 or newer.
set -uo pipefail

SD="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${SD}/.." && pwd)"
BUILD="${SD}/build-bmad-skills.sh"
CHECK="${SD}/check-support.sh"
REAL_REG="${ROOT}/registry/bmad-pack-support.yaml"
DIR="$(mktemp -d -t build-bmad-skills-test-XXXXXX)" || exit 1
trap 'rm -rf "$DIR"' EXIT
DIR="$(cd "${DIR}" && pwd -P)"

pass=0
fail=0
check_eq() { # name expected actual
    if [[ "$2" == "$3" ]]; then pass=$((pass + 1)); else
        fail=$((fail + 1)); echo "FAIL: $1: expected '$2', got '$3'"; fi
}
check() { # name needle haystack
    if grep -qF -- "$2" <<<"$3"; then pass=$((pass + 1)); else
        fail=$((fail + 1)); echo "FAIL: $1: '$2' not in output"; echo "$3" | sed 's/^/    /'; fi
}
exists() { [[ -e "$1" ]] && echo yes || echo no; }

commit_tag() { # repo tag
    (
        cd "$1" || exit 1
        git init -q -b main
        git -c core.autocrlf=false add -A
        git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m fixture
        git update-ref "refs/tags/$2" HEAD
    )
}

skill() { # repo relpath
    mkdir -p "$1/$2"
    printf -- '---\nname: %s\n---\nbody of %s\n' "$(basename "$2")" "$2" > "$1/$2/SKILL.md"
}
record() { # repo relpath code [member...]
    local repo="$1" rel="$2" code="$3" m list=""
    shift 3
    skill "${repo}" "${rel}"
    for m in "$@"; do list="${list}\"${m}\", "; done
    printf '[bmod]\ncode = "%s"\nskills = [%s]\n' "${code}" "${list}" > "${repo}/${rel}/bmod.toml"
}

# make_bmad <dir>: core-tools and method with member skills, a one-folder
# module (creative), and founder, which the register leaves out.
make_bmad() {
    local d="$1"
    mkdir -p "$d"
    printf 'MIT fixture licence, bmad\n' > "$d/LICENSE"
    record "$d" skills/core-tools/bmod-core-tools core-tools bmad bmad-review
    skill "$d" skills/core-tools/bmad
    skill "$d" skills/core-tools/bmad-review
    record "$d" skills/method/bmod-method method bmad-build
    skill "$d" skills/method/bmad-build
    mkdir -p "$d/skills/method/bmad-build/scripts"
    printf '#!/usr/bin/env python3\nprint("x")\n' > "$d/skills/method/bmad-build/scripts/run.py"
    chmod 755 "$d/skills/method/bmad-build/scripts/run.py"
    record "$d" skills/creative/bmad-creative-agent-director creative
    record "$d" skills/founder/bmad-founder-agent-advisor founder
}
make_tea() {
    local d="$1"
    mkdir -p "$d"
    printf 'MIT fixture licence, tea\n' > "$d/LICENSE"
    record "$d" skills/bmod-tea tea bmad-tea
    skill "$d" skills/bmad-tea
    mkdir -p "$d/skills/bmad-tea/references"
    printf 'tea reference\n' > "$d/skills/bmad-tea/references/notes.md"
}

# make_register <out> <bmad commit> <tea commit>
make_register() {
    cat > "$1" <<YAML
direct_tree:
  - version: "7.3.0"
    upstream_commit: "$2"
    content_root: skills
    modules: [core-tools, method, creative]
    external:
      - module: tea
        repo: https://github.com/bmad-code-org/bmad-method-test-architecture-enterprise.git
        tag: v5.0.0
        upstream_commit: "$3"
        content_root: skills
YAML
}

# build <case> <bmad fixture> <tea fixture> [register]: sets rc, log, OUT.
build() {
    local name="$1" b="$2" t="$3" reg="${4:-}"
    if [[ -z "${reg}" ]]; then
        reg="${DIR}/${name}.register.yaml"
        make_register "${reg}" "$(git -C "$b" rev-parse HEAD)" "$(git -C "$t" rev-parse HEAD)"
    fi
    OUT="${DIR}/${name}.out"
    log="$(PATH="${SHIMS}:${PATH}" BMAD_VERSION=7.3.0 BMAD_SRC="$b" TEA_SRC="$t" \
        BMAD_REGISTER="${reg}" OUT_DIR="${OUT}" bash "${BUILD}" 2>&1)"
    rc=$?
}
refused() { # name needle: the last build exited 1, said why, left no tarball
    check_eq "$1: exit code" "1" "${rc}"
    check "$1: message" "$2" "${log}"
    check_eq "$1: no tarball" "no" "$(exists "${OUT}/bmad-7.3.0-arcaven.tar.gz")"
}

# Recording shims: the build must not call any of these.
SHIMS="${DIR}/shims"
CALLS="${DIR}/forbidden-calls"
mkdir -p "${SHIMS}"
: > "${CALLS}"
for t in npm npx node uv uvx pip pip3 curl wget gh; do
    printf '#!/usr/bin/env bash\necho %s >> "%s"\nexit 97\n' "$t" "${CALLS}" > "${SHIMS}/$t"
    chmod 755 "${SHIMS}/$t"
done

# 1. The register carries a 7.3.0 direct-tree line.
out="$(bash "${CHECK}" bmad 7.3.0 direct-tree 2>&1)"
rc=$?
check_eq "T1a 7.3.0 is supported on the direct-tree line" "0" "${rc}"
check "T1b says which line" "direct-tree" "${out}"
line='.direct_tree[] | select(.version == "7.3.0")'
check_eq "T1c records the v7.3.0 commit, not the tag object" "8ab4695d53138a554fb473030fd11cfb47c6dafc" \
    "$(yq -r "${line} | .upstream_commit" "${REAL_REG}" 2>/dev/null)"
check_eq "T1d modules: founder, gds and wds left out" "core-tools,method,toolsmith,creative" \
    "$(yq -r "${line} | .modules | join(\",\")" "${REAL_REG}" 2>/dev/null)"
check_eq "T1e tea is pinned inside the pack" "tea v5.0.0 75dbf08cf60685582e0dfe598d56d40623754cd7" \
    "$(yq -r "${line} | .external[] | [.module, .tag, .upstream_commit] | join(\" \")" "${REAL_REG}" 2>/dev/null)"
check_eq "T1f 7.0.0 to 7.2.1 recorded as skipped" "7.0.0,7.0.1,7.1.0,7.2.0,7.2.1" \
    "$(yq -r "${line} | .skipped | join(\",\")" "${REAL_REG}" 2>/dev/null)"

check_eq "T1g a change to the register alone runs these tests" "yes" \
    "$(yq -r '.on.pull_request.paths[]' "${ROOT}/.github/workflows/intake-tests.yml" 2>/dev/null |
        grep -qxF 'registry/bmad-pack-support.yaml' && echo yes || echo no)"

# 2. A fixture build holds exactly the chosen skill folders.
B="${DIR}/bmad-ok"; make_bmad "$B"; commit_tag "$B" v7.3.0
T="${DIR}/tea-ok"; make_tea "$T"; commit_tag "$T" v5.0.0
build ok "$B" "$T"
check_eq "T2a build exits 0" "0" "${rc}"
[[ "${rc}" == "0" ]] || echo "${log}" | sed 's/^/    /'
TB="${OUT}/bmad-7.3.0-arcaven.tar.gz"
check_eq "T2b tarball exists" "yes" "$(exists "${TB}")"
X="${DIR}/x"; mkdir -p "$X"; tar -C "$X" -xzf "${TB}" 2>/dev/null
R="$X/bmad-7.3.0"
want="bmad bmad-build bmad-creative-agent-director bmad-review bmad-tea bmod-core-tools bmod-method bmod-tea "
check_eq "T2c skill folders" "${want}" "$(ls "$R/.claude/skills" 2>/dev/null | LC_ALL=C sort | tr '\n' ' ')"
# Every file of every chosen skill, not a sample: same names, same bytes.
for src in "$B"/skills/core-tools/* "$B"/skills/method/* "$B"/skills/creative/* "$T"/skills/*; do
    n="$(basename "${src}")"
    check_eq "T2d ${n} matches the tag, file for file" "same" \
        "$(diff -r "${src}" "$R/.claude/skills/${n}" >/dev/null 2>&1 && echo same || echo differs)"
done
check_eq "T2f exec bit survives" "yes" "$([[ -x "$R/.claude/skills/bmad-build/scripts/run.py" ]] && echo yes || echo no)"
check_eq "T2g both licence notices ship" "yes yes" "$(exists "$R/LICENSE") $(exists "$R/LICENSE.tea")"
check_eq "T2h pack.yaml names the version" "7.3.0" "$(yq -r .version "$R/pack.yaml" 2>/dev/null)"
check_eq "T2i pack.yaml declares no links into the store" "null null" \
    "$(yq -r '.distribute.runtime_links' "$R/pack.yaml" 2>/dev/null) $(yq -r '.distribute.custom_bridge' "$R/pack.yaml" 2>/dev/null)"
check_eq "T2j meta records the bmad commit" "$(git -C "$B" rev-parse HEAD)" \
    "$(yq -r '.upstream.commit_sha' "${OUT}/install.meta.yaml" 2>/dev/null)"
check_eq "T2k meta records the tea commit" "$(git -C "$T" rev-parse HEAD)" \
    "$(yq -r '.upstream.external[0].commit_sha' "${OUT}/install.meta.yaml" 2>/dev/null)"
check_eq "T2l the build says it is unsigned" "unsigned-local-build" \
    "$(yq -r '.signing.status' "${OUT}/install.meta.yaml" 2>/dev/null)"
check_eq "T2m file-manifest lists a captured file" "1" \
    "$(grep -c ',\.claude/skills/bmad-build/SKILL.md$' "${OUT}/file-manifest.csv" 2>/dev/null)"
check_eq "T2n no npm, node, uv, pip, curl, wget or gh call in a successful build" "0:" "${rc}:$(tr '\n' ' ' < "${CALLS}")"

# The release check job runs verify-artifact.sh on this build.
vout="$(bash "${SD}/verify-artifact.sh" "${OUT}" 2>&1)"
rc_v=$?
check_eq "T2p verify-artifact passes on a direct-tree bmad build" "0" "${rc_v}"
[[ "${rc_v}" == "0" ]] || echo "${vout}" | sed 's/^/    /'

# The notices take their modes from the tag, not from the caller's umask.
mode_of() { python3 -I -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$1" 2>/dev/null; }
umask_was="$(umask)"
umask 077
build tight "$B" "$T"
umask "${umask_was}"
XT="${DIR}/x-tight"; mkdir -p "${XT}"; tar -C "${XT}" -xpzf "${OUT}/bmad-7.3.0-arcaven.tar.gz" 2>/dev/null
check_eq "T2o both licence notices keep the tag's mode under umask 077" "644 644" \
    "$(mode_of "${XT}/bmad-7.3.0/LICENSE") $(mode_of "${XT}/bmad-7.3.0/LICENSE.tea")"

# An explicit empty external list means no external modules.
make_register "${DIR}/noext.yaml" "$(git -C "$B" rev-parse HEAD)" "$(git -C "$T" rev-parse HEAD)"
yq -i '.direct_tree[0].external = []' "${DIR}/noext.yaml"
build noext "$B" "$T" "${DIR}/noext.yaml"
check_eq "G3 external: [] is allowed" "0:0" \
    "${rc}:$(yq -r '.upstream.external | length' "${OUT}/install.meta.yaml" 2>/dev/null)"

# 3. Refusals. Each starts from the good fixtures with one thing wrong.
B3="${DIR}/bmad-missing"; make_bmad "$B3"
rm -r "${B3:?}/skills/core-tools/bmad-review"
commit_tag "$B3" v7.3.0
build missing "$B3" "$T"
refused "T3a a listed skill is missing" "bmad-review"

B4="${DIR}/bmad-extra"; make_bmad "$B4"; skill "$B4" skills/method/bmad-unlisted; commit_tag "$B4" v7.3.0
build extra "$B4" "$T"
refused "T3b an unlisted skill folder" "bmad-unlisted"

B5="${DIR}/bmad-nomod"; make_bmad "$B5"
rm -r "${B5:?}/skills/creative"
commit_tag "$B5" v7.3.0
build nomod "$B5" "$T"
refused "T3c a chosen module is missing" "creative"

B6="${DIR}/bmad-link"; make_bmad "$B6"
ln -s /etc/hosts "$B6/skills/method/bmad-build/hosts"
commit_tag "$B6" v7.3.0
build link "$B6" "$T"
refused "T3d a symlink in a skill folder" "symlink"

B7="${DIR}/bmad-eol"; make_bmad "$B7"
printf '*.md text eol=crlf\n' > "$B7/.gitattributes"
commit_tag "$B7" v7.3.0
build eol "$B7" "$T"
refused "T3e a checked-out file differs from the tag" "differs from the tag"

B8="${DIR}/bmad-dup"; make_bmad "$B8"
record "$B8" skills/creative/bmad-review creative
rm -r "${B8:?}/skills/creative/bmad-creative-agent-director"
commit_tag "$B8" v7.3.0
build dup "$B8" "$T"
refused "T3f two modules ship one skill name" "duplicate skill"

make_register "${DIR}/badpin.yaml" 0000000000000000000000000000000000000000 "$(git -C "$T" rev-parse HEAD)"
build badpin "$B" "$T" "${DIR}/badpin.yaml"
refused "T3g the bmad commit does not match the pin" "provenance mismatch"
make_register "${DIR}/badtea.yaml" "$(git -C "$B" rev-parse HEAD)" 0000000000000000000000000000000000000000
build badtea "$B" "$T" "${DIR}/badtea.yaml"
refused "T3h the tea commit does not match the pin" "provenance mismatch"

# The fixtures and their register are valid here, so only COSIGN can refuse.
make_register "${DIR}/sign.yaml" "$(git -C "$B" rev-parse HEAD)" "$(git -C "$T" rev-parse HEAD)"
COSIGN=1 build sign "$B" "$T" "${DIR}/sign.yaml"
refused "T3i a signing build is refused" "unsigned builds only"

# A checkout that alters a licence notice leaves every skill file unchanged.
B9="${DIR}/bmad-lic"; make_bmad "$B9"
printf 'LICENSE text eol=crlf\n' > "$B9/.gitattributes"
commit_tag "$B9" v7.3.0
build lic "$B9" "$T"
refused "T3k a checked-out LICENSE differs from the tag" "differs from the tag: LICENSE"
T9="${DIR}/tea-lic"; make_tea "$T9"
printf 'LICENSE text eol=crlf\n' > "$T9/.gitattributes"
commit_tag "$T9" v5.0.0
build tealic "$B" "$T9"
refused "T3l a checked-out tea LICENSE differs from the tag" "differs from the tag: LICENSE.tea"

# bad_register <case> <yq edit> <needle> <name>: a list the script would skip.
bad_register() {
    make_register "${DIR}/$1.yaml" "$(git -C "$B" rev-parse HEAD)" "$(git -C "$T" rev-parse HEAD)"
    yq -i "$2" "${DIR}/$1.yaml"
    build "$1" "$B" "$T" "${DIR}/$1.yaml"
    refused "$4" "$3"
}
bad_register mod-empty '.direct_tree[0].modules = []' \
    "has no modules list" "T3m an empty modules list"
bad_register mod-missing 'del(.direct_tree[0].modules)' \
    "has no modules list" "T3n a missing modules list"
bad_register mod-typo '.direct_tree[0].module = .direct_tree[0].modules | del(.direct_tree[0].modules)' \
    "has no modules list" "T3o a misspelled modules key"
bad_register ext-missing 'del(.direct_tree[0].external)' \
    "has no external list" "T3p a missing external key"

out="$(bash "${CHECK}" bmad 7.4.0 direct-tree 2>&1)"
rc=$?
check_eq "T3j an unlisted version is refused on the direct-tree line: exit code" "2" "${rc}"
check "T3j an unlisted version is refused on the direct-tree line: message" "direct-tree" "${out}"

# 4. Guards: these hold before and after this change.
bash "${CHECK}" bmad 7.3.0 >/dev/null 2>&1
check_eq "G1 the 6.x installer line still refuses 7.3.0" "2" "$?"
bash "${CHECK}" bmad 6.12.4 >/dev/null 2>&1
check_eq "G2 6.12.4 is still supported" "0" "$?"

# 5. The recorded party-mode patch: a project whose _bmad/scripts predates
# roster.py is told why the cast is missing. The resolver here is a stand-in
# written for these tests; nothing from upstream runs.
party="bmad-party-mode/scripts/resolve_party.py"

# make_party <dir> [moved]: make_bmad plus a party-mode skill. "moved" writes a
# resolver that no longer carries the lines the patch edits.
make_party() {
    local d="$1" call="scripts = _scripts_dir(project_root, skill_root)"
    [[ "${2:-}" == "moved" ]] && call="scripts = _scripts_dir(skill_root, project_root)"
    make_bmad "$d"
    record "$d" skills/core-tools/bmod-core-tools core-tools bmad bmad-review bmad-party-mode
    skill "$d" skills/core-tools/bmad-party-mode
    mkdir -p "$d/skills/core-tools/bmad-party-mode/scripts"
    cat > "$d/skills/core-tools/${party}" <<PY
import sys
from pathlib import Path


def _warn(message):
    sys.stderr.write(f"warning: {message}\\n")


def _run_json(cmd):
    return {"agents": {"old": {}}} if cmd[1].endswith("resolve_config.py") and Path(cmd[1]).is_file() else None


def _scripts_dir(project_root, skill_root):
    for candidate in (project_root / "_bmad" / "scripts", skill_root.parent / "bmad" / "scripts"):
        if candidate.is_dir():
            return candidate
    return project_root / "_bmad" / "scripts"


def load_roster(project_root, skill_root):
    ${call}
    data = _run_json(
        [sys.executable, str(scripts / "roster.py")]
    )
    if data is not None:
        return data
    data = _run_json(
        [sys.executable, str(scripts / "resolve_config.py")]
    )
    if data is None:
        return {}, {}, [], False, []
    return data.get("agents", {}) or {}, {}, [], True, []


for problem in load_roster(Path(sys.argv[1]).resolve(), Path(sys.argv[2]))[4]:
    print(f"problem: {problem}")
PY
}
sha_in() {
    if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'
    else shasum -a 256 "$1" | awk '{print $1}'; fi
}

B9="${DIR}/bmad-party"; make_party "$B9"; commit_tag "$B9" v7.3.0
build party "$B9" "$T"
check_eq "T5a the build with party mode exits 0" "0" "${rc}"
X9="${DIR}/x-party"; mkdir -p "${X9}"; tar -C "${X9}" -xzf "${OUT}/bmad-7.3.0-arcaven.tar.gz" 2>/dev/null
PS="${X9}/bmad-7.3.0/.claude/skills"
PF="${PS}/${party}"
meta="${OUT}/install.meta.yaml"
check_eq "T5b install.meta records the patched file and upstream's file and version" \
    ".claude/skills/${party}|skills/core-tools/${party}|7.3.0" \
    "$(yq -r '.patches[0] | [.file, .upstream_file, .upstream_version] | join("|")' "${meta}" 2>/dev/null)"
check "T5b2 the record says why" "roster.py" "$(yq -r '.patches[0].reason' "${meta}" 2>/dev/null)"
check_eq "T5c the record carries both digests, and the patched one is what ships" \
    "$(sha_in "$B9/skills/core-tools/${party}" 2>/dev/null) $(sha_in "${PF}" 2>/dev/null)" \
    "$(yq -r '.patches[0] | [.upstream_sha256, .patched_sha256] | join(" ")' "${meta}" 2>/dev/null)"
check_eq "T5d pack.yaml records the patch too" "party-mode-stale-scripts" \
    "$(yq -r '.patches[0].id' "${X9}/bmad-7.3.0/pack.yaml" 2>/dev/null)"

# run_party <project>: the built resolver's output, or a marker if it is absent
# or unpatched, so a "no warning" case cannot pass on an unpatched build.
run_party() {
    grep -q 'sideshow-packs patch party-mode-stale-scripts' "${PF}" 2>/dev/null || { echo "resolver not patched"; return; }
    python3 -I "${PF}" "$1" "${PS}/bmad-party-mode" 2>&1
}
P6="${DIR}/proj-6x"; mkdir -p "${P6}/_bmad/scripts"
out="$(run_party "${P6}")"
check "T5e scripts without roster.py: warns" "warning: " "${out}"
check "T5f the warning says what is missing" \
    "has no roster.py, so party mode could not read the installed skills: their guests and rooms are missing, and some agents may be too. Run bmad setup to refresh this project's scripts." "${out}"
# Rooms from customize.toml still work with old scripts, so these claims are false.
overclaim='no built-in rooms|no rooms|only|no installed cast'
check_eq "T5f2 the warning makes no claim that is false" "0" \
    "$(grep '^warning: ' <<<"${out}" | sed 's/^.* has no roster\.py/has no roster.py/' | grep -ciE "${overclaim}")"
reason="$(yq -r '.patches[0].reason' "${meta}" 2>/dev/null)"
check "T5f3 the recorded reason says what is missing" "guests and rooms" "${reason}"
check_eq "T5f4 the recorded reason makes no claim that is false" "0" "$(grep -ciE "${overclaim}" <<<"${reason}")"
check "T5g the warning says why" "roster.py" "${out}"
check "T5h the warning says what to run" "bmad setup" "${out}"
P7="${DIR}/proj-7"; mkdir -p "${P7}/_bmad/scripts"; : > "${P7}/_bmad/scripts/roster.py"
check_eq "T5i bmad 7 scripts: no warning" "" "$(run_party "${P7}")"
P0="${DIR}/proj-none"; mkdir -p "${P0}"
check_eq "T5j no _bmad/scripts: no warning" "" "$(run_party "${P0}")"
mkdir -p "${PS}/bmad/scripts"
check_eq "T5k no _bmad/scripts, a sibling copy without roster.py: no warning" "" "$(run_party "${P0}")"

# same_in_both <label> <project>: roster_problems carries the warning's text.
same_in_both() {
    local out warned returned
    out="$(run_party "$2")"
    warned="$(sed -n 's/^warning: //p' <<<"${out}")"
    returned="$(sed -n 's/^problem: //p' <<<"${out}")"
    check_eq "$1" "yes" "$([[ -n "${warned}" && "${warned}" == "${returned}" ]] && echo yes || echo no)"
}
same_in_both "T5s roster_problems returns the warning, old settings unreadable" "${P6}"
P6c="${DIR}/proj-6x-config"; mkdir -p "${P6c}/_bmad/scripts"; : > "${P6c}/_bmad/scripts/resolve_config.py"
same_in_both "T5s2 roster_problems returns the warning, old settings read" "${P6c}"

# A linked folder is told the same thing as a real one.
mkdir -p "${DIR}/elsewhere/scripts"
PL="${DIR}/proj-ln-scripts"; mkdir -p "${PL}/_bmad"; ln -s "${DIR}/elsewhere/scripts" "${PL}/_bmad/scripts"
PB="${DIR}/proj-ln-bmad"; mkdir -p "${PB}"; ln -s "${DIR}/elsewhere" "${PB}/_bmad"
# told <project>: the output with the project's own path taken out.
told() { local out; out="$(run_party "$1")"; echo "${out//"$(cd "$1" && pwd -P)"/PROJECT}"; }
real="$(told "${P6}")"
check_eq "T5t a linked folder gets the same warning as a real one" \
    "${real}|${real}" "$(told "${PL}")|$(told "${PB}")"

BM="${DIR}/bmad-moved"; make_party "$BM" moved; commit_tag "$BM" v7.3.0
build moved "$BM" "$T"
refused "T5l upstream lines moved: the build stops" "patch-party-stale-scripts"

BV="${DIR}/bmad-next"; make_party "$BV"; commit_tag "$BV" v7.4.0
make_register "${DIR}/next.yaml" "$(git -C "$BV" rev-parse HEAD)" "$(git -C "$T" rev-parse HEAD)"
yq -i '.direct_tree[0].version = "7.4.0"' "${DIR}/next.yaml"
OUT="${DIR}/next.out"
log="$(PATH="${SHIMS}:${PATH}" BMAD_VERSION=7.4.0 BMAD_SRC="$BV" TEA_SRC="$T" \
    BMAD_REGISTER="${DIR}/next.yaml" OUT_DIR="${OUT}" bash "${BUILD}" 2>&1)"
rc=$?
check_eq "T5m another version is refused: exit code" "1" "${rc}"
check "T5n the refusal names the version the patch is for" "7.3.0" "${log}"
check_eq "T5o no tarball for the other version" "no" "$(exists "${OUT}/bmad-7.4.0-arcaven.tar.gz")"

# The patch file itself names upstream's file and version, and says why.
header="$(python3 -I -c 'import ast,sys; print(ast.get_docstring(ast.parse(open(sys.argv[1]).read())) or "")' \
    "${SD}/patch-party-stale-scripts.py" 2>/dev/null)"
check "T5p the patch file names upstream's file" "skills/core-tools/${party}" "${header}"
check "T5q the patch file names upstream's version" "v7.3.0" "${header}"
check "T5r the patch file says why" "roster.py" "${header}"

build noparty "$B" "$T"
check "T5s a 7.3.0 tree with no party mode says the patch was not applied, and why" \
    "party-mode-stale-scripts not applied: no bmad-party-mode skill" "${log}"

echo "${pass} passed, ${fail} failed"
[[ "${fail}" -eq 0 ]]
