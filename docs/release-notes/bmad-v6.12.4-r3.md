<!--
Authoring note: this block is a comment, so GitHub does not show it in the
release body. The artifact size and sha256 below are those of the published
asset. To set this file as the body of the bmad-v6.12.4-r3 release:

  gh release edit bmad-v6.12.4-r3 -R ArcavenAE/sideshow-packs \
    --notes-file docs/release-notes/bmad-v6.12.4-r3.md
-->
# bmad 6.12.4-r3 release notes

Every wds skill now installs under the `bmad-wds-` prefix, so wds no longer
puts bare `memory` and `sync` skills in a shared skills directory, where
`/memory` ran the wds state backend instead of the Claude Code built-in. The
prefix is the one upstream's own wds help catalog (`wds/module-help.csv`)
already uses.

This is a packaging re-issue of the 6.12.4 composition. The base releases stay
immutable (see docs/release-url-format.md). It also carries the `render_skill.py` patch from `bmad-v6.12.4-r2` (equal duplicate config keys, sideshow-packs#65), unchanged.

**Artifact.** `bmad-6.12.4-r3-arcaven.tar.gz`, 5438754 bytes, sha256
`7b73b2bb22f736152e42119cb8c77252a78c65b09720aebcc6d888c8b5735465`.

## The patch

`scripts/patch-wds-skill-prefix.py` renames the 15 wds skills: a leading
`wds-` is dropped and `bmad-wds-` is prepended (`wds-0-project-setup` becomes
`bmad-wds-0-project-setup`, `memory` becomes `bmad-wds-memory`). It rewrites
each skill's frontmatter `name:`, every `skill:<name>` reference, the skill's
manifest row and the three `[agents.*]` tables in `config.toml`. The six global commands the wds sync tool
installs into `~/.claude/commands/` become `/bmad-wds-saga`, `/bmad-wds-freya`,
`/bmad-wds-mimir`, `/bmad-wds-start`, `/bmad-wds-wrap` and
`/bmad-wds-handoff`. Paths into the module (`workflows/wds-*/`,
`_bmad/wds/tools/memory/SKILL.md`) are not renamed.

Upstream's catalog names do not map one to one onto the shipped skills, so the
rename is mechanical and the catalog is left as shipped. Upstream tracks the bare
names as https://github.com/bmad-code-org/bmad-method-wds-expansion/issues/38.
The step is a no-op once upstream ships prefixed names, and is removed then.

`install.meta` and the in-store `pack.yaml` list the rename in `patches`
(id `wds-skill-prefix`, with the full old-to-new map).

## Notes for consumers

- **Run `sideshow commands sync` after install**, so the old `wds-*`,
  `memory` and `sync` bindings are withdrawn and the prefixed ones bound.
- **On a host that already has 6.12.4** (the base or r2), move the old store
  version aside before installing. This release uses the same store version,
  and installing over it with `--force` keeps the old files, so the next sync
  binds the old names again. Download the release folder, then set its path on
  the first line. A `sideshow` that verifies signed releases (ArcavenAE/sideshow
  #229 or later, with `cosign` and network access) takes the folder as
  downloaded. An older one needs the directory unpacked from the tarball, so
  use that path instead:

  ```sh
  R3='/path/to/r3'
  S="${SIDESHOW_HOME:-$HOME/.local/share/sideshow}"
  OLD="$S/stale/bmad-6.12.4-$(date -u +%Y%m%dT%H%M%SZ)"
  { test -f "$R3/bmad-6.12.4-r3-arcaven.tar.gz" || test -f "$R3/pack.yaml"; } &&
    test ! -e "$OLD" &&
    chmod u+w "$S/packs/bmad/6.12.4" &&
    mkdir -p "$S/stale" &&
    mv "$S/packs/bmad/6.12.4" "$OLD" &&
    sideshow install bmad --from "$R3" &&
    sideshow commands sync
  ```

  The release folder comes from
  `gh release download bmad-v6.12.4-r3 -R ArcavenAE/sideshow-packs -D <folder>`.
  This install makes 6.12.4 the active bmad version, also where another
  version was active. The saved copy under `stale/` is not cleaned up by
  sideshow and may stay.

  **If a step fails after the move**, do not run `sideshow commands sync`. Put
  the saved folder back, in the same shell:

  ```sh
  NEW="$S/packs/bmad/6.12.4"
  test -d "$OLD" &&
    { test ! -e "$NEW" ||
      { test ! -e "$OLD-partial" && chmod u+w "$NEW" && mv "$NEW" "$OLD-partial"; }; } &&
    test ! -e "$NEW" &&
    mv "$OLD" "$NEW"
  ```

  If the step that failed was `sideshow commands sync`, this brings back the
  store version, not the skills already copied. Run `sideshow commands sync`
  once a whole version is back in place.
- **A `_bmad-custom/` override keyed by an old wds skill name** needs renaming
  to the new name.
- **Commands already synced by wds** (`~/.claude/commands/saga.md` and the
  rest) stay until removed by hand; the next wds activation installs the
  prefixed ones.

## Verify

The last command should print 0. `grep` exits 1 when it counts 0.

```sh
gh attestation verify bmad-6.12.4-r3-arcaven.tar.gz --repo ArcavenAE/sideshow-packs
D="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills"
names="$(ls "$D")" && printf '%s\n' "$names" | grep -cE '^(wds-|memory$|sync$)'
```
