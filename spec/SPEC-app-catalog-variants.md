# Catalog changes for Krokiet, installation variants and Fedora OpenJDK

Approved on 14 December 2026 · Catalog changes implemented in [`app-catalog` V2](SPEC-app-catalog.md). The [audit](SPEC-app-audit.md) and installer are separate modules.

## Objective

Choose each app once. Allow more than one approved installation method while preventing a second installation. Replace the old Czkawka GTK selection with Krokiet. Include the matching JMOD archives with Fedora's latest OpenJDK.

## Previous behavior

[V1](../tasks/catalog-v1/plan.md) selected Czkawka by default and listed Krokiet separately for detection. Only `preferred` was installable. The catalog treated GraalVM and JDK 11 as detection-only.

## Approved catalog contract

| Field | Role |
|---|---|
| `preferred` | First approved method for an installable app. A preferred `file` still means detection only. |
| `fallbacks` | Optional ordered array of explicitly approved installation sources. Omission means no fallbacks. Use the existing source formats and [priority order](SPEC-app-catalog.md#installation-source-priority). Resolve equal priorities in catalog order. |
| `alternatives` | Detection evidence only. Existing alternatives gain no permission to install. |

This replaces V1's blanket prohibition on switching sources after failure. Only a confirmed clean failure permits advancing to the next approved fallback. Never change the catalog order based on the outcome.

Validate every source and enforce target uniqueness across all three fields and all apps. Reject `file` fallbacks and nonempty fallbacks for detection-only apps. Review source eligibility and order when adding a variant. A failure cannot qualify a new source, bypass verification or grant COPR approval. AppImages and COPR remain last resorts.

## Krokiet replaces Czkawka

Use one default ID, `krokiet`. Resolve a previous `czkawka` selection to that ID before deduplicating selections. Retire the standalone `czkawka` row.

[Upstream](https://github.com/qarmin/czkawka#readme) identifies Krokiet as the successor to the GTK frontend. The [Flathub manifest](https://github.com/flathub/com.github.qarmin.czkawka/blob/master/com.github.qarmin.czkawka.yaml) still launches `czkawka_gui`. The Fedora 45, RPM Fusion and Flathub caches checked on 14 December 2026 had no separate Krokiet package.

| Role | Source |
|---|---|
| Preferred | [Upstream Cargo installation](https://github.com/qarmin/czkawka/blob/master/krokiet/README.md) using the published `krokiet` crate with `--locked`. |
| First fallback | Linux x86-64 binary from the [latest stable release](https://github.com/qarmin/czkawka/releases/latest). Use the existing target below so the audit recognizes the local copy before any attempt. |
| Detection only | Legacy Flatpak `com.github.qarmin.czkawka` in either scope. Never install the GTK frontend as a fallback. |

The installer resolves the exact asset and its published SHA-256 digest from the [latest release metadata](https://api.github.com/repos/qarmin/czkawka/releases/latest) only if the fallback is needed. The download target replaces the old standalone file probe and must appear only once.

```json
{
  "type": "download",
  "format": "binary",
  "provider": "github",
  "repository": "qarmin/czkawka",
  "asset": "linux_krokiet_x86_64",
  "root": "data-bin",
  "path": "linux_krokiet_x86_64"
}
```

## Fedora OpenJDK

List `jdk-latest` as an ordinary DNF opt-in with Fedora as its only source. Keep GraalVM and JDK 11 as separate detection-only records.

```json
{
  "id": "jdk-latest",
  "name": "Latest Fedora OpenJDK with JMODs",
  "default": false,
  "preferred": { "type": "dnf", "package": "java-latest-openjdk-jmods", "repo": "fedora" },
  "alternatives": []
}
```

The unversioned package name tracks Fedora's latest OpenJDK. On Fedora 45, DNF resolves the matching development tools and runtime as dependencies of `java-latest-openjdk-jmods`.

## Success criteria

The catalog checks cover source roles, ID resolution and inventory. The future installer must test actual attempts, transaction counts and repository restrictions for all applicable sources.

1. Exactly one default replaces the former two records. Selecting either or both IDs yields one Krokiet choice. All unrelated IDs, defaults and sources remain unchanged.
2. The offline catalog checks cover valid ordered fallbacks, malformed sources, duplicate targets and attempts to turn detection-only entries into installable apps. Records without `fallbacks` retain their existing behavior.
3. The [audit handoff](SPEC-app-audit.md#one-installation-per-app) applies to every variant. The future installer skips existing copies, stops at the first success and advances only after a confirmed clean failure. A legacy Czkawka installation requires migration review.
4. After both changes, the inventory has **69 apps** with **29 defaults** (15 DNF, 12 system Flathub, 2 Cargo), **27 opt-ins** and **13 detection-only** entries. Only `jdk-latest` is installable among the JDKs.
5. The inventory test confirms that `jdk-latest` selects `java-latest-openjdk-jmods` from Fedora without fallbacks. Validation, auditing and installation follow the same rules for every DNF entry.

## Boundaries

Keep the remaining V1 rules. Approval grants no permission to remove, migrate or overwrite existing installations or data. The installer owns execution and verification. The audit stays read-only.
