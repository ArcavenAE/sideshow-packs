#!/usr/bin/env bash
# build-bmad-skills.sh: capture a bmad 7.x release as a sideshow pack.
#
# bmad 7 ships plain skill folders, so capture is a clone at the release tag
# and a copy of each skill folder into .claude/skills/. No installer, npm or
# uv runs, and nothing from the upstream trees is executed. The 6.x path stays
# in build-bmad.sh.
#
# release-pack.yml runs this in its build job. Nothing it builds is signed or
# published yet: signing is limited to the test pack and publishing is not open
# (aae-orc-hbghh).
#
# Emits:
#   artifacts/bmad-<version>-arcaven.tar.gz
#   artifacts/install.meta.yaml / install.meta.json
#   artifacts/file-manifest.csv
#   artifacts/exec-manifest.txt
#
# Environment:
#   BMAD_VERSION   (required) a version on the register's direct_tree line
#   BMAD_SRC       (default: the upstream repo); an override is recorded as
#   TEA_SRC        src_override in install.meta
#   BMAD_REGISTER  (default: registry/bmad-pack-support.yaml)
#   OUT_DIR        (default: ./artifacts)
#
# Needs git, jq, yq and python3 3.11 or newer (tomllib).

set -euo pipefail

die() { echo "[build-bmad-skills] FATAL: $*" >&2; exit 1; }

[[ "${COSIGN:-0}" == "0" ]] || die "this script makes unsigned builds only; COSIGN is not supported"

VERSION="${BMAD_VERSION:?usage: BMAD_VERSION=<version> build-bmad-skills.sh}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REGISTER="${BMAD_REGISTER:-${SCRIPT_DIR}/../registry/bmad-pack-support.yaml}"
OUT_DIR="${OUT_DIR:-$(pwd)/artifacts}"
CANONICAL_SRC="https://github.com/bmad-code-org/BMAD-METHOD.git"
BMAD_SRC="${BMAD_SRC:-${CANONICAL_SRC}}"

for tool in git jq yq python3; do
    command -v "${tool}" >/dev/null || die "${tool} required"
done

lines="$(VERSION="${VERSION}" yq '[.direct_tree[] | select(.version == strenv(VERSION))] | length' "${REGISTER}")"
[[ "${lines}" -le 1 ]] || die "the register has more than one direct_tree line for ${VERSION}"

PACK_SUPPORT_REGISTER="${REGISTER}" bash "${SCRIPT_DIR}/check-support.sh" bmad "${VERSION}" direct-tree

entry() { # yq expression relative to this version's direct_tree entry
    VERSION="${VERSION}" yq -r ".direct_tree[] | select(.version == strenv(VERSION)) | $1" "${REGISTER}"
}
BMAD_COMMIT="$(entry '.upstream_commit // ""')"
CONTENT_ROOT="$(entry '.content_root')"
# A missing or misspelled list would read as empty and drop modules silently.
[[ "$(entry '.modules | tag')" == "!!seq" && "$(entry '.modules | length')" != "0" ]] \
    || die "the register entry for ${VERSION} has no modules list"
[[ "$(entry '.external | tag')" == "!!seq" ]] \
    || die "the register entry for ${VERSION} has no external list (write external: [] for none)"
MODULES="$(entry '.modules[]')"
[[ -n "${BMAD_COMMIT}" ]] || die "the register has no upstream_commit for ${VERSION}"
# Every commit is read as a full one before anything is cloned.
commits="${BMAD_COMMIT}
$(entry '.external[] | .upstream_commit // "none"')"
while read -r commit; do
    [[ -z "${commit}" || "${commit}" =~ ^[0-9a-f]{40}$ ]] \
        || die "the register's commit for ${VERSION} is not a full commit: ${commit}"
done <<<"${commits}"

WORK="$(mktemp -d -t bmad-skills-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
NAME="bmad-${VERSION}"
STAGE="${WORK}/${NAME}"
SKILLS="${STAGE}/.claude/skills"
mkdir -p "${SKILLS}" "${OUT_DIR}"

sha_of() {
    if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'
    else shasum -a 256 "$1" | awk '{print $1}'; fi
}

# acquire <src> <tag> <pinned commit> <dest>: clone at the tag, never a branch.
acquire() {
    local got
    git -c core.autocrlf=false -c advice.detachedHead=false clone --quiet --depth 1 --branch "$2" "$1" "$4"
    got="$(git -C "$4" rev-parse HEAD)"
    [[ "${got}" == "$3" ]] || die "upstream provenance mismatch for $1: tag $2 is ${got}, register pins $3"
}

