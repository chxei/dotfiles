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
| First fallback | [Upstream 12.0.2](https://github.com/qarmin/czkawka/releases/tag/12.0.2) binary for Linux x86-64. Use the existing target below so the audit recognizes the local copy before any attempt. |
| Detection only | Legacy Flatpak `com.github.qarmin.czkawka` in either scope. Never install the GTK frontend as a fallback. |

The approved `fallbacks` entry uses the [published release digest](https://api.github.com/repos/qarmin/czkawka/releases/tags/12.0.2). The existing executable matched this digest during review. The download target replaces the old standalone file probe and must appear only once.

```json
{
  "type": "download",
  "format": "binary",
  "version": "12.0.2",
  "url": "https://github.com/qarmin/czkawka/releases/download/12.0.2/linux_krokiet_x86_64",
  "sha256": "070a32c7e43c58ce00db6b288ab7a8284ba767e83cfd02ab1366f0c80f49ed0f",
  "root": "data-bin",
  "path": "linux_krokiet_x86_64"
}
```

## Fedora OpenJDK only

Add one opt-in developer tool, `jdk-latest`. Keep GraalVM and JDK 11 as separate detection-only records. Neither can satisfy this selection or be installed. The JDK overrides the general source priority and fallback rules.

```json
{
  "id": "jdk-latest",
  "name": "Latest Fedora OpenJDK with JMODs",
  "default": false,
  "preferred": { "type": "dnf", "package": "java-latest-openjdk-jmods", "repo": "fedora" },
  "alternatives": []
}
```

Require both `java-latest-openjdk-devel` and `java-latest-openjdk-jmods` in one selection. On Fedora 45, the JMOD package requires the exact matching development package, which supplies `javac` and requires the matching runtime. Using `java-latest-openjdk-jmods` as the single DNF target brings in all three. Verify the matching packages after installation.

Use the newest available build. Restrict the entire transaction to the official `fedora` and `updates` repositories with package signature checks enabled. When the selected target is missing, the future installer uses the same command for a fresh installation or to add JMODs to a matching Fedora JDK.

```bash
sudo dnf5 --refresh --best --repo=fedora,updates --setopt=install_weak_deps=False \
    '--setopt=*.skip_if_unavailable=False' '--setopt=*.pkg_gpgcheck=True' \
    install java-latest-openjdk-jmods
```

Stop and report any failure. Never fall back to an older JDK, a third-party repository, SDKMAN, a standalone RPM or a download. The [legacy Java helper](../scripts/appsSetup.sh#L46) explicitly requests the runtime and `jmods` with unrestricted repositories. Exclude that path from the new workflow. Leave existing JDKs and Java alternatives untouched.

## Success criteria

The catalog checks cover source roles, ID resolution, inventory and restrictions. The future installer must test actual attempts, transaction counts and repository isolation in items 3 and 5.

1. Exactly one default replaces the former two records. Selecting either or both IDs yields one Krokiet choice. All unrelated IDs, defaults and sources remain unchanged.
2. The offline catalog checks cover valid ordered fallbacks, malformed sources, duplicate targets and attempts to turn detection-only entries into installable apps. Records without `fallbacks` retain their existing behavior.
3. The [audit handoff](SPEC-app-audit.md#one-installation-per-app) applies to every variant. The future installer skips existing copies, stops at the first success and advances only after a confirmed clean failure. A legacy Czkawka installation requires migration review.
4. After both changes, the inventory has **69 apps** with **29 defaults** (15 DNF, 12 system Flathub, 2 Cargo), **27 opt-ins** and **13 detection-only** entries. Only `jdk-latest` is installable among the JDKs.
5. Test a fresh install, a matching Fedora development package missing only JMODs and a complete installation. Expect one transaction for each of the first two cases and none for the last. Require matching JMODs, development tools and runtime. Reject any other source or nonempty fallback list. Verify that a newer third-party package cannot win and a dependency available only outside Fedora makes the transaction fail without retrying elsewhere.

## Boundaries

Keep the remaining V1 rules. Approval grants no permission to remove, migrate or overwrite existing installations or data. The installer owns execution and verification. The audit stays read-only.
