#!/usr/bin/env bash
# publish-pack.sh <dir>: the publish step. It refuses every pack for now.
set -euo pipefail

echo "[publish-pack] publishing is not open yet; nothing was released (pack: ${PACK:-none})" >&2
exit 1