# module_skills <module dir> <module code>: print the module's skill folders,
# one per line. The folder carrying the [bmod] record and the names in its
# skills list must be exactly what the module directory holds.
module_skills() {
    python3 -I - "$1" "$2" <<'PY'
import os, sys, tomllib

root, code = sys.argv[1], sys.argv[2]

def fail(msg):
    sys.exit(f"[build-bmad-skills] FATAL: module {code}: {msg}")

present = set(os.listdir(root))
records = []
for name in sorted(present):
    path = os.path.join(root, name, "bmod.toml")
    if os.path.isfile(path) and not os.path.islink(path):
        with open(path, "rb") as f:
            table = tomllib.load(f).get("bmod")
        if table is not None:
            records.append((name, table))
if len(records) != 1:
    fail(f"expected one [bmod] record, found {len(records)}")
record, table = records[0]
if table.get("code") != code:
    fail(f"record {record} has code {table.get('code')!r}")
expected = {record, *table.get("skills", [])}
if missing := sorted(expected - present):
    fail(f"listed skill(s) with no folder: {', '.join(missing)}")
if extra := sorted(present - expected):
    fail(f"folder(s) the record does not list: {', '.join(extra)}")
for name in sorted(expected):
    if not os.path.isfile(os.path.join(root, name, "SKILL.md")):
        fail(f"{name} has no SKILL.md")
    print(name)
PY
}

# capture <clone> <path in clone> <skill name>: copy one skill folder, then
# check every file against the blob and mode recorded at the tag.
capture() {
    local src="$1" rel="$2" dest="${SKILLS}/$3" meta path mode sha want=0 have
    [[ ! -e "${dest}" ]] || die "duplicate skill name '$3'"
    git -C "${src}" ls-tree -r -z HEAD -- "${rel}" > "${WORK}/tree"
    while IFS=$'\t' read -r -d '' meta path; do
        mode="${meta%% *}"
        case "${mode}" in
            100644|100755) ;;
            *) die "symlink or submodule in a skill folder (mode ${mode}): ${path}" ;;
        esac
    done < "${WORK}/tree"
    cp -R "${src}/${rel}" "${dest}"
    while IFS=$'\t' read -r -d '' meta path; do
        mode="${meta%% *}"
        sha="${meta##* }"
        path="${dest}/${path#"${rel}/"}"
        [[ "$(git -C "${src}" hash-object --no-filters "${path}")" == "${sha}" ]] \
            || die "a captured file differs from the tag: ${path#"${STAGE}/"}"
        if [[ "${mode}" == "100755" ]]; then chmod 755 "${path}"; else chmod 644 "${path}"; fi
        want=$((want + 1))
    done < "${WORK}/tree"
    have="$(find "${dest}" ! -type d | wc -l | tr -d ' ')"
    [[ "${have}" == "${want}" ]] || die "$3 holds ${have} files, the tag has ${want}"
}

# capture_module <clone> <directory in clone> <module code>
capture_module() {
    local src="$1" dir="$2" list skill
    [[ -d "${src}/${dir}" ]] || die "module $3 not found at ${dir}"
    list="$(module_skills "${src}/${dir}" "$3")" || exit 1
    while IFS= read -r skill; do
        capture "${src}" "${dir}/${skill}" "${skill}"
    done <<<"${list}"
}

license() { # <clone> <name in pack>: MIT notices travel with the copies
    local meta mode dest="${STAGE}/$2"
    [[ -f "$1/LICENSE" && ! -L "$1/LICENSE" ]] || die "upstream LICENSE missing in $1"
    meta="$(git -C "$1" ls-tree HEAD -- LICENSE)"
    meta="${meta%%$'\t'*}" # "<mode> blob <sha>"
    mode="${meta%% *}"
    case "${mode}" in
        100644|100755) ;;
        *) die "upstream LICENSE is not a file at the tag in $1" ;;
    esac
    cp "$1/LICENSE" "${dest}"
    [[ "$(git -C "$1" hash-object --no-filters "${dest}")" == "${meta##* }" ]] \
        || die "a captured file differs from the tag: $2"
    if [[ "${mode}" == "100755" ]]; then chmod 755 "${dest}"; else chmod 644 "${dest}"; fi
}

override_json() { # <src used> <canonical>
    if [[ "$1" == "$2" ]]; then echo null; else jq -n --arg s "$1" '$s'; fi
}

acquire "${BMAD_SRC}" "v${VERSION}" "${BMAD_COMMIT}" "${WORK}/bmad"
for module in ${MODULES}; do
    capture_module "${WORK}/bmad" "${CONTENT_ROOT}/${module}" "${module}"
done
license "${WORK}/bmad" LICENSE

