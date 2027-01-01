#!/usr/bin/env bash
# build-testpack.sh: a very small pack built from this script alone, to exercise
# the release jobs. It is never published.
#
# Environment: VERSION (required, X.Y.Z), OUT_DIR (default: ./artifacts).
set -euo pipefail

VERSION="${VERSION:?usage: VERSION=<X.Y.Z> build-testpack.sh}"
[[ "${VERSION}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "[build-testpack] VERSION must be X.Y.Z" >&2; exit 1; }
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_DIR="${OUT_DIR:-$(pwd)/artifacts}"
NAME="testpack-${VERSION}"

WORK="$(mktemp -d -t testpack-XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
STAGE="${WORK}/${NAME}"
mkdir -p "${STAGE}" "${OUT_DIR}"

printf 'name: testpack\nversion: %s\nschema_version: 0.3.0\n' "${VERSION}" > "${STAGE}/pack.yaml"
printf '#!/bin/sh\necho testpack\n' > "${STAGE}/hello.sh"
chmod 755 "${STAGE}/hello.sh"

sha_of() {
    if command -v sha256sum >/dev/null; then sha256sum "$1" | awk '{print $1}'
    else shasum -a 256 "$1" | awk '{print $1}'; fi
}

bash "${SCRIPT_DIR}/write-exec-manifest.sh" "${STAGE}" "${OUT_DIR}/exec-manifest.txt"
(
    cd "${STAGE}"
    for f in exec-manifest.txt hello.sh pack.yaml; do
        printf '%s,%s,%s\n' "$(sha_of "$f")" "$(wc -c < "$f" | tr -d ' ')" "$f"
    done
) > "${OUT_DIR}/file-manifest.csv"

cp "${OUT_DIR}/file-manifest.csv" "${STAGE}/file-manifest.csv"
TARBALL="${OUT_DIR}/${NAME}-arcaven.tar.gz"
COPYFILE_DISABLE=1 tar -C "${WORK}" -czf "${TARBALL}" "${NAME}"

jq -n --arg version "${VERSION}" --arg tarball "$(basename "${TARBALL}")" --arg sha "$(sha_of "${TARBALL}")" \
    '{schema_version: "0.2.0", schema_stability: "draft", pack: {name: "testpack", version: $version},
      artifact: {tarball: $tarball, tarball_sha256: $sha}, signing: {status: "unsigned"}}' \
    > "${OUT_DIR}/install.meta.json"
yq -p json -o yaml "${OUT_DIR}/install.meta.json" > "${OUT_DIR}/install.meta.yaml"
echo "[build-testpack] ${NAME} built in ${OUT_DIR}"
