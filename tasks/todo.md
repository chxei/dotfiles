# Fedora application audit checklist

Audit implemented, verified and approved · [Installer handoff](#installer-handoff) · [Plan](plan.md) · [Catalog changes](../spec/SPEC-app-catalog-variants.md) · [Audit contract](../spec/SPEC-app-audit.md)

Run the [standard checks](plan.md#verification) after every task. Use the catalog suite for Tasks 1–3 and both suites from Task 4. Each verification below adds a specific check to those commands.

## Task 1. Validate approved fallbacks

**Dependencies** — None. **Scope** — S. **Files** — `scripts/validate-apps.jq`, `tests/app-catalog.sh`.

- [x] Accept an omitted, empty or ordered `fallbacks` array. Keep the existing meaning of `alternatives` and preserve source order.
- [x] Reuse source validation and reject duplicate targets across all roles and apps, including an RPM or file also named by a download.
- [x] Reject malformed arrays, invalid sources, file fallbacks and nonempty fallbacks on detection-only apps. Identify the offending record.
- [x] **Verify** with `bash tests/app-catalog.sh` using unchanged V1 data, two ordered fallback choices, malformed downloads and cross-role collisions.

## Task 2. Replace the Czkawka default with Krokiet

**Dependencies** — 1. **Scope** — M. **Files** — `apps.json`, `scripts/resolve-app-ids.jq`, `tests/app-catalog.sh`.

- [x] Make `krokiet` the single default for both old IDs. Resolve `czkawka` before deduplicating selected IDs in the small jq filter. Preserve unrelated choices.
- [x] Use the Cargo crate `krokiet` with the [latest stable GitHub binary](../spec/SPEC-app-catalog-variants.md#krokiet-replaces-czkawka) as its only fallback. Record the existing target once. Keep the GTK Flatpak solely in `alternatives`.
- [x] **Verify** that either ID or both together yield one Krokiet selection. Assert the repository, exact asset, path, source roles and 29 default IDs in the catalog suite. The intermediate inventory had 68 rows.

## Task 3. Add Fedora OpenJDK with JMODs

**Dependencies** — 1, after 2 for the final inventory. **Scope** — M. **Files** — `apps.json`, `scripts/validate-apps.jq`, `tests/app-catalog.sh`, `spec/SPEC-app-catalog.md`, `spec/SPEC-app-catalog-variants.md`.

- [x] Add one opt-in `jdk-latest` targeting `java-latest-openjdk-jmods` from Fedora without fallbacks. Keep GraalVM and JDK 11 detection-only.
- [x] Update the original catalog contract with the implemented changes and retain the separate installer obligations in the [approved changes](../spec/SPEC-app-catalog-variants.md#success-criteria).
- [x] **Verify** that validation is independent of app IDs, reordered data passes and the exact inventory has 29 defaults, 25 opt-ins and 12 detection-only entries.

### Review after Tasks 1–3

- [x] Run the catalog checks twice. Compare `git diff 5bf96db -- apps.json` with the two approved inventory changes and verify the 15 DNF, 12 system Flathub and 2 Cargo defaults.
- [x] Review Krokiet, JDK and fallback policy with the user before starting the audit. The review changed downloads to the latest stable release only.

The [catalog checks](plan.md#verification) passed on 14 December 2026. The suite also passed from a separate working directory with read-only inputs, an empty home and a restricted command path. All 67 unrelated records matched the baseline. The installer will enforce repository isolation, digest verification and stopping after success.

## Task 4. Report Flatpak installations

**Dependencies** — 1–3. **Scope** — M. **Files** — `scripts/app-audit.sh`, `scripts/app-audit.jq`, `tests/app-audit.sh`.

- [x] Resolve inputs relative to the script and validate before probing. On invalid input, invalid arguments or missing core tools, exit 2 with a useful diagnostic on stderr and no usable report.
- [x] Check exact application IDs, scope and origin in both Flatpak inventories. Ignore runtimes. Distinguish empty results from failed or malformed inventories.
- [x] Produce terminal and `--json` output from one result in catalog order. Use the [approved fields](../spec/SPEC-app-audit.md#json-contract-for-scripts) and group summaries. Report unimplemented checks as unchecked.
- [x] **Verify** with `bash tests/app-audit.sh` against a small catalog from a different working directory. Cover preferred, user-only, wrong remote, both scopes, absent and failed probes. Assert exits 0, 1 and 2 and no probes after validation failure.

## Task 5. Match installed RPMs to their sources

**Dependencies** — 4. **Scope** — M. **Files** — `scripts/app-audit.sh`, `scripts/app-audit.jq`, `tests/app-audit.sh`.

- [x] Match exact installed package names. Compare required origins against the installed build only. Accept the corresponding RPM Fusion updates channel and distinguish free from nonfree.
- [x] Report alternative copies, unverified origins and unavailable inventories separately. A Foliate RPM alone is found with `different-source`.
- [x] **Verify** using `qalculate`, `ShellCheck`, stale origin records, a wrong repository, unknown required origin and an RPM plus a Flatpak. Confirm an unrelated failed query preserves known evidence.

## Task 6. Match packages from Fedora Updates

**Dependencies** — 3, 5. **Scope** — S. **Files** — `scripts/app-audit.jq`, `scripts/appsSetup.sh`, `tests/app-audit.sh`.

- [x] Accept `updates` for any RPM that specifies `fedora`. Preserve the observed repository in the report.
- [x] Remove the standalone Java helper and use the standard DNF rules for OpenJDK, as requested during review. Leave dependency resolution to DNF.
- [x] **Verify** that `java-latest-openjdk-jmods` and `qalculate` from `updates` both match. The development package alone leaves the JMOD target missing.

### Review after Tasks 4–6

- [x] Run both suites. Compare text and JSON for the same fixtures, including incomplete results. Confirm findings alone never cause a fatal exit.
- [x] Review the revised source matching with the user before adding file checks.

On 14 December 2026 both suites and Bash syntax checks passed. The two live report formats ran from outside the checkout. Both exited 1 because the file, download and language manager checks remain pending. The audit found 38 apps, confirmed 7 missing defaults and left 24 unknown. Both formats reported one preferred `java-latest-openjdk-jmods` package from `updates`. The RPM check reads DNF5's local `nevras.toml` and treats unfamiliar or missing origin metadata as unverified when a repo is required.

## Task 7. Check local files and download targets

**Dependencies** — 4, 5. **Scope** — M. **Files** — `scripts/app-audit.sh`, `scripts/app-audit.jq`, `tests/app-audit.sh`.

- [x] Inspect only declared targets under `home`, `opt` and `data-bin`. Check the mount first. Distinguish a missing path, inaccessible parent, dangling link, non-executable file and missing absolute interpreter.
- [x] Handle archive, binary, AppImage and RPM targets without fetching anything. Merge hard links, symlinks and files owned by the same installation. Keep distinct files even if identical in content.
- [x] **Verify** both unmounted Joplin cases, a separate LosslessCut AppImage, two Mornye files with different permissions and an RPM owning its executable under `/opt`. Assert the expected combinations of findings.

## Task 8. Identify Cargo and Go tools

**Dependencies** — 2, 7. **Scope** — M. **Files** — `scripts/app-audit.sh`, `scripts/app-audit.jq`, `tests/app-audit.sh`.

- [x] Use Cargo installation records for the `bottom` and `krokiet` crates and exact Go package paths from local build metadata. Avoid inferring an installation from an executable name alone.
- [x] Show Cargo, the standalone binary and legacy Czkawka under one Krokiet ID. Mark the old GTK frontend as legacy. Keep separate copies visible.
- [x] **Verify** Cargo only, binary only, GTK only, both frontends, neither, failed inventory and unavailable drive. Test `btm`, a Go path mismatch and one executable observed through two sources.

### Review after Tasks 7–8

- [x] Run both suites and confirm no unknown source is silently counted as absent. Inspect the Joplin, Krokiet and Mornye rows.
- [x] Review duplicate and migration evidence with the user. Confirm that no probe launched an app or modified a file.

On 14 December 2026 both suites and Bash syntax checks passed. The fixtures detected no app launches or changes to scripts, inventories or application files. Before the optional CLI cleanup, the live terminal and JSON reports agreed on all 69 rows from outside the checkout. They found 59 apps, confirmed 8 missing defaults and left Angular CLI and Codex CLI unknown. Both exited 1 because npm and pipx checks were pending.

The audit found one standalone Krokiet binary and no legacy GTK Flatpak. Joplin, ADB, LosslessCut and Mornye each have two copies. One Mornye file lacks execute permission. Go build metadata identifies the local `cod` executable by its full package path.

The Cargo probe uses `.crates2.json` under `CARGO_INSTALL_ROOT`, `CARGO_HOME` or `~/.cargo`. An absent root is empty. An existing root without readable, valid records is unchecked. The Go probe uses `go version -m -json` on catalog paths and candidates under `GOBIN` or the first `GOPATH` entry's `bin` directory, which defaults to `~/go/bin`.

After removing two optional CLI tools and one detection-only app, all 66 remaining records matched their previous contents. Both suites passed. The audit found 56 apps, confirmed 8 missing defaults and left only the two npm entries unchecked.

## Task 9. Recognize npm and pipx installations

**Dependencies** — 4, 7. **Scope** — M. **Files** — `scripts/app-audit.sh`, `scripts/app-audit.jq`, `tests/app-audit.sh`.

- [x] Check global npm packages by full scoped name and pipx environments by normalized distribution name. Preserve manager identity. Distinguish unavailable metadata from an empty inventory.
- [x] Count a managed tool and its linked launcher once. Report a missing interpreter without running the tool or attempting repair.
- [x] **Verify** scoped npm lookalikes, equivalent pipx separators, malformed metadata and pipx fixtures with broken Python paths.

Both suites and Bash syntax checks passed on 14 December 2026. The live audit found Angular CLI and Codex CLI through their scoped npm manifests. Synthetic pipx environments covered multiple commands, linked launchers, separate installations of one distribution, invalid records, inaccessible directories and missing interpreters. The catalog tracks pipx itself through its Fedora package.

## Task 10. Verify the full audit offline

**Dependencies** — 1–9. **Scope** — S. **Files** — `tests/app-audit.sh`, `spec/SPEC-app-audit.md`.

- [x] Exercise the full revised inventory, a reordered copy and a small catalog in isolation. Confirm one row per ID, deterministic findings, separate absence totals and consistent text and JSON results.
- [x] Repeat with an empty home, a restricted command path and failing probes. Trap unexpected writes, network requests, installer calls, app launches and privilege escalation.
- [x] **Verify** both suites twice from clean fixtures. Compare input contents and `git status --short --untracked-files=all` before and after each run. Record the coverage and any remaining limitations.

On 14 December 2026 both suites passed twice from outside the checkout with fresh temporary homes. Input hashes and Git status were identical before and after each run. The restricted audit fixtures covered exits 0, 1 and 2. No command traps fired. An additional check with the real npm command and a temporary empty prefix left its home and project trees unchanged.

The live terminal and JSON reports both exited 0 and agreed on all 66 rows. They found 58 apps with no unchecked, duplicate, broken or legacy findings. All eight absences were defaults. Local presence cannot confirm runtime health. See the [verification scope](../spec/SPEC-app-audit.md#verification-scope).

| Finding | Catalog IDs |
|---|---|
| Missing defaults | `anydesk`, `bottom`, `goverlay`, `metadata-cleaner`, `micro`, `qalc`, `shellcheck`, `zpaq` |
| Existing standalone binaries | `krokiet`, `7zz`, `zoxide` |
| Existing AppImages | `beekeeper-studio`, `cpu-x`, `hardware-probe`, `protonup-qt` |

### Final review

- [x] Check the [seven audit criteria](../spec/SPEC-app-audit.md#testing-strategy-and-success-criteria) against observed results. Confirm the audit never writes selections or executes a variant.
- [x] The user reviewed and approved the audit report on 14 December 2026.

### Installer handoff

Next, draft `spec/SPEC-app-installer.md` for review. Cover previews, package managers and verified manual downloads in one module. Use the [source priorities](../spec/SPEC-app-catalog.md#installation-source-priority), [variant and repository rules](../spec/SPEC-app-catalog-variants.md#success-criteria) and [single-installation rules](../spec/SPEC-app-audit.md#one-installation-per-app). Stop before implementation. The [restore menu](../spec/capability-map.md) follows the installer.

For the installer review, the seven source differences above all count as existing installs. Skip them. Only a selected, installable ID with a fresh, fully checked `missing` result is eligible. Respect each source's repository restrictions. Retry only an approved fallback after a failed attempt and freshly confirmed absence. Stop on success, residue or uncertainty. Never execute detection alternatives.