# External modules: their own repo, tag and pin.
EXTERNAL_JSON="[]"
EXTERNAL_COUNT="$(entry '.external | length')"
for ((i = 0; i < EXTERNAL_COUNT; i++)); do
    module="$(entry ".external[$i].module")"
    repo="$(entry ".external[$i].repo")"
    tag="$(entry ".external[$i].tag")"
    commit="$(entry ".external[$i].upstream_commit")"
    root="$(entry ".external[$i].content_root")"
    [[ "${module}" == "tea" ]] || die "no source override is wired for external module ${module}"
    src="${TEA_SRC:-${repo}}"
    acquire "${src}" "${tag}" "${commit}" "${WORK}/${module}"
    capture_module "${WORK}/${module}" "${root}" "${module}"
    license "${WORK}/${module}" "LICENSE.${module}"
    EXTERNAL_JSON="$(jq --arg m "${module}" --arg r "${repo}" --arg t "${tag}" --arg c "${commit}" \
        --argjson o "$(override_json "${src}" "${repo}")" \
        '. + [{module: $m, repo: $r, tag: $t, commit_sha: $c, src_override: $o}]' <<<"${EXTERNAL_JSON}")"
done

# Recorded edits to upstream bytes, made after every file was checked against
# the tag. The manifests below are computed over the result.
PATCH_RECORD="${WORK}/patches.json"
python3 -I "${SCRIPT_DIR}/patch-party-stale-scripts.py" \
    --pack-stage "${STAGE}" --version "${VERSION}" --record "${PATCH_RECORD}"

# No distribute block: `bmad setup` writes under a project's _bmad/, so this
# pack must not link anything there into the store.
cat > "${STAGE}/pack.yaml" <<YAML
# pack.yaml: consumed by sideshow.
name: bmad
version: ${VERSION}
schema_version: 0.3.0
YAML
yq -p json -o yaml '{"patches": .}' "${PATCH_RECORD}" >> "${STAGE}/pack.yaml"

bash "${SCRIPT_DIR}/write-exec-manifest.sh" "${STAGE}" "${OUT_DIR}/exec-manifest.txt"

(
    cd "${STAGE}"
    find . -type f -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' f; do
        printf '%s,%s,%s\n' "$(sha_of "$f")" "$(wc -c < "$f" | tr -d ' ')" "${f#./}"
    done
) > "${OUT_DIR}/file-manifest.csv"
cp "${OUT_DIR}/file-manifest.csv" "${STAGE}/file-manifest.csv"

TARBALL="${OUT_DIR}/${NAME}-arcaven.tar.gz"
COPYFILE_DISABLE=1 tar -C "${WORK}" -czf "${WORK}/pack.tar.gz" "${NAME}"
mkdir "${WORK}/roundtrip"
tar -C "${WORK}/roundtrip" -xzf "${WORK}/pack.tar.gz"
diff -r "${STAGE}" "${WORK}/roundtrip/${NAME}" >/dev/null || die "tar round-trip content mismatch"
cp "${WORK}/pack.tar.gz" "${TARBALL}"

jq -n \
    --arg version "${VERSION}" \
    --arg produced_at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg repo "${CANONICAL_SRC}" \
    --arg commit "${BMAD_COMMIT}" \
    --argjson src_override "$(override_json "${BMAD_SRC}" "${CANONICAL_SRC}")" \
    --argjson external "${EXTERNAL_JSON}" \
    --argjson patches "$(cat "${PATCH_RECORD}")" \
    --arg modules "$(printf '%s' "${MODULES}" | tr '\n' ',')" \
    --argjson skills "$(find "${SKILLS}" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')" \
    --argjson files "$(wc -l < "${OUT_DIR}/file-manifest.csv" | tr -d ' ')" \
    --arg tarball "$(basename "${TARBALL}")" \
    --arg tarball_sha "$(sha_of "${TARBALL}")" \
    --arg file_sha "$(sha_of "${OUT_DIR}/file-manifest.csv")" \
    --arg exec_sha "$(sha_of "${OUT_DIR}/exec-manifest.txt")" \
    '{
      schema_version: "0.2.0",
      schema_stability: "draft",
      pack: {name: "bmad", version: $version, produced_at: $produced_at,
             produced_by: "sideshow-packs/scripts/build-bmad-skills.sh"},
      upstream: {repo: $repo, tag: ("v" + $version), commit_sha: $commit,
                 src_override: $src_override, external: $external},
      acquisition: {method: "direct-tree"},
      patches: $patches,
      content: {modules: ($modules | split(",")), skill_count: $skills, file_count: $files},
      artifact: {tarball: $tarball, tarball_sha256: $tarball_sha,
                 file_manifest_sha256: $file_sha, exec_manifest_sha256: $exec_sha},
      signing: {status: "unsigned-local-build"}
    }' > "${OUT_DIR}/install.meta.json"
yq -p json -o yaml "${OUT_DIR}/install.meta.json" > "${OUT_DIR}/install.meta.yaml"

echo "[build-bmad-skills] ${NAME}: $(jq -r '.content.skill_count' "${OUT_DIR}/install.meta.json") skills, unsigned, ${TARBALL}"
