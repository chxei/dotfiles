# Fedora catalog changes and application audit

Implementation verified · [Final review](todo.md#final-review) approved on 14 December 2026 · Based on the [approved catalog changes](../../spec/SPEC-app-catalog-variants.md), [audit specification](../../spec/SPEC-app-audit.md) and [capability map](../../spec/capability-map.md).

## Outcome

On Fedora 45 KDE, run one read-only command to see which apps are missing, installed through another source, duplicated or visibly broken. The same observations feed a terminal report and a JSON report for the future installer. Complete the catalog changes before building the audit.

The [previous plan](../catalog-v1/plan.md) and [completed checklist](../catalog-v1/todo.md) document the original catalog. At revision `5bf96db`, its offline checks passed with 29 defaults, 26 opt-ins and 14 detection-only entries. The revised catalog has 66 apps after removing two optional CLI tools and one detection-only app. Check membership by ID.

| Change | Expected result |
|---|---|
| Replace the Czkawka default and separate Krokiet file record | One Krokiet default with Cargo first, the latest stable GitHub binary as the only fallback and the old GTK Flatpak for detection. |
| Add Fedora OpenJDK with JMODs | One opt-in for `java-latest-openjdk-jmods`. DNF resolves the dependencies. GraalVM and JDK 11 stay detection-only. |
| Preserve the remaining entries | 29 defaults (15 DNF, 12 system Flathub, 2 Cargo), 25 opt-ins and 12 detection-only entries. |

## Design

1. **Catalog.** Extend the existing jq validator. Apply the same source checks and target uniqueness rules to `preferred`, ordered `fallbacks` and detection-only `alternatives`. Keep unrelated data unchanged. Resolve old selections before deduplicating IDs.
2. **Collection.** Use Bash 5 for the command and local probes. Validate the entire catalog before the first probe. Read each needed inventory once where possible and inspect only known file targets. Record empty, failed and successful checks separately. Use local metadata when manager commands could write logs, update caches or run hooks.
3. **Reporting.** Use jq 1.8 to combine observations by catalog ID and distinct installation. Render both formats from one report. Preserve order and per-source reasons. Until a probe is available, mark the affected check unresolved. A successful partial search cannot prove absence.
4. **Installer boundary.** Audit every candidate, including fallbacks. A lower-priority copy can satisfy a selection. Only confirmed absence permits the future installer to consider an attempt. The [handoff rules](../../spec/SPEC-app-audit.md#one-installation-per-app) govern retries and stopping after success. This phase makes zero installation attempts.

## Order and review points

The [checklist](todo.md) contains acceptance criteria, files and verification for each task.

| Tasks | Deliverable | Review |
|---|---|---|
| [1–3](todo.md#task-1-validate-approved-fallbacks) | Validate fallbacks, replace the GTK default, add Fedora OpenJDK with JMODs. | Compare the exact changes with the original inventory. |
| [4–6](todo.md#task-4-report-flatpak-installations) | Produce both reports for Flatpaks and RPMs. | Compare complete, incomplete and fatal runs. Check package names and repository origins. |
| [7–8](todo.md#task-7-check-local-files-and-download-targets) | Detect standalone files, download targets, Cargo and Go tools. | Inspect duplicate handling, missing mounts and Krokiet migration evidence. |
| [9–10](todo.md#task-9-recognize-npm-and-pipx-installations) | Cover npm and pipx, then verify the full inventory offline. | Review all 66 rows, repeatability and the installer handoff. |

Tasks 2 and 3 share catalog and test files. Apply them in order. After Task 4, RPM and file fixtures can be prepared independently. Integrate the probes in checklist order because they share report logic and tests. Task 10 depends on all previous tasks.

## Risks and safeguards

| Risk | Safeguard |
|---|---|
| A failed check looks like an empty inventory | Keep usable evidence. Report `unknown` without positive evidence and include each failed check in `unchecked`. Exit 1 for an incomplete report. |
| Old package history or a matching command name misidentifies a source | Match installed builds to local origin metadata, exact Flatpak IDs in both scopes and manager-specific package identifiers. Treat uncertain attribution as unresolved. |
| A launcher looks like a second installation | Use file identity and package ownership. Keep independent copies even when their contents match. |
| A detection source becomes executable by accident | Test that a fallback must be explicitly listed. The audit never executes a source. |

## Verification

Start each increment with a failing fixture for the new behavior. Run the applicable checks from the repository root after every task. Add the audit checks from Task 4 onward. No build step is needed.

```bash
bash -n tests/app-catalog.sh
jq -e -s -f scripts/validate-apps.jq apps.json
bash tests/app-catalog.sh
git diff --check
```

```bash
bash -n scripts/app-audit.sh
bash -n tests/app-audit.sh
bash tests/app-audit.sh
```

Use temporary fixtures and a restricted command path. Verify both output streams and exit codes before parsing JSON. Check that test runs leave inputs and the checkout unchanged. Record results in the checklist. No network access, privilege escalation, application launches, live package changes or legacy setup scripts are needed.

## Scope and open questions

No outstanding specification decisions. Follow the review points in the checklist. Installation previews, transaction tests, source retries, download verification and menu changes remain with the later modules. Cleanup and migration require separate decisions.
