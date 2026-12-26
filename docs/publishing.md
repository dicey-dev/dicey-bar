# Releases and marketplace checklist

## Versioning

`manifest.json` is the single version source of truth. Dicey Bar is alpha
software and uses `0.x.y` versions, currently **0.3.0**. Use minor increments for
alpha feature/API changes and patch increments for fixes; 1.0 requires an
explicit stability decision, so `scripts/version.py major` refuses a 0.x
version unless `--stable` is also passed (`--stable` is rejected for any other
bump). The plugin ID stays `dicey.bar`; changing it would create a different
installation/listing. The `widgets/*.manifest.json` files keep the upstream
`omarchy.*` widget IDs and versions (`1.0.0`); they are not Dicey release
numbers.

```bash
python3 scripts/version.py check
python3 scripts/version.py patch "Describe the compatible fix."
# Use minor or major instead when appropriate.
tests/run.sh
```

The bump command updates the manifest and prepends a dated changelog entry. It
does not commit, publish, modify an installed copy, or create a tag. Review the
diff and checks, merge the release PR, then tag that exact tested main commit
`vX.Y.Z` and publish matching GitHub release notes. Never reuse or move a
published version tag; release another patch instead.

## Install/update semantics

Use the README's `omarchy plugin add`, `update` and `remove` commands. The
official installer clones a root plugin repository and runs manifest validation;
it does not run our development tools or install hooks. There is no build step.
Updates fetch `origin HEAD` (the remote default branch) and fast-forward to
`FETCH_HEAD`, with a reviewable diff, **not a SemVer package resolver**. They do
not follow the local branch's tracking configuration. Local changes are not a
supported production update strategy.

For a rollback snapshot, fetch tags in the installed Git checkout, review the
desired tag, and switch to it deliberately:

```bash
PLUGIN_DIR="$HOME/.config/omarchy/plugins/dicey.bar"
git -C "$PLUGIN_DIR" fetch --tags origin
git -C "$PLUGIN_DIR" switch --detach v0.1.0
omarchy-shell shell rescanPlugins
```

A detached checkout is **not an update-resistant pin**. Both
`omarchy plugin update dicey.bar` and the all-plugin `omarchy plugin update`
can advance it to the remote default HEAD. This Omarchy version has no pin or
exclusion option; avoid both updater forms if you need to hold that snapshot.
Returning to `main` is optional for ordinary updates, not a protection mechanism.
Do not overwrite local changes. For an existing non-Git copy: stop development,
switch to `omarchy.bar`, back up the installed directory outside the plugin scan
root, remove the old copy using Omarchy, and perform a fresh standard install.
Removal backs up non-Git copies; preferences/shared shell config are not reset.
These steps change production and must be deliberate user actions.

## Guide compliance and release evidence

Version-history correction (2026-11-07): the premature 1.x tag/release was
withdrawn and version-bearing history rewritten with owner authorization.
v0.1.0 replaces it. Existing clones may diverge; preserve local edits and
deliberately re-clone/migrate if needed rather than force-resetting them. This
one-time correction is not permission to move future published tags.

References: [development guide](https://plugins.omarchy.org/develop.html),
[runtime contract](https://github.com/omacom/omarchy/blob/quattro/shell/README.md)
and its [shell reference](https://github.com/omacom/omarchy/blob/quattro/docs/omarchy-shell.md),
[publishing guide](https://plugins.omarchy.org/publish.html).

- Public, single-plugin repository with root manifest, README and licenses.
- Permanent non-reserved namespaced ID; kind `bar` matches `entryPoints.bar`.
- Safe relative entry point, real files and no symlinks. Runtime components are
  included; tests/docs are not separate plugins.
- Author/repository/license metadata describes Dicey; original Omarchy authorship
  and the complete MIT notice are preserved separately. `clonedFrom` is retained
  deliberately for supported replacement/restore semantics; the tutorial's
  clock-only development cleanup is not applied blindly to a full replacement.
  This knowingly differs from the development guide, which says to remove the
  clone-only field before publishing: for a bar, Omarchy's loader uses it to
  route `omarchy.bar` calls to the active clone and to restore the stock bar
  when the clone is disabled. `omarchy.bar` declares no host capabilities, so
  nothing extra is inherited. Mention this in the submission notes.
- The loader reads only the root `manifest.json` of a third-party plugin. The
  bundled `widgets/*.manifest.json` files are upstream reference metadata with
  `omarchy.*` IDs; they are not registered and are not Dicey plugin IDs.
- QML qualifies the palette as `Commons.Color`, as the shell reference requires
  for Qt 6.12 (a bare `Color` resolves to Qt's own type).
- Dependencies, command execution, permissions, install/update/removal and
  development isolation limits are documented. No privileged setup/remote build.
- `tests/run.sh`, manifest validation and system `qmllint` run before release.
- `python3 -B tests/verify_install.py` exercises official add/update/remove in a
  temporary HOME with local Git and **stubbed desktop IPC**. It is not a VM test.
- Native `.dev` testing covers activation, edits, invalid-update rejection,
  restoration/removal and production-file preservation. Offscreen Qt tests
  cover monitor-style hide/show remapping. The supported host is **Omarchy 4.5.0+**
  (Qt 6.12, Quickshell 0.3.2; `ShellIpc` in `displays/DisplayService.qml` requires
  4.5.0+ and does not load on 4.0.6); untested versions are not claimed
  compatible. On 4.5.0, validation, tests, the install check and native `.dev`
  activation/restore were re-run, with the live bar rendering without errors.

The root `preview.png` (1600x900) is the optional marketplace preview; the
marketplace detects it by name and generates its own card and detail images.
It, `docs/screenshots/`, and `docs/demos/` are clean captures using synthetic
demo notifications/state only, with no personal data. Recapture them after
visible changes and check every image before committing it. Validation/security
scanning never means certification, and the marketplace maintainer still decides
approval.

## Form values (owner submits)

- Repository: `https://github.com/dicey-dev/dicey-bar`
- Category: `Appearance`
- Tags: `bar`, `quickshell`, `hyprland`
- Notes: Floating-island full bar replacement; see README for compatibility,
  trusted custom-command behavior and stock-bar rollback. No build or installer.
  Keeps `omarchy.clonedFrom: omarchy.bar` on purpose for clone routing and
  stock-bar restore (see Guide compliance).

- **Initial listing:** open the [submission form](https://github.com/omacom/omarchy-plugin-marketplace/issues/new?template=submit-plugin.yml).
- **Re-verifying an already-listed plugin after upstream changes:** open the
  [verification form](https://github.com/omacom/omarchy-plugin-marketplace/issues/new?template=verify-plugin.yml),
  choose **Verify and publish a newer upstream commit**, and supply the full
  40-character target commit SHA on `main`.

The owner confirms permission/ownership and all submission checklist statements.
This repository does not submit the form automatically. Review capability
disclosures from the static security baseline with the marketplace maintainer;
do not strip legitimate features simply to hide what the plugin does.
