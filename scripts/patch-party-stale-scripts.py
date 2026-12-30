#!/usr/bin/env python3
"""Make bmad party mode say why the cast is missing in a project with old scripts.

Upstream file: skills/core-tools/bmad-party-mode/scripts/resolve_party.py
Upstream version: v7.3.0 (bmad-code-org/BMAD-METHOD)

Why: party mode reads the cast with the project's own `_bmad/scripts` when that
folder exists. A bmad 6.x copy of it has no roster.py, so party mode cannot read
the installed skills: their guests and rooms are missing, some agents may be too,
and it reports nothing.
The patch prints a warning that says so and names `bmad setup`, and returns the
same text in roster_problems, the list of reasons an agent or room is missing.

The patch applies to v7.3.0 only. Any other version stops the build, so that
someone reads the new upstream file and drops or updates this step. The build
also stops if the lines the patch edits are not found exactly once.

The record (JSON list) is written for the build to put in install.meta and in
the in-store pack.yaml.
"""

import argparse
import hashlib
import json
import sys
from pathlib import Path

PATCH_ID = "party-mode-stale-scripts"
UPSTREAM_VERSION = "7.3.0"
UPSTREAM_FILE = "skills/core-tools/bmad-party-mode/scripts/resolve_party.py"
SKILL_DIR = Path(".claude") / "skills" / "bmad-party-mode"
TARGET = SKILL_DIR / "scripts" / "resolve_party.py"
MARKER = f"sideshow-packs patch {PATCH_ID}"
NAME = "patch-party-stale-scripts"

# (upstream lines, patched lines). Each upstream block must be found exactly once.
EDITS = (
    (
        "    scripts = _scripts_dir(project_root, skill_root)\n"
        "    data = _run_json(\n",
        "    scripts = _scripts_dir(project_root, skill_root)\n"
        f"    # {MARKER}: say why the cast is missing.\n"
        "    stale = []\n"
        '    if scripts == project_root / "_bmad" / "scripts" and scripts.is_dir() '
        'and not (scripts / "roster.py").is_file():\n'
        "        stale = [\n"
        '            f"{scripts} has no roster.py, so party mode could not read the installed "\n'
        '            "skills: their guests and rooms are missing, and some agents may be too. "\n'
        '            "Run bmad setup to refresh this project\'s scripts."\n'
        "        ]\n"
        "        _warn(stale[0])\n"
        "    data = _run_json(\n",
    ),
    (
        "        return {}, {}, [], False, []\n"
        '    return data.get("agents", {}) or {}, {}, [], True, []\n',
        "        return {}, {}, [], False, stale\n"
        '    return data.get("agents", {}) or {}, {}, [], True, stale\n',
    ),
)

REASON = (
    "in a project whose _bmad/scripts has no roster.py, party mode could not read the "
    "installed skills, so their guests and rooms were missing, and some agents could "
    "be too, with no message; party mode now warns and names bmad setup"
)


def fail(message: str) -> int:
    sys.stderr.write(f"error: {NAME}: {message}\n")
    return 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pack-stage", required=True, help="Staged pack tree.")
    parser.add_argument("--version", required=True, help="bmad version being built.")
    parser.add_argument("--record", required=True,
                        help="File to write the JSON patch record to.")
    args = parser.parse_args()

    if args.version != UPSTREAM_VERSION:
        return fail(
            f"this patch is for bmad {UPSTREAM_VERSION} only, not {args.version}. "
            f"Read upstream's {UPSTREAM_FILE} at that version, then drop or update the patch"
        )

    stage = Path(args.pack_stage)
    record_path = Path(args.record)
    if not (stage / SKILL_DIR).is_dir():
        print(f"[patch] {PATCH_ID} not applied: no bmad-party-mode skill in this tree")
        record_path.write_text("[]\n", encoding="utf-8")
        return 0
    target = stage / TARGET
    if not target.is_file():
        return fail(f"bmad-party-mode has no {TARGET.as_posix()}")

    original = target.read_bytes()
    text = original.decode("utf-8")
    if MARKER in text:
        return fail(f"{TARGET.as_posix()} already carries the patch")
    for old, new in EDITS:
        if text.count(old) != 1:
            return fail(
                f"expected upstream lines found {text.count(old)} time(s) in "
                f"{TARGET.as_posix()}, want exactly 1"
            )
        text = text.replace(old, new)
    patched = text.encode("utf-8")
    target.write_bytes(patched)

    record = [{
        "id": PATCH_ID,
        "file": TARGET.as_posix(),
        "upstream_file": UPSTREAM_FILE,
        "upstream_version": UPSTREAM_VERSION,
        "upstream_sha256": hashlib.sha256(original).hexdigest(),
        "patched_sha256": hashlib.sha256(patched).hexdigest(),
        "reason": REASON,
        "removed_when": "upstream reports the missing cast itself",
    }]
    record_path.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")
    print(f"[patch] {PATCH_ID}: patched {TARGET.as_posix()}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
