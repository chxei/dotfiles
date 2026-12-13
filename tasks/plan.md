# Fedora app catalog V1 implementation plan

Draft for review against the [app-catalog spec](../spec/SPEC-app-catalog.md) and [capability map](../spec/capability-map.md). The [task checklist](todo.md) tracks progress.

## Outcome

On a fresh Fedora 45 KDE workstation, a user can validate the catalog and list the proposed defaults offline, before installing anything. Each logical app has one stable ID and one preferred source. The same data will later feed the audit, installer and restore menu.

This plan covers `app-catalog` only. Leave [`apps.sh`](../apps.sh), [`setup.sh`](../setup.sh), [`scripts/restore.sh`](../scripts/restore.sh) and the installed system unchanged. The restore menu currently rewrites `appsList.json`. Keep that legacy path separate from the new catalog.

## Design decisions

- **Catalog.** Store the ordered app records in `apps.json`. Select by ID. Keep package names, Flatpak IDs and paths case-sensitive. Alternatives identify existing copies for the audit. A preferred `file` is detection-only and cannot be selected by default.
- **Validation.** Use the existing jq 1.8 with `scripts/validate-apps.jq`. Read all input with `-s` so empty input and extra JSON documents fail. Check the record shape, then source-specific fields, then duplicate identities across the catalog. Return success only for a valid whole document. Identify invalid fields on stderr.
- **Source decisions.** Choose the first suitable source during catalog review. In order, use system Flathub, Fedora DNF, RPM Fusion or a signed vendor repo, an upstream-supported language manager, then a verified upstream download. AppImages and COPR share sixth place, only after ruling out all five earlier choices. Preserve the current source when compatibility is uncertain.
- **Trust.** The validator checks metadata offline. Human review establishes compatibility and approval for each COPR project. The future installer verifies actual file digests. A temporary failure never triggers a different source.
- **Proof.** Use Bash 5 and jq in `tests/app-catalog.sh` with temporary fixtures. Keep inventory expectations separate from the generic validator so a valid smaller catalog can pass. No build or additional test framework is required.

## Task order

| Phase | Tasks | Review checkpoint |
|---|---|---|
| Establish the catalog contract | [1 · Flathub examples](todo.md#task-1-list-foliate-and-joplin) → [2 · Downloads and COPR](todo.md#task-2-validate-downloads-and-copr) | Review identity, safety checks and outstanding source decisions before filling the catalog. |
| Populate the inventory | [3 · Baseline](todo.md#task-3-preserve-the-baseline-apps) and [4 · Optional desktop apps](todo.md#task-4-catalog-optional-desktop-apps) | Compare exact IDs, defaults and replacement sources with the spec. |
| Complete the catalog | [5 · Developer tools](todo.md#task-5-record-developer-tools) → [6 · Offline verification](todo.md#task-6-prove-the-catalog-works-offline) | Verify all eight spec criteria and review the handoff to `app-audit`. |

Tasks 3, 4 and 5 depend on the contract from Tasks 1–2. Their source research can proceed independently. Apply edits in checklist order because they share the catalog and tests. Task 6 needs all three inventories.

## Inventory decisions for review

The baseline at `6b8191e` has 18 DNF and 11 Flatpak entries. Moving Foliate and Joplin to system Flathub gives a provisional 16 DNF and 13 Flathub selections. The spec lists 40 further identities, including detection-only entries. Verify membership by ID even if the source counts change.

| Decision or risk | Treatment |
|---|---|
| Nine baseline apps were absent from the audit | Retain Metadata Cleaner, AnyDesk, Czkawka, ShellCheck, Bottom, zpaq, qalc, micro and GOverlay as proposed defaults pending review. Making them opt-in changes their flags, not their identities. |
| Bottom previously used `atim/bottom` | Check for a suitable higher-priority source first. If none qualifies, resolve COPR approval before finalizing Bottom. Never infer permission from `apps.sh` or a default flag. |
| A listing may hide a compatibility problem | Preserve the KeePassXC RPM while the [autostart entry](../configs/.config/autostart/org.keepassxc.KeePassXC.desktop) needs `/usr/bin/keepassxc`. Keep Helium and Mornye detection-only until a source is verified. |
| Similar apps or copies could be conflated | Match exact source identities across preferred and alternative records. Count Joplin once, distinguish Krokiet from Czkawka, and keep the two JDKs separate. |

## Verification during implementation

Run from the repository root after each increment. These commands target future files. The first two check syntax and catalog validity, the third exercises behavior and the last shows the selected sources for review.

```bash
bash -n tests/app-catalog.sh
jq -e -s -f scripts/validate-apps.jq apps.json
bash tests/app-catalog.sh
jq -r '.apps[] | select(.default) | [.id, .preferred.type] | @tsv' apps.json
```

Review the [checklist](todo.md) before implementation. When complete, the next module in the approved sequence is `app-audit`. Package installation, migration, cleanup and menu changes remain outside this plan.
